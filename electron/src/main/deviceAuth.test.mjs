// Sign-in with a code (Simkl), the MDBList authorize page and API keys (MDBList). Run with:
// node electron/src/main/deviceAuth.test.mjs
import assert from 'node:assert/strict'
import { parseDeviceStart, safeHttpsUrl, deviceOutcome, oauthErrorWord, cleanApiKey, formBody, DEVICE_GRANT, MDBLIST_REDIRECT_URI, mdblistAuthorizeUrl } from './deviceAuth.js'

let passed = 0
let failed = 0
function test (name, fn) {
  try {
    fn()
    passed++
    console.log(`ok - ${name}`)
  } catch (error) {
    failed++
    console.error(`FAIL - ${name}\n${error?.stack || error}`)
  }
}

test('parseDeviceStart reads the device authorization answer', () => {
  const start = parseDeviceStart({
    device_code: 'dev123',
    user_code: 'ABCD-EFGH',
    verification_uri: 'https://simkl.com/pin',
    verification_uri_complete: 'https://simkl.com/pin/ABCD-EFGH',
    expires_in: 900,
    interval: 5
  })
  assert.deepEqual(start, { deviceCode: 'dev123', userCode: 'ABCD-EFGH', url: 'https://simkl.com/pin/ABCD-EFGH', expiresIn: 900, interval: 5 })
})

test('parseDeviceStart falls back to verification_uri and sane timings', () => {
  const start = parseDeviceStart({ device_code: 'd', user_code: 'u', verification_uri: 'https://simkl.com/pin', expires_in: 'x', interval: 0 })
  assert.equal(start?.url, 'https://simkl.com/pin')
  assert.equal(start?.expiresIn, 600)
  assert.equal(start?.interval, 5)
  assert.equal(parseDeviceStart({ device_code: 'd', user_code: 'u', verification_uri: 'https://a.b', expires_in: 99999, interval: 999 })?.expiresIn, 3600)
})

test('parseDeviceStart refuses answers without codes or with a non-https page', () => {
  assert.equal(parseDeviceStart(null), null)
  assert.equal(parseDeviceStart({ user_code: 'u', verification_uri: 'https://simkl.com/pin' }), null)
  assert.equal(parseDeviceStart({ device_code: 'd', user_code: 'u', verification_uri: 'javascript:alert(1)' }), null)
  assert.equal(parseDeviceStart({ device_code: 'd', user_code: 'u', verification_uri: 'http://simkl.com/pin' }), null)
})

test('safeHttpsUrl keeps https only', () => {
  assert.equal(safeHttpsUrl('https://simkl.com/pin'), 'https://simkl.com/pin')
  assert.equal(safeHttpsUrl('file:///etc/passwd'), '')
  assert.equal(safeHttpsUrl('not a url'), '')
  assert.equal(safeHttpsUrl(42), '')
})

test('deviceOutcome follows RFC 8628', () => {
  assert.equal(deviceOutcome(200, { access_token: 'a' }), 'done')
  assert.equal(deviceOutcome(200, {}), 'error')
  assert.equal(deviceOutcome(400, { error: 'authorization_pending' }), 'pending')
  assert.equal(deviceOutcome(400, { error: 'slow_down' }), 'slow')
  assert.equal(deviceOutcome(400, { error: 'expired_token' }), 'expired')
  assert.equal(deviceOutcome(400, { error: 'access_denied' }), 'denied')
  assert.equal(deviceOutcome(401, { error: 'invalid_client' }), 'error')
  assert.equal(deviceOutcome(503, null), 'pending')
  assert.equal(deviceOutcome(429, null), 'pending')
  assert.equal(deviceOutcome(0, null), 'pending')
})

test('oauthErrorWord keeps a short safe word', () => {
  assert.equal(oauthErrorWord({ error: 'invalid_client' }), 'invalid_client')
  assert.equal(oauthErrorWord({ error: '<b>bad</b> thing' }), 'bbadbthing')
  assert.equal(oauthErrorWord(null), '')
})

test('cleanApiKey trims and refuses anything that is not a key', () => {
  assert.equal(cleanApiKey('  abcDEF123456789xyz  '), 'abcDEF123456789xyz')
  assert.equal(cleanApiKey('short'), '')
  assert.equal(cleanApiKey('abc def ghi jkl'), '')
  assert.equal(cleanApiKey('abcdefgh&apikey=x'), '')
  assert.equal(cleanApiKey(undefined), '')
})

test('formBody encodes the device grant', () => {
  assert.equal(formBody({ grant_type: DEVICE_GRANT, client_id: 'c d' }), 'grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code&client_id=c+d')
})

test('mdblistAuthorizeUrl asks for a code with PKCE and the https redirect page', () => {
  const url = new URL(mdblistAuthorizeUrl({ clientId: 'client', state: 'state123', challenge: 'chal-lenge_' }))
  assert.equal(url.origin + url.pathname, 'https://mdblist.com/oauth/authorize/')
  assert.equal(url.searchParams.get('response_type'), 'code')
  assert.equal(url.searchParams.get('client_id'), 'client')
  assert.equal(url.searchParams.get('redirect_uri'), MDBLIST_REDIRECT_URI)
  assert.equal(url.searchParams.get('scope'), 'write')
  assert.equal(url.searchParams.get('state'), 'state123')
  assert.equal(url.searchParams.get('code_challenge'), 'chal-lenge_')
  assert.equal(url.searchParams.get('code_challenge_method'), 'S256')
  assert.ok(MDBLIST_REDIRECT_URI.startsWith('https://'))
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
