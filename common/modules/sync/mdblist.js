import { writable } from 'simple-store-svelte'
import { IPC, VERSION } from '@/modules/bridge.js'
import { settings } from '@/modules/settings.js'
import { mediaTarget } from '@/modules/sync/trakt.js'
import { mdblistBody } from '@/modules/sync/scrobbletargets.js'
import Debug from 'debug'
const debug = Debug('ui:mdblist')

/*
 * MDBList for the renderer. The account (sign-in with a code typed on mdblist.com, or the API key of the user, encrypted
 * with safeStorage) and every API call live in the Electron main process (electron/src/main/mdblist.js): the tokens and
 * the key never come back to the page. Here: the account status, the scrobbling targets and the scrobbles.
 */

const canInvoke = typeof IPC?.invoke === 'function'

/**
 * @typedef {{ available: boolean, codeSignIn: boolean, state: 'disconnected' | 'linking' | 'checking' | 'connected', user: string, code: string, expiresAt: number, error: string }} MDBListStatus
 * `codeSignIn`: the build has a MDBList client id (sign-in with a code), else only the API key. `linking`: waiting for
 * the user to type `code` on MDBList until `expiresAt`.
 */
/** @type {import('simple-store-svelte').Writable<MDBListStatus>} */
export const mdblistStatus = writable({ available: canInvoke, codeSignIn: false, state: 'disconnected', user: '', code: '', expiresAt: 0, error: '' })

if (canInvoke) {
  IPC.invoke('mdblist:status').then((/** @type {any} */ status) => { if (status) mdblistStatus.value = status }).catch(() => {})
  IPC.on('mdblist:status', (/** @type {any} */ status) => { mdblistStatus.value = status })
}

export function mdblistConnected () {
  return mdblistStatus.value.state === 'connected'
}

/**
 * Checks the API key with MDBList and keeps it when it is accepted.
 * @param {string} key
 */
export async function mdblistConnect (key) {
  if (!canInvoke) return
  try {
    const status = await IPC.invoke('mdblist:connect', key)
    if (status) mdblistStatus.value = status
  } catch (error) {
    debug('MDBList connect failed', error)
  }
}

/** Starts the sign-in with a code: the main process asks MDBList for one and opens its page in the browser. */
export function mdblistLink () {
  if (canInvoke) IPC.emit('mdblist:link')
}

export function mdblistCancel () {
  if (canInvoke) IPC.emit('mdblist:cancel')
}

/** Opens the MDBList page of the running sign-in again. */
export function mdblistOpenSignIn () {
  if (canInvoke) IPC.emit('mdblist:open')
}

export function mdblistUnlink () {
  if (canInvoke) IPC.emit('mdblist:unlink')
}

/**
 * @param {'GET' | 'POST'} method
 * @param {string} path
 * @param {any} [body]
 * @returns {Promise<{ status: number, data: any } | null>}
 */
async function request (method, path, body) {
  if (!canInvoke || !mdblistConnected()) return null
  try {
    return await IPC.invoke('mdblist:request', { method, path, body })
  } catch (error) {
    debug('MDBList request failed', path, error)
    return null
  }
}

/**
 * What MDBList calls this episode (TMDB / TVDB / IMDb ids, like Trakt): null when it is not scrobbled.
 * @param {any} media
 * @param {number} episode
 */
export function mdblistTarget (media, episode) {
  return mediaTarget(media, episode, settings.value.mdblistScrobbleAnime)
}

/**
 * /scrobble/start | pause | stop. Pause or stop at 80% or more marks it watched on MDBList, below it saves the progress.
 * @param {'start' | 'pause' | 'stop'} action
 * @param {any} target mdblistTarget()
 * @param {number} progress 0-100
 */
export async function mdblistScrobble (action, target, progress) {
  const res = await request('POST', `/scrobble/${action}`, mdblistBody(target, progress, VERSION?.app))
  if (res && res.status >= 400) debug(`MDBList scrobble ${action} returned ${res.status}`)
  return res
}
