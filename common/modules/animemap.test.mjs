// Fallback of animap. Run with: node common/modules/animemap.test.mjs
import assert from 'node:assert/strict'
import { animeListEntries } from './animemap.js'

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

/** The map tmdb.js builds: the last entry of a TMDB id wins. */
const map = (json) => Object.fromEntries(animeListEntries(json).filter(entry => entry.tmdb_movie_id || entry.tmdb_show_id).map(entry => [entry.tmdb_movie_id ? `movie-${entry.tmdb_movie_id}` : `tv-${entry.tmdb_show_id}`, entry.anilist_id]))

test('a show maps to its first season, whatever the order', () => {
  const seasons = [
    { type: 'OVA', anilist_id: 1124, themoviedb_id: { tv: 26209 }, season: { tvdb: 0, tmdb: 0 } },
    { type: 'TV', anilist_id: 290, themoviedb_id: { tv: 26209 }, tvdb_id: 72025, season: { tvdb: 1, tmdb: 1 } },
    { type: 'TV', anilist_id: 396, themoviedb_id: { tv: 26209 }, season: { tvdb: 2, tmdb: 2 } }
  ]
  assert.deepEqual(map(seasons), { 'tv-26209': 290 })
  assert.deepEqual(map([...seasons].reverse()), { 'tv-26209': 290 })
})

test('without a first season, the first one listed', () => {
  assert.deepEqual(map([{ type: 'OVA', anilist_id: 300, themoviedb_id: { tv: 62913 }, season: { tmdb: 1 } }, { type: 'OVA', anilist_id: 1225, themoviedb_id: { tv: 62913 }, season: { tmdb: 2 } }]), { 'tv-62913': 300 })
})

test('movies, one or several ids, and the bare ids of older lists', () => {
  assert.deepEqual(map([{ type: 'MOVIE', anilist_id: 164, themoviedb_id: { movie: [128] } }]), { 'movie-128': 164 })
  assert.deepEqual(map([{ type: 'MOVIE', anilist_id: 5, themoviedb_id: { movie: [10, 11] } }]), { 'movie-10': 5, 'movie-11': 5 })
  assert.deepEqual(map([{ type: 'MOVIE', anilist_id: 6, themoviedb_id: 12 }, { type: 'TV', anilist_id: 7, themoviedb_id: 13 }]), { 'movie-12': 6, 'tv-13': 7 })
})

test('what cannot be used is left out', () => {
  assert.deepEqual(animeListEntries(null), [])
  assert.deepEqual(animeListEntries({ error: 'x' }), [])
  assert.deepEqual(animeListEntries([{ type: 'TV', themoviedb_id: { tv: 1 } }, null]), [])
  assert.deepEqual(map([{ type: 'TV', anilist_id: 8, themoviedb_id: 'unknown' }]), {})
  assert.equal(animeListEntries([{ type: 'TV', anilist_id: 8, tvdb_id: 9, season: { tvdb: 2 } }])[0].tvdb_season, 2)
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
