import { join } from 'node:path'
import process from 'node:process'
import { pathToFileURL } from 'node:url'

import { toXmlString } from 'powertoast'
import { youtubeServer } from './youtube.js'
import Jimp from 'jimp'
import fs from 'fs'

import { BrowserWindow, Notification, Tray, Menu, nativeImage, app, dialog, ipcMain, powerMonitor, session } from 'electron'
let electronShutdownHandler
try {
  electronShutdownHandler = require('@paymoapp/electron-shutdown-handler')
} catch {
  console.warn('electron-shutdown-handler not available (native module not built), graceful shutdown on Windows will be limited')
}

import { development, getWindowState, saveWindowState, getDefaultBounds, openExternal, store, gpuDisabled } from './util.js'
import { isAppUrl, isExternalUrl, isWebUrl } from './security.js'
import Discord from './discord.js'
import Trakt from './trakt.js'
import Simkl from './simkl.js'
import MDBList from './mdblist.js'
import Protocol from './protocol.js'
import './yearReview.js'
import Updater from './updater.js'
import Dialog from './dialog.js'
import Debug from './debugger.js'
import { startStreamProxy, proxyBase, proxyToken } from './streamProxy.js'
import { setupVoicePermission } from './voice.js'
import DownloadManager from './downloads/manager.js'
import CastManager from './cast/index.js'
import { setupContextMenu } from './contextMenu.js'
import ExternalPlayer from './externalPlayer.js'

/** The page of the app: the only one the main window may show (it has the IPC bridge, see preload.js). */
const APP_URL = development ? 'http://localhost:5000/app.html' : pathToFileURL(join(__dirname, 'app.html')).href

/** Renderer crashes kept (in persist.json, so an app relaunch doesn't forget them) and how many are tolerated. */
const CRASH_WINDOW_MS = 10 * 60_000
const MAX_CRASHES = 5

/** Link of a notification (click or button): tsumi:// (handled by the app), http(s) or mailto. */
function isNotificationLink (url) {
  return typeof url === 'string' && (/^tsumi:/i.test(url) || isExternalUrl(url))
}

let lastExternal = { url: '', at: 0 }
/** Opens a link in the browser once (will-frame-navigate and will-navigate can both report the same navigation). */
function openExternalOnce (url) {
  const now = Date.now()
  if (url === lastExternal.url && now - lastExternal.at < 1000) return
  lastExternal = { url, at: now }
  openExternal(url)
}

/**
 * Keeps a window on the pages `isAllowed` accepts: a link or a script of the page can't take the window to another
 * site (for the main window that site would get the IPC bridge). http(s) links open in the browser instead, and the
 * page never opens windows of its own. Frames inside the page (YouTube embeds...) are not concerned.
 * @param {import('electron').WebContents} contents
 * @param {(url: string) => boolean} isAllowed
 * @param {{ external?: boolean }} [options] external: open blocked http(s) links and window.open links in the browser
 */
function guardNavigation (contents, isAllowed, { external = true } = {}) {
  const check = (event, url) => {
    if (isAllowed(url)) return
    event.preventDefault()
    if (external && isWebUrl(url)) openExternalOnce(url)
  }
  contents.on('will-frame-navigate', (event) => {
    if (event.isMainFrame) check(event, event.url)
  })
  contents.on('will-navigate', (event, url) => check(event, event.url || url))
  contents.setWindowOpenHandler(({ url }) => {
    if (external && isExternalUrl(url)) openExternalOnce(url)
    return { action: 'deny' }
  })
}

export default class App {
  icon = nativeImage.createFromPath(join(__dirname, process.platform === 'win32' ? '/icon_filled.ico' : '/icon_filled.png'))
  trayIcon = process.platform === 'darwin' ? nativeImage.createFromPath(join(__dirname, '/trayMacOSTemplate.png')) : this.icon
  trayNotifyIcon = nativeImage.createFromPath(join(__dirname, process.platform === 'darwin' ? '/trayNotifyMacOSTemplate.png' : process.platform === 'win32' ? '/icon_filled_notify.ico' : '/icon_filled_notify.png'))

  timeouts = new Set()
  stateTimeout = null

  isMinimized = false
  isFullScreen = false
  windowState = getWindowState()
  mainWindow = new BrowserWindow({
    ...this.windowState.bounds,
    minWidth: 320,
    minHeight: 390,
    frame: process.platform === 'darwin',
    titleBarStyle: 'hidden',
    ...(process.platform !== 'darwin'
      ? {
          titleBarOverlay: {
            color: 'rgba(47, 50, 65, 0)',
            symbolColor: '#eee',
            height: 28
          }
        }
      : {}),
    backgroundColor: '#17191c',
    autoHideMenuBar: true,
    webPreferences: {
      webSecurity: false,
      allowRunningInsecureContent: false,
      enableBlinkFeatures: 'FontAccess, AudioVideoTracks',
      backgroundThrottling: false,
      preload: join(__dirname, '/preload.js'),
      // Read by preload.js (window.version.app): the renderer shows the real version instead of a hardcoded one.
      additionalArguments: [`--tsumi-version=${app.getVersion()}`]
    },
    icon: this.icon,
    show: false
  })

  discord = new Discord(this.mainWindow)
  trakt = new Trakt(this.mainWindow)
  simkl = new Simkl(this.mainWindow)
  mdblist = new MDBList(this.mainWindow)
  protocol = new Protocol(this.mainWindow, { trakt: link => this.trakt.callback(link), mdblist: link => this.mdblist.callback(link) })
  updater = new Updater(this.mainWindow)
  dialog = new Dialog()
  downloads = new DownloadManager(this.mainWindow)
  cast = new CastManager(this.mainWindow)
  externalPlayer = new ExternalPlayer(this.mainWindow)
  tray = new Tray(this.trayIcon)
  imageDir = join(app.getPath('userData'), 'Cache', 'Image_Data')
  debug = new Debug()
  close = false
  ready = false
  notifications = {}

  constructor () {
    this.mainWindow.setMenuBarVisibility(false)
    // Only the app page in the main window; links of the page (synopses, changelogs...) open in the browser.
    guardNavigation(this.mainWindow.webContents, url => isAppUrl(url, APP_URL))
    // Watch Together voice chat: microphone only while in voice.
    setupVoicePermission(this.mainWindow)
    // Right-click menu (contextMenu.js): only where the page has no right-click handler of its own.
    setupContextMenu(this.mainWindow, { inspect: development })
    if (development) this.mainWindow.once('ready-to-show', () => this.showAndFocus(true))
    else ipcMain.once('main-ready', () => this.showAndFocus(true)) // HACK: Prevents the window from being shown while it's still loading. This is nice for production as the window can't be moved without the elements being rendered.
    ipcMain.on('ui-devtools', ({ sender }) => sender.openDevTools({ mode: 'detach' }))
    ipcMain.on('window-hide', () => this.mainWindow.hide())
    ipcMain.on('window-show', () => this.showAndFocus())
    ipcMain.on('minimize', () => this.mainWindow?.minimize())
    ipcMain.on('maximize', () => this.mainWindow?.isMaximized() ? this.mainWindow.unmaximize() : this.mainWindow.maximize())
    this.mainWindow.on('maximize', () => this.mainWindow.webContents.send('isMaximized', true))
    this.mainWindow.on('unmaximize', () => {
      saveWindowState(this.mainWindow)
      this.mainWindow.webContents.send('isMaximized', false)
    })
    const minimize = (isMinimized) => {
      this.isMinimized = isMinimized
      this.mainWindow.webContents.send('electron:onMinimize', !isMinimized)
    }
    ipcMain.handle('electron:isMinimized', () => this.isMinimized)
    this.mainWindow.on('minimize', () => minimize(true))
    this.mainWindow.on('hide', () => minimize(true))
    this.mainWindow.on('restore', () => minimize(false))
    this.mainWindow.on('show', () => minimize(false))
    const debounceState = () => {
      clearTimeout(this.stateTimeout)
      this.stateTimeout = setTimeout(() => saveWindowState(this.mainWindow), 150)
      this.stateTimeout.unref?.()
    }
    this.mainWindow.on('resize', debounceState)
    this.mainWindow.on('move', debounceState)
    const fullScreen = (isFullScreen) => {
      this.isFullScreen = isFullScreen
      this.mainWindow.webContents.send('electron:onFullScreen', isFullScreen)
    }
    ipcMain.handle('electron:isFullScreen', () => this.isFullScreen)
    // "<port>/<token>": the renderer builds `http://localhost:${port}/...` URLs, which then carry the secret path
    // segment every route of the proxy needs (streamProxy.js). getProxyBase is the full "http://localhost:<port>/<token>".
    ipcMain.handle('electron:getProxyPort', () => this.proxyPort ? `${this.proxyPort}/${proxyToken}` : null)
    ipcMain.handle('electron:getProxyBase', () => proxyBase())
    this.mainWindow.on('enter-full-screen', () => fullScreen(true))
    this.mainWindow.on('leave-full-screen', () => fullScreen(false))

    this.proxyPort = null
    startStreamProxy().then(port => {
      this.proxyPort = port
      this.mainWindow.webContents.send('electron:proxyPort', `${port}/${proxyToken}`)
    }).catch(error => {
      console.warn('Failed to start proxy:', error)
    })

    this.mainWindow.on('closed', () => this.destroy())
    ipcMain.on('close', () => { this.close = true; this.destroy() })

    ipcMain.on('close-prompt', () => {
      this.showAndFocus()
      this.mainWindow.webContents.send('window-close')
    })

    this.mainWindow.on('close', (event) => {
      if (!this.close) {
        event.preventDefault()
        this.showAndFocus()
        this.mainWindow.webContents.send('window-close')
      }
    })

    app.on('before-quit', e => {
      if (this.destroyed) return
      e.preventDefault()
      this.destroy()
    })

    powerMonitor.on('shutdown', e => {
      if (this.destroyed) return
      e.preventDefault()
      this.destroy()
    })

    this.createTray()

    fs.rmSync(this.imageDir, { recursive: true, force: true })
    ipcMain.on('notification-unread', async (e, notificationCount) => this.setTrayIcon(notificationCount))
    ipcMain.on('notification', async (e, opts) => {
      // A notification opens the app (tsumi://) or a web page, nothing else: Windows hands the link of a toast to the
      // shell like shell.openExternal would.
      const linkOf = activation => typeof activation === 'string' ? activation : activation?.launch
      if (opts.activation && !isNotificationLink(linkOf(opts.activation))) delete opts.activation
      if (Array.isArray(opts.button)) opts.button = opts.button.filter(button => isNotificationLink(linkOf(button?.activation)))
      // An image that can't be fetched or read (offline, 404, unknown format) leaves the toast without it.
      const icon = opts.icon ? await this.getImageSafe(opts.id, opts.icon) : null
      try {
        let notification
        if (process.platform === 'win32') {
          // powertoast takes file paths only (not the NativeImage of the app icon): without an image of its own, the
          // toast shows the app icon.
          if (icon) opts.icon = icon
          else delete opts.icon
          for (const [key, wideScreen] of [['heroImg', true], ['inlineImg', false]]) {
            const image = opts[key] ? await this.getImageSafe(opts.id, opts[key], wideScreen) : null
            if (image) opts[key] = image
            else delete opts[key]
          }
          notification = new Notification({ toastXml: toXmlString(opts) })
        } else {
          const simpleOpts = { title: opts.title, body: opts.message, icon: icon || this.icon }
          if (process.platform === 'darwin' && opts.button && opts.button.length) simpleOpts.actions = opts.button.map(button => ({ type: 'button', text: button.text }))
          notification = new Notification(simpleOpts)
          notification.on('click', () => this.activateNotification(opts.activation?.launch))
          if (process.platform === 'darwin') {
            notification.on('action', (event, index) => this.activateNotification(opts.button?.[index]?.activation))
          }
        }
        notification.show()
      } catch (error) {
        console.warn('Could not show the notification:', error?.message || error)
      }
    })

    if (process.platform === 'win32') {
      app.setAppUserModelId('com.github.50n50.tsumi')
      // this message usually fires in dev-mode from the parent process
      process.on('message', data => {
        if (data === 'graceful-exit') this.destroy()
      })
      try {
        if (electronShutdownHandler && typeof electronShutdownHandler.setWindowHandle === 'function') {
          electronShutdownHandler.setWindowHandle(this.mainWindow.getNativeWindowHandle())
          electronShutdownHandler.blockShutdown('Shutting down...')
          electronShutdownHandler.on('shutdown', async () => {
            await this.destroy()
            electronShutdownHandler.releaseShutdown()
          })
        }
      } catch (e) {
        console.warn('electron-shutdown-handler failed to initialize:', e.message)
      }
    } else {
      process.on('SIGTERM', () => this.destroy())
    }

    this.mainWindow.loadURL(APP_URL)

    if (development) this.mainWindow.webContents.openDevTools({ mode: 'detach' })

    this.mainWindow.webContents.on('render-process-gone', (e, { reason }) => this.onRendererGone(reason))

    let authWindow
    ipcMain.on('open-auth', (event, url) => {
      // Sign-in pages only (AniList, MyAnimeList...).
      if (!isWebUrl(url)) return
      if (authWindow && !authWindow.isDestroyed()) authWindow.loadURL(url)
      else {
        const partitionName = 'open-auth'
        authWindow = new BrowserWindow({
          width: 480,
          height: 720,
          webPreferences: {
            sandbox: true,
            contextIsolation: true,
            backgroundThrottling: false,
            allowRunningInsecureContent: false,
            partition: partitionName
          },
          icon: this.icon,
          title: 'Login',
          backgroundColor: '#17191c',
          autoHideMenuBar: true
        })

        // The sign-in pages may move between sites (login, consent...), but only over http(s); tsumi:// ends the sign-in.
        guardNavigation(authWindow.webContents, url => isWebUrl(url) || /^tsumi:/i.test(url), { external: false })
        // The sites it shows (and their frames) get no permission: no microphone, camera, location, notifications, and
        // no external app opened through a link (ms-*, search-ms:...). Electron grants everything without a handler.
        const authSession = session.fromPartition(partitionName)
        authSession.setPermissionRequestHandler((webContents, permission, callback) => callback(false))
        authSession.setPermissionCheckHandler(() => false)
        setupContextMenu(authWindow)
        authWindow.webContents.on('did-finish-load', () => authWindow.show())
        authWindow.webContents.on('did-start-loading', () => authWindow.webContents.insertCSS(`
            ::-webkit-scrollbar {
              width: 6px;
              height: 6px;
              background-color: transparent;
            }
            ::-webkit-scrollbar-thumb {
              background-color: #2a2e32;
              border-radius: 3px;
            }
            ::-webkit-scrollbar-corner {
              background-color: transparent;
            }
          `))
        authWindow.on('close', () => {
          this.mainWindow.webContents.send('auth-canceled')
          session.fromPartition(partitionName).clearStorageData()
        })
        // The service sends the result to tsumi://alauth or tsumi://malauth (redirect, or a navigation of the page).
        // The only place sign-in links are accepted from (protocol.js handleProtocol, fromSignIn).
        const finishAuth = (event, url) => {
          if (!/^tsumi:/i.test(url) || authWindow.isDestroyed()) return
          event.preventDefault()
          authWindow.destroy()
          this.protocol.handleProtocol(url, { fromSignIn: true })
          session.fromPartition(partitionName).clearStorageData()
        }
        authWindow.webContents.on('will-redirect', finishAuth)
        authWindow.webContents.on('will-navigate', finishAuth)

        authWindow.loadURL(url)
      }
    })

    ipcMain.on('quit-and-install', () => {
      if (this.updater.hasUpdate) this.destroy(true)
    })
  }

  /**
   * Notification click or button (macOS / Linux; Windows toasts are activated by the system): tsumi:// links are handled
   * here directly, web links open in the browser, anything else is ignored.
   * @param {unknown} url
   */
  activateNotification (url) {
    if (typeof url !== 'string' || !url) return
    if (/^tsumi:/i.test(url)) {
      this.showAndFocus()
      this.protocol.handleProtocol(url)
    } else {
      openExternal(url)
    }
  }

  /**
   * The renderer process died. A crash relaunches the app, an out-of-memory or killed renderer reloads the page (the
   * window would stay blank otherwise). The crashes are counted in persist.json over CRASH_WINDOW_MS, so relaunching
   * can't loop forever: after MAX_CRASHES the app explains and quits.
   * @param {string} reason
   */
  async onRendererGone (reason) {
    if (this.destroyed || !['crashed', 'oom', 'killed', 'abnormal-exit', 'memory-eviction'].includes(reason)) return
    console.warn(`Renderer process gone: ${reason}`)
    const now = Date.now()
    const stored = store.get('rendererCrashes')
    const crashes = (Array.isArray(stored) ? stored : []).filter(time => now - time < CRASH_WINDOW_MS)
    crashes.push(now)
    store.set('rendererCrashes', crashes)
    if (crashes.length > MAX_CRASHES) {
      store.set('rendererCrashes', [])
      await dialog.showMessageBox({ message: 'Crashed too many times.', title: 'Tsumi', detail: 'App crashed too many times. For a fix visit https://github.com/50n50/Tsumi/wiki/faq/', icon: this.icon })
      openExternal('https://github.com/50n50/Tsumi/wiki/faq/')
      this.destroy()
      return
    }
    if (reason === 'crashed') {
      app.relaunch()
      this.destroy()
    } else if (!this.mainWindow.isDestroyed()) {
      this.mainWindow.webContents.reload()
    }
  }

  destroyed = false
  async destroy (forceRunAfter = false) {
    if (this.destroyed) return
    this.destroyed = true
    this.updater.destroyed = true
    this.close = true
    this.mainWindow.hide()
    await this.trakt.beforeQuit() // last playback position (AniList note, Trakt / Simkl / MDBList stop)
    this.mainWindow.webContents?.closeDevTools?.()
    this.tray?.destroy()
    this.discord.destroy()
    this.cast.destroy()
    this.externalPlayer.destroy()
    for (const timeout of this.timeouts) clearTimeout(timeout)
    this.timeouts.clear()
    clearTimeout(this.stateTimeout)
    saveWindowState(this.mainWindow)
    youtubeServer?.close?.()
    if (!this.updater.install(forceRunAfter)) app.quit()
  }

  /** getImage, or null when the image can't be fetched, read or written. */
  async getImageSafe (id, url, wideScreen) {
    try {
      return await this.getImage(id, url, wideScreen)
    } catch (error) {
      let host = '?'
      try {
        host = new URL(url).host
      } catch {}
      console.warn(`Notification image unavailable (${host}): ${error?.message || error}`)
      return null
    }
  }

  imageCache = new Map()
  /**
   * The image of a notification as a local file, cropped (square icon, or 16:9 hero image): Windows toasts read
   * images from files.
   * @param {unknown} id
   * @param {string} url
   * @param {boolean} [wideScreen]
   */
  async getImage (id, url, wideScreen) {
    const cacheKey = `${id}_${url}_${wideScreen}`
    if (this.imageCache.has(cacheKey)) return this.imageCache.get(cacheKey)
    const res = await fetch(url, { signal: AbortSignal.timeout(15_000) })
    if (!res.ok) throw new Error(`HTTP ${res.status}`)
    const arrayBuffer = await res.arrayBuffer()
    // File name from the last path segment (no query, safe characters only); Jimp writes PNG or JPEG by extension.
    // The hero image has its own name: the same picture can also be the square icon.
    const lastSegment = new URL(url).pathname.split('/').pop() || ''
    const baseName = lastSegment.replace(/\.[^.]*$/, '').replace(/[^\w-]+/g, '_').slice(0, 60) || 'image'
    const extension = /\.jpe?g$/i.test(lastSegment) ? 'jpg' : 'png'
    const uniqueName = `${baseName}_${String(id).replace(/[^\w-]+/g, '_').slice(0, 40)}${wideScreen ? '_wide' : ''}.${extension}`
    const imagePath = join(this.imageDir, uniqueName)
    const image = await Jimp.read(Buffer.from(arrayBuffer))
    const { width, height } = image.bitmap
    if (wideScreen) {
      let adjWidth, adjHeight
      if (width / height > (16 / 9)) {
        adjWidth = Math.floor(height * (16 / 9))
        image.crop((width - adjWidth) / 2, 0, adjWidth, height)
      } else {
        adjHeight = Math.floor(width / (16 / 9))
        image.crop(0, (height - adjHeight) / 2, width, adjHeight)
      }
      await image.resize(adjWidth || width, adjHeight || height, Jimp.RESIZE_BEZIER).writeAsync(imagePath)
    } else {
      const squareRatio = Math.min(width, height)
      await image.crop((width - squareRatio) / 2, (height - squareRatio) / 2, squareRatio, squareRatio).resize(128, 128, Jimp.RESIZE_BEZIER).writeAsync(imagePath)
    }
    // Cached once the file is written (a toast never points at a file that is not there yet).
    this.imageCache.set(cacheKey, imagePath)
    const timeout = setTimeout(() => {
      this.timeouts.delete(timeout)
      fs.unlink(imagePath, (error) => {
        if (!error) this.imageCache.delete(cacheKey)
      })
    }, 90_000)
    timeout.unref?.()
    this.timeouts.add(timeout)
    return imagePath
  }

  notificationCount = 0
  setTrayIcon (notificationCount, verify) {
    if (this.destroyed) return
    if (!this.tray || this.tray.isDestroyed()) {
      this.tray = new Tray(this.trayIcon)
      this.createTray()
    }
    if (!verify) this.notificationCount = notificationCount
    if (this.notificationCount <= 0 || !this.notificationCount) {
      this.tray.setImage(this.trayIcon)
      this.mainWindow.setOverlayIcon(null, '')
    } else {
      this.mainWindow.setOverlayIcon(nativeImage.createFromPath(join(__dirname, `/icon_filled_notify_${this.notificationCount < 10 ? this.notificationCount : 'filled'}.png`)), `${this.notificationCount} Unread Notifications`)
      this.tray.setImage(this.trayNotifyIcon)
    }
  }

  createTray () {
    if (this.destroyed) return
    this.tray.setToolTip('Tsumi')
    this.setTrayMenu()
    this.tray.on('click', () => this.showAndFocus())
  }

  setTrayMenu () {
    if (this.destroyed || !this.tray || this.tray.isDestroyed()) return
    this.tray.setContextMenu(Menu.buildFromTemplate([
      { label: 'Tsumi', enabled: false },
      ...(this.ready
        ? [
            { type: 'separator' },
            { label: 'Show', click: () => this.showAndFocus() },
            { label: 'Restore', click: () => this.restoreWindow() }
          ]
        : []),
      { type: 'separator' },
      // Always there, even before the page is ready: the way out of a blank window (util.js gpuDisabled).
      {
        label: gpuDisabled ? 'Restart With Graphics Acceleration' : 'Restart Without Graphics Acceleration',
        click: () => this.restartGraphics(gpuDisabled)
      },
      { type: 'separator' },
      { label: 'Quit', click: () => this.destroy() }
    ]))
  }

  /**
   * Turns graphics acceleration off (or back on) for the next starts, and restarts.
   * @param {boolean} enable
   */
  restartGraphics (enable) {
    if (this.destroyed) return
    store.set('disableGpu', !enable)
    app.relaunch()
    this.destroy()
  }

  restoreWindow () {
    if (this.destroyed || this.mainWindow?.isDestroyed()) return
    const defaultBounds = getDefaultBounds()
    this.mainWindow.unmaximize()
    this.mainWindow.setFullScreen(false)
    this.mainWindow.setBounds(defaultBounds)
    /** HACK: Electron doesn't handle DPI scaling differences between monitors very well so we have to set the bounds twice... */
    setImmediate(() => {
      this.mainWindow.setBounds(defaultBounds)
      saveWindowState(this.mainWindow)
      this.showAndFocus()
    })
  }

  showAndFocus (ready = false) {
    if (!this.ready && !ready) return
    if (!this.ready) {
      this.ready = true
      this.setTrayMenu()
    }
    if (ready) {
      if (this.windowState.bounds.x && this.windowState.bounds.y) this.mainWindow.setBounds(this.windowState.bounds)
      if (this.windowState.isMaximized) this.mainWindow.maximize()
      if (this.windowState.isFullScreen) this.mainWindow.setFullScreen(true)
    }
    if (this.mainWindow.isMinimized()) {
      this.mainWindow.restore()
    } else if (!this.mainWindow.isVisible()) {
      this.mainWindow.show()
    } else {
      this.mainWindow.moveTop()
    }
    this.mainWindow.focus()
    this.setTrayIcon(0, true)
  }
}
