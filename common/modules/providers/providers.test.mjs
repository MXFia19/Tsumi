// Runtime of the Seanime and Nuvio providers (runtime/providers.js) in a simulated sandbox: the real DOM shim of the
// extension sandbox, a stub fetchv2, and small providers written like the real ones.
// Run with: node common/modules/providers/providers.test.mjs
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createCipheriv, createDecipheriv, createHash, randomBytes } from 'node:crypto'
import { installDom } from '../sandbox/dom.js'
import { providerScript, stripTypesScript, applyUserConfig, userPreferences } from './providerscript.js'

let passed = 0
let failed = 0
async function test (name, fn) {
  try {
    await fn()
    passed++
    console.log(`ok - ${name}`)
  } catch (error) {
    failed++
    console.error(`FAIL - ${name}\n${error?.stack || error}`)
  }
}

const read = (name) => readFileSync(new URL(`./runtime/${name}`, import.meta.url), 'utf8')
const runtime = { cryptojs: read('cryptojs.js'), providers: read('providers.js'), sucrase: read('sucrase.js'), striptypes: read('striptypes.js') }

/* ---------- simulated sandbox ---------- */
installDom(globalThis)
const routes = new Map()
const requests = []
globalThis.fetchv2 = async (url, headers, method, body, follow) => {
  requests.push({ url, headers, method, body, follow })
  const route = routes.get(url)
  if (!route) throw new Error(`offline: ${url}`)
  const bytes = typeof route.body === 'string' ? new TextEncoder().encode(route.body) : route.body
  const plain = {}
  for (const [key, value] of Object.entries(route.headers || {})) plain[key.toLowerCase()] = value
  Object.defineProperty(plain, 'get', { value: (name) => plain[String(name).toLowerCase()] ?? null })
  return {
    status: route.status ?? 200,
    statusText: route.statusText ?? 'OK',
    url: route.finalUrl || url,
    redirected: !!route.finalUrl,
    headers: plain,
    arrayBuffer: async () => bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength)
  }
}
const AsyncFunction = Object.getPrototypeOf(async function () {}).constructor
const call = (script, functionName, args) => new AsyncFunction('__tsumiArgs', `${script}\n;return await ${functionName}(...__tsumiArgs)`)(args)
const seanime = (code, method, input, context = {}) => call(providerScript(runtime, code), '__tsumiSeanimeCall', [method, input, context])
const nuvio = (code, input, context = {}) => call(providerScript(runtime, code), '__tsumiNuvioCall', [input, context])

const page = `<html><body><ul class="list">
  <li class="item" data-id="1"><a href="/anime/1">First</a></li>
  <li class="item new" data-id="2"><a href="/anime/2">Second</a></li>
  <li class="other"><a href="/x">Other</a></li>
</ul><div id="player" data-video-url="https://cdn.example/v.m3u8"></div></body></html>`
routes.set('https://site.example/search?q=one', { body: page })
routes.set('https://site.example/api', { body: '{"episodes":[{"id":"e1","number":1},{"id":"e2","number":2}]}', headers: { 'Content-Type': 'application/json', 'Set-Cookie': 'session=abc; Path=/, theme=dark; Path=/' } })
routes.set('https://site.example/text', { body: 'not json' })
// What the iOS fetchv2 answers when a request fails (it never throws).
routes.set('https://ios.example/down', { status: 0, statusText: '', body: '' })

/* ---------- Seanime ---------- */

await test('Seanime: getSettings, search with LoadDoc, synchronous text()', async () => {
  const code = `
class Provider {
  api = 'https://site.example'
  getSettings () { return { episodeServers: ['main', 'backup'], supportsDub: true } }
  async search (opts) {
    const res = await fetch(this.api + '/search?q=' + opts.query, { headers: { Referer: 'https://site.example/', Bad: 1 } })
    const $ = LoadDoc(res.text())
    const out = []
    $('li.item').each((i, el) => {
      out.push({ id: el.attr('data-id'), title: el.find('a').text(), url: el.find('a').attr('href'), subOrDub: 'sub' })
    })
    return out.concat([{ count: $('li').length(), missing: $('li').first().attr('title') === undefined, mapped: $('li').map((i, el) => el.text().trim()), filtered: $('li').filter((i, el) => el.attr('class') === 'other').length() }])
  }
}`
  const settings = await seanime(code, 'settings', {})
  assert.deepEqual(settings.value, { episodeServers: ['main', 'backup'], supportsDub: true })
  const search = await seanime(code, 'search', { query: 'one', media: { id: 1 }, dub: false, year: 0 })
  assert.deepEqual(search.value.slice(0, 2), [
    { id: '1', title: 'First', url: '/anime/1', subOrDub: 'sub' },
    { id: '2', title: 'Second', url: '/anime/2', subOrDub: 'sub' }
  ])
  assert.deepEqual(search.value[2], { count: 3, missing: true, mapped: ['First', 'Second', 'Other'], filtered: 1 })
  const sent = requests.at(-1)
  assert.equal(sent.headers.Referer, 'https://site.example/')
  assert.equal(sent.headers.Bad, undefined, 'non-string header values are dropped')
  assert.equal(sent.follow, true)
})

await test('Seanime: response fields, json() null on bad JSON, cookies, $store changes', async () => {
  const code = `
class Provider {
  getSettings () { return { episodeServers: [], supportsDub: false } }
  async findEpisodes (id) {
    const res = await fetch('https://site.example/api', { method: 'POST', body: { id } })
    const bad = await fetch('https://site.example/text')
    $store.set('seen', ($store.get('seen') || 0) + 1)
    $store.remove('old')
    return { status: res.status, statusText: res.statusText, ok: res.ok, type: res.contentType, header: res.headers['Content-Type'], cookies: res.cookies,
      episodes: res.json().episodes, bad: bad.json(), raw: res.rawHeaders['Content-Type'] }
  }
}`
  const out = await seanime(code, 'episodes', { id: 'x' }, { store: { seen: 4, old: true } })
  assert.equal(out.value.status, 200)
  assert.equal(out.value.statusText, '200 OK')
  assert.equal(out.value.ok, true)
  assert.equal(out.value.type, 'application/json')
  assert.equal(out.value.header, 'application/json')
  assert.deepEqual(out.value.raw, ['application/json'])
  assert.deepEqual(out.value.cookies, { session: 'abc', theme: 'dark' })
  assert.equal(out.value.episodes.length, 2)
  assert.equal(out.value.bad, null)
  assert.deepEqual(out.store, { set: { seen: 5 }, removed: ['old'], cleared: false })
  const post = requests.find(request => request.method === 'POST')
  assert.equal(post.body, '{"id":"x"}')
  assert.equal(post.headers['Content-Type'], 'application/json')
})

await test("Seanime: requests through Seanime's own proxy (127.0.0.1:43211/api/v1/proxy) go to the address itself", async () => {
  routes.set('https://site.example/page?id=1&x=2', { body: 'proxied page' })
  const code = `
class Provider {
  getSettings () { return { episodeServers: [], supportsDub: false } }
  async search () {
    const proxy = 'http://127.0.0.1:43211/api/v1/proxy?url='
    const target = encodeURIComponent('https://site.example/page?id=1&x=2')
    const page = await fetch(proxy + target, { method: 'POST', body: 'dropped', headers: { 'User-Agent': 'Own', Range: 'bytes=0-9' } })
    const withHeaders = await fetch('http://localhost:43211/api/v1/proxy?url=' + target + '&headers=' + encodeURIComponent(JSON.stringify({ Referer: 'https://ref.example/', Host: 'other.example', Connection: 'close' })))
    let bad = null
    try { await fetch(proxy + target + '&headers=%7Bnot') } catch (error) { bad = error.message }
    return [page.text(), page.url, withHeaders.ok, bad]
  }
}`
  const before = requests.length
  const answer = await seanime(code, 'search', { query: 'x' })
  assert.deepEqual(answer.value.slice(0, 3), ['proxied page', 'https://site.example/page?id=1&x=2', true])
  assert.match(answer.value[3], /not valid JSON/)
  const sent = requests.slice(before)
  assert.equal(sent.length, 2, 'an address with bad headers is not requested')
  // Like Seanime's proxy: a GET, the request's own headers dropped but its Range, Accept and User-Agent by default.
  assert.equal(sent[0].url, 'https://site.example/page?id=1&x=2')
  assert.equal(sent[0].method, 'GET')
  assert.equal(sent[0].body, null)
  assert.equal(sent[0].headers.Range, 'bytes=0-9')
  assert.equal(sent[0].headers.Accept, '*/*')
  assert.match(sent[0].headers['User-Agent'], /Chrome\/132/)
  // The headers of the address, without the ones that proxy never sends.
  assert.deepEqual(Object.keys(sent[1].headers).sort(), ['Accept', 'Referer', 'User-Agent'])
  assert.equal(sent[1].headers.Referer, 'https://ref.example/')
})

await test('Seanime: CryptoJS AES with an iv matches OpenSSL AES-CBC (key hashed when not 16/24/32 bytes)', async () => {
  const key = 'not-a-standard-length-key'
  const iv = randomBytes(16)
  const code = `
class Provider {
  getSettings () { return { episodeServers: [], supportsDub: false } }
  async findEpisodeServer (episode, server) {
    const iv = CryptoJS.enc.Hex.parse('${iv.toString('hex')}')
    const encrypted = CryptoJS.AES.encrypt('hello seanime', '${key}', { iv })
    const decrypted = CryptoJS.AES.decrypt(encrypted.toString(), '${key}', { iv })
    const random = CryptoJS.AES.encrypt('random iv', CryptoJS.enc.Utf8.parse('0123456789abcdef'))
    const back = CryptoJS.AES.decrypt(random.toString(CryptoJS.enc.Base64), '0123456789abcdef')
    return { base64: encrypted.toString(), hex: encrypted.toString(CryptoJS.enc.Hex), plain: decrypted.toString(CryptoJS.enc.Utf8), back: back.toString(CryptoJS.enc.Utf8),
      utf16: CryptoJS.enc.Utf16.stringify(CryptoJS.enc.Utf16.parse('hé')), bad: CryptoJS.enc.Hex.stringify('not bytes') }
  }
}`
  const out = await seanime(code, 'server', { episode: {}, server: 'main' })
  const cipher = createCipheriv('aes-256-cbc', createHash('sha256').update(key).digest(), iv)
  const expected = Buffer.concat([cipher.update('hello seanime'), cipher.final()])
  assert.equal(out.value.base64, expected.toString('base64'))
  assert.equal(out.value.hex, expected.toString('hex'))
  assert.equal(out.value.plain, 'hello seanime')
  assert.equal(out.value.back, 'random iv')
  assert.equal(out.value.utf16, 'hé')
  assert.equal(out.value.bad, '')
})

await test('Seanime: CryptoJS decrypt of an OpenSSL "Salted__" passphrase and of an iv-prefixed ciphertext', async () => {
  const key = Buffer.from('0123456789abcdef0123456789abcdef')
  const iv = randomBytes(16)
  const cipher = createCipheriv('aes-256-cbc', key, iv)
  const prefixed = Buffer.concat([iv, cipher.update('prefixed iv'), cipher.final()]).toString('base64')
  const code = `
class Provider {
  getSettings () { return { episodeServers: [], supportsDub: false } }
  async findEpisodes (id) {
    const salted = __tsumiCryptoJS.AES.encrypt('salted text', 'passphrase').toString()
    return {
      salted: CryptoJS.AES.decrypt(salted, 'passphrase').toString(CryptoJS.enc.Utf8),
      prefixed: CryptoJS.AES.decrypt('${prefixed}', '${key.toString()}').toString(CryptoJS.enc.Utf8)
    }
  }
}`
  const out = await seanime(code, 'episodes', { id: '1' })
  assert.deepEqual(out.value, { salted: 'salted text', prefixed: 'prefixed iv' })
  const decipher = createDecipheriv('aes-256-cbc', key, iv)
  assert.equal(Buffer.concat([decipher.update(Buffer.from(prefixed, 'base64').subarray(16)), decipher.final()]).toString(), 'prefixed iv')
})

await test('Seanime: TypeScript is stripped by sucrase, then runs', async () => {
  const ts = `/// <reference path="./onlinestream-provider.d.ts" />
type Server = 'main' | 'backup'
interface Raw { id: number; title?: string }
enum Kind { Sub = 'sub', Dub = 'dub' }
class Provider {
  private readonly base: string = 'https://site.example'
  getSettings (): Settings { return { episodeServers: ['main' as Server], supportsDub: false } }
  async findEpisodes (id: string): Promise<EpisodeDetails[]> {
    const res = await fetch(\`\${this.base}/api\`)
    const data = res.json() as { episodes: Raw[] }
    return data!.episodes.map((episode: Raw, index: number): EpisodeDetails => ({ id: String(episode.id), number: index + 1, url: '', title: Kind.Sub }))
  }
}`
  const { code: js } = await call(stripTypesScript(runtime), '__tsumiStripTypes', [ts])
  assert.ok(!/interface Raw|: string|as Server/.test(js), js)
  const out = await seanime(js, 'episodes', { id: 'a' })
  assert.deepEqual(out.value.map(episode => episode.number), [1, 2])
  assert.equal(out.value[0].title, 'sub')
})

await test('Seanime: user config placeholders and $getUserPreference', async () => {
  const userConfig = { fields: [{ name: 'baseUrl', type: 'text', default: 'https://site.example' }, { name: 'batch', type: 'text', default: '3' }, { name: 'token', type: 'text' }] }
  const code = applyUserConfig(`
class Provider {
  getSettings () { return { episodeServers: ['{{baseUrl}}', String(Number("{{batch}}") + 1), '{{token}}', $getUserPreference('baseUrl'), String($getUserPreference('token'))], supportsDub: false } }
}`, userConfig, { batch: '5' })
  const out = await seanime(code, 'settings', {}, { preferences: userPreferences(userConfig, { batch: '5' }) })
  assert.deepEqual(out.value.episodeServers, ['https://site.example', '6', '{{token}}', 'https://site.example', 'undefined'])
})

await test('Seanime: a provider without a Provider class is refused', async () => {
  await assert.rejects(seanime('const x = 1', 'settings', {}), /no Provider class/)
})

/* ---------- Nuvio ---------- */

await test('Nuvio: module.exports.getStreams with cheerio, crypto-js, axios and a top-level TMDB_API_KEY', async () => {
  const code = `"use strict";
const TMDB_API_KEY = 'provider-own-key';
const cheerio = require('cheerio-without-node-native');
const CryptoJS = require('crypto-js');
const axios = require('axios');
async function getStreams (tmdbId, mediaType, season, episode) {
  const html = await (await fetch('https://site.example/search?q=one', { headers: { 'User-Agent': 'UA' } })).text();
  const $ = cheerio.load(html);
  const titles = $('li.item').map((i, el) => $(el).find('a').text()).get();
  const hrefs = []; $('ul > li').each(function () { hrefs.push($(this).find('a').attr('href')) });
  const api = await axios.get('https://site.example/api', { headers: { Accept: 'application/json' } });
  const failed = await fetch('https://nowhere.example/');
  return [{
    name: 'Site', title: titles.join('|'), url: $('#player').attr('data-video-url'), quality: '1080p',
    extra: { md5: CryptoJS.MD5('abc').toString(), hrefs, episodes: api.data.episodes.length, failed: [failed.ok, failed.status], key: TMDB_API_KEY,
      args: [tmdbId, mediaType, season, episode], id: SCRAPER_ID, last: $('li').eq(-1).text(), next: $('li.item').first().next().attr('data-id'),
      html: $.html($('li.other')).trim(), len: $('li').length, has: $('li').hasClass('new') }
  }];
}
module.exports = { getStreams };`
  const out = await nuvio(code, { tmdbId: 603, mediaType: 'movie', season: null, episode: null }, { scraperId: 'repo:site' })
  assert.equal(out.error, undefined)
  const [stream] = out.streams
  assert.equal(stream.url, 'https://cdn.example/v.m3u8')
  assert.equal(stream.title, 'First|Second')
  assert.deepEqual(stream.extra, {
    md5: '900150983cd24fb0d6963f7d28e17f72',
    hrefs: ['/anime/1', '/anime/2', '/x'],
    episodes: 2,
    failed: [false, 0],
    key: 'provider-own-key',
    args: ['603', 'movie', null, null],
    id: 'repo:site',
    last: 'Other',
    next: '2',
    html: '<li class="other"><a href="/x">Other</a></li>',
    len: 3,
    has: true
  })
})

await test('Nuvio: a bare function getStreams (older apps) and season / episode numbers', async () => {
  const out = await nuvio('async function getStreams (id, type, s, e) { return [{ name: "x", url: "https://a/" + [id, type, s, e].join("/") }] }', { tmdbId: '1399', mediaType: 'tv', season: 2, episode: '5' })
  assert.equal(out.streams[0].url, 'https://a/1399/tv/2/5')
})

await test('Nuvio: an exception inside getStreams gives no streams and the message', async () => {
  const out = await nuvio('module.exports.getStreams = async () => { throw new Error("blocked") }', { tmdbId: 1, mediaType: 'movie' })
  assert.deepEqual(out, { streams: [], error: 'blocked' })
})

await test('Nuvio: unknown modules and a provider without getStreams', async () => {
  const out = await nuvio('module.exports.getStreams = async () => { require("fs") }', { tmdbId: 1, mediaType: 'movie' })
  assert.match(out.error, /Cannot find module 'fs'/)
  await assert.rejects(nuvio('const nothing = 1', { tmdbId: 1, mediaType: 'movie' }), /no getStreams/)
})

await test('Buffer: base64, hex, utf8 round trips', async () => {
  const out = await nuvio(`module.exports.getStreams = async () => [{ url: 'https://x/', a: Buffer.from('héllo').toString('base64'), b: Buffer.from('aGVsbG8', 'base64').toString(),
    c: Buffer.from('68656c6c6f', 'hex').toString('utf8'), d: Buffer.concat([Buffer.from('a'), Buffer.from('b')]).toString(), e: Buffer.from('hi').toString('hex') }]`, { tmdbId: 1, mediaType: 'movie' })
  const { a, b, c, d, e } = out.streams[0]
  assert.deepEqual({ a, b, c, d, e }, { a: Buffer.from('héllo').toString('base64'), b: 'hello', c: 'hello', d: 'ab', e: '6869' })
})

await test('A failed request is an error on both platforms (iOS answers status 0, desktop throws)', async () => {
  const code = `
class Provider {
  getSettings () { return { episodeServers: [], supportsDub: false } }
  async findEpisodes () {
    const out = []
    for (const url of ['https://ios.example/down', 'https://nowhere.example/']) {
      try { await fetch(url); out.push('answered') } catch (error) { out.push(error.message.startsWith('Network request failed') || error.message.startsWith('offline') ? 'failed' : error.message) }
    }
    return out
  }
}`
  assert.deepEqual((await seanime(code, 'episodes', { id: '1' })).value, ['failed', 'failed'])
  const out = await nuvio(`module.exports.getStreams = async () => {
    const a = await fetch('https://ios.example/down'); const b = await fetch('https://nowhere.example/')
    let c; try { await require('axios').get('https://ios.example/down'); c = 'answered' } catch (error) { c = 'failed' }
    return [{ url: 'https://x/', statuses: [a.ok, a.status, b.ok, b.status, c] }]
  }`, { tmdbId: 1, mediaType: 'movie' })
  assert.deepEqual(out.streams[0].statuses, [false, 0, false, 0, 'failed'])
})

/* ---------- host helpers ---------- */

await test('applyUserConfig: unknown fields and odd names are left alone', () => {
  assert.equal(applyUserConfig('{{a}} {{b}} {{a}}', { fields: [{ name: 'a', default: 'x' }, { name: 'b c', default: 'y' }] }), 'x {{b}} x')
  assert.equal(applyUserConfig('{{a}}', null), '{{a}}')
  assert.deepEqual(userPreferences({ fields: [{ name: 'a', default: '' }, { name: 'b', default: 'z' }] }), { b: 'z' })
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
