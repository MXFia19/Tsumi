import { settings } from '@/modules/settings.js'
import { tmdbClient } from '@/modules/tmdb.js'
import { resolveMediaIds } from '@/modules/stremio.js'
import { pickStremioSubtitle } from '@/modules/extensionUtils.js'
import { abortError } from '@/modules/sandbox/sandbox.js'
import { scriptUrlCandidates } from '@/modules/sandbox/network.js'
import { providerRuntime } from './runtimesources.js'
import { providerScript } from './providerscript.js'
import {
  DESKTOP_PLATFORMS, normalizeNuvioManifest, nuvioCodeUrl, nuvioScrapersFor, nuvioMediaType, nuvioStreams, eachLimited,
  encodeProviderRef, decodeProviderRef, aniZipMediaIds
} from './providerutils.js'
import Debug from 'debug'

const debug = Debug('ui:nuvio')

/*
 * Nuvio provider repositories (a manifest.json listing "scrapers", each a JavaScript file with
 * getStreams(tmdbId, mediaType, season, episode)).
 *
 * The repository is one extension: searchResults gives the TMDB id Tsumi already knows (AniList entries through the
 * AniList -> TMDB mapping, like Stremio addons), extractEpisodes lists the TMDB episodes, and extractStreamUrl asks
 * every provider of the repository (minus the ones turned off in Settings) at once, in the module sandbox with the
 * globals Nuvio gives them (runtime/providers.js __tsumiNuvioCall). A provider's code is downloaded the first time
 * it is needed, then kept for the session.
 */

const PARALLEL_PROVIDERS = 6
const PROVIDER_TIMEOUT = 60000
// Once some streams are there, slower providers are not waited for after this long; nothing at all stops at the end.
const SOFT_DEADLINE = 20000
const HARD_DEADLINE = 90000

export function loadNuvioRepository ({ manifestUrl, manifest }) {
  const normalized = normalizeNuvioManifest(manifest, DESKTOP_PLATFORMS)
  if (!normalized.nuvioScrapers.length) {
    throw new Error(manifest.scrapers?.length ? 'None of the providers of this Nuvio repository runs on a computer' : 'This Nuvio repository lists no providers')
  }
  return { manifest: normalized, script: null, type: 'nuvio', url: manifestUrl, nuvio: { code: new Map() } }
}

/** Code of one provider, downloaded once per session (a failed download is tried again next time). */
function scraperCode (ext, scraper, getText) {
  const cached = ext.nuvio.code.get(scraper.id)
  if (cached) return cached
  const promise = (async () => {
    const candidates = scriptUrlCandidates(nuvioCodeUrl(scraper.filename, ext.url), ext.url)
    let lastError
    for (const url of candidates) {
      try {
        return await getText(url)
      } catch (error) {
        lastError = error
      }
    }
    throw new Error(`its code could not be downloaded (${lastError?.message || 'error'})`)
  })()
  ext.nuvio.code.set(scraper.id, promise)
  promise.catch(() => { if (ext.nuvio.code.get(scraper.id) === promise) ext.nuvio.code.delete(scraper.id) })
  return promise
}

/** TMDB ids of a title: the AniList -> TMDB mapping Stremio addons use, then ani.zip when that one has none (or is down). */
async function mediaIds (media) {
  const ids = resolveMediaIds(media)
  if (ids || !media || media.isTmdb || !Number.isInteger(Number(media.id))) return ids
  try {
    const { getAniMappings } = await import('@/modules/anime/anime.js')
    return aniZipMediaIds(media, await getAniMappings(media.id))
  } catch (error) {
    debug('ani.zip mapping failed', media.id, error)
    return null
  }
}

async function searchResults (ext, title, media) {
  const ids = await mediaIds(media)
  // Providers look titles up by TMDB id only: a title Tsumi cannot map to TMDB has no result here.
  if (!ids) return []
  return [{
    title: title || media?.title?.userPreferred || String(ids.tmdbId),
    image: media?.coverImage?.extraLarge || media?.coverImage?.medium || '',
    href: encodeProviderRef('nuvio', { tmdbId: ids.tmdbId, type: ids.tmdbType, season: ids.season, offset: ids.offset })
  }]
}

async function extractEpisodes (ext, href) {
  const ref = decodeProviderRef('nuvio', href)
  if (ref.type === 'movie') return [{ number: 1, title: 'Movie', href: encodeProviderRef('nuvio', { tmdbId: ref.tmdbId, type: 'movie' }) }]
  const details = await tmdbClient.getDetails(ref.tmdbId, 'tv')
  if (!details) throw new Error('TMDB has no episode list for this title')
  let episodes = []
  // Specials (season 0) are left out, like the episode lists Stremio addons get from TMDB.
  for (const season of (details.seasons || []).filter(season => season.season_number > 0)) {
    for (let episode = 1; episode <= (season.episode_count || 0); episode++) {
      episodes.push({ number: episode, season: season.season_number, title: '', href: encodeProviderRef('nuvio', { tmdbId: ref.tmdbId, type: 'tv', season: season.season_number, episode }) })
    }
  }
  // AniList entries are one season each: that season, numbered the way AniList does (after the mapping's offset).
  if (ref.season > 0) {
    const offset = Number(ref.offset) || 0
    const inSeason = episodes.filter(episode => episode.season === ref.season && episode.number > offset)
    if (inSeason.length) episodes = inSeason.map(episode => ({ ...episode, season: null, number: episode.number - offset }))
  }
  return episodes
}

async function extractStreamUrl (ext, href, { signal, run, getText }) {
  const ref = decodeProviderRef('nuvio', href)
  const disabled = (ext.key && settings.value.extensions?.[ext.key]?.disabledScrapers) || []
  const scrapers = nuvioScrapersFor(ext.manifest?.nuvioScrapers, ref.type, disabled)
  if (!scrapers.length) throw new Error(`No provider of this repository is turned on for ${ref.type === 'movie' ? 'movies' : 'shows'}`)

  const batch = new AbortController()
  const stop = () => batch.abort()
  signal?.addEventListener('abort', stop, { once: true })
  const answers = []
  const errors = []
  let found = 0
  const started = Date.now()
  let ticker
  const deadline = new Promise(resolve => {
    ticker = setInterval(() => {
      const elapsed = Date.now() - started
      if ((found > 0 && elapsed > SOFT_DEADLINE) || elapsed > HARD_DEADLINE) resolve()
    }, 500)
  })

  const input = { tmdbId: ref.tmdbId, season: ref.type === 'movie' ? null : ref.season, episode: ref.type === 'movie' ? null : ref.episode }
  const all = eachLimited(scrapers, PARALLEL_PROVIDERS, async (scraper, index) => {
    try {
      const code = await scraperCode(ext, scraper, getText)
      if (batch.signal.aborted) return
      const answer = await run(ext, providerScript(providerRuntime, code), '__tsumiNuvioCall', [
        { ...input, mediaType: nuvioMediaType(scraper, ref.type, input.season, input.episode) },
        { scraperId: scraper.id, settings: {} }
      ], { signal: batch.signal, timeout: PROVIDER_TIMEOUT })
      if (answer?.error) errors.push(`${scraper.name}: ${answer.error}`)
      answers[index] = { scraper, streams: answer?.streams || [] }
      found += nuvioStreams([answers[index]]).streams.length
    } catch (error) {
      if (!batch.signal.aborted) errors.push(`${scraper.name}: ${error?.message || error}`)
    }
  }, () => batch.signal.aborted)

  try {
    await Promise.race([all, deadline])
  } finally {
    clearInterval(ticker)
    signal?.removeEventListener('abort', stop)
    batch.abort() // providers still running are stopped
  }
  if (signal?.aborted) throw abortError()
  if (errors.length) debug('Providers failed', errors)

  const result = nuvioStreams(answers.filter(Boolean), list => pickStremioSubtitle(list, settings.value.subtitleLanguage))
  if (!result.streams.length) {
    throw new Error(errors.length ? `No streams found (${errors[0]})` : 'No streams found for this title')
  }
  return result
}

/**
 * @param {any} ext loaded repository (+ key)
 * @param {string} functionName
 * @param {any[]} args
 * @param {{ signal?: AbortSignal, run: Function, getText: (url: string) => Promise<string> }} options
 */
export async function callNuvioFunction (ext, functionName, args, options) {
  if (!ext?.nuvio) throw new Error('Nuvio repository not loaded')
  switch (functionName) {
    case 'searchResults': return searchResults(ext, args[0], args[1])
    case 'extractEpisodes': return extractEpisodes(ext, args[0])
    case 'extractStreamUrl': return extractStreamUrl(ext, args[0], options)
    default: throw new Error(`Nuvio repositories do not support ${functionName}`)
  }
}
