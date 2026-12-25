import Foundation
import Observation

// Port of common/modules/library/sync.js: movies & series library ↔ Trakt, Simkl and MDBList (rules in
// LibrarySyncPlan.swift, accounts in TraktService, SimklService and MDBListService). A tracker is read after a change in
// Tsumi, every quarter of an hour and when it is connected: one request tells whether anything changed. Only what is
// changed in Tsumi is sent; "Send my library" of the settings sends everything.
// Titles matched with an anime stay on AniList / MyAnimeList.

/// What is known of a tracker, kept between two launches.
struct LibraryTrackerState: Codable {
  var user = ""
  /// Dates of the last changes given by the tracker ("movies.watched_at" → date), nil: never read.
  var activities: [String: String]? = nil
  var buckets = TrackerBuckets()
  /// Last complete sync, milliseconds.
  var at: Double = 0
  /// Simkl titles without a TMDB id: library key by IMDb id, "" when TMDB does not have them.
  var resolved: [String: String] = [:]
}

private struct LibrarySyncFile: Codable {
  /// By `LibraryTracker` raw value, as `pending`.
  var trackers: [String: LibraryTrackerState] = [:]
  /// Changes of Tsumi waiting to be sent, by library key.
  var pending: [String: [String: PendingChange]] = [:]
}

private struct LibrarySyncError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

@Observable
@MainActor
final class LibrarySync {
  static let shared = LibrarySync()

  /// State of a tracker for the settings.
  struct Status: Equatable {
    var busy = false
    var text = ""
    var error = ""
    /// Last complete sync.
    var at: Date?
    /// Titles waiting to be sent.
    var pending = 0
  }

  private(set) var statuses: [LibraryTracker: Status] = [:]

  private static let firstDelay: TimeInterval = 40
  private static let interval: TimeInterval = 15 * 60
  private static let editDelay: TimeInterval = 4
  /// While the edited title plays: its scrobble marks it watched, sent here only if that failed.
  private static let playingDelay: TimeInterval = 2 * 60
  private static let maxAttempts = 5

  @ObservationIgnored private var file = LibrarySyncFile()
  /// False while the files cannot be read (device locked since its restart): nothing is synced until they were.
  @ObservationIgnored private var isLoaded = false
  @ObservationIgnored private let writer = LibraryWriter<LibrarySyncFile>(url: LibraryFiles.syncURL, delay: 1)
  @ObservationIgnored private var waiting = Set<LibraryTracker>()
  @ObservationIgnored private var running: Task<Void, Never>?
  @ObservationIgnored private var timer: Task<Void, Never>?
  @ObservationIgnored private var timerAt = Date.distantPast
  @ObservationIgnored private var loopTask: Task<Void, Never>?
  @ObservationIgnored private var startedAt = Date.distantPast
  @ObservationIgnored private var lastSync = Date.distantPast
  @ObservationIgnored private var wasOnline = true
  @ObservationIgnored private var wasConnected = Set<LibraryTracker>()

  private init() {
    loadIfNeeded()
  }

  // MARK: - Trackers

  func status(_ tracker: LibraryTracker) -> Status {
    statuses[tracker] ?? Status()
  }

  static func isConnected(_ tracker: LibraryTracker) -> Bool {
    switch tracker {
    case .simkl: return SimklService.shared.isConnected
    case .trakt: return TraktService.shared.isConnected
    case .mdblist: return MDBListService.shared.isConnected
    }
  }

  /// Connected, and not turned off in the settings.
  static func isActive(_ tracker: LibraryTracker) -> Bool {
    guard isConnected(tracker) else { return false }
    let settings = AppSettings.shared.values
    switch tracker {
    case .simkl: return settings.simklLibrary
    case .trakt: return settings.traktLibrary
    case .mdblist: return settings.mdblistLibrary
    }
  }

  /// Trackers the library is synced with.
  var activeTrackers: [LibraryTracker] {
    LibraryTracker.allCases.filter { Self.isActive($0) }
  }

  /// Whether the episodes watched of a title reach a tracker through My Lists, with their own queue.
  func tells(_ tracker: LibraryTracker, about media: Media) -> Bool {
    guard AppSettings.shared.values.playerAutocomplete, Self.isActive(tracker), LibraryStore.isTrackable(media),
          let key = LibraryLogic.libraryKey(media) else { return false }
    return !Self.isAnime(key)
  }

  var isBusy: Bool {
    activeTrackers.contains { status($0).busy }
  }

  private static func scrobbles(_ tracker: LibraryTracker) -> Bool {
    let settings = AppSettings.shared.values
    switch tracker {
    case .simkl: return settings.simklScrobble
    case .trakt: return settings.traktScrobble
    case .mdblist: return settings.mdblistScrobble
    }
  }

  private static func userName(_ tracker: LibraryTracker) -> String {
    switch tracker {
    case .simkl: return SimklService.shared.userName
    case .trakt: return TraktService.shared.userName
    case .mdblist: return MDBListService.shared.userName
    }
  }

  private static func request(_ tracker: LibraryTracker, _ method: String, _ path: String, body: [String: Any]?) async -> (status: Int, json: Any?) {
    switch tracker {
    case .simkl: return await SimklService.shared.request(method, path, body: body)
    case .trakt: return await TraktService.shared.request(method, path, body: body)
    case .mdblist: return await MDBListService.shared.request(method, path, body: body)
    }
  }

  // MARK: - Storage

  private func loadIfNeeded() {
    // While the library itself cannot be read, an empty one is not the one of the user.
    guard !isLoaded, LibraryStore.shared.isReady, let data = LibraryFiles.data(LibraryFiles.syncURL) else { return }
    isLoaded = true
    if LibraryStore.shared.wasDamaged {
      // The library starts again from the trackers: they are read whole, and nothing is sent.
      writer.save(file)
    } else if !data.isEmpty {
      if let stored = try? JSONDecoder().decode(LibrarySyncFile.self, from: data) {
        file = stored
      } else {
        LibraryFiles.setAside(LibraryFiles.syncURL)
      }
    }
    for tracker in LibraryTracker.allCases {
      let state = file.trackers[tracker.rawValue]
      let at = state?.at ?? 0
      report(tracker) { status in
        status.at = at > 0 ? LibraryLogic.date(at) : nil
        status.pending = self.pending(tracker).count
      }
    }
  }

  private func pending(_ tracker: LibraryTracker) -> [String: PendingChange] {
    file.pending[tracker.rawValue] ?? [:]
  }

  private func savePending(_ tracker: LibraryTracker, _ pending: [String: PendingChange]) {
    file.pending[tracker.rawValue] = pending
    writer.save(file)
    report(tracker) { $0.pending = pending.count }
  }

  private func saveState(_ tracker: LibraryTracker, _ state: LibraryTrackerState) {
    file.trackers[tracker.rawValue] = state
    writer.save(file)
  }

  private func report(_ tracker: LibraryTracker, _ change: (inout Status) -> Void) {
    var status = statuses[tracker] ?? Status()
    change(&status)
    statuses[tracker] = status
  }

  /// Writes the waiting changes now. Blocking: call it off the main thread.
  nonisolated func saveNow() {
    writer.flush()
  }

  // MARK: - Requests

  private nonisolated static func call(_ tracker: LibraryTracker, _ method: String, _ path: String, body: [String: Any]? = nil) async -> (status: Int, json: Any?) {
    var attempt = 0
    while true {
      let result = await request(tracker, method, path, body: body)
      guard tracker == .simkl, method == "POST", attempt < 3, SimklService.writeLocked(result) else { return result }
      attempt += 1
      try? await Task.sleep(nanoseconds: UInt64(SimklService.writeLock * 1_000_000_000))
    }
  }

  private nonisolated static func failure(_ tracker: LibraryTracker, _ status: Int) -> LibrarySyncError {
    switch status {
    case 0: return LibrarySyncError(message: "\(tracker.name) did not answer.")
    case 401, 403: return LibrarySyncError(message: "\(tracker.name) refused the connection, connect the account again.")
    case 429: return LibrarySyncError(message: "\(tracker.name) asks to wait before the next sync.")
    default: return LibrarySyncError(message: "\(tracker.name) answered with an error (\(status)).")
    }
  }

  private nonisolated static func get(_ tracker: LibraryTracker, _ path: String) async throws -> Any? {
    let result = await call(tracker, "GET", path)
    guard result.status == 200 else { throw failure(tracker, result.status) }
    return result.json
  }

  /// Dates of the last changes of an account, its nested objects flattened ("tv_shows.rated_at").
  private nonisolated static func activities(_ tracker: LibraryTracker, _ path: String) async throws -> [String: String] {
    // An answer that is not one (captive portal) must not be taken for an account without any change.
    guard let answer = try await get(tracker, path) as? [String: Any] else { throw failure(tracker, 0) }
    var dates: [String: String] = [:]
    for (name, value) in answer {
      if let block = value as? [String: Any] {
        for (field, date) in block {
          if let date = date as? String { dates["\(name).\(field)"] = date }
        }
      } else if let date = value as? String {
        dates[name] = date
      }
    }
    return dates
  }

  // MARK: - Trakt

  /// Every page of a Trakt answer. Trakt may send smaller pages than asked: an empty or repeated page is the end.
  private nonisolated static func traktPages(_ path: String, limit: Int) async throws -> [[String: Any]] {
    var rows: [[String: Any]] = []
    var seen = Set<Int>()
    let separator = path.contains("?") ? "&" : "?"
    for page in 1...400 {
      guard let data = try await get(.trakt, "\(path)\(separator)page=\(page)&limit=\(limit)") as? [Any] else { throw failure(.trakt, 0) }
      var fresh: [[String: Any]] = []
      for element in data {
        guard let row = element as? [String: Any], let item = row.dict("movie") ?? row.dict("show"),
              let id = item.dict("ids")?.int("trakt"), seen.insert(id).inserted else { continue }
        fresh.append(row)
      }
      if fresh.isEmpty { break }
      rows += fresh
    }
    return rows
  }

  private nonisolated static func pullTrakt(_ state: LibraryTrackerState) async throws -> LibraryTrackerState {
    let after = try await activities(.trakt, "/sync/last_activities")
    let before = state.activities
    func moved(_ field: String) -> Bool { before == nil || before?[field] != after[field] }
    var buckets = state.buckets
    if moved("movies.watched_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .watched, .movie, try await traktPages("/sync/watched/movies", limit: 250))
    }
    if moved("episodes.watched_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .watched, .tv, try await traktPages("/sync/watched/shows?extended=progress", limit: 100))
    }
    if moved("movies.watchlisted_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .planned, .movie, try await traktPages("/sync/watchlist/movies/rank/asc", limit: 250))
    }
    if moved("shows.watchlisted_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .planned, .tv, try await traktPages("/sync/watchlist/shows/rank/asc", limit: 250))
    }
    if moved("movies.rated_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .rated, .movie, try await traktPages("/sync/ratings/movies", limit: 250))
    }
    if moved("shows.rated_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .rated, .tv, try await traktPages("/sync/ratings/shows", limit: 250))
    }
    if moved("shows.dropped_at") || moved("shows.hidden_at") {
      buckets = LibrarySyncPlan.withTraktRows(buckets, .dropped, .tv, try await traktPages("/users/hidden/dropped?type=show", limit: 250))
    }
    var next = state
    next.activities = after
    next.buckets = buckets
    return next
  }

  // MARK: - MDBList

  /// Every page of a MDBList answer, its lists joined.
  private nonisolated static func mdblistPages(_ path: String) async throws -> (movies: [[String: Any]], shows: [[String: Any]], episodes: [[String: Any]]) {
    let limit = 1000
    var movies: [[String: Any]] = []
    var shows: [[String: Any]] = []
    var episodes: [[String: Any]] = []
    var offset = 0
    for _ in 0..<400 {
      guard let data = try await get(.mdblist, "\(path)?limit=\(limit)&offset=\(offset)") as? [String: Any] else { throw failure(.mdblist, 0) }
      let before = movies.count + shows.count + episodes.count
      movies += data.array("movies")
      shows += data.array("shows")
      episodes += data.array("episodes")
      let count = movies.count + shows.count + episodes.count - before
      let pagination = data.dict("pagination")
      guard count > 0, pagination?.bool("has_more") == true else { break }
      let step = pagination?.int("limit") ?? 0
      offset += step > 0 ? step : limit
    }
    return (movies, shows, episodes)
  }

  private nonisolated static func pullMdblist(_ state: LibraryTrackerState) async throws -> LibraryTrackerState {
    let after = try await activities(.mdblist, "/sync/last_activities")
    let before = state.activities
    func moved(_ fields: String...) -> Bool { before == nil || fields.contains { before?[$0] != after[$0] } }
    var buckets = state.buckets
    if moved("watched_at", "episode_watched_at", "season_watched_at") {
      let rows = try await mdblistPages("/sync/watched")
      buckets = LibrarySyncPlan.withMdblistWatched(buckets, movies: rows.movies, episodes: rows.episodes)
    }
    if moved("watchlisted_at") {
      let rows = try await mdblistPages("/watchlist/items")
      buckets = LibrarySyncPlan.withMdblistRows(buckets, .planned, movies: rows.movies, shows: rows.shows)
    }
    if moved("rated_at") {
      let rows = try await mdblistPages("/sync/ratings")
      buckets = LibrarySyncPlan.withMdblistRows(buckets, .rated, movies: rows.movies, shows: rows.shows)
    }
    if moved("dropped_at") {
      let rows = try await mdblistPages("/sync/dropped")
      buckets = LibrarySyncPlan.withMdblistRows(buckets, .dropped, movies: rows.movies, shows: rows.shows)
    }
    var next = state
    next.activities = after
    next.buckets = buckets
    return next
  }

  // MARK: - Simkl

  private nonisolated static let simklLists = ["watching", "plantowatch", "hold", "completed", "dropped", "notinteresting"]

  private nonisolated static func pullSimkl(_ state: LibraryTrackerState) async throws -> LibraryTrackerState {
    // Read before the items: a later change is then seen by the next sync.
    let after = try await activities(.simkl, "/sync/activities")
    let before = state.activities
    var next = state
    next.activities = after
    if let before, before["all"] == after["all"] { return next }
    let since = before?["all"].flatMap { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }.map { "date_from=\($0)" } ?? ""
    let types: [(type: TMDBType, name: String, block: String)] = [(.tv, "shows", "tv_shows"), (.movie, "movies", "movies")]
    for (type, name, block) in types {
      func moved(_ fields: [String]) -> Bool {
        before == nil || fields.contains { before?["\(block).\($0)"] != after["\(block).\($0)"] }
      }
      var rows: [[String: Any]] = []
      if moved(simklLists) {
        let path = "/sync/all-items/\(name)" + (since.isEmpty ? "" : "?" + since)
        rows += (try await get(.simkl, path) as? [String: Any])?.array(name) ?? []
      }
      if before != nil && moved(["rated_at"]) {
        let path = "/sync/ratings/\(name)" + (since.isEmpty ? "" : "?" + since)
        rows += (try await get(.simkl, path) as? [String: Any])?.array(name) ?? []
      }
      await resolveImdb(LibrarySyncPlan.simklUnresolved(rows, type), type, &next.resolved)
      next.buckets = LibrarySyncPlan.withSimklRows(next.buckets, type, rows, resolved: next.resolved)
      if before != nil && moved(["removed_from_list"]) {
        let ids = (try await get(.simkl, "/sync/all-items/\(name)?extended=simkl_ids_only") as? [String: Any])?.array(name) ?? []
        next.buckets = LibrarySyncPlan.withoutRemovedSimkl(next.buckets, type, ids)
      }
    }
    return next
  }

  /// Simkl does not know the TMDB id of every title: found on TMDB by their IMDb id.
  private nonisolated static func resolveImdb(_ imdbIds: [String], _ type: TMDBType, _ resolved: inout [String: String]) async {
    for imdb in imdbIds where resolved[imdb] == nil {
      // Without an answer, asked again by the next sync.
      guard let data = try? await TMDBService.shared.get("/find/\(imdb)", params: ["external_source": "imdb_id"]) else { continue }
      let found = data.array(type == .movie ? "movie_results" : "tv_results").first?.int("id")
      resolved[imdb] = found.map { LibraryLogic.key($0, type) } ?? ""
    }
  }

  // MARK: - Tracker → library

  private nonisolated static func pull(_ tracker: LibraryTracker, _ state: LibraryTrackerState) async throws -> LibraryTrackerState {
    switch tracker {
    case .simkl: return try await pullSimkl(state)
    case .trakt: return try await pullTrakt(state)
    case .mdblist: return try await pullMdblist(state)
    }
  }

  /// Titles whose answers differ, without the anime and without a suspicious mass disappearance.
  private nonisolated static func changedTitles(_ before: TrackerBuckets, _ after: TrackerBuckets, anime: AnimapIndex) async -> [String] {
    let keys = LibrarySyncPlan.changedKeys(before, after).filter { anime.tmdbToAnilist[$0] == nil }
    let removed = LibrarySyncPlan.removedKeys(before, after, keys)
    guard LibrarySyncPlan.suspiciousRemovals(removed.count, known: LibrarySyncPlan.knownCount(before)) else { return keys }
    let gone = Set(removed)
    return keys.filter { !gone.contains($0) }
  }

  private func applyChanges(_ tracker: LibraryTracker, _ before: TrackerBuckets, _ after: TrackerBuckets, anime: AnimapIndex) async throws {
    let store = LibraryStore.shared
    let keys = await Self.changedTitles(before, after, anime: anime)
    var done = 0
    var failed = 0
    while done < keys.count {
      let slice = Array(keys[done..<min(done + 40, keys.count)])
      var answers: [String: LibraryAnswer] = [:]
      // The progress of a show needs its episode counts, a new title its poster.
      await store.loadTitles(slice.filter { store.entries[$0]?.infoAt == nil }) { key, answer in
        answers[key] = answer
      }
      let now = LibraryLogic.now()
      let waiting = pending(tracker)
      var saved: [LibraryEntry] = []
      var forgotten: [String] = []
      for key in slice {
        let entry = store.entries[key]
        var title: LibraryTitle?
        switch answers[key] {
        case .found(let found)?:
          title = found
        case .missing?:
          continue // not on TMDB
        case .noAnswer?:
          if key.hasPrefix("tv-") {
            // Read again by the next sync.
            failed += 1
            continue
          }
        case nil:
          break
        }
        guard let known = entry ?? LibrarySyncPlan.trackerEntry(key, title: after.titles[key], now: now) else { continue }
        let base = title.map { LibraryStore.withTitle(known, $0) } ?? known
        let next = LibrarySyncPlan.mergeState(
          base,
          before: LibrarySyncPlan.remoteState(before, key),
          after: LibrarySyncPlan.remoteState(after, key),
          pending: waiting[key],
          now: now,
          isNew: entry == nil
        )
        if LibraryLogic.isEmpty(next) {
          if entry != nil { forgotten.append(key) }
        } else if next != entry {
          saved.append(next)
        }
      }
      store.saveEntries(saved, removed: forgotten)
      done += slice.count
      if keys.count > 40 {
        let text = "\(done) / \(keys.count) titles"
        report(tracker) { $0.text = text }
      }
    }
    if failed > 0 {
      throw LibrarySyncError(message: "TMDB did not answer for \(failed) \(failed == 1 ? "title" : "titles"), the sync starts again later.")
    }
  }

  // MARK: - Library → tracker

  /// Episode in the player for a title whose scrobble goes to this tracker, 0 when there is none.
  private static func playingEpisode(_ tracker: LibraryTracker, _ key: String) -> Int {
    guard scrobbles(tracker), let playing = PlaybackSyncService.shared.playingItem,
          LibraryLogic.libraryKey(playing.media) == key else { return 0 }
    return playing.episode
  }

  /// Date given to the tracker: that of the change, or of the entry for "Send my library".
  private static func changeDate(_ entry: LibraryEntry?, _ pending: PendingChange) -> String {
    var date = Date()
    if pending.at > 0 {
      date = LibraryLogic.date(pending.at)
    } else if let completed = entry?.completedAt, let year = completed.year, let month = completed.month, let day = completed.day,
              let noon = ServiceDates.gregorian.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) {
      date = noon
    } else if let updated = entry?.updatedAt, updated > 0 {
      date = LibraryLogic.date(updated)
    }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }

  private func sendChanges(_ tracker: LibraryTracker, _ known: LibraryTrackerState, anime: AnimapIndex) async throws {
    var state = known
    let waiting = pending(tracker)
    var changes: [TrackerChange] = []
    var settled = Set<String>()
    for (key, change) in waiting {
      let entry = LibraryStore.shared.entries[key]
      let playing = Self.playingEpisode(tracker, key)
      // What the player is about to scrobble is checked again once it is over.
      if playing == 0 {
        settled.insert(key)
      } else {
        schedule(Self.playingDelay)
      }
      guard anime.tmdbToAnilist[key] == nil, let parsed = LibraryLogic.parseKey(key) else { continue }
      let ops = LibrarySyncPlan.operations(tracker, entry, LibrarySyncPlan.remoteState(state.buckets, key), change, playing: playing)
      if ops.isEmpty { continue }
      let watch = await LibraryStore.tmdbNumbers(entry, ops.watch ?? [])
      let unwatch = await LibraryStore.tmdbNumbers(entry, ops.unwatch ?? [])
      changes.append(TrackerChange(key: key, type: parsed.type, id: parsed.id, ops: ops, at: Self.changeDate(entry, change), watch: watch, unwatch: unwatch))
    }
    var refused = Set<String>()
    let requests = LibrarySyncPlan.requests(for: tracker, changes)
    for (index, request) in requests.enumerated() {
      if requests.count > 3 {
        let text = "Sending \(index + 1) / \(requests.count)"
        report(tracker) { $0.text = text }
      }
      let status = await Self.call(tracker, "POST", request.path, body: request.body).status
      AppLog.debug(.library, "\(tracker.name) \(request.path) (\(request.keys.count) titles): \(status)")
      if (200..<300).contains(status) {
        let sent = changes.filter { request.keys.contains($0.key) }
        state.buckets = LibrarySyncPlan.withSent(state.buckets, tracker, sent, request.kind, now: LibraryLogic.now())
        saveState(tracker, state)
        continue
      }
      if status == 0 || status == 401 || status == 403 || status == 429 || status >= 500 { throw Self.failure(tracker, status) }
      if status == 420 {
        report(tracker) { $0.error = "Your \(tracker.name) watchlist is full: the last titles could not be added." }
      } else {
        refused.formUnion(request.keys)
      }
    }
    var left = pending(tracker)
    for key in settled {
      // Changed again meanwhile.
      guard let change = waiting[key], left[key] == change else { continue }
      if refused.contains(key) && change.attempts + 1 < Self.maxAttempts {
        left[key]?.attempts += 1
      } else {
        left[key] = nil
      }
    }
    savePending(tracker, left)
  }

  // MARK: - Running

  private func syncTracker(_ tracker: LibraryTracker) async {
    let started = Date()
    AppLog.info(.library, "\(tracker.name) sync started, \(pending(tracker).count) changes to send")
    report(tracker) { status in
      status.busy = true
      status.error = ""
      status.text = "Reading the changes"
    }
    do {
      // Without it, the anime of the trackers would join the library. Asked for again by each sync.
      let anime = await AnimeMappingsService.shared.animapIndex()
      guard !anime.byAnilist.isEmpty else {
        throw LibrarySyncError(message: "The list of anime could not be loaded, the sync starts again later.")
      }
      let user = Self.userName(tracker)
      var state = LibraryTrackerState()
      state.user = user
      if let stored = file.trackers[tracker.rawValue] {
        if !user.isEmpty && !stored.user.isEmpty && user != stored.user {
          // Another account.
          savePending(tracker, [:])
        } else {
          state = stored
        }
      }
      let known = state.buckets
      state = try await Self.pull(tracker, state)
      try await applyChanges(tracker, known, state.buckets, anime: anime)
      // On disk before the answers it comes from: they would not be read again.
      await Self.flushLibrary()
      // Disconnected meanwhile (`forget`).
      guard Self.isConnected(tracker) else { throw LibrarySyncError(message: "\(tracker.name) was disconnected.") }
      if !user.isEmpty { state.user = user }
      state.at = LibraryLogic.now()
      saveState(tracker, state)
      try await sendChanges(tracker, state, anime: anime)
      let at = LibraryLogic.date(state.at)
      AppLog.info(.library, "\(tracker.name) sync done in \(AppLog.elapsed(since: started)), \(pending(tracker).count) changes left")
      report(tracker) { status in
        status.busy = false
        status.text = ""
        status.at = at
      }
    } catch {
      let message = (error as? LibrarySyncError)?.message ?? "\(tracker.name) sync failed."
      AppLog.failure(.library, "\(tracker.name): \(message)", error)
      report(tracker) { status in
        status.busy = false
        status.text = ""
        status.error = message
      }
    }
  }

  private nonisolated static func flushLibrary() async {
    let store = await LibraryStore.shared
    store.saveNow()
  }

  /// Syncs the library with a tracker, or with every connected one. One at a time.
  func sync(_ only: LibraryTracker? = nil) async {
    loadIfNeeded()
    guard isLoaded else { return }
    let asked: [LibraryTracker] = only.map { [$0] } ?? LibraryTracker.allCases
    for tracker in asked where Self.isActive(tracker) { waiting.insert(tracker) }
    if running == nil {
      running = Task { @MainActor in
        while let tracker = LibraryTracker.allCases.first(where: { self.waiting.contains($0) }) {
          self.waiting.remove(tracker)
          if Self.isActive(tracker) { await self.syncTracker(tracker) }
        }
        self.lastSync = Date()
        self.running = nil
      }
    }
    await running?.value
    // Posters and episode counts still missing.
    await LibraryStore.shared.refreshLibrary()
  }

  /// Sends every title of the library to a tracker. What it already knows is left out.
  func sendLibrary(_ tracker: LibraryTracker) async {
    loadIfNeeded()
    guard isLoaded, Self.isActive(tracker) else { return }
    var waiting = pending(tracker)
    for entry in LibraryStore.shared.entries.values where !Self.isAnime(entry.key) {
      let full = LibrarySyncPlan.fullPending(entry)
      var change = LibrarySyncPlan.mergePending(full, waiting[entry.key] ?? full)
      change.at = 0 // the dates of the entries
      waiting[entry.key] = change
    }
    savePending(tracker, waiting)
    await sync(tracker)
  }

  /// Anime have their list on AniList or MyAnimeList.
  private static func isAnime(_ key: String) -> Bool {
    guard let parsed = LibraryLogic.parseKey(key) else { return false }
    return AnimeMappingsService.shared.loadedAnilistId(tmdbId: parsed.id, type: parsed.type) != nil
  }

  /// A sync in `delay` seconds, or the one already planned when it is sooner.
  private func schedule(_ delay: TimeInterval) {
    let at = Date().addingTimeInterval(delay)
    // Planned before a suspension of the app and late since: planned again.
    if timer != nil, timerAt <= at, timerAt > Date() { return }
    timer?.cancel()
    timerAt = at
    timer = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(max(delay, 0) * 1_000_000_000))
      if Task.isCancelled { return }
      self.timer = nil
      if ServiceNetworkMonitor.shared.isOnline { await self.sync() }
    }
  }

  /// Keeps what a tracker has to be told, then syncs shortly after.
  private func edited(_ before: LibraryEntry?, _ after: LibraryEntry?) {
    loadIfNeeded()
    guard let key = (after ?? before)?.key, !Self.isAnime(key),
          let change = LibrarySyncPlan.pendingOf(before: before, after: after, now: LibraryLogic.now()) else { return }
    var told = false
    for tracker in activeTrackers {
      var waiting = pending(tracker)
      waiting[key] = LibrarySyncPlan.mergePending(waiting[key], change)
      savePending(tracker, waiting)
      told = true
    }
    if told { schedule(PlaybackSyncService.shared.playingItem != nil ? Self.playingDelay : Self.editDelay) }
  }

  /// Starts the regular syncs. Idempotent.
  func start() {
    guard loopTask == nil else { return }
    startedAt = Date()
    LibraryStore.shared.onEdit = { before, after in
      LibrarySync.shared.edited(before, after)
    }
    schedule(Self.firstDelay)
    loopTask = Task { @MainActor in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: UInt64(LibrarySync.interval * 1_000_000_000))
        LibrarySync.shared.schedule(0)
      }
    }
    let now = observe()
    wasOnline = now.online
    wasConnected = now.connected
  }

  /// The user disconnected a tracker: what it knew and the changes waiting for it belong to that account. Kept, they
  /// would be applied to (and sent to) the next one when its name could not be read.
  func forget(_ tracker: LibraryTracker) {
    ScrobbleQueue.shared.forget(tracker)
    if tracker == .trakt { PositionQueue.shared.dropAccount(nil) }
    loadIfNeeded()
    guard isLoaded else { return }
    file.trackers[tracker.rawValue] = nil
    savePending(tracker, [:])
    report(tracker) { $0.at = nil }
  }

  /// Back to the foreground: the loop does not run while the app is suspended.
  func checkIfStale() {
    guard loopTask != nil, Date().timeIntervalSince(startedAt) > Self.firstDelay else { return }
    let waits = activeTrackers.contains { !pending($0).isEmpty }
    if waits || Date().timeIntervalSince(lastSync) >= Self.interval { schedule(2) }
  }

  private func observe() -> (online: Bool, connected: Set<LibraryTracker>) {
    withObservationTracking {
      (online: ServiceNetworkMonitor.shared.isOnline, connected: Set(LibraryTracker.allCases.filter { LibrarySync.isConnected($0) }))
    } onChange: {
      Task { @MainActor in
        LibrarySync.shared.connectionsChanged()
      }
    }
  }

  private func connectionsChanged() {
    let now = observe()
    if now.online && !wasOnline { schedule(10) }
    // Connected in the settings: read at once. At start, the saved accounts answer within the first seconds.
    if !now.connected.subtracting(wasConnected).isEmpty && Date().timeIntervalSince(startedAt) > 15 { schedule(1.5) }
    wasOnline = now.online
    wasConnected = now.connected
  }
}
