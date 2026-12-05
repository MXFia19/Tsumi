// Scrobble bodies of the trackers other than Trakt, built from the Trakt-shaped target of trakt.js mediaTarget
// ({ movie: { ids } } or { show: { ids }, episode: { season, number } }). Pure: tested by scrobbletargets.test.mjs.

/**
 * Percentage sent to a tracker: 0-100, two decimals at most.
 * @param {any} progress
 */
export function scrobbleProgress (progress) {
  const value = Math.min(100, Math.max(0, Number(progress) || 0))
  return Math.round(value * 100) / 100
}

/**
 * MDBList: the season and the episode go inside `show`; app_name is shown as "Scrobbling from Tsumi".
 * @param {any} target
 * @param {number} progress
 * @param {string} [version]
 */
export function mdblistBody (target, progress, version) {
  const item = target.movie
    ? { movie: { ids: target.movie.ids } }
    : { show: { ids: target.show.ids, season: target.episode.season, episode: target.episode.number } }
  return { ...item, progress: scrobbleProgress(progress), app_name: 'Tsumi', ...(version ? { app_version: version } : {}) }
}

/**
 * Simkl, anime: its own ids, every season its own title with episodes from 1 like AniList, so the episode of the app
 * is sent as it is.
 * @param {number} anilistId
 * @param {number | null | undefined} malId
 * @param {number} episode
 */
export function simklAnimeTarget (anilistId, malId, episode) {
  /** @type {Record<string, number>} */
  const ids = { anilist: anilistId }
  if (Number.isInteger(malId) && Number(malId) > 0) ids.mal = Number(malId)
  return { anime: { ids }, episode: { number: Math.max(1, Math.floor(Number(episode) || 1)) } }
}

/**
 * Simkl: movies and shows in the Trakt shape, anime in their own.
 * @param {any} target
 * @param {number} progress
 */
export function simklBody (target, progress) {
  return { ...target, progress: scrobbleProgress(progress) }
}

/**
 * Simkl locks the writes of a user for 20 s after each one: HTTP 400 RATE_LIMIT (not 429).
 * @param {number} status
 * @param {any} data
 */
export function simklWriteLocked (status, data) {
  if (status !== 400 || !data) return false
  return [data.error, data.code, data.message].some(value => typeof value === 'string' && /rate[_ ]?limit/i.test(value))
}
