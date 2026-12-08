import { EventEmitter } from 'events'
import { writable } from 'simple-store-svelte'
import { RELAY_MAX_VIEWERS, RELAY_INFO_MS, VOICE_CONNECT_TIMEOUT_MS, relayBitrate } from '@/routes/w2g/components/sync.js'
import { gathered } from '@/routes/w2g/components/voice.js'
import { generateRandomHexCode } from '@/modules/util.js'
import Debug from 'debug'
const debug = Debug('ui:w2g-relay')

/**
 * v2.7 video relay (PROTOCOL.md "v2.7 additions"): a member of the desktop app sends its picture (subtitles drawn in)
 * and its sound to the members watching from the website, who have no extensions to play the episode themselves. One
 * dedicated RTCPeerConnection per viewer, signaled through `relayAsk` / `relaySignal` / `relayStop`, with a data
 * channel for the playback position. W2GClient decides who links with whom; this file only does the links.
 */

/**
 * @typedef {{ time: number, duration: number, paused: boolean, rate: number, mediaKey: string, state: string }} RelayInfo
 *   what the sender's player is doing, sent on the link's data channel
 * @typedef {{ stream: MediaStream, destroy: () => void }} RelayCapture
 * @typedef {{ capture: (onTrack: (track: MediaStreamTrack) => void) => RelayCapture, info: () => RelayInfo }} RelaySource
 *   capture: starts a capture of the picture and the sound; onTrack gets a track that replaces the one of its kind
 *   (the sound of the next episode); info: the playback now
 */

/**
 * What the player gives the relay: set by PlayerPage.svelte while an episode is loaded (desktop app only), else null.
 * @type {import('simple-store-svelte').Writable<RelaySource | null>}
 */
export const relaySource = writable(null)

/**
 * v2.8: reads the stream the player plays, for `linkAsk` (links.js shareableLink): set by the player of the apps
 * while an episode is loaded, else null.
 * @type {import('simple-store-svelte').Writable<(() => import('./links.js').LinkStream | null) | null>}
 */
export const linkSource = writable(null)

/** Playback info read from a data channel message, null when it does not fit. */
function readInfo (data) {
  if (typeof data !== 'string' || data.length > 1000) return null
  try {
    const raw = JSON.parse(data)
    const number = value => (typeof value === 'number' && Number.isFinite(value) && value >= 0 && value <= 10_000_000 ? value : 0)
    const state = ['playing', 'paused', 'buffering', 'loading', 'idle'].includes(raw?.state) ? raw.state : 'idle'
    return {
      time: number(raw?.time),
      duration: number(raw?.duration),
      paused: raw?.paused !== false,
      rate: number(raw?.rate) || 1,
      mediaKey: typeof raw?.mediaKey === 'string' ? raw.mediaKey.slice(0, 200) : '',
      state
    }
  } catch {
    return null
  }
}

/** One link of the sender with a viewer. */
class SendLink {
  /** @type {'connecting' | 'connected'} */
  state = 'connecting'
  closed = false
  #timer = null

  /**
   * @param {string} key the viewer's member key
   * @param {string} id the viewer's `relayAsk` id, echoed in every event of this link
   * @param {{ servers: RTCIceServer[], onConnected: () => void, onFailed: () => void }} handlers
   */
  constructor (key, id, { servers, onConnected, onFailed }) {
    this.key = key
    this.id = id
    this.pc = new RTCPeerConnection({ iceServers: servers })
    // Before the offer, so it is negotiated with it.
    this.channel = this.pc.createDataChannel('relay', { ordered: true })
    this.pc.oniceconnectionstatechange = () => {
      const state = this.pc.iceConnectionState
      if (state === 'connected' || state === 'completed') {
        clearTimeout(this.#timer)
        if (this.state !== 'connected') {
          this.state = 'connected'
          onConnected()
        }
      } else if (state === 'failed') {
        onFailed()
      }
    }
    this.#timer = setTimeout(() => { if (this.state !== 'connected') onFailed() }, VOICE_CONNECT_TIMEOUT_MS)
  }

  /** @param {RelayInfo} info */
  sendInfo (info) {
    if (this.closed || this.channel.readyState !== 'open') return
    try {
      this.channel.send(JSON.stringify(info))
    } catch (error) {
      debug('info', error)
    }
  }

  /** Video bitrate of this link, and the frame rate kept over the resolution when the upload is short. */
  setBitrate (bitrate) {
    for (const transceiver of this.pc.getTransceivers()) {
      if (transceiver.receiver.track?.kind !== 'video') continue
      const sender = transceiver.sender
      const parameters = sender.getParameters()
      if (!parameters.encodings?.length) parameters.encodings = [{}]
      parameters.encodings[0].maxBitrate = bitrate
      parameters.degradationPreference = 'maintain-framerate'
      sender.setParameters(parameters).catch(error => debug('bitrate', error))
    }
  }

  /** The tracks of the capture, and a send slot for the kind it has none of yet (the sound of a file still loading). */
  addTracks (stream) {
    for (const track of stream.getTracks()) this.pc.addTrack(track, stream)
    for (const kind of ['video', 'audio']) {
      if (!stream.getTracks().some(track => track.kind === kind)) this.pc.addTransceiver(kind, { direction: 'sendonly', streams: [stream] })
    }
    for (const transceiver of this.pc.getTransceivers()) transceiver.direction = 'sendonly'
  }

  /** @param {MediaStreamTrack} track */
  replaceTrack (track) {
    const transceiver = this.pc.getTransceivers().find(transceiver => transceiver.receiver.track?.kind === track.kind)
    transceiver?.sender.replaceTrack(track).catch(error => debug('replaceTrack', error))
  }

  close () {
    if (this.closed) return
    this.closed = true
    clearTimeout(this.#timer)
    this.pc.oniceconnectionstatechange = null
    try {
      this.channel.close()
      this.pc.close()
    } catch (error) {
      debug('close', error)
    }
  }
}

/**
 * Desktop app: sends the video of our player to the viewers who ask for it, RELAY_MAX_VIEWERS at most. The capture
 * runs while at least one viewer is linked.
 * Events: 'signal' ({ key, type, payload }: send that event to that member), 'viewers' (member keys linked or linking).
 */
export class RelaySender extends EventEmitter {
  /** @type {Map<string, SendLink>} viewer member key -> link */
  #links = new Map()
  /** @type {RelayCapture | null} */
  #capture = null
  #infoTimer = null
  #servers
  #unsubscribe

  /** @param {{ iceServers: () => RTCIceServer[] }} options */
  constructor ({ iceServers }) {
    super()
    this.#servers = iceServers
    // The player let the episode go (left the player, nothing loaded): the viewers are told, the links end.
    this.#unsubscribe = relaySource.subscribe(source => { if (!source) this.stopAll('idle') })
  }

  get viewers () {
    return [...this.#links.keys()]
  }

  /**
   * A viewer asks for our video (`relayAsk`). A new ask from a viewer replaces its link.
   * @param {string} key
   * @param {string} id
   * @param {{ enabled: boolean }} options enabled: the relay setting
   */
  async accept (key, id, { enabled }) {
    const source = relaySource.value
    this.close(key)
    if (!enabled) return this.#refuse(key, id, 'off')
    if (!source || source.info().state === 'idle') return this.#refuse(key, id, 'idle')
    if (this.#links.size >= RELAY_MAX_VIEWERS) return this.#refuse(key, id, 'full')

    let capture
    try {
      capture = this.#startCapture(source)
    } catch (error) {
      debug('capture', error)
      return this.#refuse(key, id, 'idle')
    }
    const link = new SendLink(key, id, {
      servers: this.#servers(),
      onConnected: () => this.emit('viewers', this.viewers),
      onFailed: () => {
        if (this.#links.get(key) !== link) return
        this.close(key)
        this.emit('signal', { key, type: 'relayStop', payload: { id } })
      }
    })
    this.#links.set(key, link)
    this.emit('viewers', this.viewers)
    link.addTracks(capture.stream)
    link.channel.onopen = () => link.sendInfo(source.info())
    try {
      await link.pc.setLocalDescription(await link.pc.createOffer())
      this.#applyBitrates()
      await gathered(link.pc)
      if (link.closed) return
      this.emit('signal', { key, type: 'relaySignal', payload: { id, sdp: { type: 'offer', sdp: link.pc.localDescription?.sdp } } })
    } catch (error) {
      debug('offer', error)
      if (this.#links.get(key) === link) this.close(key)
      this.emit('signal', { key, type: 'relayStop', payload: { id } })
    }
  }

  /**
   * The viewer's answer (`relaySignal` answer).
   * @param {string} key
   * @param {{ id: string, sdp: RTCSessionDescriptionInit }} payload
   */
  async signal (key, payload) {
    const link = this.#links.get(key)
    if (!link || link.id !== payload.id || payload.sdp.type !== 'answer' || link.pc.signalingState !== 'have-local-offer') return
    try {
      await link.pc.setRemoteDescription(payload.sdp)
    } catch (error) {
      debug('answer', error)
      this.close(key)
    }
  }

  /** The viewer stopped watching (`relayStop` from it). */
  stopped (key, id) {
    if (this.#links.get(key)?.id === id) this.close(key)
  }

  /** Ends the link with that viewer, without telling it. */
  close (key) {
    const link = this.#links.get(key)
    if (!link) return
    link.close()
    this.#links.delete(key)
    if (!this.#links.size) this.#stopCapture()
    else this.#applyBitrates()
    this.emit('viewers', this.viewers)
  }

  /** Ends every link and tells the viewers why. */
  stopAll (reason) {
    for (const [key, link] of [...this.#links]) {
      this.close(key)
      this.emit('signal', { key, type: 'relayStop', payload: { id: link.id, reason } })
    }
  }

  destroy () {
    this.stopAll('left')
    this.#unsubscribe?.()
    this.removeAllListeners()
  }

  #refuse (key, id, reason) {
    debug(`refused ${key}: ${reason}`)
    this.emit('signal', { key, type: 'relayStop', payload: { id, reason } })
  }

  /** @param {RelaySource} source */
  #startCapture (source) {
    if (this.#capture) return this.#capture
    this.#capture = source.capture(track => {
      for (const link of this.#links.values()) link.replaceTrack(track)
    })
    clearInterval(this.#infoTimer)
    this.#infoTimer = setInterval(() => {
      const info = relaySource.value?.info()
      if (info) for (const link of this.#links.values()) link.sendInfo(info)
    }, RELAY_INFO_MS)
    return this.#capture
  }

  #stopCapture () {
    clearInterval(this.#infoTimer)
    this.#infoTimer = null
    try {
      this.#capture?.destroy()
    } catch (error) {
      debug('capture destroy', error)
    }
    this.#capture = null
  }

  #applyBitrates () {
    const bitrate = relayBitrate(this.#links.size)
    for (const link of this.#links.values()) link.setBitrate(bitrate)
  }
}

/**
 * @typedef {{ key: string | null, state: 'idle' | 'asking' | 'connecting' | 'connected', stream: MediaStream | null, info: RelayInfo | null, infoAt: number }} RelayLinkView
 */

/**
 * Website: the video we watch, from one sender at a time.
 * Events: 'signal' ({ key, type, payload }: send that event to that member), 'state' (RelayLinkView),
 * 'info' (RelayInfo), 'ended' ({ key, reason, failed }: the link closed, refused or failed).
 */
export class RelayWatcher extends EventEmitter {
  /** @type {{ key: string, id: string, state: RelayLinkView['state'], pc: RTCPeerConnection | null, stream: MediaStream | null, info: RelayInfo | null, infoAt: number, timer: any } | null} */
  #link = null
  #servers

  /** @param {{ iceServers: () => RTCIceServer[] }} options */
  constructor ({ iceServers }) {
    super()
    this.#servers = iceServers
  }

  /** @returns {RelayLinkView} */
  get view () {
    const link = this.#link
    return { key: link?.key ?? null, state: link?.state ?? 'idle', stream: link?.stream ?? null, info: link?.info ?? null, infoAt: link?.infoAt ?? 0 }
  }

  /** Asks that member for its video; ends the link we had. */
  ask (key) {
    this.close({ tell: true })
    const id = generateRandomHexCode(16)
    const link = { key, id, state: /** @type {RelayLinkView['state']} */ ('asking'), pc: null, stream: null, info: null, infoAt: 0, timer: null }
    // No offer, or no connection, in time: failed.
    link.timer = setTimeout(() => this.#fail(link), VOICE_CONNECT_TIMEOUT_MS + 10_000)
    this.#link = link
    this.emit('signal', { key, type: 'relayAsk', payload: { id } })
    this.emit('state', this.view)
  }

  /**
   * The sender's offer (`relaySignal` offer): we answer.
   * @param {string} key
   * @param {{ id: string, sdp: RTCSessionDescriptionInit }} payload
   */
  async signal (key, payload) {
    const link = this.#link
    if (!link || link.key !== key || link.id !== payload.id || payload.sdp.type !== 'offer' || link.pc) return
    const pc = new RTCPeerConnection({ iceServers: this.#servers() })
    link.pc = pc
    link.state = 'connecting'
    pc.ontrack = ({ track, streams }) => {
      if (this.#link !== link) return
      link.stream = streams?.[0] ?? link.stream ?? new MediaStream()
      if (!link.stream.getTracks().includes(track)) link.stream.addTrack(track)
      this.emit('state', this.view)
    }
    pc.ondatachannel = ({ channel }) => {
      channel.onmessage = ({ data }) => {
        const info = readInfo(data)
        if (!info || this.#link !== link) return
        link.info = info
        link.infoAt = Date.now()
        this.emit('info', info)
      }
    }
    pc.oniceconnectionstatechange = () => {
      if (this.#link !== link) return
      const state = pc.iceConnectionState
      if ((state === 'connected' || state === 'completed') && link.state !== 'connected') {
        clearTimeout(link.timer)
        link.state = 'connected'
        this.emit('state', this.view)
      } else if (state === 'failed') {
        this.#fail(link)
      }
    }
    this.emit('state', this.view)
    try {
      await pc.setRemoteDescription(payload.sdp)
      await pc.setLocalDescription(await pc.createAnswer())
      await gathered(pc)
      if (this.#link !== link) return
      this.emit('signal', { key, type: 'relaySignal', payload: { id: link.id, sdp: { type: 'answer', sdp: pc.localDescription?.sdp } } })
    } catch (error) {
      debug('answer', error)
      this.#fail(link)
    }
  }

  /** The sender ended or refused the link (`relayStop`). */
  stopped (key, { id, reason }) {
    const link = this.#link
    if (!link || link.key !== key || link.id !== id) return
    this.close()
    this.emit('ended', { key, reason: reason ?? null, failed: false })
  }

  /** The sender left the lobby. */
  forget (key) {
    if (this.#link?.key !== key) return
    this.close()
    this.emit('ended', { key, reason: 'left', failed: false })
  }

  /** Ends the link; tell: send `relayStop` to the sender. */
  close ({ tell = false } = {}) {
    const link = this.#link
    if (!link) return
    this.#link = null
    clearTimeout(link.timer)
    if (tell) this.emit('signal', { key: link.key, type: 'relayStop', payload: { id: link.id } })
    if (link.pc) {
      link.pc.ontrack = null
      link.pc.ondatachannel = null
      link.pc.oniceconnectionstatechange = null
      try {
        link.pc.close()
      } catch (error) {
        debug('close', error)
      }
    }
    this.emit('state', this.view)
  }

  destroy () {
    this.close({ tell: true })
    this.removeAllListeners()
  }

  #fail (link) {
    if (this.#link !== link) return
    this.close({ tell: true })
    this.emit('ended', { key: link.key, reason: null, failed: true })
  }
}
