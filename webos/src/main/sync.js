// Simkl and MDBList on the TV: the classes of the main process of the PC app (electron/src/main/simkl.js and mdblist.js)
// run in the page, behind the few pieces of Electron and Node they use (shims/, where webpack.config.cjs points their
// imports). common/modules/sync/ talks to them through the IPC, as on PC, and the settings (Trackers) show them the same.
// - Simkl signs in with a code (device flow): its page opens on the phone, by a QR code (links.js). Its Client ID comes,
//   as on PC, from the SIMKL_CLIENT_ID environment variable of the build; without it Simkl is "not available".
// - MDBList: the personal API key. Its sign-in comes back through a tsumi:// link, which webOS can't hand to the app.
// - Trakt signs in only through a tsumi:// link (PKCE; its device flow needs the client secret): not on the TV.
import Simkl from '../../../electron/src/main/simkl.js'
import MDBList from '../../../electron/src/main/mdblist.js'
import { IPC } from './preload.js'
import { closeOnPhone } from './links.js'

// The BrowserWindow the classes send their status to: the page itself.
const page = {
  isDestroyed: () => false,
  webContents: {
    send (channel, status) {
      IPC.emit(channel, status)
      // The Simkl sign-in ended (connected, canceled, expired): its QR code goes away.
      if (channel === 'simkl:status' && status?.state !== 'linking') closeOnPhone('simkl.com')
    }
  }
}

export function setupSync () {
  return { simkl: new Simkl(page), mdblist: new MDBList(page) }
}
