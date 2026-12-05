// Pure helpers of the Seanime and Nuvio extensions, shared by the desktop adapters (seanime.js, nuvio.js) and mirrored
// by the iOS app (Extensions/ProviderExtensions.swift): manifests, references passed between the three calls, the
// media a Seanime provider searches with, and the streams both kinds return. No app imports, unit tested by
// providerutils.test.mjs.

/* ---------- references (the "href" of a result / episode) ---------- */

export function encodeProviderRef (kind, ref) {
  return `${kind}:` + JSON.stringify(ref)
}

export function decodeProviderRef (kind, href) {
  const text = String(href || '')
  if (!text.startsWith(`${kind}:`)) throw new Error(`Not a ${kind} reference`)
  return JSON.parse(text.slice(kind.length + 1))
}

/* ---------- Seanime ---------- */

/** A Seanime extension manifest (any type: the loader tells which ones Tsumi runs). */
export function isSeanimeManifest (manifest) {
  return !!manifest && typeof manifest === 'object' && typeof manifest.id === 'string' && typeof manifest.type === 'string' &&
    typeof manifest.language === 'string' && (typeof manifest.payload === 'string' || typeof manifest.payloadURI === 'string')
}

/** Why Tsumi cannot run this Seanime extension, or null. */
export function seanimeProblem (manifest) {
  if (manifest.type !== 'onlinestream-provider') {
    return `Tsumi plays Seanime online streaming providers only (this extension is a ${manifest.type})`
  }
  const language = String(manifest.language).toLowerCase()
  if (language !== 'javascript' && language !== 'typescript') {
    return `Seanime extensions written in ${manifest.language} cannot run in Tsumi (JavaScript and TypeScript only)`
  }
  if (!manifest.payload && !manifest.payloadURI) return 'This Seanime extension has no code'
  return null
}

export function normalizeSeanimeManifest (manifest) {
  return {
    sourceName: manifest.name || manifest.id,
    iconUrl: manifest.icon || null,
    version: manifest.version || '0.0.0',
    description: manifest.description || '',
    author: manifest.author || '',
    ...(manifest.lang ? { language: manifest.lang } : {}),
    streamType: 'Seanime',
    seanimeId: manifest.id
  }
}

/** Synonyms that name a season ("Season 2", "2nd Season"), the only ones Seanime gives providers. */
export function seasonSynonyms (synonyms) {
  return (Array.isArray(synonyms) ? synonyms : []).filter(value => {
    const text = String(value || '').toLowerCase()
    if (!text || text.includes('第')) return false
    return text.includes('season') || /\d(st|nd|rd|th) s/.test(text)
  })
}

const isAnilistMedia = (media) => !!media && !media.isTmdb && Number.isInteger(Number(media.id)) && Number(media.id) > 0

/**
 * The Media a Seanime provider receives in search(): from an AniList entry, else (a TMDB title, no media) a bare one
 * built from the title, as Seanime's manual search does.
 */
export function seanimeMedia (media, title) {
  if (!isAnilistMedia(media)) {
    return { id: 0, episodeCount: -1, synonyms: [], isAdult: false, englishTitle: title || '', romajiTitle: title || '' }
  }
  const start = media.startDate
  return {
    id: Number(media.id),
    ...(media.idMal ? { idMal: Number(media.idMal) } : {}),
    ...(media.status ? { status: media.status } : {}),
    ...(media.format ? { format: media.format } : {}),
    ...(media.title?.english ? { englishTitle: media.title.english } : {}),
    ...(media.title?.romaji ? { romajiTitle: media.title.romaji } : {}),
    episodeCount: Number(media.episodes) > 0 ? Number(media.episodes) : -1,
    synonyms: seasonSynonyms(media.synonyms),
    isAdult: !!media.isAdult,
    ...(start?.year ? { startDate: { year: start.year, ...(start.month ? { month: start.month } : {}), ...(start.day ? { day: start.day } : {}) } } : {})
  }
}

/** Search queries: the romaji title, then the English one (Seanime's own order), else the title Tsumi shows. */
export function seanimeQueries (media, title) {
  const queries = isAnilistMedia(media) ? [media.title?.romaji, media.title?.english] : []
  queries.push(title)
  const seen = new Set()
  return queries.map(query => String(query || '').trim()).filter(query => query && !seen.has(query.toLowerCase()) && seen.add(query.toLowerCase()))
}

export function seanimeYear (media) {
  return Number(media?.seasonYear || media?.startDate?.year) || 0
}

/** Results of the search calls (one list per query), without duplicates, as Sora-style results. */
export function seanimeResults (lists, image = '') {
  const seen = new Set()
  const results = []
  for (const list of lists) {
    for (const result of Array.isArray(list) ? list : []) {
      if (!result || result.id === undefined || result.id === null || result.id === '') continue
      const id = String(result.id)
      if (seen.has(id)) continue
      seen.add(id)
      const dub = result.subOrDub === 'dub'
      results.push({
        title: String(result.title || id) + (dub ? ' (Dub)' : ''),
        image,
        href: encodeProviderRef('seanime', { id, dub })
      })
    }
  }
  return results
}

/** Episodes of findEpisodes: whole numbers only (specials such as 12.5 are left out), one per number, in order. */
export function seanimeEpisodes (list, providerId) {
  const byNumber = new Map()
  for (const episode of Array.isArray(list) ? list : []) {
    const number = Number(episode?.number)
    if (!Number.isInteger(number) || number < 0 || byNumber.has(number)) continue
    byNumber.set(number, {
      number,
      title: episode.title ? String(episode.title) : '',
      href: encodeProviderRef('seanime', { episode: { ...episode, provider: providerId } })
    })
  }
  return [...byNumber.values()].sort((a, b) => a.number - b.number)
}

/** Higher first: adaptive playlists ("auto", "default"), then by resolution. */
export function qualityRank (quality) {
  const text = String(quality || '').toLowerCase()
  if (/auto|default|adaptive|master|multi/.test(text)) return 100000
  if (/4k|uhd/.test(text)) return 2160
  const match = text.match(/(\d{3,4})\s*p?/)
  return match ? Number(match[1]) : 0
}

/** The subtitle to load: the preferred language, else the provider's default one, else the first one. */
export function pickProviderSubtitle (subtitles, pickPreferred) {
  const list = (Array.isArray(subtitles) ? subtitles : []).filter(sub => typeof sub?.url === 'string' && /^https?:/i.test(sub.url))
  if (!list.length) return null
  const preferred = pickPreferred?.(list.map(sub => ({ url: sub.url, lang: sub.language || sub.lang || '', label: sub.name || sub.label || sub.language || '' })))
  if (preferred) return preferred
  return (list.find(sub => sub.isDefault) || list[0]).url
}

/**
 * Streams of the episode servers (in the order of the extension's servers), the best quality first in each server.
 * @param {{ name: string, server?: any, error?: string }[]} answers
 */
export function seanimeStreams (answers, pickPreferred) {
  const streams = []
  let subtitleSource = null
  for (const answer of answers) {
    const server = answer.server
    if (!server || !Array.isArray(server.videoSources)) continue
    const label = String(server.server || answer.name || 'Server')
    const headers = server.headers && typeof server.headers === 'object' ? server.headers : {}
    const sources = server.videoSources
      .filter(source => typeof source?.url === 'string' && /^https?:/i.test(source.url))
      .map((source, index) => ({ source, index }))
      .sort((a, b) => qualityRank(b.source.quality) - qualityRank(a.source.quality) || a.index - b.index)
    for (const { source } of sources) {
      if (streams.some(stream => stream.streamUrl === source.url)) continue
      if (!subtitleSource && Array.isArray(source.subtitles) && source.subtitles.length) subtitleSource = source
      streams.push({ title: [label, source.quality].filter(Boolean).join(' · '), streamUrl: source.url, headers: { ...headers } })
    }
  }
  return { streams, subtitles: subtitleSource ? pickProviderSubtitle(subtitleSource.subtitles, pickPreferred) : null }
}

/** Applies the $store changes of a call ({ set, removed, cleared }) to the store the app keeps for the extension. */
export function applyStoreChanges (store, changes) {
  if (!changes || typeof changes !== 'object') return store
  if (changes.cleared) for (const key of Object.keys(store)) delete store[key]
  for (const key of Array.isArray(changes.removed) ? changes.removed : []) delete store[key]
  for (const [key, value] of Object.entries(changes.set || {})) store[key] = value
  return store
}

/* ---------- Nuvio ---------- */

export const DESKTOP_PLATFORMS = ['desktop', 'windows', 'electron']

export function isNuvioManifest (manifest) {
  return !!manifest && typeof manifest === 'object' && Array.isArray(manifest.scrapers)
}

/** Nuvio repositories are often given without their manifest.json (Nuvio adds it). */
export function nuvioManifestUrl (url) {
  const [path, query] = String(url).split('?')
  if (/\.json$/i.test(path)) return null
  return path.replace(/\/+$/, '') + '/manifest.json' + (query !== undefined ? `?${query}` : '')
}

/** Address of a provider file: absolute, else next to the manifest (Nuvio's rule). */
export function nuvioCodeUrl (filename, manifestUrl) {
  const file = String(filename || '')
  if (/^https?:\/\//i.test(file)) return file
  const path = String(manifestUrl).split('?')[0]
  const base = /\/manifest\.json$/i.test(path) ? path.slice(0, -'/manifest.json'.length) : path.replace(/\/[^/]*$/, '')
  return `${base}/${file.replace(/^\/+/, '')}`
}

export function normalizeNuvioType (type) {
  const value = String(type || '').toLowerCase()
  return value === 'series' || value === 'show' || value === 'other' ? 'tv' : value
}

/** Providers of a repository this app can run: enabled by the repository, not excluded on this platform. */
export function nuvioScrapers (manifest, platforms) {
  const tags = platforms.map(tag => tag.toLowerCase())
  const lower = (list) => (Array.isArray(list) ? list : []).map(value => String(value).toLowerCase())
  const seen = new Set()
  return (Array.isArray(manifest?.scrapers) ? manifest.scrapers : []).filter(scraper => {
    if (!scraper || typeof scraper.id !== 'string' || !scraper.id || typeof scraper.filename !== 'string' || !scraper.filename) return false
    if (seen.has(scraper.id)) return false
    seen.add(scraper.id)
    if (scraper.enabled === false) return false
    const supported = lower(scraper.supportedPlatforms)
    if (supported.length && !tags.some(tag => supported.includes(tag))) return false
    return !lower(scraper.disabledPlatforms).some(tag => tags.includes(tag))
  }).map(scraper => ({
    id: scraper.id,
    name: String(scraper.name || scraper.id),
    version: String(scraper.version || ''),
    description: String(scraper.description || ''),
    filename: scraper.filename,
    supportedTypes: Array.isArray(scraper.supportedTypes) && scraper.supportedTypes.length ? scraper.supportedTypes.map(String) : ['movie', 'tv'],
    ...(scraper.logo ? { logo: String(scraper.logo) } : {}),
    ...(Array.isArray(scraper.contentLanguage) ? { contentLanguage: scraper.contentLanguage.map(String) } : {})
  }))
}

export function normalizeNuvioManifest (manifest, platforms) {
  return {
    sourceName: manifest.name || 'Nuvio repository',
    iconUrl: manifest.logo || manifest.icon || null,
    version: manifest.version || '0.0.0',
    description: manifest.description || '',
    author: manifest.author || '',
    streamType: 'Nuvio',
    nuvioScrapers: nuvioScrapers(manifest, platforms)
  }
}

/** Providers to ask for a movie / tv title, minus the ones the user turned off. */
export function nuvioScrapersFor (scrapers, type, disabled = []) {
  const wanted = normalizeNuvioType(type)
  const off = new Set(Array.isArray(disabled) ? disabled : [])
  return (Array.isArray(scrapers) ? scrapers : []).filter(scraper => !off.has(scraper.id) && scraper.supportedTypes.some(value => normalizeNuvioType(value) === wanted))
}

/** Words of what a provider plays that a search of its settings list matches whole. */
const NUVIO_TYPE_WORDS = { movie: ['movie', 'movies', 'film', 'films'], tv: ['show', 'shows', 'tv', 'series'] }

/**
 * Providers of a Nuvio repository shown in its settings list: every word of the search in the name or id, or naming
 * a language or what it plays whole ("fr", "hin", "movies", "shows"); sorted by name ("name"), turned on first
 * ("on", else the repository's order), or in the repository's order.
 */
export function shownNuvioScrapers (scrapers, query = '', sort = 'repository', disabled = []) {
  const off = new Set(Array.isArray(disabled) ? disabled : [])
  const words = String(query || '').toLowerCase().split(/[\s,]+/).filter(Boolean)
  const matches = (scraper) => {
    const name = `${scraper.name || ''} ${scraper.id || ''}`.toLowerCase()
    const languages = (Array.isArray(scraper.contentLanguage) ? scraper.contentLanguage : []).map(language => String(language).toLowerCase())
    const types = (Array.isArray(scraper.supportedTypes) ? scraper.supportedTypes : []).flatMap(type => NUVIO_TYPE_WORDS[normalizeNuvioType(type)] || [])
    return words.every(word => name.includes(word) || languages.includes(word) || types.includes(word))
  }
  const shown = (Array.isArray(scrapers) ? scrapers : []).filter(matches)
  if (sort === 'name') return shown.sort((a, b) => String(a.name || '').localeCompare(String(b.name || ''), undefined, { numeric: true, sensitivity: 'base' }))
  if (sort === 'on') return [...shown.filter(scraper => !off.has(scraper.id)), ...shown.filter(scraper => off.has(scraper.id))]
  return shown
}

/** Media type a provider gets: "series" when it declares that type (Nuvio's own rule), else movie / tv. */
export function nuvioMediaType (scraper, type, season, episode) {
  if (type === 'tv' && season != null && episode != null && scraper.supportedTypes.some(value => String(value).toLowerCase() === 'series')) return 'series'
  return type === 'movie' ? 'movie' : 'tv'
}

const firstLine = (text) => String(text || '').split('\n').map(line => line.trim()).find(Boolean) || ''

/**
 * TMDB id of an AniList entry from its ani.zip mappings, for when the AniList -> TMDB mapping Stremio addons use
 * (animap) has none or is down. Its season and episode offset come from the TVDB numbering of its first episode, kept
 * only when its last episode is in that season too: a long series numbered across seasons (One Piece...) lists every
 * episode instead.
 * @returns {{ tmdbId: number, tmdbType: 'tv' | 'movie', season: number | null, offset: number } | null}
 */
export function aniZipMediaIds (media, aniZip) {
  const tmdbId = Number(aniZip?.mappings?.themoviedb_id)
  if (!Number.isInteger(tmdbId) || tmdbId <= 0) return null
  if (media?.format === 'MOVIE' || String(aniZip?.mappings?.type || '').toUpperCase() === 'MOVIE') return { tmdbId, tmdbType: 'movie', season: null, offset: 0 }
  const allSeasons = { tmdbId, tmdbType: 'tv', season: null, offset: 0 }
  const episodes = aniZip?.episodes || {}
  const first = episodes['1']
  const season = Number(first?.seasonNumber)
  if (!(season > 0)) return allSeasons
  const count = Number(media?.episodes) || Number(aniZip?.episodeCount) || 0
  const last = count > 1 ? episodes[String(count)] : null
  if (last && Number(last.seasonNumber) !== season) return allSeasons
  return { tmdbId, tmdbType: 'tv', season, offset: Math.max(0, (Number(first.episodeNumber) || 1) - 1) }
}

export function nuvioStreamTitle (scraperName, stream) {
  const parts = [scraperName]
  for (const part of [firstLine(stream.name), firstLine(stream.title), stream.quality, stream.size]) {
    const text = String(part || '').trim()
    // A part already said (the quality in the name...) is not repeated; short ones only when equal.
    const said = parts.some(previous => previous.toLowerCase() === text.toLowerCase() || (text.length >= 4 && previous.toLowerCase().includes(text.toLowerCase())))
    if (text && !said) parts.push(text)
  }
  return parts.join(' · ')
}

/**
 * Streams of the providers that answered (in the repository's order): http(s) links only (no torrents or magnets),
 * each link once.
 * @param {{ scraper: { name: string }, streams: any[] }[]} answers
 */
export function nuvioStreams (answers, pickPreferred) {
  const streams = []
  const seen = new Set()
  let subtitles = null
  for (const { scraper, streams: list } of answers) {
    for (const stream of Array.isArray(list) ? list : []) {
      const url = typeof stream?.url === 'string' ? stream.url.trim() : ''
      if (!/^https?:\/\//i.test(url) || seen.has(url)) continue
      seen.add(url)
      const headers = stream.headers && typeof stream.headers === 'object' ? stream.headers : (stream.behaviorHints?.proxyHeaders?.request || {})
      if (!subtitles && Array.isArray(stream.subtitles) && stream.subtitles.length) subtitles = stream.subtitles
      streams.push({ title: nuvioStreamTitle(scraper.name, stream), streamUrl: url, headers: { ...headers } })
    }
  }
  // Nuvio subtitles have no "default" flag: only one in the preferred language is loaded.
  return { streams, subtitles: subtitles ? (pickPreferred?.(subtitles.filter(sub => typeof sub?.url === 'string').map(sub => ({ url: sub.url, lang: sub.language || sub.lang || '', label: sub.name || sub.label || '' }))) || null) : null }
}

/** Runs `task` on every item, `limit` at a time; `stopped()` true skips the items not started yet. */
export async function eachLimited (items, limit, task, stopped = () => false) {
  let next = 0
  const worker = async () => {
    while (next < items.length && !stopped()) {
      const index = next++
      await task(items[index], index)
    }
  }
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker))
}
