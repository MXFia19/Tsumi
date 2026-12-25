import Foundation
import Observation

// Port of common/modules/library/store.js and library.js: the movies & series library ("My Lists") on the device and
// what the screens do with it (watch later, list editor, progress of the player, favourites, custom lists), the TMDB
// data of its titles (episode counts, next episode, posters of the titles of a tracker), the new-episode notifications
// and the backup. Rules in LibraryLogic.swift, trackers in LibrarySync.swift.

// MARK: - Files

/// Files of the library, in Application Support. The list of the user is not a cache: "Clear Cache" and a change of
/// AniList / MyAnimeList profile leave them alone.
enum LibraryFiles {
  struct Contents: Encodable {
    var version = 1
    var lists: [String] = []
    var entries: [LibraryEntry] = []
    /// The file was there and could not be decoded.
    var isDamaged = false

    private enum CodingKeys: String, CodingKey {
      case version, lists, entries
    }
  }

  private struct Stored: Decodable {
    var lists: [String]?
    var entries: [SettingsLossyItem<LibraryEntry>]
  }

  static let libraryURL = folder.appendingPathComponent("tsumi-library.json")
  static let syncURL = folder.appendingPathComponent("tsumi-library-sync.json")

  /// The library as it was when the app started, read once (by the media store or by LibraryStore, the first to need
  /// it). nil: see `load`.
  static let initial: Contents? = load()

  private static var folder: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
  }

  /// Data of a file, empty when there is none. nil when it is there but cannot be read (device locked since its
  /// restart): it must not be taken for an empty one, nor written over.
  static func data(_ url: URL) -> Data? {
    guard FileManager.default.fileExists(atPath: url.path) else { return Data() }
    do {
      return try Data(contentsOf: url)
    } catch {
      AppLog.failure(.library, "Reading \(url.lastPathComponent)", error)
      return nil
    }
  }

  /// nil: the file cannot be read for now.
  static func load() -> Contents? {
    guard let data = Self.data(libraryURL) else { return nil }
    if data.isEmpty { return Contents() }
    guard let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
      setAside(libraryURL)
      return Contents(isDamaged: true)
    }
    let entries = stored.entries.compactMap { $0.value }
    // Titles of another version this one cannot read: the next save would lose them.
    if entries.count < stored.entries.count { setAside(libraryURL, copy: true) }
    return Contents(lists: stored.lists ?? [], entries: entries)
  }

  /// A damaged file is kept next to the new one instead of being written over.
  static func setAside(_ url: URL, copy: Bool = false) {
    AppLog.error(.library, "\(url.lastPathComponent) is damaged\(copy ? " in part" : ""), a copy is kept next to it")
    let name = url.deletingPathExtension().lastPathComponent
    let target = url.deletingLastPathComponent().appendingPathComponent("\(name).damaged-\(Int(Date().timeIntervalSince1970)).json")
    if copy {
      try? FileManager.default.copyItem(at: url, to: target)
    } else {
      try? FileManager.default.moveItem(at: url, to: target)
    }
  }
}

/// Writes the newest value it was given, off the main thread. The writes are grouped and go through one serial queue, so
/// an older value never lands after a newer one.
final class LibraryWriter<Value: Encodable>: @unchecked Sendable {
  private let url: URL
  private let delay: TimeInterval
  private let queue: DispatchQueue
  private let pending = ServiceLocked<Value?>(nil)

  init(url: URL, delay: TimeInterval) {
    self.url = url
    self.delay = delay
    queue = DispatchQueue(label: "org.tsumi.library.save", qos: .utility)
  }

  func save(_ value: Value) {
    let idle: Bool = pending.update { current in
      let wasIdle = current == nil
      current = value
      return wasIdle
    }
    guard idle else { return }
    queue.asyncAfter(deadline: .now() + delay) { self.write() }
  }

  /// Writes what is waiting before returning (the app goes to the background). Blocking: call it off the main thread.
  func flush() {
    queue.sync { self.write() }
  }

  private func write() {
    let newest: Value? = pending.update { current in
      let waiting = current
      current = nil
      return waiting
    }
    guard let value = newest else { return }
    do {
      try JSONEncoder().encode(value).write(to: url, options: .atomic)
    } catch {
      // Storage full: tried again, unless a newer value is already waiting.
      AppLog.failure(.library, "Saving My Lists", error)
      let retry: Bool = pending.update { current in
        guard current == nil else { return false }
        current = value
        return true
      }
      if retry { queue.asyncAfter(deadline: .now() + 60) { self.write() } }
    }
  }
}

// MARK: - Overlay

/// Thread-safe snapshot of the library, read by the media store: every TMDB media gets its list entry from here
/// (cache.js withLibrary), as ServiceListOverlay does for the MyAnimeList entries.
final class LibraryOverlay: @unchecked Sendable {
  /// By library key. Loaded with the first media, so no card is ever shown without its entry.
  private static let state = ServiceLocked<[String: LibraryEntry]>(byKey(LibraryFiles.initial?.entries ?? []))

  static func byKey(_ entries: [LibraryEntry]) -> [String: LibraryEntry] {
    Dictionary(entries.map { ($0.key, $0) }, uniquingKeysWith: { _, last in last })
  }

  static func set(_ entries: [String: LibraryEntry]) {
    state.set(entries)
  }

  static func entry(for media: Media) -> LibraryEntry? {
    guard let key = LibraryLogic.libraryKey(media) else { return nil }
    return state.get()[key]
  }

  /// The list entry of a TMDB media and its number of episodes (the TMDB lists do not give it). An entry that came with
  /// the media (stored by an older run, or sent by a Watch Together member) is replaced, or removed.
  static func apply(to media: inout Media) {
    guard media.source == .tmdb else { return }
    let entry = Self.entry(for: media)
    media.listEntry = LibraryLogic.listEntryOf(entry)
    if (media.episodes ?? 0) == 0, let total = entry?.total, total > 0 { media.episodes = total }
  }
}

// MARK: - TMDB data

/// What TMDB gives for a title of the library.
struct LibraryTitle: Sendable {
  var media: LibraryMedia
  /// Shows only.
  var info: ShowInfo?
  /// Release of a movie that is not out yet.
  var next: NextEpisode?
}

enum LibraryAnswer: Sendable {
  case found(LibraryTitle)
  /// TMDB does not have the title any more.
  case missing
  case noAnswer
}

// MARK: - Store

@Observable
@MainActor
final class LibraryStore {
  static let shared = LibraryStore()

  /// Every entry by key ("movie-603", "tv-1399").
  private(set) var entries: [String: LibraryEntry]
  /// Names of the custom lists, in the order of the user (a list can be empty).
  private(set) var lists: [String]
  /// Bumped on each change: the media store is not observable, the views that read a TMDB media from it read this too.
  private(set) var revision = 0

  /// Called on each change made by the user (or the player): the trackers are told (LibrarySync). Not on what comes
  /// from them.
  @ObservationIgnored var onEdit: ((LibraryEntry?, LibraryEntry?) -> Void)?

  @ObservationIgnored private let writer = LibraryWriter<LibraryFiles.Contents>(url: LibraryFiles.libraryURL, delay: 1)
  /// False while the file cannot be read (see `LibraryFiles.data`): nothing is written until it was.
  @ObservationIgnored private var isLoaded: Bool
  /// The file of the last run could not be decoded (kept aside): the library started empty.
  @ObservationIgnored private(set) var wasDamaged: Bool
  @ObservationIgnored private var refreshing = Set<String>()
  @ObservationIgnored private var loopTask: Task<Void, Never>?
  @ObservationIgnored private var lastRefresh = Date.distantPast

  private static let firstCheckDelay: TimeInterval = 25
  private static let checkInterval: TimeInterval = 60 * 60

  private init() {
    let contents = LibraryFiles.initial
    isLoaded = contents != nil
    wasDamaged = contents?.isDamaged ?? false
    entries = LibraryOverlay.byKey(contents?.entries ?? [])
    lists = contents?.lists ?? []
  }

  // MARK: Reads

  /// The library of the device was read (see `loadIfNeeded`).
  var isReady: Bool {
    loadIfNeeded()
    return isLoaded
  }

  /// Movies and shows of TMDB have their list here, anime have theirs on AniList or MyAnimeList.
  nonisolated static func isTrackable(_ media: Media) -> Bool {
    LibraryLogic.libraryKey(media) != nil
  }

  func entry(of media: Media) -> LibraryEntry? {
    LibraryLogic.libraryKey(media).flatMap { entries[$0] }
  }

  /// Media of library titles for the cards. They join the media store, which the cards and the details follow.
  func medias(of entries: [LibraryEntry]) -> [Media] {
    let medias = entries.map { LibraryLogic.mediaOf($0) }
    let store = MediaStore.shared
    // Stored before TMDB gave its poster (an imported title): its entry knows more by now.
    let incomplete = medias.filter { media in
      guard media.images.coverLarge != nil, let stored = store.media(media.id) else { return false }
      return stored.images.coverLarge == nil && stored.images.cover == nil
    }
    if !incomplete.isEmpty { store.ingest(incomplete) }
    return store.ingest(medias, overwrite: false)
  }

  /// Media of a library title opened from its TMDB id (a notification, a link), nil when it is not in the library.
  /// `type` nil: a movie and a show can share an id, the show first.
  func media(tmdbId: Int, type: TMDBType?) -> Media? {
    let types: [TMDBType] = type.map { [$0] } ?? [.tv, .movie]
    for type in types {
      if let entry = entries[LibraryLogic.key(tmdbId, type)] { return medias(of: [entry]).first }
    }
    return nil
  }

  // MARK: Storage

  /// Saves entries and forgets others, in one go.
  func saveEntries(_ changed: [LibraryEntry], removed: [String] = []) {
    if changed.isEmpty && removed.isEmpty { return }
    loadIfNeeded()
    var next = entries
    for entry in changed { next[entry.key] = entry }
    for key in removed { next[key] = nil }
    apply(next, keys: changed.map { $0.key } + removed)
    persist()
  }

  private func saveLists(_ names: [String]) {
    loadIfNeeded()
    lists = names
    persist()
  }

  /// The overlay and the media store first: a view refreshed by `revision` reads the new entries.
  private func apply(_ next: [String: LibraryEntry], keys: [String]) {
    LibraryOverlay.set(next)
    MediaStore.shared.applyLibrary(keys: keys)
    entries = next
    revision &+= 1
  }

  private func persist() {
    guard isLoaded else { return }
    writer.save(LibraryFiles.Contents(lists: lists, entries: Array(entries.values)))
  }

  /// Launched in the background before the first unlock of the device, the app could not read its file.
  private func loadIfNeeded() {
    guard !isLoaded, let contents = LibraryFiles.load() else { return }
    isLoaded = true
    wasDamaged = contents.isDamaged
    var next = LibraryOverlay.byKey(contents.entries)
    for (key, entry) in entries where (next[key]?.updatedAt ?? 0) <= entry.updatedAt { next[key] = entry }
    lists = contents.lists + lists.filter { LibraryLogic.existingList($0, in: contents.lists) == nil }
    apply(next, keys: Array(next.keys))
    AppLog.info(.library, "My Lists loaded: \(next.count) titles, \(lists.count) custom lists")
  }

  /// Writes the waiting changes now. Blocking: call it off the main thread.
  nonisolated func saveNow() {
    writer.flush()
  }

  // MARK: Changes of the user

  /// "Title / Status / Episode / Your Score", as the toasts of the anime list.
  private static func describe(_ entry: LibraryEntry) -> String {
    var lines = ["Title: \(LibraryLogic.titleOf(entry))"]
    if let status = entry.status { lines.append("Status: \(LibraryLogic.statusName(status))") }
    if entry.type == .tv && entry.progress > 0 {
      let total = entry.total ?? 0
      lines.append("Episode: \(entry.progress) / \(total > 0 ? String(total) : "?")")
    }
    if entry.score > 0 { lines.append("Your Score: \(scoreText(entry.score))") }
    return lines.joined(separator: "\n")
  }

  static func scoreText(_ score: Double) -> String {
    score.rounded() == score ? String(Int(score)) : String(score)
  }

  /// The entry of a media, or a new one. The media data of the entry is brought up to date with it. nil when the media
  /// is not a movie or a show of TMDB.
  private func current(_ media: Media) -> LibraryEntry? {
    guard let key = LibraryLogic.libraryKey(media) else { return nil }
    loadIfNeeded()
    let source = MediaStore.shared.media(media.id) ?? media
    let snapshot = LibraryLogic.snapshotOf(source, originalLanguage: MediaStore.shared.extras(for: source).originalLanguage)
    guard var entry = entries[key] else {
      return LibraryLogic.createEntry(key, media: snapshot, now: LibraryLogic.now())
    }
    entry.media = entry.media.merged(with: snapshot)
    return entry
  }

  /// Saves a change of the user. An entry with nothing left in it is forgotten.
  @discardableResult
  private func commit(_ after: LibraryEntry) -> LibraryEntry? {
    let before = entries[after.key]
    AppLog.info(.library, "My Lists: \(LibraryLogic.titleOf(after)) (\(after.key)): \(Self.logState(before)) → \(LibraryLogic.isEmpty(after) ? "removed" : Self.logState(after))")
    if LibraryLogic.isEmpty(after) {
      guard before != nil else { return nil }
      saveEntries([], removed: [after.key])
      onEdit?(before, nil)
      return nil
    }
    saveEntries([after])
    onEdit?(before, after)
    if after.infoAt == nil {
      Task { await self.refreshTitles([after.key]) }
    }
    return after
  }

  private static func logState(_ entry: LibraryEntry?) -> String {
    guard let entry else { return "not listed" }
    return "\(entry.status?.rawValue ?? "no status"), episode \(entry.progress), score \(entry.score)\(entry.favourite ? ", favourite" : ""), \(entry.lists.count) lists"
  }

  /// The entry with the episode counts of its show: they decide when it is completed. Unchanged when TMDB is not
  /// reachable.
  private func withCounts(_ entry: LibraryEntry) async -> LibraryEntry {
    guard entry.type == .tv, LibraryLogic.needsInfo(entry, now: LibraryLogic.now(), today: LibraryLogic.today()) else { return entry }
    let key = entry.key
    let answer: LibraryTitle? = await MediaDetailsService.withTimeout(6, fallback: nil) {
      try? await LibraryStore.loadTitle(key)
    }
    guard let title = answer else { return entry }
    // The entry can have changed while TMDB answered.
    var latest = entries[key] ?? entry
    latest.media = latest.media.merged(with: entry.media)
    return Self.withTitle(latest, title)
  }

  /// List editor: status, progress, score...
  @discardableResult
  func editEntry(_ media: Media, _ edit: (inout LibraryEntry) -> Void) async -> LibraryEntry? {
    guard var entry = current(media) else { return nil }
    var wanted = entry
    edit(&wanted)
    if wanted.status == .completed || wanted.progress > 0 { entry = await withCounts(entry) }
    guard let saved = commit(LibraryLogic.applyEdit(entry, now: LibraryLogic.now(), edit)) else { return nil }
    ServiceMessages.shared.post(.success, "List Updated", Self.describe(saved))
    return saved
  }

  /// Takes a title off the list. It stays a favourite and in its custom lists.
  func removeEntry(_ media: Media) {
    guard let entry = self.current(media) else { return }
    commit(LibraryLogic.applyEdit(entry, now: LibraryLogic.now()) { next in
      next.status = nil
      next.score = 0
      next.repeatCount = 0
    })
    ServiceMessages.shared.post(.warning, "List Updated", "\(LibraryLogic.titleOf(entry)) has been deleted from your list.")
  }

  /// "Watch Later" button: plans the title, or takes it off the list when it was only planned.
  func toggleWatchLater(_ media: Media) {
    if self.entry(of: media)?.status == .planning {
      removeEntry(media)
      return
    }
    guard let entry = current(media) else { return }
    let saved = commit(LibraryLogic.applyEdit(entry, now: LibraryLogic.now()) { $0.status = .planning })
    ServiceMessages.shared.post(.success, "Added to Watch Later", LibraryLogic.titleOf(saved ?? entry))
  }

  /// An episode (or the movie) was watched in the player. `episode` is counted across the seasons.
  func recordWatched(_ media: Media, episode: Int) async {
    guard let start = current(media) else { return }
    let before = entries[start.key]
    let entry = await withCounts(start)
    guard let next = LibraryLogic.applyWatched(entry, episode: episode, now: LibraryLogic.now()), let saved = commit(next) else { return }
    offerUndo(before, saved)
    AppNotificationsService.shared.markRead(mediaKey: LibraryLogic.mediaKey(saved), episode: saved.progress)
  }

  /// Marks the episodes watched up to one, or not watched after it (0: none watched).
  func setProgress(_ media: Media, _ progress: Int) async {
    guard let start = current(media) else { return }
    let before = entries[start.key]
    let entry = await withCounts(start)
    guard let next = LibraryLogic.applyProgress(entry, progress, now: LibraryLogic.now()), let saved = commit(next) else { return }
    offerUndo(before, saved)
    AppNotificationsService.shared.markRead(mediaKey: LibraryLogic.mediaKey(saved), episode: saved.progress)
  }

  /// "List Updated" with an "Undo" button. `before`: nil when the title was not in the library.
  private func offerUndo(_ before: LibraryEntry?, _ saved: LibraryEntry) {
    let topic = "library-\(saved.key)"
    ServiceMessages.shared.post(.success, "List Updated", Self.describe(saved), actionLabel: "Undo", topic: topic) {
      LibraryStore.shared.undo(before, saved)
    }
  }

  private func undo(_ before: LibraryEntry?, _ saved: LibraryEntry) {
    let title = LibraryLogic.titleOf(saved)
    guard var next = entries[saved.key], next.status == saved.status, next.progress == saved.progress else {
      ServiceMessages.shared.post(.warning, "Too Late to Undo", "\(title) changed meanwhile. You can still edit it in the list editor.")
      return
    }
    // Only what watching changes: the score, the favourite and the lists stay as they are now.
    next.status = before?.status
    next.progress = before?.progress ?? 0
    next.repeatCount = before?.repeatCount ?? 0
    next.startedAt = before?.startedAt
    next.completedAt = before?.completedAt
    next.updatedAt = LibraryLogic.now()
    commit(next)
    // Its scrobble may still wait for the connection.
    ScrobbleQueue.shared.withdraw(mediaKey: LibraryLogic.mediaKey(saved), episode: saved.progress)
    ServiceMessages.shared.post(.success, "Change Undone", title)
  }

  /// Episodes counted across the seasons → season and number of TMDB (a season can keep counting from the last one).
  nonisolated static func tmdbNumbers(_ entry: LibraryEntry?, _ episodes: [Int]) async -> [SeasonEpisode] {
    guard let entry, entry.type == .tv else { return [] }
    let places = episodes.compactMap { LibraryLogic.seasonEpisode(entry.seasons, $0) }
    var tables: [Int: [TMDBSeasonEpisode]] = [:]
    for place in places where tables[place.season] == nil {
      tables[place.season] = await TMDBService.shared.seasonEpisodes(id: entry.id, season: place.season)
    }
    return places.map { place in
      let table = tables[place.season] ?? []
      let number = table.indices.contains(place.number - 1) ? table[place.number - 1].episode : place.number
      return SeasonEpisode(season: place.season, number: number)
    }
  }

  /// The episode "Watch Now" plays: the one after the progress, the first one of a title not started. A completed title
  /// starts over ("Rewatch Now"), unless `restart` is off (Watch Together queue: adding a title does not play it).
  func episodeToPlay(_ media: Media, restart: Bool = true) async -> EpisodeRef {
    var known = self.entry(of: media)
    if restart, known?.status == .completed, let current = self.current(media) {
      known = commit(LibraryLogic.applyRewatch(current, now: LibraryLogic.now()))
    }
    guard let entry = known, entry.status != nil else { return EpisodeRef(number: 1, season: nil, localEpisode: nil) }
    return await Self.episodeRef(entry, LibraryLogic.nextEpisode(entry))
  }

  /// An episode counted across the seasons, with its season and its number there for the extensions.
  static func episodeRef(_ entry: LibraryEntry?, _ number: Int) async -> EpisodeRef {
    let places: [SeasonEpisode] = await MediaDetailsService.withTimeout(4, fallback: []) {
      await LibraryStore.tmdbNumbers(entry, [number])
    }
    guard let place = places.first else { return EpisodeRef(number: number, season: nil, localEpisode: nil) }
    return EpisodeRef(number: number, season: place.season, localEpisode: place.number)
  }

  func isFavourite(_ media: Media) -> Bool {
    entry(of: media)?.favourite == true
  }

  /// Returns whether it is now a favourite.
  @discardableResult
  func toggleFavourite(_ media: Media) -> Bool {
    guard var entry = current(media) else { return false }
    entry.favourite.toggle()
    return commit(entry)?.favourite == true
  }

  // MARK: Custom lists

  /// Puts the title in exactly these lists, the ones that do not exist are created.
  func setLists(_ media: Media, _ names: [String]) {
    guard var entry = current(media) else { return }
    var chosen: [String] = []
    for name in names {
      let created = LibraryLogic.existingList(name, in: lists) ?? createList(name)
      if !created.isEmpty && !chosen.contains(created) { chosen.append(created) }
    }
    guard Set(chosen) != Set(entry.lists) else { return }
    entry.lists = chosen
    commit(entry)
  }

  /// Returns the name of the new list, "" when it cannot be used.
  @discardableResult
  func createList(_ name: String) -> String {
    let clean = LibraryLogic.listName(name, existing: lists)
    if !clean.isEmpty { saveLists(lists + [clean]) }
    return clean
  }

  /// Returns the new name, "" when it cannot be used.
  func renameList(_ from: String, to name: String) -> String {
    let clean = LibraryLogic.listName(name, existing: lists.filter { $0 != from })
    if clean.isEmpty || clean == from { return clean }
    saveLists(lists.map { $0 == from ? clean : $0 })
    let concerned = entries.values.filter { $0.lists.contains(from) }
    saveEntries(concerned.map { entry in
      var copy = entry
      copy.lists = entry.lists.map { $0 == from ? clean : $0 }
      return copy
    })
    return clean
  }

  /// The titles of the list stay in the library when they are on another list.
  func deleteList(_ name: String) {
    AppLog.info(.library, "My Lists: custom list deleted")
    saveLists(lists.filter { $0 != name })
    var kept: [LibraryEntry] = []
    var emptied: [String] = []
    for entry in entries.values where entry.lists.contains(name) {
      var copy = entry
      copy.lists.removeAll { $0 == name }
      if LibraryLogic.isEmpty(copy) {
        emptied.append(copy.key)
      } else {
        kept.append(copy)
      }
    }
    saveEntries(kept, removed: emptied)
  }

  // MARK: TMDB data

  /// nil when TMDB does not have the title any more.
  nonisolated static func loadTitle(_ key: String) async throws -> LibraryTitle? {
    guard let parsed = LibraryLogic.parseKey(key) else { return nil }
    var data: [String: Any]
    do {
      data = try await TMDBService.shared.get("/\(parsed.type.rawValue)/\(parsed.id)")
    } catch HTTPError.status(let code, _) where code == 404 {
      return nil
    }
    data["media_type"] = parsed.type.rawValue
    data["genre_ids"] = data.array("genres").compactMap { $0.int("id") }
    // No anime index: a title matched with an anime since keeps its own id here.
    guard let normalized = TMDBService.shared.normalize(data, index: nil) else { return nil }
    var media = LibraryLogic.snapshotOf(normalized.media, originalLanguage: normalized.extras.originalLanguage)
    let durations: [Int?] = [
      data.int("runtime"),
      ServiceJSON.ints(data, "episode_run_time").first,
      data.dict("last_episode_to_air")?.int("runtime")
    ]
    if let duration = durations.compactMap({ $0 }).first(where: { $0 > 0 }) { media.duration = duration }
    if parsed.type == .tv { return LibraryTitle(media: media, info: LibraryLogic.tmdbInfo(data), next: nil) }
    let release = data.string("release_date") ?? ""
    let isUpcoming = release > LibraryLogic.today()
    return LibraryTitle(media: media, info: nil, next: isUpcoming ? NextEpisode(episode: 1, season: 0, number: 0, date: release) : nil)
  }

  static func withTitle(_ entry: LibraryEntry, _ title: LibraryTitle) -> LibraryEntry {
    var filled = entry
    filled.media = entry.media.merged(with: title.media)
    let now = LibraryLogic.now()
    if let info = title.info { return LibraryLogic.withInfo(filled, info, now: now) }
    filled.next = title.next
    filled.infoAt = now
    return filled
  }

  private nonisolated static func answer(_ key: String) async -> (String, LibraryAnswer) {
    do {
      guard let title = try await loadTitle(key) else { return (key, .missing) }
      return (key, .found(title))
    } catch {
      AppLog.failure(.library, "TMDB data of \(key) not loaded", error, level: .warning)
      return (key, .noAnswer)
    }
  }

  /// Reads titles on TMDB, a few at a time.
  func loadTitles(_ keys: [String], _ onTitle: (String, LibraryAnswer) -> Void) async {
    var seen = Set<String>()
    let queue = keys.filter { seen.insert($0).inserted }
    var start = 0
    while start < queue.count {
      let batch = Array(queue[start..<min(start + 4, queue.count)])
      start += batch.count
      let answers = await withTaskGroup(of: (String, LibraryAnswer).self, returning: [(String, LibraryAnswer)].self) { group in
        for key in batch {
          group.addTask { await LibraryStore.answer(key) }
        }
        var collected: [(String, LibraryAnswer)] = []
        for await answer in group { collected.append(answer) }
        return collected
      }
      for (key, answer) in answers { onTitle(key, answer) }
    }
  }

  /// Brings titles of the library up to date with TMDB, and notifies the new episodes of the shows being watched.
  func refreshTitles(_ keys: [String]) async {
    let wanted = keys.filter { !refreshing.contains($0) }
    guard !wanted.isEmpty else { return }
    refreshing.formUnion(wanted)
    defer { refreshing.subtract(wanted) }
    var loaded: [String: LibraryTitle] = [:]
    await loadTitles(wanted) { key, answer in
      if case .found(let title) = answer { loaded[key] = title }
      if loaded.count >= 20 {
        storeTitles(loaded)
        loaded = [:]
      }
    }
    storeTitles(loaded)
  }

  private func storeTitles(_ loaded: [String: LibraryTitle]) {
    if !loaded.isEmpty { AppLog.debug(.library, "My Lists: data of \(loaded.count) titles updated") }
    var updated: [LibraryEntry] = []
    for (key, title) in loaded {
      guard let entry = entries[key] else { continue }
      if let info = title.info { notifyEpisodes(entry, info) }
      updated.append(Self.withTitle(entry, title))
    }
    saveEntries(updated)
  }

  /// New episodes of a show being watched, or completed. Stored at once like the movie release alerts: the new counts
  /// are saved right after, and an episode is only new once.
  private func notifyEpisodes(_ entry: LibraryEntry, _ info: ShowInfo) {
    let settings = AppSettings.shared.values
    guard settings.libraryNotify, entry.status == .current || entry.status == .completed else { return }
    let count = LibraryLogic.newEpisodes(entry, info)
    guard count > 0, let latest = LibraryLogic.seasonEpisode(info.seasons, info.aired) else { return }
    let place = "season \(latest.season) episode \(latest.number)"
    let message = count > 1 ? "\(count) new episodes are out, up to \(place)!" : "Season \(latest.season) episode \(latest.number) is out!"
    let media = medias(of: [entry]).first ?? LibraryLogic.mediaOf(entry)
    let notification = MediaNotification(
      mediaId: entry.id,
      mediaKey: media.id,
      title: LibraryLogic.titleOf(entry),
      message: message,
      icon: media.images.cover ?? media.images.coverLarge,
      iconXL: media.images.coverLarge ?? media.images.cover,
      heroImage: media.images.banner,
      episode: info.aired,
      season: nil,
      timestamp: Date(),
      format: MediaFormat.tv.rawValue,
      dub: false,
      delayed: false,
      clickAction: .view,
      read: false,
      release: MediaNotification.episodeRelease
    )
    AppNotificationsService.shared.addNow(notification, systemNotify: settings.systemNotify)
  }

  /// Titles whose TMDB data is missing or old, the ones being watched first.
  func refreshLibrary(limit: Int = Int.max) async {
    guard ServiceNetworkMonitor.shared.isOnline else { return }
    lastRefresh = Date()
    let now = LibraryLogic.now()
    let today = LibraryLogic.today()
    let outdated = entries.values.filter { LibraryLogic.needsInfo($0, now: now, today: today) }
    let watching = outdated.filter { $0.status == .current }
    let others = outdated.filter { $0.status != .current }
    await refreshTitles((watching + others).prefix(limit).map { $0.key })
  }

  /// Starts the regular checks: a few seconds after launch, then every hour while the app runs. Idempotent.
  func start() {
    guard loopTask == nil else { return }
    loopTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(LibraryStore.firstCheckDelay * 1_000_000_000))
      while !Task.isCancelled {
        await LibraryStore.shared.refreshLibrary()
        try? await Task.sleep(nanoseconds: UInt64(LibraryStore.checkInterval * 1_000_000_000))
      }
    }
  }

  /// Back to the foreground: the loop does not run while the app is suspended.
  func checkIfStale() {
    loadIfNeeded()
    guard loopTask != nil, Date().timeIntervalSince(lastRefresh) >= Self.checkInterval else { return }
    Task { await self.refreshLibrary() }
  }

  // MARK: Backup (Settings > Trackers)

  private struct Backup: Encodable {
    var app = "tsumi"
    var type = "library"
    var version = 1
    var exportedAt: String
    var lists: [String]
    var entries: [LibraryEntry]
  }

  private struct BackupFile: Decodable {
    var app: String
    var type: String
    var lists: [SettingsLossyItem<String>]?
    var entries: [SettingsLossyItem<LibraryEntry>]
  }

  /// The library as a file, the same as the one of the desktop app.
  func exportLibrary() -> Data? {
    let formatter = ISO8601DateFormatter()
    let backup = Backup(
      exportedAt: formatter.string(from: Date()),
      lists: lists,
      entries: LibraryLogic.sortEntries(Array(entries.values), by: "UPDATED_TIME_DESC")
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
    return try? encoder.encode(backup)
  }

  /// Adds a backup to the library. A title already here keeps the most recent of the two entries. Returns the titles
  /// added or updated, nil when the file is not a library.
  func importLibrary(_ data: Data) -> Int? {
    guard let file = try? JSONDecoder().decode(BackupFile.self, from: data), file.app == "tsumi", file.type == "library" else {
      AppLog.warning(.library, "My Lists: the imported file is not a library of Tsumi (\(AppLog.bytes(data.count)))")
      return nil
    }
    loadIfNeeded()
    let now = LibraryLogic.now()
    var imported: [LibraryEntry] = []
    for item in file.entries {
      guard let value = item.value, let entry = LibraryLogic.sanitizeEntry(value, now: now) else { continue }
      if let known = entries[entry.key], known.updatedAt >= entry.updatedAt { continue }
      imported.append(entry)
    }
    var names = lists
    let listed = (file.lists ?? []).compactMap { $0.value } + imported.flatMap { $0.lists }
    for name in listed {
      let clean = LibraryLogic.listName(name, existing: names)
      if !clean.isEmpty { names.append(clean) }
    }
    // A list written with another case is the one that is already here.
    for index in imported.indices {
      var lists: [String] = []
      for name in imported[index].lists {
        guard let known = LibraryLogic.existingList(name, in: names), !lists.contains(known) else { continue }
        lists.append(known)
      }
      imported[index].lists = lists
    }
    saveLists(names)
    saveEntries(imported)
    AppLog.info(.library, "My Lists: \(imported.count) of \(file.entries.count) titles imported")
    Task { await self.refreshLibrary() }
    return imported.count
  }
}
