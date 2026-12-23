// Cast, crew and filmographies, pure rules. Run with: node common/modules/people/logic.test.mjs
import assert from 'node:assert/strict'
import { peopleOf, filmography, groupsOf, sortCredits, isReleased, yearsBetween, factsOf } from './logic.js'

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

test('people of a movie: director, cast in order, writers, once each', () => {
  const people = peopleOf({
    cast: [{ id: 2, name: 'Second', character: 'Bob', order: 1 }, { id: 1, name: 'First', character: 'Alice (voice)', order: 0, profile_path: '/a.jpg' }, { id: 3, name: 'Maker', character: 'Cameo (uncredited)', order: 2 }],
    crew: [{ id: 4, name: 'Pen', job: 'Story' }, { id: 4, name: 'Pen', job: 'Screenplay' }, { id: 3, name: 'Maker', job: 'Director' }, { id: 3, name: 'Maker', job: 'Writer' }, { id: 5, name: 'Light', job: 'Gaffer' }]
  }, 'movie')
  assert.deepEqual(people, [
    { id: 3, name: 'Maker', role: 'Director, Cameo, Writer', image: null },
    { id: 1, name: 'First', role: 'Alice', image: '/a.jpg' },
    { id: 2, name: 'Second', role: 'Bob', image: null },
    { id: 4, name: 'Pen', role: 'Writer', image: null }
  ])
})

test('people of a show: creators, the director of the series, not the ones of an episode', () => {
  const people = peopleOf({
    number_of_episodes: 20,
    created_by: [{ id: 1, name: 'Creator' }],
    aggregate_credits: {
      cast: [{ id: 2, name: 'Lead', order: 0, roles: [{ character: 'Walt', episode_count: 20 }, { character: 'Heisenberg', episode_count: 1 }] }],
      crew: [{ id: 3, name: 'Guest', jobs: [{ job: 'Director', episode_count: 2 }] }, { id: 4, name: 'Most', jobs: [{ job: 'Director', episode_count: 15 }] }, { id: 5, name: 'Series', jobs: [{ job: 'Series Director', episode_count: 4 }] }]
    }
  }, 'tv')
  assert.deepEqual(people.map(({ name, role }) => [name, role]), [['Creator', 'Creator'], ['Series', 'Director'], ['Most', 'Director'], ['Lead', 'Walt']])
})

test('people of an empty answer', () => {
  assert.deepEqual(peopleOf(null, 'movie'), [])
  assert.deepEqual(peopleOf({}, 'tv'), [])
})

const movie = (id, fields = {}) => ({ id, media_type: 'movie', release_date: '2010-01-01', vote_count: 100, vote_average: 7, genre_ids: [], ...fields })

test('filmography: one credit per title and group, talk shows apart', () => {
  const credits = filmography({
    cast: [movie(1, { character: 'Hero' }), movie(1, { character: 'Villain' }), movie(2, { character: 'Self - Guest' }), { id: 1, media_type: 'tv', first_air_date: '2001-02-03', character: 'Host', genre_ids: [10767] }, { id: 9, media_type: 'person' }],
    crew: [movie(1, { department: 'Writing', job: 'Screenplay' }), movie(1, { department: 'Writing', job: 'Story' }), movie(1, { department: 'Directing', job: 'Director' }), movie(3, { department: 'Directing', job: 'Script Supervisor' }), movie(4, { department: 'Directing', job: 'Assistant Director' }), movie(3, { department: 'Creator', job: 'Creator' })]
  })
  assert.deepEqual(credits.map(({ group, key, roles }) => [group, key, roles.join()]), [
    ['cast', 'movie-1', 'Hero,Villain'],
    ['self', 'movie-2', 'Self - Guest'],
    ['self', 'tv-1', 'Host'],
    ['writing', 'movie-1', 'Screenplay,Story'],
    ['directing', 'movie-1', 'Director'],
    ['crew', 'movie-3', 'Script Supervisor'],
    ['crew', 'movie-4', 'Assistant Director'],
    ['writing', 'movie-3', 'Creator']
  ])
  assert.deepEqual(groupsOf(credits, 'Directing').map(({ group, count }) => [group, count]), [['directing', 1], ['cast', 1], ['writing', 2], ['crew', 2], ['self', 2]])
  assert.equal(groupsOf(credits, 'Acting')[0].group, 'cast')
  assert.deepEqual(filmography(undefined), [])
})

test('sorting', () => {
  const credits = filmography({ cast: [movie(1, { release_date: '2000-01-01', vote_count: 5, vote_average: 10 }), movie(2, { release_date: '', vote_count: 0, vote_average: 0 }), movie(3, { release_date: '2020-01-01', vote_count: 9000, vote_average: 8 })] })
  const ids = sort => sortCredits(credits, sort).map(({ item }) => item.id)
  assert.deepEqual(ids('POPULAR'), [3, 1, 2])
  assert.deepEqual(ids('NEWEST'), [2, 3, 1])
  assert.deepEqual(ids('OLDEST'), [1, 3, 2])
  assert.deepEqual(ids('RATED'), [3, 1, 2])
})

test('dates', () => {
  assert.equal(isReleased({ date: '2026-12-16' }, '2026-12-16'), true)
  assert.equal(isReleased({ date: '2026-12-17' }, '2026-12-16'), false)
  assert.equal(isReleased({ date: '' }, '2026-12-16'), false)
  assert.equal(yearsBetween('1970-07-30', '2026-12-16'), 56)
  assert.equal(yearsBetween('1970-12-17', '2026-12-16'), 55)
  assert.equal(yearsBetween('1970', '2026-12-16'), null)
  assert.equal(yearsBetween(null, '2026-12-16'), null)
})

test('life of a person', () => {
  assert.deepEqual(factsOf({ birthday: '1970-07-30', birthplace: 'London' }, '2026-12-16'), ['Born July 30, 1970 (56 years old)', 'London'])
  assert.deepEqual(factsOf({ birthday: '1928-07-26', deathday: '1999-03-07' }, '2026-12-16'), ['July 26, 1928 - March 7, 1999 (aged 70)'])
  assert.deepEqual(factsOf({ deathday: '1999-03-07' }, '2026-12-16'), ['Died March 7, 1999'])
  assert.deepEqual(factsOf({}, '2026-12-16'), [])
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
