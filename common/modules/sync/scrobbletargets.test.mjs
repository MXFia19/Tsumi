// Scrobble bodies of MDBList and Simkl. Run with: node common/modules/sync/scrobbletargets.test.mjs
import assert from 'node:assert/strict'
import { scrobbleProgress, mdblistBody, simklAnimeTarget, simklBody, simklWriteLocked } from './scrobbletargets.js'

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

test('scrobbleProgress clamps and keeps two decimals', () => {
  assert.equal(scrobbleProgress(42.12345), 42.12)
  assert.equal(scrobbleProgress(150), 100)
  assert.equal(scrobbleProgress(-3), 0)
  assert.equal(scrobbleProgress(NaN), 0)
  assert.equal(scrobbleProgress(undefined), 0)
})

test('mdblistBody: movie', () => {
  assert.deepEqual(mdblistBody({ movie: { ids: { tmdb: 278 } } }, 15.555, '1.4.5'), {
    movie: { ids: { tmdb: 278 } },
    progress: 15.56,
    app_name: 'Tsumi',
    app_version: '1.4.5'
  })
})

test('mdblistBody: the season and the episode go inside show', () => {
  assert.deepEqual(mdblistBody({ show: { ids: { tvdb: 81189 } }, episode: { season: 2, number: 5 } }, 80), {
    show: { ids: { tvdb: 81189 }, season: 2, episode: 5 },
    progress: 80,
    app_name: 'Tsumi'
  })
})

test('simklAnimeTarget: AniList and MyAnimeList ids, episode as it is', () => {
  assert.deepEqual(simklAnimeTarget(101922, 38000, 4), { anime: { ids: { anilist: 101922, mal: 38000 } }, episode: { number: 4 } })
  assert.deepEqual(simklAnimeTarget(1, null, 0), { anime: { ids: { anilist: 1 } }, episode: { number: 1 } })
  assert.deepEqual(simklAnimeTarget(1, 0, 2.5), { anime: { ids: { anilist: 1 } }, episode: { number: 2 } })
})

test('simklBody keeps the target and adds the progress', () => {
  assert.deepEqual(simklBody({ show: { ids: { tmdb: 1399 } }, episode: { season: 1, number: 3 } }, 42), {
    show: { ids: { tmdb: 1399 } },
    episode: { season: 1, number: 3 },
    progress: 42
  })
})

test('simklWriteLocked recognizes the 20 s write lock only', () => {
  assert.equal(simklWriteLocked(400, { error: 'RATE_LIMIT' }), true)
  assert.equal(simklWriteLocked(400, { code: 'rate_limit' }), true)
  assert.equal(simklWriteLocked(400, { error: 'empty_field' }), false)
  assert.equal(simklWriteLocked(429, { error: 'rate_limit' }), false)
  assert.equal(simklWriteLocked(400, null), false)
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
