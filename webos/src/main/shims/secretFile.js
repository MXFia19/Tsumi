// electron/src/main/secretFile.js for the TV: the account secrets of the trackers (Simkl tokens, MDBList API key) in the
// localStorage of the app, as the page keeps the settings and the AniList token in its own storage (IndexedDB). There is
// no encryption of the system for an app on webOS, and the page is the whole app there (on PC the secrets stay in the
// main process).
const PREFIX = 'tsumi-secret:'

/**
 * @param {string} path
 * @param {any} value JSON value
 * @param {string} label for the console ("Simkl token")
 */
export function saveSecret (path, value, label) {
  try {
    localStorage.setItem(PREFIX + path, JSON.stringify(value))
  } catch (error) {
    console.warn(`Could not save the ${label}:`, error instanceof Error ? error.message : error)
  }
}

/**
 * @param {string} path
 * @param {string} label
 * @returns {any} null when there is none or it can't be read
 */
export function loadSecret (path, label) {
  try {
    const saved = localStorage.getItem(PREFIX + path)
    return saved ? JSON.parse(saved) : null
  } catch (error) {
    console.warn(`Could not read the saved ${label}:`, error instanceof Error ? error.message : error)
    return null
  }
}

/**
 * @param {string} path
 * @param {string} label
 */
export function deleteSecret (path, label) {
  try {
    localStorage.removeItem(PREFIX + path)
  } catch (error) {
    console.warn(`Could not delete the ${label}:`, error instanceof Error ? error.message : error)
  }
}
