// Watch Together v2.8 stream links, pure logic. Run with: node common/routes/w2g/components/links.test.mjs
import assert from 'node:assert/strict'
import { isPublicLink, hostsOf, guessLinkType, shareableLink, toWebVtt } from './links.js'

let passed = 0
let failed = 0
function test (name, fn) {
  try {
    fn()
    passed++
    console.log(`ok - ${name}`)
  } catch (error) {
    failed++
    console.error(`FAIL - ${name}\n${error?.stack || error}`)
  }
}

test('isPublicLink: http(s) to a public host only', () => {
  assert.equal(isPublicLink('https://cdn.example.com/v.m3u8'), true)
  assert.equal(isPublicLink('http://cdn.example.com/v.mp4'), true)
  assert.equal(isPublicLink('http://localhost:8000/torrent/abc/0'), false)
  assert.equal(isPublicLink('http://127.0.0.1:41234/proxy?url=x'), false)
  assert.equal(isPublicLink('http://192.168.1.20/v.mp4'), false)
  assert.equal(isPublicLink('http://[::1]/v.mp4'), false)
  assert.equal(isPublicLink('http://nas/v.mp4'), false)
  assert.equal(isPublicLink('file:///C:/v.mp4'), false)
  assert.equal(isPublicLink('blob:https://a.example.com/1'), false)
  assert.equal(isPublicLink('https://user:pass@cdn.example.com/v.mp4'), false)
  assert.equal(isPublicLink(42), false)
})

test('hostsOf: the hosts of addon addresses, lower case, once', () => {
  assert.deepEqual(hostsOf(['https://Torrentio.strem.fun/realdebrid=KEY/', 'https://torrentio.strem.fun/other/', 'nope', null]), ['torrentio.strem.fun'])
})

test('guessLinkType reads the path', () => {
  assert.equal(guessLinkType('https://a.example.com/master.m3u8?token=1'), 'hls')
  assert.equal(guessLinkType('https://a.example.com/ep.mp4'), 'file')
  assert.equal(guessLinkType('https://a.example.com/playlist?id=1'), null)
})

test('shareableLink gives public links, without header values', () => {
  const result = shareableLink({
    url: 'https://cdn.example.com/ep/master.m3u8?sig=abc&expires=1',
    headers: { Referer: 'https://site.example/', 'User-Agent': 'Mozilla', Accept: '*/*', Origin: '' },
    subtitles: [{ url: 'https://subs.example.com/en.vtt', label: 'English' }, { url: 'https://subs.example.com/en.vtt' }, { url: 'data:text/vtt,WEBVTT' }]
  })
  assert.deepEqual(result, {
    link: {
      url: 'https://cdn.example.com/ep/master.m3u8?sig=abc&expires=1',
      type: 'hls',
      needs: ['referer', 'user-agent'],
      subtitles: [{ url: 'https://subs.example.com/en.vtt', label: 'English' }]
    }
  })
  // The player's own word on the type wins.
  assert.equal(/** @type {any} */ (shareableLink({ url: 'https://cdn.example.com/video', type: 'hls' })).link.type, 'hls')
  assert.equal(/** @type {any} */ (shareableLink({ url: 'https://cdn.example.com/video' })).link.type, null)
})

test('shareableLink keeps what is opened with something of the user', () => {
  assert.deepEqual(shareableLink(null), { reason: 'idle' })
  assert.deepEqual(shareableLink({ url: '' }), { reason: 'idle' })
  // Torrent server, local proxy, downloaded file.
  assert.deepEqual(shareableLink({ url: 'http://localhost:8000/abc/0' }), { reason: 'private' })
  assert.deepEqual(shareableLink({ url: 'file:///C:/Users/me/ep.mp4' }), { reason: 'private' })
  // A cookie, an authorization, a token header.
  assert.deepEqual(shareableLink({ url: 'https://cdn.example.com/a.mp4', headers: { Cookie: 'session=1' } }), { reason: 'private' })
  assert.deepEqual(shareableLink({ url: 'https://cdn.example.com/a.mp4', headers: { authorization: 'Bearer x' } }), { reason: 'private' })
  assert.deepEqual(shareableLink({ url: 'https://cdn.example.com/a.mp4', headers: { 'X-Api-Key': 'k' } }), { reason: 'private' })
  // An account key in the query; a link on a Stremio addon's host (its configuration is in the path).
  assert.deepEqual(shareableLink({ url: 'https://dl.example.com/a.mp4?apikey=k' }), { reason: 'private' })
  assert.deepEqual(shareableLink({ url: 'https://torrentio.strem.fun/resolve/realdebrid/KEY/abc/1/ep.mkv', privateHosts: ['torrentio.strem.fun'] }), { reason: 'private' })
  // The addon's subtitles go, the stream (on a CDN) stays.
  const result = /** @type {any} */ (shareableLink({ url: 'https://cdn.example.com/a.mp4', subtitles: [{ url: 'https://addon.example.com/CONFIG/sub.srt' }], privateHosts: ['addon.example.com'] }))
  assert.deepEqual(result.link.subtitles, [])
})

test('toWebVtt: WebVTT as it is, SRT and ASS converted', () => {
  assert.equal(toWebVtt('\uFEFFWEBVTT\r\n\r\n00:00:01.000 --> 00:00:02.000\r\nHi\r\n'), 'WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nHi\n')
  const srt = '1\r\n00:00:01,500 --> 00:00:03,000\r\nHello\r\nthere\r\n\r\n2\r\n0:01:02,05 --> 0:01:04,000 X1:10\r\n<i>Bye</i>\r\n'
  assert.equal(toWebVtt(srt), 'WEBVTT\n\n00:00:01.500 --> 00:00:03.000\nHello\nthere\n\n00:01:02.050 --> 00:01:04.000\n<i>Bye</i>\n')
  const ass = [
    '[Script Info]',
    'Title: x',
    '',
    '[Events]',
    'Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text',
    'Dialogue: 0,0:00:05.20,0:00:06.00,Default,,0,0,0,,{\\an8}Later, then\\Nsecond line',
    'Dialogue: 0,0:00:01.00,0:00:02.50,Default,,0,0,0,,First\\hword',
    'Dialogue: 0,0:00:03.00,0:00:04.00,Sign,,0,0,0,,{\\p1}m 0 0 l 10 10{\\p0}',
    'Comment: 0,0:00:03.00,0:00:04.00,Default,,0,0,0,,note'
  ].join('\n')
  assert.equal(toWebVtt(ass), 'WEBVTT\n\n00:00:01.000 --> 00:00:02.500\nFirst word\n\n00:00:05.200 --> 00:00:06.000\nLater, then\nsecond line\n')
  assert.equal(toWebVtt('<html>Not found</html>'), null)
  assert.equal(toWebVtt(null), null)
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exitCode = 1
