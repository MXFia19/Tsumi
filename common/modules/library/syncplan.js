// Movies & series library ↔ Trakt, Simkl and MDBList: pure rules, tested by syncplan.test.mjs (requests in sync.js).
//
// The library of the device is the hub. Each tracker keeps its last known answers ("buckets"). A sync:
//  1. reads what changed on the tracker and compares it with the last known answers: only the differences are applied
//     to the library (a title removed in Tsumi does not come back, an older value never overwrites a newer one);
//  2. sends the changes made in Tsumi since ("pending"), and nothing else. What the tracker already knows is left out:
//     Trakt counts the same episode sent twice as two plays.
// iOS: ios-native/Tsumi/Services/LibrarySyncPlan.swift follows the same rules.
import { absoluteEpisode, parseKey, createEntry } from './logic.js'

/**
 * @typedef {import('./logic.js').LibraryEntry} LibraryEntry
 * @typedef {import('./logic.js').LibraryStatus} LibraryStatus
 * @typedef {'trakt' | 'simkl' | 'mdblist'} TrackerId
 * @typedef {Object} Buckets last known answers of a tracker, by library key
 * @property {Record<string, { plays?: number, episodes?: Record<string, number[]>, all?: boolean, at: number }>} watched Trakt, MDBList
 * @property {Record<string, number>} planned watchlist, ms when listed (Trakt, MDBList)
 * @property {Record<string, number>} dropped ms (Trakt, MDBList)
 * @property {Record<string, number>} rated 1-10 (Trakt, MDBList)
 * @property {Record<string, { status: LibraryStatus, last: [number, number] | null, all: boolean, score: number, at: number, simkl: number }>} items Simkl
 * @property {Record<string, { title: string, year: number | null }>} titles
 * @typedef {Object} RemoteState a title on a tracker
 * @property {LibraryStatus | null} status
 * @property {boolean} explicit the status is chosen on the tracker (Simkl), not deduced from the history
 * @property {boolean} planned
 * @property {boolean} dropped
 * @property {Record<string, number[]>} episodes season → watched episode numbers
 * @property {[number, number] | null} last last watched season / episode
 * @property {boolean} all every episode out is watched (the movie was watched)
 * @property {number} score
 * @property {number} at ms
 * @typedef {Object} Pending what was changed in Tsumi and is not sent yet
 * @property {number} at ms of the change, 0: use the dates of the entry
 * @property {boolean} [status]
 * @property {boolean} [progress]
 * @property {number} [from] progress before the change: what was watched until then (read on another tracker, maybe) is not sent
 * @property {boolean} [unwatch] episodes were marked unwatched
 * @property {boolean} [score]
 * @typedef {Object} Operations what a tracker needs to know about a title
 * @property {boolean} [plan]
 * @property {boolean} [unplan]
 * @property {boolean} [drop]
 * @property {boolean} [undrop]
 * @property {number[]} [watch] episodes counted across the seasons, [1] for a movie
 * @property {number[]} [unwatch]
 * @property {number} [rate]
 * @property {boolean} [unrate]
 * @property {'watching' | 'plantowatch' | 'hold' | 'dropped' | 'completed'} [to] Simkl
 * @property {boolean} [remove] Simkl
 */

/** @returns {Buckets} */
export function emptyBuckets () {
  return { watched: {}, planned: {}, dropped: {}, rated: {}, items: {}, titles: {} }
}

const keyOf = (type, ids) => {
  const id = Number(ids?.tmdb)
  return Number.isInteger(id) && id > 0 ? `${type}-${id}` : null
}
const time = (text) => {
  const ms = Date.parse(typeof text === 'string' && /^\d{4}-\d\d-\d\d \d\d:/.test(text) ? `${text.replace(' ', 'T').slice(0, 19)}Z` : text)
  return Number.isFinite(ms) ? ms : 0
}

/**
 * Rows of the Trakt and MDBList answers by library key, with the titles of the media met.
 * @template T
 * @param {any[]} rows
 * @param {'movie' | 'tv'} type
 * @param {(row: any) => T} value
 * @param {Buckets['titles']} titles filled
 * @returns {Record<string, T>}
 */
function byKey (rows, type, value, titles) {
  /** @type {Record<string, T>} */
  const result = {}
  for (const row of rows || []) {
    const item = type === 'movie' ? row?.movie : row?.show
    const key = keyOf(type, item?.ids)
    if (!key) continue
    result[key] = value(row)
    if (item.title) titles[key] = { title: item.title, year: item.year || null }
  }
  return result
}

/** The entries of `map` of the other type, with `values` in place of those of `type` (the whole answer of a tracker). */
function replaced (map, type, values) {
  return { ...Object.fromEntries(Object.entries(map).filter(([key]) => !key.startsWith(`${type}-`))), ...values }
}

const watchedSeasons = (seasons) => Object.fromEntries((seasons || [])
  .filter(season => season?.number > 0 && season.episodes?.length)
  .map(season => [season.number, season.episodes.map(episode => episode.number).sort((a, b) => a - b)]))

/**
 * One answer of Trakt put in the buckets.
 * @param {Buckets} buckets
 * @param {'watched' | 'planned' | 'dropped' | 'rated'} bucket
 * @param {'movie' | 'tv'} type
 * @param {any[]} rows every page
 * @returns {Buckets}
 */
export function withTraktRows (buckets, bucket, type, rows) {
  const titles = { ...buckets.titles }
  const values = {
    watched: () => byKey(rows, type, row => (type === 'movie'
      ? { plays: row.plays || 1, at: time(row.last_watched_at) }
      : { episodes: watchedSeasons(row.seasons), at: time(row.last_watched_at) }), titles),
    planned: () => byKey(rows, type, row => time(row.listed_at), titles),
    dropped: () => byKey(rows, type, row => time(row.hidden_at), titles),
    rated: () => byKey(rows, type, row => Math.round(row.rating) || 0, titles)
  }[bucket]()
  return { ...buckets, titles, [bucket]: replaced(buckets[bucket], type, values) }
}

/**
 * The whole history of MDBList: movies, then single episodes; `shows` and `seasons` are those marked as a whole.
 * @param {Buckets} buckets
 * @param {{ movies?: any[], shows?: any[], seasons?: any[], episodes?: any[] }} answer every page
 * @returns {Buckets}
 */
export function withMdblistWatched (buckets, { movies, episodes }) {
  const titles = { ...buckets.titles }
  /** @type {Buckets['watched']} */
  const watched = byKey(movies, 'movie', row => ({ plays: 1, at: time(row.last_watched_at || row.watched_at) }), titles)
  for (const row of episodes || []) {
    const { season, number, show } = row?.episode || {}
    const key = keyOf('tv', show?.ids)
    if (!key || !(season > 0) || !(number > 0)) continue
    if (show.title) titles[key] = { title: show.title, year: show.year || null }
    const entry = (watched[key] ||= { episodes: {}, at: 0 })
    const list = (entry.episodes[season] ||= [])
    if (!list.includes(number)) list.push(number)
    entry.at = Math.max(entry.at, time(row.last_watched_at || row.watched_at))
  }
  for (const entry of Object.values(watched)) {
    for (const list of Object.values(entry.episodes || {})) list.sort((a, b) => a - b)
  }
  return { ...buckets, titles, watched }
}

/**
 * The other answers of MDBList.
 * @param {Buckets} buckets
 * @param {'planned' | 'dropped' | 'rated'} bucket
 * @param {{ movies?: any[], shows?: any[] }} answer every page
 * @returns {Buckets}
 */
export function withMdblistRows (buckets, bucket, { movies, shows }) {
  const titles = { ...buckets.titles }
  if (bucket === 'planned') {
    const planned = {}
    for (const [type, rows] of /** @type {['movie' | 'tv', any[]][]} */ ([['movie', movies], ['tv', shows]])) {
      for (const row of rows || []) {
        const key = keyOf(type, { tmdb: row?.id })
        if (!key) continue
        planned[key] = time(row.watchlist_at)
        if (row.title) titles[key] = { title: row.title, year: row.release_year || null }
      }
    }
    return { ...buckets, titles, planned }
  }
  const value = bucket === 'rated' ? (row) => Math.round(row.rating) || 0 : (row) => time(row.dropped_at)
  return { ...buckets, titles, [bucket]: { ...byKey(movies, 'movie', value, titles), ...byKey(shows, 'tv', value, titles) } }
}

/** @type {Record<string, LibraryStatus>} */
const SIMKL_STATUS = { watching: 'CURRENT', plantowatch: 'PLANNING', hold: 'PAUSED', completed: 'COMPLETED', dropped: 'DROPPED', notinteresting: 'DROPPED' }

/** "S02E05" → [2, 5] */
function simklMarker (text) {
  const match = /^S(\d+)E(\d+)$/i.exec(text || '')
  return match && Number(match[1]) > 0 ? /** @type {[number, number]} */ ([Number(match[1]), Number(match[2])]) : null
}

/**
 * Items of Simkl (all of them, or the changed ones) put in the buckets.
 * @param {Buckets} buckets
 * @param {'movie' | 'tv'} type
 * @param {any[]} rows
 * @param {{ [imdb: string]: string | null }} [resolved] library keys of the items without a TMDB id, by IMDb id
 * @returns {Buckets}
 */
export function withSimklRows (buckets, type, rows, resolved = {}) {
  const items = { ...buckets.items }
  const titles = { ...buckets.titles }
  for (const row of rows || []) {
    const item = type === 'movie' ? row?.movie : row?.show
    const key = keyOf(type, item?.ids) || resolved[item?.ids?.imdb]
    const status = SIMKL_STATUS[row?.status]
    if (!key || !status) continue
    items[key] = {
      status,
      last: simklMarker(row.last_watched),
      all: status === 'COMPLETED',
      score: Math.round(row.user_rating) || 0,
      at: time(row.last_watched_at) || time(row.added_to_watchlist_at),
      simkl: Number(item.ids.simkl) || 0
    }
    if (item.title) titles[key] = { title: item.title, year: item.year || null }
  }
  return { ...buckets, items, titles }
}

/**
 * Simkl items without a TMDB id, to find by their IMDb id.
 * @param {any[]} rows
 * @param {'movie' | 'tv'} type
 * @returns {string[]}
 */
export function simklUnresolved (rows, type) {
  return (rows || []).map(row => (type === 'movie' ? row?.movie : row?.show)?.ids).filter(ids => ids && !keyOf(type, ids) && /^tt\d+$/.test(ids.imdb || '')).map(ids => ids.imdb)
}

/**
 * Simkl tells that something was removed, not what: the items missing from the list of every id are gone.
 * @param {Buckets} buckets
 * @param {{ movies?: any[], shows?: any[] }} answer `extended=simkl_ids_only`
 * @returns {Buckets}
 */
export function withoutRemovedSimkl (buckets, { movies, shows }) {
  const kept = { movie: new Set((movies || []).map(row => Number(row?.movie?.ids?.simkl))), tv: new Set((shows || []).map(row => Number(row?.show?.ids?.simkl))) }
  return { ...buckets, items: Object.fromEntries(Object.entries(buckets.items).filter(([key, item]) => !item.simkl || kept[parseKey(key).type].has(item.simkl))) }
}

/**
 * A title as the tracker knows it, null when it does not.
 * @param {Buckets} buckets
 * @param {string} key
 * @returns {RemoteState | null}
 */
export function remoteState (buckets, key) {
  const item = buckets.items[key]
  if (item) return { status: item.status, explicit: true, planned: item.status === 'PLANNING', dropped: item.status === 'DROPPED', episodes: {}, last: item.last, all: item.all, score: item.score, at: item.at }
  const watched = buckets.watched[key]
  const planned = key in buckets.planned
  const dropped = key in buckets.dropped
  const score = buckets.rated[key] || 0
  const episodes = watched?.episodes || {}
  const seen = !!watched && (key.startsWith('movie-') || Object.keys(episodes).length > 0)
  if (!seen && !planned && !dropped && !score) return null
  return {
    status: dropped ? 'DROPPED' : seen ? (key.startsWith('movie-') ? 'COMPLETED' : 'CURRENT') : planned ? 'PLANNING' : null,
    explicit: false,
    planned,
    dropped,
    episodes,
    last: null,
    all: seen && key.startsWith('movie-'),
    score,
    at: Math.max(watched?.at || 0, buckets.planned[key] || 0, buckets.dropped[key] || 0)
  }
}

/**
 * Titles whose state changed between two readings.
 * @param {Buckets} before
 * @param {Buckets} after
 * @returns {string[]}
 */
export function changedKeys (before, after) {
  const keys = new Set([before, after].flatMap(buckets => [buckets.watched, buckets.planned, buckets.dropped, buckets.rated, buckets.items].flatMap(Object.keys)))
  return [...keys].filter(key => JSON.stringify(remoteState(before, key)) !== JSON.stringify(remoteState(after, key)))
}

/** Titles that were on a list of the tracker and are on none any more. */
export function removedKeys (before, after, keys) {
  return keys.filter(key => remoteState(before, key)?.status && !remoteState(after, key)?.status)
}

/**
 * Whether the removals look like a failed answer rather than a cleanup (an empty or cut list): they are then ignored.
 * @param {number} removed
 * @param {number} known titles known before
 */
export function suspiciousRemovals (removed, known) {
  return removed > 10 && removed > known * 0.3
}

/**
 * Episodes watched on the tracker, counted across the seasons.
 * @param {RemoteState | null | undefined} state
 * @param {Pick<LibraryEntry, 'type' | 'seasons' | 'total' | 'aired'>} entry
 * @returns {number}
 */
export function remoteProgress (state, entry) {
  if (!state) return 0
  if (entry.type === 'movie') return state.all ? 1 : 0
  if (state.all) return entry.aired || entry.total || 0
  if (state.last) return absoluteEpisode(entry.seasons, state.last[0], state.last[1])
  let last = 0
  for (const [season, numbers] of Object.entries(state.episodes)) {
    if (numbers.length) last = Math.max(last, absoluteEpisode(entry.seasons, Number(season), numbers[numbers.length - 1]))
  }
  return last
}

/** The status of the library after a change on the tracker, see mergeState. */
function mergedStatus (entry, before, after, { raised, lowered, finished }) {
  const watching = (status) => status === 'CURRENT' || status === 'COMPLETED'
  const status = after?.status || null
  const changed = (before?.status || null) !== status
  if (!status) {
    // Removed on the tracker: removed here too, unless the title was moved to another list of Tsumi in the meantime.
    if (!before?.status || (entry.status !== before.status && !(watching(entry.status) && watching(before.status)))) return entry.status
    return lowered || entry.progress === 0 || entry.status === 'PLANNING' || before.explicit ? null : entry.status
  }
  const natural = status === 'CURRENT' && finished && !after.explicit ? 'COMPLETED' : status
  if (!entry.status) return changed || raised ? natural : null
  if (after.explicit) {
    // A title already on the Tsumi list when the tracker is read for the first time keeps its status.
    if (!before) return entry.status === 'PLANNING' || raised ? natural : entry.status
    return changed ? natural : raised && entry.status === 'PLANNING' ? 'CURRENT' : entry.status
  }
  if (status === 'PLANNING') return lowered && watching(entry.status) ? 'PLANNING' : entry.status
  if (status === 'DROPPED') return changed && (before || entry.status === 'PLANNING' || entry.status === 'CURRENT') ? 'DROPPED' : entry.status
  if (before?.status === 'DROPPED' && entry.status === 'DROPPED') return natural
  if (raised || entry.status === 'PLANNING') return natural
  if (lowered && entry.status === 'COMPLETED') return natural
  return entry.status
}

const dayOf = (ms) => {
  const date = new Date(ms)
  return { year: date.getFullYear(), month: date.getMonth() + 1, day: date.getDate() }
}

/**
 * A change on the tracker applied to the library. What was changed in Tsumi and is not sent yet wins, except that a
 * higher progress is always kept. A rewatch in progress is left alone.
 * @param {LibraryEntry} entry the entry, or a new one (createEntry)
 * @param {RemoteState | null} before last known state, null the first time
 * @param {RemoteState | null} after
 * @param {{ pending?: Pending | null, now: number, isNew?: boolean }} options
 * @returns {LibraryEntry} the same object when nothing changes
 */
export function mergeState (entry, before, after, { pending, now, isNew = false }) {
  const next = { ...entry }
  if (entry.status !== 'REPEATING') {
    const progress = remoteProgress(after, entry)
    const previous = remoteProgress(before, entry)
    const raised = progress > entry.progress && !pending?.unwatch
    const lowered = progress < previous && entry.progress === previous && !pending?.progress
    if (raised || lowered) next.progress = progress
    const finished = !!(entry.ended && entry.total && next.progress >= entry.total)
    if (!pending?.status) next.status = mergedStatus(entry, before, after, { raised, lowered, finished })
    if (!next.status) next.progress = 0
    if (next.type === 'movie' && next.status) next.progress = next.status === 'COMPLETED' ? 1 : 0
    if (next.status === 'COMPLETED' && entry.status !== 'COMPLETED') next.completedAt = after?.at ? dayOf(after.at) : null
    else if (next.status !== 'COMPLETED' && next.status !== entry.status) next.completedAt = null
  }
  const score = after?.score || 0
  if (!pending?.score && score !== (before?.score || 0)) {
    if (score && (before || !entry.score)) next.score = score
    else if (!score && Math.round(entry.score) === before.score) next.score = 0
  }
  if (!isNew && ['status', 'progress', 'score'].every(field => next[field] === entry[field])) return entry
  next.updatedAt = after?.at ? Math.min(after.at, now) : isNew ? now : entry.updatedAt
  if (isNew) next.addedAt = next.updatedAt
  else next.updatedAt = Math.max(next.updatedAt, entry.updatedAt)
  return next
}

/**
 * A new entry for a title met on a tracker: the rest comes from TMDB (library.js hydrate).
 * @param {string} key
 * @param {{ title: string, year: number | null } | undefined} title
 * @param {number} now
 */
export function trackerEntry (key, title, now) {
  const { type, id } = parseKey(key)
  const name = title?.title || ''
  return createEntry(key, {
    id: `tmdb-${id}`,
    idTmdb: id,
    isTmdb: true,
    format: type === 'movie' ? 'MOVIE' : 'TV',
    title: { romaji: name, english: name, native: name, userPreferred: name },
    coverImage: { extraLarge: null, medium: null, color: null },
    seasonYear: title?.year || null,
    episodes: type === 'movie' ? 1 : null,
    genres: []
  }, now)
}

/**
 * What changed between two versions of an entry, for the trackers. null when there is nothing to send.
 * @param {LibraryEntry | null | undefined} before
 * @param {LibraryEntry | null | undefined} after
 * @param {number} now
 * @returns {Pending | null}
 */
export function pendingOf (before, after, now) {
  /** @type {Pending} */
  const pending = { at: now }
  if ((before?.status || null) !== (after?.status || null)) pending.status = true
  // A rewatch starts again from 0: the episodes stay watched on the trackers.
  if (after?.status && after.status !== 'REPEATING' && before?.status !== 'REPEATING' && (before?.progress || 0) !== after.progress) {
    pending.progress = true
    if (before?.progress && after.progress > before.progress) pending.from = before.progress
    if (after.type === 'tv' && after.progress < (before?.progress || 0)) pending.unwatch = true
  }
  if ((before?.score || 0) !== (after?.score || 0)) pending.score = true
  return pending.status || pending.progress || pending.score ? pending : null
}

/** Two pending changes of the same title sent together. The refusals of the first one are forgotten. */
export function mergePending (first, second) {
  if (!first) return second
  const { from: firstFrom = 0, attempts, ...merged } = { ...first, ...second, ...(second.progress && !second.unwatch && first.unwatch ? { unwatch: true } : {}) }
  // The progress before both changes: everything above it is sent.
  const from = first.progress && second.progress ? Math.min(first.from || 0, second.from || 0) : firstFrom
  return from ? { ...merged, from } : merged
}

/** Every field of an entry, for "Send my library". */
export function fullPending (entry) {
  return { at: 0, status: !!entry.status, progress: !!entry.status && entry.progress > 0, score: entry.score > 0 }
}

const range = (from, to) => Array.from({ length: Math.max(0, to - from) }, (_, i) => from + 1 + i)

/** Episodes of the tracker counted across the seasons. */
function watchedSet (state, entry) {
  const set = new Set()
  for (const [season, numbers] of Object.entries(state?.episodes || {})) {
    for (const number of numbers) set.add(absoluteEpisode(entry.seasons, Number(season), number))
  }
  return set
}

/**
 * What to send to a tracker for a title, {} when it already knows.
 * The history of Trakt, Simkl and MDBList is never erased by removing a title from the list: only episodes marked
 * unwatched are taken out of it.
 * @param {TrackerId} tracker
 * @param {LibraryEntry | null | undefined} entry null: removed from the library
 * @param {RemoteState | null} state
 * @param {Pending} pending
 * @param {{ playing?: number }} [options] episode in the player: its scrobble marks it watched
 * @returns {Operations}
 */
export function operations (tracker, entry, state, pending, { playing = 0 } = {}) {
  /** @type {Operations} */
  const ops = {}
  const status = entry?.status || null
  const known = entry ? remoteProgress(state, entry) : 0
  if (pending.progress && entry && status && status !== 'REPEATING') {
    if (entry.type === 'movie') {
      if (entry.progress && !state?.all && playing !== 1) ops.watch = [1]
    } else {
      const seen = watchedSet(state, entry)
      const missing = range(Math.max(known, pending.from || 0), entry.progress).filter(episode => episode !== playing && !seen.has(episode))
      if (missing.length) ops.watch = missing
      if (pending.unwatch && known > entry.progress) {
        const above = tracker === 'simkl' ? range(entry.progress, known) : [...seen].filter(episode => episode > entry.progress).sort((a, b) => a - b)
        if (above.length) ops.unwatch = above
      }
    }
  }
  if (pending.status) {
    if (tracker === 'simkl') simklStatus(ops, entry, state)
    else if (!status) {
      if (state?.planned) ops.unplan = true
    } else {
      if (status === 'PLANNING' && !state?.planned) ops.plan = true
      if (status !== 'PLANNING' && state?.planned) ops.unplan = true
      if (entry.type === 'tv') {
        // MDBList only drops a show of its history.
        if (status === 'DROPPED' && !state?.dropped && (tracker === 'trakt' || known || ops.watch)) ops.drop = true
        if (status !== 'DROPPED' && state?.dropped) ops.undrop = true
      }
    }
  }
  if (pending.score) {
    const score = entry ? Math.round(entry.score) : 0
    if (score && score !== state?.score) ops.rate = Math.min(Math.max(score, 1), 10)
    if (!score && state?.score) ops.unrate = true
  }
  return ops
}

function simklStatus (ops, entry, state) {
  const status = entry?.status || null
  if (!status) {
    if (state?.status === 'PLANNING') ops.remove = true
    return
  }
  if (status === state?.status || status === 'REPEATING') return
  if (status === 'PLANNING') ops.to = 'plantowatch'
  else if (status === 'DROPPED') ops.to = 'dropped'
  else if (status === 'COMPLETED') ops.to = 'completed'
  // Movies have no "watching" or "hold" on Simkl: it would mark them completed.
  else if (entry.type === 'tv') ops.to = status === 'PAUSED' ? 'hold' : 'watching'
}

/** @param {Operations} ops */
export function hasOperations (ops) {
  return Object.keys(ops).length > 0
}

/**
 * @typedef {{ key: string, type: 'movie' | 'tv', id: number, ops: Operations, at: string, watch: { season: number, number: number }[], unwatch: { season: number, number: number }[] }} Change
 * `watch` and `unwatch`: the episodes of `ops`, numbered by season (empty for a movie).
 * @typedef {{ path: string, body: any, keys: string[], kind: keyof Operations }} Request
 */

/** Titles sent in one request. */
const BATCH = 100

function bySeason (episodes, at) {
  /** @type {Map<number, any[]>} */
  const seasons = new Map()
  for (const { season, number } of episodes) {
    if (!seasons.has(season)) seasons.set(season, [])
    seasons.get(season).push(at ? { number, watched_at: at } : { number })
  }
  return [...seasons].map(([number, episodes]) => ({ number, episodes }))
}

/**
 * Requests of a kind of change, grouped.
 * @param {Change[]} changes
 * @param {keyof Operations} kind
 * @param {string} path
 * @param {(change: Change) => any} item
 * @returns {Request[]}
 */
function grouped (changes, kind, path, item) {
  const concerned = changes.filter(change => change.ops[kind])
  const requests = []
  for (let i = 0; i < concerned.length; i += BATCH) {
    const slice = concerned.slice(i, i + BATCH)
    const movies = slice.filter(change => change.type === 'movie').map(item)
    const shows = slice.filter(change => change.type === 'tv').map(item)
    requests.push({ path, kind, keys: slice.map(change => change.key), body: { ...(movies.length ? { movies } : {}), ...(shows.length ? { shows } : {}) } })
  }
  return requests
}

/**
 * Requests for a tracker, in the order they must be sent.
 * @param {TrackerId} tracker
 * @param {Change[]} changes
 * @returns {Request[]}
 */
export function requestsFor (tracker, changes) {
  if (tracker === 'simkl') return simklRequests(changes)
  const ids = (change) => ({ ids: { tmdb: change.id } })
  const watched = (change) => (change.type === 'movie' ? { ...ids(change), watched_at: change.at } : { ...ids(change), seasons: bySeason(change.watch, change.at) })
  const unwatched = (change) => (change.type === 'movie' ? ids(change) : { ...ids(change), seasons: bySeason(change.unwatch) })
  if (tracker === 'trakt') {
    return [
      ...grouped(changes, 'watch', '/sync/history', watched),
      ...grouped(changes, 'unwatch', '/sync/history/remove', unwatched),
      ...grouped(changes, 'plan', '/sync/watchlist', ids),
      ...grouped(changes, 'unplan', '/sync/watchlist/remove', ids),
      ...grouped(changes, 'drop', '/users/hidden/dropped', ids),
      ...grouped(changes, 'undrop', '/users/hidden/dropped/remove', ids),
      ...grouped(changes, 'rate', '/sync/ratings', change => ({ ...ids(change), rating: change.ops.rate })),
      ...grouped(changes, 'unrate', '/sync/ratings/remove', ids)
    ]
  }
  const listed = (change) => ({ tmdb: change.id })
  return [
    ...grouped(changes, 'watch', '/sync/watched', watched),
    ...grouped(changes, 'unwatch', '/sync/watched/remove', unwatched),
    ...grouped(changes, 'plan', '/watchlist/items/add', listed),
    ...grouped(changes, 'unplan', '/watchlist/items/remove', listed),
    ...grouped(changes, 'drop', '/sync/dropped', change => ({ ...ids(change), dropped_at: change.at })),
    ...grouped(changes, 'undrop', '/sync/dropped/remove', ids),
    ...grouped(changes, 'rate', '/sync/ratings', change => ({ ...ids(change), rating: change.ops.rate, rated_at: change.at })),
    ...grouped(changes, 'unrate', '/sync/ratings/remove', ids)
  ]
}

/**
 * Simkl: the history takes the episodes and the list in one call (a list call after it would undo what Simkl decided),
 * a title with no episode to add only changes list.
 */
function simklRequests (changes) {
  const ids = (change) => ({ ids: { tmdb: String(change.id) } })
  const inHistory = (change) => !!change.ops.watch || change.ops.to === 'completed'
  const history = changes.filter(inHistory).map(change => ({ ...change, ops: { ...change.ops, watch: change.ops.watch || [] } }))
  const lists = changes.filter(change => !inHistory(change))
  return [
    ...grouped(changes, 'unwatch', '/sync/history/remove', change => ({ ...ids(change), seasons: bySeason(change.unwatch) })),
    ...grouped(history, 'watch', '/sync/history', change => ({
      ...ids(change),
      ...(change.at ? { watched_at: change.at } : {}),
      ...(change.ops.to ? { status: change.ops.to } : {}),
      // A completed show without episodes is marked watched as a whole.
      ...(change.type === 'tv' && change.ops.to !== 'completed' ? { seasons: bySeason(change.watch, change.at) } : {})
    })),
    ...grouped(lists, 'to', '/sync/add-to-list', change => ({ ...ids(change), to: change.ops.to })),
    ...grouped(changes, 'remove', '/sync/history/remove', ids),
    ...grouped(changes, 'rate', '/sync/ratings', change => ({ ...ids(change), rating: change.ops.rate })),
    ...grouped(changes, 'unrate', '/sync/ratings/remove', ids)
  ]
}

/** @type {Record<string, LibraryStatus>} */
const FROM_SIMKL = SIMKL_STATUS

/**
 * The buckets after the operations of a request were accepted: the next reading then shows no difference for them.
 * @param {Buckets} buckets
 * @param {TrackerId} tracker
 * @param {Change[]} changes those of the request
 * @param {keyof Operations} kind
 * @param {number} now
 * @returns {Buckets}
 */
export function withSent (buckets, tracker, changes, kind, now) {
  const next = { ...buckets, watched: { ...buckets.watched }, planned: { ...buckets.planned }, dropped: { ...buckets.dropped }, rated: { ...buckets.rated }, items: { ...buckets.items } }
  for (const change of changes) {
    const { key, type, ops } = change
    const at = Date.parse(change.at) || now
    if (tracker === 'simkl') {
      const item = { status: /** @type {LibraryStatus} */ ('CURRENT'), last: null, all: false, score: 0, at, simkl: 0, ...next.items[key] }
      if (kind === 'remove') {
        delete next.items[key]
        continue
      }
      if (ops.to && (kind === 'watch' || kind === 'to')) item.status = FROM_SIMKL[ops.to]
      if (kind === 'watch') {
        const last = change.watch[change.watch.length - 1]
        if (type === 'movie') item.status = 'COMPLETED'
        else if (last) item.last = [last.season, last.number]
        item.at = at
      }
      if (kind === 'unwatch') {
        const first = change.unwatch[0]
        item.last = first ? (first.number > 1 ? [first.season, first.number - 1] : null) : item.last
        item.all = false
      } else item.all = item.status === 'COMPLETED'
      if (kind === 'rate') item.score = ops.rate
      if (kind === 'unrate') item.score = 0
      next.items[key] = item
      continue
    }
    if (kind === 'watch') {
      if (type === 'movie') next.watched[key] = { plays: (next.watched[key]?.plays || 0) + 1, at }
      else {
        const episodes = Object.fromEntries(Object.entries(next.watched[key]?.episodes || {}).map(([season, numbers]) => [season, [...numbers]]))
        for (const { season, number } of change.watch) episodes[season] = [...new Set([...(episodes[season] || []), number])].sort((a, b) => a - b)
        next.watched[key] = { episodes, at }
      }
    }
    if (kind === 'unwatch' && next.watched[key]?.episodes) {
      const gone = new Set(change.unwatch.map(({ season, number }) => `${season}:${number}`))
      const episodes = Object.fromEntries(Object.entries(next.watched[key].episodes)
        .map(([season, numbers]) => /** @type {[string, number[]]} */ ([season, numbers.filter(number => !gone.has(`${season}:${number}`))]))
        .filter(([, numbers]) => numbers.length))
      if (Object.keys(episodes).length) next.watched[key] = { ...next.watched[key], episodes }
      else delete next.watched[key]
    }
    if (kind === 'plan') next.planned[key] = at
    if (kind === 'unplan') delete next.planned[key]
    if (kind === 'drop') next.dropped[key] = at
    if (kind === 'undrop') delete next.dropped[key]
    if (kind === 'rate') next.rated[key] = ops.rate
    if (kind === 'unrate') delete next.rated[key]
  }
  return next
}
