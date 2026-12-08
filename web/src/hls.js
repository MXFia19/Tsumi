// hls.js for the HLS links the website plays itself (PROTOCOL.md v2.8): the file the app pins
// (common/modules/streaming.js), from jsDelivr, run only when its SHA-384 matches (Subresource Integrity).
// electron/src/main/downloads/hlsjs.test.mjs checks the three copies of the URL and hash agree.
const HLS_JS_URL = 'https://cdn.jsdelivr.net/npm/hls.js@1.4.5/dist/hls.min.js'
const HLS_JS_INTEGRITY = 'sha384-GuEz/RD9TfqZhxw9UmeaUmXVz/VDbz+NxBf7oRFs1rrMHPPA429NgphPL6PvdviR'
const TIMEOUT_MS = 15_000

let loading = null

/** window.Hls, loaded once; null when it could not be loaded (blocked CDN, no connection). */
export function loadHls () {
  if (window.Hls) return Promise.resolve(window.Hls)
  if (!loading) {
    loading = new Promise(resolve => {
      const script = document.createElement('script')
      const done = value => {
        clearTimeout(timer)
        if (!value) loading = null
        resolve(value)
      }
      const timer = setTimeout(() => done(null), TIMEOUT_MS)
      script.src = HLS_JS_URL
      script.integrity = HLS_JS_INTEGRITY
      script.crossOrigin = 'anonymous'
      script.onload = () => done(window.Hls || null)
      script.onerror = () => done(null)
      document.head.appendChild(script)
    })
  }
  return loading
}
