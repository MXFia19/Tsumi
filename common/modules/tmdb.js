import Bottleneck from 'bottleneck'
import { cache, caches } from '@/modules/cache.js'
import { anilistClient } from '@/modules/anilist.js'
import { releaseRegions, movieReleaseNodes, MOVIE_WINDOW_DAYS } from '@/modules/schedule/movies.js'
import { TTL, expiresIn, tmdbDetailsTtl, tmdbSeasonTtl, isTmdbCopy } from '@/modules/cachepolicy.js'
import { toLocalDate } from '@/modules/dates.js'
import { ANIMAP_URL, ANIME_LISTS_URL, animeListEntries } from '@/modules/animemap.js'
import { peopleOf } from '@/modules/people/logic.js'
import { status } from '@/modules/networking.js'
import Debug from 'debug'
const debug = Debug('ui:tmdb')

const TMDB_API_KEY = atob('OTgwMWI2YjA1NDhhZDU3NTgxZDExMWVhNjkwYzg1Yzg=')

const TMDB_GENRES = {
  28: 'Action',
  12: 'Adventure',
  16: 'Animation',
  35: 'Comedy',
  80: 'Crime',
  99: 'Documentary',
  18: 'Drama',
  10751: 'Family',
  14: 'Fantasy',
  36: 'History',
  27: 'Horror',
  10402: 'Music',
  9648: 'Mystery',
  10749: 'Romance',
  878: 'Sci-Fi',
  10770: 'TV Movie',
  53: 'Thriller',
  10752: 'War',
  37: 'Western',
  10759: 'Action & Adventure',
  10762: 'Kids',
  10763: 'News',
  10764: 'Reality',
  10765: 'Sci-Fi & Fantasy',
  10766: 'Soap',
  10767: 'Talk',
  10768: 'War & Politics'
}

const TMDB_GENRE_NAME_TO_ID = Object.fromEntries(Object.entries(TMDB_GENRES).map(([id, name]) => [name, Number(id)]))

// TMDB answers are TTL entries of the mappings cache (cache.js, policy in cachepolicy.js): details and seasons stay
// fresh for hours while a show airs and weeks once it ended, and "Reset caches" clears them. Keys carry the media
// type: a show and a movie can have the same TMDB id (the media ids "tmdb-<id>" do not, see cachedCopy in cache.js).
const offline = () => !!status.value?.match?.(/offline/i)

/**
 * Cached TMDB answer, or `request()` cached until `expiry(answer)`. A failed request (null) is not cached: the
 * previous answer (even expired) is returned instead.
 * @param {string} key
 * @param {() => Promise<any>} request
 * @param {(answer: any) => number} expiry expiry timestamp of an answer
 */
function cachedTmdb (key, request, expiry) {
  const cached = cache.cachedEntry(caches.MAPPINGS, key, offline())
  if (cached) return cached
  return cache.cacheEntry(caches.MAPPINGS, key, {}, request().catch(() => null), expiry)
}

export const tmdbGenreList = [
  'Action', 'Action & Adventure', 'Adventure', 'Animation', 'Comedy', 'Crime',
  'Documentary', 'Drama', 'Family', 'Fantasy', 'History', 'Horror', 'Kids',
  'Music', 'Mystery', 'Reality', 'Romance', 'Sci-Fi', 'Sci-Fi & Fantasy',
  'Thriller', 'War', 'War & Politics', 'Western'
]

class TMDBClient {
  limiter = new Bottleneck({
    reservoir: 40,
    reservoirRefreshAmount: 40,
    reservoirRefreshInterval: 1000,
    maxConcurrent: 20,
    minTime: 25
  })

  rateLimitPromise = null
  animeMap = []
  mapAskedAt = 0
  tmdbToAnilist = {}
  anilistToTmdb = {}

  constructor () {
    debug('Initializing TMDB Client')
    this.limiter.on('failed', async (error) => {
      debug('Rate limit or error hit', error)
      if (error.status === 429) {
        const resetTime = (Number(error.headers?.get('retry-after')) || 10) * 1000
        if (!this.rateLimitPromise) this.rateLimitPromise = new Promise(resolve => setTimeout(resolve, resetTime))
        return resetTime
      }
      return null
    })

    this.mapPromise = this.fetchAnimeMap()
  }

  tvdbToken = null
  tvdbTokenExpiry = 0

  async getTvdbToken () {
    if (this.tvdbToken && Date.now() < this.tvdbTokenExpiry) return this.tvdbToken
    try {
      const res = await fetch('https://api4.thetvdb.com/v4/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ apikey: '2fa11d19-0298-4c09-9a20-b5ae84a07619' })
      })
      const data = await res.json()
      if (data?.data?.token) {
        this.tvdbToken = data.data.token
        this.tvdbTokenExpiry = Date.now() + 1000 * 60 * 60 * 23
        return this.tvdbToken
      }
    } catch (e) {
      debug('TVDB login failed', e)
    }
    return null
  }

  /** The anime map, asked again when it could not be loaded (at most once a minute). @returns {Promise<boolean>} loaded */
  async animeMapLoaded () {
    await this.mapPromise
    if (!this.animeMap.length && Date.now() - this.mapAskedAt > 60_000) await (this.mapPromise = this.fetchAnimeMap())
    return this.animeMap.length > 0
  }

  async fetchAnimeMap () {
    debug('Fetching TMDB/TVDB to Anilist mappings...')
    this.mapAskedAt = Date.now()
    try {
      const read = async (url) => {
        const res = await fetch(url)
        if (!res.ok) throw new Error(`${new URL(url).host} answered ${res.status}`)
        return res.json()
      }
      const json = await read(ANIMAP_URL).catch(error => {
        debug('animap is down, reading the anime list of Fribb', error)
        return read(ANIME_LISTS_URL).then(animeListEntries)
      })
      if (json && typeof json === 'object') {
        const arr = Object.values(json)
        this.animeMap = arr
        for (const item of arr) {
          if (item.anilist_id) {
            const tmdbId = item.tmdb_movie_id || item.tmdb_show_id
            if (tmdbId) {
              const tmdbType = item.tmdb_movie_id ? 'movie' : 'tv'
              this.tmdbToAnilist[`${tmdbType}-${tmdbId}`] = item.anilist_id
            }
            this.anilistToTmdb[item.anilist_id] = {
              id: tmdbId,
              type: item.media_type || (item.tmdb_movie_id ? 'MOVIE' : 'TV'),
              kind: item.tmdb_movie_id ? 'movie' : 'tv', // of the id (a film of a show can have the id of the show)
              idMal: item.mal_id,
              anime_planet_id: item.animeplanet_id || '',
              tvdb_id: item.tvdb_id,
              tvdb_season: item.tvdb_season,
              tvdb_epoffset: item.tvdb_epoffset
            }
          }
        }
      }
      debug(`Loaded ${this.animeMap.length} animap mappings`)
    } catch (e) {
      debug('Failed to load anime mappings', e)
    }
  }

  handleRequest = this.limiter.wrap(async (endpoint, params = {}) => {
    await this.rateLimitPromise
    const url = new URL(`https://api.themoviedb.org/3${endpoint.toLowerCase()}`)
    url.searchParams.append('api_key', TMDB_API_KEY)
    for (const [key, value] of Object.entries(params)) {
      if (value !== undefined) url.searchParams.append(key, value)
    }

    const res = await fetch(url)
    if (!res.ok) throw res
    return await res.json()
  })

  getTmdbGenre (id) {
    return TMDB_GENRES[id] || 'Unknown'
  }

  /**
   * Media object of a TMDB item. A title animap maps to AniList gets its AniList id (Sora matching and Stremio catalogs
   * open the AniList entry): that TMDB copy is never cached (cache.js updateMedia, isTmdbCopy), lists that show it use
   * withAniList.
   */
  normalizeMedia (tmdbItem) {
    if (!tmdbItem) return null
    const isTv = tmdbItem.media_type === 'tv' || tmdbItem.first_air_date
    const tmdbType = isTv ? 'tv' : 'movie'
    const id = tmdbItem.id
    const anilistId = this.tmdbToAnilist[`${tmdbType}-${id}`]

    return {
      id: anilistId || `tmdb-${id}`,
      idTmdb: id,
      originalLanguage: tmdbItem.original_language,
      title: {
        romaji: tmdbItem.name || tmdbItem.original_name || tmdbItem.title || tmdbItem.original_title || 'Unknown Title',
        english: tmdbItem.name || tmdbItem.title || tmdbItem.original_name || tmdbItem.original_title || 'Unknown Title',
        native: tmdbItem.original_name || tmdbItem.original_title || tmdbItem.name || tmdbItem.title || 'Unknown Title',
        userPreferred: tmdbItem.name || tmdbItem.title || tmdbItem.original_name || tmdbItem.original_title || 'Unknown Title'
      },
      coverImage: {
        extraLarge: tmdbItem.poster_path ? `https://image.tmdb.org/t/p/w500${tmdbItem.poster_path}` : null,
        medium: tmdbItem.poster_path ? `https://image.tmdb.org/t/p/w342${tmdbItem.poster_path}` : null,
        color: null
      },
      bannerImage: tmdbItem.backdrop_path ? `https://image.tmdb.org/t/p/w1280${tmdbItem.backdrop_path}` : null,
      description: tmdbItem.overview,
      format: isTv ? 'TV' : 'MOVIE',
      episodes: isTv ? null : 1,
      averageScore: tmdbItem.vote_average ? Math.round(tmdbItem.vote_average * 10) : null,
      popularity: tmdbItem.popularity,
      isAdult: tmdbItem.adult || false,
      genres: (tmdbItem.genre_ids || []).map(id => this.getTmdbGenre(id)),
      tags: [],
      synonyms: [],
      streamingEpisodes: [],
      stats: null,
      seasonYear: tmdbItem.first_air_date ? parseInt(tmdbItem.first_air_date.substring(0, 4)) : (tmdbItem.release_date ? parseInt(tmdbItem.release_date.substring(0, 4)) : null),
      status: tmdbItem.status
        ? (['Ended', 'Canceled', 'Finished'].some(s => tmdbItem.status?.includes(s)) ? 'FINISHED' : ['Returning Series', 'Released', 'In Production', 'Post Production', 'Pilot', 'Airing'].some(s => tmdbItem.status?.includes(s)) ? 'RELEASING' : 'NOT_YET_RELEASED')
        : ((tmdbItem.release_date || tmdbItem.first_air_date) ? (new Date(tmdbItem.release_date || tmdbItem.first_air_date).getTime() <= (new Date().getTime() + 86400000) ? 'RELEASING' : 'NOT_YET_RELEASED') : 'RELEASING'),
      isTmdb: true,
      logo: tmdbItem.images?.logos?.find(l => l.iso_639_1 === 'en') || tmdbItem.images?.logos?.[0] ? `https://image.tmdb.org/t/p/w500${(tmdbItem.images?.logos?.find(l => l.iso_639_1 === 'en') || tmdbItem.images?.logos?.[0]).file_path}` : null
    }
  }

  async search (variables = {}) {
    debug('TMDB Search', variables)

    let sort = variables.sort
    if (Array.isArray(sort)) sort = sort[0]

    const formats = Array.isArray(variables.format_in) ? variables.format_in : (variables.format ? (Array.isArray(variables.format) ? variables.format : [variables.format]) : [])
    const fetchMovies = formats.length === 0 || formats.includes('MOVIE')
    const fetchTv = formats.length === 0 || formats.includes('TV')
    const types = []
    if (fetchMovies) types.push('movie')
    if (fetchTv) types.push('tv')

    const getGenreIds = (t, exclude) => {
      const genres = exclude ? (variables.genre_not || []) : (variables.tmdbGenres || variables.genre || [])
      if (genres.length === 0) return []
      return genres.map(name => {
        const id = TMDB_GENRE_NAME_TO_ID[name]
        if (t === 'tv') {
          if (name === 'Action' || name === 'Adventure') return 10759
          if (name === 'Sci-Fi' || name === 'Fantasy') return 10765
          if (name === 'Horror' || name === 'Thriller') return 9648
          if (name === 'War') return 10768
          if (name === 'Romance') return 10766
        }
        if (t === 'movie') {
          if (name === 'Action & Adventure') return [28, 12]
          if (name === 'Sci-Fi & Fantasy') return [878, 14]
          if (name === 'War & Politics') return 10752
        }
        return id
      }).flat().filter(id => {
        const movieIds = [28, 12, 16, 35, 80, 99, 18, 10751, 14, 36, 27, 10402, 9648, 10749, 878, 10770, 53, 10752, 37]
        const tvIds = [10759, 16, 35, 80, 99, 18, 10751, 10762, 9648, 10763, 10764, 10765, 10766, 10767, 10768, 37]
        return t === 'movie' ? movieIds.includes(id) : tvIds.includes(id)
      })
    }

    const fetchResults = await Promise.all(types.map(async (type) => {
      let endpoint = `/discover/${type}`
      const params = { page: variables.page || 1 }

      const genreIds = getGenreIds(type)
      const excludeGenreIds = getGenreIds(type, true)
      const hasGenres = genreIds.length > 0
      const hasYear = !!variables.year
      const isTrending = sort === 'TRENDING_DESC' || !sort

      if (isTrending && !hasGenres && !hasYear && !variables.excludeAnime && excludeGenreIds.length === 0) {
        endpoint = `/trending/${type}/week`
      } else {
        endpoint = `/discover/${type}`
        if (isTrending || sort === 'POPULARITY_DESC' || sort === 'TRENDING_DESC') {
          params.sort_by = 'popularity.desc'
        } else if (sort.includes('POPULARITY')) params.sort_by = sort.includes('DESC') ? 'popularity.desc' : 'popularity.asc'
        else if (sort.includes('SCORE')) params.sort_by = sort.includes('DESC') ? 'vote_average.desc' : 'vote_average.asc'
        else if (sort.includes('DATE') || sort.includes('START_DATE')) params.sort_by = sort.includes('DESC') ? (type === 'movie' ? 'primary_release_date.desc' : 'first_air_date.desc') : (type === 'movie' ? 'primary_release_date.asc' : 'first_air_date.asc')
        else if (sort.includes('TITLE')) params.sort_by = sort.includes('DESC') ? (type === 'movie' ? 'original_title.desc' : 'original_name.desc') : (type === 'movie' ? 'original_title.asc' : 'original_name.asc')

        if (hasGenres) params.with_genres = genreIds.join(',')
        if (excludeGenreIds.length > 0) params.without_genres = excludeGenreIds.join(',')
        if (hasYear) params[type === 'movie' ? 'primary_release_year' : 'first_air_date_year'] = variables.year
        if (variables.excludeAnime) params.without_original_language = 'ja,zh,ko'
      }

      try {
        const res = await this.handleRequest(endpoint, params)
        return { type, res }
      } catch (e) {
        debug(`Fetch failed for ${type}`, e)
        return { type, res: { results: [], total_pages: 0 } }
      }
    }))

    const results = []
    let hasNextPage = false

    const movieRes = fetchResults.find(r => r.type === 'movie')?.res
    const tvRes = fetchResults.find(r => r.type === 'tv')?.res

    const movieItems = movieRes?.results || []
    const tvItems = tvRes?.results || []

    hasNextPage = (movieRes?.page < movieRes?.total_pages) || (tvRes?.page < tvRes?.total_pages)

    const maxLength = Math.max(movieItems.length, tvItems.length)
    for (let i = 0; i < maxLength; i++) {
      if (movieItems[i]) results.push(this.normalizeMedia(movieItems[i]))
      if (tvItems[i]) results.push(this.normalizeMedia(tvItems[i]))
    }

    if (types.length > 1) {
      results.sort((a, b) => (b.popularity || 0) - (a.popularity || 0))
    }

    const media = await this.withAniList(results)
    await cache.updateMedia(media)

    return {
      data: {
        Page: {
          pageInfo: {
            hasNextPage
          },
          media
        }
      }
    }
  }

  /**
   * TMDB titles mapped to AniList (normalizeMedia gives them the AniList id) as their AniList media, with the TMDB
   * banner and logo (like iOS TMDBService.merge); the ones AniList does not answer stay TMDB titles ("tmdb-<id>").
   * The TMDB copy was merged over the AniList media before: cached, it replaced its title, format, episodes and status,
   * and its isTmdb / idTmdb stayed for good.
   * @param {any[]} list normalized TMDB media
   * @returns {Promise<any[]>}
   */
  async withAniList (list) {
    const ids = [...new Set(list.filter(isTmdbCopy).map(item => item.id))]
    if (!ids.length) return list
    const res = await Promise.resolve(anilistClient.searchAllIDS({ id: ids })).catch(error => {
      debug('Failed to get the AniList media of mapped TMDB titles', error)
      return null
    })
    const found = new Map((res?.data?.Page?.media || []).filter(media => media?.id).map(media => [media.id, media]))
    return list.map(item => {
      if (!isTmdbCopy(item)) return item
      const anime = found.get(item.id)
      if (!anime) return { ...item, id: `tmdb-${item.idTmdb}` }
      return { ...anime, bannerImage: item.bannerImage || anime.bannerImage, logo: item.logo || anime.logo }
    })
  }

  getSchedule = this.limiter.wrap(async (pageArg = 1) => {
    const page = typeof pageArg === 'object' ? (pageArg.page || 1) : pageArg
    debug('TMDB Schedule', page)

    try {
      let res = await this.handleRequest('/tv/on_the_air', { page }).catch(() => ({ results: [] }))
      if (!res.results || res.results.length === 0) {
        res = await this.handleRequest('/tv/popular', { page }).catch(() => ({ results: [] }))
      }

      const westernOnly = (res.results || []).filter(item => {
        const isAsianLanguage = ['ja', 'zh', 'ko'].includes(item.original_language)
        const isAsianCountry = item.origin_country?.some(c => ['JP', 'CN', 'KR'].includes(c))
        const isMappedAnime = !!this.tmdbToAnilist[`tv-${item.id}`] || !!this.tmdbToAnilist[`movie-${item.id}`]
        return !isAsianLanguage && !isAsianCountry && !isMappedAnime
      })

      const detailedResults = await Promise.all(westernOnly.map(async (item) => {
        try {
          const details = await this.getDetails(item.id, 'tv')
          let ep = details?.next_episode_to_air || details?.last_episode_to_air

          if ((!details?.next_episode_to_air || toLocalDate(details?.next_episode_to_air?.air_date) < toLocalDate(new Date())) && details?.externalIds?.imdb_id) {
            try {
              const imdbId = details.externalIds.imdb_id
              const tvmazeRes = await fetch(`https://api.tvmaze.com/lookup/shows?imdb=${imdbId}`).then(r => r.ok ? r.json() : null)
              if (tvmazeRes?._links?.nextepisode?.href) {
                const nextEp = await fetch(tvmazeRes._links.nextepisode.href).then(r => r.ok ? r.json() : null)
                if (nextEp) {
                  ep = {
                    air_date: nextEp.airdate,
                    episode_number: nextEp.number,
                    season_number: nextEp.season,
                    name: nextEp.name
                  }
                }
              }
            } catch (e) {
            }
          }

          if (ep && ep.air_date) {
            const media = this.normalizeMedia({ ...item, ...details })
            media.next_episode_to_air = details.next_episode_to_air
            media.last_episode_to_air = details.last_episode_to_air
            const airDateStr = ep.air_date
            const airDate = airDateStr ? (airDateStr.includes('T') ? new Date(airDateStr) : new Date(`${airDateStr}T23:59:59`)) : new Date()
            media.airingSchedule = {
              nodes: [{
                episode: ep.episode_number,
                airingAt: Math.floor(airDate.getTime() / 1000)
              }]
            }
            return media
          }
        } catch (e) {
        }
        return null
      }))

      const mediaList = detailedResults.filter(Boolean).sort((a, b) => {
        const aTime = a.airingSchedule?.nodes?.[0]?.airingAt || 0
        const bTime = b.airingSchedule?.nodes?.[0]?.airingAt || 0
        return aTime - bTime
      })

      await cache.updateMedia(mediaList)
      return {
        data: {
          Page: {
            pageInfo: { hasNextPage: res.page < res.total_pages },
            media: mediaList
          }
        }
      }
    } catch (e) {
      return { data: { Page: { pageInfo: { hasNextPage: false }, media: [] } } }
    }
  })

  /**
   * Release dates of a movie (TMDB /movie/{id}/release_dates results), kept 12 hours: digital dates are often
   * added late.
   */
  async getReleaseDates (tmdbId) {
    const results = await cachedTmdb(`tmdb-release-dates-movie-${tmdbId}`, async () => {
      const data = await this.handleRequest(`/movie/${tmdbId}/release_dates`)
      return data ? (data.results || []) : null
    }, () => expiresIn(TTL.tmdbReleaseDates))
    return results || []
  }

  /**
   * Upcoming movies of the schedule (modules/schedule/movies.js): theatrical releases in the first two release
   * regions and digital releases (first region and US) of the next MOVIE_WINDOW_DAYS days, most popular first,
   * each with its release dates as airingSchedule nodes. Anime movies known to AniList are left out like in
   * getSchedule.
   * @param {{ page?: number, theatrical?: boolean, digital?: boolean, regions?: string[] }} [options]
   */
  async getMovieSchedule ({ page = 1, theatrical = true, digital = true, regions = releaseRegions(globalThis.navigator?.languages?.length ? globalThis.navigator.languages : [globalThis.navigator?.language]) } = {}) {
    debug('TMDB Movie Schedule', page, regions)
    try {
      const now = Date.now()
      const day = (time) => new Date(time).toISOString().slice(0, 10)
      const window = { 'release_date.gte': day(now), 'release_date.lte': day(now + MOVIE_WINDOW_DAYS * 86_400_000), sort_by: 'popularity.desc', include_adult: false, page }
      const unique = (list) => list.filter((region, index) => region && list.indexOf(region) === index)
      const queries = []
      if (theatrical) for (const region of unique([regions[0], regions[1] || 'US'])) queries.push({ region, with_release_type: '2|3' })
      if (digital) for (const region of unique([regions[0], 'US'])) queries.push({ region, with_release_type: '4' })
      const pages = await Promise.all(queries.map(query => this.handleRequest('/discover/movie', { ...window, ...query }).catch(() => null)))
      const seen = new Set()
      const items = pages.flatMap(res => res?.results || []).filter(item => {
        if (!item?.id || item.adult || seen.has(item.id) || this.tmdbToAnilist[`movie-${item.id}`]) return false
        seen.add(item.id)
        return true
      })
      const mediaList = (await Promise.all(items.map(async (item) => {
        const nodes = movieReleaseNodes(await this.getReleaseDates(item.id), { regions, theatrical, digital, now })
        if (!nodes.length) return null
        const media = this.normalizeMedia({ ...item, media_type: 'movie' })
        media.airingSchedule = { nodes }
        return media
      }))).filter(Boolean)
      await cache.updateMedia(mediaList)
      return {
        data: {
          Page: {
            pageInfo: { hasNextPage: pages.some(res => res && res.page < res.total_pages) },
            media: mediaList
          }
        }
      }
    } catch (e) {
      debug('TMDB Movie Schedule failed', e)
      return { data: { Page: { pageInfo: { hasNextPage: false }, media: [] } } }
    }
  }

  async injectMediaImages (mediaList) {
    if (!mediaList || !mediaList.length) return mediaList
    if (this.mapPromise) await this.mapPromise
    await Promise.resolve()

    const promises = mediaList.map(async (media, idx) => {
      let tmdbId, isMovie
      if (media.isTmdb) {
        tmdbId = media.idTmdb || (typeof media.id === 'string' ? media.id.replace('tmdb-', '') : media.id)
        isMovie = media.format === 'MOVIE' || media.mediaType === 'movie' || media.media_type === 'movie'
      } else {
        const tmdbInfo = this.anilistToTmdb[media.id] // by AniList id only: a MyAnimeList id is another anime there
        if (!tmdbInfo) return
        tmdbId = tmdbInfo.id
        isMovie = (tmdbInfo.kind || tmdbInfo.type.toLowerCase()) === 'movie'

        if (!tmdbId && tmdbInfo.tvdb_id) {
          const findRes = await this.handleRequest(`/find/${tmdbInfo.tvdb_id}`, { external_source: 'tvdb_id' }).catch(() => null)
          const result = findRes?.tv_results?.[0] || findRes?.movie_results?.[0]
          if (result) {
            tmdbId = result.id
            tmdbInfo.id = tmdbId
            isMovie = result.media_type === 'movie' || (!findRes?.tv_results?.[0] && !!findRes?.movie_results?.[0])
          }
        }
      }

      if (!tmdbId) return
      // A failed request is not cached (it was, forever: no banner or logo ever again); found images are kept for
      // weeks, "no image" for a few days (logos get added later).
      const images = await cachedTmdb(`tmdb-banner-${isMovie ? 'movie' : 'tv'}-${tmdbId}`, async () => {
        const endpoint = isMovie ? `/movie/${tmdbId}` : `/tv/${tmdbId}`
        const tmdbMedia = await this.handleRequest(endpoint, { append_to_response: 'images', include_image_language: 'en,null,ja' })
        if (!tmdbMedia) return null
        const backdrop = tmdbMedia.backdrop_path ? `https://image.tmdb.org/t/p/w1280${tmdbMedia.backdrop_path}` : null
        const logo = tmdbMedia.images?.logos?.find(l => l.iso_639_1 === 'en') || tmdbMedia.images?.logos?.find(l => l.iso_639_1 === null) || tmdbMedia.images?.logos?.[0]
        return { backdrop, logo: logo ? `https://image.tmdb.org/t/p/w500${logo.file_path}` : null }
      }, (found) => expiresIn(found?.backdrop || found?.logo ? TTL.tmdbImagesFound : TTL.tmdbImagesMissing)).catch(() => null)

      if (images?.backdrop || images?.logo) {
        mediaList[idx] = {
          ...media,
          bannerImage: images.backdrop || media.bannerImage,
          logo: images.logo || media.logo
        }
      }
    })

    await Promise.all(promises)
    await cache.updateMedia(mediaList)
    return mediaList
  }

  async injectTmdbImages (anilistResults) {
    if (!anilistResults || !anilistResults.data || !anilistResults.data.Page || !anilistResults.data.Page.media) return anilistResults
    await this.injectMediaImages(anilistResults.data.Page.media)
    return anilistResults
  }

  getMediaForRSS (page = 1, perPage = 50) {
    const res = this._getMediaForRSS(page, perPage)
    return Array.from({ length: perPage }, (_, i) => ({ type: 'episode', data: this.fromPending(res, i) }))
  }

  async _getMediaForRSS (page, perPage) {
    try {
      const data = await this.getSchedule({ page })
      const mediaList = data?.data?.Page?.media || []
      const results = mediaList.map(media => {
        const nextEp = media.next_episode_to_air
        const lastEp = media.last_episode_to_air
        const ep = nextEp || lastEp
        if (!ep) return null

        return {
          media,
          episode: ep.episode_number,
          date: toLocalDate(ep.air_date), // calendar day: new Date() made it the day before west of UTC
          episodeData: {
            image: ep.still_path ? `https://image.tmdb.org/t/p/w500${ep.still_path}` : media.backdrop,
            title: { en: ep.name }
          },
          onclick: () => {
            window.dispatchEvent(new CustomEvent('play-anime', {
              detail: { id: media.id, episode: ep.episode_number, direct: true }
            }))
            return true
          }
        }
      }).filter(Boolean)

      return results
    } catch (e) {
      console.error('[TMDB] _getMediaForRSS failed:', e)
      return []
    }
  }

  async fromPending (result, i) {
    const array = await result
    if (!array || !array[i]) return undefined
    return array[i]
  }

  async getDetails (tmdbId, mediaType = 'tv') {
    if (!tmdbId) return null
    const type = String(mediaType || 'tv').toLowerCase() === 'movie' ? 'movie' : 'tv'
    return cachedTmdb(`tmdb-details-${type}-${tmdbId}`, () => this.fetchDetails(tmdbId, type), (details) => Date.now() + tmdbDetailsTtl(details))
  }

  /**
   * @param {number | string} tmdbId
   * @param {'tv' | 'movie'} mediaType
   */
  async fetchDetails (tmdbId, mediaType) {
    try {
      const type = mediaType
      const ratingEndpoint = type === 'movie' ? 'release_dates' : 'content_ratings'
      const append = `videos,credits,recommendations,similar,external_ids,keywords,watch/providers,${ratingEndpoint},images`
      const data = await this.handleRequest(`/${type}/${tmdbId}`, { append_to_response: append })
      if (!data) return null

      const trailerVideo = data.videos?.results?.find(v => v.type === 'Trailer' && v.site === 'YouTube') || data.videos?.results?.find(v => v.site === 'YouTube')

      const details = {
        id: tmdbId,
        mediaType,
        title: data.name || data.title,
        description: data.overview,
        genres: (data.genres || []).map(g => g.name),
        tags: (data.keywords?.results || data.keywords?.keywords || []).map(k => ({ name: k.name, rank: 50 })),
        rating: mediaType === 'movie'
          ? (data.release_dates?.results?.find(r => r.iso_3166_1 === 'US')?.release_dates?.[0]?.certification || 'NR')
          : (data.content_ratings?.results?.find(r => r.iso_3166_1 === 'US')?.rating || 'NR'),
        isAdult: data.adult || false,
        externalIds: data.external_ids || {},
        streamingProviders: data['watch/providers']?.results?.US?.flatrate || [],
        staff: (data.credits?.crew || [])
          .filter(person => ['Director', 'Writer', 'Screenplay', 'Creator', 'Original Series Creator'].includes(person.job))
          .map(person => ({ name: person.name, role: person.job, image: person.profile_path })),
        characters: (data.credits?.cast || []).slice(0, 15).map(actor => ({
          name: actor.character,
          actorName: actor.name,
          image: actor.profile_path
        })),
        status: ['Ended', 'Canceled'].includes(data.status) ? 'FINISHED' : ['Returning Series', 'Released', 'In Production', 'Post Production', 'Pilot'].includes(data.status) ? 'RELEASING' : 'NOT_YET_RELEASED',
        averageScore: data.vote_average ? Math.round(data.vote_average * 10) : null,
        episodes: mediaType === 'movie' ? 1 : data.number_of_episodes,
        duration: mediaType === 'movie' ? data.runtime : (data.episode_run_time?.[0] || null),
        seasonYear: data.first_air_date ? parseInt(data.first_air_date.substring(0, 4)) : (data.release_date ? parseInt(data.release_date.substring(0, 4)) : null),
        releaseDate: toLocalDate(data.release_date || data.first_air_date), // calendar day, local midnight
        runtime: data.runtime || data.episode_run_time?.[0],
        seasons: mediaType === 'tv' ? (data.seasons || []).filter(s => s.season_number > 0) : [],
        numberOfSeasons: data.number_of_seasons || 0,
        poster: data.poster_path ? `https://image.tmdb.org/t/p/w500${data.poster_path}` : null,
        backdrop: data.backdrop_path ? `https://image.tmdb.org/t/p/w1280${data.backdrop_path}` : null,
        trailer: trailerVideo ? { id: trailerVideo.key, site: 'youtube' } : null,
        networks: (data.networks || []).map(n => n.name),
        studios: (data.production_companies || []).map(c => c.name),
        recommendations: data.recommendations?.results || [],
        similar: data.similar?.results || [],
        last_episode_to_air: data.last_episode_to_air,
        next_episode_to_air: data.next_episode_to_air, // read by getSchedule (TVmaze is only asked without it)
        belongs_to_collection: data.belongs_to_collection
      }
      return details
    } catch (e) {
      console.error('[TMDB] getDetails failed', e)
      return null
    }
  }

  async getSeasonEpisodes (tmdbId, seasonNumber) {
    const episodes = await cachedTmdb(`tmdb-season-tv-${tmdbId}-${seasonNumber}`, () => this.fetchSeasonEpisodes(tmdbId, seasonNumber), (episodes) => Date.now() + tmdbSeasonTtl(episodes))
    return episodes || []
  }

  async fetchSeasonEpisodes (tmdbId, seasonNumber) {
    try {
      const data = await this.handleRequest(`/tv/${tmdbId}/season/${seasonNumber}`)
      if (!data?.episodes) return null

      const episodes = data.episodes.map(ep => ({
        episode: ep.episode_number,
        title: ep.name,
        summary: ep.overview,
        image: ep.still_path ? `https://image.tmdb.org/t/p/w500${ep.still_path}` : null,
        airdate: toLocalDate(ep.air_date), // calendar day, local midnight
        length: ep.runtime,
        rating: ep.vote_average ? Math.round(ep.vote_average * 10) : null,
        seasonNumber
      }))
      return episodes
    } catch (e) {
      debug('getSeasonEpisodes failed', e)
      return null
    }
  }

  async getCollection (collectionId) {
    const parts = await cachedTmdb(`tmdb-collection-${collectionId}`, async () => {
      const data = await this.handleRequest(`/collection/${collectionId}`)
      if (!data?.parts) return null
      return data.parts.map(item => this.normalizeMedia(item)).filter(Boolean)
    }, () => expiresIn(TTL.tmdbCollection)).catch(error => {
      debug('getCollection failed', error)
      return null
    })
    if (parts?.length > 0) await cache.updateMedia(parts)
    return parts || []
  }

  async getRelations (tmdbId, mediaType = 'tv') {
    if (mediaType === 'movie') {
      const details = await this.getDetails(tmdbId, 'movie')
      if (details?.belongs_to_collection?.id) {
        const parts = await this.withAniList(await this.getCollection(details.belongs_to_collection.id))
        // Sort by release date so sequels appear in order
        const sorted = [...parts].sort((a, b) => (a.seasonYear || 0) - (b.seasonYear || 0))
        // Map to relations format for UI (relations usually have relationType)
        return {
          relations: sorted.filter(p => p.idTmdb !== tmdbId).map(p => ({
            node: p,
            relationType: (p.seasonYear < details.seasonYear) ? 'PREQUEL' : 'SEQUEL'
          })),
          recommendations: []
        }
      }
    }
    return { relations: [], recommendations: [] }
  }

  async getRecommendations (tmdbId, mediaType = 'tv') {
    const details = await this.getDetails(tmdbId, mediaType)
    if (!details) return { relations: [], recommendations: [] }

    const allRecs = [...(details.recommendations || []), ...(details.similar || [])]
    const seen = new Set()
    const uniqueRecs = allRecs.filter(item => {
      if (seen.has(item.id)) return false
      seen.add(item.id)
      return true
    })

    const normalized = await this.withAniList(uniqueRecs.map(item => this.normalizeMedia(item)).filter(Boolean))
    if (normalized.length > 0) await cache.updateMedia(normalized)

    return { relations: [], recommendations: normalized }
  }

  /**
   * Directors, creators, cast and writers of a title (an anime too, through its TMDB id), for the "Cast & Crew" list.
   * @param {any} media
   * @returns {Promise<import('@/modules/people/logic.js').Person[]>}
   */
  async getPeople (media) {
    let id = media?.idTmdb
    let type = media?.format === 'MOVIE' ? 'movie' : 'tv'
    if (typeof media?.id === 'number') {
      await this.animeMapLoaded()
      const mapped = this.anilistToTmdb[media.id]
      id = mapped?.id
      type = mapped?.kind
    }
    if (!id) return []
    const people = await cachedTmdb(`tmdb-credits-${type}-${id}`, async () => {
      const data = type === 'movie'
        ? await this.handleRequest(`/movie/${id}/credits`)
        : await this.handleRequest(`/tv/${id}`, { append_to_response: 'aggregate_credits' })
      return data ? peopleOf(data, type) : null
    }, () => expiresIn(TTL.tmdbCredits))
    return people || []
  }

  /**
   * A person with their filmography, null when TMDB does not answer.
   * @param {number} id
   */
  async getPerson (id) {
    return cachedTmdb(`tmdb-person-${id}`, async () => {
      const data = await this.handleRequest(`/person/${id}`, { append_to_response: 'combined_credits' })
      if (!data?.id) return null
      const fields = ['id', 'media_type', 'title', 'name', 'original_title', 'original_name', 'original_language', 'poster_path', 'backdrop_path', 'overview', 'genre_ids', 'vote_average', 'vote_count', 'popularity', 'release_date', 'first_air_date', 'adult', 'character', 'department', 'job']
      const credit = (item) => Object.fromEntries(fields.filter(field => item[field] != null).map(field => [field, item[field]]))
      return {
        id: data.id,
        name: data.name,
        biography: data.biography || '',
        birthday: data.birthday || null,
        deathday: data.deathday || null,
        birthplace: data.place_of_birth || null,
        department: data.known_for_department || '',
        image: data.profile_path || null,
        credits: { cast: (data.combined_credits?.cast || []).map(credit), crew: (data.combined_credits?.crew || []).map(credit) }
      }
    }, () => expiresIn(TTL.tmdbPerson))
  }

  async getTrailer (media) {
    if (media.trailer?.id) return media
    const mediaType = media.format === 'MOVIE' ? 'movie' : 'tv'
    const tmdbId = media.idTmdb
    if (!tmdbId) return null

    const details = await this.getDetails(tmdbId, mediaType)
    if (details?.trailer) return { trailer: details.trailer }
    return null
  }

  /**
   * @param {string} query
   * @param {number} [page]
   * @param {{ includeAnime?: boolean }} [options] includeAnime: keep the ja / zh / ko titles and the titles mapped to
   *   AniList (their id is then the AniList id), which the Search page leaves to AniList (Sora result matching).
   */
  async textSearch (query, page = 1, { includeAnime = false } = {}) {
    if (!query || query.length === 0) return { data: { Page: { pageInfo: { hasNextPage: false }, media: [] } } }

    try {
      const data = await this.handleRequest('/search/multi', { query, page, include_adult: false })
      const results = (data.results || [])
        .filter(item => item.media_type === 'tv' || item.media_type === 'movie')
        .map(item => this.normalizeMedia(item))
        .filter(Boolean)

      const filtered = includeAnime
        ? results
        : results.filter(item => {
          const tmdbType = item.format === 'TV' ? 'tv' : 'movie'
          const isMapped = !!this.tmdbToAnilist[`${tmdbType}-${item.idTmdb}`]
          const isAnime = ['ja', 'zh', 'ko'].includes(item.originalLanguage) || isMapped

          return !isAnime
        })

      // Never cached under an AniList id: the TMDB copy would replace the AniList media.
      const cacheable = filtered.filter(item => typeof item.id === 'string')
      if (cacheable.length > 0) await cache.updateMedia(cacheable)

      return {
        data: {
          Page: {
            pageInfo: { hasNextPage: data.page < data.total_pages },
            media: filtered
          }
        }
      }
    } catch (e) {
      debug('textSearch failed', e)
      return { data: { Page: { pageInfo: { hasNextPage: false }, media: [] } } }
    }
  }
}

export const tmdbClient = new TMDBClient()
