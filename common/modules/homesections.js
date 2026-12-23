// Custom home sections (Settings > Interface > Anime / Western Sections) and the home layout (settings.homeSections:
// [title, sort, format] entries naming the sections by title). Pure functions (no imports, see homesections.test.mjs).

/**
 * A section title nobody uses yet: the name (trimmed, the fallback when empty), followed by 2, 3... when taken.
 * Two sections with one title collide: Home shows one of them.
 * @param {unknown} name
 * @param {Iterable<string>} taken Titles of the other sections
 * @param {string} [fallback]
 * @returns {string}
 */
export function uniqueSectionTitle (name, taken, fallback = 'New Section') {
  const base = String(name ?? '').trim() || fallback
  const used = new Set(taken)
  if (!used.has(base)) return base
  let number = 2
  while (used.has(`${base} ${number}`)) number++
  return `${base} ${number}`
}

/**
 * The home layout with a section renamed (renaming a custom section dropped it from Home).
 * @param {Array<[string, ...any[]]>} homeSections
 * @param {string} from
 * @param {string} to
 */
export function renameHomeSection (homeSections, from, to) {
  return (homeSections || []).map(entry => entry?.[0] === from ? [to, ...entry.slice(1)] : entry)
}

/** Rows of the movies & series library (modules/library/sections.js), each hidden while it is empty. */
export const LIBRARY_ROWS = ['Continue Watching - Movies & Series', 'Watch Later - Movies & Series', 'Upcoming Episodes - Movies & Series']

/** Entries of the library rows for the home layout. */
export const libraryRows = () => [[LIBRARY_ROWS[0], 'UPDATED_TIME_DESC', []], [LIBRARY_ROWS[1], 'UPDATED_TIME_DESC', []], [LIBRARY_ROWS[2], 'N/A', []]]

/**
 * A home layout saved before the library existed, with its rows after "Continue Watching" (first when it was removed).
 * @param {Array<[string, ...any[]]>} homeSections
 */
export function withLibraryRows (homeSections) {
  const sections = homeSections || []
  const missing = libraryRows().filter(([title]) => !sections.some(entry => entry?.[0] === title))
  const index = sections.findIndex(entry => entry?.[0] === 'Continue Watching') + 1
  return [...sections.slice(0, index), ...missing, ...sections.slice(index)]
}

/** Rows of suggestions (modules/foryou/sections.js), each hidden while there is nothing to suggest. */
export const FOR_YOU_ROWS = ['For You - Movies & Series', 'For You - Anime']

/** Entries of the suggestion rows for the home layout. */
export const forYouRows = () => FOR_YOU_ROWS.map(title => [title, 'N/A', []])

/**
 * A home layout saved before the suggestions existed, with their rows after the ones of what is being watched.
 * @param {Array<[string, ...any[]]>} homeSections
 */
export function withForYouRows (homeSections) {
  const sections = homeSections || []
  const missing = forYouRows().filter(([title]) => !sections.some(entry => entry?.[0] === title))
  const index = Math.max(...['Continue Watching', ...LIBRARY_ROWS].map(title => sections.findIndex(entry => entry?.[0] === title))) + 1
  return [...sections.slice(0, index), ...missing, ...sections.slice(index)]
}

/**
 * The home layout without a section (a deleted custom section).
 * @param {Array<[string, ...any[]]>} homeSections
 * @param {string} title
 */
export function removeHomeSection (homeSections, title) {
  return (homeSections || []).filter(entry => entry?.[0] !== title)
}
