// "For You" rows of Home: suggestions from what the user rated, finished and favourited, pure rules (no imports, tested
// by logic.test.mjs). The titles the user liked are the seeds; TMDB and AniList say what resembles each of them; the
// candidates several seeds lead to, of good repute and in the genres the user rates well, come first.
// iOS: ios-native/Tsumi/Services/ForYouLogic.swift follows the same rules.

/**
 * @typedef {Object} Opinion What the user made of a title: an entry of the library or of the AniList / MyAnimeList list
 * @property {string | number} key
 * @property {string} title
 * @property {string[]} [genres]
 * @property {string | null} [status]
 * @property {number} [score] 0-10, 0: not rated
 * @property {boolean} [favourite]
 * @property {number} [progress]
 * @property {number} [updatedAt] ms
 * @typedef {Opinion & { weight: number }} Seed
 * @typedef {{ key: string | number, genres?: string[], vote?: number, votes?: number, match?: number }} Candidate vote: 0-10, match: how much the suggestion is worth, 1 if not given
 * @typedef {{ key: string | number, seed: Seed }} Suggestion seed: the title that suggested it the most
 */

const DAY = 24 * 60 * 60 * 1000
/** Titles the suggestions start from: each one costs a request the first time. */
export const SEED_LIMIT = 12
export const ROW_LIMIT = 40
/** A title liked less than this suggests nothing (it still counts for the genres): 6/10 or less, not started... */
const SEED_MINIMUM = 0.2

const clamp = (value, min, max) => Math.min(max, Math.max(min, value))

/**
 * What the user thinks of a title, from -1 to 1. 0: no idea (Watch Later, not started).
 * @param {Opinion} item
 */
export function opinionOf ({ status, score = 0, favourite, progress = 0 }) {
  let opinion = 0
  if (score > 0) opinion = clamp((score - 5.5) / 4.5, -1, 1)
  else if (status === 'DROPPED') opinion = -0.6
  else if (status === 'COMPLETED' || status === 'REPEATING') opinion = 0.4
  else if (status === 'CURRENT' && progress > 0) opinion = 0.3
  return favourite ? Math.min(1, Math.max(opinion, 0.5) + 0.3) : opinion
}

/** 0-1, always the same for a text: the choice of the seeds changes from one day to the next, not within the day. */
function chance (text) {
  let hash = 2166136261
  for (let i = 0; i < text.length; i++) hash = Math.imul(hash ^ text.charCodeAt(i), 16777619) >>> 0
  // The last characters (the day) have to reach every bit.
  hash = Math.imul(hash ^ (hash >>> 15), 2246822507) >>> 0
  return ((hash ^ (hash >>> 13)) >>> 0) / 4294967296
}

/**
 * The titles to start from: the best liked, the recent ones first. With more of them than the limit, every day draws
 * slightly different ones, so a long list does not always give the same row.
 * @param {Opinion[]} items
 * @param {number} now
 * @param {number} [limit]
 * @returns {Seed[]}
 */
export function chooseSeeds (items, now, limit = SEED_LIMIT) {
  const day = Math.floor(now / DAY)
  const seeds = []
  for (const item of items) {
    const opinion = opinionOf(item)
    if (opinion < SEED_MINIMUM) continue
    const age = item.updatedAt ? Math.max(0, now - item.updatedAt) / DAY : 365
    const recency = 0.55 + 0.45 * Math.exp(-age / 300)
    const draw = 0.85 + 0.3 * chance(`${item.key}:${day}`)
    seeds.push({ ...item, weight: opinion * recency * draw })
  }
  return seeds.sort((a, b) => b.weight - a.weight || String(a.key).localeCompare(String(b.key))).slice(0, limit)
}

// TMDB names the genres of shows and movies differently.
const GENRES = { 'Science Fiction': ['Sci-Fi'], 'Sci-Fi & Fantasy': ['Sci-Fi', 'Fantasy'], 'Action & Adventure': ['Action', 'Adventure'], 'War & Politics': ['War'] }
const genresOf = (item) => [...new Set((item.genres || []).flatMap(genre => GENRES[genre] || [genre]))]

/**
 * How much the user likes each genre, from -1 to 1, the strongest being 1 or -1.
 * @param {Opinion[]} items
 * @returns {Record<string, number>}
 */
export function tasteOf (items) {
  const taste = {}
  for (const item of items) {
    const opinion = opinionOf(item)
    if (!opinion) continue
    for (const genre of genresOf(item)) taste[genre] = (taste[genre] || 0) + opinion
  }
  const strongest = Math.max(...Object.values(taste).map(Math.abs), 0)
  return strongest ? Object.fromEntries(Object.entries(taste).map(([genre, value]) => [genre, value / strongest])) : {}
}

/** A few votes say little: the average starts from 6.5 and moves with the votes. */
function quality ({ vote = 0, votes = 0 }) {
  const average = (vote * votes + 6.5 * 100) / (votes + 100)
  return clamp(0.25 + (average - 5.5) * 0.35, 0.1, 1.4)
}

/**
 * Ranks what the seeds lead to. A title several seeds suggest adds up, and no seed fills the row on its own: each
 * title it already gave makes its next ones count less.
 * @param {Array<{ seed: Seed, candidates: Candidate[] }>} groups candidates: best match first
 * @param {{ taste?: Record<string, number>, excluded?: (key: string | number) => boolean, limit?: number }} [options]
 *   excluded: titles the user already has in a list
 * @returns {Suggestion[]}
 */
export function rankSuggestions (groups, { taste = {}, excluded = () => false, limit = ROW_LIMIT } = {}) {
  const found = new Map()
  for (const { seed, candidates } of groups) {
    const seen = new Set()
    for (const candidate of candidates) {
      if (seen.has(candidate.key) || candidate.key === seed.key || excluded(candidate.key)) continue
      const points = seed.weight * (candidate.match ?? 1) / (1 + seen.size / 10)
      seen.add(candidate.key)
      const entry = found.get(candidate.key) || { candidate, points: 0, best: 0, seed }
      entry.points += points
      if (points > entry.best) Object.assign(entry, { best: points, seed })
      found.set(candidate.key, entry)
    }
  }
  const rest = [...found.values()].map(({ candidate, points, seed }) => {
    const genres = genresOf(candidate)
    const affinity = genres.length ? genres.reduce((sum, genre) => sum + (taste[genre] || 0), 0) / genres.length : 0
    return { key: candidate.key, seed, value: points * quality(candidate) * (1 + 0.5 * affinity) }
  })
  const given = new Map()
  const suggestions = []
  while (rest.length && suggestions.length < limit) {
    let best = 0
    let bestValue = -1
    rest.forEach(({ seed, value }, index) => {
      const left = value * 0.7 ** (given.get(seed.key) || 0)
      if (left > bestValue) {
        best = index
        bestValue = left
      }
    })
    const [{ key, seed }] = rest.splice(best, 1)
    given.set(seed.key, (given.get(seed.key) || 0) + 1)
    suggestions.push({ key, seed })
  }
  return suggestions
}
