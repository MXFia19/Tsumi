/*
 * Runtime of the Seanime and Nuvio providers, shared by the desktop app (common/modules/providers/seanime.js,
 * nuvio.js: Web Worker sandbox of common/modules/sandbox) and the iOS app (Extensions/ProviderExtensions.swift:
 * JavaScriptCore, SoraRuntime). Same file on both, loaded as a plain script.
 *
 * One call = one fresh sandbox, evaluated as: runtime/cryptojs.js, this file, then the provider code wrapped in
 * `function __tsumiProviderCode () { <code> }`, and finally `return await __tsumiSeanimeCall(...)` or
 * `__tsumiNuvioCall(...)`. The entry function installs the globals the provider expects (fetch, CryptoJS, LoadDoc,
 * require, module...) and only then runs the provider code, so its own top-level declarations stay in their own
 * function scope and can shadow anything without a clash.
 *
 * The sandbox prelude of each platform gives fetchv2 (requests through the app, every header allowed), DOMParser,
 * TextEncoder / TextDecoder, atob / btoa, URL, setTimeout and crypto.getRandomValues. Names declared here start with
 * __tsumi.
 */

var __tsumiGlobal = typeof globalThis !== 'undefined' ? globalThis : this
var __tsumiFetchv2 = __tsumiGlobal.fetchv2

/* ---------- bytes ---------- */

function __tsumiUtf8Bytes (text) {
  return new TextEncoder().encode(String(text))
}

function __tsumiUtf8Text (bytes) {
  return new TextDecoder().decode(bytes)
}

function __tsumiIsWordArray (value) {
  return !!value && typeof value === 'object' && Array.isArray(value.words) && typeof value.sigBytes === 'number'
}

function __tsumiWordsToBytes (wordArray) {
  var out = new Uint8Array(Math.max(0, wordArray.sigBytes))
  for (var i = 0; i < out.length; i++) out[i] = (wordArray.words[i >>> 2] >>> (24 - (i % 4) * 8)) & 0xff
  return out
}

function __tsumiBytesToWords (bytes) {
  var words = []
  for (var i = 0; i < bytes.length; i++) words[i >>> 2] |= bytes[i] << (24 - (i % 4) * 8)
  return __tsumiCryptoJS.lib.WordArray.create(words, bytes.length)
}

/** Uint8Array of bytes, typed arrays, ArrayBuffer, number arrays and crypto-js WordArrays; null otherwise. */
function __tsumiToBytes (value) {
  if (value instanceof Uint8Array) return value
  if (value instanceof ArrayBuffer) return new Uint8Array(value)
  if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength)
  if (Array.isArray(value)) return Uint8Array.from(value)
  if (__tsumiIsWordArray(value)) return __tsumiWordsToBytes(value)
  return null
}

function __tsumiConcatBytes (list) {
  var total = 0
  for (var i = 0; i < list.length; i++) total += list[i].length
  var out = new Uint8Array(total)
  var offset = 0
  for (var j = 0; j < list.length; j++) {
    out.set(list[j], offset)
    offset += list[j].length
  }
  return out
}

function __tsumiBinaryString (bytes) {
  var out = ''
  for (var i = 0; i < bytes.length; i += 0x8000) out += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000))
  return out
}

function __tsumiFromBinaryString (text) {
  var out = new Uint8Array(text.length)
  for (var i = 0; i < text.length; i++) out[i] = text.charCodeAt(i) & 0xff
  return out
}

/** JSON values only (what crosses back to the app), undefined -> null. */
function __tsumiPlain (value) {
  if (value === undefined) return null
  var json = JSON.stringify(value)
  return json === undefined ? null : JSON.parse(json)
}

function __tsumiMessage (error) {
  if (error === undefined || error === null) return 'Unknown error'
  if (typeof error === 'string') return error
  if (error.message) return String(error.message)
  try { return String(error) } catch (e) { return 'Unknown error' }
}

/* ---------- Buffer (Node's, the parts providers use) ---------- */

var __tsumiBuffer = (function () {
  function normalize (encoding) {
    var name = String(encoding || 'utf8').toLowerCase().replace('-', '')
    if (name === 'binary' || name === 'ascii') return 'latin1'
    if (name === 'ucs2') return 'utf16le'
    return name
  }
  class Buffer extends Uint8Array {
    static from (value, encoding, length) {
      if (typeof value === 'string') {
        var name = normalize(encoding)
        if (name === 'base64' || name === 'base64url') {
          var clean = value.replace(/[^A-Za-z0-9+/\-_]/g, '').replace(/-/g, '+').replace(/_/g, '/')
          while (clean.length % 4) clean += '='
          return Buffer.fromBytes(__tsumiFromBinaryString(atob(clean)))
        }
        if (name === 'hex') {
          var bytes = new Uint8Array(Math.floor(value.length / 2))
          for (var i = 0; i < bytes.length; i++) bytes[i] = parseInt(value.substr(i * 2, 2), 16)
          return Buffer.fromBytes(bytes)
        }
        if (name === 'latin1') return Buffer.fromBytes(__tsumiFromBinaryString(value))
        if (name === 'utf16le') {
          var out = new Uint8Array(value.length * 2)
          for (var j = 0; j < value.length; j++) {
            out[j * 2] = value.charCodeAt(j) & 0xff
            out[j * 2 + 1] = value.charCodeAt(j) >>> 8
          }
          return Buffer.fromBytes(out)
        }
        return Buffer.fromBytes(__tsumiUtf8Bytes(value))
      }
      if (value instanceof ArrayBuffer) return Buffer.fromBytes(new Uint8Array(value, encoding || 0, length))
      if (value && typeof value === 'object' && value.type === 'Buffer' && Array.isArray(value.data)) return Buffer.fromBytes(Uint8Array.from(value.data))
      var copy = __tsumiToBytes(value)
      if (copy) return Buffer.fromBytes(copy)
      if (value && typeof value.length === 'number') return Buffer.fromBytes(Uint8Array.from(value))
      throw new TypeError('The first argument must be a string, Buffer, ArrayBuffer or Array')
    }

    static fromBytes (bytes) {
      var buffer = new Buffer(bytes.length)
      buffer.set(bytes)
      return buffer
    }

    static alloc (size, fill) {
      var buffer = new Buffer(size)
      if (fill !== undefined) buffer.fill(typeof fill === 'string' ? fill.charCodeAt(0) : fill)
      return buffer
    }

    static allocUnsafe (size) { return new Buffer(size) }
    static isBuffer (value) { return value instanceof Buffer }
    static isEncoding (encoding) { return ['utf8', 'base64', 'base64url', 'hex', 'latin1', 'utf16le'].indexOf(normalize(encoding)) !== -1 }
    static byteLength (value, encoding) { return typeof value === 'string' ? Buffer.from(value, encoding).length : (__tsumiToBytes(value) || []).length }
    static concat (list, total) {
      var joined = __tsumiConcatBytes(list.map(function (item) { return __tsumiToBytes(item) || new Uint8Array(0) }))
      return Buffer.fromBytes(total === undefined ? joined : joined.subarray(0, total))
    }

    toString (encoding, start, end) {
      var bytes = this.subarray(start || 0, end === undefined ? this.length : end)
      var name = normalize(encoding)
      if (name === 'base64') return btoa(__tsumiBinaryString(bytes))
      if (name === 'base64url') return btoa(__tsumiBinaryString(bytes)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
      if (name === 'hex') return Array.prototype.map.call(bytes, function (byte) { return (byte < 16 ? '0' : '') + byte.toString(16) }).join('')
      if (name === 'latin1') return __tsumiBinaryString(bytes)
      if (name === 'utf16le') {
        var text = ''
        for (var i = 0; i + 1 < bytes.length; i += 2) text += String.fromCharCode(bytes[i] | (bytes[i + 1] << 8))
        return text
      }
      return __tsumiUtf8Text(bytes)
    }

    toJSON () { return { type: 'Buffer', data: Array.prototype.slice.call(this) } }
    equals (other) {
      var bytes = __tsumiToBytes(other)
      if (!bytes || bytes.length !== this.length) return false
      for (var i = 0; i < bytes.length; i++) if (bytes[i] !== this[i]) return false
      return true
    }

    write (text, offset, length, encoding) {
      var bytes = Buffer.from(String(text), typeof offset === 'string' ? offset : encoding)
      var at = typeof offset === 'number' ? offset : 0
      var count = Math.min(bytes.length, this.length - at, typeof length === 'number' ? length : Infinity)
      this.set(bytes.subarray(0, count), at)
      return count
    }

    readUInt8 (offset) { return this[offset || 0] }
    readUInt16BE (offset) { offset = offset || 0; return (this[offset] << 8) | this[offset + 1] }
    readUInt32BE (offset) { offset = offset || 0; return ((this[offset] << 24) >>> 0) + ((this[offset + 1] << 16) | (this[offset + 2] << 8) | this[offset + 3]) }
  }
  return Buffer
})()

/* ---------- HTML: one selection engine, two APIs (Seanime's goquery LoadDoc, cheerio for Nuvio) ---------- */

function __tsumiParseHtml (html) {
  return new DOMParser().parseFromString(html === undefined || html === null ? '' : String(html), 'text/html')
}

function __tsumiUnique (nodes) {
  var seen = new Set()
  var out = []
  for (var i = 0; i < nodes.length; i++) {
    var node = nodes[i]
    if (node === undefined || node === null || seen.has(node)) continue
    seen.add(node)
    out.push(node)
  }
  return out
}

function __tsumiIsElement (node) {
  return !!node && typeof node === 'object' && node.nodeType === 1
}

function __tsumiFindIn (nodes, selector) {
  var text = String(selector).trim()
  if (!text) return []
  // cheerio and goquery accept a leading combinator ("> li"): relative to each node.
  if (/^[>+~]/.test(text)) text = ':scope ' + text
  var out = []
  for (var i = 0; i < nodes.length; i++) {
    var node = nodes[i]
    if (!node || typeof node.querySelectorAll !== 'function') continue
    var found = node.querySelectorAll(text)
    for (var j = 0; j < found.length; j++) out.push(found[j])
  }
  return __tsumiUnique(out)
}

function __tsumiMatches (node, selector) {
  if (!__tsumiIsElement(node) || typeof node.matches !== 'function') return false
  try { return node.matches(String(selector)) } catch (e) { return false }
}

function __tsumiElementChildren (node) {
  var out = []
  var children = node && node.childNodes ? node.childNodes : []
  for (var i = 0; i < children.length; i++) if (__tsumiIsElement(children[i])) out.push(children[i])
  return out
}

function __tsumiSiblings (node, direction, all) {
  var out = []
  var current = node
  while (current) {
    current = direction > 0 ? current.nextElementSibling : current.previousElementSibling
    if (!current) break
    out.push(current)
    if (!all) break
  }
  return out
}

function __tsumiAncestors (node) {
  var out = []
  var current = node && node.parentNode
  while (current && current.nodeType === 1) {
    out.push(current)
    current = current.parentNode
  }
  return out
}

function __tsumiText (node) {
  if (!node) return ''
  if (node.nodeType === 9) return node.documentElement ? String(node.documentElement.textContent || '') : ''
  return String(node.textContent || '')
}

function __tsumiInnerHtml (node) {
  if (!node) return null
  if (node.nodeType === 9) return node.documentElement ? String(node.documentElement.outerHTML || '') : ''
  return String(node.innerHTML || '')
}

function __tsumiOuterHtml (node) {
  if (!node) return ''
  if (node.nodeType === 9) return node.documentElement ? String(node.documentElement.outerHTML || '') : ''
  if (node.nodeType === 1) return String(node.outerHTML || '')
  return String(node.textContent || '')
}

function __tsumiAttributes (node) {
  var out = {}
  var list = node && node.attributes ? node.attributes : []
  for (var i = 0; i < list.length; i++) out[list[i].name] = list[i].value
  return out
}

function __tsumiData (node, name) {
  var attributes = __tsumiAttributes(node)
  var data = {}
  Object.keys(attributes).forEach(function (key) {
    if (key.indexOf('data-') !== 0) return
    var camel = key.slice(5).replace(/-([a-z])/g, function (all, letter) { return letter.toUpperCase() })
    data[camel] = attributes[key]
  })
  if (name === undefined) return data
  var wanted = String(name).replace(/-([a-z])/g, function (all, letter) { return letter.toUpperCase() })
  return data[wanted]
}

/** Shared traversal: subclasses wrap the resulting node lists in their own selection type. */
class __TsumiSelection {
  constructor (nodes, previous) {
    this._nodes = nodes
    this._previous = previous || null
  }

  _wrap (nodes) { return new this.constructor(__tsumiUnique(nodes), this) }
  _filterBy (nodes, selector) { return selector === undefined || selector === null ? nodes : nodes.filter(function (node) { return __tsumiMatches(node, selector) }) }
  find (selector) {
    if (selector instanceof __TsumiSelection) {
      var self = this
      return this._wrap(selector._nodes.filter(function (node) { return self._nodes.some(function (root) { return root !== node && root.contains && root.contains(node) }) }))
    }
    return this._wrap(__tsumiFindIn(this._nodes, selector))
  }

  children (selector) { return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(__tsumiElementChildren)), selector)) }
  contents () { return this._wrap([].concat.apply([], this._nodes.map(function (node) { return Array.prototype.slice.call(node.childNodes || []) }))) }
  parent (selector) { return this._wrap(this._filterBy(this._nodes.map(function (node) { return node.parentNode }).filter(__tsumiIsElement), selector)) }
  parents (selector) { return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(__tsumiAncestors)), selector)) }
  parentsUntil (selector, filter) {
    return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) {
      var out = []
      var list = __tsumiAncestors(node)
      for (var i = 0; i < list.length && !(selector && __tsumiMatches(list[i], selector)); i++) out.push(list[i])
      return out
    })), filter))
  }

  closest (selector) {
    return this._wrap(this._nodes.map(function (node) {
      if (selector === undefined) return node
      for (var current = node; current && current.nodeType === 1; current = current.parentNode) if (__tsumiMatches(current, selector)) return current
      return null
    }))
  }

  next (selector) { return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) { return __tsumiSiblings(node, 1, false) })), selector)) }
  nextAll (selector) { return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) { return __tsumiSiblings(node, 1, true) })), selector)) }
  prev (selector) { return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) { return __tsumiSiblings(node, -1, false) })), selector)) }
  prevAll (selector) { return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) { return __tsumiSiblings(node, -1, true) })), selector)) }
  nextUntil (selector, filter) { return this._until(1, selector, filter) }
  prevUntil (selector, filter) { return this._until(-1, selector, filter) }
  _until (direction, selector, filter) {
    return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) {
      var out = []
      var list = __tsumiSiblings(node, direction, true)
      for (var i = 0; i < list.length && !(selector && __tsumiMatches(list[i], selector)); i++) out.push(list[i])
      return out
    })), filter))
  }

  siblings (selector) {
    return this._wrap(this._filterBy([].concat.apply([], this._nodes.map(function (node) {
      return __tsumiElementChildren(node.parentNode).filter(function (child) { return child !== node })
    })), selector))
  }

  first () { return this._wrap(this._nodes.slice(0, 1)) }
  last () { return this._wrap(this._nodes.slice(-1)) }
  eq (index) {
    var i = Number(index) || 0
    if (i < 0) i += this._nodes.length
    return this._wrap(i >= 0 && i < this._nodes.length ? [this._nodes[i]] : [])
  }

  has (selector) { return this._wrap(this._nodes.filter(function (node) { return __tsumiFindIn([node], selector).length > 0 })) }
  end () { return this._previous || this._wrap([]) }
  text () { return this._nodes.map(__tsumiText).join('') }
  html () { return this._nodes.length ? __tsumiInnerHtml(this._nodes[0]) : null }
  attr (name) {
    var node = this._nodes[0]
    if (!__tsumiIsElement(node)) return undefined
    if (name === undefined) return __tsumiAttributes(node)
    var value = node.getAttribute(String(name))
    return value === null || value === undefined ? undefined : value
  }

  attrs () { return __tsumiAttributes(this._nodes[0]) }
  data (name) { return this._nodes.length ? __tsumiData(this._nodes[0], name) : undefined }
  hasClass (name) { return this._nodes.some(function (node) { return __tsumiIsElement(node) && (' ' + (node.getAttribute('class') || '') + ' ').replace(/\s+/g, ' ').indexOf(' ' + name + ' ') !== -1 }) }
  val () {
    var node = this._nodes[0]
    if (!__tsumiIsElement(node)) return undefined
    if (String(node.tagName).toLowerCase() === 'textarea') return __tsumiText(node)
    var value = node.getAttribute('value')
    return value === null ? undefined : value
  }

  outerHtml () { return this._nodes.length ? __tsumiOuterHtml(this._nodes[0]) : '' }
  toArray () { return this._nodes.slice() }
}

/** Seanime's LoadDoc / Doc selection (goquery): length() is a function, callbacks get wrapped selections. */
class __TsumiDocSelection extends __TsumiSelection {
  length () { return this._nodes.length }
  size () { return this._nodes.length }
  each (callback) {
    for (var i = 0; i < this._nodes.length; i++) callback(i, this._wrap([this._nodes[i]]))
    return undefined
  }

  map (callback) {
    var out = []
    for (var i = 0; i < this._nodes.length; i++) out.push(callback(i, this._wrap([this._nodes[i]])))
    return out
  }

  _test (test) {
    var self = this
    if (typeof test === 'function') return function (node, i) { return test(i, self._wrap([node])) === true }
    return function (node) { return __tsumiMatches(node, test) }
  }

  filter (test) { return this._wrap(this._nodes.filter(this._test(test))) }
  not (test) { var keep = this._test(test); return this._wrap(this._nodes.filter(function (node, i) { return !keep(node, i) })) }
  is (test) { return this._nodes.some(this._test(test)) }
  contentsFiltered (selector) { return this._wrap(this.contents()._nodes.filter(function (node) { return __tsumiMatches(node, selector) })) }
}

function __tsumiDoc (html) {
  var doc = __tsumiParseHtml(html)
  return new __TsumiDocSelection([doc], null)
}

function __tsumiLoadDoc (html) {
  var root = __tsumiDoc(html)
  return function $ (selector) {
    if (typeof selector !== 'string') throw new Error('LoadDoc: the selector must be a string')
    return root.find(selector)
  }
}

/** cheerio selection: array-like, length property, callbacks get the element (this = element). */
class __TsumiCheerioSelection extends __TsumiSelection {
  constructor (nodes, previous) {
    super(nodes, previous)
    for (var i = 0; i < nodes.length; i++) this[i] = nodes[i]
  }

  get length () { return this._nodes.length }
  get (index) {
    if (index === undefined) return this._nodes.slice()
    var i = Number(index)
    return this._nodes[i < 0 ? i + this._nodes.length : i]
  }

  index (target) {
    if (target === undefined) {
      var node = this._nodes[0]
      return node && node.parentNode ? __tsumiElementChildren(node.parentNode).indexOf(node) : -1
    }
    var wanted = target instanceof __TsumiSelection ? target._nodes[0] : target
    return this._nodes.indexOf(wanted)
  }

  each (callback) {
    for (var i = 0; i < this._nodes.length; i++) if (callback.call(this._nodes[i], i, this._nodes[i]) === false) break
    return this
  }

  map (callback) {
    var out = []
    for (var i = 0; i < this._nodes.length; i++) {
      var value = callback.call(this._nodes[i], i, this._nodes[i])
      if (value === null || value === undefined) continue
      if (Array.isArray(value)) out.push.apply(out, value)
      else out.push(value)
    }
    return new __TsumiCheerioSelection(out, this)
  }

  _test (test) {
    if (typeof test === 'function') return function (node, i) { return !!test.call(node, i, node) }
    if (test instanceof __TsumiSelection) return function (node) { return test._nodes.indexOf(node) !== -1 }
    if (test && typeof test === 'object') return function (node) { return node === test }
    return function (node) { return __tsumiMatches(node, test) }
  }

  filter (test) { return this._wrap(this._nodes.filter(this._test(test))) }
  not (test) { var keep = this._test(test); return this._wrap(this._nodes.filter(function (node, i) { return !keep(node, i) })) }
  is (test) { return this._nodes.some(this._test(test)) }
  slice (start, end) { return this._wrap(this._nodes.slice(start, end)) }
  add (other) { return this._wrap(this._nodes.concat(other instanceof __TsumiSelection ? other._nodes : [other])) }
  // Changes are rare in scrapers: kept as no-ops that return the selection so chains keep working.
  remove () {
    this._nodes.forEach(function (node) { if (node && node.parentNode && typeof node.parentNode.removeChild === 'function') node.parentNode.removeChild(node) })
    return this
  }

  addClass () { return this }
  removeClass () { return this }
  css () { return undefined }
}
__TsumiCheerioSelection.prototype[Symbol.iterator] = function () { return this._nodes[Symbol.iterator]() }

var __tsumiCheerio = (function () {
  function makeRoot (doc) {
    function $ (selector, context) {
      if (selector === undefined || selector === null || selector === '') return new __TsumiCheerioSelection([], null)
      if (selector instanceof __TsumiSelection) return new __TsumiCheerioSelection(selector._nodes.slice(), null)
      if (typeof selector === 'object') return new __TsumiCheerioSelection(Array.isArray(selector) ? selector.slice() : [selector], null)
      var text = String(selector)
      if (/^\s*</.test(text)) {
        var fragment = __tsumiParseHtml(text)
        var body = fragment.body || fragment.documentElement
        return new __TsumiCheerioSelection(__tsumiElementChildren(body), null)
      }
      if (context !== undefined && context !== null) return $(context).find(text)
      return new __TsumiCheerioSelection(__tsumiFindIn([doc], text), null)
    }
    $.root = function () { return new __TsumiCheerioSelection([doc], null) }
    $.html = function (target) {
      if (target === undefined) return __tsumiOuterHtml(doc)
      var nodes = target instanceof __TsumiSelection ? target._nodes : [target]
      return nodes.map(__tsumiOuterHtml).join('')
    }
    $.text = function (target) {
      if (target === undefined) return __tsumiText(doc)
      var nodes = target instanceof __TsumiSelection ? target._nodes : [target]
      return nodes.map(__tsumiText).join('')
    }
    $.load = load
    $.contains = function (container, contained) { return container !== contained && !!container.contains && container.contains(contained) }
    return $
  }
  function load (content) {
    if (content instanceof __TsumiSelection) content = content._nodes.map(__tsumiOuterHtml).join('')
    return makeRoot(__tsumiParseHtml(content))
  }
  var cheerio = { load: load, html: function (target) { return makeRoot(__tsumiParseHtml('')).html(target) } }
  cheerio.default = cheerio
  return cheerio
})()

/* ---------- Seanime: CryptoJS (its own Go implementation: AES-CBC and encoders only) ---------- */

var __tsumiSeanimeCrypto = (function () {
  var C = __tsumiCryptoJS
  function encoder (enc) {
    return {
      parse: function (text) { return __tsumiWordsToBytes(enc.parse(String(text))) },
      stringify: function (value) {
        var bytes = __tsumiToBytes(value)
        return bytes ? enc.stringify(__tsumiBytesToWords(bytes)) : ''
      }
    }
  }
  var encoders = {
    Utf8: encoder(C.enc.Utf8),
    Base64: encoder(C.enc.Base64),
    Hex: encoder(C.enc.Hex),
    Latin1: encoder(C.enc.Latin1),
    Utf16: encoder(C.enc.Utf16),
    Utf16LE: encoder(C.enc.Utf16LE)
  }
  function inputBytes (value, what) {
    var bytes = typeof value === 'string' ? __tsumiUtf8Bytes(value) : __tsumiToBytes(value)
    if (!bytes) throw new Error('CryptoJS: invalid ' + what)
    return bytes
  }
  // 16, 24 or 32 bytes are used as they are, any other key is hashed to 32 bytes with SHA-256.
  function keyBytes (key) {
    var bytes = inputBytes(key, 'key')
    if (bytes.length === 16 || bytes.length === 24 || bytes.length === 32) return bytes
    return __tsumiWordsToBytes(C.SHA256(__tsumiBytesToWords(bytes)))
  }
  function result (bytes, iv) {
    var out = new Uint8Array(bytes)
    Object.defineProperty(out, 'toString', { value: function (enc) { return (enc && typeof enc.stringify === 'function' ? enc : encoders.Base64).stringify(out) } })
    if (iv) out.iv = iv
    return out
  }
  function cbc (decrypt, data, key, iv) {
    var options = { iv: __tsumiBytesToWords(iv), mode: C.mode.CBC, padding: C.pad.Pkcs7 }
    if (!decrypt) return __tsumiWordsToBytes(C.AES.encrypt(__tsumiBytesToWords(data), __tsumiBytesToWords(key), options).ciphertext)
    var params = C.lib.CipherParams.create({ ciphertext: __tsumiBytesToWords(data) })
    return __tsumiWordsToBytes(C.AES.decrypt(params, __tsumiBytesToWords(key), options))
  }
  var salted = [0x53, 0x61, 0x6c, 0x74, 0x65, 0x64, 0x5f, 0x5f] // "Salted__"
  return {
    AES: {
      // Without an iv: a random one, put in front of the ciphertext.
      encrypt: function (message, key, cfg) {
        var data = inputBytes(message, 'message')
        var given = cfg && cfg.iv ? __tsumiToBytes(cfg.iv) : null
        if (cfg && cfg.iv && (!given || given.length !== 16)) throw new Error('CryptoJS: the iv must be 16 bytes')
        var iv = given || crypto.getRandomValues(new Uint8Array(16))
        var ciphertext = cbc(false, data, keyBytes(key), iv)
        return result(given ? ciphertext : __tsumiConcatBytes([iv, ciphertext]), iv)
      },
      // The iv of cfg, else an OpenSSL "Salted__" header (key from the password), else the first 16 bytes.
      decrypt: function (input, key, cfg) {
        var raw = typeof input === 'string' ? __tsumiWordsToBytes(C.enc.Base64.parse(input)) : __tsumiToBytes(input && input.ciphertext ? input.ciphertext : input)
        if (!raw) throw new Error('CryptoJS: invalid ciphertext')
        if (cfg && cfg.iv) {
          var iv = __tsumiToBytes(cfg.iv)
          return result(cbc(true, raw, keyBytes(key), iv), iv)
        }
        if (raw.length >= 16 && salted.every(function (byte, i) { return raw[i] === byte })) {
          var password = typeof key === 'string' ? C.enc.Utf8.parse(key) : __tsumiBytesToWords(inputBytes(key, 'key'))
          var derived = C.kdf.OpenSSL.execute(password, 256 / 32, 128 / 32, __tsumiBytesToWords(raw.subarray(8, 16)))
          var derivedIv = __tsumiWordsToBytes(derived.iv)
          var params = C.lib.CipherParams.create({ ciphertext: __tsumiBytesToWords(raw.subarray(16)) })
          var plain = C.AES.decrypt(params, derived.key, { iv: derived.iv, mode: C.mode.CBC, padding: C.pad.Pkcs7 })
          return result(__tsumiWordsToBytes(plain), derivedIv)
        }
        if (raw.length < 16) throw new Error('CryptoJS: ciphertext too short')
        var prefix = raw.subarray(0, 16)
        return result(cbc(true, raw.subarray(16), keyBytes(key), prefix), prefix)
      }
    },
    enc: encoders
  }
})()

/* ---------- Seanime: fetch (synchronous text() / json(), Go-style headers) ---------- */

function __tsumiCanonicalHeader (name) {
  return String(name).split('-').map(function (part) { return part.charAt(0).toUpperCase() + part.slice(1).toLowerCase() }).join('-')
}

function __tsumiSetCookies (value) {
  var cookies = {}
  if (!value) return cookies
  String(value).split(/,(?=\s*[^;,=\s]+=)/).forEach(function (cookie) {
    var pair = cookie.split(';')[0]
    var index = pair.indexOf('=')
    if (index > 0) cookies[pair.slice(0, index).trim()] = pair.slice(index + 1).trim()
  })
  return cookies
}

function __tsumiPlainHeaders (headers) {
  var out = {}
  if (!headers || typeof headers !== 'object') return out
  if (Array.isArray(headers)) {
    headers.forEach(function (pair) { if (pair && pair.length >= 2 && pair[1] !== undefined && pair[1] !== null) out[String(pair[0])] = String(pair[1]) })
    return out
  }
  if (typeof headers.forEach === 'function' && typeof headers.get === 'function') {
    headers.forEach(function (value, key) { out[String(key)] = String(value) })
    return out
  }
  Object.keys(headers).forEach(function (key) {
    var value = headers[key]
    if (value !== undefined && value !== null && typeof value !== 'function') out[key] = String(value)
  })
  return out
}

function __tsumiHasHeader (headers, name) {
  return Object.keys(headers).some(function (key) { return key.toLowerCase() === name })
}

/** Body for fetchv2: plain objects become JSON (with its content type), the rest goes as it is. */
function __tsumiRequestBody (body, headers) {
  if (body === undefined || body === null) return null
  if (typeof body === 'string' || body instanceof ArrayBuffer || ArrayBuffer.isView(body)) return body
  if (typeof URLSearchParams !== 'undefined' && body instanceof URLSearchParams) return body
  if (typeof FormData !== 'undefined' && body instanceof FormData) return body
  if (typeof Blob !== 'undefined' && body instanceof Blob) return body
  if (!__tsumiHasHeader(headers, 'content-type')) headers['Content-Type'] = 'application/json'
  return JSON.stringify(body)
}

/** fetchv2 answer read at once: status, lower-cased headers and the body bytes. */
async function __tsumiRequest (url, method, headers, body, follow) {
  var response = await __tsumiFetchv2(String(url), headers, method, method === 'GET' || method === 'HEAD' ? null : body, follow)
  // The iOS fetchv2 answers a failed request with status 0 where the desktop one throws: both throw here.
  if (!Number(response.status)) throw new Error('Network request failed (' + String(url).split('?')[0] + ')')
  var bytes = new Uint8Array(await response.arrayBuffer())
  var lower = {}
  var source = response.headers || {}
  Object.keys(source).forEach(function (key) {
    if (key === 'Set-Cookie' || typeof source[key] === 'function') return
    lower[key.toLowerCase()] = String(source[key])
  })
  return {
    status: Number(response.status) || 0,
    statusText: String(response.statusText || ''),
    url: String(response.url || url),
    redirected: !!response.redirected,
    headers: lower,
    bytes: bytes
  }
}

// Seanime's own server relays requests for its extensions: GET /api/v1/proxy?url=<address>&headers=<JSON>, on
// 127.0.0.1:43211 by default (internal/handlers/proxy.go of Seanime), and some extensions fetch their pages through it.
// Tsumi has no such server: the address is requested directly, the way that proxy requests it (always a GET, with the
// headers of its `headers` parameter and the Range of the request, Accept and User-Agent when missing).
var __tsumiSeanimeProxyAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36'
var __tsumiSeanimeProxySkipped = /^(connection|keep-alive|proxy-authenticate|proxy-authorization|proxy-connection|te|trailer|transfer-encoding|upgrade|accept-encoding|content-length|host)$/

/** { url, headers } to request instead of an address of Seanime's proxy, null for any other address. */
function __tsumiSeanimeProxied (url, headers) {
  var parsed
  try { parsed = new URL(String(url)) } catch (e) { return null }
  if (!/^(127\.0\.0\.1|localhost|\[::1\])$/i.test(parsed.hostname) || !/\/api\/v1\/proxy$/.test(parsed.pathname)) return null
  var target = String(parsed.searchParams.get('url') || '').trim()
  if (!/^https?:\/\/[^/]/i.test(target)) return null
  var given = {}
  var raw = parsed.searchParams.get('headers')
  if (raw) {
    try { given = JSON.parse(raw) } catch (e) { throw new Error('fetch: the headers of a Seanime proxy address are not valid JSON') }
  }
  var out = {}
  Object.keys(given && typeof given === 'object' ? given : {}).forEach(function (key) {
    if (typeof given[key] === 'string' && key.trim() && !__tsumiSeanimeProxySkipped.test(key.trim().toLowerCase())) out[key.trim()] = given[key]
  })
  if (!__tsumiHasHeader(out, 'accept')) out.Accept = '*/*'
  if (!__tsumiHasHeader(out, 'user-agent')) out['User-Agent'] = __tsumiSeanimeProxyAgent
  Object.keys(headers).forEach(function (key) { if (key.toLowerCase() === 'range') out.Range = headers[key] })
  return { url: target, headers: out }
}

function __tsumiSeanimeFetch (url, options) {
  options = options || {}
  var method = String(options.method || 'GET').toUpperCase()
  // Seanime only sends string header values.
  var headers = {}
  var given = options.headers && typeof options.headers === 'object' ? options.headers : {}
  Object.keys(given).forEach(function (key) { if (typeof given[key] === 'string') headers[key] = given[key] })
  var redirect = options.redirect === undefined ? 'follow' : String(options.redirect)
  if (redirect !== 'follow' && redirect !== 'manual' && redirect !== 'error') return Promise.reject(new Error('fetch: invalid redirect option ' + redirect))
  var proxied
  try {
    proxied = __tsumiSeanimeProxied(url, headers)
  } catch (error) {
    return Promise.reject(error)
  }
  if (proxied) {
    url = proxied.url
    method = 'GET'
    headers = proxied.headers
  }
  var body = proxied ? null : __tsumiRequestBody(options.body, headers)
  return __tsumiRequest(url, method, headers, body, redirect === 'follow').then(function (answer) {
    if (redirect === 'error' && answer.status >= 300 && answer.status < 400) throw new Error('fetch: redirect not allowed')
    var headersOut = {}
    var rawHeaders = {}
    Object.keys(answer.headers).forEach(function (key) {
      if (key === 'x-set-cookie') return
      var name = __tsumiCanonicalHeader(key)
      headersOut[name] = answer.headers[key]
      rawHeaders[name] = [answer.headers[key]]
    })
    var text = null
    var read = function () {
      if (text === null) text = __tsumiUtf8Text(answer.bytes)
      return text
    }
    var length = answer.headers['content-length']
    return {
      status: answer.status,
      statusText: (answer.status + ' ' + answer.statusText).trim(),
      method: method,
      ok: answer.status >= 200 && answer.status < 300,
      url: answer.url,
      redirected: answer.redirected,
      contentType: answer.headers['content-type'] || '',
      contentLength: length !== undefined && !isNaN(Number(length)) ? Number(length) : -1,
      body: answer.bytes,
      headers: headersOut,
      rawHeaders: rawHeaders,
      cookies: __tsumiSetCookies(answer.headers['set-cookie']),
      text: read,
      json: function () {
        try { return JSON.parse(read()) } catch (e) { return null }
      }
    }
  })
}

/* ---------- Seanime: $store, $sleep and the other helpers ---------- */

/** In-memory store of the extension: the app keeps it between calls (snapshot in, changes out). */
function __tsumiStore (snapshot) {
  var data = {}
  var changes = { set: {}, removed: {}, cleared: false }
  Object.keys(snapshot || {}).forEach(function (key) { data[key] = snapshot[key] })
  var set = function (key, value) {
    key = String(key)
    data[key] = value
    changes.set[key] = value
    delete changes.removed[key]
  }
  var remove = function (key) {
    key = String(key)
    delete data[key]
    delete changes.set[key]
    changes.removed[key] = true
  }
  var store = {
    get: function (key) { return data[String(key)] },
    getUnsafe: function (key) { return data[String(key)] },
    set: set,
    has: function (key) { return Object.prototype.hasOwnProperty.call(data, String(key)) },
    length: function () { return Object.keys(data).length },
    remove: remove,
    removeAll: function (filter) {
      Object.keys(data).forEach(function (key) { if (typeof filter !== 'function' || filter(key, data[key])) remove(key) })
    },
    getAll: function () { return Object.assign({}, data) },
    getAllUnsafe: function () { return Object.assign({}, data) },
    getOrSet: function (key, make) {
      if (store.has(key)) return data[String(key)]
      var value = typeof make === 'function' ? make() : make
      set(key, value)
      return value
    },
    setIfLessThanLimit: function (key, value, limit) {
      if (!store.has(key) && Object.keys(data).length >= limit) return false
      set(key, value)
      return true
    },
    values: function () { return Object.keys(data).map(function (key) { return data[key] }) },
    valuesUnsafe: function () { return Object.keys(data).map(function (key) { return data[key] }) },
    reset: function () {
      data = {}
      changes = { set: {}, removed: {}, cleared: true }
    },
    marshalJSON: function () { return JSON.stringify(data) },
    unmarshalJSON: function (json) {
      var parsed = typeof json === 'string' ? JSON.parse(json) : json
      Object.keys(parsed || {}).forEach(function (key) { set(key, parsed[key]) })
    },
    watch: function () { return function () {} }
  }
  Object.defineProperty(store, '__changes', { value: function () { return { set: __tsumiPlain(changes.set) || {}, removed: Object.keys(changes.removed), cleared: changes.cleared } } })
  return store
}

// Seanime's $sleep blocks; here it waits asynchronously (await $sleep(ms) waits, a bare call does not block).
function __tsumiSleep (ms) {
  return new Promise(function (resolve) { setTimeout(resolve, Math.max(0, Math.min(Number(ms) || 0, 10000))) })
}

function __tsumiToStringValue (value, maxBytes) {
  var bytes = __tsumiToBytes(value)
  if (bytes) return __tsumiUtf8Text(maxBytes > 0 ? bytes.subarray(0, maxBytes) : bytes)
  if (typeof value === 'string') return value
  if (value === undefined || value === null) return ''
  if (typeof value === 'object') {
    try { return JSON.stringify(value) } catch (e) {}
  }
  return String(value)
}

function __tsumiToBytesValue (value) {
  return __tsumiToBytes(value) || __tsumiUtf8Bytes(typeof value === 'string' ? value : __tsumiToStringValue(value))
}

var __tsumiChromeDP = (function () {
  var unavailable = function () { throw new Error('ChromeDP (a headless browser) is not available in Tsumi') }
  return { newBrowser: unavailable, scrape: unavailable, screenshot: unavailable, evaluate: unavailable }
})()

/* ---------- entry points ---------- */

var __tsumiSeanimeMethods = {
  settings: function (provider) { return provider.getSettings() },
  search: function (provider, input) { return provider.search(input) },
  episodes: function (provider, input) { return provider.findEpisodes(input.id) },
  server: function (provider, input) { return provider.findEpisodeServer(input.episode, input.server) }
}

/**
 * Seanime online streaming provider call: `method` is settings, search, episodes or server, `input` its argument,
 * `context` { preferences, store }. Answers { value, store } (store: the changes to keep).
 */
async function __tsumiSeanimeCall (method, input, context) {
  context = context || {}
  var preferences = context.preferences || {}
  var store = __tsumiStore(context.store)
  var g = __tsumiGlobal
  g.CryptoJS = __tsumiSeanimeCrypto
  g.fetch = __tsumiSeanimeFetch
  g.LoadDoc = __tsumiLoadDoc
  g.Doc = __tsumiDoc
  g.$store = store
  g.$sleep = __tsumiSleep
  g.$toString = __tsumiToStringValue
  g.$toBytes = __tsumiToBytesValue
  g.$clone = function (value) { return value === undefined ? undefined : JSON.parse(JSON.stringify(value)) }
  g.$replace = function (target, source) {
    if (!target || typeof target !== 'object') return source
    Object.keys(target).forEach(function (key) { delete target[key] })
    return Object.assign(target, source)
  }
  g.$mutable = function (value) { return { value: value, get: function () { return this.value }, set: function (next) { this.value = next } } }
  g.$getUserPreference = function (key) {
    var value = preferences[String(key)]
    return value === undefined || value === null || value === '' ? undefined : value
  }
  g.$isOffline = function () { return false }
  g.ChromeDP = __tsumiChromeDP
  g.Buffer = __tsumiBuffer
  g.require = function (name) {
    if (name === 'url') return { URL: URL, URLSearchParams: URLSearchParams }
    if (name === 'buffer') return { Buffer: __tsumiBuffer }
    throw new Error("Cannot find module '" + name + "'")
  }

  var Provider = __tsumiProviderCode().Provider
  if (typeof Provider !== 'function') throw new Error('This Seanime extension has no Provider class')
  var run = __tsumiSeanimeMethods[method]
  if (!run) throw new Error('Unknown Seanime call ' + method)
  var value = await run(new Provider(), input || {})
  return { value: __tsumiPlain(value), store: store.__changes() }
}

function __tsumiAxios (defaults) {
  defaults = defaults || {}
  function request (config) {
    config = Object.assign({ method: 'get' }, defaults, config || {})
    var headers = Object.assign({}, __tsumiPlainHeaders(defaults.headers), __tsumiPlainHeaders(config.headers))
    var url = String(config.url || '')
    if (config.baseURL && !/^[a-z]+:/i.test(url)) url = String(config.baseURL).replace(/\/+$/, '') + '/' + url.replace(/^\/+/, '')
    if (config.params && typeof config.params === 'object') {
      var parsed = new URL(url)
      Object.keys(config.params).forEach(function (key) {
        var value = config.params[key]
        if (value !== undefined && value !== null) parsed.searchParams.append(key, String(value))
      })
      url = parsed.href
    }
    var method = String(config.method).toUpperCase()
    var body = __tsumiRequestBody(config.data, headers)
    return __tsumiRequest(url, method, headers, body, config.maxRedirects !== 0).then(function (answer) {
      var text = __tsumiUtf8Text(answer.bytes)
      var data
      if (config.responseType === 'arraybuffer') data = answer.bytes.buffer.slice(answer.bytes.byteOffset, answer.bytes.byteOffset + answer.bytes.byteLength)
      else if (config.responseType === 'text') data = text
      else {
        try { data = JSON.parse(text) } catch (e) { data = text }
      }
      var responseHeaders = Object.assign({}, answer.headers)
      Object.defineProperty(responseHeaders, 'get', { value: function (name) { var value = answer.headers[String(name).toLowerCase()]; return value === undefined ? undefined : value } })
      var response = { data: data, status: answer.status, statusText: answer.statusText, headers: responseHeaders, config: config, request: { responseURL: answer.url } }
      var valid = typeof config.validateStatus === 'function' ? config.validateStatus(answer.status) : answer.status >= 200 && answer.status < 300
      if (!valid) {
        var error = new Error('Request failed with status code ' + answer.status)
        error.response = response
        error.config = config
        error.code = answer.status >= 500 ? 'ERR_BAD_RESPONSE' : 'ERR_BAD_REQUEST'
        error.isAxiosError = true
        throw error
      }
      return response
    })
  }
  var axios = function (configOrUrl, config) {
    return typeof configOrUrl === 'string' ? request(Object.assign({}, config, { url: configOrUrl })) : request(configOrUrl)
  }
  axios.request = request
  ;['get', 'delete', 'head', 'options'].forEach(function (method) {
    axios[method] = function (url, config) { return request(Object.assign({}, config, { url: url, method: method })) }
  })
  ;['post', 'put', 'patch'].forEach(function (method) {
    axios[method] = function (url, data, config) { return request(Object.assign({}, config, { url: url, method: method, data: data })) }
  })
  axios.create = function (more) { return __tsumiAxios(Object.assign({}, defaults, more || {})) }
  axios.defaults = defaults
  axios.isAxiosError = function (error) { return !!(error && error.isAxiosError) }
  axios.isCancel = function () { return false }
  axios.all = function (list) { return Promise.all(list) }
  axios.spread = function (callback) { return function (list) { return callback.apply(null, list) } }
  axios.default = axios
  return axios
}

/** Nuvio's fetch: never rejects (a failed request answers ok false, status 0), json() is null on bad JSON. */
function __tsumiNuvioFetch (input, init) {
  init = init || {}
  var url = typeof input === 'string' ? input : (input && (input.url || input.href)) || String(input)
  var method = String(init.method || (input && input.method) || 'GET').toUpperCase()
  var headers = __tsumiPlainHeaders(init.headers || (input && input.headers))
  var body = __tsumiRequestBody(init.body, headers)
  var make = function (answer, failure) {
    var text = null
    var read = function () {
      if (text === null) text = __tsumiUtf8Text(answer.bytes)
      return text
    }
    var headerMap = {
      get: function (name) { var value = answer.headers[String(name).toLowerCase()]; return value === undefined ? null : value },
      has: function (name) { return Object.prototype.hasOwnProperty.call(answer.headers, String(name).toLowerCase()) },
      forEach: function (callback) { Object.keys(answer.headers).forEach(function (key) { callback(answer.headers[key], key) }) },
      entries: function () { return Object.keys(answer.headers).map(function (key) { return [key, answer.headers[key]] })[Symbol.iterator]() }
    }
    var response = {
      ok: !failure && answer.status >= 200 && answer.status < 300,
      status: answer.status,
      statusText: failure || answer.statusText,
      url: answer.url,
      redirected: !!answer.redirected,
      headers: headerMap,
      text: function () { return Promise.resolve(read()) },
      json: function () {
        try { return Promise.resolve(JSON.parse(read())) } catch (e) { return Promise.resolve(null) }
      },
      arrayBuffer: function () { return Promise.resolve(answer.bytes.buffer.slice(answer.bytes.byteOffset, answer.bytes.byteOffset + answer.bytes.byteLength)) },
      clone: function () { return make(answer, failure) }
    }
    return response
  }
  return __tsumiRequest(url, method, headers, body, init.redirect !== 'manual').then(
    function (answer) { return make(answer, null) },
    function (error) { return make({ status: 0, statusText: '', url: String(url), headers: {}, bytes: new Uint8Array(0) }, __tsumiMessage(error)) }
  )
}

function __tsumiNuvioRequire (name) {
  switch (String(name)) {
    case 'cheerio':
    case 'cheerio-without-node-native':
    case 'react-native-cheerio':
      return __tsumiCheerio
    case 'crypto-js':
      return __tsumiCryptoJS
    case 'axios':
      return __tsumiGlobal.axios
    case 'buffer':
      return { Buffer: __tsumiBuffer }
    case 'url':
      return { URL: URL, URLSearchParams: URLSearchParams }
    default:
      throw new Error("Cannot find module '" + name + "'")
  }
}

/**
 * Nuvio provider call: getStreams(tmdbId, mediaType, season, episode) of one scraper. `context` { scraperId, settings }.
 * Answers { streams } or { streams: [], error } (an exception inside getStreams, as the Nuvio apps, gives no streams).
 */
async function __tsumiNuvioCall (input, context) {
  input = input || {}
  context = context || {}
  var g = __tsumiGlobal
  var module = { exports: {} }
  g.module = module
  g.exports = module.exports
  g.require = __tsumiNuvioRequire
  g.global = g
  g.CryptoJS = __tsumiCryptoJS
  g.cheerio = __tsumiCheerio
  g.axios = __tsumiAxios()
  g.fetch = __tsumiNuvioFetch
  g.Buffer = __tsumiBuffer
  g.logger = console
  g.SCRAPER_ID = String(context.scraperId || '')
  g.SCRAPER_SETTINGS = context.settings || {}

  var code = __tsumiProviderCode()
  var exported = g.module.exports || {}
  var getStreams = (exported && exported.getStreams) || (exported && exported.default && exported.default.getStreams) || g.getStreams || code.getStreams
  if (typeof getStreams !== 'function') throw new Error('This Nuvio provider has no getStreams function')
  var season = input.season === null || input.season === undefined ? undefined : Number(input.season)
  var episode = input.episode === null || input.episode === undefined ? undefined : Number(input.episode)
  try {
    var streams = await getStreams(String(input.tmdbId), String(input.mediaType || 'movie'), season, episode)
    return { streams: __tsumiPlain(Array.isArray(streams) ? streams : []) }
  } catch (error) {
    return { streams: [], error: __tsumiMessage(error) }
  }
}
