import { writable, derived } from 'simple-store-svelte'
import { anilistClient } from '@/modules/anilist.js'
import { tmdbClient } from '@/modules/tmdb.js'
import { cache, malListEntry } from '@/modules/cache.js'
import { settings } from '@/modules/settings.js'
import Helper from '@/modules/helper.js'
import { library } from '@/modules/library/store.js'
import { parseKey, titleOf } from '@/modules/library/logic.js'
import { today } from '@/modules/library/library.js'
import { FOR_YOU_ROWS } from '@/modules/homesections.js'
import { chooseSeeds, tasteOf, rankSuggestions, ROW_LIMIT } from './logic.js'

// "For You" rows of Home (routes/home/components/ForYouSection.svelte shows them, hidden while there is nothing to
// suggest): movies and series from the library, anime from the AniList or MyAnimeList list. Rules in logic.js.

/**
 * @typedef {import('./logic.js').Opinion} Opinion
 * @typedef {{ media: any, label: string }} Suggested
 */

const label = (seed) => `Similar to ${seed.title}`
/** Formats chosen for the row in Settings > Home sections, all of them when empty. */
const formatsOf = (title) => settings.value.homeSections.find(([other]) => other === title)?.[2] || []

/** What the row depends on, as text: it loads again when this changes. Empty: nothing to start from. */
function stateOf (items, listed) {
  const seeds = chooseSeeds(items, Date.now())
  return seeds.length ? `${seeds.map(({ key }) => key).join()}|${listed}` : ''
}

// Movies & series

/** @returns {Opinion[]} */
const libraryOpinions = (entries) => Object.values(entries).map(entry => ({
  key: entry.key,
  title: titleOf(entry),
  genres: entry.media?.genres,
  status: entry.status,
  score: entry.score,
  favourite: entry.favourite,
  progress: entry.progress,
  updatedAt: entry.updatedAt
}))
/** A title already watched, planned, rated or a favourite is not a suggestion. */
const isListed = (entry) => !!entry && !!(entry.status || entry.score || entry.favourite)

/** @returns {Promise<Suggested[]>} */
async function suggestWestern () {
  const items = libraryOpinions(library.value)
  const seeds = chooseSeeds(items, Date.now())
  if (!seeds.length) return []
  await tmdbClient.animeMapLoaded()
  const day = today()
  const formats = formatsOf(FOR_YOU_ROWS[0])
  const found = new Map()
  let answers = 0
  const groups = await Promise.all(seeds.map(async (seed) => {
    const { type, id } = parseKey(seed.key)
    const details = await Promise.resolve(tmdbClient.getDetails(id, type)).catch(() => null)
    if (details) answers++
    const candidates = []
    // What TMDB calls similar only shares keywords: worth less than what its users recommend.
    for (const [item, match] of [...(details?.recommendations || []).map(item => [item, 1]), ...(details?.similar || []).map(item => [item, 0.4])]) {
      const raw = { media_type: type, ...item }
      const key = `${raw.media_type}-${raw.id}`
      const released = raw.release_date || raw.first_air_date
      // Anime have their own row, from AniList.
      const anime = !!tmdbClient.tmdbToAnilist[key] || (raw.original_language === 'ja' && raw.genre_ids?.includes(16))
      if (anime || !raw.poster_path || !released || released > day || !(raw.vote_count >= 10)) continue
      if (raw.adult && settings.value.adult === 'none') continue
      if (formats.length && formats.includes('MOVIE') !== formats.includes('TV') && !formats.includes(raw.media_type === 'movie' ? 'MOVIE' : 'TV')) continue
      if (!found.has(key)) found.set(key, raw)
      candidates.push({ key, genres: (raw.genre_ids || []).map(genre => tmdbClient.getTmdbGenre(genre)), vote: raw.vote_average, votes: raw.vote_count, match })
    }
    return { seed, candidates }
  }))
  if (!answers) throw new Error('TMDB did not answer')
  const suggestions = rankSuggestions(groups, { taste: tasteOf(items), excluded: key => isListed(library.value[key]) })
  const suggested = suggestions.map(({ key, seed }) => ({ media: tmdbClient.normalizeMedia(found.get(key)), label: label(seed) }))
  await cache.updateMedia(suggested.map(({ media }) => media))
  return suggested
}

// Anime

/** The anime list of the account: { items, listed: ids already on it (AniList or MyAnimeList ones) }. */
function animeOpinions (res) {
  /** @type {Map<number, Opinion>} */
  const items = new Map()
  if (Helper.isAniAuth()) {
    for (const { media } of (res?.data?.MediaListCollection?.lists || []).flatMap(list => list.entries || [])) {
      const entry = media?.mediaListEntry
      if (!media?.id || !entry) continue
      items.set(media.id, { key: media.id, title: anilistClient.title(media), genres: media.genres, status: entry.status, score: entry.score, favourite: media.isFavourite, progress: entry.progress, updatedAt: entry.updatedAt * 1000 || 0 })
    }
  } else {
    for (const { node } of res?.data?.MediaList || []) {
      const entry = malListEntry(node?.id, node?.my_list_status)
      if (!entry) continue
      items.set(node.id, { key: node.id, title: node.alternative_titles?.en || node.title, genres: node.genres?.map(genre => genre.name), status: entry.status, score: entry.score, progress: entry.progress, updatedAt: Date.parse(node.my_list_status.updated_at) || 0 })
    }
  }
  return { items: [...items.values()], listed: new Set(items.keys()) }
}

/** @returns {Promise<Suggested[]>} */
async function suggestAnime () {
  const { items, listed } = animeOpinions(await Helper.userLists({}))
  const seeds = chooseSeeds(items, Date.now())
  if (!seeds.length) return []
  const isAni = Helper.isAniAuth()
  // Sorted: the same seeds in another order are the same question.
  const ids = seeds.map(({ key }) => Number(key)).sort((a, b) => a - b)
  const res = await anilistClient.recommendedBy(isAni ? { id: ids } : { idMal: ids })
  if (!res?.data?.seeds) throw new Error(res?.errors?.[0]?.message || 'AniList did not answer')
  const answers = new Map(res.data.seeds.map(answer => [isAni ? answer.id : answer.idMal, answer.recommended]))
  const malIds = new Map()
  const groups = seeds.map(seed => ({
    seed,
    candidates: (answers.get(seed.key) || []).filter(media => !media.isAdult || settings.value.adult !== 'none').map(media => {
      malIds.set(media.id, media.idMal)
      return { key: media.id, genres: media.genres, vote: (media.averageScore || 0) / 10, votes: media.averageScore ? media.popularity : 0 }
    })
  }))
  const suggestions = rankSuggestions(groups, { taste: tasteOf(items), excluded: key => listed.has(isAni ? key : malIds.get(key)) })
  if (!suggestions.length) return []
  const found = await tmdbClient.injectTmdbImages(await anilistClient.searchAllIDS({ id: suggestions.map(({ key }) => key) }))
  const medias = new Map((found?.data?.Page?.media || []).filter(Boolean).map(media => [media.id, media]))
  const formats = formatsOf(FOR_YOU_ROWS[1])
  return suggestions
    .map(({ key, seed }) => ({ media: medias.get(Number(key)), label: label(seed) }))
    .filter(({ media }) => media && !media.mediaListEntry?.status && media.status !== 'NOT_YET_RELEASED' && (!formats.length || formats.includes(media.format)))
}

/**
 * Cards of suggestions still being looked for. The label of a card is known before its media resolves.
 * @param {Promise<Suggested[]>} suggested
 */
function toCards (suggested) {
  const cards = Array.from({ length: ROW_LIMIT }, (_, index) => {
    const card = { label: null, data: null }
    card.data = suggested.then(list => {
      card.label = list[index]?.label ?? null
      return list[index]?.media
    })
    return card
  })
  return Object.assign(cards, { hasNextPage: Promise.resolve(false) })
}

/** `changes`: store of what the row depends on (see stateOf). */
export function forYouSections () {
  const section = (title, suggest, changes, variables) => ({
    title,
    sort: 'N/A',
    format: [],
    variables: { disableSearch: true, ...variables },
    forYou: { changes, shown: null },
    load: (page = 1) => page > 1 ? Object.assign([], { hasNextPage: Promise.resolve(false) }) : toCards(suggest()),
    preview: writable()
  })
  const signedIn = Helper.isAuthorized()
  return [
    section(FOR_YOU_ROWS[0], suggestWestern, derived(library, entries => stateOf(libraryOpinions(entries), Object.values(entries).filter(isListed).length)), { western: true }),
    {
      ...section(FOR_YOU_ROWS[1], suggestAnime, derived(signedIn ? Helper.getClient().userLists : writable(), (lists, set) => {
        Promise.resolve(lists).then(res => {
          const { items, listed } = animeOpinions(res)
          set(stateOf(items, listed.size))
        }).catch(() => {}) // the lists did not load: what is shown stays
      }, ''), { western: false }),
      hide: !signedIn
    }
  ]
}
