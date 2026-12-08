// What Node 8.12 (webOS 5 and 6) lacks among what the shared proxy code uses (electron/src/main/proxyUpstream.js).
// Imported first by service.js. Nothing is replaced on a Node that has it (webOS 22 and newer run Node 12 or 16).
import http from 'node:http'
import https from 'node:https'
import url from 'node:url'

if (typeof global.URL === 'undefined') global.URL = url.URL
if (typeof global.URLSearchParams === 'undefined') global.URLSearchParams = url.URLSearchParams

if (!Object.fromEntries) {
  Object.fromEntries = entries => {
    const object = {}
    for (const [key, value] of entries) object[key] = value
    return object
  }
}

// http.request(url, options, callback) exists since Node 10.9; before, (options, callback) only.
const [major, minor] = process.versions.node.split('.').map(Number)
if (major < 10 || (major === 10 && minor < 9)) {
  for (const client of [http, https]) {
    const request = client.request
    client.request = function (input, options, callback) {
      if (typeof input !== 'string' && !(input instanceof url.URL)) return request.apply(client, arguments)
      if (typeof options === 'function') {
        callback = options
        options = {}
      }
      const target = typeof input === 'string' ? new url.URL(input) : input
      const fromUrl = {
        protocol: target.protocol,
        hostname: target.hostname.replace(/^\[(.*)\]$/, '$1'),
        path: `${target.pathname}${target.search}`
      }
      if (target.port) fromUrl.port = target.port
      if (target.username) fromUrl.auth = `${decodeURIComponent(target.username)}:${decodeURIComponent(target.password)}`
      return request.call(client, Object.assign(fromUrl, options || {}), callback)
    }
  }
}
