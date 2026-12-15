import { writable } from 'simple-store-svelte'
import { library } from '@/modules/library/store.js'
import { mediasOf, today } from '@/modules/library/library.js'
import { continueWatching, upcomingEpisodes, filterEntries, sortEntries, leftLabel, upcomingLabel } from '@/modules/library/logic.js'
import { LIBRARY_ROWS } from '@/modules/homesections.js'

// Home rows of the movies & series library (LibrarySection.svelte shows them, hidden while empty) and what the My Lists
// page shows (routes/library/LibraryPage.svelte).

/**
 * @typedef {'ALL' | 'UPCOMING' | 'FAVOURITES' | import('./logic.js').LibraryStatus} LibraryTab
 * @typedef {{ type: 'both' | 'movie' | 'tv' | 'anime', tab: LibraryTab, list: string | null, sort: string }} LibraryView
 */

/** Filters of the My Lists page, kept while the app runs. @type {import('simple-store-svelte').Writable<LibraryView>} */
export const libraryView = writable({ type: 'both', tab: 'ALL', list: null, sort: 'UPDATED_TIME_DESC' })

/**
 * Cards of library titles.
 * @param {import('./logic.js').LibraryEntry[]} entries
 * @param {(entry: import('./logic.js').LibraryEntry) => string} [label] text above the title of the card
 */
export function libraryCards (entries, label) {
  const medias = mediasOf(entries)
  return entries.map((entry, index) => ({ key: entry.key, label: label?.(entry) || null, data: medias[index] }))
}

/** Text of a card of the My Lists page: what is left of a started show, or the next release. */
export function cardLabel (entry) {
  if (entry.status === 'CURRENT' || entry.status === 'REPEATING') {
    const upToDate = !continueWatching([entry]).length
    return upToDate ? upcomingLabel(entry, today()) || 'Up to date' : leftLabel(entry)
  }
  return upcomingLabel(entry, today())
}

const ROWS = {
  [LIBRARY_ROWS[0]]: { tab: 'CURRENT', sort: 'UPDATED_TIME_DESC', rows: continueWatching, label: leftLabel },
  [LIBRARY_ROWS[1]]: { tab: 'PLANNING', sort: 'UPDATED_TIME_DESC', rows: entries => filterEntries(entries, { status: 'PLANNING' }), label: entry => upcomingLabel(entry, today()) },
  [LIBRARY_ROWS[2]]: { tab: 'UPCOMING', sort: 'N/A', rows: entries => upcomingEpisodes(entries, today()), label: entry => upcomingLabel(entry, today()) }
}

/**
 * @param {Array<[string, string, string[]]>} homeSections settings.homeSections: sort and format of each row
 */
export function librarySections (homeSections) {
  return LIBRARY_ROWS.map(title => {
    const { tab, sort: defaultSort, rows, label } = ROWS[title]
    const [, chosen, formats] = homeSections.find(([other]) => other === title) || []
    const sort = defaultSort === 'N/A' ? null : (chosen || defaultSort)
    const type = formats?.length === 1 && formats[0] === 'MOVIE' ? 'movie' : formats?.length && !formats.includes('MOVIE') ? 'tv' : null
    /** Titles of the row, in order. */
    const entries = (all = library.value) => {
      const found = filterEntries(rows(Object.values(all)), { type })
      return sort ? sortEntries(found, sort) : found
    }
    return {
      title,
      sort: defaultSort,
      format: [],
      variables: { library: true, western: true },
      library: { tab, entries },
      load: (page = 1, perPage = 50) => {
        const all = entries()
        const items = libraryCards(all.slice((page - 1) * perPage, page * perPage), label)
        return Object.assign(items, { hasNextPage: Promise.resolve(all.length > page * perPage) })
      },
      preview: writable()
    }
  })
}
