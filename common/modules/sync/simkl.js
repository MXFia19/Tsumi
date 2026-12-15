import { writable } from 'simple-store-svelte'
import { IPC } from '@/modules/bridge.js'
import { settings } from '@/modules/settings.js'
import { mediaTarget } from '@/modules/sync/trakt.js'
import { simklAnimeTarget, simklBody, simklWriteLocked } from '@/modules/sync/scrobbletargets.js'
import Debug from 'debug'
const debug = Debug('ui:simkl')

/*
 * Simkl for the renderer. The account (sign-in with a code typed on simkl.com/pin, tokens encrypted with safeStorage,
 * refresh) and every API call live in the Electron main process (electron/src/main/simkl.js): the tokens never reach
 * the page. Here: the account status, the scrobbling targets and the scrobbles.
 */

const canInvoke = typeof IPC?.invoke === 'function'

/**
 * @typedef {{ available: boolean, state: 'unavailable' | 'disconnected' | 'linking' | 'connected', user: string, code: string, expiresAt: number, error: string }} SimklStatus
 * `unavailable`: the build has no Simkl client id. `linking`: waiting for the user to type `code` on Simkl until `expiresAt`.
 */
/** @type {import('simple-store-svelte').Writable<SimklStatus>} */
export const simklStatus = writable({ available: false, state: 'unavailable', user: '', code: '', expiresAt: 0, error: '' })

if (canInvoke) {
  IPC.invoke('simkl:status').then((/** @type {any} */ status) => { if (status) simklStatus.value = status }).catch(() => {})
  IPC.on('simkl:status', (/** @type {any} */ status) => { simklStatus.value = status })
}

export function simklConnected () {
  return simklStatus.value.state === 'connected'
}

/** Starts the sign-in: the main process asks Simkl for a code and opens its page in the browser. */
export function simklLink () {
  if (canInvoke) IPC.emit('simkl:link')
}

export function simklCancel () {
  if (canInvoke) IPC.emit('simkl:cancel')
}

export function simklUnlink () {
  if (canInvoke) IPC.emit('simkl:unlink')
}

/** Opens the Simkl page of the running sign-in again. */
export function simklOpenSignIn () {
  if (canInvoke) IPC.emit('simkl:open')
}

/**
 * @param {'GET' | 'POST'} method
 * @param {string} path
 * @param {any} [body]
 * @returns {Promise<{ status: number, data: any } | null>}
 */
export async function simklRequest (method, path, body) {
  if (!canInvoke || !simklConnected()) return null
  try {
    return await IPC.invoke('simkl:request', { method, path, body })
  } catch (error) {
    debug('Simkl request failed', path, error)
    return null
  }
}

/**
 * What Simkl calls this episode: shows and movies of TMDB like Trakt, anime by their AniList / MyAnimeList ids with the
 * episode of the app (Simkl numbers every season of an anime from 1, like AniList). null when it is not scrobbled.
 * @param {any} media
 * @param {number} episode
 */
export async function simklTarget (media, episode) {
  if (!media || media.isSora) return null
  if (media.isTmdb) return mediaTarget(media, episode, false)
  if (!settings.value.simklScrobbleAnime || typeof media.id !== 'number') return null
  return simklAnimeTarget(media.id, media.idMal, episode)
}

/** Simkl locks the writes of a user for 20 s after each one. */
const WRITE_LOCK_MS = 21_000
let sequence = 0

/**
 * /scrobble/start | pause | stop. Stop at 80% or more marks it watched on Simkl, below it saves the progress.
 * @param {'start' | 'pause' | 'stop'} action
 * @param {any} target simklTarget()
 * @param {number} progress 0-100
 */
export async function simklScrobble (action, target, progress) {
  const turn = ++sequence
  let res = await simklRequest('POST', `/scrobble/${action}`, simklBody(target, progress))
  if (res && simklWriteLocked(res.status, res.data)) {
    // Another write less than 20 s ago (a pause right after the start): sent again once the lock is over, unless a
    // newer scrobble was sent meanwhile.
    await new Promise(resolve => setTimeout(resolve, WRITE_LOCK_MS))
    if (turn !== sequence) return res
    res = await simklRequest('POST', `/scrobble/${action}`, simklBody(target, progress))
  }
  // 409: already marked watched in the last hour.
  if (res && res.status >= 400 && res.status !== 409) debug(`Simkl scrobble ${action} returned ${res.status}`)
  return res
}
