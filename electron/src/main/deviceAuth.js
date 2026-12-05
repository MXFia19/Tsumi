// Sign-in with a code (OAuth 2.0 device authorization grant, RFC 8628, Simkl), the MDBList authorize page (PKCE, the
// verifier and the callback come from traktAuth.js) and API keys: pure helpers of simkl.js and mdblist.js, tested by
// deviceAuth.test.mjs.

export const DEVICE_GRANT = 'urn:ietf:params:oauth:grant-type:device_code'

/**
 * Redirect URI registered in the MDBList app (a "Public PKCE App"): MDBList only accepts https or loopback redirects,
 * so it is a GitHub Pages page (docs/mdblist/index.html) that sends the code on to tsumi://mdblist/callback. Identical
 * in the authorize request and the token exchange.
 */
export const MDBLIST_REDIRECT_URI = 'https://mxfia19.github.io/Tsumi/mdblist/'

/**
 * Authorize page of MDBList: authorization code flow with PKCE (S256), the only scope is write.
 * @param {{ clientId: string, state: string, challenge: string }} options
 */
export function mdblistAuthorizeUrl ({ clientId, state, challenge }) {
  const params = new URLSearchParams({
    response_type: 'code',
    client_id: clientId,
    redirect_uri: MDBLIST_REDIRECT_URI,
    scope: 'write',
    state,
    code_challenge: challenge,
    code_challenge_method: 'S256'
  })
  return `https://mdblist.com/oauth/authorize/?${params}`
}

/**
 * Answer of the device authorization endpoint, or null when it is not one.
 * @param {any} json
 * @returns {{ deviceCode: string, userCode: string, url: string, expiresIn: number, interval: number } | null}
 */
export function parseDeviceStart (json) {
  if (!json || typeof json.device_code !== 'string' || typeof json.user_code !== 'string' || !json.device_code || !json.user_code) return null
  const complete = safeHttpsUrl(json.verification_uri_complete)
  const plain = safeHttpsUrl(json.verification_uri)
  const url = complete || plain
  if (!url) return null
  const expiresIn = Number(json.expires_in)
  const interval = Number(json.interval)
  return {
    deviceCode: json.device_code,
    userCode: json.user_code.slice(0, 32),
    url,
    expiresIn: Number.isFinite(expiresIn) && expiresIn > 0 ? Math.min(expiresIn, 3600) : 600,
    interval: Number.isFinite(interval) && interval >= 1 ? Math.min(interval, 60) : 5
  }
}

/**
 * Only https pages are opened in the browser (the answer comes from the network).
 * @param {any} value
 */
export function safeHttpsUrl (value) {
  if (typeof value !== 'string') return ''
  try {
    const url = new URL(value)
    return url.protocol === 'https:' ? url.href : ''
  } catch {
    return ''
  }
}

/**
 * What an answer of the token endpoint means while the sign-in waits for the user.
 * @param {number} status
 * @param {any} json
 * @returns {'done' | 'pending' | 'slow' | 'expired' | 'denied' | 'error'}
 */
export function deviceOutcome (status, json) {
  if (status >= 200 && status < 300) return json?.access_token ? 'done' : 'error'
  const error = typeof json?.error === 'string' ? json.error : ''
  if (error === 'authorization_pending') return 'pending'
  if (error === 'slow_down') return 'slow'
  if (error === 'expired_token') return 'expired'
  if (error === 'access_denied') return 'denied'
  // A server error or a rate limit is not the end of the sign-in: asked again at the next interval.
  if (status === 429 || status >= 500 || status === 0) return 'pending'
  return 'error'
}

/**
 * OAuth error code reduced to a short word that is safe to show (never the description).
 * @param {any} json
 */
export function oauthErrorWord (json) {
  const error = typeof json?.error === 'string' ? json.error : ''
  return error.replace(/[^\w.-]/g, '').slice(0, 40)
}

/**
 * An API key typed or pasted in the settings: trimmed, letters, digits, - and _ only.
 * @param {any} value
 * @returns {string} '' when it can't be a key
 */
export function cleanApiKey (value) {
  if (typeof value !== 'string') return ''
  const key = value.trim()
  return /^[\w-]{8,128}$/.test(key) ? key : ''
}

/**
 * Body of an application/x-www-form-urlencoded request.
 * @param {Record<string, string>} fields
 */
export function formBody (fields) {
  return new URLSearchParams(fields).toString()
}
