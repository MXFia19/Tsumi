import { safeStorage } from 'electron'
import { existsSync, readFileSync, writeFileSync, rmSync } from 'node:fs'

// Account secrets of the trackers (Simkl tokens, MDBList API key) in userData, encrypted with safeStorage. Without
// OS encryption (some Linux setups) nothing is written: the account only lasts for this session.

/**
 * @param {string} path
 * @param {any} value JSON value
 * @param {string} label for the console ("Simkl token")
 */
export function saveSecret (path, value, label) {
  if (!safeStorage.isEncryptionAvailable()) return
  try {
    writeFileSync(path, safeStorage.encryptString(JSON.stringify(value)))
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
    if (!existsSync(path)) return null
    return JSON.parse(safeStorage.decryptString(readFileSync(path)))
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
    rmSync(path, { force: true })
  } catch (error) {
    console.warn(`Could not delete the ${label}:`, error instanceof Error ? error.message : error)
  }
}
