// Cast and crew of a title, and the filmography of a person, from TMDB. Pure rules (no imports, tested by
// logic.test.mjs). iOS: ios-native/Tsumi/Services/PeopleLogic.swift follows the same rules.

/**
 * @typedef {{ id: number, name: string, role: string, image: string | null }} Person a card of the "Cast & Crew" list
 * @typedef {'cast' | 'directing' | 'writing' | 'production' | 'crew' | 'self'} CreditGroup
 * @typedef {Object} Credit a title of a filmography, once per group
 * @property {string} key "movie-<tmdb id>" or "tv-<tmdb id>"
 * @property {CreditGroup} group
 * @property {'movie' | 'tv'} type
 * @property {string[]} roles characters, or jobs
 * @property {string} date YYYY-MM-DD, '' when unknown
 * @property {number} vote 0-10
 * @property {number} votes
 * @property {any} item the TMDB title
 */

/** @type {Array<[CreditGroup, string]>} */
export const GROUPS = [['cast', 'Acting'], ['directing', 'Directing'], ['writing', 'Writing'], ['production', 'Production'], ['crew', 'Crew'], ['self', 'Appearances']]
export const SORTS = [['POPULAR', 'Most Popular'], ['NEWEST', 'Newest'], ['OLDEST', 'Oldest'], ['RATED', 'Best Rated']]

const CAST_LIMIT = 30
const WRITING_JOBS = ['Screenplay', 'Writer', 'Story', 'Teleplay']

/** "Cobb (voice)" → "Cobb" */
const character = (text) => String(text || '').replace(/\s*\((?:voice|uncredited|archive footage|singing voice)[^)]*\)/gi, '').trim()
const image = (path) => path || null

/**
 * The people of a title: creators and directors, then the cast, then the writers. Once each, with every role.
 * @param {any} data TMDB `/movie/{id}/credits`, or `/tv/{id}` with `aggregate_credits`
 * @param {'movie' | 'tv'} type
 * @returns {Person[]}
 */
export function peopleOf (data, type) {
  /** @type {Map<number, { id: number, name: string, roles: string[], image: string | null }>} */
  const people = new Map()
  const add = (person, role) => {
    if (!person?.id || !person.name) return
    const known = people.get(person.id)
    if (!known) people.set(person.id, { id: person.id, name: person.name, roles: role ? [role] : [], image: image(person.profile_path) })
    else if (role && !known.roles.includes(role)) known.roles.push(role)
  }
  if (type === 'movie') {
    const crew = data?.crew || []
    for (const person of crew.filter(({ job }) => job === 'Director').slice(0, 3)) add(person, 'Director')
    for (const person of [...(data?.cast || [])].sort((a, b) => a.order - b.order).slice(0, CAST_LIMIT)) add(person, character(person.character))
    const writers = new Set(crew.filter(({ job }) => WRITING_JOBS.includes(job)).map(({ id }) => id))
    for (const person of crew.filter(({ id, job }) => WRITING_JOBS.includes(job) && [...writers].slice(0, 4).includes(id))) add(person, 'Writer')
  } else {
    const { cast = [], crew = [] } = data?.aggregate_credits || {}
    for (const person of data?.created_by || []) add(person, 'Creator')
    // Nearly every episode has its own director: only the one of the series, or of most of it.
    const episodes = data?.number_of_episodes || 0
    const directors = crew.flatMap(person => (person.jobs || []).filter(({ job }) => job === 'Series Director' || job === 'Director').map(({ job, episode_count: count }) => ({ person, main: job === 'Series Director', count: count || 0 })))
      .filter(({ main, count }) => main || count > episodes / 2)
      .sort((a, b) => Number(b.main) - Number(a.main) || b.count - a.count)
    for (const { person } of directors.slice(0, 2)) add(person, 'Director')
    for (const person of [...cast].sort((a, b) => a.order - b.order).slice(0, CAST_LIMIT)) add(person, character(person.roles?.[0]?.character))
  }
  return [...people.values()].map(({ roles, ...person }) => ({ ...person, role: roles.join(', ') }))
}

const DEPARTMENTS = { Directing: 'directing', Writing: 'writing', Creator: 'writing', Production: 'production' }
const TALK = [10763, 10767] // News, Talk

/**
 * Where a credit goes. "Directing" also has the assistants on TMDB: they are part of the crew.
 * @returns {CreditGroup}
 */
function groupOf (item, acting) {
  if (acting) {
    if (/^(self|himself|herself|themselves)\b/i.test(item.character || '') || item.genre_ids?.some(id => TALK.includes(id))) return 'self'
    return 'cast'
  }
  if (item.department === 'Directing' && !/director/i.test(item.job || '')) return 'crew'
  if (item.department === 'Directing' && /assistant|second unit/i.test(item.job || '')) return 'crew'
  return DEPARTMENTS[item.department] || 'crew'
}

/**
 * @param {{ cast?: any[], crew?: any[] }} credits TMDB `combined_credits`
 * @returns {Credit[]}
 */
export function filmography (credits) {
  const found = new Map()
  const add = (item, acting) => {
    const type = item?.media_type
    if (!item?.id || (type !== 'movie' && type !== 'tv')) return
    const key = `${type}-${item.id}`
    const group = groupOf(item, acting)
    const role = acting ? character(item.character) : String(item.job || '')
    const credit = found.get(`${group}:${key}`)
    if (credit) {
      if (role && !credit.roles.includes(role)) credit.roles.push(role)
      return
    }
    found.set(`${group}:${key}`, { key, group, type, roles: role ? [role] : [], date: item.release_date || item.first_air_date || '', vote: item.vote_average || 0, votes: item.vote_count || 0, item })
  }
  for (const item of credits?.cast || []) add(item, true)
  for (const item of credits?.crew || []) add(item, false)
  return [...found.values()]
}

/**
 * The groups with titles, the one the person is known for first.
 * @param {Credit[]} credits
 * @param {string} [department] TMDB known_for_department
 * @returns {Array<{ group: CreditGroup, name: string, count: number }>}
 */
export function groupsOf (credits, department) {
  const main = department === 'Acting' ? 'cast' : DEPARTMENTS[department] || 'crew'
  return GROUPS
    .map(([group, name]) => ({ group, name, count: credits.filter(credit => credit.group === group).length }))
    .filter(({ count }) => count)
    .sort((a, b) => Number(b.group === main) - Number(a.group === main))
}

/** Titles without a date are announced ones: the most recent. */
const time = ({ date }) => date || '9999'
const compare = (a, b) => a < b ? -1 : a > b ? 1 : 0
/** The average of a few votes says little: it starts from 6. */
const rating = ({ vote, votes }) => (vote * votes + 6 * 200) / (votes + 200)

/**
 * @param {Credit[]} credits
 * @param {string} sort see SORTS
 */
export function sortCredits (credits, sort) {
  const orders = {
    POPULAR: (a, b) => b.votes - a.votes || compare(time(b), time(a)),
    NEWEST: (a, b) => compare(time(b), time(a)),
    OLDEST: (a, b) => compare(time(a), time(b)),
    RATED: (a, b) => rating(b) - rating(a)
  }
  return [...credits].sort((a, b) => (orders[sort] || orders.POPULAR)(a, b) || compare(a.key, b.key))
}

/** The title is out: it can have been seen. */
export const isReleased = (credit, today) => !!credit.date && credit.date <= today

/**
 * Whole years between two days, null when one is missing or partial.
 * @param {string | null | undefined} from YYYY-MM-DD
 * @param {string | null | undefined} to
 */
export function yearsBetween (from, to) {
  if (!/^\d{4}-\d\d-\d\d$/.test(from || '') || !/^\d{4}-\d\d-\d\d$/.test(to || '')) return null
  const years = Number(to.slice(0, 4)) - Number(from.slice(0, 4))
  return to.slice(5) < from.slice(5) ? years - 1 : years
}

const formatDate = (date) => new Date(`${date}T00:00:00`).toLocaleDateString('en-US', { day: 'numeric', month: 'long', year: 'numeric' })

/**
 * What is known of the life of a person, a line each.
 * @param {{ birthday?: string | null, deathday?: string | null, birthplace?: string | null }} person
 * @param {string} today YYYY-MM-DD
 * @returns {string[]}
 */
export function factsOf ({ birthday, deathday, birthplace }, today) {
  const age = yearsBetween(birthday, deathday || today)
  const life = birthday && deathday
    ? `${formatDate(birthday)} - ${formatDate(deathday)}${age === null ? '' : ` (aged ${age})`}`
    : birthday ? `Born ${formatDate(birthday)}${age === null ? '' : ` (${age} years old)`}` : deathday && `Died ${formatDate(deathday)}`
  return [life, birthplace].filter(Boolean)
}
