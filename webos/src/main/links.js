// Pages the PC app opens in the browser of the computer (shell.openExternal of electron/src/main/simkl.js: the page of
// Simkl where the sign-in code is typed). On the TV: a QR code, to open the page on the phone, where signing in is
// easier than with the remote. The sign-in goes on when the window is closed (Settings shows the code and opens it
// again); sync.js closes it when the sign-in ends.
import { render, closeDialog, showing, qrImage } from './dialog.js'

const SERVICES = {
  'simkl.com': { title: 'Connect Simkl', steps: ['Scan this code with your phone.', 'Log in to Simkl and allow Tsumi.', 'The TV connects by itself.'] }
}

/** @type {{ host: string, view: object } | null} */
let shown = null

function serviceOf (host) {
  return Object.keys(SERVICES).find(domain => host === domain || host.endsWith(`.${domain}`)) || ''
}

/** @param {string} url */
export function openOnPhone (url) {
  let parsed
  try {
    parsed = new URL(url)
  } catch {
    return
  }
  if (parsed.protocol !== 'https:') return
  const host = parsed.hostname
  const service = SERVICES[serviceOf(host)]
  const close = () => closeOnPhone(host)
  const view = {
    title: service?.title || 'Open on your phone',
    qr: qrImage(parsed.href),
    steps: service?.steps || ['Scan this code with your phone to open the page.'],
    note: `Or open ${host}${parsed.pathname.replace(/\/$/, '')} in a browser.`,
    status: service ? 'Waiting for your phone…' : '',
    buttons: [{ label: 'Close', primary: true, onClick: close }],
    onBack: close
  }
  shown = { host, view }
  render(view)
}

/**
 * Closes the QR code of a page of this site (of any site without one), unless another window took its place.
 * @param {string} [host]
 */
export function closeOnPhone (host) {
  if (!shown) return
  if (host && shown.host !== host && !(serviceOf(host) && serviceOf(host) === serviceOf(shown.host))) return
  const { view } = shown
  shown = null
  if (showing(view)) closeDialog()
}
