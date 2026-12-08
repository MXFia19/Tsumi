/* global TSUMI_WEBOS_VERSION */
// The part of Electron that the trackers of the PC app take (electron/src/main/simkl.js and mdblist.js), for the TV,
// where they run in the page (sync.js; webpack.config.cjs points their imports here): the version, ipcMain on the
// in-page IPC, and the browser of the computer as a QR code to scan with the phone (links.js).
import { IPC, handle } from '../preload.js'
import { openOnPhone } from '../links.js'

export const app = {
  getVersion: () => TSUMI_WEBOS_VERSION,
  // Only joined to a file name, which secretFile.js turns into a key of localStorage.
  getPath: () => 'userData'
}

export const ipcMain = {
  handle,
  on: (channel, listener) => IPC.on(channel, (...args) => listener({}, ...args)),
  // 'window-show' after a sign-in that came back by a tsumi:// link: there is none on the TV.
  emit: () => false
}

export const shell = {
  openExternal: async url => openOnPhone(url)
}
