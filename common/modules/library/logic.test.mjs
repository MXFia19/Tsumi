// Movies & series library rules. Run with: node common/modules/library/logic.test.mjs
import assert from 'node:assert/strict'
import { libraryKey, parseKey, createEntry, isEmpty, tmdbInfo, absoluteEpisode, seasonEpisode, applyEdit, applyWatched, applyProgress, applyRewatch, nextEpisode, isUpToDate, withInfo, listEntryOf, withLibrary, mediaOf, sortEntries, filterEntries, continueWatching, upcomingEpisodes, libraryStats, listName, sanitizeEntry, newEpisodes, needsInfo, episodeLabel, leftLabel, dayLabel, upcomingLabel } from './logic.js'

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

const NOW = new Date(2026, 11, 15, 12).getTime()
const TODAY = { year: 2026, month: 12, day: 15 }
const movie = (edit = {}) => ({ ...createEntry('movie-603', { id: 'tmdb-603', format: 'MOVIE', title: { userPreferred: 'The Matrix' }, duration: 136 }, NOW), ...edit })
const show = (edit = {}) => ({ ...createEntry('tv-1399', { id: 'tmdb-1399', format: 'TV', title: { userPreferred: 'Game of Thrones' }, duration: 60 }, NOW), seasons: [{ season: 1, count: 10 }, { season: 2, count: 10 }], total: 20, aired: 20, ended: true, next: null, ...edit })

test('keys keep movies and shows of the same TMDB id apart', () => {
  assert.equal(libraryKey({ id: 'tmdb-603', idTmdb: 603, isTmdb: true, format: 'MOVIE' }), 'movie-603')
  assert.equal(libraryKey({ id: 'tmdb-603', format: 'TV' }), 'tv-603')
  assert.equal(libraryKey({ id: 16498, idTmdb: 1429, isTmdb: true, format: 'TV' }), null) // an anime
  assert.equal(libraryKey({ id: 'tmdb-603' }), null)
  assert.equal(libraryKey({ id: 'tmdb-abc', format: 'TV' }), null)
  assert.equal(libraryKey(null), null)
  assert.deepEqual(parseKey('tv-1399'), { type: 'tv', id: 1399 })
  assert.equal(parseKey('anime-1'), null)
})

test('episode counts of TMDB: season 0 out, what is already aired, the next episode', () => {
  const info = tmdbInfo({
    status: 'Returning Series',
    number_of_episodes: 25,
    seasons: [{ season_number: 0, episode_count: 5 }, { season_number: 1, episode_count: 10 }, { season_number: 2, episode_count: 8 }],
    last_episode_to_air: { season_number: 2, episode_number: 3 },
    next_episode_to_air: { season_number: 2, episode_number: 4, air_date: '2026-12-20' }
  })
  assert.deepEqual(info, { seasons: [{ season: 1, count: 10 }, { season: 2, count: 8 }], total: 18, aired: 13, ended: false, next: { episode: 14, season: 2, number: 4, date: '2026-12-20' } })
  const ended = tmdbInfo({ status: 'FINISHED', episodes: 20, seasons: [{ season_number: 1, episode_count: 20 }], last_episode_to_air: { season_number: 1, episode_number: 20 } })
  assert.equal(ended.ended, true)
  assert.equal(ended.aired, 20)
  assert.equal(ended.next, null)
  assert.deepEqual(tmdbInfo(null), { seasons: [], total: 0, aired: 0, ended: false, next: null })
})

test('season and episode numbers to absolute ones and back', () => {
  const seasons = [{ season: 1, count: 61 }, { season: 2, count: 16 }]
  assert.equal(absoluteEpisode(seasons, 1, 5), 5)
  assert.equal(absoluteEpisode(seasons, 2, 3), 64)
  assert.equal(absoluteEpisode(seasons, 2, 62), 62) // numbering that goes on from season 1
  assert.equal(absoluteEpisode(seasons, 2, 99), 77)
  assert.equal(absoluteEpisode(seasons, 3, 1), 0)
  assert.deepEqual(seasonEpisode(seasons, 64), { season: 2, number: 3 })
  assert.equal(seasonEpisode(seasons, 78), null)
  assert.equal(seasonEpisode(seasons, 0), null)
})

test('the list editor', () => {
  const planned = applyEdit(movie(), { status: 'PLANNING' }, NOW)
  assert.equal(planned.status, 'PLANNING')
  assert.equal(planned.progress, 0)
  assert.equal(planned.startedAt, null)
  const seen = applyEdit(planned, { status: 'COMPLETED', score: 8 }, NOW)
  assert.equal(seen.progress, 1)
  assert.equal(seen.score, 8)
  assert.deepEqual(seen.completedAt, TODAY)
  const completed = applyEdit(show(), { status: 'COMPLETED' }, NOW)
  assert.equal(completed.progress, 20)
  const back = applyEdit(completed, { status: 'CURRENT', progress: 12 }, NOW)
  assert.equal(back.completedAt, null)
  assert.equal(back.progress, 12)
  assert.equal(applyEdit(show(), { status: 'CURRENT', progress: 99 }, NOW).progress, 20)
  assert.equal(applyEdit(show({ total: 0 }), { status: 'CURRENT', progress: 99 }, NOW).progress, 99)
  const removed = applyEdit({ ...seen, favourite: true, score: 0 }, { status: null }, NOW)
  assert.equal(removed.status, null)
  assert.equal(removed.progress, 0)
  assert.equal(isEmpty(removed), false) // still a favourite
  assert.equal(isEmpty(applyEdit(planned, { status: null }, NOW)), true)
})

test('watching in the player', () => {
  const started = applyWatched(show(), 1, NOW)
  assert.equal(started.status, 'CURRENT')
  assert.equal(started.progress, 1)
  assert.deepEqual(started.startedAt, TODAY)
  assert.equal(applyWatched(show({ status: 'CURRENT', progress: 5 }), 3, NOW).progress, 5) // an older episode again
  assert.equal(applyWatched(show({ status: 'PLANNING' }), 2, NOW).status, 'CURRENT')
  assert.equal(applyWatched(show({ status: 'DROPPED', progress: 4 }), 5, NOW).status, 'CURRENT')
  const finished = applyWatched(show({ status: 'CURRENT', progress: 19 }), 20, NOW)
  assert.equal(finished.status, 'COMPLETED')
  assert.deepEqual(finished.completedAt, TODAY)
  // Still running: waiting for the next season is not "completed".
  assert.equal(applyWatched(show({ status: 'CURRENT', progress: 19, ended: false }), 20, NOW).status, 'CURRENT')
  // A completed show that came back.
  assert.equal(applyWatched(show({ status: 'COMPLETED', progress: 20, total: 30, ended: false }), 21, NOW).status, 'CURRENT')
  const entry = show({ status: 'COMPLETED', progress: 20 })
  assert.equal(applyWatched(entry, 4, NOW), entry)
  assert.equal(applyWatched(entry, 0, NOW), entry)
  const film = applyWatched(movie({ status: 'PLANNING' }), 1, NOW)
  assert.equal(film.status, 'COMPLETED')
  assert.deepEqual(film.startedAt, TODAY)
})

test('rewatching', () => {
  const again = applyRewatch(movie({ status: 'COMPLETED', progress: 1, completedAt: { year: 2020, month: 1, day: 2 } }), NOW)
  assert.equal(again.status, 'REPEATING')
  assert.equal(again.progress, 0)
  const done = applyWatched(again, 1, NOW)
  assert.equal(done.status, 'COMPLETED')
  assert.equal(done.repeat, 1)
  const series = applyWatched(applyRewatch(show({ status: 'COMPLETED', progress: 20 }), NOW), 3, NOW)
  assert.equal(series.status, 'REPEATING')
  assert.equal(series.progress, 3)
  assert.equal(applyWatched(series, 20, NOW).repeat, 1)
})

test('marking episodes watched and unwatched', () => {
  assert.equal(applyProgress(show(), 12, NOW).progress, 12)
  assert.equal(applyProgress(show(), 20, NOW).status, 'COMPLETED')
  const lowered = applyProgress(show({ status: 'COMPLETED', progress: 20, completedAt: TODAY }), 7, NOW)
  assert.equal(lowered.status, 'CURRENT')
  assert.equal(lowered.progress, 7)
  assert.equal(lowered.completedAt, null)
  assert.equal(applyProgress(show({ status: 'PAUSED', progress: 5 }), 2, NOW).status, 'PAUSED')
})

test('what to play next', () => {
  assert.equal(nextEpisode(null), 1)
  assert.equal(nextEpisode(movie({ status: 'COMPLETED', progress: 1 })), 1)
  assert.equal(nextEpisode(show({ status: 'CURRENT', progress: 4 })), 5)
  assert.equal(nextEpisode(show({ status: 'CURRENT', progress: 13, aired: 13 })), 13) // the next one is not out
  assert.equal(nextEpisode(show({ status: 'COMPLETED', progress: 20 })), 1)
  assert.equal(nextEpisode(show({ status: 'CURRENT', progress: 4, total: 0, aired: 0 })), 5)
})

test('continue watching leaves out the shows waiting for an episode', () => {
  const waiting = show({ status: 'CURRENT', progress: 13, aired: 13, ended: false, next: { episode: 14, season: 2, number: 4, date: '2026-12-20' } })
  assert.equal(isUpToDate(waiting), true)
  const list = [waiting, show({ key: 'tv-2', status: 'CURRENT', progress: 2 }), movie({ status: 'PLANNING' }), movie({ key: 'movie-2', status: 'CURRENT' })]
  assert.deepEqual(continueWatching(list).map(entry => entry.key), ['tv-2', 'movie-2'])
  assert.deepEqual(upcomingEpisodes(list, '2026-12-15').map(entry => entry.key), ['tv-1399'])
  assert.deepEqual(upcomingEpisodes(list, '2026-12-21'), [])
})

test('new counts of TMDB', () => {
  const entry = withInfo(show({ status: 'CURRENT', progress: 20 }), { seasons: [{ season: 1, count: 30 }], total: 30, aired: 25, ended: false, next: null }, NOW)
  assert.equal(entry.total, 30)
  assert.equal(entry.media.episodes, 30)
  assert.equal(entry.media.status, 'RELEASING')
  assert.equal(entry.infoAt, NOW)
  assert.equal(isUpToDate(entry), false)
})

test('a show that ended or came back', () => {
  const info = { seasons: [{ season: 1, count: 20 }], total: 20, aired: 20, ended: true, next: null }
  const done = withInfo(show({ status: 'CURRENT', progress: 20, ended: false, infoAt: NOW }), info, NOW)
  assert.equal(done.status, 'COMPLETED')
  assert.deepEqual(done.completedAt, TODAY)
  assert.equal(withInfo(show({ status: 'PAUSED', progress: 20 }), info, NOW).status, 'PAUSED')
  const more = { ...info, total: 30, aired: 22, ended: false }
  const back = show({ status: 'COMPLETED', progress: 20, infoAt: NOW })
  assert.equal(newEpisodes(back, more), 2)
  assert.equal(withInfo(back, more, NOW).status, 'CURRENT')
  assert.equal(withInfo(show({ status: 'COMPLETED', progress: 20 }), more, NOW).status, 'COMPLETED') // first reading: nothing new
  assert.equal(newEpisodes(show({ infoAt: NOW, progress: 22 }), more), 0)
})

test('when TMDB is read again', () => {
  const HOUR = 60 * 60 * 1000
  assert.equal(needsInfo(show(), NOW, '2026-12-15'), true)
  assert.equal(needsInfo(show({ infoAt: NOW - 20 * HOUR }), NOW, '2026-12-15'), false)
  assert.equal(needsInfo(show({ ended: false, infoAt: NOW - 20 * HOUR }), NOW, '2026-12-15'), true)
  const due = { episode: 21, season: 3, number: 1, date: '2026-12-15' }
  assert.equal(needsInfo(show({ ended: false, infoAt: NOW - 2 * HOUR, next: due }), NOW, '2026-12-15'), true)
  assert.equal(needsInfo(show({ ended: false, infoAt: NOW - 2 * HOUR, next: due }), NOW, '2026-12-14'), false)
  assert.equal(needsInfo(movie({ media: { coverImage: { extraLarge: 'x' }, duration: 100 } }), NOW, '2026-12-15'), false)
  assert.equal(needsInfo(movie(), NOW, '2026-12-15'), true)
  assert.equal(needsInfo(movie({ infoAt: NOW }), NOW, '2026-12-15'), false)
})

test('media with their library data', () => {
  const entries = { 'tv-1399': show({ status: 'CURRENT', progress: 3, score: 9, lists: ['Family'], favourite: true }) }
  const media = { id: 'tmdb-1399', idTmdb: 1399, isTmdb: true, format: 'TV', episodes: null }
  const filled = withLibrary(media, entries)
  assert.equal(filled.mediaListEntry.progress, 3)
  assert.equal(filled.mediaListEntry.score, 9)
  assert.equal(filled.episodes, 20)
  assert.equal(filled.isFavourite, true)
  assert.equal(withLibrary(filled, entries), filled)
  assert.equal(withLibrary(filled, {}).mediaListEntry, null)
  const other = { ...media, format: 'MOVIE' } // the movie of the same id
  assert.equal(withLibrary(other, entries), other)
  const anime = { id: 1, mediaListEntry: { progress: 2 } }
  assert.equal(withLibrary(anime, entries), anime)
  assert.equal(listEntryOf(movie({ favourite: true })), null)
  const card = mediaOf(entries['tv-1399'])
  assert.equal(card.id, 'tmdb-1399')
  assert.deepEqual(card.genres, [])
  assert.equal(card.mediaListEntry.status, 'CURRENT')
})

test('sorting and filtering', () => {
  const list = [
    movie({ status: 'COMPLETED', score: 7, updatedAt: 3, addedAt: 1 }),
    show({ status: 'CURRENT', score: 9, updatedAt: 2, addedAt: 2, lists: ['Family'] }),
    movie({ key: 'movie-9', status: 'PLANNING', updatedAt: 1, addedAt: 3, favourite: true, media: { title: { userPreferred: 'Amélie', native: 'Le Fabuleux Destin' } } })
  ]
  const keys = (entries) => entries.map(entry => entry.key)
  assert.deepEqual(keys(sortEntries(list, 'TITLE_ROMAJI')), ['movie-9', 'tv-1399', 'movie-603'])
  assert.deepEqual(keys(sortEntries(list, 'USER_SCORE_DESC')), ['tv-1399', 'movie-603', 'movie-9'])
  assert.deepEqual(keys(sortEntries(list, 'ADDED_TIME_DESC')), ['movie-9', 'tv-1399', 'movie-603'])
  assert.deepEqual(keys(sortEntries(list, 'N/A')), ['movie-603', 'tv-1399', 'movie-9'])
  assert.deepEqual(keys(filterEntries(list, { type: 'movie' })), ['movie-603', 'movie-9'])
  assert.deepEqual(keys(filterEntries(list, { status: ['CURRENT', 'PLANNING'] })), ['tv-1399', 'movie-9'])
  assert.deepEqual(keys(filterEntries(list, { favourite: true })), ['movie-9'])
  assert.deepEqual(keys(filterEntries(list, { list: 'Family' })), ['tv-1399'])
  assert.deepEqual(keys(filterEntries(list, { search: 'amelie' })), ['movie-9'])
  assert.deepEqual(keys(filterEntries(list, { search: 'destin fabuleux' })), ['movie-9'])
  assert.equal(filterEntries(list).length, 3)
})

test('statistics', () => {
  const stats = libraryStats([
    movie({ status: 'COMPLETED', progress: 1, repeat: 1, score: 8 }),
    movie({ key: 'movie-2', status: 'PLANNING' }),
    show({ status: 'CURRENT', progress: 3, score: 9 }),
    show({ key: 'tv-2', status: 'REPEATING', progress: 2 })
  ])
  assert.equal(stats.total, 4)
  assert.equal(stats.counts.PLANNING, 1)
  assert.equal(stats.movies, 1)
  assert.equal(stats.episodes, 25)
  assert.equal(stats.minutes, 2 * 136 + 25 * 60)
  assert.equal(stats.meanScore, 8.5)
  assert.equal(libraryStats([]).meanScore, 0)
})

test('texts of the cards', () => {
  assert.equal(episodeLabel(show(), 13), 'S2 E3')
  assert.equal(episodeLabel(show({ seasons: [] }), 13), 'Episode 13')
  assert.equal(leftLabel(show({ status: 'CURRENT', progress: 12 })), 'S2 E3 · 8 left')
  assert.equal(leftLabel(show({ status: 'CURRENT', progress: 19 })), 'S2 E10')
  assert.equal(leftLabel(movie({ status: 'CURRENT' })), '')
  assert.equal(dayLabel('2026-12-15', '2026-12-15'), 'Today')
  assert.equal(dayLabel('2027-01-01', '2026-12-31'), 'Tomorrow')
  assert.equal(dayLabel('2026-12-20', '2026-12-15'), 'Dec 20')
  assert.equal(dayLabel('2027-01-03', '2026-12-15'), 'Jan 3, 2027')
  assert.equal(upcomingLabel(show({ next: { episode: 21, season: 3, number: 1, date: '2026-12-16' } }), '2026-12-15'), 'S3 E1 · Tomorrow')
  assert.equal(upcomingLabel(show({ next: { episode: 21, season: 3, number: 1, date: '2026-12-14' } }), '2026-12-15'), '')
  assert.equal(upcomingLabel(movie({ next: { episode: 1, season: 0, number: 0, date: '2026-12-20' } }), '2026-12-15'), 'Dec 20')
  assert.equal(upcomingLabel(movie(), '2026-12-15'), '')
})

test('custom list names', () => {
  assert.equal(listName('  Movie   night ', []), 'Movie night')
  assert.equal(listName('family', ['Family']), '')
  assert.equal(listName('   ', []), '')
  assert.equal(listName('x'.repeat(99), []).length, 60)
})

test('entries read from a file', () => {
  const entry = sanitizeEntry({ key: 'tv-5', status: 'CURRENT', progress: '4', score: 40, lists: ['A', 'A', 3], addedAt: NOW + 999, media: { title: { userPreferred: 'X' }, mediaListEntry: {} } }, NOW)
  assert.equal(entry.progress, 4)
  assert.equal(entry.score, 10)
  assert.deepEqual(entry.lists, ['A'])
  assert.equal(entry.addedAt, NOW)
  assert.equal(entry.media.mediaListEntry, undefined)
  assert.equal(sanitizeEntry({ key: 'nope', status: 'CURRENT' }, NOW), null)
  assert.equal(sanitizeEntry({ key: 'tv-5', status: 'WHAT' }, NOW), null)
  assert.equal(sanitizeEntry(null, NOW), null)
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
