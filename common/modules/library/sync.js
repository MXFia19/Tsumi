import { writable } from 'simple-store-svelte'
import { derived } from 'svelte/store'
import Debug from 'debug'
import { settings } from '@/modules/settings.js'
import { tmdbClient } from '@/modules/tmdb.js'
import { traktStatus, traktConnected, traktRequest } from '@/modules/sync/trakt.js'
import { simklStatus, simklConnected, simklRequest } from '@/modules/sync/simkl.js'
import { mdblistStatus, mdblistConnected, mdblistRequest } from '@/modules/sync/mdblist.js'
import { simklWriteLocked } from '@/modules/sync/scrobbletargets.js'
import { playbackSync } from '@/modules/sync/session.js'
import { library, saveEntries, getMeta, setMeta } from '@/modules/library/store.js'
import { libraryEdits, loadTitles, refreshLibrary, tmdbNumbers, withTitle } from '@/modules/library/library.js'
import { isEmpty, libraryKey, parseKey } from '@/modules/library/logic.js'
import { emptyBuckets, withTraktRows, withMdblistWatched, withMdblistRows, withSimklRows, simklUnresolved, withoutRemovedSimkl, remoteState, changedKeys, removedKeys, suspiciousRemovals, mergeState, trackerEntry, pendingOf, mergePending, fullPending, operations, hasOperations, requestsFor, withSent } from '@/modules/library/syncplan.js'

const debug = Debug('ui:library-sync')

// Movies & series library ↔ Trakt, Simkl and MDBList (rules in syncplan.js, accounts in modules/sync). A tracker is read
// after a change in Tsumi, every quarter of an hour and when it is connected: one request tells whether anything
// changed. Only what is changed in Tsumi is sent; "Send my library" of the settings sends everything.
// Titles matched with an anime stay on AniList / MyAnimeList. iOS: ios-native/Tsumi/Services/LibrarySync.swift.

const FIRST_SYNC_DELAY = 40_000
const SYNC_INTERVAL = 15 * 60 * 1000
const EDIT_DELAY = 4_000
/** While the edited title plays: its scrobble marks it watched, sent here only if that failed. */
const PLAYING_DELAY = 2 * 60 * 1000
const SIMKL_LOCK = 21_000
const MAX_ATTEMPTS = 5

/**
 * @typedef {import('./syncplan.js').TrackerId} TrackerId
 * @typedef {import('./syncplan.js').Buckets} Buckets
 * @typedef {import('./syncplan.js').Pending} Pending
 * @typedef {{ user: string, activities: any, buckets: Buckets, at: number, resolved?: Record<string, string | null> }} TrackerState
 * @typedef {{ name: string, setting: string, scrobbles: string, store: any, connected: () => boolean, request: (method: any, path: string, body?: any) => Promise<{ status: number, data: any } | null>, pull: (state: TrackerState) => Promise<Pick<TrackerState, 'activities' | 'buckets' | 'resolved'>> }} Tracker
 */

/**
 * Simkl first: its lists are chosen by the user, those of the two others are deduced from the history.
 * @type {Record<TrackerId, Tracker>}
 */
const TRACKERS = {
  simkl: { name: 'Simkl', setting: 'simklLibrary', scrobbles: 'simklScrobble', store: simklStatus, connected: simklConnected, request: simklRequest, pull: pullSimkl },
  trakt: { name: 'Trakt', setting: 'traktLibrary', scrobbles: 'traktScrobble', store: traktStatus, connected: traktConnected, request: traktRequest, pull: pullTrakt },
  mdblist: { name: 'MDBList', setting: 'mdblistLibrary', scrobbles: 'mdblistScrobble', store: mdblistStatus, connected: mdblistConnected, request: mdblistRequest, pull: pullMdblist }
}
const IDS = /** @type {TrackerId[]} */ (Object.keys(TRACKERS))

/**
 * State of each tracker for the settings: `at` is the last complete sync, `pending` the titles waiting to be sent.
 * @type {import('simple-store-svelte').Writable<Record<TrackerId, { busy: boolean, text: string, error: string, at: number, pending: number }>>}
 */
export const librarySync = writable(/** @type {any} */ (Object.fromEntries(IDS.map(id => [id, { busy: false, text: '', error: '', at: getMeta(`tracker:${id}`)?.at || 0, pending: Object.keys(getMeta(`pending:${id}`) || {}).length }]))))

/** Trackers the library is synced with: connected, and not turned off in the settings. */
export const libraryTrackers = derived([settings, ...IDS.map(id => TRACKERS[id].store)], () => IDS.filter(active))

const report = (id, change) => librarySync.update(all => ({ ...all, [id]: { ...all[id], ...change } }))

/** @param {TrackerId} id */
function active (id) {
  return TRACKERS[id].connected() && settings.value[TRACKERS[id].setting] !== false
}

/** @returns {Record<string, Pending & { attempts?: number }>} */
const pendingFor = (id) => getMeta(`pending:${id}`) || {}

function savePending (id, pending) {
  setMeta(`pending:${id}`, pending)
  report(id, { pending: Object.keys(pending).length })
}

/** Anime have their list on AniList or MyAnimeList. */
const isAnime = (key) => !!tmdbClient.tmdbToAnilist[key]

/** @param {TrackerId} id */
async function call (id, method, path, body) {
  const tracker = TRACKERS[id]
  for (let attempt = 0; ; attempt++) {
    const res = await tracker.request(method, path, body)
    if (id === 'simkl' && method === 'POST' && res && attempt < 3 && simklWriteLocked(res.status, res.data)) {
      await new Promise(resolve => setTimeout(resolve, SIMKL_LOCK))
      continue
    }
    return res || { status: 0, data: null }
  }
}

function failure (id, status) {
  const { name } = TRACKERS[id]
  if (!status) return new Error(`${name} did not answer.`)
  if (status === 401 || status === 403) return new Error(`${name} refused the connection, connect the account again.`)
  if (status === 429) return new Error(`${name} asks to wait before the next sync.`)
  return new Error(`${name} answered with an error (${status}).`)
}

const isObject = (data) => !!data && typeof data === 'object' && !Array.isArray(data)

/**
 * @param {TrackerId} id
 * @param {string} path
 * @param {(data: any) => boolean} [valid] an answer that is not one (Wi-Fi sign-in page, cut answer) must not be taken for an empty list
 */
async function get (id, path, valid = () => true) {
  const { status, data } = await call(id, 'GET', path)
  if (status !== 200) throw failure(id, status)
  if (!valid(data)) throw failure(id, 0)
  return data
}

// Trakt

/** Every page of a Trakt answer. Trakt may send smaller pages than asked: an empty or repeated page is the end. */
async function traktPages (path, limit = 250) {
  const rows = []
  const seen = new Set()
  for (let page = 1; page <= 400; page++) {
    const data = await get('trakt', `${path}${path.includes('?') ? '&' : '?'}page=${page}&limit=${limit}`, Array.isArray)
    const fresh = data.filter(row => {
      const key = (row?.movie || row?.show)?.ids?.trakt
      if (!key || seen.has(key)) return false
      seen.add(key)
      return true
    })
    if (!fresh.length) break
    rows.push(...fresh)
  }
  return rows
}

/** @param {TrackerState} state */
async function pullTrakt (state) {
  const activities = await get('trakt', '/sync/last_activities', isObject)
  const before = state.activities
  const moved = (read) => !before || read(before) !== read(activities)
  let { buckets } = state
  const update = async (bucket, type, read, path, limit) => {
    if (moved(read)) buckets = withTraktRows(buckets, bucket, type, await traktPages(path, limit))
  }
  await update('watched', 'movie', a => a.movies?.watched_at, '/sync/watched/movies')
  await update('watched', 'tv', a => a.episodes?.watched_at, '/sync/watched/shows?extended=progress', 100)
  await update('planned', 'movie', a => a.movies?.watchlisted_at, '/sync/watchlist/movies/rank/asc')
  await update('planned', 'tv', a => a.shows?.watchlisted_at, '/sync/watchlist/shows/rank/asc')
  await update('rated', 'movie', a => a.movies?.rated_at, '/sync/ratings/movies')
  await update('rated', 'tv', a => a.shows?.rated_at, '/sync/ratings/shows')
  await update('dropped', 'tv', a => a.shows?.dropped_at || a.shows?.hidden_at, '/users/hidden/dropped?type=show')
  return { activities, buckets }
}

// MDBList

/** Every page of a MDBList answer, its lists joined. */
async function mdblistPages (path, limit = 1000) {
  /** @type {{ movies: any[], shows: any[], episodes: any[] }} */
  const all = { movies: [], shows: [], episodes: [] }
  let offset = 0
  for (let page = 0; page < 400; page++) {
    const data = await get('mdblist', `${path}?limit=${limit}&offset=${offset}`, isObject)
    let count = 0
    for (const name of /** @type {const} */ (['movies', 'shows', 'episodes'])) {
      const rows = Array.isArray(data?.[name]) ? data[name] : []
      all[name].push(...rows)
      count += rows.length
    }
    if (!data?.pagination?.has_more || !count) break
    offset += data.pagination.limit || limit
  }
  return all
}

/** @param {TrackerState} state */
async function pullMdblist (state) {
  const activities = await get('mdblist', '/sync/last_activities', isObject)
  const before = state.activities
  const moved = (...fields) => !before || fields.some(field => before[field] !== activities?.[field])
  let { buckets } = state
  if (moved('watched_at', 'episode_watched_at', 'season_watched_at')) buckets = withMdblistWatched(buckets, await mdblistPages('/sync/watched'))
  if (moved('watchlisted_at')) buckets = withMdblistRows(buckets, 'planned', await mdblistPages('/watchlist/items'))
  if (moved('rated_at')) buckets = withMdblistRows(buckets, 'rated', await mdblistPages('/sync/ratings'))
  if (moved('dropped_at')) buckets = withMdblistRows(buckets, 'dropped', await mdblistPages('/sync/dropped'))
  return { activities, buckets }
}

// Simkl

const SIMKL_LISTS = ['watching', 'plantowatch', 'hold', 'completed', 'dropped', 'notinteresting']

/** @param {TrackerState} state */
async function pullSimkl (state) {
  // Read before the items: a later change is then seen by the next sync.
  const activities = await get('simkl', '/sync/activities', isObject)
  const before = state.activities
  let { buckets } = state
  const resolved = { ...state.resolved }
  if (before && before.all === activities?.all) return { activities, buckets, resolved }
  const since = before?.all ? `date_from=${encodeURIComponent(before.all)}` : ''
  for (const [type, name, block] of /** @type {['movie' | 'tv', 'movies' | 'shows', string][]} */ ([['tv', 'shows', 'tv_shows'], ['movie', 'movies', 'movies']])) {
    const moved = (...fields) => !before || fields.some(field => before[block]?.[field] !== activities?.[block]?.[field])
    const rows = []
    if (moved(...SIMKL_LISTS)) rows.push(...((await get('simkl', `/sync/all-items/${name}${since ? `?${since}` : ''}`))?.[name] || []))
    if (before && moved('rated_at')) rows.push(...((await get('simkl', `/sync/ratings/${name}?${since}`))?.[name] || []))
    await resolveImdb(simklUnresolved(rows, type), type, resolved)
    buckets = withSimklRows(buckets, type, rows, resolved)
    if (before && moved('removed_from_list')) {
      const ids = await get('simkl', `/sync/all-items/${name}?extended=simkl_ids_only`)
      const other = name === 'movies' ? 'shows' : 'movies'
      // Only this type was asked: the items of the other one stay.
      buckets = withoutRemovedSimkl(buckets, /** @type {any} */ ({ [name]: ids?.[name] || [], [other]: simklRows(buckets, other) }))
    }
  }
  return { activities, buckets, resolved }
}

/** The known items of a type, as withoutRemovedSimkl reads them. */
function simklRows (buckets, name) {
  const type = name === 'movies' ? 'movie' : 'tv'
  return Object.entries(buckets.items).filter(([key]) => key.startsWith(`${type}-`)).map(([, { simkl }]) => ({ [type === 'movie' ? 'movie' : 'show']: { ids: { simkl } } }))
}

/** Simkl does not know the TMDB id of every title: found on TMDB by their IMDb id. */
async function resolveImdb (imdbIds, type, resolved) {
  for (const imdb of new Set(imdbIds)) {
    if (imdb in resolved) continue
    try {
      const data = await tmdbClient.handleRequest(`/find/${imdb}`, { external_source: 'imdb_id' })
      const found = (type === 'movie' ? data?.movie_results : data?.tv_results)?.[0]?.id
      resolved[imdb] = found ? `${type}-${found}` : null
    } catch (error) {
      debug('TMDB find failed', imdb, error?.status || error)
    }
  }
}

// Tracker → library

/**
 * @param {TrackerId} id
 * @param {Buckets} before
 * @param {Buckets} after
 */
async function applyChanges (id, before, after) {
  let keys = changedKeys(before, after).filter(key => !isAnime(key))
  const removed = removedKeys(before, after, keys)
  const known = new Set([before.watched, before.planned, before.items].flatMap(Object.keys)).size
  if (suspiciousRemovals(removed.length, known)) {
    debug(`${TRACKERS[id].name}: ${removed.length} of ${known} titles missing from the answer, they are kept`)
    const gone = new Set(removed)
    keys = keys.filter(key => !gone.has(key))
  }
  let done = 0
  let failed = 0
  for (let i = 0; i < keys.length; i += 40) {
    const slice = keys.slice(i, i + 40)
    /** @type {Map<string, any>} */
    const titles = new Map()
    // The progress of a show needs its episode counts, a new title its poster.
    await loadTitles(slice.filter(key => !library.value[key]?.infoAt), (key, title) => titles.set(key, title))
    const now = Date.now()
    const pending = pendingFor(id)
    const saved = []
    const forgotten = []
    for (const key of slice) {
      const entry = library.value[key]
      const title = titles.get(key)
      if (titles.has(key) && !title) {
        if (title === undefined && key.startsWith('tv-')) failed++
        if (title === null || key.startsWith('tv-')) continue // not on TMDB, or read again by the next sync
      }
      const known = entry || trackerEntry(key, after.titles[key], now)
      const base = title ? withTitle(known, title) : known
      const next = mergeState(base, remoteState(before, key), remoteState(after, key), { pending: pending[key], now, isNew: !entry })
      if (isEmpty(next)) {
        if (entry) forgotten.push(key)
      } else if (next !== entry) saved.push(next)
    }
    saveEntries(saved, forgotten)
    done += slice.length
    if (keys.length > 40) report(id, { text: `${done} / ${keys.length} titles` })
  }
  if (failed) throw new Error(`TMDB did not answer for ${failed} ${failed === 1 ? 'title' : 'titles'}, the sync starts again later.`)
}

// Library → tracker

/** Episode in the player for a title whose scrobble goes to this tracker, 0 when there is none. */
function playingEpisode (id, key) {
  const item = playbackSync.item
  return item && settings.value[TRACKERS[id].scrobbles] && libraryKey(item.media) === key ? item.episode : 0
}

/** Date given to the tracker: that of the change, or of the entry for "Send my library". */
function changeDate (entry, pending) {
  if (pending.at) return new Date(pending.at).toISOString()
  const { year, month, day } = entry?.completedAt || {}
  return new Date(year && month && day ? new Date(year, month - 1, day, 12).getTime() : entry?.updatedAt || Date.now()).toISOString()
}

/**
 * @param {TrackerId} id
 * @param {TrackerState} state
 * @returns {Promise<TrackerState>}
 */
async function sendChanges (id, state) {
  const { name } = TRACKERS[id]
  const pending = pendingFor(id)
  /** @type {import('./syncplan.js').Change[]} */
  const changes = []
  const settled = new Set()
  for (const [key, change] of Object.entries(pending)) {
    const entry = library.value[key] || null
    const playing = playingEpisode(id, key)
    const ops = isAnime(key) ? {} : operations(id, entry, remoteState(state.buckets, key), change, { playing })
    // What the player is about to scrobble is checked again once it is over.
    if (!playing) settled.add(key)
    else schedule(PLAYING_DELAY)
    if (!hasOperations(ops)) continue
    changes.push({ key, ...parseKey(key), ops, at: changeDate(entry, change), watch: await tmdbNumbers(entry, ops.watch || []), unwatch: await tmdbNumbers(entry, ops.unwatch || []) })
  }
  const refused = new Set()
  const requests = requestsFor(id, changes)
  for (const [index, request] of requests.entries()) {
    if (requests.length > 3) report(id, { text: `Sending ${index + 1} / ${requests.length}` })
    const { status, data } = await call(id, 'POST', request.path, request.body)
    if (status >= 200 && status < 300) {
      state = { ...state, buckets: withSent(state.buckets, id, changes.filter(change => request.keys.includes(change.key)), request.kind, Date.now()) }
      setMeta(`tracker:${id}`, state)
      continue
    }
    debug(`${name} refused ${request.path}`, status, data?.error)
    if (!status || status === 401 || status === 403 || status === 429 || status >= 500) throw failure(id, status)
    if (status === 420) report(id, { error: `Your ${name} watchlist is full: the last titles could not be added.` })
    else for (const key of request.keys) refused.add(key)
  }
  const left = { ...pendingFor(id) }
  for (const key of settled) {
    if (left[key] !== pending[key]) continue // changed again meanwhile
    const attempts = (pending[key].attempts || 0) + 1
    if (refused.has(key) && attempts < MAX_ATTEMPTS) left[key] = { ...pending[key], attempts }
    else delete left[key]
  }
  savePending(id, left)
  return state
}

// Running

/** @param {TrackerId} id */
async function syncTracker (id) {
  const tracker = TRACKERS[id]
  report(id, { busy: true, error: '', text: 'Reading the changes' })
  try {
    if (!await tmdbClient.animeMapLoaded()) throw new Error('The list of anime could not be loaded, the sync starts again later.')
    const user = tracker.store.value.user || ''
    /** @type {TrackerState} */
    let state = getMeta(`tracker:${id}`)
    if (!state || (user && state.user && user !== state.user)) {
      if (state) savePending(id, {}) // another account
      state = { user, activities: null, buckets: emptyBuckets(), at: 0 }
    }
    const answer = await tracker.pull(state)
    await applyChanges(id, state.buckets, answer.buckets)
    state = { ...state, ...answer, user: user || state.user, at: Date.now() }
    setMeta(`tracker:${id}`, state)
    await sendChanges(id, state)
    report(id, { busy: false, text: '', at: state.at })
  } catch (error) {
    debug(`${tracker.name} sync failed`, error)
    report(id, { busy: false, text: '', error: error?.message || `${tracker.name} sync failed.` })
  }
}

/** @type {Promise<void> | null} */
let running = null
/** @type {Set<TrackerId>} */
const waiting = new Set()

/**
 * Syncs the library with a tracker, or with every connected one. One at a time.
 * @param {TrackerId} [only]
 */
export function syncLibrary (only) {
  for (const id of only ? [only] : IDS) {
    if (active(id)) waiting.add(id)
  }
  running ||= (async () => {
    while (waiting.size) {
      const id = IDS.find(id => waiting.has(id))
      waiting.delete(id)
      if (active(id)) await syncTracker(id)
    }
    // Posters and episode counts still missing.
    refreshLibrary()
  })().finally(() => { running = null })
  return running
}

/**
 * Sends every title of the library to a tracker. What it already knows is left out.
 * @param {TrackerId} id
 */
export function sendLibrary (id) {
  if (!active(id)) return Promise.resolve()
  const pending = { ...pendingFor(id) }
  for (const entry of Object.values(library.value)) {
    if (!isAnime(entry.key)) pending[entry.key] = { ...mergePending(fullPending(entry), pending[entry.key] || fullPending(entry)), at: 0 } // the dates of the entries
  }
  savePending(id, pending)
  return syncLibrary(id)
}

let timer = null
let timerAt = 0
/** A sync in `delay` ms, or the one already planned when it is sooner. */
function schedule (delay) {
  const at = Date.now() + delay
  if (timer && timerAt <= at) return
  clearTimeout(timer)
  timerAt = at
  timer = setTimeout(() => {
    timer = null
    if (navigator.onLine) syncLibrary()
  }, delay)
}

/** Keeps what a tracker has to be told, then syncs shortly after. */
function onEdit (before, after) {
  const key = (after || before)?.key
  const change = pendingOf(before, after, Date.now())
  if (!change || !key || isAnime(key)) return
  let told = false
  for (const id of IDS) {
    if (!active(id)) continue
    savePending(id, { ...pendingFor(id), [key]: mergePending(pendingFor(id)[key], change) })
    told = true
  }
  if (told) schedule(playbackSync.item ? PLAYING_DELAY : EDIT_DELAY)
}

let started = false
/** Starts the regular syncs (App.svelte). */
export function startLibrarySync () {
  if (started) return
  started = true
  libraryEdits.add(onEdit)
  schedule(FIRST_SYNC_DELAY)
  setInterval(() => schedule(0), SYNC_INTERVAL)
  window.addEventListener('online', () => schedule(10_000))
  const startedAt = Date.now()
  for (const id of IDS) {
    let connected = TRACKERS[id].connected()
    TRACKERS[id].store.subscribe(() => {
      const now = TRACKERS[id].connected()
      // Connected in the settings: read at once. At start, the saved accounts answer within the first seconds.
      if (now && !connected && Date.now() - startedAt > 15_000) schedule(1_500)
      connected = now
    })
  }
}
