import { app, ipcMain } from 'electron'
import { join } from 'node:path'
import { cleanApiKey } from './deviceAuth.js'
import { saveSecret, loadSecret, deleteSecret } from './secretFile.js'

const API = 'https://api.mdblist.com'

/** @param {number} ms */
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))

/**
 * @typedef {{ key: string, user: string }} MDBListAccount
 * @typedef {'disconnected' | 'checking' | 'connected'} MDBListState
 */

/**
 * MDBList account of the app: the personal API key of the user (mdblist.com/preferences, "API Access"), checked with
 * GET /user, encrypted with safeStorage in userData, and every API request of the renderer
 * (common/modules/sync/mdblist.js) so the key never goes back to the page. MDBList answers to scripts of any origin
 * only for simple GET requests: the scrobbles (JSON POST) have to be sent from here anyway.
 */
export default class MDBList {
  /** @type {MDBListAccount | null} */
  account = null
  accountPath = join(app.getPath('userData'), 'mdblist-key')
  /** @type {MDBListState} */
  state = 'disconnected'
  error = ''
  /** Incremented by connect / unlink, so a running check doesn't apply its result. */
  generation = 0

  /** @param {import('electron').BrowserWindow} window */
  constructor (window) {
    this.window = window
    const account = loadSecret(this.accountPath, 'MDBList API key')
    if (account && cleanApiKey(account.key)) {
      this.account = { key: account.key, user: typeof account.user === 'string' ? account.user : '' }
      this.state = 'connected'
    }
    ipcMain.handle('mdblist:status', () => this.status())
    ipcMain.handle('mdblist:connect', (event, key) => this.connect(key))
    ipcMain.on('mdblist:unlink', () => this.unlink())
    ipcMain.handle('mdblist:request', (event, { method, path, body } = {}) => this.request(method, path, body))
  }

  status () {
    return { available: true, state: this.state, user: this.account?.user || '', error: this.error }
  }

  /** @param {MDBListState} state */
  setState (state) {
    this.state = state
    if (!this.window.isDestroyed()) this.window.webContents.send('mdblist:status', this.status())
  }

  /**
   * @param {string} path
   * @param {string} key
   */
  url (path, key) {
    return `${API}${path}${path.includes('?') ? '&' : '?'}apikey=${encodeURIComponent(key)}`
  }

  headers () {
    return { 'Content-Type': 'application/json', 'User-Agent': `Tsumi/${app.getVersion()}` }
  }

  /**
   * Checks the key with GET /user and keeps it when MDBList accepts it.
   * @param {any} value key typed in Settings
   */
  async connect (value) {
    const key = cleanApiKey(value)
    const generation = ++this.generation
    if (!key) {
      this.error = 'This is not an MDBList API key.'
      this.setState(this.account ? 'connected' : 'disconnected')
      return this.status()
    }
    this.error = ''
    this.setState('checking')
    let error = ''
    try {
      const res = await fetch(this.url('/user', key), { headers: this.headers() })
      const user = await res.json().catch(() => null)
      if (generation !== this.generation) return this.status()
      if (res.ok) {
        const name = typeof user?.username === 'string' ? user.username : typeof user?.name === 'string' ? user.name : ''
        this.account = { key, user: name.slice(0, 80) }
        saveSecret(this.accountPath, this.account, 'MDBList API key')
      } else {
        error = res.status === 401 || res.status === 403 ? 'MDBList refused this API key.' : `MDBList could not check the key (${res.status}), try again.`
      }
    } catch (err) {
      if (generation !== this.generation) return this.status()
      error = `Could not reach MDBList: ${err instanceof Error ? err.message : err}`
    }
    this.error = error
    this.setState(this.account ? 'connected' : 'disconnected')
    return this.status()
  }

  unlink () {
    this.generation++
    this.account = null
    this.error = ''
    deleteSecret(this.accountPath, 'MDBList API key')
    this.setState('disconnected')
  }

  /**
   * Request for the renderer. Resolves to { status, data } (status 0: not possible / network error).
   * @param {string} method
   * @param {string} path
   * @param {any} [body]
   * @param {boolean} [retried]
   * @returns {Promise<{ status: number, data: any }>}
   */
  async request (method = 'GET', path = '', body, retried = false) {
    const account = this.account
    if (!account || typeof path !== 'string' || !path.startsWith('/') || path.includes('apikey')) return { status: 0, data: null }
    if (!['GET', 'POST'].includes(method)) return { status: 0, data: null }
    let res
    try {
      res = await fetch(this.url(path, account.key), { method, headers: this.headers(), body: body === undefined ? undefined : JSON.stringify(body) })
    } catch {
      return { status: 0, data: null }
    }
    if (res.status === 429 && !retried) {
      const wait = Number(res.headers.get('retry-after')) || 1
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
}
