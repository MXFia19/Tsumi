// "For You" rows, pure rules. Run with: node common/modules/foryou/logic.test.mjs
import assert from 'node:assert/strict'
import { opinionOf, chooseSeeds, tasteOf, rankSuggestions, SEED_LIMIT } from './logic.js'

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

const DAY = 24 * 60 * 60 * 1000
const NOW = Date.UTC(2026, 11, 16, 12)
const item = (key, fields = {}) => ({ key, title: String(key), genres: [], status: 'COMPLETED', score: 0, updatedAt: NOW, ...fields })
const seed = (key, weight, fields = {}) => ({ ...item(key), weight, ...fields })
const found = (...keys) => keys.map(key => ({ key, vote: 7, votes: 1000 }))

test('what the user thinks of a title', () => {
  assert.equal(opinionOf(item('a', { score: 10 })), 1)
  assert.equal(opinionOf(item('a', { score: 1 })), -1)
  assert.ok(opinionOf(item('a', { score: 7 })) > 0.3)
  assert.equal(opinionOf(item('a')), 0.4)
  assert.equal(opinionOf(item('a', { status: 'DROPPED' })), -0.6)
  assert.equal(opinionOf(item('a', { status: 'PLANNING' })), 0)
  assert.equal(opinionOf(item('a', { status: 'CURRENT', progress: 0 })), 0)
  assert.equal(opinionOf(item('a', { status: 'CURRENT', progress: 3 })), 0.3)
  assert.equal(opinionOf(item('a', { status: null, favourite: true })), 0.8)
  assert.equal(opinionOf(item('a', { score: 9, favourite: true })), 1)
})

test('seeds: the liked titles only, the best first', () => {
  const seeds = chooseSeeds([
    item('great', { score: 10 }),
    item('finished'),
    item('average', { score: 6 }),
    item('bad', { score: 3 }),
    item('later', { status: 'PLANNING' }),
    item('dropped', { status: 'DROPPED' }),
    item('favourite', { status: null, favourite: true })
  ], NOW)
  assert.deepEqual(seeds.map(({ key }) => key), ['great', 'favourite', 'finished'])
})

test('seeds: a recent title goes before an old one liked as much', () => {
  const seeds = chooseSeeds([item('old', { score: 9, updatedAt: NOW - 2000 * DAY }), item('new', { score: 9 })], NOW)
  assert.deepEqual(seeds.map(({ key }) => key), ['new', 'old'])
})

test('seeds: the same all day, others on other days when there are many', () => {
  const items = Array.from({ length: 60 }, (_, i) => item(`movie-${i}`, { score: 8 }))
  const keys = now => chooseSeeds(items, now).map(({ key }) => key)
  assert.equal(keys(NOW).length, SEED_LIMIT)
  assert.deepEqual(keys(NOW), keys(NOW + 60 * 60 * 1000))
  const days = new Set(Array.from({ length: 10 }, (_, i) => keys(NOW + i * DAY)).flat())
  assert.ok(days.size > 2 * SEED_LIMIT, `${days.size} different seeds in 10 days`)
})

test('taste: liked and disliked genres, movies and shows alike', () => {
  const taste = tasteOf([
    item('a', { score: 10, genres: ['Science Fiction', 'Drama'] }),
    item('b', { score: 10, genres: ['Sci-Fi & Fantasy'] }),
    item('c', { score: 1, genres: ['Horror'] }),
    item('d', { status: 'PLANNING', genres: ['Comedy'] })
  ])
  assert.deepEqual(taste, { 'Sci-Fi': 1, Drama: 0.5, Fantasy: 0.5, Horror: -0.5 })
  assert.deepEqual(tasteOf([]), {})
})

test('a title suggested by several seeds comes first, with the seed that counts the most', () => {
  const [first] = rankSuggestions([
    { seed: seed('a', 0.5), candidates: found('x', 'both') },
    { seed: seed('b', 0.8), candidates: found('y', 'both') }
  ])
  assert.equal(first.key, 'both')
  assert.equal(first.seed.key, 'b')
})

test('titles of the lists, the seeds themselves and doubles are left out', () => {
  const suggestions = rankSuggestions([{ seed: seed('a', 1), candidates: found('a', 'seen', 'x', 'x', 'y') }], { excluded: key => key === 'seen' })
  assert.deepEqual(suggestions.map(({ key }) => key), ['x', 'y'])
})

test('reputation and genres count, and how sure the source is', () => {
  const sources = [{ key: 'keywords', vote: 7, votes: 900, match: 0.4 }, { key: 'users', vote: 7, votes: 900 }]
  assert.deepEqual(rankSuggestions([{ seed: seed('a', 1), candidates: sources }]).map(({ key }) => key), ['users', 'keywords'])
  const candidates = [{ key: 'poor', vote: 4, votes: 5000 }, { key: 'good', vote: 8.4, votes: 5000 }, { key: 'unknown', vote: 10, votes: 1 }]
  assert.deepEqual(rankSuggestions([{ seed: seed('a', 1), candidates }]).map(({ key }) => key), ['good', 'unknown', 'poor'])
  const genres = [{ key: 'horror', vote: 7, votes: 900, genres: ['Horror'] }, { key: 'drama', vote: 7, votes: 900, genres: ['Drama'] }]
  assert.equal(rankSuggestions([{ seed: seed('a', 1), candidates: genres }], { taste: { Drama: 1, Horror: -1 } })[0].key, 'drama')
})

test('one seed does not fill the top of the row', () => {
  const groups = [
    { seed: seed('a', 1), candidates: found(...Array.from({ length: 20 }, (_, i) => `a${i}`)) },
    { seed: seed('b', 0.5), candidates: found(...Array.from({ length: 20 }, (_, i) => `b${i}`)) }
  ]
  const top = rankSuggestions(groups, { limit: 10 })
  assert.equal(top.length, 10)
  assert.ok(top.filter(({ seed }) => seed.key === 'b').length >= 3, top.map(({ key }) => key).join())
})

test('nothing to start from', () => {
  assert.deepEqual(chooseSeeds([], NOW), [])
  assert.deepEqual(rankSuggestions([]), [])
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
