// Entry of the webOS build, before common/main.js (webpack.config.cjs): the platform side of the IPC the app uses.
import { IPC } from './preload.js'
import { setupRemote } from './remote.js'
import { setupLogin } from './login.js'
import { setupSync } from './sync.js'
import { hasLuna, lunaRequest } from './luna.js'

setupRemote()
// AniList sign-in with a QR code ('open-auth').
setupLogin()
// Simkl and MDBList (simkl:*, mdblist:*), before common/ asks for their status.
setupSync()

// Links (AniList, MAL, the extension pages...): the TV's web browser.
IPC.on('open', url => {
  if (!hasLuna) {
    window.open(url, '_blank')
    return
  }
  lunaRequest('luna://com.webos.applicationManager/launch', { id: 'com.webos.app.browser', params: { target: String(url) } })
    .catch(error => console.error('Could not open the browser', error))
})

// The TV keeps one app in front: closing goes back to the launcher.
IPC.on('close', () => window.close())
IPC.on('quit', () => window.close())
