// What the TV engines lack and the app uses (webOS 6: Chromium 79, webOS 22: 87, webOS 23: 94, webOS 24: 108).
// Loaded before everything else (webpack.config.cjs). The recent syntax (?., ??, ??=, class fields...) is rewritten at
// build time by Babel; these are the functions. Nothing is replaced when the engine has it.

function add (target, name, value) {
  if (target && !(name in target)) Object.defineProperty(target, name, { value, writable: true, configurable: true })
}

// Chromium 93
add(Object, 'hasOwn', (object, key) => Object.prototype.hasOwnProperty.call(Object(object), key))

// Chromium 92
function at (index) {
  let n = Math.trunc(index) || 0
  if (n < 0) n += this.length
  return n < 0 || n >= this.length ? undefined : this[n]
}
add(Array.prototype, 'at', at)
add(String.prototype, 'at', at)
add(Object.getPrototypeOf(Int8Array.prototype), 'at', at)

// Chromium 85
add(String.prototype, 'replaceAll', function (search, replacement) {
  if (search instanceof RegExp) {
    if (!search.global) throw new TypeError('replaceAll must be called with a global RegExp')
    return this.replace(search, replacement)
  }
  return this.split(String(search)).join(typeof replacement === 'function' ? replacement(String(search)) : String(replacement))
})

// Chromium 85
add(Promise, 'any', function (promises) {
  return new Promise((resolve, reject) => {
    const list = Array.from(promises)
    const errors = []
    let pending = list.length
    if (!pending) return reject(new Error('All promises were rejected'))
    list.forEach((promise, i) => Promise.resolve(promise).then(resolve, error => {
      errors[i] = error
      if (--pending === 0) reject(Object.assign(new Error('All promises were rejected'), { errors }))
    }))
  })
})

// Chromium 103
if (typeof AbortSignal !== 'undefined') {
  add(AbortSignal, 'timeout', ms => {
    const controller = new AbortController()
    setTimeout(() => {
      let reason
      try { reason = new DOMException('The operation timed out.', 'TimeoutError') } catch { reason = new Error('The operation timed out.') }
      controller.abort(reason)
    }, ms)
    return controller.signal
  })
}

// Chromium 105: the D-pad navigation (click.js) and the modals (modalstack.js) skip hidden elements with it.
if (typeof Element !== 'undefined') {
  add(Element.prototype, 'checkVisibility', function checkVisibility (options = {}) {
    // No box: display: none on it or an ancestor, or not in the document.
    if (!this.isConnected || !this.getClientRects().length) return false
    if ((options.visibilityProperty || options.checkVisibilityCSS) && getComputedStyle(this).visibility !== 'visible') return false
    if (options.opacityProperty || options.checkOpacity) {
      for (let element = this; element; element = element.parentElement) {
        if (getComputedStyle(element).opacity === '0') return false
      }
    }
    return true
  })
}

// Chromium 98: the app clones plain data (settings, lists, query results).
add(globalThis, 'structuredClone', function structuredClone (value) {
  const seen = new Map()
  const clone = input => {
    if (input === null || typeof input !== 'object') {
      if (typeof input === 'function' || typeof input === 'symbol') throw new DOMException('Value could not be cloned', 'DataCloneError')
      return input
    }
    if (seen.has(input)) return seen.get(input)
    let output
    if (input instanceof Date) output = new Date(input.getTime())
    else if (input instanceof RegExp) output = new RegExp(input.source, input.flags)
    else if (input instanceof ArrayBuffer) output = input.slice(0)
    else if (ArrayBuffer.isView(input)) output = new input.constructor(input.buffer.slice(0), input.byteOffset, input.length ?? input.byteLength)
    else if (input instanceof Blob) output = input
    else if (input instanceof Map) {
      output = new Map()
      seen.set(input, output)
      input.forEach((v, k) => output.set(clone(k), clone(v)))
      return output
    } else if (input instanceof Set) {
      output = new Set()
      seen.set(input, output)
      input.forEach(v => output.add(clone(v)))
      return output
    } else if (Array.isArray(input)) {
      output = new Array(input.length)
      seen.set(input, output)
      for (let i = 0; i < input.length; i++) output[i] = clone(input[i])
      return output
    } else if (input instanceof Error) {
      output = new input.constructor(input.message)
      if (input.stack) output.stack = input.stack
    } else {
      output = {}
      seen.set(input, output)
      for (const key of Object.keys(input)) output[key] = clone(input[key])
      return output
    }
    seen.set(input, output)
    return output
  }
  return clone(value)
})
