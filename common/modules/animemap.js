// The anime ids list of Fribb (github.com/Fribb/anime-lists), read when animap is down: without either of them, anime
// show up as TMDB series. Pure, tested by animemap.test.mjs (requests in tmdb.js fetchAnimeMap).
// iOS: AnimeMappingsService.swift.

export const ANIMAP_URL = 'https://animap.s0n1c.ca/mappings/all'
export const ANIME_LISTS_URL = 'https://raw.githubusercontent.com/Fribb/anime-lists/master/anime-list-mini.json'

const positive = (value) => {
  const number = Number(value)
  return Number.isInteger(number) && number > 0 ? number : 0
}

/** TMDB ids of an item: { tv: 26209 }, { movie: [128] }, or a bare number in the older lists. */
function tmdbIds (item) {
  const ids = item.themoviedb_id
  if (!ids) return []
  const list = (value) => [value].flat().map(positive).filter(Boolean)
  if (typeof ids !== 'object') return list(ids).map(id => [item.type === 'MOVIE' ? 'tmdb_movie_id' : 'tmdb_show_id', id])
  return [...list(ids.movie).map(id => ['tmdb_movie_id', id]), ...list(ids.tv).map(id => ['tmdb_show_id', id])]
}

/**
 * Items of the Fribb list in the shape of those of animap. A TMDB show is several AniList titles (seasons, OVAs): the
 * reader keeps the last one it sees, so the first season comes last.
 * @param {any} json
 * @returns {Array<{ anilist_id: number, mal_id?: number, tmdb_movie_id?: number, tmdb_show_id?: number, media_type: string, animeplanet_id: string, tvdb_id?: number, tvdb_season?: number }>}
 */
export function animeListEntries (json) {
  const entries = []
  for (const item of Array.isArray(json) ? json : []) {
    const anilistId = positive(item?.anilist_id)
    if (!anilistId) continue
    const base = { anilist_id: anilistId, mal_id: positive(item.mal_id) || undefined, media_type: item.type || 'TV', animeplanet_id: item['anime-planet_id'] || '', tvdb_id: positive(item.tvdb_id) || undefined, tvdb_season: item.season?.tvdb }
    const ids = tmdbIds(item)
    const first = item.type === 'TV' && (item.season?.tmdb ?? 1) === 1
    if (!ids.length) entries.push({ first, entry: base })
    for (const [field, id] of ids) entries.push({ first, entry: { ...base, [field]: id } })
  }
  entries.reverse()
  return [...entries.filter(({ first }) => !first), ...entries.filter(({ first }) => first)].map(({ entry }) => /** @type {any} */ (entry))
}
