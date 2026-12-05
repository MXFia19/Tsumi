import { app, ipcMain, shell } from 'electron'
import { join } from 'node:path'
import { MDBLIST_REDIRECT_URI, mdblistAuthorizeUrl, oauthErrorWord, cleanApiKey, formBody } from './deviceAuth.js'
import { createPkce, parseCallback } from './traktAuth.js'
import { saveSecret, loadSecret, deleteSecret } from './secretFile.js'

/* global __MDBLIST_CLIENT_ID__ */
// Injected at build time from the MDBLIST_CLIENT_ID environment variable (electron/webpack.config.cjs, DefinePlugin): the
// Client ID of a "Public PKCE App" registered on mdblist.com/developer, with the redirect URI
// https://mxfia19.github.io/Tsumi/mdblist/. Empty: no sign-in with MDBList in this build, the API key of the user still
// works. There is no client secret.
const CLIENT_ID = typeof __MDBLIST_CLIENT_ID__ === 'string' ? __MDBLIST_CLIENT_ID__ : ''

const API = 'https://api.mdblist.com'
/** A sign-in started in the browser is abandoned after this long. */
const LINK_TIMEOUT_MS = 10 * 60_000

/** @param {number} ms */
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))

/**
 * @typedef {{ kind: 'key', key: string, user: string }} MDBListKeyAccount
 * @typedef {{ kind: 'oauth', access: string, refresh: string, expiresAt: number, user: string }} MDBListOAuthAccount
 * @typedef {MDBListKeyAccount | MDBListOAuthAccount} MDBListAccount
 * @typedef {'disconnected' | 'linking' | 'checking' | 'connected'} MDBListState
 */

/**
 * MDBList account of the app, two ways to connect:
 * - sign-in with MDBList (authorization code flow and PKCE, when the build has a Client ID): the authorize page opens
 *   in the browser, MDBList redirects to https://mxfia19.github.io/Tsumi/mdblist/, which opens
 *   tsumi://mdblist/callback, routed here by protocol.js. Access tokens last 30 days and are refreshed;
 * - the personal API key of the user (mdblist.com/preferences, "API Access"), checked with GET /user.
 * The account is encrypted with safeStorage in userData, and every API request of the renderer
 * (common/modules/sync/mdblist.js) goes through here so the tokens and the key never go back to the page. MDBList
 * answers to scripts of any origin only for simple GET requests: the scrobbles (JSON POST) have to be sent from here
 * anyway.
 */
export default class MDBList {
  signIn = !!CLIENT_ID
  /** @type {MDBListAccount | null} */
  account = null
  accountPath = join(app.getPath('userData'), 'mdblist-key')
  /** @type {MDBListState} */
  state = 'disconnected'
  error = ''
  /**
   * Sign-in waiting for the browser. The verifier and state belong to this attempt only: kept in memory, never sent to
   * the page.
   * @type {{ url: string, expiresAt: number, verifier: string, state: string, timer: ReturnType<typeof setTimeout> } | null}
   */
  linking = null
  /** Incremented by link / connect / cancel / unlink, so a running request doesn't apply its result. */
  generation = 0
  /** @type {Promise<boolean> | null} */
  refreshing = null

  /** @param {import('electron').BrowserWindow} window */
  constructor (window) {
    this.window = window
    this.account = this.readAccount(loadSecret(this.accountPath, 'MDBList account'))
    if (this.account) this.state = 'connected'
    ipcMain.handle('mdblist:status', () => this.status())
    ipcMain.handle('mdblist:connect', (event, key) => this.connect(key))
    ipcMain.on('mdblist:link', () => this.link())
    ipcMain.on('mdblist:cancel', () => this.cancel())
    ipcMain.on('mdblist:open', () => { if (this.linking?.url) shell.openExternal(this.linking.url).catch(() => {}) })
    ipcMain.on('mdblist:unlink', () => this.unlink())
    ipcMain.handle('mdblist:request', (event, { method, path, body } = {}) => this.request(method, path, body))
  }

  /**
   * Saved account (the first versions saved { key, user } only).
   * @param {any} saved
   * @returns {MDBListAccount | null}
   */
  readAccount (saved) {
    const user = typeof saved?.user === 'string' ? saved.user : ''
    if (saved?.kind === 'oauth' && typeof saved.access === 'string' && saved.access && typeof saved.refresh === 'string' && saved.refresh) {
      return { kind: 'oauth', access: saved.access, refresh: saved.refresh, expiresAt: Number(saved.expiresAt) || 0, user }
    }
    const key = cleanApiKey(saved?.key)
    return key ? { kind: 'key', key, user } : null
  }

  status () {
    return {
      available: true,
      signIn: this.signIn,
      state: this.state,
      user: this.account?.user || '',
      expiresAt: this.linking?.expiresAt || 0,
      error: this.error
    }
  }

  /** @param {MDBListState} state */
  setState (state) {
    this.state = state
    if (!this.window.isDestroyed()) this.window.webContents.send('mdblist:status', this.status())
  }

  /**
   * @param {string} path
   * @param {MDBListAccount | null} [account] API key accounts add ?apikey=
   */
  url (path, account) {
    if (account?.kind !== 'key') return API + path
    return `${API}${path}${path.includes('?') ? '&' : '?'}apikey=${encodeURIComponent(account.key)}`
  }

  /** @param {MDBListAccount | null} [account] OAuth accounts send their token */
  headers (account) {
    /** @type {Record<string, string>} */
    const headers = { 'Content-Type': 'application/json', 'User-Agent': `Tsumi/${app.getVersion()}` }
    if (account?.kind === 'oauth') headers.Authorization = `Bearer ${account.access}`
    return headers
  }

  /**
   * OAuth request (token exchange, refresh, revoke): form-encoded, with the Client ID only. The OAuth paths need their
   * trailing slash.
   * @param {string} path
   * @param {Record<string, string>} fields
   */
  postAuth (path, fields) {
    return fetch(API + path, {
      method: 'POST',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'User-Agent': `Tsumi/${app.getVersion()}` },
      body: formBody(fields)
    })
  }

  /**
   * Name shown in Settings ("Connected as ...").
   * @param {MDBListAccount} account
   * @returns {Promise<{ status: number, user: string }>}
   */
  async fetchUser (account) {
    const res = await fetch(this.url('/user', account), { headers: this.headers(account) })
    const user = await res.json().catch(() => null)
    const name = typeof user?.username === 'string' ? user.username : typeof user?.name === 'string' ? user.name : ''
    return { status: res.status, user: name.slice(0, 80) }
  }

  // Sign-in with MDBList

  /** Starts a sign-in: opens the authorize page of MDBList in the browser and waits for tsumi://mdblist/callback. */
  link () {
    if (!this.signIn || this.state === 'linking') return
    this.generation++
    this.error = ''
    const { verifier, challenge, state } = createPkce()
    const url = mdblistAuthorizeUrl({ clientId: CLIENT_ID, state, challenge })
    const timer = setTimeout(() => this.endLink('MDBList did not answer in time, try again.'), LINK_TIMEOUT_MS)
    timer.unref?.()
    this.linking = { url, expiresAt: Date.now() + LINK_TIMEOUT_MS, verifier, state, timer }
    this.setState('linking')
    shell.openExternal(url).catch(error => {
      if (this.linking?.state === state) this.endLink(`Could not open the browser: ${error instanceof Error ? error.message : error}`)
    })
  }

  /**
   * tsumi://mdblist/callback?code=...&state=... (protocol.js, opened by the redirect page). Ignored when no sign-in is
   * waiting or when the state is another one (an old or forged link).
   * @param {string} link
   */
  async callback (link) {
    const result = parseCallback(link)
    const linking = this.linking
    if (!result || !linking || !result.state || result.state !== linking.state) return
    ipcMain.emit('window-show')
    clearTimeout(linking.timer)
    this.linking = null // the code and the verifier are single-use
    if (result.error || !result.code) {
      this.endLink(result.error === 'access_denied' ? 'Access was denied on MDBList.' : `MDBList could not sign you in (${oauthErrorWord(result) || 'unknown error'}), try again.`)
      return
    }
    const generation = ++this.generation
    try {
      const res = await this.postAuth('/oauth/token/', {
        grant_type: 'authorization_code',
        code: result.code,
        redirect_uri: MDBLIST_REDIRECT_URI,
        client_id: CLIENT_ID,
        code_verifier: linking.verifier
      })
      const answer = await res.json().catch(() => null)
      if (generation !== this.generation) return
      if (!res.ok) {
        this.endLink(`MDBList refused the sign-in (${oauthErrorWord(answer) || res.status}), try again.`)
        return
      }
      const account = this.oauthAccount(answer)
      if (!account) {
        this.endLink('MDBList sent an unreadable answer, try again.')
        return
      }
      try {
        account.user = (await this.fetchUser(account)).user
      } catch {}
      if (generation !== this.generation) return
      this.saveAccount(account)
      this.endLink()
    } catch (error) {
      if (generation !== this.generation) return
      this.endLink(`Could not reach MDBList: ${error instanceof Error ? error.message : error}`)
    }
  }

  /**
   * @param {any} oauth answer of the token endpoint
   * @param {MDBListOAuthAccount} [previous] kept refresh token and user name on a refresh
   * @returns {MDBListOAuthAccount | null}
   */
  oauthAccount (oauth, previous) {
    const access = oauth?.access_token
    const refresh = oauth?.refresh_token || previous?.refresh
    if (typeof access !== 'string' || !access || typeof refresh !== 'string' || !refresh) return null
    // MDBList access tokens last 30 days.
    const expiresIn = Number(oauth.expires_in) > 0 ? Number(oauth.expires_in) : 30 * 86_400
    return { kind: 'oauth', access, refresh, expiresAt: Date.now() + expiresIn * 1000, user: previous?.user || '' }
  }

  /**
   * Stops waiting for the browser.
   * @param {string} [error]
   */
  endLink (error = '') {
    if (this.linking) clearTimeout(this.linking.timer)
    this.linking = null
    this.error = error
    this.setState(this.account ? 'connected' : 'disconnected')
  }

  cancel () {
    if (this.state !== 'linking') return
    this.generation++
    this.endLink()
  }

  // API key

  /**
   * Checks the key with GET /user and keeps it when MDBList accepts it.
   * @param {any} value key typed in Settings
   */
  async connect (value) {
    const key = cleanApiKey(value)
    if (!key) {
      this.error = 'This is not an MDBList API key.'
      this.setState(this.state) // nothing else changes (a running sign-in goes on)
      return this.status()
    }
    const generation = ++this.generation
    if (this.linking) clearTimeout(this.linking.timer)
    this.linking = null
    this.error = ''
    this.setState('checking')
    let error = ''
    try {
      /** @type {MDBListKeyAccount} */
      const account = { kind: 'key', key, user: '' }
      const { status, user } = await this.fetchUser(account)
      if (generation !== this.generation) return this.status()
      if (status >= 200 && status < 300) {
        account.user = user
        this.saveAccount(account)
      } else {
        error = status === 401 || status === 403 ? 'MDBList refused this API key.' : `MDBList could not check the key (${status}), try again.`
      }
    } catch (err) {
      if (generation !== this.generation) return this.status()
      error = `Could not reach MDBList: ${err instanceof Error ? err.message : err}`
    }
    this.error = error
    this.setState(this.account ? 'connected' : 'disconnected')
    return this.status()
  }

  /** @param {MDBListAccount} account */
  saveAccount (account) {
    this.account = account
    saveSecret(this.accountPath, account, 'MDBList account')
  }

  unlink () {
    this.generation++
    const account = this.account
    if (this.linking) clearTimeout(this.linking.timer)
    this.linking = null
    this.account = null
    this.refreshing = null
    this.error = ''
    deleteSecret(this.accountPath, 'MDBList account')
    this.setState('disconnected')
    if (account?.kind === 'oauth' && CLIENT_ID) this.postAuth('/oauth/revoke_token/', { token: account.refresh, client_id: CLIENT_ID }).catch(() => {})
  }

  /**
   * Refreshes the access token of a sign-in with MDBList; a refused refresh token disconnects the account.
   * @returns {Promise<boolean>}
   */
  refresh () {
    if (this.refreshing) return this.refreshing
    const account = this.account
    if (account?.kind !== 'oauth' || !CLIENT_ID) return Promise.resolve(false)
    // A disconnect (or a new sign-in) while the request runs wins: its answer must not bring the old account back.
    const current = () => this.account === account
    const refreshing = (async () => {
      try {
        const res = await this.postAuth('/oauth/token/', { grant_type: 'refresh_token', refresh_token: account.refresh, client_id: CLIENT_ID })
        if (!current()) return false
        if (res.ok) {
          const next = this.oauthAccount(await res.json(), account)
          if (!current() || !next) return false
          this.saveAccount(next)
          return true
        }
        if (res.status === 400 || res.status === 401) {
          this.account = null
          deleteSecret(this.accountPath, 'MDBList account')
          this.error = 'The MDBList session expired, connect again.'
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

  /**
   * Request for the renderer. Resolves to { status, data } (status 0: not possible / network error).
   * @param {string} method
   * @param {string} path
   * @param {any} [body]
   * @param {boolean} [retried]
   * @returns {Promise<{ status: number, data: any }>}
   */
  async request (method = 'GET', path = '', body, retried = false) {
    if (!this.account || typeof path !== 'string' || !path.startsWith('/') || path.startsWith('/oauth') || path.includes('apikey')) return { status: 0, data: null }
    if (!['GET', 'POST'].includes(method)) return { status: 0, data: null }
    if (this.account.kind === 'oauth' && Date.now() > this.account.expiresAt - 60_000) await this.refresh()
    const account = this.account
    if (!account) return { status: 401, data: null }
    let res
    try {
      res = await fetch(this.url(path, account), { method, headers: this.headers(account), body: body === undefined ? undefined : JSON.stringify(body) })
    } catch {
      return { status: 0, data: null }
    }
    if (res.status === 401 && account.kind === 'oauth' && !retried && await this.refresh()) return this.request(method, path, body, true)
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
