// Watch Together v2.8 stream links (PROTOCOL.md "v2.8 additions"): the link of the episode an app gives the members
// watching from the website, who play it themselves when their browser can. Pure helpers, unit tested by
// links.test.mjs (run with: node common/routes/w2g/components/links.test.mjs).
import { hostKind } from '../../../modules/sandbox/network.js'
import { streamKindFromUrl } from '../../../modules/streamkind.js'
import { LINK_NEEDS, MAX_LINK_LENGTH, MAX_LINK_SUBTITLES, MAX_LINK_LABEL } from './sync.js'

/**
 * Headers that change nothing for the server, or that the browser sends itself. A stream that wants any other one
 * (Cookie, Authorization, a token header) is opened with something of the user's: its link is not given.
 */
const HARMLESS_HEADERS = ['accept', 'accept-language', 'accept-encoding', 'range', 'cache-control', 'pragma', 'connection',
  'dnt', 'sec-fetch-dest', 'sec-fetch-mode', 'sec-fetch-site', 'sec-ch-ua', 'sec-ch-ua-mobile', 'sec-ch-ua-platform']

/** Query parameters that hold an account's key or password, not the signature of one link. */
const SECRET_PARAMS = ['apikey', 'api_key', 'api-key', 'password', 'passwd', 'pass', 'pwd']

/**
 * An http(s) link to a public host, without a user name or password in it. Links to the user's own machine or
 * network (the torrent server, the local proxy) mean nothing to anyone else, and the website never opens one.
 * @param {unknown} value
 */
export function isPublicLink (value) {
  if (typeof value !== 'string' || value.length > MAX_LINK_LENGTH) return false
  try {
    const url = new URL(value)
    return (url.protocol === 'http:' || url.protocol === 'https:') && !url.username && !url.password && hostKind(url.hostname) === 'public'
  } catch {
    return false
  }
}

/**
 * Hosts of the given links (lower case): those of the Stremio addons, whose links carry the addon's configuration
 * (a debrid key, a token) in their path.
 * @param {unknown[]} urls
 */
export function hostsOf (urls) {
  const hosts = []
  for (const value of urls) {
    try {
      const host = new URL(String(value)).hostname.toLowerCase()
      if (host && !hosts.includes(host)) hosts.push(host)
    } catch {}
  }
  return hosts
}

/** Whether the link can be given: public, not on a private host, no account key in its query. */
function shareable (value, privateHosts) {
  if (!isPublicLink(value)) return false
  const url = new URL(/** @type {string} */ (value))
  if (privateHosts.includes(url.hostname.toLowerCase())) return false
  return ![...url.searchParams.keys()].some(name => SECRET_PARAMS.includes(name.toLowerCase()))
}

/**
 * hls for an HLS playlist, file for a video file, null when the link doesn't say (the website tries the video element,
 * then hls.js).
 * @param {string} url
 * @returns {'hls' | 'file' | null}
 */
export function guessLinkType (url) {
  const kind = streamKindFromUrl(url)
  return kind === 'unknown' ? null : kind
}

/**
 * @typedef {{ url?: string | null, headers?: Record<string, unknown> | null, type?: 'hls' | 'file' | null,
 *   subtitles?: { url?: string | null, label?: string | null }[], privateHosts?: string[] }} LinkStream
 *   what the player of an app plays: the stream link and the headers it is opened with, hls when it plays it as HLS,
 *   its subtitle files; privateHosts: hosts whose links carry the user's configuration (hostsOf)
 * @typedef {{ url: string, type: 'hls' | 'file' | null, needs: string[], subtitles: { url: string, label: string }[] }} SharedLink
 */

/**
 * What an app answers to `linkAsk`: the link of its stream, or why it gives none.
 * @param {LinkStream | null | undefined} stream
 * @returns {{ link: SharedLink } | { reason: 'idle' | 'private' }}
 */
export function shareableLink (stream) {
  const privateHosts = stream?.privateHosts ?? []
  if (!stream?.url) return { reason: 'idle' }
  if (!shareable(stream.url, privateHosts)) return { reason: 'private' }
  /** @type {string[]} */
  const needs = []
  for (const [name, value] of Object.entries(stream.headers ?? {})) {
    if (value == null || value === '') continue
    const lower = name.toLowerCase()
    if (LINK_NEEDS.includes(lower)) {
      if (!needs.includes(lower)) needs.push(lower)
    } else if (!HARMLESS_HEADERS.includes(lower)) {
      return { reason: 'private' }
    }
  }
  const subtitles = []
  for (const subtitle of stream.subtitles ?? []) {
    if (subtitles.length >= MAX_LINK_SUBTITLES) break
    if (!subtitle?.url || !shareable(subtitle.url, privateHosts) || subtitles.some(entry => entry.url === subtitle.url)) continue
    subtitles.push({ url: subtitle.url, label: String(subtitle.label || '').trim().slice(0, MAX_LINK_LABEL) })
  }
  const type = stream.type === 'hls' || stream.type === 'file' ? stream.type : guessLinkType(stream.url)
  return { link: { url: stream.url, type, needs, subtitles } }
}

// ---------------------------------------------------------------- website: subtitle files as WebVTT

/** 0:01:02.50 (ASS) or 00:01:02,500 (SRT) -> 00:01:02.500; null when it is not a time. */
function vttTime (value) {
  const match = /^\s*(\d+):(\d{1,2}):(\d{1,2})[.,](\d{1,3})\s*$/.exec(value)
  if (!match) return null
  const [, hours, minutes, seconds, fraction] = match
  const ms = fraction.length === 2 ? Number(fraction) * 10 : fraction.length === 1 ? Number(fraction) * 100 : Number(fraction)
  return `${hours.padStart(2, '0')}:${minutes.padStart(2, '0')}:${seconds.padStart(2, '0')}.${String(ms).padStart(3, '0')}`
}

/** `Dialogue:` lines of an ASS / SSA file as WebVTT cues: their text without the drawing and style tags. */
function assToVtt (text) {
  const cues = []
  let format = ['layer', 'start', 'end', 'style', 'name', 'marginl', 'marginr', 'marginv', 'effect', 'text']
  let inEvents = false
  for (const line of text.split('\n')) {
    const trimmed = line.trim()
    if (/^\[.*\]$/.test(trimmed)) {
      inEvents = trimmed.toLowerCase() === '[events]'
      continue
    }
    if (!inEvents) continue
    if (/^format\s*:/i.test(trimmed)) {
      format = trimmed.replace(/^format\s*:/i, '').split(',').map(field => field.trim().toLowerCase())
      continue
    }
    if (!/^dialogue\s*:/i.test(trimmed)) continue
    const fields = trimmed.replace(/^dialogue\s*:/i, '').split(',')
    // The text is the last field, and may hold commas.
    const textIndex = format.indexOf('text')
    const values = [...fields.slice(0, textIndex), fields.slice(textIndex).join(',')]
    const start = vttTime(values[format.indexOf('start')] ?? '')
    const end = vttTime(values[format.indexOf('end')] ?? '')
    if (!start || !end) continue
    // Drawings (\p1) are shapes, not words.
    if (/\{[^}]*\\p[1-9]/.test(values[textIndex] ?? '')) continue
    const body = (values[textIndex] ?? '').replace(/\{[^}]*\}/g, '').replace(/\\N/gi, '\n').replace(/\\h/g, ' ').trim()
    if (body) cues.push({ start, end, body })
  }
  cues.sort((a, b) => (a.start < b.start ? -1 : a.start > b.start ? 1 : 0))
  return 'WEBVTT\n\n' + cues.map(cue => `${cue.start} --> ${cue.end}\n${cue.body.replace(/\n{2,}/g, '\n')}`).join('\n\n') + '\n'
}

/** SRT -> WebVTT: the same blocks, with a dot before the milliseconds. */
function srtToVtt (text) {
  const blocks = text.split(/\n{2,}/).map(block => block.trim()).filter(Boolean)
  const cues = []
  for (const block of blocks) {
    const lines = block.split('\n')
    const timing = lines.findIndex(line => line.includes('-->'))
    if (timing < 0) continue
    const [from, to] = lines[timing].split('-->')
    const start = vttTime(from)
    const end = vttTime((to ?? '').trim().split(/\s+/)[0] ?? '')
    const body = lines.slice(timing + 1).join('\n').trim()
    if (start && end && body) cues.push(`${start} --> ${end}\n${body}`)
  }
  return 'WEBVTT\n\n' + cues.join('\n\n') + '\n'
}

/**
 * A subtitle file (WebVTT, SRT, ASS / SSA) as WebVTT, which the browser shows. Null when it is none of those.
 * @param {string} text
 */
export function toWebVtt (text) {
  if (typeof text !== 'string') return null
  const clean = text.replace(/^\uFEFF/, '').replace(/\r\n?/g, '\n')
  if (/^WEBVTT/.test(clean)) return clean
  if (/^\s*\[script info\]/i.test(clean) || /^dialogue\s*:/im.test(clean)) return assToVtt(clean)
  if (/\d+:\d{1,2}:\d{1,2}[.,]\d{1,3}\s*-->/.test(clean)) return srtToVtt(clean)
  return null
}
