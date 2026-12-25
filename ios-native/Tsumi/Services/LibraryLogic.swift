import Foundation

// Port of common/modules/library/logic.js: movies & series library ("My Lists"), the list of the TMDB movies and
// shows, which AniList and MyAnimeList do not have. One entry per title, kept on the device, with or without a tracker
// account. Pure rules (status, progress, dates, sorting, statistics), no state: storage and actions are in
// LibraryStore.swift, trackers in LibrarySync.swift.

// MARK: - Entry (same JSON fields as the desktop app: a backup of one device is read by the other)

/// Episodes of a season.
struct SeasonCount: Codable, Hashable {
  var season: Int
  var count: Int
}

/// Next episode to air: `episode` is absolute, `date` is YYYY-MM-DD. For a movie that is not out yet, its release
/// (episode 1 of season 0).
struct NextEpisode: Codable, Hashable {
  var episode: Int
  var season: Int
  var number: Int
  var date: String
}

struct LibraryCover: Codable, Hashable {
  var extraLarge: String?
  var medium: String?
  var color: String?

  enum CodingKeys: String, CodingKey {
    case extraLarge, medium, color
  }
}

struct LibraryTrailer: Codable, Hashable {
  var id: String?
  var site: String?
}

/// What the cards and the details need without a request: the media fields of the desktop app (SNAPSHOT_FIELDS), in its
/// own shape. The list data is left out: it belongs to the entry.
struct LibraryMedia: Codable, Hashable {
  var id: String?
  var idTmdb: Int?
  var isTmdb: Bool?
  var format: String?
  var title: MediaTitle?
  var coverImage: LibraryCover?
  var bannerImage: String?
  var logo: String?
  var description: String?
  var season: String?
  var seasonYear: Int?
  var status: String?
  var genres: [String]?
  var averageScore: Int?
  var popularity: Double?
  var episodes: Int?
  var duration: Int?
  var isAdult: Bool?
  var originalLanguage: String?
  var trailer: LibraryTrailer?

  enum CodingKeys: String, CodingKey {
    case id, idTmdb, isTmdb, format, title, coverImage, bannerImage, logo, description, season, seasonYear, status
    case genres, averageScore, popularity, episodes, duration, isAdult, originalLanguage, trailer
  }

  /// `{ ...this, ...other }`, without the fields `other` does not have.
  func merged(with other: LibraryMedia) -> LibraryMedia {
    var result = self
    result.id = other.id ?? id
    result.idTmdb = other.idTmdb ?? idTmdb
    result.isTmdb = other.isTmdb ?? isTmdb
    result.format = other.format ?? format
    result.title = other.title ?? title
    result.coverImage = other.coverImage ?? coverImage
    result.bannerImage = other.bannerImage ?? bannerImage
    result.logo = other.logo ?? logo
    result.description = other.description ?? description
    result.season = other.season ?? season
    result.seasonYear = other.seasonYear ?? seasonYear
    result.status = other.status ?? status
    result.genres = other.genres ?? genres
    result.averageScore = other.averageScore ?? averageScore
    result.popularity = other.popularity ?? popularity
    result.episodes = other.episodes ?? episodes
    result.duration = other.duration ?? duration
    result.isAdult = other.isAdult ?? isAdult
    result.originalLanguage = other.originalLanguage ?? originalLanguage
    result.trailer = other.trailer ?? trailer
    return result
  }
}

struct LibraryEntry: Codable, Hashable {
  /// "movie-<tmdb id>" or "tv-<tmdb id>" (a movie and a show can share an id).
  var key: String
  /// TMDB id.
  var id: Int
  var type: TMDBType
  /// nil: only a favourite, rated or in a custom list.
  var status: ListStatus? = nil
  /// Episodes watched, counted across the seasons (season 0 left out), 0 or 1 for a movie.
  var progress: Int = 0
  /// 0-10, 0: not rated.
  var score: Double = 0
  var repeatCount: Int = 0
  var favourite: Bool = false
  /// Names of the custom lists.
  var lists: [String] = []
  var startedAt: FuzzyDate? = nil
  var completedAt: FuzzyDate? = nil
  /// Milliseconds, like every time of the library.
  var addedAt: Double
  var updatedAt: Double
  var media: LibraryMedia = LibraryMedia()
  /// Shows: episodes of each season, see `tmdbInfo`.
  var seasons: [SeasonCount]? = nil
  /// Shows: episodes of every season.
  var total: Int? = nil
  /// Shows: episodes already out.
  var aired: Int? = nil
  /// Shows: no more episodes are coming.
  var ended: Bool? = nil
  var next: NextEpisode? = nil
  /// When the fields above were read from TMDB.
  var infoAt: Double? = nil

  enum CodingKeys: String, CodingKey {
    case key, id, type, status, progress, score
    case repeatCount = "repeat"
    case favourite, lists, startedAt, completedAt, addedAt, updatedAt, media
    case seasons, total, aired, ended, next, infoAt
  }
}

// Tolerant decoding (stored library, backups of another version or of the desktop app): only the key is required, an
// unreadable field takes its default instead of losing the title.

extension LibraryCover {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      extraLarge: container.svcValue(String.self, .extraLarge),
      medium: container.svcValue(String.self, .medium),
      color: container.svcValue(String.self, .color)
    )
  }
}

extension LibraryMedia {
  init(from decoder: Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = container.svcValue(String.self, .id)
    idTmdb = container.libraryCount(.idTmdb, limit: 1_000_000_000)
    isTmdb = container.svcValue(Bool.self, .isTmdb)
    format = container.svcValue(String.self, .format)
    title = container.svcValue(MediaTitle.self, .title)
    coverImage = container.svcValue(LibraryCover.self, .coverImage)
    bannerImage = container.svcValue(String.self, .bannerImage)
    logo = container.svcValue(String.self, .logo)
    description = container.svcValue(String.self, .description)
    season = container.svcValue(String.self, .season)
    seasonYear = container.libraryCount(.seasonYear)
    status = container.svcValue(String.self, .status)
    if container.contains(.genres) { genres = container.svcArray(String.self, .genres) }
    averageScore = container.libraryCount(.averageScore)
    popularity = container.svcLossyDouble(.popularity)
    episodes = container.libraryCount(.episodes)
    duration = container.libraryCount(.duration)
    isAdult = container.svcValue(Bool.self, .isAdult)
    originalLanguage = container.svcValue(String.self, .originalLanguage)
    trailer = container.svcValue(LibraryTrailer.self, .trailer)
  }
}

extension LibraryEntry {
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let key = try container.decode(String.self, forKey: .key)
    guard let parsed = LibraryLogic.parseKey(key) else {
      throw DecodingError.dataCorruptedError(forKey: .key, in: container, debugDescription: "Not a library key")
    }
    let now = LibraryLogic.now()
    self.init(key: key, id: parsed.id, type: parsed.type, addedAt: now, updatedAt: now)
    status = container.svcValue(ListStatus.self, .status)
    progress = container.libraryCount(.progress) ?? 0
    score = LibraryLogic.normalizeScore(container.svcLossyDouble(.score))
    repeatCount = container.libraryCount(.repeatCount) ?? 0
    favourite = container.svcValue(Bool.self, .favourite) ?? false
    lists = container.svcArray(String.self, .lists)
    startedAt = container.svcValue(FuzzyDate.self, .startedAt)
    completedAt = container.svcValue(FuzzyDate.self, .completedAt)
    addedAt = container.svcLossyDouble(.addedAt) ?? now
    updatedAt = container.svcLossyDouble(.updatedAt) ?? now
    media = container.svcValue(LibraryMedia.self, .media) ?? LibraryMedia()
    if container.contains(.seasons) { seasons = container.svcArray(SeasonCount.self, .seasons) }
    total = container.libraryCount(.total)
    aired = container.libraryCount(.aired)
    ended = container.svcValue(Bool.self, .ended)
    next = container.svcValue(NextEpisode.self, .next)
    infoAt = container.svcLossyDouble(.infoAt)
  }
}

private extension KeyedDecodingContainer {
  /// A whole number from 0 up, nil when there is none.
  func libraryCount(_ key: Key, limit: Double = LibraryLogic.maxCount) -> Int? {
    guard let value = svcLossyDouble(key) else { return nil }
    return LibraryLogic.count(value, limit: limit)
  }
}

// MARK: - Rules

/// Episode counts of a show on TMDB.
struct ShowInfo: Hashable {
  var seasons: [SeasonCount]
  var total: Int
  var aired: Int
  var ended: Bool
  var next: NextEpisode?
}

/// Filter of `LibraryLogic.filterEntries`.
struct LibraryFilter: Hashable {
  var type: TMDBType? = nil
  var statuses: [ListStatus]? = nil
  var favourite = false
  var list: String? = nil
  var search = ""
}

/// Totals of the My Lists page.
struct LibraryStats: Hashable {
  var total = 0
  var counts: [ListStatus: Int] = [:]
  var movies = 0
  var episodes = 0
  var minutes = 0
  var meanScore: Double = 0
}

enum LibraryLogic {
  static let statuses: [ListStatus] = [.current, .repeating, .planning, .completed, .paused, .dropped]

  /// STATUS_NAMES: "Watch Later" is the planning status of a movie or a series.
  static func statusName(_ status: ListStatus) -> String {
    status == .planning ? "Watch Later" : status.label
  }

  private static let watching: Set<ListStatus> = [.current, .repeating]
  private static let hour: Double = 60 * 60 * 1000

  // MARK: Times

  /// Date.now()
  static func now() -> Double {
    (Date().timeIntervalSince1970 * 1000).rounded(.down)
  }

  static func date(_ milliseconds: Double) -> Date {
    Date(timeIntervalSince1970: milliseconds / 1000)
  }

  /// YYYY-MM-DD of the local day.
  static func today(_ date: Date = Date()) -> String {
    ServiceDates.dayString(date)
  }

  // MARK: Numbers

  /// More episodes, minutes or rewatches than any title has: the bound keeps a damaged file from overflowing the totals.
  static let maxCount: Double = 100_000

  static func count(_ value: Double?, limit: Double = maxCount) -> Int {
    guard let value, value.isFinite, value > 0 else { return 0 }
    return Int(min(value, limit).rounded(.down))
  }

  /// scores.js normalizeScore: 0-10, 0 when there is none.
  static func normalizeScore(_ score: Double?) -> Double {
    guard let score, score.isFinite, score > 0 else { return 0 }
    return min(score, 10)
  }

  // MARK: Keys

  static func key(_ id: Int, _ type: TMDBType) -> String {
    "\(type.rawValue)-\(id)"
  }

  /// Library key of a media, nil when it is not a TMDB title (an AniList media, a Sora module result).
  static func libraryKey(_ media: Media) -> String? {
    guard media.source == .tmdb, !media.isSoraResult, let id = media.tmdbId, id > 0 else { return nil }
    return key(id, media.tmdbType ?? (media.format == .movie ? .movie : .tv))
  }

  static func parseKey(_ key: String) -> (type: TMDBType, id: Int)? {
    let parts = key.split(separator: "-", omittingEmptySubsequences: false).map { String($0) }
    guard parts.count == 2, let type = TMDBType(rawValue: parts[0]) else { return nil }
    guard let id = Int(parts[1]), id > 0, String(id) == parts[1] else { return nil }
    return (type: type, id: id)
  }

  /// Media key of an entry ("tmdb-movie-603"), the one of every screen of the app.
  static func mediaKey(_ entry: LibraryEntry) -> String {
    Media.tmdbKey(entry.id, entry.type)
  }

  // MARK: Entries

  /// The fields of a media kept with its entry.
  static func snapshotOf(_ media: Media, originalLanguage: String? = nil) -> LibraryMedia {
    var snapshot = LibraryMedia()
    if let id = media.tmdbId {
      snapshot.id = "tmdb-\(id)"
      snapshot.idTmdb = id
    }
    snapshot.isTmdb = true
    snapshot.format = media.isMovie ? MediaFormat.movie.rawValue : MediaFormat.tv.rawValue
    if !media.title.all.isEmpty { snapshot.title = media.title }
    let large = media.images.coverLarge ?? media.images.cover
    let medium = media.images.cover ?? media.images.coverLarge
    if large != nil {
      snapshot.coverImage = LibraryCover(extraLarge: large?.absoluteString, medium: medium?.absoluteString, color: media.images.color)
    }
    snapshot.bannerImage = media.images.banner?.absoluteString
    snapshot.logo = media.images.logo?.absoluteString
    snapshot.description = media.description
    snapshot.season = media.season?.rawValue
    snapshot.seasonYear = media.seasonYear
    if media.status != .unknown { snapshot.status = media.status.rawValue }
    if !media.genres.isEmpty { snapshot.genres = media.genres }
    snapshot.averageScore = media.averageScore
    snapshot.popularity = media.popularity.map { Double($0) }
    snapshot.episodes = media.episodes
    snapshot.duration = media.duration
    snapshot.isAdult = media.isAdult
    snapshot.originalLanguage = originalLanguage
    if let trailer = media.trailerYouTubeId { snapshot.trailer = LibraryTrailer(id: trailer, site: "youtube") }
    return snapshot
  }

  /// A new entry, on no list yet. nil for a key that is not one.
  static func createEntry(_ key: String, media: LibraryMedia, now: Double) -> LibraryEntry? {
    guard let parsed = parseKey(key) else { return nil }
    return LibraryEntry(key: key, id: parsed.id, type: parsed.type, addedAt: now, updatedAt: now, media: media)
  }

  /// An entry with no status, not a favourite, in no list and not rated has nothing to keep.
  static func isEmpty(_ entry: LibraryEntry) -> Bool {
    entry.status == nil && !entry.favourite && entry.lists.isEmpty && entry.score == 0
  }

  /// Episode counts of a show from TMDB (the `/tv/{id}` answer).
  static func tmdbInfo(_ data: [String: Any]) -> ShowInfo {
    var seasons: [SeasonCount] = []
    for season in data.array("seasons") {
      guard let number = season.int("season_number"), number > 0 else { continue }
      seasons.append(SeasonCount(season: number, count: max(0, season.int("episode_count") ?? 0)))
    }
    let counted = seasons.reduce(0) { $0 + $1.count }
    let total = counted > 0 ? counted : max(0, data.int("number_of_episodes") ?? 0)
    let ended = ["Ended", "Canceled", "FINISHED"].contains(data.string("status") ?? "")
    let upcoming = data.dict("next_episode_to_air")
    let upcomingSeason = upcoming?.int("season_number") ?? 0
    let upcomingNumber = upcoming?.int("episode_number") ?? 0
    let latest = data.dict("last_episode_to_air")
    let latestSeason = latest?.int("season_number") ?? 0
    let latestNumber = latest?.int("episode_number") ?? 0
    let upcomingAbsolute = upcomingSeason > 0 ? absoluteEpisode(seasons, season: upcomingSeason, number: upcomingNumber) : 0
    let latestAbsolute = latestSeason > 0 ? absoluteEpisode(seasons, season: latestSeason, number: latestNumber) : 0
    // Without dates, every episode counts as out: nothing says which ones are missing.
    var aired = latestAbsolute > 0 ? latestAbsolute : total
    if upcomingAbsolute > 0 { aired = max(upcomingAbsolute - 1, latestAbsolute) }
    var next: NextEpisode?
    if upcomingAbsolute > 0, let date = upcoming?.string("air_date"), !date.isEmpty {
      next = NextEpisode(episode: upcomingAbsolute, season: upcomingSeason, number: upcomingNumber, date: String(date.prefix(10)))
    }
    return ShowInfo(seasons: seasons, total: total, aired: total > 0 ? min(aired, total) : aired, ended: ended, next: next)
  }

  /// Season / episode → episode counted across the seasons, as the episode list of the details numbers them. Some shows
  /// keep counting from one season to the next (season 2 starts at episode 62): such a number is already the absolute
  /// one. 0 when the season is unknown.
  static func absoluteEpisode(_ seasons: [SeasonCount]?, season: Int, number: Int) -> Int {
    var before = 0
    for current in seasons ?? [] {
      if current.season != season {
        before += current.count
        continue
      }
      if number <= current.count { return before + number }
      if number > before && number <= before + current.count { return number }
      return before + current.count
    }
    return 0
  }

  /// Episode counted across the seasons → season and number, from the episode counts alone.
  static func seasonEpisode(_ seasons: [SeasonCount]?, _ absolute: Int) -> (season: Int, number: Int)? {
    var before = 0
    for current in seasons ?? [] {
      if absolute > 0 && absolute <= before + current.count { return (season: current.season, number: absolute - before) }
      before += current.count
    }
    return nil
  }

  /// Last episode that can be watched: 1 for a movie, 0 when unknown.
  static func availableEpisodes(_ entry: LibraryEntry) -> Int {
    if entry.type == .movie { return 1 }
    if let aired = entry.aired, aired > 0 { return aired }
    return entry.total ?? 0
  }

  /// Highest progress an entry can have, Int.max when the number of episodes is unknown.
  private static func maxProgress(_ entry: LibraryEntry) -> Int {
    if entry.type == .movie { return 1 }
    guard let total = entry.total, total > 0 else { return Int.max }
    return total
  }

  private static func hasDate(_ date: FuzzyDate?) -> Bool {
    (date?.year ?? 0) > 0
  }

  private static func isWatching(_ entry: LibraryEntry) -> Bool {
    guard let status = entry.status else { return false }
    return watching.contains(status)
  }

  /// Start and finish dates for a status, like MediaListService for anime: known dates are kept, today fills a missing
  /// start date once watching and a missing finish date once completed.
  private static func withDates(_ entry: LibraryEntry, _ now: Double) -> LibraryEntry {
    let today = FuzzyDate.from(date(now))
    var result = entry
    if !hasDate(entry.startedAt) { result.startedAt = isWatching(entry) ? today : nil }
    if !hasDate(entry.completedAt) { result.completedAt = entry.status == .completed ? today : nil }
    // A title back to "watching" is not finished any more (a rewatch keeps the date of the first time).
    if entry.status == .current || entry.status == .planning { result.completedAt = nil }
    if let started = result.startedAt?.isoDay, let completed = result.completedAt?.isoDay, started > completed {
      result.completedAt = today
    }
    return result
  }

  /// A change made by the user in the list editor (only the fields `edit` sets change).
  static func applyEdit(_ entry: LibraryEntry, now: Double, _ edit: (inout LibraryEntry) -> Void) -> LibraryEntry {
    var next = entry
    edit(&next)
    next.updatedAt = now
    next.score = normalizeScore(next.score)
    next.repeatCount = max(0, next.repeatCount)
    next.progress = min(max(0, next.progress), maxProgress(next))
    if next.status == nil {
      next.progress = 0
      next.startedAt = nil
      next.completedAt = nil
      return next
    }
    if next.status == .completed {
      next.progress = max(next.progress, next.type == .movie ? 1 : (next.total ?? 0))
    } else if next.type == .movie {
      next.progress = 0
    }
    return withDates(next, now)
  }

  /// An episode (or the movie) was watched in the player. The progress never goes down, and a show is completed only at
  /// its last episode once it has ended: a running show stays "watching" while waiting for the next episodes.
  /// `episode` is counted across the seasons, ignored for a movie. nil when nothing changes.
  static func applyWatched(_ entry: LibraryEntry, episode: Int, now: Double) -> LibraryEntry? {
    let watched = entry.type == .movie ? 1 : min(episode, maxProgress(entry))
    if watched < 1 { return nil }
    let total = entry.total ?? 0
    let finished = entry.type == .movie || (entry.ended == true && total > 0 && watched >= total)
    if entry.status == .completed && watched <= entry.progress { return nil }
    if watched <= entry.progress && isWatching(entry) && !finished { return nil }
    let repeating = entry.status == .repeating
    // Also fills the start date of a title completed in one go.
    var started = entry
    started.status = repeating ? .repeating : .current
    started.progress = max(entry.progress, watched)
    started.updatedAt = now
    started = withDates(started, now)
    if !finished { return started }
    var completed = started
    completed.status = .completed
    completed.completedAt = repeating ? entry.completedAt : nil
    completed.repeatCount = entry.repeatCount + (repeating ? 1 : 0)
    return withDates(completed, now)
  }

  /// "Mark as watched up to here" / "Mark as not watched from here" of the episode list: `progress` episodes watched
  /// from now on. nil when nothing changes.
  static func applyProgress(_ entry: LibraryEntry, _ progress: Int, now: Double) -> LibraryEntry? {
    let target = min(max(0, progress), maxProgress(entry))
    if target > entry.progress { return applyWatched(entry, episode: target, now: now) }
    if target == entry.progress { return nil }
    var next = entry
    next.progress = target
    if entry.status == nil || entry.status == .completed { next.status = .current }
    next.updatedAt = now
    return withDates(next, now)
  }

  /// A finished title played again: watched from the start, the rewatch is counted once it is finished.
  static func applyRewatch(_ entry: LibraryEntry, now: Double) -> LibraryEntry {
    var next = entry
    next.status = .repeating
    next.progress = 0
    next.updatedAt = now
    return withDates(next, now)
  }

  /// Episode to play next.
  static func nextEpisode(_ entry: LibraryEntry?) -> Int {
    guard let entry, entry.type != .movie, entry.progress > 0, entry.status != .completed else { return 1 }
    let available = availableEpisodes(entry)
    return available > 0 ? min(entry.progress + 1, available) : entry.progress + 1
  }

  // MARK: Labels

  /// "S2 E5" for an episode counted across the seasons.
  static func episodeLabel(_ entry: LibraryEntry, _ absolute: Int) -> String {
    guard let place = seasonEpisode(entry.seasons, absolute) else { return "Episode \(absolute)" }
    return "S\(place.season) E\(place.number)"
  }

  /// What is left to watch of a started show, on its card: "S2 E5 · 3 left".
  static func leftLabel(_ entry: LibraryEntry) -> String {
    if entry.type == .movie { return "" }
    let left = availableEpisodes(entry) - entry.progress
    let label = episodeLabel(entry, nextEpisode(entry))
    return left > 1 ? "\(label) \u{00B7} \(left) left" : label
  }

  private static let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
    return calendar
  }()

  private static let monthNames: [String] = [
    "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
  ]

  /// Year, month and day of "YYYY-MM-DD".
  private static func dayParts(_ day: String) -> [Int]? {
    let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, (1...12).contains(parts[1]) else { return nil }
    return parts
  }

  private static func utcDate(_ parts: [Int]) -> Date? {
    utcCalendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  /// A day for the cards: "Today", "Tomorrow", "Dec 20", "Jan 3, 2027" (both days as YYYY-MM-DD).
  static func dayLabel(_ day: String, today: String) -> String {
    guard let target = dayParts(day) else { return day }
    if let current = dayParts(today), let targetDate = utcDate(target), let currentDate = utcDate(current) {
      let days = Int((targetDate.timeIntervalSince(currentDate) / 86_400).rounded())
      if days == 0 { return "Today" }
      if days == 1 { return "Tomorrow" }
    }
    let label = "\(monthNames[target[1] - 1]) \(target[2])"
    return day.prefix(4) == today.prefix(4) ? label : "\(label), \(target[0])"
  }

  /// Next release of a title, on its card: "S2 E5 · Tomorrow", "Dec 20" for a movie. "" when none is known.
  static func upcomingLabel(_ entry: LibraryEntry, today: String) -> String {
    guard let next = entry.next, next.date >= today else { return "" }
    let day = dayLabel(next.date, today: today)
    return entry.type == .movie ? day : "S\(next.season) E\(next.number) \u{00B7} \(day)"
  }

  /// Every episode out is watched, more are coming.
  static func isUpToDate(_ entry: LibraryEntry) -> Bool {
    let aired = entry.aired ?? 0
    return entry.type == .tv && entry.progress > 0 && aired > 0 && entry.progress >= aired
  }

  // MARK: TMDB data

  /// New counts of a show from TMDB. A show entirely watched is completed once it has ended, and a completed one that
  /// comes back with new episodes is being watched again.
  static func withInfo(_ entry: LibraryEntry, _ info: ShowInfo, now: Double) -> LibraryEntry {
    var next = entry
    next.seasons = info.seasons
    next.total = info.total
    next.aired = info.aired
    next.ended = info.ended
    next.next = info.next
    next.infoAt = now
    if info.total > 0 {
      next.media.episodes = info.total
      if info.ended {
        next.media.status = MediaStatus.finished.rawValue
      } else if entry.media.status != MediaStatus.notYetReleased.rawValue {
        next.media.status = MediaStatus.releasing.rawValue
      }
    }
    if entry.status == .current && info.ended && info.total > 0 && entry.progress >= info.total {
      next.status = .completed
      return withDates(next, now)
    }
    if entry.status == .completed && newEpisodes(entry, info) > 0 {
      next.status = .current
      next.updatedAt = now
      return withDates(next, now)
    }
    return next
  }

  /// Episodes that came out since the last reading of TMDB and are not watched yet.
  static func newEpisodes(_ entry: LibraryEntry, _ info: ShowInfo) -> Int {
    guard (entry.infoAt ?? 0) > 0, let aired = entry.aired, aired > 0 else { return 0 }
    return max(0, info.aired - max(aired, entry.progress))
  }

  /// Whether the TMDB data of an entry should be read again: running shows twice a day (right away once an episode was
  /// due), ended shows and movies that are out only when something is missing.
  static func needsInfo(_ entry: LibraryEntry, now: Double, today: String) -> Bool {
    guard let infoAt = entry.infoAt, infoAt > 0 else {
      if entry.type == .tv { return true }
      return (entry.media.coverImage?.extraLarge ?? "").isEmpty || (entry.media.duration ?? 0) == 0
    }
    let age = now - infoAt
    if let next = entry.next, next.date <= today, age > hour { return true }
    // Also a movie announced without a date: its date, poster and duration come later.
    if entry.type == .movie {
      let isAwaited = entry.next != nil || entry.media.seasonYear == nil || entry.media.status == MediaStatus.notYetReleased.rawValue
      return isAwaited && age > 24 * hour
    }
    let delay: Double = entry.ended == true ? 30 * 24 : 12
    return age > delay * hour
  }

  // MARK: Media

  /// The entry in the shape of an AniList list entry, read by every card, the details and the episode list.
  static func listEntryOf(_ entry: LibraryEntry?) -> ListEntry? {
    guard let entry, let status = entry.status else { return nil }
    return ListEntry(
      status: status,
      progress: entry.progress,
      score: entry.score > 0 ? entry.score : nil,
      repeatCount: entry.repeatCount,
      updatedAt: date(entry.updatedAt)
    )
  }

  private static func url(_ text: String?) -> URL? {
    guard let text, !text.isEmpty else { return nil }
    return URL(string: text)
  }

  /// Media of an entry for the cards and the details, with its list entry.
  static func mediaOf(_ entry: LibraryEntry) -> Media {
    let snapshot = entry.media
    var images = MediaImages()
    images.cover = url(snapshot.coverImage?.medium) ?? url(snapshot.coverImage?.extraLarge)
    images.coverLarge = url(snapshot.coverImage?.extraLarge) ?? images.cover
    images.banner = url(snapshot.bannerImage)
    images.logo = url(snapshot.logo)
    images.color = snapshot.coverImage?.color
    let status = MediaStatus(rawValue: snapshot.status ?? "") ?? .unknown
    var media = Media(
      id: mediaKey(entry),
      source: .tmdb,
      title: snapshot.title ?? MediaTitle(),
      images: images,
      format: entry.type == .movie ? .movie : .tv,
      status: status
    )
    media.tmdbId = entry.id
    media.tmdbType = entry.type
    media.description = snapshot.description
    media.genres = snapshot.genres ?? []
    media.episodes = entry.type == .movie ? 1 : (snapshot.episodes ?? entry.total)
    media.duration = snapshot.duration
    media.season = MediaSeason(rawValue: snapshot.season ?? "")
    media.seasonYear = snapshot.seasonYear
    media.averageScore = snapshot.averageScore
    if let popularity = snapshot.popularity { media.popularity = count(popularity, limit: 1_000_000_000) }
    media.isAdult = snapshot.isAdult ?? false
    if let trailer = snapshot.trailer, (trailer.site ?? "youtube").lowercased() == "youtube" {
      media.trailerYouTubeId = trailer.id
    }
    media.listEntry = listEntryOf(entry)
    return media
  }

  static func titleOf(_ entry: LibraryEntry) -> String {
    let title = entry.media.title
    let candidates: [String?] = [title?.userPreferred, title?.english, title?.romaji]
    return candidates.compactMap { $0 }.first { !$0.isEmpty } ?? ""
  }

  // MARK: Sorting and filtering

  /// Negative when `lhs` comes first: the greatest value first.
  private static func descending<Value: Comparable>(_ lhs: Value, _ rhs: Value) -> Int {
    if lhs == rhs { return 0 }
    return lhs > rhs ? -1 : 1
  }

  private static func byTitle(_ lhs: LibraryEntry, _ rhs: LibraryEntry) -> Int {
    titleOf(lhs).compare(titleOf(rhs), options: [.caseInsensitive, .diacriticInsensitive, .numeric]).rawValue
  }

  /// Sorts of the My Lists page and of the home sections (the names of the AniList sorts).
  private static func order(_ lhs: LibraryEntry, _ rhs: LibraryEntry, by sort: String) -> Int {
    switch sort {
    case "ADDED_TIME_DESC": return descending(lhs.addedAt, rhs.addedAt)
    case "TITLE_ROMAJI": return byTitle(lhs, rhs)
    case "USER_SCORE_DESC": return descending(lhs.score, rhs.score)
    case "SCORE_DESC": return descending(lhs.media.averageScore ?? 0, rhs.media.averageScore ?? 0)
    case "POPULARITY_DESC", "TRENDING_DESC": return descending(lhs.media.popularity ?? 0, rhs.media.popularity ?? 0)
    case "START_DATE_DESC": return descending(lhs.media.seasonYear ?? 0, rhs.media.seasonYear ?? 0)
    case "STARTED_ON_DESC": return descending(lhs.startedAt?.sortValue ?? 0, rhs.startedAt?.sortValue ?? 0)
    case "FINISHED_ON_DESC": return descending(lhs.completedAt?.sortValue ?? 0, rhs.completedAt?.sortValue ?? 0)
    case "PROGRESS_DESC": return descending(lhs.progress, rhs.progress)
    default: return descending(lhs.updatedAt, rhs.updatedAt)
    }
  }

  /// A sorted copy, the most recently updated first for an unknown sort and between equals.
  static func sortEntries(_ entries: [LibraryEntry], by sort: String?) -> [LibraryEntry] {
    let name = sort ?? ""
    return entries.sorted { lhs, rhs in
      let chosen = order(lhs, rhs, by: name)
      if chosen != 0 { return chosen < 0 }
      let updated = descending(lhs.updatedAt, rhs.updatedAt)
      if updated != 0 { return updated < 0 }
      return lhs.key < rhs.key
    }
  }

  /// Lowercase text without accents, for the search.
  private static func plain(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
  }

  static func filterEntries(_ entries: [LibraryEntry], _ filter: LibraryFilter) -> [LibraryEntry] {
    let words = plain(filter.search).split(whereSeparator: { $0.isWhitespace }).map { String($0) }
    return entries.filter { entry in
      if let type = filter.type, entry.type != type { return false }
      if let statuses = filter.statuses {
        guard let status = entry.status, statuses.contains(status) else { return false }
      }
      if filter.favourite && !entry.favourite { return false }
      if let list = filter.list, !entry.lists.contains(list) { return false }
      if words.isEmpty { return true }
      let titles = plain((entry.media.title?.all ?? []).joined(separator: " "))
      return words.allSatisfy { titles.contains($0) }
    }
  }

  /// "Continue Watching" of the movies and shows: started titles with something left to watch, a show waiting for its
  /// next episode is left out.
  static func continueWatching(_ entries: [LibraryEntry]) -> [LibraryEntry] {
    entries.filter { isWatching($0) && !isUpToDate($0) }
  }

  /// Upcoming episodes of the shows on the list (not paused nor dropped), the soonest first.
  static func upcomingEpisodes(_ entries: [LibraryEntry], today: String) -> [LibraryEntry] {
    let followed: Set<ListStatus> = [.current, .repeating, .planning, .completed]
    let found = entries.filter { entry in
      guard let status = entry.status, followed.contains(status), let next = entry.next else { return false }
      return next.date >= today
    }
    return found.sorted { lhs, rhs in
      let left = lhs.next?.date ?? ""
      let right = rhs.next?.date ?? ""
      if left != right { return left < right }
      let title = byTitle(lhs, rhs)
      return title == 0 ? lhs.key < rhs.key : title < 0
    }
  }

  static func libraryStats(_ entries: [LibraryEntry]) -> LibraryStats {
    var stats = LibraryStats()
    stats.total = entries.count
    var scored = 0
    var scores: Double = 0
    for entry in entries {
      if let status = entry.status { stats.counts[status, default: 0] += 1 }
      if entry.score > 0 {
        scored += 1
        scores += entry.score
      }
      let duration = entry.media.duration ?? 0
      let repeating = entry.status == .repeating
      let times = entry.repeatCount + (repeating ? 1 : 0)
      if entry.type == .movie {
        if entry.progress > 0 || repeating { stats.movies += 1 }
        stats.minutes += (entry.progress + times) * duration
      } else {
        // A rewatch counts the whole show again; while rewatching, the first time is complete.
        let total = entry.total ?? 0
        let full = total > 0 ? total : entry.progress
        let seen = entry.progress + times * full
        stats.episodes += seen
        stats.minutes += seen * duration
      }
    }
    if scored > 0 { stats.meanScore = (scores / Double(scored) * 10).rounded() / 10 }
    return stats
  }

  // MARK: Custom lists

  /// A list name as it is kept: single spaces, 60 characters at most.
  static func cleanListName(_ name: String) -> String {
    let words = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    return String(words.prefix(60)).trimmingCharacters(in: .whitespaces)
  }

  /// The list of that name, whatever the case.
  static func existingList(_ name: String, in existing: [String]) -> String? {
    let clean = cleanListName(name).lowercased()
    return existing.first { $0.lowercased() == clean }
  }

  /// A valid custom list name, "" when it cannot be used (empty or already taken, whatever the case).
  static func listName(_ name: String, existing: [String]) -> String {
    let clean = cleanListName(name)
    if clean.isEmpty || existingList(clean, in: existing) != nil { return "" }
    return clean
  }

  // MARK: Backup

  /// An entry read from a file (library backup): the data of the user only, the TMDB data is read again. nil when there
  /// is nothing in it.
  static func sanitizeEntry(_ value: LibraryEntry, now: Double) -> LibraryEntry? {
    guard var entry = createEntry(value.key, media: value.media, now: now) else { return nil }
    entry.status = value.status
    entry.progress = entry.type == .movie ? min(max(0, value.progress), 1) : max(0, value.progress)
    entry.score = normalizeScore(value.score)
    entry.repeatCount = max(0, value.repeatCount)
    entry.favourite = value.favourite
    var lists: [String] = []
    for name in value.lists {
      let clean = cleanListName(name)
      if !clean.isEmpty && !lists.contains(clean) { lists.append(clean) }
    }
    entry.lists = lists
    entry.startedAt = validDate(value.startedAt)
    entry.completedAt = validDate(value.completedAt)
    entry.addedAt = validTime(value.addedAt, now: now)
    entry.updatedAt = validTime(value.updatedAt, now: now)
    return isEmpty(entry) ? nil : entry
  }

  private static func validDate(_ date: FuzzyDate?) -> FuzzyDate? {
    guard let date, hasDate(date) else { return nil }
    return FuzzyDate(year: date.year, month: date.month == 0 ? nil : date.month, day: date.day == 0 ? nil : date.day)
  }

  private static func validTime(_ milliseconds: Double, now: Double) -> Double {
    milliseconds.isFinite && milliseconds > 0 && milliseconds <= now ? milliseconds : now
  }
}
