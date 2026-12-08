// The windows of the TV that are not the app's: a card above everything, with a title, lines of text, an optional QR
// code and buttons, for the remote (the first button focused, Back runs onBack). The AniList sign-in (login.js) and the
// pages to open on the phone (links.js) use it.
import qrcode from './vendor/qrcode.js'
import { takeBack } from './remote.js'
import { modalLayer } from '@/modules/modalstack.js'

const QR_PX = 368

const STYLE = `
.tv-login { position: fixed; top: 0; left: 0; right: 0; bottom: 0; z-index: 10000; display: flex; align-items: center; justify-content: center; background: rgba(0, 0, 0, .85); }
.tv-login-card { display: flex; align-items: center; max-width: 1240px; padding: 48px 56px; border-radius: 24px; background: #17191c; color: #e8eaed; box-shadow: 0 20px 60px rgba(0, 0, 0, .6); font-size: 26px; line-height: 1.45; }
.tv-login-qr { flex: none; width: ${QR_PX}px; height: ${QR_PX}px; margin-right: 56px; padding: 20px; box-sizing: content-box; border-radius: 16px; background: #fff; image-rendering: pixelated; }
.tv-login-text { min-width: 0; max-width: 680px; overflow-wrap: break-word; word-break: break-word; }
.tv-login-text h2 { margin: 0 0 20px; font-size: 40px; font-weight: 700; color: #fff; }
.tv-login-text ol { margin: 0; padding-left: 34px; }
.tv-login-text li + li { margin-top: 8px; }
.tv-login-text p { margin: 0 0 8px; }
.tv-login-note { margin-top: 16px !important; color: #9aa0a6; font-size: 21px; }
.tv-login-status { margin-top: 24px !important; font-weight: 600; }
.tv-login-status.error { color: #ff8a80; }
.tv-login-actions { margin-top: 32px; }
.tv-login-actions button { font: inherit; font-size: 26px; margin-right: 16px; padding: 14px 40px; border: 3px solid transparent; border-radius: 12px; background: #2a2e33; color: #e8eaed; outline: none; cursor: pointer; }
.tv-login-actions button.primary { background: #02a9ff; color: #0b1622; font-weight: 700; }
.tv-login-actions button:focus { border-color: #fff; }
`

/** @type {{ root: HTMLElement, card: HTMLElement, onBack: () => void, view?: object, layer: { destroy: () => void } | null, releaseBack: () => void } | null} */
let dialog = null

function element (tag, className, text) {
  const node = document.createElement(tag)
  if (className) node.className = className
  if (text) node.textContent = text
  return node
}

function openDialog () {
  if (!document.getElementById('tv-login-style')) {
    const style = element('style')
    style.id = 'tv-login-style'
    style.textContent = STYLE
    document.head.appendChild(style)
  }
  const root = element('div', 'tv-login')
  root.setAttribute('role', 'dialog')
  root.setAttribute('aria-modal', 'true')
  const card = element('div', 'tv-login-card')
  root.appendChild(card)
  document.body.appendChild(root)
  // A layer of the app's modal stack, above all of them: the D-pad stays inside (click.js), Esc closes it, focus goes
  // back to the login button after. Back is taken from the app's history while it is open. Both run the onBack of the
  // view drawn last.
  const back = () => dialog?.onBack()
  dialog = { root, card, onBack: () => {}, layer: null, releaseBack: takeBack(back) }
  dialog.layer = modalLayer(root, { open: true, close: back, priority: -1 })
}

export function closeDialog () {
  if (!dialog) return
  const { root, layer, releaseBack } = dialog
  dialog = null
  releaseBack()
  layer.destroy()
  root.remove()
}

/**
 * Draws the dialog: a title, text lines, an optional QR code, a status line and buttons (the first one focused).
 * @param {{ title: string, label?: string, qr?: string, steps?: string[], lines?: string[], note?: string, status?: string, error?: boolean, buttons: { label: string, primary?: boolean, onClick: () => void }[], onBack: () => void }} view
 */
export function render (view) {
  if (!dialog) openDialog()
  dialog.onBack = view.onBack
  dialog.view = view
  const { root, card } = dialog
  root.setAttribute('aria-label', view.title)
  while (card.firstChild) card.removeChild(card.firstChild)
  if (view.qr) {
    const image = element('img', 'tv-login-qr')
    image.src = view.qr
    image.alt = 'QR code'
    card.appendChild(image)
  }
  const text = element('div', 'tv-login-text')
  text.appendChild(element('h2', '', view.title))
  if (view.steps) {
    const list = element('ol')
    for (const step of view.steps) list.appendChild(element('li', '', step))
    text.appendChild(list)
  }
  for (const line of view.lines || []) text.appendChild(element('p', '', line))
  if (view.note) text.appendChild(element('p', 'tv-login-note', view.note))
  if (view.status) {
    const status = element('p', `tv-login-status${view.error ? ' error' : ''}`, view.status)
    status.setAttribute('role', 'status')
    text.appendChild(status)
  }
  const actions = element('div', 'tv-login-actions')
  for (const { label, primary, onClick } of view.buttons) {
    const button = element('button', primary ? 'primary' : '', label)
    button.type = 'button'
    button.addEventListener('click', onClick)
    // The remote's OK is a keydown only: a button turns Enter into a click on keypress, which it does not send. Its
    // own click is cancelled (it would run twice from a keyboard), like the app's buttons do (click.js).
    button.addEventListener('keydown', event => {
      if (event.key !== 'Enter' && event.keyCode !== 13) return
      event.preventDefault()
      event.stopPropagation()
      if (!event.repeat) onClick()
    })
    actions.appendChild(button)
  }
  text.appendChild(actions)
  card.appendChild(text)
  actions.firstChild?.focus({ preventScroll: true })
}

/**
 * Whether this view (the object given to render) is the one shown.
 * @param {object} view
 */
export function showing (view) {
  return !!view && dialog?.view === view
}

export function qrImage (text) {
  const code = qrcode(0, 'M')
  code.addData(text)
  code.make()
  return code.createDataURL(Math.max(2, Math.floor(QR_PX / code.getModuleCount())), 0)
}
