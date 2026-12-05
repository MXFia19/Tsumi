import { app, ipcMain, shell } from 'electron'
import { join } from 'node:path'
import { DEVICE_GRANT, parseDeviceStart, deviceOutcome, oauthErrorWord, formBody } from './deviceAuth.js'
import { saveSecret, loadSecret, deleteSecret } from './secretFile.js'

/* global __SIMKL_CLIENT_ID__ */
// Injected at build time from the SIMKL_CLIENT_ID environment variable (electron/webpack.config.cjs, DefinePlugin): the
// Client ID of a Simkl app of the "Mobile, desktop & browser apps" type (AUTH V2). Empty: Simkl is not available in this
// build. There is no client secret: the sign-in uses the device flow (a code typed on simkl.com/pin).
const CLIENT_ID = typeof __SIMKL_CLIENT_ID__ === 'string' ? __SIMKL_CLIENT_ID__ : ''

const API = 'https://api.simkl.com'
/** Read and write access: without media:write, Simkl only allows reading (no scrobble). */
const SCOPE = 'media:read media:write'
/** Simkl allows one POST per second. */
const WRITE_SPACING_MS = 1_100

/** @param {number} ms */
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))

/**
 * @typedef {{ access: string, refresh: string, expiresAt: number, user: string }} SimklToken
 * @typedef {'unavailable' | 'disconnected' | 'linking' | 'connected'} SimklState
 */

/**
 * Simkl account of the app (https://api.simkl.org, AUTH V2): sign-in with the device flow (Simkl shows a page where the
 * user types the code shown in Settings, the app asks for the token every few seconds meanwhile), tokens encrypted with
 * safeStorage in userData, refresh (access tokens last 7 days), and every API request of the renderer
 * (common/modules/sync/simkl.js) so the tokens never reach the page.
 */
export default class Simkl {
  available = !!CLIENT_ID
  /** @type {SimklToken | null} */
  token = null
  tokenPath = join(app.getPath('userData'), 'simkl-token')
  /** @type {SimklState} */
  state = 'unavailable'
  error = ''
  /**
   * Sign-in waiting for the user. The device code belongs to this attempt only: kept in this process, never sent to
   * the page (the user code is shown to the user anyway).
   * @type {{ deviceCode: string, userCode: string, url: string, expiresAt: number, interval: number, timer: ReturnType<typeof setTimeout> | null } | null}
   */
  linking = null
  /** Incremented by link / cancel / unlink, so a running request doesn't apply its result. */
  generation = 0
  /** @type {Promise<boolean> | null} */
  refreshing = null
  writeChain = Promise.resolve()
  lastWrite = 0

  /** @param {import('electron').BrowserWindow} window */
  constructor (window) {
    this.window = window
    if (this.available) {
      const token = loadSecret(this.tokenPath, 'Simkl token')
      if (token?.access && token?.refresh) this.token = token
      this.state = this.token ? 'connected' : 'disconnected'
    }
    ipcMain.handle('simkl:status', () => this.status())
    ipcMain.on('simkl:link', () => this.link())
    ipcMain.on('simkl:cancel', () => this.cancel())
    ipcMain.on('simkl:unlink', () => this.unlink())
    ipcMain.on('simkl:open', () => { if (this.linking?.url) shell.openExternal(this.linking.url).catch(() => {}) })
    ipcMain.handle('simkl:request', (event, { method, path, body } = {}) => this.request(method, path, body))
  }

  status () {
    return {
      available: this.available,
      state: this.state,
      user: this.token?.user || '',
      code: this.linking?.userCode || '',
      expiresAt: this.linking?.expiresAt || 0,
      error: this.error
    }
  }

  /** @param {SimklState} state */
  setState (state) {
    this.state = state
    if (!this.window.isDestroyed()) this.window.webContents.send('simkl:status', this.status())
  }

  /** client_id, app-name and app-version: required on every request. */
  query () {
    return new URLSearchParams({ client_id: CLIENT_ID, 'app-name': 'tsumi', 'app-version': app.getVersion() }).toString()
  }

  /**
   * @param {string} path
   */
  url (path) {
    return `${API}${path}${path.includes('?') ? '&' : '?'}${this.query()}`
  }

  /** @param {boolean} auth */
  headers (auth) {
    /** @type {Record<string, string>} */
    const headers = {
      'Content-Type': 'application/json',
      'User-Agent': `Tsumi/${app.getVersion()}`,
      'simkl-api-key': CLIENT_ID
    }
    if (auth && this.token) headers.Authorization = `Bearer ${this.token.access}`
    return headers
  }

  /**
   * OAuth request (device, token, refresh, revoke): form-encoded, with the Client ID only.
   * @param {string} path
   * @param {Record<string, string>} fields
   */
  postAuth (path, fields) {
    return fetch(this.url(path), {
      method: 'POST',
      headers: { ...this.headers(false), 'Content-Type': 'application/x-www-form-urlencoded' },
      body: formBody(fields)
    })
  }

  /** Starts a sign-in: asks Simkl for a code, opens its page in the browser and waits for the user to allow the app. */
  async link () {
    if (!this.available || this.state === 'linking') return
    const generation = ++this.generation
    this.error = ''
    this.setState('linking')
    try {
      const res = await this.postAuth('/oauth2/device', { client_id: CLIENT_ID, scope: SCOPE })
      const answer = await res.json().catch(() => null)
      if (generation !== this.generation) return
      const start = res.ok ? parseDeviceStart(answer) : null
      if (!start) {
        this.endLink(`Simkl refused the sign-in (${oauthErrorWord(answer) || res.status}), try again.`)
        return
      }
      this.linking = { deviceCode: start.deviceCode, userCode: start.userCode, url: start.url, expiresAt: Date.now() + start.expiresIn * 1000, interval: start.interval, timer: null }
      this.setState('linking')
      shell.openExternal(start.url).catch(() => {}) // the code is shown in Settings too, with "Open Simkl again"
      this.schedulePoll(generation)
    } catch (error) {
      if (generation === this.generation) this.endLink(`Could not reach Simkl: ${error instanceof Error ? error.message : error}`)
    }
  }

  /** @param {number} generation */
  schedulePoll (generation) {
    const linking = this.linking
    if (!linking || generation !== this.generation) return
    if (Date.now() >= linking.expiresAt) {
      // Simkl never says when the user refuses: the code just stops working.
      this.endLink('The Simkl code expired, try again.')
      return
    }
    linking.timer = setTimeout(() => this.poll(generation), linking.interval * 1000)
    linking.timer.unref?.()
  }

  /** @param {number} generation */
  async poll (generation) {
    const linking = this.linking
    if (!linking || generation !== this.generation) return
    /** @type {Response | null} */
    let res = null
    let answer = null
    try {
      res = await this.postAuth('/oauth2/token', { grant_type: DEVICE_GRANT, device_code: linking.deviceCode, client_id: CLIENT_ID })
      answer = await res.json().catch(() => null)
    } catch {}
    if (generation !== this.generation || this.linking !== linking) return
    const outcome = deviceOutcome(res?.status ?? 0, answer)
    if (outcome === 'pending' || outcome === 'slow') {
      if (outcome === 'slow') linking.interval += 5
      this.schedulePoll(generation)
      return
    }
    if (outcome === 'expired') return this.endLink('The Simkl code expired, try again.')
    if (outcome === 'denied') return this.endLink('Access was denied on Simkl.')
    if (outcome === 'error' || !this.saveToken(answer)) {
      return this.endLink(`Simkl refused the sign-in (${oauthErrorWord(answer) || res?.status || 'no answer'}), try again.`)
    }
    this.linking = null
    await this.loadUser()
    if (generation !== this.generation) return
    this.endLink()
  }

  /**
   * Stops waiting for the user.
   * @param {string} [error]
   */
  endLink (error = '') {
    if (this.linking?.timer) clearTimeout(this.linking.timer)
    this.linking = null
    this.error = error
    this.setState(this.token ? 'connected' : 'disconnected')
  }

  cancel () {
    if (this.state !== 'linking') return
    this.generation++
    this.endLink()
  }

  unlink () {
    this.generation++
    const token = this.token
    if (this.linking?.timer) clearTimeout(this.linking.timer)
    this.linking = null
    this.error = ''
    this.deleteToken()
    if (this.available) this.setState('disconnected')
    if (token) this.postAuth('/oauth2/revoke', { token: token.refresh || token.access, client_id: CLIENT_ID }).catch(() => {})
  }

  /** Name shown in Settings ("Connected as ..."). */
  async loadUser () {
    try {
      const res = await fetch(this.url('/users/settings'), { headers: this.headers(true) })
      if (!res.ok || !this.token) return
      const settings = await res.json()
      const name = settings?.user?.name
      this.token.user = typeof name === 'string' ? name.slice(0, 80) : ''
      saveSecret(this.tokenPath, this.token, 'Simkl token')
    } catch {}
  }

  /**
   * Refreshes the access token. Simkl keeps the same refresh token (180 days, extended by each use); a refused refresh
   * token disconnects the account.
   * @returns {Promise<boolean>}
   */
  refresh () {
    if (this.refreshing) return this.refreshing
    const token = this.token
    if (!token) return Promise.resolve(false)
    // A disconnect (or a new sign-in) while the request runs wins: its answer must not bring the old account back.
    const current = () => this.token === token
    const refreshing = (async () => {
      try {
        const res = await this.postAuth('/oauth2/token', { grant_type: 'refresh_token', client_id: CLIENT_ID, refresh_token: token.refresh })
        if (!current()) return false
        if (res.ok) {
          const answer = await res.json()
          if (!current()) return false
          return this.saveToken(answer, token)
        }
        if (res.status === 400 || res.status === 401) {
          this.deleteToken()
          this.error = 'The Simkl session expired, connect again.'
          this.setState('disconnected')
        }
        return false
      } catch {
        return false
      } finally {
        if (this.refreshing === refreshing) this.refreshing = null
      }
    })()
    this.refreshing = refreshing
    return refreshing
  }

  /** Waits for the spacing Simkl asks between two writes. */
  spaceWrite () {
    const turn = this.writeChain.then(async () => {
      const wait = this.lastWrite + WRITE_SPACING_MS - Date.now()
      if (wait > 0) await sleep(wait)
      this.lastWrite = Date.now()
    })
    this.writeChain = turn.catch(() => {})
    return turn
  }

  /**
   * Authenticated request for the renderer. Resolves to { status, data } (status 0: not possible / network error).
   * @param {string} method
   * @param {string} path
   * @param {any} [body]
   * @param {boolean} [retried]
   * @returns {Promise<{ status: number, data: any }>}
   */
  async request (method = 'GET', path = '', body, retried = false) {
    if (!this.available || !this.token || typeof path !== 'string' || !path.startsWith('/') || path.startsWith('/oauth')) return { status: 0, data: null }
    if (!['GET', 'POST'].includes(method)) return { status: 0, data: null }
    if (Date.now() > this.token.expiresAt - 60_000) await this.refresh()
    if (!this.token) return { status: 401, data: null }
    if (method !== 'GET') await this.spaceWrite()
    let res
    try {
      res = await fetch(this.url(path), { method, headers: this.headers(true), body: body === undefined ? undefined : JSON.stringify(body) })
    } catch {
      return { status: 0, data: null }
    }
    if (res.status === 401 && !retried && await this.refresh()) return this.request(method, path, body, true)
    if (res.status === 429 && !retried) {
      const wait = Number(res.headers.get('retry-after')) || 1
      // A daily quota (hours) is not waited for.
      if (wait <= 10) {
        await sleep(wait * 1000 + 100)
        return this.request(method, path, body, true)
      }
    }
    let data = null
    try {
      if (res.status !== 204) data = await res.json()
    } catch {}
    return { status: res.status, data }
  }

  /**
   * @param {any} oauth answer of the token endpoint
   * @param {SimklToken} [previous] kept refresh token and user name on a refresh
   * @returns {boolean}
   */
  saveToken (oauth, previous) {
    const access = oauth?.access_token
    const refresh = oauth?.refresh_token || previous?.refresh
    if (typeof access !== 'string' || !access || typeof refresh !== 'string' || !refresh) return false
    const expiresIn = Number(oauth.expires_in) > 0 ? Number(oauth.expires_in) : 7 * 86_400
    this.token = { access, refresh, expiresAt: Date.now() + expiresIn * 1000, user: previous?.user || '' }
    saveSecret(this.tokenPath, this.token, 'Simkl token')
    return true
  }

  deleteToken () {
    this.token = null
    // A refresh still running belongs to the removed token (refresh() ignores its answer).
    this.refreshing = null
    deleteSecret(this.tokenPath, 'Simkl token')
  }
}
