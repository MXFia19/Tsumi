/* global PalmServiceBridge, TSUMI_WEBOS_SERVICE */
// Calls to the webOS bus (luna://) from the page: PalmServiceBridge, present in every webOS web app.

export const hasLuna = typeof PalmServiceBridge !== 'undefined'

/** Bridges of the open subscriptions: a bridge that is collected ends its call. */
const subscriptions = new Set()

/**
 * One luna call; `onAnswer` gets every answer (several for a subscription). Returns a function that ends it.
 * @param {string} uri luna://service/method
 * @param {object} params
 * @param {(answer: any) => void} [onAnswer]
 */
export function lunaCall (uri, params = {}, onAnswer = () => {}) {
  if (!hasLuna) throw new Error('No luna bus outside webOS')
  const bridge = new PalmServiceBridge()
  bridge.onservicecallback = raw => {
    let answer = {}
    try { answer = JSON.parse(raw) } catch {}
    onAnswer(answer)
  }
  if (params.subscribe) subscriptions.add(bridge)
  bridge.call(uri, JSON.stringify(params))
  return () => {
    subscriptions.delete(bridge)
    try { bridge.cancel() } catch {}
  }
}

/** First answer of a luna call (rejects on returnValue: false). */
export function lunaRequest (uri, params = {}) {
  return new Promise((resolve, reject) => {
    lunaCall(uri, params, answer => {
      if (answer.returnValue === false) reject(new Error(answer.errorText || `${uri} failed`))
      else resolve(answer)
    })
  })
}

let serviceBase = null
let starting = null

/**
 * "http://localhost:<port>/<token>" of the network service (service/service.js), which does on the TV what the Electron
 * main process does on PC (streamProxy.js: /fetch and /proxy), or null when it does not answer. The `start` call is a
 * subscription kept open while the app runs: webOS stops a service nobody is subscribed to.
 * Outside webOS (a browser, while developing), the address saved in localStorage "tsumi-webos-service", if any.
 * @returns {Promise<string | null>}
 */
export function networkService () {
  if (serviceBase) return Promise.resolve(serviceBase)
  if (!hasLuna) return Promise.resolve(localStorage.getItem('tsumi-webos-service') || null)
  if (!starting) {
    starting = new Promise(resolve => {
      let stop = () => {}
      const timer = setTimeout(() => {
        stop()
        resolve(null)
      }, 10000)
      try {
        stop = lunaCall(`luna://${TSUMI_WEBOS_SERVICE}/start`, { subscribe: true }, answer => {
          // A restarted service answers again with its new address.
          if (answer.returnValue !== false && answer.base) {
            serviceBase = answer.base
            clearTimeout(timer)
            resolve(serviceBase)
          }
        })
      } catch (error) {
        console.error('Network service unavailable', error)
        clearTimeout(timer)
        resolve(null)
      }
    }).finally(() => { starting = null })
  }
  return starting
}
