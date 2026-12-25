// Movies & series library (common/modules/library): the list of the TMDB movies and shows, which AniList and
// MyAnimeList do not have. One entry per title, kept on the device, with or without a tracker account.
// Pure rules (status, progress, dates, sorting, statistics), tested by logic.test.mjs.
// iOS: ios-native/Tsumi/Services/LibraryLogic.swift follows the same rules.
import { tmdbKind } from '../cachepolicy.js'
import { fuzzyDateString, localFuzzyDate } from '../dates.js'
import { normalizeScore } from '../scores.js'

/**
 * @typedef {'CURRENT' | 'REPEATING' | 'PLANNING' | 'COMPLETED' | 'PAUSED' | 'DROPPED'} LibraryStatus
 * @typedef {{ season: number, count: number }} SeasonCount
 * @typedef {{ episode: number, season: number, number: number, date: string }} NextEpisode `episode` is absolute, `date` is YYYY-MM-DD
 * @typedef {{ year: number, month: number | null, day: number | null }} FuzzyDate
 * @typedef {Object} LibraryEntry
 * @property {string} key "movie-<tmdb id>" or "tv-<tmdb id>" (a movie and a show can share an id)
 * @property {number} id TMDB id
 * @property {'movie' | 'tv'} type
 * @property {LibraryStatus | null} status null: only a favourite, rated or in a custom list
 * @property {number} progress episodes watched, counted across the seasons (season 0 left out), 0 or 1 for a movie
 * @property {number} score 0-10, 0: not rated
 * @property {number} repeat
 * @property {boolean} favourite
 * @property {string[]} lists names of the custom lists
 * @property {FuzzyDate | null} startedAt
 * @property {FuzzyDate | null} completedAt
 * @property {number} addedAt ms
 * @property {number} updatedAt ms
 * @property {any} media what the cards and the details need without a request
 * @property {SeasonCount[]} [seasons] shows: episodes of each season, see tmdbInfo
 * @property {number} [total] shows: episodes of every season
 * @property {number} [aired] shows: episodes already out
 * @property {boolean} [ended] shows: no more episodes are coming
 * @property {NextEpisode | null} [next] next episode to air, or the release of a movie that is not out (episode 1 of season 0)
 * @property {number} [infoAt] ms, when the fields above were read from TMDB
 * @typedef {{ seasons: SeasonCount[], total: number, aired: number, ended: boolean, next: NextEpisode | null }} ShowInfo
 */

/** @type {LibraryStatus[]} */
export const STATUSES = ['CURRENT', 'REPEATING', 'PLANNING', 'COMPLETED', 'PAUSED', 'DROPPED']

/** @type {Record<LibraryStatus, string>} */
export const STATUS_NAMES = { CURRENT: 'Watching', REPEATING: 'Rewatching', PLANNING: 'Watch Later', COMPLETED: 'Completed', PAUSED: 'Paused', DROPPED: 'Dropped' }

const SNAPSHOT_FIELDS = ['id', 'idTmdb', 'isTmdb', 'format', 'title', 'coverImage', 'bannerImage', 'logo', 'description', 'season', 'seasonYear', 'status', 'genres', 'averageScore', 'popularity', 'episodes', 'duration', 'isAdult', 'originalLanguage', 'trailer', 'tags', 'synonyms', 'streamingEpisodes']

/**
 * Library key of a media, null when it is not a TMDB title (an AniList media, or a title of another catalog).
 * @param {any} media
 * @returns {string | null}
 */
export function libraryKey (media) {
  const kind = tmdbKind(media)
  if (!kind) return null
  const id = Number(media.idTmdb || media.id.slice(5))
  return Number.isInteger(id) && id > 0 ? `${kind}-${id}` : null
}

/**
 * @param {string} key
 * @returns {{ type: 'movie' | 'tv', id: number } | null}
 */
export function parseKey (key) {
  const match = /^(movie|tv)-([1-9]\d*)$/.exec(String(key))
  return match ? { type: /** @type {'movie' | 'tv'} */ (match[1]), id: Number(match[2]) } : null
}

/** The fields of a media kept with its entry. The list data is left out: it belongs to the entry. */
export function snapshotOf (media) {
  return Object.fromEntries(SNAPSHOT_FIELDS.filter(field => media?.[field] !== undefined).map(field => [field, media[field]]))
}

/**
 * A new entry, on no list yet.
 * @param {string} key
 * @param {any} media
 * @param {number} now
 * @returns {LibraryEntry}
 */
export function createEntry (key, media, now) {
  const parsed = parseKey(key)
  if (!parsed) throw new Error(`Not a library key: ${key}`)
  return { key, ...parsed, status: null, progress: 0, score: 0, repeat: 0, favourite: false, lists: [], startedAt: null, completedAt: null, addedAt: now, updatedAt: now, media: snapshotOf(media) }
}

/** An entry with no status, not a favourite, in no list and not rated has nothing to keep. */
export function isEmpty (entry) {
  return !entry || (!entry.status && !entry.favourite && !entry.lists?.length && !entry.score)
}

/**
 * Episode counts of a show from TMDB: the `/tv/{id}` answer, or the details of tmdb.js (the same field names).
 * @param {any} data
 * @returns {ShowInfo}
 */
export function tmdbInfo (data) {
  const seasons = (data?.seasons || [])
    .filter(season => season?.season_number > 0)
    .map(season => ({ season: season.season_number, count: season.episode_count || 0 }))
  const counted = seasons.reduce((sum, season) => sum + season.count, 0)
  const total = counted || data?.number_of_episodes || data?.episodes || 0
  const ended = ['Ended', 'Canceled', 'FINISHED'].includes(data?.status)
  const upcoming = data?.next_episode_to_air
  const latest = data?.last_episode_to_air
  const upcomingAbsolute = upcoming?.season_number > 0 ? absoluteEpisode(seasons, upcoming.season_number, upcoming.episode_number) : 0
  const latestAbsolute = latest?.season_number > 0 ? absoluteEpisode(seasons, latest.season_number, latest.episode_number) : 0
  // Without dates, every episode counts as out: nothing says which ones are missing.
  const aired = upcomingAbsolute ? Math.max(upcomingAbsolute - 1, latestAbsolute) : (latestAbsolute || total)
  return {
    seasons,
    total,
    aired: Math.min(aired, total || aired),
    ended,
    next: upcomingAbsolute && upcoming.air_date
      ? { episode: upcomingAbsolute, season: upcoming.season_number, number: upcoming.episode_number, date: String(upcoming.air_date).slice(0, 10) }
      : null
  }
}

/**
 * Season / episode → episode counted across the seasons, as the episode list of the details numbers them. Some shows
 * keep counting from one season to the next (season 2 starts at episode 62): such a number is already the absolute one.
 * @param {SeasonCount[] | undefined} seasons
 * @param {number} season
 * @param {number} number
 * @returns {number} 0 when the season is unknown
 */
export function absoluteEpisode (seasons, season, number) {
  let before = 0
  for (const { season: current, count } of seasons || []) {
    if (current !== season) {
      before += count
      continue
    }
    if (number <= count) return before + number
    if (number > before && number <= before + count) return number
    return before + count
  }
  return 0
}

/**
 * Episode counted across the seasons → season and number, from the episode counts alone.
 * @param {SeasonCount[] | undefined} seasons
 * @param {number} absolute
 * @returns {{ season: number, number: number } | null}
 */
export function seasonEpisode (seasons, absolute) {
  let before = 0
  for (const { season, count } of seasons || []) {
    if (absolute > 0 && absolute <= before + count) return { season, number: absolute - before }
    before += count
  }
  return null
}

/** Last episode that can be watched: 1 for a movie, 0 when unknown. */
export function availableEpisodes (entry) {
  return entry?.type === 'movie' ? 1 : (entry?.aired || entry?.total || 0)
}

/** Highest progress an entry can have, Infinity when the number of episodes is unknown. */
function maxProgress (entry) {
  return entry.type === 'movie' ? 1 : (entry.total || Infinity)
}

const hasDate = (date) => !!date?.year

/**
 * Start and finish dates for a status, like Helper.getFuzzyDate for anime: known dates are kept, today fills a missing
 * start date once watching and a missing finish date once completed.
 * @param {LibraryEntry} entry
 * @param {number} now
 * @returns {LibraryEntry}
 */
function withDates (entry, now) {
  const today = localFuzzyDate(new Date(now))
  const startedAt = hasDate(entry.startedAt) ? entry.startedAt : (['CURRENT', 'REPEATING'].includes(entry.status) ? today : null)
  let completedAt = hasDate(entry.completedAt) ? entry.completedAt : (entry.status === 'COMPLETED' ? today : null)
  // A title back to "watching" is not finished any more (a rewatch keeps the date of the first time).
  if (entry.status === 'CURRENT' || entry.status === 'PLANNING') completedAt = null
  const started = fuzzyDateString(startedAt)
  const completed = fuzzyDateString(completedAt)
  return { ...entry, startedAt, completedAt: started && completed && started > completed ? today : completedAt }
}

/**
 * A change made by the user in the list editor (only the given fields change).
 * @param {LibraryEntry} entry
 * @param {Partial<LibraryEntry>} edit
 * @param {number} now
 * @returns {LibraryEntry}
 */
export function applyEdit (entry, edit, now) {
  const next = { ...entry, ...edit, updatedAt: now }
  next.score = normalizeScore(next.score)
  next.repeat = Math.max(0, Math.floor(Number(next.repeat)) || 0)
  next.progress = Math.min(Math.max(0, Math.floor(Number(next.progress)) || 0), maxProgress(next))
  if (next.status && !STATUSES.includes(next.status)) next.status = entry.status
  if (!next.status) return { ...next, status: null, progress: 0, startedAt: null, completedAt: null }
  if (next.status === 'COMPLETED') next.progress = Math.max(next.progress, next.type === 'movie' ? 1 : (next.total || 0))
  else if (next.type === 'movie') next.progress = 0
  return withDates(next, now)
}

/**
 * An episode (or the movie) was watched in the player. The progress never goes down, and a show is completed only at
 * its last episode once it has ended: a running show stays "watching" while waiting for the next episodes.
 * @param {LibraryEntry} entry
 * @param {number} episode counted across the seasons, ignored for a movie
 * @param {number} now
 * @returns {LibraryEntry} the same object when nothing changes
 */
export function applyWatched (entry, episode, now) {
  const watched = entry.type === 'movie' ? 1 : Math.min(Math.floor(Number(episode)) || 0, maxProgress(entry))
  if (watched < 1) return entry
  const finished = entry.type === 'movie' || !!(entry.ended && entry.total && watched >= entry.total)
  if (entry.status === 'COMPLETED' && watched <= entry.progress) return entry
  if (watched <= entry.progress && ['CURRENT', 'REPEATING'].includes(entry.status) && !finished) return entry
  const repeating = entry.status === 'REPEATING'
  // Also fills the start date of a title completed in one go.
  const started = withDates({ ...entry, status: repeating ? 'REPEATING' : 'CURRENT', progress: Math.max(entry.progress, watched), updatedAt: now }, now)
  if (!finished) return started
  return withDates({ ...started, status: 'COMPLETED', completedAt: repeating ? entry.completedAt : null, repeat: entry.repeat + (repeating ? 1 : 0) }, now)
}

/**
 * "Mark watched up to here" / "Mark unwatched from here" of the episode list.
 * @param {LibraryEntry} entry
 * @param {number} progress episodes watched from now on
 * @param {number} now
 * @returns {LibraryEntry}
 */
export function applyProgress (entry, progress, now) {
  const target = Math.min(Math.max(0, Math.floor(Number(progress)) || 0), maxProgress(entry))
  if (target > entry.progress) return applyWatched(entry, target, now)
  if (target === entry.progress) return entry
  return withDates({ ...entry, progress: target, status: entry.status === 'COMPLETED' || !entry.status ? 'CURRENT' : entry.status, updatedAt: now }, now)
}

/**
 * A finished title played again: watched from the start, the rewatch is counted once it is finished.
 * @param {LibraryEntry} entry
 * @param {number} now
 */
export function applyRewatch (entry, now) {
  return withDates({ ...entry, status: 'REPEATING', progress: 0, updatedAt: now }, now)
}

/**
 * Episode to play next.
 * @param {LibraryEntry | undefined | null} entry
 */
export function nextEpisode (entry) {
  if (!entry || entry.type === 'movie' || !entry.progress || entry.status === 'COMPLETED') return 1
  return Math.min(entry.progress + 1, availableEpisodes(entry) || entry.progress + 1)
}

/**
 * "S2 E5" for an episode counted across the seasons.
 * @param {LibraryEntry} entry
 * @param {number} absolute
 */
export function episodeLabel (entry, absolute) {
  const place = seasonEpisode(entry.seasons, absolute)
  return place ? `S${place.season} E${place.number}` : `Episode ${absolute}`
}

/**
 * What is left to watch of a started show, on its card: "S2 E5 · 3 left".
 * @param {LibraryEntry} entry
 */
export function leftLabel (entry) {
  if (entry.type === 'movie') return ''
  const left = availableEpisodes(entry) - entry.progress
  return episodeLabel(entry, nextEpisode(entry)) + (left > 1 ? ` · ${left} left` : '')
}

/**
 * A day for the cards: "Today", "Tomorrow", "Dec 20", "Jan 3, 2027".
 * @param {string} date YYYY-MM-DD
 * @param {string} today YYYY-MM-DD
 */
export function dayLabel (date, today) {
  const time = (day) => Date.UTC(Number(day.slice(0, 4)), Number(day.slice(5, 7)) - 1, Number(day.slice(8, 10)))
  const days = Math.round((time(date) - time(today)) / 86_400_000)
  if (days === 0) return 'Today'
  if (days === 1) return 'Tomorrow'
  return new Date(time(date)).toLocaleDateString('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC', ...(date.slice(0, 4) === today.slice(0, 4) ? {} : { year: 'numeric' }) })
}

/**
 * Next release of a title, on its card: "S2 E5 · Tomorrow", "Dec 20" for a movie. '' when none is known.
 * @param {LibraryEntry} entry
 * @param {string} today YYYY-MM-DD
 */
export function upcomingLabel (entry, today) {
  if (!entry.next || entry.next.date < today) return ''
  const day = dayLabel(entry.next.date, today)
  return entry.type === 'movie' ? day : `S${entry.next.season} E${entry.next.number} · ${day}`
}

/** Every episode out is watched, more are coming. */
export function isUpToDate (entry) {
  return entry?.type === 'tv' && entry.progress > 0 && !!entry.aired && entry.progress >= entry.aired
}

/**
 * New counts of a show from TMDB. A show entirely watched is completed once it has ended, and a completed one that
 * comes back with new episodes is being watched again.
 * @param {LibraryEntry} entry
 * @param {ShowInfo} info
 * @param {number} now
 * @returns {LibraryEntry}
 */
export function withInfo (entry, info, now) {
  const next = { ...entry, ...info, infoAt: now }
  if (info.total) next.media = { ...entry.media, episodes: info.total, status: info.ended ? 'FINISHED' : entry.media?.status === 'NOT_YET_RELEASED' ? 'NOT_YET_RELEASED' : 'RELEASING' }
  if (entry.status === 'CURRENT' && info.ended && info.total && entry.progress >= info.total) return withDates({ ...next, status: 'COMPLETED' }, now)
  if (entry.status === 'COMPLETED' && newEpisodes(entry, info)) return withDates({ ...next, status: 'CURRENT', updatedAt: now }, now)
  return next
}

/**
 * Episodes that came out since the last reading of TMDB and are not watched yet.
 * @param {LibraryEntry} entry
 * @param {ShowInfo} info
 */
export function newEpisodes (entry, info) {
  return entry.infoAt && entry.aired ? Math.max(0, info.aired - Math.max(entry.aired, entry.progress)) : 0
}

/**
 * Whether the TMDB data of an entry should be read again: running shows twice a day (right away once an episode was
 * due), ended shows and movies that are out only when something is missing.
 * @param {LibraryEntry} entry
 * @param {number} now
 * @param {string} today YYYY-MM-DD
 */
export function needsInfo (entry, now, today) {
  if (!entry.infoAt) return entry.type === 'tv' || !entry.media?.coverImage?.extraLarge || !entry.media?.duration
  const age = now - entry.infoAt
  if (entry.next && entry.next.date <= today && age > 60 * 60 * 1000) return true
  // Also a movie announced without a date: its date, poster and duration come later.
  if (entry.type === 'movie') return (!!entry.next || !entry.media?.seasonYear || entry.media?.status === 'NOT_YET_RELEASED') && age > 24 * 60 * 60 * 1000
  return age > (entry.ended ? 30 * 24 : 12) * 60 * 60 * 1000
}

/**
 * The entry in the shape of an AniList list entry, read by every card, the details and the episode list.
 * @param {LibraryEntry | undefined | null} entry
 */
export function listEntryOf (entry) {
  if (!entry?.status) return null
  return {
    id: `library-${entry.key}`,
    status: entry.status,
    progress: entry.progress,
    repeat: entry.repeat,
    score: entry.score,
    startedAt: entry.startedAt,
    completedAt: entry.completedAt,
    customLists: entry.lists.map(name => ({ name, enabled: true }))
  }
}

/**
 * The media of a TMDB title with its library data: the list entry, the favourite and the number of episodes (TMDB lists
 * do not give it). The same object when nothing changes. Other media are returned as they are.
 * @param {any} media
 * @param {Record<string, LibraryEntry>} entries
 */
export function withLibrary (media, entries) {
  const key = media?.isTmdb ? libraryKey(media) : null
  if (!key) return media
  const entry = entries[key]
  if (!entry && !media.mediaListEntry && !media.isFavourite) return media
  const mediaListEntry = listEntryOf(entry)
  const isFavourite = !!entry?.favourite
  const episodes = media.episodes || entry?.total || media.episodes
  if (!!media.isFavourite === isFavourite && media.episodes === episodes && JSON.stringify(media.mediaListEntry ?? null) === JSON.stringify(mediaListEntry)) return media
  return { ...media, episodes, mediaListEntry, isFavourite }
}

/**
 * Media of an entry for the cards and the details.
 * @param {LibraryEntry} entry
 */
export function mediaOf (entry) {
  return withLibrary({ genres: [], tags: [], synonyms: [], streamingEpisodes: [], coverImage: {}, ...entry.media, id: `tmdb-${entry.id}`, idTmdb: entry.id, isTmdb: true, format: entry.type === 'movie' ? 'MOVIE' : 'TV' }, { [entry.key]: entry })
}

/** @param {LibraryEntry} entry */
export function titleOf (entry) {
  const title = entry?.media?.title
  return String(title?.userPreferred || title?.english || title?.romaji || '')
}

const dateValue = (date) => (date?.year ? date.year * 10000 + (date.month || 0) * 100 + (date.day || 0) : 0)

/** Sorts of the My Lists page and of the home sections (the names of the AniList sorts, see HomeSections.svelte). */
const SORTS = {
  UPDATED_TIME_DESC: (a, b) => b.updatedAt - a.updatedAt,
  ADDED_TIME_DESC: (a, b) => b.addedAt - a.addedAt,
  TITLE_ROMAJI: (a, b) => titleOf(a).localeCompare(titleOf(b), undefined, { sensitivity: 'base', numeric: true }),
  USER_SCORE_DESC: (a, b) => b.score - a.score,
  SCORE_DESC: (a, b) => (b.media?.averageScore || 0) - (a.media?.averageScore || 0),
  POPULARITY_DESC: (a, b) => (b.media?.popularity || 0) - (a.media?.popularity || 0),
  TRENDING_DESC: (a, b) => (b.media?.popularity || 0) - (a.media?.popularity || 0),
  START_DATE_DESC: (a, b) => (b.media?.seasonYear || 0) - (a.media?.seasonYear || 0),
  STARTED_ON_DESC: (a, b) => dateValue(b.startedAt) - dateValue(a.startedAt),
  FINISHED_ON_DESC: (a, b) => dateValue(b.completedAt) - dateValue(a.completedAt),
  PROGRESS_DESC: (a, b) => b.progress - a.progress
}

/**
 * @param {LibraryEntry[]} entries
 * @param {string | null | undefined} sort
 * @returns {LibraryEntry[]} a sorted copy, the most recently updated first for an unknown sort and between equals
 */
export function sortEntries (entries, sort) {
  const compare = SORTS[sort || ''] || SORTS.UPDATED_TIME_DESC
  return [...entries].sort((a, b) => compare(a, b) || SORTS.UPDATED_TIME_DESC(a, b) || a.key.localeCompare(b.key))
}

const plain = (text) => String(text || '').normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()

/**
 * @param {LibraryEntry[]} entries
 * @param {{ type?: 'movie' | 'tv' | null, status?: LibraryStatus | LibraryStatus[] | null, favourite?: boolean, list?: string | null, search?: string }} [filter]
 * @returns {LibraryEntry[]}
 */
export function filterEntries (entries, { type, status, favourite, list, search } = {}) {
  const words = plain(search).split(/\s+/).filter(Boolean)
  const statuses = status ? [status].flat() : null
  return entries.filter(entry => {
    if (type && entry.type !== type) return false
    if (statuses && !statuses.includes(entry.status)) return false
    if (favourite && !entry.favourite) return false
    if (list && !entry.lists.includes(list)) return false
    if (!words.length) return true
    const titles = plain(Object.values(entry.media?.title || {}).join(' '))
    return words.every(word => titles.includes(word))
  })
}

/**
 * "Continue Watching" of the movies and shows: started titles with something left to watch, a show waiting for its next
 * episode is left out.
 * @param {LibraryEntry[]} entries
 */
export function continueWatching (entries) {
  return entries.filter(entry => ['CURRENT', 'REPEATING'].includes(entry.status) && !isUpToDate(entry))
}

/**
 * Upcoming episodes of the shows on the list (not paused nor dropped), the soonest first.
 * @param {LibraryEntry[]} entries
 * @param {string} today YYYY-MM-DD
 */
export function upcomingEpisodes (entries, today) {
  return entries
    .filter(entry => entry.next?.date >= today && ['CURRENT', 'REPEATING', 'PLANNING', 'COMPLETED'].includes(entry.status))
    .sort((a, b) => a.next.date.localeCompare(b.next.date) || titleOf(a).localeCompare(titleOf(b)))
}

/**
 * Totals of the My Lists page.
 * @param {LibraryEntry[]} entries
 */
export function libraryStats (entries) {
  /** @type {Record<string, number>} */
  const counts = Object.fromEntries(STATUSES.map(status => [status, 0]))
  let movies = 0
  let episodes = 0
  let minutes = 0
  let scored = 0
  let scores = 0
  for (const entry of entries) {
    if (entry.status) counts[entry.status]++
    if (entry.score) {
      scored++
      scores += entry.score
    }
    const duration = entry.media?.duration || 0
    const repeating = entry.status === 'REPEATING'
    if (entry.type === 'movie') {
      if (entry.progress || repeating) movies++
      minutes += (entry.progress + entry.repeat + (repeating ? 1 : 0)) * duration
    } else {
      // A rewatch counts the whole show again; while rewatching, the first time is complete.
      const full = entry.total || entry.progress
      const seen = entry.progress + (entry.repeat + (repeating ? 1 : 0)) * full
      episodes += seen
      minutes += seen * duration
    }
  }
  return { total: entries.length, counts, movies, episodes, minutes, meanScore: scored ? Math.round((scores / scored) * 10) / 10 : 0 }
}

/**
 * A valid custom list name, '' when it cannot be used (empty or already taken, whatever the case).
 * @param {string} name
 * @param {string[]} existing
 */
export function listName (name, existing) {
  const clean = String(name || '').replace(/\s+/g, ' ').trim().slice(0, 60)
  return clean && !existing.some(other => other.toLowerCase() === clean.toLowerCase()) ? clean : ''
}

/**
 * Entries read from a file (library backup), null for anything that is not one.
 * @param {any} value
 * @param {number} now
 * @returns {LibraryEntry | null}
 */
export function sanitizeEntry (value, now) {
  if (!parseKey(value?.key)) return null
  const date = (fuzzy) => (Number.isInteger(fuzzy?.year) ? { year: fuzzy.year, month: fuzzy.month || null, day: fuzzy.day || null } : null)
  const time = (ms) => (Number.isFinite(ms) && ms > 0 && ms <= now ? ms : now)
  const count = (number) => Math.max(0, Math.floor(Number(number)) || 0)
  const entry = {
    ...createEntry(value.key, { ...value.media, title: value.media?.title || {} }, now),
    status: STATUSES.includes(value.status) ? value.status : null,
    progress: count(value.progress),
    score: normalizeScore(value.score),
    repeat: count(value.repeat),
    favourite: value.favourite === true,
    lists: Array.isArray(value.lists) ? [...new Set(value.lists.filter(name => typeof name === 'string' && name.trim()))] : [],
    startedAt: date(value.startedAt),
    completedAt: date(value.completedAt),
    addedAt: time(value.addedAt),
    updatedAt: time(value.updatedAt)
  }
  if (entry.type === 'movie') entry.progress = Math.min(entry.progress, 1)
  return isEmpty(entry) ? null : entry
}
