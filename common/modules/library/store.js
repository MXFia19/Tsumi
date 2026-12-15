import { writable } from 'simple-store-svelte'

// Storage of the movies & series library (rules in logic.js, actions in library.js). It has its own database: the list of
// the user is not a cache, "Reset caches" and a change of AniList / MyAnimeList profile leave it alone.
// Loaded by cache.js before the app starts, so nothing of the app is imported here.

const NAME = 'tsumi-library'
const ENTRIES = 'entries'
const META = 'meta'

/** @typedef {import('./logic.js').LibraryEntry} LibraryEntry */

/** Every entry by key ("movie-603", "tv-1399"). Replaced on each change: an entry that changed is another object. */
export const library = /** @type {import('simple-store-svelte').Writable<Record<string, LibraryEntry>>} */ (writable({}))

/** Names of the custom lists, in the order of the user (a list can be empty). */
export const libraryLists = /** @type {import('simple-store-svelte').Writable<string[]>} */ (writable([]))

/** Other values kept with the library (trackers: last answers and changes not sent yet, see sync.js). */
const meta = new Map()

/** @type {Promise<IDBDatabase | null> | null} */
let database = null

/** @returns {Promise<IDBDatabase | null>} null when the browser has no database (the library then lasts until the app closes) */
function open () {
  database ||= new Promise(resolve => {
    try {
      const request = indexedDB.open(NAME, 1)
      request.onupgradeneeded = () => {
        request.result.createObjectStore(ENTRIES, { keyPath: 'key' })
        request.result.createObjectStore(META, { keyPath: 'key' })
      }
      request.onsuccess = () => resolve(request.result)
      request.onerror = () => {
        console.error('Library: the database could not be opened', request.error)
        resolve(null)
      }
    } catch (error) {
      console.error('Library: the database could not be opened', error)
      resolve(null)
    }
  })
  return database
}

/** @param {(transaction: IDBTransaction) => void} write */
async function transact (stores, write) {
  const db = await open()
  if (!db) return
  await new Promise((resolve, reject) => {
    const transaction = db.transaction(stores, 'readwrite')
    transaction.oncomplete = () => resolve(undefined)
    transaction.onabort = transaction.onerror = () => reject(transaction.error)
    write(transaction)
  }).catch(error => console.error('Library: a change could not be saved', error))
}

const readAll = (db, name) => new Promise((resolve, reject) => {
  const request = db.transaction(name, 'readonly').objectStore(name).getAll()
  request.onsuccess = () => resolve(request.result)
  request.onerror = () => reject(request.error)
})

/** @type {Promise<void> | null} */
let loading = null

/** Loads the library, once. */
export function libraryReady () {
  loading ||= (async () => {
    const db = await open()
    if (!db) return
    try {
      const [entries, values] = await Promise.all([readAll(db, ENTRIES), readAll(db, META)])
      for (const { key, value } of values) meta.set(key, value)
      libraryLists.value = meta.get('lists') || []
      library.value = Object.fromEntries(entries.map(entry => [entry.key, entry]))
    } catch (error) {
      console.error('Library: loading failed', error)
    }
  })()
  return loading
}

/**
 * Saves entries and forgets others, in one go.
 * @param {LibraryEntry[]} entries
 * @param {string[]} [removed] keys
 */
export function saveEntries (entries, removed = []) {
  if (!entries.length && !removed.length) return
  const next = { ...library.value }
  for (const entry of entries) next[entry.key] = entry
  for (const key of removed) delete next[key]
  library.value = next
  transact([ENTRIES], transaction => {
    const store = transaction.objectStore(ENTRIES)
    for (const entry of entries) store.put(entry)
    for (const key of removed) store.delete(key)
  })
}

export function getMeta (key) {
  return meta.get(key)
}

/** @param {any} value undefined: forgotten */
export function setMeta (key, value) {
  if (value === undefined) meta.delete(key)
  else meta.set(key, value)
  transact([META], transaction => {
    if (value === undefined) transaction.objectStore(META).delete(key)
    else transaction.objectStore(META).put({ key, value })
  })
}

/** @param {string[]} names */
export function saveLists (names) {
  libraryLists.value = names
  setMeta('lists', names)
}
