import Foundation

// Port of common/modules/library/syncplan.js: movies & series library ↔ Trakt, Simkl and MDBList, pure rules (the
// requests are in LibrarySync.swift).
//
// The library of the device is the hub. Each tracker keeps its last known answers ("buckets"). A sync:
//  1. reads what changed on the tracker and compares it with the last known answers: only the differences are applied
//     to the library (a title removed in Tsumi does not come back, an older value never overwrites a newer one);
//  2. sends the changes made in Tsumi since ("pending"), and nothing else. What the tracker already knows is left out:
//     Trakt counts the same episode sent twice as two plays.

/// Trackers the library is synced with. Simkl first: its lists are chosen by the user, those of the two others are
/// deduced from the history.
enum LibraryTracker: String, CaseIterable, Codable, Hashable, Identifiable {
  case simkl
  case trakt
  case mdblist

  var id: String { rawValue }

  var name: String {
    switch self {
    case .simkl: return "Simkl"
    case .trakt: return "Trakt"
    case .mdblist: return "MDBList"
    }
  }
}

/// History of a title on Trakt or MDBList: plays of a movie, season → watched episode numbers of a show.
struct RemoteWatched: Codable, Hashable {
  var plays: Int? = nil
  var episodes: [Int: [Int]]? = nil
  /// Milliseconds.
  var at: Double
}

/// A title of the Simkl lists.
struct RemoteItem: Codable, Hashable {
  var status: ListStatus
  /// Last watched season / episode.
  var last: SeasonEpisode? = nil
  var all = false
  var score = 0
  var at: Double
  /// Simkl id.
  var simkl = 0
}

struct RemoteTitle: Codable, Hashable {
  var title: String
  var year: Int?
}

struct SeasonEpisode: Codable, Hashable {
  var season: Int
  var number: Int
}

/// Last known answers of a tracker, by library key. `items` is Simkl, the other lists are Trakt and MDBList.
struct TrackerBuckets: Codable, Hashable {
  var watched: [String: RemoteWatched] = [:]
  /// Watchlist, milliseconds when listed.
  var planned: [String: Double] = [:]
  var dropped: [String: Double] = [:]
  /// 1-10
  var rated: [String: Int] = [:]
  var items: [String: RemoteItem] = [:]
  var titles: [String: RemoteTitle] = [:]
}

/// A title on a tracker.
struct RemoteState: Hashable {
  var status: ListStatus?
  /// The status is chosen on the tracker (Simkl), not deduced from the history.
  var explicit: Bool
  var planned: Bool
  var dropped: Bool
  /// Season → watched episode numbers.
  var episodes: [Int: [Int]]
  var last: SeasonEpisode?
  /// Every episode out is watched (the movie was watched).
  var all: Bool
  var score: Int
  var at: Double
}

/// What was changed in Tsumi and is not sent yet.
struct PendingChange: Codable, Hashable {
  /// Milliseconds of the change, 0: use the dates of the entry.
  var at: Double
  var status = false
  var progress = false
  /// Progress before the change: what was watched until then (read on another tracker, maybe) is not sent.
  var from = 0
  /// Episodes were marked as not watched.
  var unwatch = false
  var score = false
  /// Times a tracker refused it.
  var attempts = 0
}

/// What a tracker needs to know about a title.
struct TrackerOperations: Hashable {
  enum Kind: Hashable {
    case plan, unplan, drop, undrop, watch, unwatch, rate, unrate, to, remove
  }

  var plan = false
  var unplan = false
  var drop = false
  var undrop = false
  /// Episodes counted across the seasons, [1] for a movie.
  var watch: [Int]? = nil
  var unwatch: [Int]? = nil
  var rate: Int? = nil
  var unrate = false
  /// Simkl list: watching, plantowatch, hold, dropped or completed.
  var to: String? = nil
  var remove = false

  var isEmpty: Bool { self == TrackerOperations() }

  func has(_ kind: Kind) -> Bool {
    switch kind {
    case .plan: return plan
    case .unplan: return unplan
    case .drop: return drop
    case .undrop: return undrop
    case .watch: return watch != nil
    case .unwatch: return unwatch != nil
    case .rate: return rate != nil
    case .unrate: return unrate
    case .to: return to != nil
    case .remove: return remove
    }
  }
}

/// A title to send. `watch` and `unwatch`: the episodes of `ops`, numbered by season (empty for a movie).
struct TrackerChange {
  var key: String
  var type: TMDBType
  var id: Int
  var ops: TrackerOperations
  /// ISO 8601
  var at: String
  var watch: [SeasonEpisode]
  var unwatch: [SeasonEpisode]
}

struct TrackerRequest {
  var path: String
  var kind: TrackerOperations.Kind
  var keys: [String]
  var body: [String: Any]
}

enum LibrarySyncPlan {
  /// Titles sent in one request.
  private static let batch = 100

  // MARK: - Answers → buckets

  private static func keyOf(_ type: TMDBType, _ ids: [String: Any]?) -> String? {
    guard let id = ids?.int("tmdb"), id > 0 else { return nil }
    return LibraryLogic.key(id, type)
  }

  private static func isType(_ key: String, _ type: TMDBType) -> Bool {
    key.hasPrefix("\(type.rawValue)-")
  }

  /// Milliseconds of a date of a tracker, 0 when there is none. MDBList writes "2026-01-31 20:15:00", in UTC.
  private static func time(_ value: Any?) -> Double {
    guard var text = value as? String, text.count >= 10 else { return 0 }
    let marks = Array(text.prefix(14))
    if marks.count == 14, marks[10] == " ", marks[13] == ":" {
      text = text.prefix(19).replacingOccurrences(of: " ", with: "T") + "Z"
    }
    guard let date = ServiceDates.parse(text) else { return 0 }
    return max(0, (date.timeIntervalSince1970 * 1000).rounded())
  }

  private static func rating(_ value: Double?) -> Int {
    Int(LibraryLogic.normalizeScore(value).rounded())
  }

  private static func title(of row: [String: Any], _ type: TMDBType) -> [String: Any]? {
    row.dict(type == .movie ? "movie" : "show")
  }

  /// Rows of the Trakt and MDBList answers by library key, with the titles of the media met (`titles` is filled).
  private static func byKey<Value>(
    _ rows: [[String: Any]],
    _ type: TMDBType,
    titles: inout [String: RemoteTitle],
    _ value: ([String: Any]) -> Value
  ) -> [String: Value] {
    var result: [String: Value] = [:]
    for row in rows {
      guard let item = title(of: row, type), let key = keyOf(type, item.dict("ids")) else { continue }
      result[key] = value(row)
      if let title = item.string("title"), !title.isEmpty { titles[key] = RemoteTitle(title: title, year: item.int("year")) }
    }
    return result
  }

  /// The entries of `map` of the other type, with `values` in place of those of `type` (the whole answer of a tracker).
  private static func replaced<Value>(_ map: [String: Value], _ type: TMDBType, with values: [String: Value]) -> [String: Value] {
    map.filter { !isType($0.key, type) }.merging(values) { _, new in new }
  }

  private static func watchedSeasons(_ seasons: [[String: Any]]) -> [Int: [Int]] {
    var result: [Int: [Int]] = [:]
    for season in seasons {
      guard let number = season.int("number"), number > 0 else { continue }
      let episodes = season.array("episodes").compactMap { $0.int("number") }
      if !episodes.isEmpty { result[number] = episodes.sorted() }
    }
    return result
  }

  enum Bucket {
    case watched, planned, dropped, rated
  }

  /// One answer of Trakt put in the buckets (`rows`: every page).
  static func withTraktRows(_ buckets: TrackerBuckets, _ bucket: Bucket, _ type: TMDBType, _ rows: [[String: Any]]) -> TrackerBuckets {
    var next = buckets
    switch bucket {
    case .watched:
      let values = byKey(rows, type, titles: &next.titles) { row -> RemoteWatched in
        let at = time(row["last_watched_at"])
        if type == .movie { return RemoteWatched(plays: max(1, row.int("plays") ?? 1), at: at) }
        return RemoteWatched(episodes: watchedSeasons(row.array("seasons")), at: at)
      }
      next.watched = replaced(buckets.watched, type, with: values)
    case .planned:
      let values = byKey(rows, type, titles: &next.titles) { time($0["listed_at"]) }
      next.planned = replaced(buckets.planned, type, with: values)
    case .dropped:
      let values = byKey(rows, type, titles: &next.titles) { time($0["hidden_at"]) }
      next.dropped = replaced(buckets.dropped, type, with: values)
    case .rated:
      let values = byKey(rows, type, titles: &next.titles) { rating($0.double("rating")) }
      next.rated = replaced(buckets.rated, type, with: values)
    }
    return next
  }

  private static func watchedAt(_ row: [String: Any]) -> Double {
    time(row.string("last_watched_at") ?? row.string("watched_at"))
  }

  /// The whole history of MDBList: movies, then single episodes; its `shows` and `seasons` are those marked as a whole.
  static func withMdblistWatched(_ buckets: TrackerBuckets, movies: [[String: Any]], episodes: [[String: Any]]) -> TrackerBuckets {
    var next = buckets
    var watched = byKey(movies, .movie, titles: &next.titles) { row -> RemoteWatched in
      RemoteWatched(plays: 1, at: watchedAt(row))
    }
    for row in episodes {
      guard let episode = row.dict("episode"), let show = episode.dict("show"), let key = keyOf(.tv, show.dict("ids")) else { continue }
      guard let season = episode.int("season"), let number = episode.int("number"), season > 0, number > 0 else { continue }
      if let title = show.string("title"), !title.isEmpty { next.titles[key] = RemoteTitle(title: title, year: show.int("year")) }
      var entry = watched[key] ?? RemoteWatched(episodes: [:], at: 0)
      var seasons = entry.episodes ?? [:]
      var list = seasons[season] ?? []
      if !list.contains(number) { list.append(number) }
      seasons[season] = list
      entry.episodes = seasons
      entry.at = max(entry.at, watchedAt(row))
      watched[key] = entry
    }
    next.watched = watched.mapValues { entry -> RemoteWatched in
      var sorted = entry
      sorted.episodes = entry.episodes?.mapValues { $0.sorted() }
      return sorted
    }
    return next
  }

  /// The other answers of MDBList (every page).
  static func withMdblistRows(_ buckets: TrackerBuckets, _ bucket: Bucket, movies: [[String: Any]], shows: [[String: Any]]) -> TrackerBuckets {
    var next = buckets
    switch bucket {
    case .watched:
      break
    case .planned:
      var planned: [String: Double] = [:]
      for (type, rows) in [(TMDBType.movie, movies), (TMDBType.tv, shows)] {
        for row in rows {
          guard let id = row.int("id"), id > 0 else { continue }
          let key = LibraryLogic.key(id, type)
          planned[key] = time(row["watchlist_at"])
          if let title = row.string("title"), !title.isEmpty { next.titles[key] = RemoteTitle(title: title, year: row.int("release_year")) }
        }
      }
      next.planned = planned
    case .rated:
      let rated = byKey(movies, .movie, titles: &next.titles) { rating($0.double("rating")) }
      let ratedShows = byKey(shows, .tv, titles: &next.titles) { rating($0.double("rating")) }
      next.rated = rated.merging(ratedShows) { _, new in new }
    case .dropped:
      let dropped = byKey(movies, .movie, titles: &next.titles) { time($0["dropped_at"]) }
      let droppedShows = byKey(shows, .tv, titles: &next.titles) { time($0["dropped_at"]) }
      next.dropped = dropped.merging(droppedShows) { _, new in new }
    }
    return next
  }

  private static func simklStatus(_ text: String?) -> ListStatus? {
    switch text ?? "" {
    case "watching": return .current
    case "plantowatch": return .planning
    case "hold": return .paused
    case "completed": return .completed
    case "dropped", "notinteresting": return .dropped
    default: return nil
    }
  }

  /// "S02E05" → season 2, episode 5.
  private static func simklMarker(_ text: String?) -> SeasonEpisode? {
    guard let text = text?.uppercased(), text.hasPrefix("S") else { return nil }
    let parts = text.dropFirst().split(separator: "E", omittingEmptySubsequences: false)
    guard parts.count == 2, let season = Int(parts[0]), let number = Int(parts[1]), season > 0, number >= 0 else { return nil }
    return SeasonEpisode(season: season, number: number)
  }

  /// Items of Simkl (all of them, or the changed ones) put in the buckets. `resolved`: library keys of the items
  /// without a TMDB id, by IMDb id.
  static func withSimklRows(_ buckets: TrackerBuckets, _ type: TMDBType, _ rows: [[String: Any]], resolved: [String: String] = [:]) -> TrackerBuckets {
    var next = buckets
    for row in rows {
      guard let item = title(of: row, type), let status = simklStatus(row.string("status")) else { continue }
      let ids = item.dict("ids")
      let found = resolved[ids?.string("imdb") ?? ""]
      guard let key = keyOf(type, ids) ?? found, !key.isEmpty else { continue }
      let watchedTime = time(row["last_watched_at"])
      next.items[key] = RemoteItem(
        status: status,
        last: simklMarker(row.string("last_watched")),
        all: status == .completed,
        score: rating(row.double("user_rating")),
        at: watchedTime > 0 ? watchedTime : time(row["added_to_watchlist_at"]),
        simkl: ids?.int("simkl") ?? 0
      )
      if let title = item.string("title"), !title.isEmpty { next.titles[key] = RemoteTitle(title: title, year: item.int("year")) }
    }
    return next
  }

  /// Simkl items without a TMDB id, to find by their IMDb id.
  static func simklUnresolved(_ rows: [[String: Any]], _ type: TMDBType) -> [String] {
    rows.compactMap { row -> String? in
      guard let ids = title(of: row, type)?.dict("ids"), keyOf(type, ids) == nil, let imdb = ids.string("imdb") else { return nil }
      let digits = imdb.dropFirst(2)
      return imdb.hasPrefix("tt") && !digits.isEmpty && digits.allSatisfy({ $0.isASCII && $0.isNumber }) ? imdb : nil
    }
  }

  /// Simkl tells that something was removed, not what: the items of `type` missing from the list of every id
  /// (`extended=simkl_ids_only`) are gone.
  static func withoutRemovedSimkl(_ buckets: TrackerBuckets, _ type: TMDBType, _ rows: [[String: Any]]) -> TrackerBuckets {
    let kept = Set(rows.compactMap { title(of: $0, type)?.dict("ids")?.int("simkl") })
    var next = buckets
    next.items = buckets.items.filter { entry in
      !isType(entry.key, type) || entry.value.simkl == 0 || kept.contains(entry.value.simkl)
    }
    return next
  }

  // MARK: - Tracker → library

  /// A title as the tracker knows it, nil when it does not.
  static func remoteState(_ buckets: TrackerBuckets, _ key: String) -> RemoteState? {
    if let item = buckets.items[key] {
      return RemoteState(
        status: item.status, explicit: true, planned: item.status == .planning, dropped: item.status == .dropped,
        episodes: [:], last: item.last, all: item.all, score: item.score, at: item.at
      )
    }
    let watched = buckets.watched[key]
    let listedAt = buckets.planned[key]
    let droppedAt = buckets.dropped[key]
    let score = buckets.rated[key] ?? 0
    let episodes = watched?.episodes ?? [:]
    let isMovie = isType(key, .movie)
    let seen = watched != nil && (isMovie || !episodes.isEmpty)
    if !seen && listedAt == nil && droppedAt == nil && score == 0 { return nil }
    var status: ListStatus?
    if droppedAt != nil {
      status = .dropped
    } else if seen {
      status = isMovie ? .completed : .current
    } else if listedAt != nil {
      status = .planning
    }
    return RemoteState(
      status: status, explicit: false, planned: listedAt != nil, dropped: droppedAt != nil,
      episodes: episodes, last: nil, all: seen && isMovie, score: score,
      at: max(watched?.at ?? 0, listedAt ?? 0, droppedAt ?? 0)
    )
  }

  /// Titles whose state changed between two readings.
  static func changedKeys(_ before: TrackerBuckets, _ after: TrackerBuckets) -> [String] {
    var keys = Set<String>()
    for buckets in [before, after] {
      keys.formUnion(buckets.watched.keys)
      keys.formUnion(buckets.planned.keys)
      keys.formUnion(buckets.dropped.keys)
      keys.formUnion(buckets.rated.keys)
      keys.formUnion(buckets.items.keys)
    }
    return keys.filter { remoteState(before, $0) != remoteState(after, $0) }.sorted()
  }

  /// Titles that were on a list of the tracker and are on none any more.
  static func removedKeys(_ before: TrackerBuckets, _ after: TrackerBuckets, _ keys: [String]) -> [String] {
    keys.filter { remoteState(before, $0)?.status != nil && remoteState(after, $0)?.status == nil }
  }

  /// Titles of the lists of a tracker, to judge a mass removal.
  static func knownCount(_ buckets: TrackerBuckets) -> Int {
    Set(buckets.watched.keys).union(buckets.planned.keys).union(buckets.items.keys).count
  }

  /// Whether the removals look like a failed answer rather than a cleanup (an empty or cut list): they are then ignored.
  static func suspiciousRemovals(_ removed: Int, known: Int) -> Bool {
    removed > 10 && Double(removed) > Double(known) * 0.3
  }

  /// Episodes watched on the tracker, counted across the seasons.
  static func remoteProgress(_ state: RemoteState?, _ entry: LibraryEntry) -> Int {
    guard let state else { return 0 }
    if entry.type == .movie { return state.all ? 1 : 0 }
    if state.all { return LibraryLogic.availableEpisodes(entry) }
    if let last = state.last { return LibraryLogic.absoluteEpisode(entry.seasons, season: last.season, number: last.number) }
    var highest = 0
    for (season, numbers) in state.episodes {
      guard let number = numbers.last else { continue }
      highest = max(highest, LibraryLogic.absoluteEpisode(entry.seasons, season: season, number: number))
    }
    return highest
  }

  private static func isWatching(_ status: ListStatus?) -> Bool {
    status == .current || status == .completed
  }

  /// The status of the library after a change on the tracker, see `mergeState`.
  private static func mergedStatus(
    _ entry: LibraryEntry, _ before: RemoteState?, _ after: RemoteState?, raised: Bool, lowered: Bool, finished: Bool
  ) -> ListStatus? {
    let changed = before?.status != after?.status
    guard let after, let status = after.status else {
      // Removed on the tracker: removed here too, unless the title was moved to another list of Tsumi in the meantime.
      guard let before, let previous = before.status else { return entry.status }
      if entry.status != previous && !(isWatching(entry.status) && isWatching(previous)) { return entry.status }
      let untouched = lowered || entry.progress == 0 || entry.status == .planning || before.explicit
      return untouched ? nil : entry.status
    }
    let natural: ListStatus = status == .current && finished && !after.explicit ? .completed : status
    guard let current = entry.status else { return changed || raised ? natural : nil }
    if after.explicit {
      // A title already on the Tsumi list when the tracker is read for the first time keeps its status.
      if before == nil { return current == .planning || raised ? natural : current }
      if changed { return natural }
      return raised && current == .planning ? .current : current
    }
    if status == .planning { return lowered && isWatching(current) ? .planning : current }
    if status == .dropped {
      return changed && (before != nil || current == .planning || current == .current) ? .dropped : current
    }
    if before?.status == .dropped && current == .dropped { return natural }
    if raised || current == .planning { return natural }
    if lowered && current == .completed { return natural }
    return current
  }

  /// A change on the tracker applied to the library. What was changed in Tsumi and is not sent yet wins, except that a
  /// higher progress is always kept. A rewatch in progress is left alone. `before` is nil the first time, `entry` is
  /// the entry or a new one (`isNew`). The same value when nothing changes.
  static func mergeState(
    _ entry: LibraryEntry, before: RemoteState?, after: RemoteState?, pending: PendingChange?, now: Double, isNew: Bool = false
  ) -> LibraryEntry {
    var next = entry
    if entry.status != .repeating {
      let progress = remoteProgress(after, entry)
      let previous = remoteProgress(before, entry)
      let raised = progress > entry.progress && pending?.unwatch != true
      let lowered = progress < previous && entry.progress == previous && pending?.progress != true
      if raised || lowered { next.progress = progress }
      let total = entry.total ?? 0
      let finished = entry.ended == true && total > 0 && next.progress >= total
      if pending?.status != true {
        next.status = mergedStatus(entry, before, after, raised: raised, lowered: lowered, finished: finished)
      }
      if next.status == nil { next.progress = 0 }
      if next.type == .movie && next.status != nil { next.progress = next.status == .completed ? 1 : 0 }
      if next.status == .completed && entry.status != .completed {
        let at = after?.at ?? 0
        next.completedAt = at > 0 ? FuzzyDate.from(LibraryLogic.date(at)) : nil
      } else if next.status != .completed && next.status != entry.status {
        next.completedAt = nil
      }
    }
    let score = after?.score ?? 0
    let previousScore = before?.score ?? 0
    if pending?.score != true && score != previousScore {
      if score > 0 {
        if before != nil || entry.score == 0 { next.score = Double(score) }
      } else if Int(entry.score.rounded()) == previousScore {
        next.score = 0
      }
    }
    if !isNew && next.status == entry.status && next.progress == entry.progress && next.score == entry.score { return entry }
    let at = after?.at ?? 0
    if at > 0 {
      next.updatedAt = min(at, now)
    } else {
      next.updatedAt = isNew ? now : entry.updatedAt
    }
    if isNew {
      next.addedAt = next.updatedAt
    } else {
      next.updatedAt = max(next.updatedAt, entry.updatedAt)
    }
    return next
  }

  /// A new entry for a title met on a tracker: the rest comes from TMDB (LibraryStore).
  static func trackerEntry(_ key: String, title: RemoteTitle?, now: Double) -> LibraryEntry? {
    guard let parsed = LibraryLogic.parseKey(key) else { return nil }
    var media = LibraryMedia()
    media.id = "tmdb-\(parsed.id)"
    media.idTmdb = parsed.id
    media.isTmdb = true
    media.format = parsed.type == .movie ? MediaFormat.movie.rawValue : MediaFormat.tv.rawValue
    if let name = title?.title { media.title = MediaTitle(romaji: name, english: name, native: name, userPreferred: name) }
    media.seasonYear = title?.year
    if parsed.type == .movie { media.episodes = 1 }
    return LibraryLogic.createEntry(key, media: media, now: now)
  }

  // MARK: - Library → tracker

  /// What changed between two versions of an entry, for the trackers. nil when there is nothing to send.
  static func pendingOf(before: LibraryEntry?, after: LibraryEntry?, now: Double) -> PendingChange? {
    var pending = PendingChange(at: now)
    if before?.status != after?.status { pending.status = true }
    // A rewatch starts again from 0: the episodes stay watched on the trackers.
    if let after, after.status != nil, after.status != .repeating, before?.status != .repeating {
      let previous = before?.progress ?? 0
      if previous != after.progress {
        pending.progress = true
        if after.progress > previous { pending.from = previous }
        if after.type == .tv && after.progress < previous { pending.unwatch = true }
      }
    }
    if (before?.score ?? 0) != (after?.score ?? 0) { pending.score = true }
    return pending.status || pending.progress || pending.score ? pending : nil
  }

  /// Two pending changes of the same title sent together: `second` is the latest.
  static func mergePending(_ first: PendingChange?, _ second: PendingChange) -> PendingChange {
    guard let first else { return second }
    // The progress before both changes: everything above it is sent. `from` is 0 without a change of the progress.
    let from = first.progress && second.progress ? min(first.from, second.from) : max(first.from, second.from)
    return PendingChange(
      at: second.at,
      status: first.status || second.status,
      progress: first.progress || second.progress,
      from: from,
      unwatch: first.unwatch || second.unwatch,
      score: first.score || second.score,
      attempts: second.attempts
    )
  }

  /// Every field of an entry, for "Send my library".
  static func fullPending(_ entry: LibraryEntry) -> PendingChange {
    PendingChange(at: 0, status: entry.status != nil, progress: entry.status != nil && entry.progress > 0, score: entry.score > 0)
  }

  /// from + 1 ... to
  private static func range(_ from: Int, _ to: Int) -> [Int] {
    to > from ? Array((from + 1)...to) : []
  }

  /// Episodes of the tracker counted across the seasons.
  private static func watchedSet(_ state: RemoteState?, _ entry: LibraryEntry) -> Set<Int> {
    var result = Set<Int>()
    for (season, numbers) in state?.episodes ?? [:] {
      for number in numbers { result.insert(LibraryLogic.absoluteEpisode(entry.seasons, season: season, number: number)) }
    }
    return result
  }

  /// What to send to a tracker for a title, empty when it already knows.
  /// The history of Trakt, Simkl and MDBList is never erased by removing a title from the list: only episodes marked as
  /// not watched are taken out of it. `entry` is nil when the title left the library, `playing` is the episode in the
  /// player (its scrobble marks it watched), 0 when there is none.
  static func operations(
    _ tracker: LibraryTracker, _ entry: LibraryEntry?, _ state: RemoteState?, _ pending: PendingChange, playing: Int = 0
  ) -> TrackerOperations {
    var ops = TrackerOperations()
    let status = entry?.status
    let known = entry.map { remoteProgress(state, $0) } ?? 0
    if pending.progress, let entry, status != nil, status != .repeating {
      if entry.type == .movie {
        if entry.progress > 0 && state?.all != true && playing != 1 { ops.watch = [1] }
      } else {
        let seen = watchedSet(state, entry)
        let missing = range(max(known, pending.from), entry.progress).filter { $0 != playing && !seen.contains($0) }
        if !missing.isEmpty { ops.watch = missing }
        if pending.unwatch && known > entry.progress {
          let above = tracker == .simkl ? range(entry.progress, known) : seen.filter { $0 > entry.progress }.sorted()
          if !above.isEmpty { ops.unwatch = above }
        }
      }
    }
    if pending.status {
      if tracker == .simkl {
        setSimklList(&ops, entry, state)
      } else {
        setLists(&ops, tracker, entry, state, known: known)
      }
    }
    if pending.score {
      let score = entry.map { Int($0.score.rounded()) } ?? 0
      let remote = state?.score ?? 0
      if score > 0 && score != remote { ops.rate = min(max(score, 1), 10) }
      if score == 0 && remote > 0 { ops.unrate = true }
    }
    return ops
  }

  /// Watchlist and dropped shows of Trakt and MDBList.
  private static func setLists(_ ops: inout TrackerOperations, _ tracker: LibraryTracker, _ entry: LibraryEntry?, _ state: RemoteState?, known: Int) {
    let planned = state?.planned == true
    let dropped = state?.dropped == true
    guard let entry, let status = entry.status else {
      if planned { ops.unplan = true }
      return
    }
    if status == .planning && !planned { ops.plan = true }
    if status != .planning && planned { ops.unplan = true }
    guard entry.type == .tv else { return }
    // MDBList only drops a show of its history.
    if status == .dropped && !dropped && (tracker == .trakt || known > 0 || ops.watch != nil) { ops.drop = true }
    if status != .dropped && dropped { ops.undrop = true }
  }

  private static func setSimklList(_ ops: inout TrackerOperations, _ entry: LibraryEntry?, _ state: RemoteState?) {
    guard let entry, let status = entry.status else {
      if state?.status == .planning { ops.remove = true }
      return
    }
    if status == state?.status || status == .repeating { return }
    switch status {
    case .planning: ops.to = "plantowatch"
    case .dropped: ops.to = "dropped"
    case .completed: ops.to = "completed"
    case .paused, .current, .repeating:
      // Movies have no "watching" or "hold" on Simkl: it would mark them completed.
      if entry.type == .tv { ops.to = status == .paused ? "hold" : "watching" }
    }
  }

  // MARK: - Requests

  private static func bySeason(_ episodes: [SeasonEpisode], at: String? = nil) -> [[String: Any]] {
    var order: [Int] = []
    var seasons: [Int: [[String: Any]]] = [:]
    for episode in episodes {
      if seasons[episode.season] == nil { order.append(episode.season) }
      var item: [String: Any] = ["number": episode.number]
      if let at, !at.isEmpty { item["watched_at"] = at }
      seasons[episode.season, default: []].append(item)
    }
    return order.map { season -> [String: Any] in
      ["number": season, "episodes": seasons[season] ?? []]
    }
  }

  /// Requests of a kind of change, grouped.
  private static func grouped(
    _ changes: [TrackerChange], _ kind: TrackerOperations.Kind, _ path: String, _ item: (TrackerChange) -> [String: Any]
  ) -> [TrackerRequest] {
    let concerned = changes.filter { $0.ops.has(kind) }
    var requests: [TrackerRequest] = []
    var start = 0
    while start < concerned.count {
      let slice = Array(concerned[start..<min(start + batch, concerned.count)])
      let movies = slice.filter { $0.type == .movie }.map(item)
      let shows = slice.filter { $0.type == .tv }.map(item)
      var body: [String: Any] = [:]
      if !movies.isEmpty { body["movies"] = movies }
      if !shows.isEmpty { body["shows"] = shows }
      requests.append(TrackerRequest(path: path, kind: kind, keys: slice.map { $0.key }, body: body))
      start += batch
    }
    return requests
  }

  private static func ids(_ change: TrackerChange) -> [String: Any] {
    ["ids": ["tmdb": change.id] as [String: Any]]
  }

  private static func rated(_ change: TrackerChange) -> [String: Any] {
    var item = ids(change)
    item["rating"] = change.ops.rate ?? 0
    return item
  }

  private static func watchedItem(_ change: TrackerChange) -> [String: Any] {
    var item = ids(change)
    if change.type == .movie {
      item["watched_at"] = change.at
    } else {
      item["seasons"] = bySeason(change.watch, at: change.at)
    }
    return item
  }

  private static func unwatchedItem(_ change: TrackerChange) -> [String: Any] {
    var item = ids(change)
    if change.type == .tv { item["seasons"] = bySeason(change.unwatch) }
    return item
  }

  /// Requests for a tracker, in the order they must be sent.
  static func requests(for tracker: LibraryTracker, _ changes: [TrackerChange]) -> [TrackerRequest] {
    switch tracker {
    case .simkl: return simklRequests(changes)
    case .trakt: return traktRequests(changes)
    case .mdblist: return mdblistRequests(changes)
    }
  }

  private static func traktRequests(_ changes: [TrackerChange]) -> [TrackerRequest] {
    var requests: [TrackerRequest] = []
    requests += grouped(changes, .watch, "/sync/history", watchedItem)
    requests += grouped(changes, .unwatch, "/sync/history/remove", unwatchedItem)
    requests += grouped(changes, .plan, "/sync/watchlist", ids)
    requests += grouped(changes, .unplan, "/sync/watchlist/remove", ids)
    requests += grouped(changes, .drop, "/users/hidden/dropped", ids)
    requests += grouped(changes, .undrop, "/users/hidden/dropped/remove", ids)
    requests += grouped(changes, .rate, "/sync/ratings", rated)
    requests += grouped(changes, .unrate, "/sync/ratings/remove", ids)
    return requests
  }

  private static func mdblistRequests(_ changes: [TrackerChange]) -> [TrackerRequest] {
    let listed: (TrackerChange) -> [String: Any] = { change in ["tmdb": change.id] }
    let dropped: (TrackerChange) -> [String: Any] = { change in
      var item = ids(change)
      item["dropped_at"] = change.at
      return item
    }
    let scored: (TrackerChange) -> [String: Any] = { change in
      var item = rated(change)
      item["rated_at"] = change.at
      return item
    }
    var requests: [TrackerRequest] = []
    requests += grouped(changes, .watch, "/sync/watched", watchedItem)
    requests += grouped(changes, .unwatch, "/sync/watched/remove", unwatchedItem)
    requests += grouped(changes, .plan, "/watchlist/items/add", listed)
    requests += grouped(changes, .unplan, "/watchlist/items/remove", listed)
    requests += grouped(changes, .drop, "/sync/dropped", dropped)
    requests += grouped(changes, .undrop, "/sync/dropped/remove", ids)
    requests += grouped(changes, .rate, "/sync/ratings", scored)
    requests += grouped(changes, .unrate, "/sync/ratings/remove", ids)
    return requests
  }

  /// Simkl: the history takes the episodes and the list in one call (a list call after it would undo what Simkl
  /// decided), a title with no episode to add only changes list.
  private static func simklRequests(_ changes: [TrackerChange]) -> [TrackerRequest] {
    let simklIds: (TrackerChange) -> [String: Any] = { change in
      ["ids": ["tmdb": String(change.id)] as [String: Any]]
    }
    var history: [TrackerChange] = []
    var lists: [TrackerChange] = []
    for change in changes {
      if change.ops.watch != nil || change.ops.to == "completed" {
        var watched = change
        watched.ops.watch = change.ops.watch ?? []
        history.append(watched)
      } else {
        lists.append(change)
      }
    }
    var requests: [TrackerRequest] = []
    requests += grouped(changes, .unwatch, "/sync/history/remove") { change in
      var item = simklIds(change)
      item["seasons"] = bySeason(change.unwatch)
      return item
    }
    requests += grouped(history, .watch, "/sync/history") { change in
      var item = simklIds(change)
      if !change.at.isEmpty { item["watched_at"] = change.at }
      if let to = change.ops.to { item["status"] = to }
      // A completed show without episodes is marked watched as a whole.
      if change.type == .tv && change.ops.to != "completed" { item["seasons"] = bySeason(change.watch, at: change.at) }
      return item
    }
    requests += grouped(lists, .to, "/sync/add-to-list") { change in
      var item = simklIds(change)
      item["to"] = change.ops.to ?? ""
      return item
    }
    requests += grouped(changes, .remove, "/sync/history/remove", simklIds)
    requests += grouped(changes, .rate, "/sync/ratings") { change in
      var item = simklIds(change)
      item["rating"] = change.ops.rate ?? 0
      return item
    }
    requests += grouped(changes, .unrate, "/sync/ratings/remove", simklIds)
    return requests
  }

  /// The buckets after the operations of a request were accepted: the next reading then shows no difference for them.
  /// `changes`: those of the request.
  static func withSent(
    _ buckets: TrackerBuckets, _ tracker: LibraryTracker, _ changes: [TrackerChange], _ kind: TrackerOperations.Kind, now: Double
  ) -> TrackerBuckets {
    var next = buckets
    for change in changes {
      let sentAt = time(change.at)
      let at = sentAt > 0 ? sentAt : now
      if tracker == .simkl {
        sentToSimkl(&next, change, kind, at: at)
      } else {
        sentToLists(&next, change, kind, at: at)
      }
    }
    return next
  }

  private static func sentToSimkl(_ next: inout TrackerBuckets, _ change: TrackerChange, _ kind: TrackerOperations.Kind, at: Double) {
    if kind == .remove {
      next.items[change.key] = nil
      return
    }
    var item = next.items[change.key] ?? RemoteItem(status: .current, at: at)
    if kind == .watch || kind == .to, let status = simklStatus(change.ops.to) { item.status = status }
    if kind == .watch {
      if change.type == .movie {
        item.status = .completed
      } else if let last = change.watch.last {
        item.last = last
      }
      item.at = at
    }
    if kind == .unwatch {
      if let first = change.unwatch.first {
        item.last = first.number > 1 ? SeasonEpisode(season: first.season, number: first.number - 1) : nil
      }
      item.all = false
    } else {
      item.all = item.status == .completed
    }
    if kind == .rate { item.score = change.ops.rate ?? item.score }
    if kind == .unrate { item.score = 0 }
    next.items[change.key] = item
  }

  private static func sentToLists(_ next: inout TrackerBuckets, _ change: TrackerChange, _ kind: TrackerOperations.Kind, at: Double) {
    let key = change.key
    switch kind {
    case .watch:
      if change.type == .movie {
        next.watched[key] = RemoteWatched(plays: (next.watched[key]?.plays ?? 0) + 1, at: at)
      } else {
        var episodes = next.watched[key]?.episodes ?? [:]
        for episode in change.watch {
          var numbers = Set(episodes[episode.season] ?? [])
          numbers.insert(episode.number)
          episodes[episode.season] = numbers.sorted()
        }
        next.watched[key] = RemoteWatched(episodes: episodes, at: at)
      }
    case .unwatch:
      guard var episodes = next.watched[key]?.episodes else { return }
      for episode in change.unwatch {
        episodes[episode.season]?.removeAll { $0 == episode.number }
        if episodes[episode.season]?.isEmpty == true { episodes[episode.season] = nil }
      }
      if episodes.isEmpty {
        next.watched[key] = nil
      } else {
        next.watched[key]?.episodes = episodes
      }
    case .plan: next.planned[key] = at
    case .unplan: next.planned[key] = nil
    case .drop: next.dropped[key] = at
    case .undrop: next.dropped[key] = nil
    case .rate: next.rated[key] = change.ops.rate
    case .unrate: next.rated[key] = nil
    case .to, .remove: break
    }
  }
}
