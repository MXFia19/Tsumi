import { writable } from 'simple-store-svelte'

// The Watch Together settings the engine reads (common/modules/util.js defaults), kept in this browser.
const KEY = 'tsumi-w2g-web'

const defaults = {
  w2gAutoSync: true,
  w2gDisplayName: '',
  w2gWatchOnMyOwn: false,
  w2gVoiceDucking: true,
  // The website sends no video: it watches the video of a member of the desktop app.
  w2gRelay: false,
  w2gPushToTalk: false,
  w2gPushToTalkKey: 'KeyT',
  w2gTurnUrl: '',
  w2gTurnUsername: '',
  w2gTurnCredential: ''
}

function load () {
  try {
    const saved = JSON.parse(localStorage.getItem(KEY) || '{}')
    return saved && typeof saved === 'object' ? saved : {}
  } catch {
    return {}
  }
}

export const settings = writable({ ...defaults, ...load(), w2gRelay: false })

settings.subscribe(value => {
  try {
    localStorage.setItem(KEY, JSON.stringify(value))
  } catch {}
})
