import { toast } from 'svelte-sonner'
import Debug from 'debug'
import { cache, cachedCopy } from '@/modules/cache.js'
import { settings } from '@/modules/settings.js'
import { library, libraryLists, saveEntries, saveLists } from '@/modules/library/store.js'
import { libraryKey, parseKey, createEntry, isEmpty, snapshotOf, tmdbInfo, applyEdit, applyWatched, applyProgress, applyRewatch, withInfo, newEpisodes, needsInfo, nextEpisode, seasonEpisode, mediaOf, sanitizeEntry, listName, titleOf, STATUS_NAMES } from '@/modules/library/logic.js'

const debug = Debug('ui:library')

// Movies & series library: what the pages do with it (watch later, list editor, progress of the player, favourites,
// custom lists) and the TMDB data of its titles (episode counts, next episode, posters of the titles of a tracker).
// Rules in logic.js, storage in store.js, trackers in sync.js. iOS: ios-native/Tsumi/Services/LibraryStore.swift.

// Loaded on first use, not imported: tmdb.js loaded before anilist.js leaves the app blank (see moviealerts.js).
const tmdb = () => import('@/modules/tmdb.js').then(module => module.tmdbClient)

/**
 * @typedef {import('./logic.js').LibraryEntry} LibraryEntry
 * @typedef {{ media: any, info: import('./logic.js').ShowInfo | null, next: import('./logic.js').NextEpisode | null }} Title
 */

/**
 * Called on each change made by the user (or the player): the trackers are told (sync.js). Not on what comes from them.
 * @type {Set<(before: LibraryEntry | null, after: LibraryEntry | null) => void>}
 */
export const libraryEdits = new Set()

/** Movies and shows of TMDB have their list here, anime have theirs on AniList or MyAnimeList. */
export function isTrackable (media) {
  return !!libraryKey(media)
}

/**
 * @param {any} media
 * @param {Record<string, LibraryEntry>} [entries] `$library`, to follow the changes
 * @returns {LibraryEntry | undefined}
 */
export function entryOf (media, entries = library.value) {
  const key = libraryKey(media)
  return key ? entries[key] : undefined
}

/** YYYY-MM-DD of the local day. */
export function today (date = new Date()) {
  return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, '0')}-${String(date.getDate()).padStart(2, '0')}`
}

/**
 * @param {string} title
 * @param {string} description
 * @param {'success' | 'warning'} [kind]
 */
function notify (title, description, kind = 'success') {
  const { toasts } = settings.value
  if (!toasts.includes('All') && !toasts.includes(kind === 'success' ? 'Successes' : 'Warnings')) return
  toast[kind](title, { description, duration: 6000 })
}

/** "Title / Status / Episode / Your Score", as the toasts of the anime list. */
export function describe (entry) {
  const lines = [`Title: ${titleOf(entry)}`]
  if (entry.status) lines.push(`Status: ${STATUS_NAMES[entry.status]}`)
  if (entry.type === 'tv' && entry.progress) lines.push(`Episode: ${entry.progress} / ${entry.total || '?'}`)
  if (entry.score) lines.push(`Your Score: ${entry.score}`)
  return lines.join('\n')
}

/**
 * The entry of a media, or a new one. The media data of the entry is brought up to date with it.
 * @returns {LibraryEntry}
 */
function current (media) {
  const key = libraryKey(media)
  if (!key) throw new Error('Not a movie or a show of TMDB')
  const source = cachedCopy(media) || media
  const entry = library.value[key]
  if (!entry) return createEntry(key, source, Date.now())
  return { ...entry, media: { ...entry.media, ...Object.fromEntries(Object.entries(snapshotOf(source)).filter(([, value]) => value != null)) } }
}

/**
 * Saves a change of the user. An entry with nothing left in it is forgotten.
 * @param {LibraryEntry} after
 * @returns {LibraryEntry | null}
 */
function commit (after) {
  const before = library.value[after.key] || null
  const kept = isEmpty(after) ? null : after
  if (!kept && !before) return null
  saveEntries(kept ? [kept] : [], kept ? [] : [after.key])
  for (const listener of libraryEdits) {
    try {
      listener(before, kept)
    } catch (error) {
      debug('A library listener failed', error)
    }
  }
  if (kept && !kept.infoAt) refreshTitles([kept.key])
  return kept
}

/** The entry with the episode counts of its show: they decide when it is completed. Unchanged when TMDB is not reachable. */
async function withCounts (entry) {
  if (entry.type !== 'tv' || (entry.infoAt && !needsInfo(entry, Date.now(), today()))) return entry
  const title = await Promise.race([loadTitle(entry.key).catch(() => null), new Promise(resolve => setTimeout(resolve, 6_000, null))])
  // The entry can have changed while TMDB answered.
  return title ? withTitle({ ...entry, ...library.value[entry.key] }, title) : entry
}

/**
 * List editor: status, progress, score...
 * @param {any} media
 * @param {Partial<LibraryEntry>} edit
 */
export async function editEntry (media, edit) {
  let entry = current(media)
  if (edit.status === 'COMPLETED' || edit.progress) entry = await withCounts(entry)
  const saved = commit(applyEdit(entry, edit, Date.now()))
  if (saved) notify('List Updated', describe(saved))
  return saved
}

/**
 * Takes a title off the list. It stays a favourite and in its custom lists.
 * @param {any} media
 */
export function removeEntry (media) {
  const entry = current(media)
  commit(applyEdit(entry, { status: null, score: 0, repeat: 0 }, Date.now()))
  notify('List Updated', `${titleOf(entry)} has been deleted from your list.`, 'warning')
}

/**
 * "Watch Later" button: plans the title, or takes it off the list when it was only planned.
 * @param {any} media
 * @returns {boolean} whether it is now planned
 */
export function toggleWatchLater (media) {
  if (entryOf(media)?.status === 'PLANNING') {
    removeEntry(media)
    return false
  }
  const saved = commit(applyEdit(current(media), { status: 'PLANNING' }, Date.now()))
  notify('Added to Watch Later', titleOf(saved))
  return true
}

/**
 * An episode (or the movie) was watched in the player.
 * @param {{ media: any, episode?: any, failed?: boolean }} filemedia
 * @returns {Promise<{ status: string, reason?: string }>} as Helper.updateEntry
 */
export async function recordWatched ({ media, episode, failed }) {
  if (failed || !isTrackable(media)) return { status: 'skipped', reason: 'media not identified' }
  const entry = await withCounts(current(media))
  const next = applyWatched(entry, Number(episode) || (entry.type === 'movie' ? 1 : 0), Date.now())
  if (next === entry) return { status: 'unchanged' }
  const saved = commit(next)
  notify('List Updated', describe(saved))
  window.dispatchEvent(new CustomEvent('notification-read', { detail: { id: media.id, episode: saved.progress, episodes: saved.total || 1 } }))
  return { status: 'saved' }
}

/**
 * Marks the episodes watched up to one, or unwatched after it (0: none watched).
 * @param {any} media
 * @param {number} progress
 */
export async function setProgress (media, progress) {
  const entry = await withCounts(current(media))
  const next = applyProgress(entry, progress, Date.now())
  if (next === entry) return
  notify('List Updated', describe(commit(next)))
}

/**
 * Episodes counted across the seasons → season and number of TMDB (a season can keep counting from the last one).
 * @param {LibraryEntry} entry
 * @param {number[]} episodes
 * @returns {Promise<{ season: number, number: number }[]>}
 */
export async function tmdbNumbers (entry, episodes) {
  if (entry?.type !== 'tv') return []
  const places = episodes.map(episode => seasonEpisode(entry.seasons, episode)).filter(Boolean)
  if (!places.length) return []
  const client = await tmdb()
  const tables = new Map()
  for (const { season } of places) {
    if (!tables.has(season)) tables.set(season, await client.getSeasonEpisodes(entry.id, season).catch(() => []))
  }
  return places.map(({ season, number }) => ({ season, number: tables.get(season)?.[number - 1]?.episode ?? number }))
}

/**
 * The episode "Watch Now" plays: the one after the progress, the first one of a title not started. A completed title
 * starts over ("Rewatch Now").
 * @param {any} media
 * @returns {Promise<number | { number: number, season: number, localEpisode: number }>}
 */
export async function episodeToPlay (media) {
  let entry = entryOf(media)
  if (!entry?.status) return 1
  if (entry.status === 'COMPLETED') entry = commit(applyRewatch(current(media), Date.now()))
  const number = nextEpisode(entry)
  const timeout = new Promise(resolve => setTimeout(resolve, 4_000, []))
  const [place] = await Promise.race([tmdbNumbers(entry, [number]).catch(() => []), timeout])
  return place ? { number, season: place.season, localEpisode: place.number } : number
}

/**
 * @param {any} media
 * @returns {boolean} whether it is now a favourite
 */
export function toggleFavourite (media) {
  const entry = current(media)
  return !!commit({ ...entry, favourite: !entry.favourite })?.favourite
}

// Custom lists

/**
 * @param {any} media
 * @param {string} name
 * @returns {boolean} whether the title is now in the list
 */
export function toggleInList (media, name) {
  const entry = current(media)
  const lists = entry.lists.includes(name) ? entry.lists.filter(other => other !== name) : [...entry.lists, name]
  commit({ ...entry, lists })
  return lists.includes(name)
}

/**
 * @param {string} name
 * @returns {string} the name of the new list, '' when it cannot be used
 */
export function createList (name) {
  const clean = listName(name, libraryLists.value)
  if (clean) saveLists([...libraryLists.value, clean])
  return clean
}

/** @returns {string} the new name, '' when it cannot be used */
export function renameList (from, to) {
  const clean = listName(to, libraryLists.value.filter(name => name !== from))
  if (!clean || clean === from) return clean
  saveLists(libraryLists.value.map(name => (name === from ? clean : name)))
  saveEntries(Object.values(library.value).filter(entry => entry.lists.includes(from)).map(entry => ({ ...entry, lists: entry.lists.map(name => (name === from ? clean : name)) })))
  return clean
}

/** The titles of the list stay in the library when they are on another list. */
export function deleteList (name) {
  saveLists(libraryLists.value.filter(other => other !== name))
  const without = Object.values(library.value).filter(entry => entry.lists.includes(name)).map(entry => ({ ...entry, lists: entry.lists.filter(other => other !== name) }))
  saveEntries(without.filter(entry => !isEmpty(entry)), without.filter(isEmpty).map(entry => entry.key))
}

// TMDB data

/**
 * @param {string} key
 * @returns {Promise<Title | null>} null when TMDB does not have the title any more
 */
async function loadTitle (key) {
  const { type, id } = parseKey(key)
  const client = await tmdb()
  let data
  try {
    // After what the pages ask for.
    data = await client.handleRequest.withOptions({ priority: 8 }, `/${type}/${id}`)
  } catch (error) {
    if (error?.status === 404) return null
    throw error
  }
  const media = client.normalizeMedia({ ...data, media_type: type, genre_ids: (data.genres || []).map(genre => genre.id) })
  const duration = data.runtime || data.episode_run_time?.[0] || data.last_episode_to_air?.runtime || null
  const release = type === 'movie' && data.release_date > today() ? data.release_date : null
  return {
    // A title matched with an anime since keeps its own id here.
    media: snapshotOf({ ...media, id: `tmdb-${id}`, ...(duration ? { duration } : {}), logo: media.logo || undefined }),
    info: type === 'tv' ? tmdbInfo(data) : null,
    next: release ? { episode: 1, season: 0, number: 0, date: release } : null
  }
}

/**
 * @param {LibraryEntry} entry
 * @param {Title} title
 * @returns {LibraryEntry}
 */
export function withTitle (entry, { media, info, next }) {
  const filled = { ...entry, media: { ...entry.media, ...Object.fromEntries(Object.entries(media).filter(([, value]) => value != null)) } }
  return info ? withInfo(filled, info, Date.now()) : { ...filled, next, infoAt: Date.now() }
}

/**
 * Reads titles on TMDB, a few at a time.
 * @param {string[]} keys
 * @param {(key: string, title: Title | null | undefined) => void} onTitle null: not on TMDB, undefined: no answer
 */
export async function loadTitles (keys, onTitle) {
  const queue = [...new Set(keys)]
  const worker = async () => {
    while (queue.length) {
      const key = queue.shift()
      let title
      try {
        title = await loadTitle(key)
      } catch (error) {
        debug('TMDB did not answer for', key, error?.status || error)
      }
      onTitle(key, title)
    }
  }
  await Promise.all(Array.from({ length: Math.min(4, queue.length) }, worker))
}

const refreshing = new Set()
/**
 * Brings titles of the library up to date with TMDB, and notifies the new episodes of the shows being watched.
 * @param {string[]} keys
 */
export async function refreshTitles (keys) {
  const wanted = keys.filter(key => !refreshing.has(key))
  if (!wanted.length) return
  for (const key of wanted) refreshing.add(key)
  /** @type {Map<string, Title>} */
  const loaded = new Map()
  const save = () => {
    const entries = []
    for (const [key, title] of loaded) {
      const entry = library.value[key]
      if (!entry) continue
      if (title.info) notifyEpisodes(entry, title.info)
      entries.push(withTitle(entry, title))
    }
    loaded.clear()
    saveEntries(entries)
  }
  try {
    await loadTitles(wanted, (key, title) => {
      if (title) loaded.set(key, title)
      if (loaded.size >= 20) save()
    })
    save()
  } finally {
    for (const key of wanted) refreshing.delete(key)
  }
}

/**
 * @param {LibraryEntry} entry
 * @param {import('./logic.js').ShowInfo} info
 */
function notifyEpisodes (entry, info) {
  if (!settings.value.libraryNotify || !['CURRENT', 'COMPLETED'].includes(entry.status)) return
  const count = newEpisodes(entry, info)
  if (!count) return
  const latest = seasonEpisode(info.seasons, info.aired)
  const [media] = mediasOf([entry]) // cached: the notification can play the episode
  const id = media.id
  const link = `tsumi://anime/${id}`
  window.dispatchEvent(new CustomEvent('notification-app', {
    detail: {
      id,
      title: titleOf(entry),
      message: count > 1 ? `${count} new episodes are out, up to season ${latest?.season} episode ${latest?.number}!` : `Season ${latest?.season} episode ${latest?.number} is out!`,
      icon: media.coverImage?.medium || media.coverImage?.extraLarge,
      iconXL: media.coverImage?.extraLarge,
      heroImg: media.bannerImage,
      timestamp: Math.floor(Date.now() / 1000),
      format: 'TV',
      episode: info.aired,
      release: 'episode',
      click_action: 'VIEW',
      button: [{ text: 'View Series', activation: link }],
      activation: { type: 'protocol', launch: link }
    }
  }))
}

const FIRST_CHECK_DELAY = 25_000
const CHECK_INTERVAL = 60 * 60 * 1000

/** Titles whose TMDB data is missing or old. */
export function refreshLibrary () {
  const now = Date.now()
  const day = today()
  return refreshTitles(Object.values(library.value).filter(entry => needsInfo(entry, now, day)).map(entry => entry.key))
}

let started = false
/** Starts the regular checks (App.svelte). */
export function startLibrary () {
  if (started) return
  started = true
  setTimeout(refreshLibrary, FIRST_CHECK_DELAY)
  setInterval(refreshLibrary, CHECK_INTERVAL)
}

/**
 * Media of library titles for the cards. They join the media cache, which the cards and the details follow.
 * @param {LibraryEntry[]} entries
 */
export function mediasOf (entries) {
  const medias = entries.map(mediaOf)
  const missing = medias.filter(media => {
    const cached = cachedCopy(media)
    // Also a title cached before TMDB gave its poster (an imported one): its entry knows more by now.
    return !cached || (!cached.coverImage?.extraLarge && !!media.coverImage?.extraLarge)
  })
  if (missing.length) cache.updateMedia(missing)
  return medias.map(media => cachedCopy(media) || media)
}

/**
 * Media of a library title opened from its id (a notification, a link), null when it is not in the library.
 * @param {string} id "tmdb-<id>"
 * @param {string} [format] 'MOVIE' or 'TV', a movie and a show can share an id
 */
export function libraryMedia (id, format) {
  const number = String(id).replace(/^tmdb-/, '')
  const entry = (format !== 'MOVIE' && library.value[`tv-${number}`]) || (format !== 'TV' && library.value[`movie-${number}`])
  return entry ? mediasOf([entry])[0] : null
}

// Backup (Settings > Trackers)

/** The library as text, to save in a file. */
export function exportLibrary () {
  return JSON.stringify({ app: 'tsumi', type: 'library', version: 1, exportedAt: new Date().toISOString(), lists: libraryLists.value, entries: Object.values(library.value) }, null, 2)
}

/**
 * Adds a backup to the library. A title already here keeps the most recent of the two entries.
 * @param {string} text
 * @returns {number} titles added or updated, -1 when the file is not a library
 */
export function importLibrary (text) {
  let data
  try {
    data = JSON.parse(text)
  } catch {}
  if (data?.app !== 'tsumi' || data.type !== 'library' || !Array.isArray(data.entries)) return -1
  const now = Date.now()
  const entries = data.entries.map(entry => sanitizeEntry(entry, now)).filter(entry => entry && !(library.value[entry.key]?.updatedAt >= entry.updatedAt))
  const lists = [...libraryLists.value]
  for (const name of [...(Array.isArray(data.lists) ? data.lists : []), ...entries.flatMap(entry => entry.lists)]) {
    const clean = listName(name, lists)
    if (clean) lists.push(clean)
  }
  saveLists(lists)
  // A list written with another case is the one that is already here.
  const known = new Map(lists.map(name => [name.toLowerCase(), name]))
  saveEntries(entries.map(entry => ({ ...entry, lists: [...new Set(entry.lists.map(name => known.get(listName(name, []).toLowerCase())).filter(Boolean))] })))
  refreshLibrary()
  return entries.length
}
