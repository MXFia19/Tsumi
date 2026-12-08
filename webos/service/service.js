/* global TSUMI_WEBOS_SERVICE */
// Network service of the webOS build: what the Electron main process does for the network on PC
// (electron/src/main/streamProxy.js), which a page cannot do (headers such as User-Agent, Referer or Cookie, answers
// without CORS headers). It serves on 127.0.0.1, behind a secret path segment, the routes the app uses:
// - POST /fetch: requests of the Sora / Seanime / Nuvio modules (fetchv2), made by moduleFetch of proxyUpstream.js, so
//   with the same network rules as on PC (no local address unless the module is local, redirects checked one by one).
//   Same answer as on PC: status, X-Final-Url, X-Redirected, X-Location, X-Set-Cookie, 502 + X-Proxy-Error on failure.
// - GET /proxy?url=&headers=: a stream with the headers its source needs, Range forwarded for seeking; an HLS playlist
//   is rewritten (cast/hls.js) so its variants, segments, keys and maps come back through it too.
// - GET /health.
// Unlike on PC, the answers carry CORS headers: the app page (file://) is another origin and reads them like any page.
// The app gets the address with the luna method `start`, a subscription kept open while it runs: webOS stops a
// service nobody is subscribed to. Built for Node 8.12 by webpack and Babel (webpack.config.cjs).
import './node8.js'
import http from 'node:http'
import crypto from 'node:crypto'
import zlib from 'node:zlib'
import Service from 'webos-service'
import { moduleFetch, decodersFor, byteLimit, tooLargeError, MAX_RESPONSE_BYTES, DEFAULT_USER_AGENT } from '../../electron/src/main/proxyUpstream.js'
import { isPlaylistStart, rewritePlaylist } from '../../electron/src/main/cast/hls.js'
import { sanitizeHeaders } from '../../electron/src/main/cast/proxy.js'

/** Largest playlist rewritten by /proxy, and largest /fetch request body (as on PC). */
const MAX_PLAYLIST_BYTES = 32 * 1024 * 1024
const MAX_REQUEST_BYTES = 10 * 1024 * 1024
/** Port tried first; another one is taken when it is in use. */
const PREFERRED_PORT = 47431

const token = crypto.randomBytes(24).toString('hex')
// Node 8 has no Brotli: the servers are asked for gzip or deflate only.
const hasBrotli = typeof zlib.createBrotliDecompress === 'function'
let port = null

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Expose-Headers': 'X-Final-Url, X-Redirected, X-Location, X-Set-Cookie, X-Proxy-Error, Content-Length, Content-Range, Accept-Ranges'
}

function address () {
  return port ? `http://localhost:${port}/${token}` : null
}

function proxyUrl (streamUrl, headers) {
  return `${address()}/proxy?url=${encodeURIComponent(streamUrl)}&headers=${encodeURIComponent(JSON.stringify(headers || {}))}`
}

function sendJson (res, status, data, extra = {}) {
  if (res.headersSent) return res.destroy()
  const body = Buffer.from(JSON.stringify(data), 'utf8')
  res.writeHead(status, { ...CORS, 'Content-Type': 'application/json', 'Content-Length': body.length, ...extra })
  res.end(body)
}

/** `streams[0]` → ... → the last one; `done(error)` once, when the last one finished or any of them failed. */
function pipeAll (streams, done = () => {}) {
  let settled = false
  const finish = error => {
    if (settled) return
    settled = true
    if (error) for (const stream of streams) stream.destroy?.()
    done(error)
  }
  for (let i = 0; i < streams.length - 1; i++) streams[i].pipe(streams[i + 1])
  for (const stream of streams) stream.on('error', finish)
  const last = streams[streams.length - 1]
  last.on('finish', () => finish())
  last.on('close', () => finish(last.writableFinished === false ? new Error('Closed') : undefined))
}

/** Decoded body of an upstream answer: the decoders piped one after the other (errors passed to the last one). */
function decoded (response, decoders) {
  let current = response
  for (const decoder of decoders) {
    const source = current
    source.on('error', error => decoder.destroy(error))
    current = source.pipe(decoder)
  }
  return current
}

/** At least `min` bytes of `stream` (fewer when it ends), then pauses it: `callback(error, head, ended)`. */
function readStart (stream, min, callback) {
  const chunks = []
  let length = 0
  let settled = false
  const finish = (error, ended) => {
    if (settled) return
    settled = true
    stream.removeListener('data', onData)
    stream.removeListener('end', onEnd)
    stream.removeListener('error', finish)
    stream.pause()
    callback(error, Buffer.concat(chunks), ended)
  }
  const onData = chunk => {
    chunks.push(chunk)
    length += chunk.length
    if (length >= min) finish(null, false)
  }
  const onEnd = () => finish(null, true)
  stream.on('data', onData)
  stream.on('end', onEnd)
  stream.on('error', finish)
  stream.resume()
}

/** The rest of `stream` after `head`, at most `max` bytes in all: `callback(error, buffer)`. */
function readRest (stream, head, ended, max, callback) {
  const chunks = [head]
  let length = head.length
  if (length > max) return callback(tooLargeError(max))
  if (ended) return callback(null, head)
  let settled = false
  const finish = (error, buffer) => {
    if (settled) return
    settled = true
    if (error) stream.destroy()
    callback(error, buffer)
  }
  stream.on('data', chunk => {
    length += chunk.length
    if (length > max) return finish(tooLargeError(max))
    chunks.push(chunk)
  })
  stream.on('end', () => finish(null, Buffer.concat(chunks)))
  stream.on('error', finish)
  stream.resume()
}

function readJsonBody (req, callback) {
  const chunks = []
  let length = 0
  let settled = false
  req.on('data', chunk => {
    length += chunk.length
    if (length > MAX_REQUEST_BYTES && !settled) {
      settled = true
      callback(new Error('Request too large'))
      req.destroy()
      return
    }
    chunks.push(chunk)
  })
  req.on('end', () => {
    if (settled) return
    settled = true
    try {
      callback(null, JSON.parse(Buffer.concat(chunks).toString('utf8') || 'null'))
    } catch {
      callback(new Error('Invalid JSON body'))
    }
  })
  req.on('error', error => {
    if (settled) return
    settled = true
    callback(error)
  })
}

/** Whether the app gave up on this answer (module timeout, player seek or stop) before it was sent. */
function trackClose (res) {
  const state = { closed: false, upstream: null }
  res.on('close', () => {
    if (res.writableFinished || res.finished) return
    state.closed = true
    state.upstream?.destroy()
  })
  return state
}

function handleFetch (req, res) {
  readJsonBody(req, (error, data) => {
    if (error) return sendJson(res, 400, { error: error.message })
    const { url, headers: reqHeaders, method, body: reqBody, redirect, allowLocal } = data || {}
    if (typeof url !== 'string' || !/^https?:\/\//i.test(url)) return sendJson(res, 400, { error: 'Missing or invalid url' })

    const state = trackClose(res)
    const fail = error => sendJson(res, 502, { error: error?.message || 'Request failed' }, { 'X-Proxy-Error': '1' })
    const redirectMode = redirect === 'manual' || redirect === 'error' ? redirect : 'follow'
    const headers = reqHeaders && typeof reqHeaders === 'object' ? reqHeaders : {}
    moduleFetch({
      url,
      method,
      headers: hasBrotli ? headers : { ...headers, 'Accept-Encoding': 'gzip, deflate' },
      body: reqBody == null ? null : typeof reqBody === 'string' ? reqBody : JSON.stringify(reqBody),
      redirect: redirectMode,
      allowLocal: allowLocal === true
    }).then(({ response, url: finalUrl, redirected }) => {
      state.upstream = response
      if (state.closed) return response.destroy()
      const declared = Number(response.headers['content-length'])
      if (Number.isFinite(declared) && declared > MAX_RESPONSE_BYTES) {
        response.destroy()
        return fail(tooLargeError())
      }
      let decoders
      try {
        decoders = decodersFor(response.headers['content-encoding'], { method: response.req?.method, status: response.statusCode })
      } catch (error) {
        response.destroy()
        return fail(error)
      }
      const answer = { ...CORS, 'Content-Type': response.headers['content-type'] || 'application/octet-stream', 'X-Final-Url': finalUrl }
      if (redirected) answer['X-Redirected'] = '1'
      if (redirectMode === 'manual' && response.headers.location) answer['X-Location'] = response.headers.location
      const setCookie = response.headers['set-cookie'] || []
      if (setCookie.length) answer['X-Set-Cookie'] = JSON.stringify(setCookie)
      res.writeHead(response.statusCode, answer)
      pipeAll([response, ...decoders, byteLimit(MAX_RESPONSE_BYTES), res])
    }, error => {
      if (!state.closed) fail(error)
    })
  })
}

function handleProxy (req, res, query) {
  const url = query.get('url')
  if (!url || !/^https?:\/\//i.test(url)) return sendJson(res, 400, { error: 'Missing or invalid url parameter' })
  let streamHeaders = {}
  try {
    const headers = query.get('headers')
    streamHeaders = headers ? sanitizeHeaders(JSON.parse(headers)) : {}
  } catch {
    return sendJson(res, 400, { error: 'Invalid headers parameter' })
  }
  // Plain bytes: a byte range of a compressed body would mean nothing to the player.
  const headers = { 'User-Agent': DEFAULT_USER_AGENT, ...streamHeaders, 'Accept-Encoding': 'identity' }
  if (req.headers.range) headers.Range = req.headers.range

  const state = trackClose(res)
  // As on PC, a stream may be on the local network (a media server): no address rule here.
  moduleFetch({ url, method: 'GET', headers, redirect: 'follow', allowLocal: true }).then(({ response, url: finalUrl }) => {
    state.upstream = response
    if (state.closed) return response.destroy()
    const status = response.statusCode
    if (status < 200 || status >= 300) {
      response.resume()
      return sendJson(res, status, { error: `Stream request failed: ${status}` })
    }
    let decoders = []
    try {
      decoders = decodersFor(response.headers['content-encoding'], { method: 'GET', status })
    } catch {}
    const source = decoders.length ? decoded(response, decoders) : response

    // A playlist is recognized by its first bytes (#EXTM3U), as on PC: not by its URL nor its content type.
    readStart(source, 32, (error, head, ended) => {
      if (error) return state.closed ? undefined : sendJson(res, 502, { error: error.message })
      if (isPlaylistStart(head)) {
        readRest(source, head, ended, MAX_PLAYLIST_BYTES, (error, buffer) => {
          if (error) return state.closed ? undefined : sendJson(res, 502, { error: error.message })
          const body = Buffer.from(rewritePlaylist(buffer.toString('utf8'), finalUrl, absolute => proxyUrl(absolute, streamHeaders)), 'utf8')
          res.writeHead(200, { ...CORS, 'Content-Type': 'application/vnd.apple.mpegurl', 'Content-Length': body.length, 'Cache-Control': 'no-cache, no-store, must-revalidate' })
          res.end(body)
        })
        return
      }
      const answer = { ...CORS, 'Content-Type': response.headers['content-type'] || 'application/octet-stream', 'Cache-Control': 'no-cache, no-store, must-revalidate' }
      if (!decoders.length) {
        if (response.headers['content-length']) answer['Content-Length'] = response.headers['content-length']
        // An encoding this Node cannot decode: passed on, the engine decodes it.
        if (response.headers['content-encoding']) answer['Content-Encoding'] = response.headers['content-encoding']
      }
      if (response.headers['content-range']) answer['Content-Range'] = response.headers['content-range']
      if (response.headers['accept-ranges']) answer['Accept-Ranges'] = response.headers['accept-ranges']
      res.writeHead(status, answer)
      if (req.method === 'HEAD') {
        response.destroy()
        return res.end()
      }
      if (head.length) res.write(head)
      if (ended) return res.end()
      pipeAll([source, res])
    })
  }, error => {
    if (!state.closed) sendJson(res, 502, { error: error?.message || 'Stream request failed' })
  })
}

const server = http.createServer((req, res) => {
  // Only requests addressed to this TV by its loopback name (DNS rebinding: a public name resolving to 127.0.0.1).
  const host = String(req.headers.host || '').toLowerCase()
  if (host !== `localhost:${port}` && host !== `127.0.0.1:${port}`) {
    res.writeHead(403)
    return res.end()
  }
  if (req.method === 'OPTIONS') {
    res.writeHead(204, {
      ...CORS,
      'Access-Control-Allow-Methods': 'GET, HEAD, POST, OPTIONS',
      'Access-Control-Allow-Headers': req.headers['access-control-request-headers'] || 'Content-Type, Range',
      'Access-Control-Allow-Private-Network': 'true',
      'Access-Control-Max-Age': '600'
    })
    return res.end()
  }
  let parsed
  try {
    parsed = new URL(req.url, `http://localhost:${port}`)
  } catch {
    return sendJson(res, 400, { error: 'Invalid request' })
  }
  const prefix = `/${token}/`
  if (!parsed.pathname.startsWith(prefix)) return sendJson(res, 404, { error: 'Not found' })
  const route = parsed.pathname.slice(prefix.length)
  if (route === 'fetch' && req.method === 'POST') return handleFetch(req, res)
  if (route === 'proxy' && (req.method === 'GET' || req.method === 'HEAD')) return handleProxy(req, res, parsed.searchParams)
  if (route === 'health') return sendJson(res, 200, { status: 'ok' })
  sendJson(res, 404, { error: 'Not found' })
})

const service = new Service(TSUMI_WEBOS_SERVICE)
/** `start` calls received before the server listens. */
const waiting = []

function answerStart (message) {
  message.respond({ returnValue: true, base: address(), subscribed: !!message.isSubscription })
}

server.once('listening', () => {
  port = server.address().port
  console.log(`[tsumi-service] listening on port ${port}`)
  while (waiting.length) answerStart(waiting.shift())
})

function listen (wanted) {
  server.once('error', error => {
    if (error?.code === 'EADDRINUSE' && wanted !== 0) return listen(0)
    console.error(`[tsumi-service] HTTP server error: ${error?.code || error?.message}`)
  })
  server.listen(wanted, '127.0.0.1')
}

service.register('start', message => {
  if (port) answerStart(message)
  else waiting.push(message)
})

service.register('health', message => {
  message.respond({ returnValue: true, listening: !!port })
})

process.on('uncaughtException', error => {
  console.error(`[tsumi-service] ${error?.stack || error}`)
})

listen(PREFERRED_PORT)
