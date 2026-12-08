/* global TSUMI_WEBOS_VERSION */
// What the Electron preload gives the page (electron/src/preload/preload.js), for the webOS build: an in-page IPC (no
// main process: the handlers live in this folder), the version, and the address of the network service in place of
// the Electron proxy (getProxyBase / getProxyPort, used by modules/streaming.js and modules/extension.js).
import EventEmitter from 'events'
import { isLocalUrl } from '@/modules/sandbox/network.js'
import { networkService } from './luna.js'

// The PC app reads any answer (Electron webSecurity off); some APIs it uses send no CORS headers (the anime mappings
// service...). A cross-origin request the engine refuses is made again by the network service (POST /fetch, the same
// route as the modules), which reads it like the PC app would. A local address stays reachable only from a local one,
// redirects included (the service checks each one), like the modules.
const nativeFetch = window.fetch.bind(window)
const NULL_BODY = new Set([101, 103, 204, 205, 304])
window.fetch = async function fetch (input, init) {
  try {
    return await nativeFetch(input, init)
  } catch (error) {
    const request = new Request(input, init)
    if (request.signal?.aborted || !/^https?:/.test(request.url) || new URL(request.url).origin === location.origin) throw error
    const base = await networkService()
    if (!base || request.url.startsWith(base)) throw error
    const body = request.method === 'GET' || request.method === 'HEAD' ? undefined : await request.text()
    const proxied = await nativeFetch(`${base}/fetch`, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ url: request.url, method: request.method, headers: Object.fromEntries(request.headers), body, redirect: request.redirect, allowLocal: isLocalUrl(request.url) }),
      signal: request.signal
    })
    if (proxied.headers.get('x-proxy-error')) throw error
    return new Response(NULL_BODY.has(proxied.status) || request.method === 'HEAD' ? null : proxied.body, {
      status: proxied.status,
      statusText: proxied.statusText,
      headers: [...proxied.headers].filter(([name]) => !/^(x-final-url|x-redirected|x-location|x-set-cookie|access-control-)/i.test(name))
    })
  }
}

export const IPC = new EventEmitter()
IPC.setMaxListeners(0)

// Handlers of IPC.invoke, as ipcMain.handle on PC: those of the TV (sync.js: Simkl, MDBList). The others need the main
// process (downloads, Trakt, logs...) and fail, as on mobile.
const handlers = new Map()
/**
 * @param {string} channel
 * @param {(event: object, ...args: any[]) => any} handler
 */
export function handle (channel, handler) {
  handlers.set(channel, handler)
}
IPC.invoke = async (channel, ...args) => {
  const handler = handlers.get(channel)
  if (!handler) throw new Error(`${channel} is not available on the TV`)
  return handler({}, ...args)
}
// The Electron bridge removes every listener of a channel.
IPC.off = (event, listener) => (listener ? IPC.removeListener(event, listener) : IPC.removeAllListeners(event))

// Questions the app asks the main process on the channel of their answer (Settings: IPC.emit('version'), and 'player'
// for an external player, which the TV has not). Here there is one IPC for both sides: the question, without data,
// would reach the listeners of the answer and blank what they show. It is answered in its place, or dropped.
const ANSWERS = { version: () => TSUMI_WEBOS_VERSION, player: null }
const emit = IPC.emit.bind(IPC)
IPC.emit = (channel, ...args) => {
  if (args.length || !(channel in ANSWERS)) return emit(channel, ...args)
  const answer = ANSWERS[channel]
  return answer ? emit(channel, answer()) : false
}

window.IPC = IPC
// The architecture of the TV (aarch64, armv7l...) where the PC app shows the one of the computer (Settings > App).
window.version = { platform: 'webos', arch: String(navigator.platform || '').split(' ').pop() || '', session: '', app: TSUMI_WEBOS_VERSION }
window.electron = {
  isMinimized: async () => false,
  isFullScreen: async () => true,
  onMinimize: () => {},
  onFullScreen: () => {},
  getYouTube: async () => 'https://www.youtube-nocookie.com',
  getProxyBase: () => networkService(),
  // "<port>/<token>": the renderer builds http://localhost:${port}/... with it.
  getProxyPort: async () => (await networkService())?.replace(/^http:\/\/localhost:/, '') || null
}
