// Keys of the LG remote the app does not know (the arrows and OK arrive as ArrowUp... and Enter, which click.js already
// turns into the D-pad navigation). Listened to before the app's own handlers (capture phase, registered first).
// - Back (461, or GoBack): closes the text field being typed in, then a dialog of this folder that took it (takeBack),
//   otherwise BrowserBack, which goes back through the app's own history (navigation.js: closes the modal, then the
//   previous page).
// - Play (415), Pause (19), Play/Pause (179/10252), Rewind (412), Fast-forward (417), Stop (413): the player's media
//   session actions (PlayerPage.svelte sets them with navigator.mediaSession.setActionHandler).
import { isTypingTarget } from '@/modules/navkeys.js'
import { topLayer } from '@/modules/modalstack.js'

const BACK = new Set([461, 10009])
const MEDIA = { 415: 'play', 19: 'pause', 179: 'playpause', 10252: 'playpause', 412: 'seekbackward', 417: 'seekforward', 413: 'stop' }
const MEDIA_KEYS = { MediaPlay: 'play', MediaPause: 'pause', MediaPlayPause: 'playpause', MediaRewind: 'seekbackward', MediaFastForward: 'seekforward', MediaStop: 'stop' }

/** Media session handlers, recorded as the page sets them (webOS has no media keys for them). */
const actions = new Map()

/** Handlers that take Back before the app's history (the sign-in dialog, login.js): the last one added runs. */
const backHandlers = []

/**
 * Back runs `handler` instead of going back, until the returned function is called.
 * @param {() => void} handler
 */
export function takeBack (handler) {
  backHandlers.push(handler)
  return () => {
    const index = backHandlers.indexOf(handler)
    if (index !== -1) backHandlers.splice(index, 1)
  }
}

function recordMediaSession () {
  const session = navigator.mediaSession || {}
  const original = typeof session.setActionHandler === 'function' ? session.setActionHandler.bind(session) : null
  const recorder = (action, handler) => {
    if (handler) actions.set(action, handler)
    else actions.delete(action)
    try { original?.(action, handler) } catch {}
  }
  if (navigator.mediaSession) {
    try {
      session.setActionHandler = recorder
      return
    } catch {}
  }
  // No media session on this engine: a stand-in the player can use.
  Object.defineProperty(navigator, 'mediaSession', {
    configurable: true,
    value: { metadata: null, playbackState: 'none', setActionHandler: recorder, setPositionState: () => {} }
  })
}

function runMedia (action) {
  const video = document.querySelector('video')
  if (action === 'playpause') action = video && !video.paused ? 'pause' : 'play'
  if (action === 'stop') action = 'pause'
  // Tsumi's play and pause handlers both toggle: only call the one that changes something.
  if ((action === 'play' && video && !video.paused) || (action === 'pause' && video?.paused)) return true
  const handler = actions.get(action)
  if (!handler) return false
  handler({ action })
  return true
}

export function setupRemote () {
  recordMediaSession()
  window.addEventListener('keydown', event => {
    const back = BACK.has(event.keyCode) || event.key === 'GoBack'
    const media = MEDIA[event.keyCode] || MEDIA_KEYS[event.key]
    if (!back && !media) return
    if (back) {
      event.preventDefault()
      event.stopImmediatePropagation()
      if (event.repeat) return
      // The Year in Review is a layer of its own, not a modal of navigation.js: Back closes it as Esc does
      // (modalstack.js), instead of going back through the history under it. First, even from its year list (a select,
      // which Back would only leave).
      if (topLayer()?.matches('.year-review')) {
        window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
        return
      }
      if (isTypingTarget(event.target)) {
        event.target.blur()
        return
      }
      if (backHandlers.length) {
        backHandlers[backHandlers.length - 1]()
        return
      }
      window.dispatchEvent(new KeyboardEvent('keydown', { key: 'BrowserBack', bubbles: true, cancelable: true }))
      return
    }
    if (runMedia(media)) {
      event.preventDefault()
      event.stopImmediatePropagation()
    }
  }, true)
}
