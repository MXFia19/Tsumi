// Helpers of the Seanime and Nuvio adapters (providerutils.js). Run with:
//   node common/modules/providers/providerutils.test.mjs
import assert from 'node:assert/strict'
import {
  encodeProviderRef, decodeProviderRef, isSeanimeManifest, seanimeProblem, normalizeSeanimeManifest, seasonSynonyms,
  seanimeMedia, seanimeQueries, seanimeYear, seanimeResults, seanimeEpisodes, qualityRank, pickProviderSubtitle,
  seanimeStreams, applyStoreChanges, isNuvioManifest, nuvioManifestUrl, nuvioCodeUrl, normalizeNuvioType, nuvioScrapers,
  normalizeNuvioManifest, nuvioScrapersFor, nuvioMediaType, nuvioStreamTitle, nuvioStreams, eachLimited, DESKTOP_PLATFORMS,
  aniZipMediaIds, shownNuvioScrapers
} from './providerutils.js'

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

const anilist = {
  id: 21,
  idMal: 21,
  format: 'TV',
  status: 'RELEASING',
  episodes: null,
  seasonYear: 1999,
  isAdult: false,
  title: { romaji: 'ONE PIECE', english: 'One Piece', userPreferred: 'ONE PIECE' },
  synonyms: ['OP', 'One Piece Season 2', 'ワンピース', '2nd Season'],
  startDate: { year: 1999, month: 10, day: 20 },
  coverImage: { extraLarge: 'https://img/op.jpg' }
}

await test('references round trip and refuse another kind', () => {
  const href = encodeProviderRef('seanime', { id: 'a/b', dub: false })
  assert.equal(href, 'seanime:{"id":"a/b","dub":false}')
  assert.deepEqual(decodeProviderRef('seanime', href), { id: 'a/b', dub: false })
  assert.throws(() => decodeProviderRef('nuvio', href), /Not a nuvio reference/)
})

await test('Seanime manifests: detection, unsupported kinds, normalized manifest', () => {
  const manifest = { id: 'pahe', name: 'Pahe', version: '0.1.0', type: 'onlinestream-provider', language: 'typescript', lang: 'en', payloadURI: 'https://x/p.ts', icon: 'https://x/i.png', author: 'me' }
  assert.equal(isSeanimeManifest(manifest), true)
  assert.equal(isSeanimeManifest({ id: 'x', resources: [] }), false)
  assert.equal(isSeanimeManifest({ sourceName: 'S', scriptUrl: 'https://x/s.js' }), false)
  assert.equal(seanimeProblem(manifest), null)
  assert.match(seanimeProblem({ ...manifest, type: 'anime-torrent-provider' }), /online streaming providers only \(this extension is a anime-torrent-provider\)/)
  assert.match(seanimeProblem({ ...manifest, language: 'go' }), /written in go cannot run/)
  assert.deepEqual(normalizeSeanimeManifest(manifest), { sourceName: 'Pahe', iconUrl: 'https://x/i.png', version: '0.1.0', description: '', author: 'me', language: 'en', streamType: 'Seanime', seanimeId: 'pahe' })
})

await test('Seanime media: AniList entry, season synonyms only, TMDB title as a bare media', () => {
  assert.deepEqual(seasonSynonyms(anilist.synonyms), ['One Piece Season 2', '2nd Season'])
  assert.deepEqual(seanimeMedia(anilist, 'ONE PIECE'), {
    id: 21,
    idMal: 21,
    status: 'RELEASING',
    format: 'TV',
    englishTitle: 'One Piece',
    romajiTitle: 'ONE PIECE',
    episodeCount: -1,
    synonyms: ['One Piece Season 2', '2nd Season'],
    isAdult: false,
    startDate: { year: 1999, month: 10, day: 20 }
  })
  assert.deepEqual(seanimeMedia({ id: 'tmdb-1399', isTmdb: true }, 'Game of Thrones'), { id: 0, episodeCount: -1, synonyms: [], isAdult: false, englishTitle: 'Game of Thrones', romajiTitle: 'Game of Thrones' })
  // The same title in another case is searched once.
  assert.deepEqual(seanimeQueries(anilist, 'ONE PIECE'), ['ONE PIECE'])
  assert.deepEqual(seanimeQueries({ ...anilist, title: { romaji: 'Shingeki no Kyojin', english: 'Attack on Titan' } }, 'Attack on Titan'), ['Shingeki no Kyojin', 'Attack on Titan'])
  assert.deepEqual(seanimeQueries(null, ' Dune '), ['Dune'])
  assert.equal(seanimeYear(anilist), 1999)
  assert.equal(seanimeYear(null), 0)
})

await test('Seanime results and episodes', () => {
  const results = seanimeResults([[{ id: 1, title: 'One Piece', subOrDub: 'sub' }, { id: '2', title: 'One Piece', subOrDub: 'dub' }], [{ id: '1', title: 'dup' }, { title: 'no id' }]], 'img')
  assert.deepEqual(results, [
    { title: 'One Piece', image: 'img', href: 'seanime:{"id":"1","dub":false}' },
    { title: 'One Piece (Dub)', image: 'img', href: 'seanime:{"id":"2","dub":true}' }
  ])
  const episodes = seanimeEpisodes([{ id: 'e2', number: 2, url: 'u2' }, { id: 'e1', number: 1, url: 'u1', title: 'Romance Dawn' }, { id: 'sp', number: 1.5 }, { id: 'dup', number: 1 }], 'pahe')
  assert.deepEqual(episodes.map(episode => [episode.number, episode.title]), [[1, 'Romance Dawn'], [2, '']])
  assert.deepEqual(decodeProviderRef('seanime', episodes[0].href), { episode: { id: 'e1', number: 1, url: 'u1', title: 'Romance Dawn', provider: 'pahe' } })
})

await test('Seanime streams: server order, best quality first, subtitles', () => {
  assert.ok(qualityRank('auto') > qualityRank('1080p'))
  assert.ok(qualityRank('1080p') > qualityRank('720p'))
  assert.equal(qualityRank('4K'), 2160)
  assert.equal(qualityRank('unknown'), 0)
  const answers = [
    {
      name: 'kwik',
      server: {
        server: 'kwik',
        headers: { Referer: 'https://kwik/' },
        videoSources: [
          { url: 'https://a/360.m3u8', quality: '360p', subtitles: [] },
          { url: 'https://a/1080.m3u8', quality: '1080p', subtitles: [{ url: 'https://s/fr.vtt', language: 'French' }, { url: 'https://s/en.vtt', language: 'English', isDefault: true }] },
          { url: 'magnet:?xt', quality: '2160p' }
        ]
      }
    },
    { name: 'backup', error: 'down' },
    { name: 'other', server: { videoSources: [{ url: 'https://a/1080.m3u8', quality: '1080p' }, { url: 'https://b/x.mp4', quality: '' }] } }
  ]
  const none = seanimeStreams(answers, () => null)
  assert.deepEqual(none.streams, [
    { title: 'kwik · 1080p', streamUrl: 'https://a/1080.m3u8', headers: { Referer: 'https://kwik/' } },
    { title: 'kwik · 360p', streamUrl: 'https://a/360.m3u8', headers: { Referer: 'https://kwik/' } },
    { title: 'other', streamUrl: 'https://b/x.mp4', headers: {} }
  ])
  assert.equal(none.subtitles, 'https://s/en.vtt')
  const french = seanimeStreams(answers, list => list.find(sub => sub.lang === 'French')?.url || null)
  assert.equal(french.subtitles, 'https://s/fr.vtt')
  assert.equal(pickProviderSubtitle([{ url: 'https://s/1.vtt' }, { url: 'https://s/2.vtt' }]), 'https://s/1.vtt')
  assert.equal(pickProviderSubtitle([{ url: 'data:x' }]), null)
})

await test('$store changes are merged into the kept store', () => {
  const store = { a: 1, b: 2 }
  applyStoreChanges(store, { set: { c: 3, a: 4 }, removed: ['b'], cleared: false })
  assert.deepEqual(store, { a: 4, c: 3 })
  applyStoreChanges(store, { set: { d: 1 }, removed: [], cleared: true })
  assert.deepEqual(store, { d: 1 })
  assert.equal(applyStoreChanges(store, undefined), store)
})

const repository = {
  name: 'Repo',
  version: '1.2.0',
  scrapers: [
    { id: 'a', name: 'Alpha', filename: 'providers/a.js', supportedTypes: ['movie', 'tv'] },
    { id: 'b', name: 'Beta', filename: '/providers/b.js', supportedTypes: ['series'], disabledPlatforms: ['ios'] },
    { id: 'c', name: 'Gamma', filename: 'c.js', enabled: false },
    { id: 'd', name: 'Delta', filename: 'd.js', supportedPlatforms: ['android'] },
    { id: 'e', name: 'Epsilon', filename: 'https://cdn.example/e.js', supportedTypes: ['movie'], supportedPlatforms: ['desktop', 'ios'] },
    { id: 'a', name: 'Duplicate', filename: 'dup.js' },
    { name: 'No id', filename: 'x.js' }
  ]
}

await test('Nuvio manifests: detection, manifest.json added, code addresses', () => {
  assert.equal(isNuvioManifest(repository), true)
  assert.equal(isNuvioManifest({ name: 'x' }), false)
  assert.equal(nuvioManifestUrl('https://raw.example/user/repo/refs/heads/main/'), 'https://raw.example/user/repo/refs/heads/main/manifest.json')
  assert.equal(nuvioManifestUrl('https://repo.example/path?token=1'), 'https://repo.example/path/manifest.json?token=1')
  assert.equal(nuvioManifestUrl('https://repo.example/manifest.json'), null)
  assert.equal(nuvioCodeUrl('providers/a.js', 'https://repo.example/main/manifest.json'), 'https://repo.example/main/providers/a.js')
  assert.equal(nuvioCodeUrl('/providers/b.js', 'https://repo.example/main/manifest.json?x=1'), 'https://repo.example/main/providers/b.js')
  assert.equal(nuvioCodeUrl('a.js', 'https://repo.example/main/repo.json'), 'https://repo.example/main/a.js')
  assert.equal(nuvioCodeUrl('https://cdn.example/e.js', 'https://repo.example/manifest.json'), 'https://cdn.example/e.js')
})

await test('Nuvio providers: per platform, enabled by the repository, one per id', () => {
  assert.deepEqual(nuvioScrapers(repository, DESKTOP_PLATFORMS).map(scraper => scraper.id), ['a', 'b', 'e'])
  assert.deepEqual(nuvioScrapers(repository, ['ios']).map(scraper => scraper.id), ['a', 'e'])
  const normalized = normalizeNuvioManifest(repository, DESKTOP_PLATFORMS)
  assert.equal(normalized.sourceName, 'Repo')
  assert.equal(normalized.streamType, 'Nuvio')
  assert.deepEqual(normalized.nuvioScrapers[0], { id: 'a', name: 'Alpha', version: '', description: '', filename: 'providers/a.js', supportedTypes: ['movie', 'tv'] })
  assert.equal(normalizeNuvioType('Series'), 'tv')
  assert.equal(normalizeNuvioType('movie'), 'movie')
  const scrapers = normalized.nuvioScrapers
  assert.deepEqual(nuvioScrapersFor(scrapers, 'tv').map(scraper => scraper.id), ['a', 'b'])
  assert.deepEqual(nuvioScrapersFor(scrapers, 'movie', ['a']).map(scraper => scraper.id), ['e'])
  assert.equal(nuvioMediaType(scrapers[1], 'tv', 1, 2), 'series')
  assert.equal(nuvioMediaType(scrapers[0], 'tv', 1, 2), 'tv')
  assert.equal(nuvioMediaType(scrapers[0], 'movie', null, null), 'movie')
})

await test('Nuvio streams: titles, http(s) only, each link once, subtitles in the preferred language', () => {
  assert.equal(nuvioStreamTitle('Alpha', { name: 'Alpha 1080p', title: 'Movie.2020.1080p.mkv\n💾 2 GB', quality: '1080p', size: '2 GB' }), 'Alpha · Alpha 1080p · Movie.2020.1080p.mkv · 2 GB')
  assert.equal(nuvioStreamTitle('Beta', { title: 'Server 1' }), 'Beta · Server 1')
  const answers = [
    { scraper: { name: 'Alpha' }, streams: [{ name: 'A', url: 'https://a/1.m3u8', headers: { Referer: 'https://a/' }, subtitles: [{ url: 'https://s/en.vtt', language: 'en' }] }, { url: 'magnet:?xt=1' }, { infoHash: 'abc' }] },
    { scraper: { name: 'Beta' }, streams: [{ name: 'B', url: 'https://a/1.m3u8' }, { name: 'B2', url: ' https://b/2.mp4 ', behaviorHints: { proxyHeaders: { request: { Origin: 'https://b' } } } }] }
  ]
  const result = nuvioStreams(answers, list => list.find(sub => sub.lang === 'en')?.url || null)
  assert.deepEqual(result.streams, [
    { title: 'Alpha · A', streamUrl: 'https://a/1.m3u8', headers: { Referer: 'https://a/' } },
    { title: 'Beta · B2', streamUrl: 'https://b/2.mp4', headers: { Origin: 'https://b' } }
  ])
  assert.equal(result.subtitles, 'https://s/en.vtt')
  assert.equal(nuvioStreams(answers, () => null).subtitles, null)
})

await test('Nuvio providers list: search by name / id / whole language or type, sort by name or turned on first', () => {
  const scrapers = [
    { id: 'uhdmovies', name: 'UHDMovies', supportedTypes: ['movie', 'tv'], contentLanguage: ['en'] },
    { id: 'mallumv', name: 'MalluMV', supportedTypes: ['movie'], contentLanguage: ['ta', 'te', 'hi', 'ml', 'kn'] },
    { id: 'dvdplay', name: 'DVDPlay', supportedTypes: ['movie', 'series'], contentLanguage: ['mal', 'tam', 'hin'] },
    { id: '4khdhub', name: '4KHDHub', supportedTypes: ['movie', 'tv'], contentLanguage: ['en'] },
    { id: 'frembed', name: 'Frembed', supportedTypes: ['tv'] }
  ]
  const ids = (list) => list.map(scraper => scraper.id)
  assert.deepEqual(ids(shownNuvioScrapers(scrapers)), ['uhdmovies', 'mallumv', 'dvdplay', '4khdhub', 'frembed'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, '  ')), ids(scrapers))
  // Name or id, any case.
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'hd')), ['uhdmovies', '4khdhub'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'MALLU')), ['mallumv'])
  // Languages and types only whole: "hi" is MalluMV's language, not a part of DVDPlay's "hin".
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'hi')), ['mallumv'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'hin')), ['dvdplay'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'shows')), ['uhdmovies', 'dvdplay', '4khdhub', 'frembed'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'movies en')), ['uhdmovies', '4khdhub'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, 'en, shows')), ['uhdmovies', '4khdhub'])
  assert.deepEqual(shownNuvioScrapers(scrapers, 'nothing'), [])
  // Sorts, the list given left as it is.
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, '', 'name')), ['4khdhub', 'dvdplay', 'frembed', 'mallumv', 'uhdmovies'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, '', 'on', ['uhdmovies', 'dvdplay'])), ['mallumv', '4khdhub', 'frembed', 'uhdmovies', 'dvdplay'])
  assert.deepEqual(ids(shownNuvioScrapers(scrapers, '', 'repository', ['uhdmovies'])), ids(scrapers))
  assert.deepEqual(ids(scrapers), ['uhdmovies', 'mallumv', 'dvdplay', '4khdhub', 'frembed'])
  assert.deepEqual(shownNuvioScrapers(null, 'x'), [])
})

await test('ani.zip TMDB ids: season and offset of the first episode, every season for a series across seasons', () => {
  const episodes = (list) => Object.fromEntries(list.map(([number, season, episode]) => [String(number), { seasonNumber: season, episodeNumber: episode }]))
  // Frieren: TMDB id as a string, season 1 from episode 1.
  assert.deepEqual(aniZipMediaIds({ episodes: 28 }, { mappings: { themoviedb_id: '209867', type: 'TV' }, episodes: episodes([[1, 1, 1], [28, 1, 28]]) }), { tmdbId: 209867, tmdbType: 'tv', season: 1, offset: 0 })
  // A second cour numbered on from the first one in TVDB: same season, offset 12.
  assert.deepEqual(aniZipMediaIds({ episodes: 12 }, { mappings: { themoviedb_id: 1 }, episodes: episodes([[1, 1, 13], [12, 1, 24]]) }), { tmdbId: 1, tmdbType: 'tv', season: 1, offset: 12 })
  // One Piece: the last episode is in another season, so every episode is listed (its count from ani.zip while airing).
  assert.deepEqual(aniZipMediaIds({ episodes: null }, { mappings: { themoviedb_id: 37854 }, episodeCount: 1100, episodes: episodes([[1, 1, 1], [1100, 22, 12]]) }), { tmdbId: 37854, tmdbType: 'tv', season: null, offset: 0 })
  // Movies, no TMDB id, no numbering.
  assert.deepEqual(aniZipMediaIds({ format: 'MOVIE' }, { mappings: { themoviedb_id: 5, type: 'TV' } }), { tmdbId: 5, tmdbType: 'movie', season: null, offset: 0 })
  assert.deepEqual(aniZipMediaIds({}, { mappings: { themoviedb_id: 6, type: 'MOVIE' } }), { tmdbId: 6, tmdbType: 'movie', season: null, offset: 0 })
  assert.equal(aniZipMediaIds({}, { mappings: { themoviedb_id: null, thetvdb_id: 424536 } }), null)
  assert.equal(aniZipMediaIds({}, null), null)
  assert.deepEqual(aniZipMediaIds({ episodes: 10 }, { mappings: { themoviedb_id: 7 }, episodes: {} }), { tmdbId: 7, tmdbType: 'tv', season: null, offset: 0 })
})

await test('eachLimited: at most `limit` at once, stops picking new items when stopped', async () => {
  let running = 0
  let most = 0
  const done = []
  await eachLimited([1, 2, 3, 4, 5, 6, 7], 3, async (item) => {
    running++
    most = Math.max(most, running)
    await new Promise(resolve => setTimeout(resolve, 5))
    running--
    done.push(item)
  })
  assert.equal(most, 3)
  assert.equal(done.length, 7)
  const seen = []
  let stop = false
  await eachLimited([1, 2, 3, 4], 1, async (item) => { seen.push(item); if (item === 2) stop = true }, () => stop)
  assert.deepEqual(seen, [1, 2])
})

console.log(`\n${passed} passed, ${failed} failed`)
if (failed) process.exit(1)
