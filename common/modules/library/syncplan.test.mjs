// Movies & series library ↔ trackers. Run with: node common/modules/library/syncplan.test.mjs
import assert from 'node:assert/strict'
import { createEntry } from './logic.js'
import { emptyBuckets, withTraktRows, withMdblistWatched, withMdblistRows, withSimklRows, simklUnresolved, withoutRemovedSimkl, remoteState, changedKeys, removedKeys, suspiciousRemovals, remoteProgress, mergeState, trackerEntry, pendingOf, mergePending, fullPending, operations, hasOperations, requestsFor, withSent } from './syncplan.js'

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

const NOW = Date.UTC(2026, 11, 15, 12)
const AT = Date.UTC(2026, 10, 1, 12)
const ISO = new Date(NOW).toISOString()
const movie = (edit = {}) => ({ ...createEntry('movie-603', { title: { userPreferred: 'The Matrix' } }, AT), ...edit })
const show = (edit = {}) => ({ ...createEntry('tv-1399', { title: { userPreferred: 'Game of Thrones' } }, AT), seasons: [{ season: 1, count: 10 }, { season: 2, count: 10 }], total: 20, aired: 20, ended: true, next: null, ...edit })

const traktShow = (seasons) => ({ last_watched_at: '2026-11-01T12:00:00.000Z', show: { title: 'Game of Thrones', year: 2011, ids: { trakt: 1, tmdb: 1399 } }, seasons })
const eps = (...numbers) => numbers.map(number => ({ number, plays: 1 }))
const traktMovie = (extra = {}) => ({ plays: 2, last_watched_at: '2026-11-01T12:00:00.000Z', movie: { title: 'The Matrix', year: 1999, ids: { tmdb: 603 } }, ...extra })
const state = (edit = {}) => ({ status: 'CURRENT', explicit: false, planned: false, dropped: false, episodes: {}, last: null, all: false, score: 0, at: AT, ...edit })

test('Trakt answers', () => {
  let buckets = withTraktRows(emptyBuckets(), 'watched', 'movie', [traktMovie(), { movie: { title: 'No id', ids: {} } }])
  buckets = withTraktRows(buckets, 'watched', 'tv', [traktShow([{ number: 0, episodes: eps(1) }, { number: 1, episodes: eps(2, 1) }, { number: 2, episodes: eps(3) }])])
  buckets = withTraktRows(buckets, 'planned', 'movie', [{ listed_at: '2026-10-01T00:00:00Z', movie: { title: 'Dune', year: 2021, ids: { tmdb: 438631 } } }])
  buckets = withTraktRows(buckets, 'rated', 'tv', [{ rating: 9, show: { ids: { tmdb: 1399 } } }])
  assert.deepEqual(buckets.titles['movie-603'], { title: 'The Matrix', year: 1999 })
  const film = remoteState(buckets, 'movie-603')
  assert.equal(film.status, 'COMPLETED')
  assert.equal(remoteProgress(film, movie()), 1)
  const series = remoteState(buckets, 'tv-1399')
  assert.equal(series.status, 'CURRENT')
  assert.equal(series.score, 9)
  assert.deepEqual(series.episodes, { 1: [1, 2], 2: [3] })
  assert.equal(remoteProgress(series, show()), 13)
  assert.equal(remoteState(buckets, 'movie-438631').status, 'PLANNING')
  assert.equal(remoteState(buckets, 'movie-1'), null)
  // The whole answer replaces the one before, for its type only.
  buckets = withTraktRows(buckets, 'watched', 'movie', [])
  assert.equal(remoteState(buckets, 'movie-603'), null)
  assert.ok(remoteState(buckets, 'tv-1399'))
  assert.equal(remoteState(withTraktRows(buckets, 'dropped', 'tv', [{ hidden_at: '2026-11-02T00:00:00Z', show: { ids: { tmdb: 1399 } } }]), 'tv-1399').status, 'DROPPED')
  // Only specials watched: not started.
  assert.equal(remoteState(withTraktRows(emptyBuckets(), 'watched', 'tv', [traktShow([{ number: 0, episodes: eps(1) }])]), 'tv-1399'), null)
})

test('MDBList answers', () => {
  const ids = { tmdb: 1399 }
  let buckets = withMdblistWatched(emptyBuckets(), {
    movies: [{ last_watched_at: '2026-11-01T12:00:00Z', movie: { title: 'The Matrix', year: 1999, ids: { tmdb: 603 } } }],
    episodes: [
      { last_watched_at: '2026-11-01T12:00:00Z', episode: { season: 2, number: 1, show: { title: 'Game of Thrones', ids } } },
      { last_watched_at: '2026-11-03T12:00:00Z', episode: { season: 1, number: 10, show: { ids } } },
      { episode: { season: 1, number: 10, show: { ids } } },
      { episode: { season: 0, number: 1, show: { ids } } }
    ]
  })
  assert.deepEqual(remoteState(buckets, 'tv-1399').episodes, { 1: [10], 2: [1] })
  assert.equal(remoteState(buckets, 'tv-1399').at, Date.UTC(2026, 10, 3, 12))
  buckets = withMdblistRows(buckets, 'planned', { movies: [{ id: 661539, title: 'A Complete Unknown', release_year: 2024, watchlist_at: '2025-02-02 17:28:22.000000' }], shows: [] })
  assert.equal(remoteState(buckets, 'movie-661539').at, Date.UTC(2025, 1, 2, 17, 28, 22))
  buckets = withMdblistRows(buckets, 'rated', { movies: [{ rating: 8, movie: { ids: { tmdb: 603 } } }] })
  assert.equal(remoteState(buckets, 'movie-603').score, 8)
})

test('Simkl answers', () => {
  const rows = [
    { status: 'watching', last_watched: 'S02E03', user_rating: 7, last_watched_at: '2026-11-01T12:00:00Z', show: { title: 'Game of Thrones', year: 2011, ids: { simkl: 17465, tmdb: '1399', imdb: 'tt0944947' } } },
    { status: 'hold', last_watched: null, show: { title: 'No TMDB', ids: { simkl: 5, imdb: 'tt5' } } }
  ]
  assert.deepEqual(simklUnresolved(rows, 'tv'), ['tt5'])
  let buckets = withSimklRows(emptyBuckets(), 'tv', rows, { tt5: 'tv-55' })
  assert.equal(remoteProgress(remoteState(buckets, 'tv-1399'), show()), 13)
  assert.equal(remoteState(buckets, 'tv-1399').explicit, true)
  assert.equal(remoteState(buckets, 'tv-55').status, 'PAUSED')
  buckets = withSimklRows(buckets, 'tv', [{ ...rows[0], status: 'completed', last_watched: null, user_rating: null }])
  assert.equal(remoteProgress(remoteState(buckets, 'tv-1399'), show()), 20)
  assert.equal(remoteState(buckets, 'tv-1399').score, 0)
  buckets = withoutRemovedSimkl(buckets, { shows: [{ show: { ids: { simkl: 17465 } } }], movies: [] })
  assert.deepEqual(Object.keys(buckets.items), ['tv-1399'])
})

test('only the differences count', () => {
  const before = withTraktRows(emptyBuckets(), 'watched', 'movie', [traktMovie()])
  const same = withTraktRows(before, 'watched', 'movie', [traktMovie()])
  assert.deepEqual(changedKeys(before, same), [])
  const after = withTraktRows(before, 'watched', 'movie', [])
  assert.deepEqual(changedKeys(before, after), ['movie-603'])
  assert.deepEqual(removedKeys(before, after, ['movie-603']), ['movie-603'])
  assert.equal(suspiciousRemovals(5, 5), false)
  assert.equal(suspiciousRemovals(200, 210), true)
  assert.equal(suspiciousRemovals(20, 500), false)
})

test('first reading of a tracker', () => {
  const fresh = trackerEntry('tv-1399', { title: 'Game of Thrones', year: 2011 }, NOW)
  assert.equal(fresh.media.title.userPreferred, 'Game of Thrones')
  const entry = mergeState({ ...show(), media: fresh.media }, null, state({ episodes: { 1: [1, 2, 3] } }), { now: NOW, isNew: true })
  assert.equal(entry.status, 'CURRENT')
  assert.equal(entry.progress, 3)
  assert.equal(entry.updatedAt, AT)
  assert.equal(entry.startedAt, null) // unknown, not today
  const complete = mergeState(show(), null, state({ episodes: { 2: [10] }, score: 9 }), { now: NOW, isNew: true })
  assert.equal(complete.status, 'COMPLETED')
  assert.equal(complete.score, 9)
  assert.equal(complete.completedAt.month, 11)
  // Every episode out is watched but the show goes on.
  assert.equal(mergeState(show({ ended: false }), null, state({ episodes: { 2: [10] } }), { now: NOW, isNew: true }).status, 'CURRENT')
  // Already on the list of Tsumi: the higher progress, its own status and score.
  const local = show({ status: 'PAUSED', progress: 5, score: 6 })
  assert.equal(mergeState(local, null, state({ episodes: { 1: [3] }, score: 9 }), { now: NOW }), local)
  assert.equal(mergeState(local, null, state({ episodes: { 1: [8] } }), { now: NOW }).progress, 8)
  assert.equal(mergeState(show({ status: 'PLANNING' }), null, state({ status: 'PAUSED', explicit: true }), { now: NOW }).status, 'PAUSED')
  // Only rated.
  const rated = mergeState(movie(), null, state({ status: null, score: 7 }), { now: NOW, isNew: true })
  assert.equal(rated.status, null)
  assert.equal(rated.score, 7)
})

test('changes made on the tracker', () => {
  const before = state({ episodes: { 1: [1, 2, 3] }, score: 5 })
  const entry = show({ status: 'CURRENT', progress: 3, score: 5 })
  assert.equal(mergeState(entry, before, state({ episodes: { 1: [1, 2, 3, 4] }, score: 5 }), { now: NOW }).progress, 4)
  assert.equal(mergeState(entry, before, state({ episodes: { 1: [1, 2] }, score: 5 }), { now: NOW }).progress, 2)
  assert.equal(mergeState(entry, before, state({ episodes: { 1: [1, 2, 3] }, score: 8 }), { now: NOW }).score, 8)
  assert.equal(mergeState(entry, before, state({ episodes: { 1: [1, 2, 3] } }), { now: NOW }).score, 0)
  // Removed there: removed here, except when it went further here.
  assert.equal(mergeState(entry, before, null, { now: NOW }).status, null)
  const further = show({ status: 'CURRENT', progress: 7, score: 9 })
  assert.equal(mergeState(further, before, null, { now: NOW }), further)
  assert.equal(mergeState(movie({ status: 'PLANNING' }), state({ status: 'PLANNING', planned: true }), null, { now: NOW }).status, null)
  assert.equal(mergeState(movie({ status: 'PLANNING' }), state({ status: 'PLANNING', planned: true }), state({ status: 'COMPLETED', all: true }), { now: NOW }).progress, 1)
  // Dropped, then picked up again.
  const dropped = mergeState(entry, before, state({ status: 'DROPPED', dropped: true, episodes: { 1: [1, 2, 3] }, score: 5 }), { now: NOW })
  assert.equal(dropped.status, 'DROPPED')
  assert.equal(mergeState(dropped, state({ status: 'DROPPED', episodes: { 1: [3] } }), state({ episodes: { 1: [3] } }), { now: NOW }).status, 'CURRENT')
  // Simkl statuses are chosen: they are followed.
  const simkl = state({ explicit: true, last: [1, 3] })
  assert.equal(mergeState(entry, simkl, { ...simkl, status: 'PAUSED' }, { now: NOW }).status, 'PAUSED')
  assert.equal(mergeState(show({ status: 'PAUSED', progress: 3 }), simkl, { ...simkl, score: 4 }, { now: NOW }).status, 'PAUSED')
})

test('what Tsumi has not sent yet wins', () => {
  const before = state({ episodes: { 1: [1, 2, 3] }, score: 5 })
  const entry = show({ status: 'DROPPED', progress: 1, score: 2 })
  const pending = { at: NOW, status: true, progress: true, unwatch: true, score: true }
  assert.equal(mergeState(entry, before, state({ episodes: { 1: [1, 2, 3, 4] }, score: 9 }), { now: NOW, pending }), entry)
  // A higher progress is kept all the same.
  const ahead = mergeState(show({ status: 'CURRENT', progress: 4 }), before, state({ episodes: { 1: [6] } }), { now: NOW, pending: { at: NOW, progress: true } })
  assert.equal(ahead.progress, 6)
  // A rewatch is not touched by the history.
  const again = show({ status: 'REPEATING', progress: 2 })
  assert.equal(mergeState(again, before, state({ episodes: { 2: [1] }, score: 5 }), { now: NOW }), again)
})

test('what changed in Tsumi', () => {
  assert.deepEqual(pendingOf(null, movie({ status: 'PLANNING' }), NOW), { at: NOW, status: true })
  assert.deepEqual(pendingOf(show({ status: 'CURRENT', progress: 5 }), show({ status: 'CURRENT', progress: 3 }), NOW), { at: NOW, progress: true, unwatch: true })
  assert.deepEqual(pendingOf(movie({ status: 'COMPLETED', progress: 1 }), movie({ status: 'PLANNING' }), NOW), { at: NOW, status: true, progress: true })
  assert.equal(pendingOf(movie({ status: 'PLANNING' }), movie({ status: 'PLANNING', favourite: true }), NOW), null)
  assert.deepEqual(pendingOf(show({ status: 'COMPLETED', progress: 20 }), show({ status: 'REPEATING' }), NOW), { at: NOW, status: true })
  assert.deepEqual(pendingOf(movie({ status: 'PLANNING' }), null, NOW), { at: NOW, status: true })
  assert.deepEqual(mergePending({ at: 1, status: true, unwatch: true, progress: true }, { at: 2, progress: true }), { at: 2, status: true, progress: true, unwatch: true })
  assert.deepEqual(fullPending(movie({ status: 'PLANNING', score: 3 })), { at: 0, status: true, progress: false, score: true })
})

test('operations: nothing the tracker already knows', () => {
  const pending = { at: NOW, status: true, progress: true, score: true }
  const entry = show({ status: 'CURRENT', progress: 5, score: 8.4 })
  assert.deepEqual(operations('trakt', entry, state({ episodes: { 1: [1, 2, 3, 5] }, score: 8 }), pending), {})
  assert.deepEqual(operations('trakt', entry, state({ episodes: { 1: [1, 2] }, planned: true }), pending), { watch: [3, 4, 5], unplan: true, rate: 8 })
  // Already scrobbled out of order, and the episode in the player is left to its scrobble.
  assert.deepEqual(operations('trakt', entry, state({ episodes: { 1: [1, 2] } }), { at: NOW, progress: true }, { playing: 5 }), { watch: [3, 4] })
  assert.deepEqual(operations('trakt', movie({ status: 'PLANNING' }), null, { at: NOW, status: true }), { plan: true })
  assert.deepEqual(operations('trakt', movie({ status: 'COMPLETED', progress: 1 }), state({ status: 'PLANNING', planned: true }), pending), { watch: [1], unplan: true })
  assert.deepEqual(operations('trakt', movie({ status: 'COMPLETED', progress: 1 }), state({ status: 'COMPLETED', all: true }), pending), {})
  assert.equal(hasOperations({}), false)
})

test('operations: only the episodes of the change', () => {
  const before = show({ status: 'CURRENT', progress: 10 }) // watched on Trakt
  const after = show({ status: 'CURRENT', progress: 11 })
  const pending = pendingOf(before, after, NOW)
  assert.deepEqual(pending, { at: NOW, progress: true, from: 10 })
  assert.deepEqual(operations('mdblist', after, null, pending), { watch: [11] })
  const twice = mergePending(pending, pendingOf(after, show({ status: 'CURRENT', progress: 13 }), NOW + 1))
  assert.deepEqual(twice, { at: NOW + 1, progress: true, from: 10 })
  assert.deepEqual(mergePending(pending, { at: NOW + 1, score: true }), { at: NOW + 1, progress: true, score: true, from: 10 })
  assert.deepEqual(mergePending({ at: NOW, score: true }, pending), { at: NOW, progress: true, score: true, from: 10 })
  assert.deepEqual(mergePending({ at: NOW, score: true, attempts: 4 }, { at: NOW + 1, status: true }), { at: NOW + 1, score: true, status: true })
  // Gone back, then further: what was marked unwatched is sent again.
  const back = mergePending(pendingOf(before, show({ status: 'CURRENT', progress: 2 }), NOW), pendingOf(show({ status: 'CURRENT', progress: 2 }), show({ status: 'CURRENT', progress: 4 }), NOW))
  assert.deepEqual(operations('trakt', show({ status: 'CURRENT', progress: 4 }), state({ episodes: { 1: [1, 2, 3, 4, 5] } }), back), { unwatch: [5] })
  // "Send my library" sends everything.
  assert.deepEqual(operations('mdblist', show({ status: 'CURRENT', progress: 3 }), null, mergePending(fullPending(show({ status: 'CURRENT', progress: 3 })), pending)).watch, [1, 2, 3])
})

test('operations: the history is not erased with the list', () => {
  const watched = state({ status: 'COMPLETED', all: true, planned: true, score: 8 })
  assert.deepEqual(operations('trakt', null, watched, { at: NOW, status: true, score: true }), { unplan: true, unrate: true })
  assert.deepEqual(operations('simkl', null, state({ status: 'COMPLETED', explicit: true, all: true }), { at: NOW, status: true }), {})
  assert.deepEqual(operations('simkl', null, state({ status: 'PLANNING', explicit: true }), { at: NOW, status: true }), { remove: true })
  // A movie planned again stays watched.
  assert.deepEqual(operations('trakt', movie({ status: 'PLANNING' }), watched, { at: NOW, status: true, progress: true }), {})
  // Episodes marked unwatched are taken out.
  assert.deepEqual(operations('trakt', show({ status: 'CURRENT', progress: 2 }), state({ episodes: { 1: [1, 2, 3], 2: [1] } }), { at: NOW, progress: true, unwatch: true }), { unwatch: [3, 11] })
  assert.deepEqual(operations('simkl', show({ status: 'CURRENT', progress: 2 }), state({ explicit: true, last: [1, 4] }), { at: NOW, progress: true, unwatch: true }), { unwatch: [3, 4] })
  // Nothing is sent when a rewatch starts.
  assert.deepEqual(operations('trakt', show({ status: 'REPEATING' }), state({ episodes: { 2: [10] } }), { at: NOW, status: true }), {})
})

test('operations: dropped and Simkl lists', () => {
  const pending = { at: NOW, status: true }
  assert.deepEqual(operations('trakt', show({ status: 'DROPPED' }), null, pending), { drop: true })
  assert.deepEqual(operations('mdblist', show({ status: 'DROPPED' }), null, pending), {}) // not in its history
  assert.deepEqual(operations('mdblist', show({ status: 'DROPPED', progress: 2 }), state({ episodes: { 1: [2] } }), pending), { drop: true })
  assert.deepEqual(operations('trakt', show({ status: 'CURRENT' }), state({ status: 'DROPPED', dropped: true }), pending), { undrop: true })
  assert.deepEqual(operations('trakt', movie({ status: 'DROPPED' }), null, pending), {})
  assert.deepEqual(operations('simkl', show({ status: 'PAUSED' }), null, pending), { to: 'hold' })
  assert.deepEqual(operations('simkl', movie({ status: 'PAUSED' }), null, pending), {})
  assert.deepEqual(operations('simkl', movie({ status: 'CURRENT' }), null, pending), {}) // Simkl would complete it
  assert.deepEqual(operations('simkl', show({ status: 'CURRENT', progress: 2 }), null, { ...pending, progress: true }), { watch: [1, 2], to: 'watching' })
})

const change = (edit) => ({ key: 'tv-1399', type: 'tv', id: 1399, at: ISO, watch: [], unwatch: [], ops: {}, ...edit })

test('requests of Trakt and MDBList', () => {
  const list = [
    change({ ops: { watch: [10, 11], unplan: true }, watch: [{ season: 1, number: 10 }, { season: 2, number: 1 }] }),
    change({ key: 'movie-603', type: 'movie', id: 603, ops: { watch: [1], rate: 8 } }),
    change({ key: 'movie-9', type: 'movie', id: 9, ops: { plan: true } })
  ]
  const trakt = requestsFor('trakt', list)
  assert.deepEqual(trakt.map(request => request.path), ['/sync/history', '/sync/watchlist', '/sync/watchlist/remove', '/sync/ratings'])
  assert.deepEqual(trakt[0].body, {
    movies: [{ ids: { tmdb: 603 }, watched_at: ISO }],
    shows: [{ ids: { tmdb: 1399 }, seasons: [{ number: 1, episodes: [{ number: 10, watched_at: ISO }] }, { number: 2, episodes: [{ number: 1, watched_at: ISO }] }] }]
  })
  assert.deepEqual(trakt[1].body, { movies: [{ ids: { tmdb: 9 } }] })
  assert.deepEqual(trakt[3].body, { movies: [{ ids: { tmdb: 603 }, rating: 8 }] })
  const mdblist = requestsFor('mdblist', list)
  assert.deepEqual(mdblist.map(request => request.path), ['/sync/watched', '/watchlist/items/add', '/watchlist/items/remove', '/sync/ratings'])
  assert.deepEqual(mdblist[1].body, { movies: [{ tmdb: 9 }] })
  assert.deepEqual(mdblist[2].body, { shows: [{ tmdb: 1399 }] })
  const many = requestsFor('trakt', Array.from({ length: 150 }, (_, i) => change({ key: `movie-${i + 1}`, type: 'movie', id: i + 1, ops: { plan: true } })))
  assert.deepEqual(many.map(request => request.body.movies.length), [100, 50])
})

test('requests of Simkl', () => {
  const requests = requestsFor('simkl', [
    change({ ops: { watch: [3], to: 'watching' }, watch: [{ season: 1, number: 3 }] }),
    change({ key: 'tv-2', id: 2, ops: { to: 'completed', watch: [1, 2] }, watch: [{ season: 1, number: 1 }, { season: 1, number: 2 }] }),
    change({ key: 'tv-3', id: 3, ops: { to: 'hold' } }),
    change({ key: 'movie-603', type: 'movie', id: 603, ops: { watch: [1], to: 'completed' } }),
    change({ key: 'movie-9', type: 'movie', id: 9, ops: { remove: true } })
  ])
  assert.deepEqual(requests.map(request => request.path), ['/sync/history', '/sync/add-to-list', '/sync/history/remove'])
  assert.deepEqual(requests[0].body, {
    movies: [{ ids: { tmdb: '603' }, watched_at: ISO, status: 'completed' }],
    shows: [
      { ids: { tmdb: '1399' }, watched_at: ISO, status: 'watching', seasons: [{ number: 1, episodes: [{ number: 3, watched_at: ISO }] }] },
      { ids: { tmdb: '2' }, watched_at: ISO, status: 'completed' }
    ]
  })
  assert.deepEqual(requests[1].body, { shows: [{ ids: { tmdb: '3' }, to: 'hold' }] })
  assert.deepEqual(requests[2].body, { movies: [{ ids: { tmdb: '9' } }] })
})

test('nothing is sent twice, nor read back as a change', () => {
  for (const tracker of /** @type {const} */ (['trakt', 'mdblist', 'simkl'])) {
    const entry = show({ status: 'CURRENT', progress: 12, score: 8 })
    const pending = { at: NOW, status: true, progress: true, score: true }
    const ops = operations(tracker, entry, null, pending)
    const sent = change({ ops, watch: ops.watch.map(episode => (episode <= 10 ? { season: 1, number: episode } : { season: 2, number: episode - 10 })) })
    let buckets = emptyBuckets()
    for (const request of requestsFor(tracker, [sent])) buckets = withSent(buckets, tracker, [sent], request.kind, NOW)
    const after = remoteState(buckets, 'tv-1399')
    assert.equal(remoteProgress(after, entry), 12, tracker)
    assert.deepEqual(operations(tracker, entry, after, pending), {}, tracker)
    assert.equal(mergeState(entry, null, after, { now: NOW }), entry, tracker)
  }
  const planned = withSent(emptyBuckets(), 'trakt', [change({ key: 'movie-9', type: 'movie', id: 9, ops: { plan: true } })], 'plan', NOW)
  assert.equal(remoteState(planned, 'movie-9').status, 'PLANNING')
  assert.equal(remoteState(withSent(planned, 'trakt', [change({ key: 'movie-9', type: 'movie', id: 9, ops: { unplan: true } })], 'unplan', NOW), 'movie-9'), null)
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
