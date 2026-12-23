import Helper from '@/modules/helper.js'
import { cache, mediaCache, malListEntry } from '@/modules/cache.js'
import { tmdbClient } from '@/modules/tmdb.js'

/**
 * Status of every anime of the AniList or MyAnimeList list, by AniList id. Empty when signed out, or when the list did
 * not load.
 * @returns {Promise<Map<number, string>>}
 */
export async function animeStatuses () {
  const statuses = new Map()
  if (!Helper.isAuthorized()) return statuses
  const res = await Promise.resolve(Helper.userLists({})).catch(() => null)
  if (Helper.isAniAuth()) {
    for (const { media } of (res?.data?.MediaListCollection?.lists || []).flatMap(list => list.entries || [])) {
      if (media?.mediaListEntry?.status) statuses.set(media.id, media.mediaListEntry.status)
    }
  } else {
    const byMal = new Map((res?.data?.MediaList || []).map(({ node }) => [node?.id, malListEntry(node?.id, node?.my_list_status)?.status]))
    await tmdbClient.animeMapLoaded()
    for (const [id, { idMal }] of Object.entries(tmdbClient.anilistToTmdb)) {
      const status = byMal.get(idMal)
      if (status) statuses.set(Number(id), status)
    }
  }
  return statuses
}

/**
 * Already seen: the library says it for movies and series, the AniList or MyAnimeList list for anime.
 * @param {{ key: string }} credit
 * @param {Record<string, any>} entries the library
 * @param {Map<number, string>} animes see animeStatuses
 */
export function isSeen ({ key }, entries, animes) {
  const anilistId = tmdbClient.tmdbToAnilist[key]
  // The cache first: it has what was just changed.
  const status = anilistId ? mediaCache.value[anilistId]?.mediaListEntry?.status || animes.get(anilistId) : entries[key]?.status
  return status === 'COMPLETED' || status === 'REPEATING'
}

/**
 * The medias of titles of a filmography, in their order. The ones AniList has come from it: the card and the details show
 * the anime, with its list entry.
 * @param {import('./logic.js').Credit[]} credits
 * @returns {Promise<any[]>}
 */
export async function creditMedias (credits) {
  const list = await tmdbClient.withAniList(credits.map(({ item }) => tmdbClient.normalizeMedia(item)))
  await cache.updateMedia(list.filter(media => typeof media.id === 'string'))
  return list
}
