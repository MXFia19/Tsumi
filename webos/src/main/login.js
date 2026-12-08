// Signing in on the TV. On PC the AniList and MyAnimeList pages open in a window that catches the tsumi://alauth or
// tsumi://malauth link they end on (electron/src/main/app.js, 'open-auth'). webOS cannot hand such a link to an app (its
// app manager only opens web addresses), so here the TV shows a QR code: the user signs in to AniList on their phone,
// through the AniList broker of Sora TV (sora-tv/anilist-broker-deno: an AniList client whose redirect goes to the
// broker, which trades the code for the token), and the TV asks the broker for the token until it is there. PKCE: the
// broker only gives the token to the TV that made the session (the verifier never leaves the TV), and only once. The
// token then goes where the PC one goes ('altoken', modules/settings.js).
// MyAnimeList has no broker: the dialog says so.
import { IPC } from './preload.js'
import { render, closeDialog, qrImage } from './dialog.js'

const BROKER = 'https://happy-cardinal-9333.mxfia19.deno.net'
const POLL_MS = 2500
const SESSION_MS = 10 * 60 * 1000 // how long the broker keeps a session

/** The running sign-in: a new one, a cancel or a close ends the polling of the previous one. */
let attempt = 0

function base64url (bytes) {
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

async function brokerCall (path, body) {
  const response = await fetch(`${BROKER}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body)
  })
  return response.json()
}

const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))

function cancel () {
  attempt++
  closeDialog()
  IPC.emit('auth-canceled')
}

function failed (message) {
  render({
    title: 'Log in to AniList',
    lines: [message],
    error: true,
    buttons: [{ label: 'Try again', primary: true, onClick: signInAniList }, { label: 'Cancel', onClick: cancel }],
    onBack: cancel
  })
}

async function signInAniList () {
  const id = ++attempt
  const cancelButton = { label: 'Cancel', onClick: cancel }
  render({ title: 'Log in to AniList', status: 'Preparing the code…', buttons: [cancelButton], onBack: cancel })

  let session, url, verifier
  try {
    if (!window.crypto?.subtle) throw new Error('this TV has no Web Crypto')
    verifier = base64url(crypto.getRandomValues(new Uint8Array(32)))
    const challenge = base64url(new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier))))
    const created = await brokerCall('/new', { challenge })
    if (!created.session || !created.url) throw new Error(created.error || 'no session')
    session = created.session
    url = created.url
  } catch (error) {
    if (id === attempt) failed(`Could not reach the sign-in service (${error.message}).`)
    return
  }
  if (id !== attempt) return

  render({
    title: 'Log in to AniList',
    qr: qrImage(url),
    steps: ['Scan this code with your phone.', 'Log in to AniList and allow access.', 'The TV signs in by itself.'],
    note: 'AniList asks you to allow "Sora TV": it is the sign-in service the TV goes through.',
    status: 'Waiting for your phone…',
    buttons: [cancelButton],
    onBack: cancel
  })

  const started = Date.now()
  while (id === attempt) {
    await sleep(POLL_MS)
    if (id !== attempt) return
    if (Date.now() - started > SESSION_MS) return failed('The code expired.')
    let answer
    try {
      answer = await brokerCall('/poll', { session, verifier })
    } catch {
      continue // the network failed this time: asked again
    }
    if (id !== attempt) return
    if (answer.status === 'ready' && answer.access_token) {
      attempt++
      closeDialog()
      IPC.emit('altoken', answer.access_token)
      return
    }
    if (answer.status === 'expired') return failed('The code expired.')
    if (answer.status !== 'pending') return failed('The sign-in service refused the code.')
  }
}

function myAnimeListUnavailable () {
  attempt++
  const close = () => closeDialog()
  render({
    title: 'Log in to MyAnimeList',
    lines: ['MyAnimeList sign-in is not available on the TV yet.', 'Log in with AniList instead.'],
    buttons: [{ label: 'OK', primary: true, onClick: close }],
    onBack: close
  })
}

export function setupLogin () {
  // modules/auth/expiry.js: loginAniList, loginMAL (also "Log in again" when a session expired).
  IPC.on('open-auth', url => {
    let host = ''
    try { host = new URL(url).hostname } catch {}
    if (host === 'anilist.co') signInAniList()
    else if (host === 'myanimelist.net') myAnimeListUnavailable()
  })
}
