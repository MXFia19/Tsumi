import Foundation
import Observation

/// Episodes finished without a connection that Trakt, Simkl or MDBList could not be told about: kept here and sent when
/// the connection is back. Titles My Lists already sends to a tracker (LibrarySync has its own queue) are left out.
@Observable
@MainActor
final class ScrobbleQueue {
  static let shared = ScrobbleQueue()

  struct Entry: Codable, Identifiable, Hashable {
    var tracker: LibraryTracker
    var media: Media
    var episode: EpisodeRef
    var date: Date
    /// Answers that left it unsent although the connection worked.
    var attempts = 0

    var id: String { "\(tracker.rawValue)-\(media.id)-\(episode.number)" }
    var title: String { media.title.display() }
  }

  enum Outcome {
    case sent
    /// No connection, rate limit, server error, expired session.
    case later
    /// The tracker does not know this episode.
    case unknown
  }

  /// Share of the episode the trackers count as watched.
  static let watchedPercent = 80.0
  private static let storageKey = "tsumi.trackers.offlineWatched"
  private static let maxAttempts = 8
  private static let maxEntries = 500

  private(set) var pending: [Entry] = []

  @ObservationIgnored private var started = false
  @ObservationIgnored private var flushing = false
  @ObservationIgnored private var flushTask: Task<Void, Never>?
  @ObservationIgnored private var retryDelay: Double = 0
  /// Undone while the player was still on them: not counted when it closes.
  @ObservationIgnored private var withdrawn: Set<String> = []

  private init() {
    if let data = UserDefaults.standard.data(forKey: Self.storageKey) {
      pending = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
  }

  func start() {
    guard !started else { return }
    started = true
    observeConnection()
    flushSoon(10)
  }

  /// Back to the foreground.
  func checkPending() {
    if started, !pending.isEmpty { flushSoon(2) }
  }

  static func outcome(_ status: Int) -> Outcome {
    switch status {
    // 409: Trakt already has this very play.
    case 200..<300, 409: return .sent
    case 0, 401, 403, 408, 420, 423, 425, 429, 500...: return .later
    default: return .unknown
    }
  }

  /// An episode was finished and the tracker could not be told.
  func add(_ tracker: LibraryTracker, _ media: Media, _ episode: EpisodeRef) {
    guard !media.isSoraResult, !LibrarySync.shared.tells(tracker, about: media), Self.takes(tracker, media),
          !withdrawn.contains("\(media.id)-\(episode.number)") else { return }
    let entry = Entry(tracker: tracker, media: media, episode: episode, date: Date())
    // Already kept: its date is the one of the first time.
    guard !pending.contains(where: { $0.id == entry.id }) else { return }
    AppLog.info(.library, "\(tracker.name) will be told later about \(entry.title) episode \(episode.number)")
    save(Array((pending + [entry]).suffix(Self.maxEntries)))
    flushSoon(60)
  }

  /// The tracker was told after all.
  func remove(_ tracker: LibraryTracker, _ media: Media, _ episode: EpisodeRef) {
    let id = Entry(tracker: tracker, media: media, episode: episode, date: Date()).id
    if pending.contains(where: { $0.id == id }) { save(pending.filter { $0.id != id }) }
  }

  /// The episode was counted by mistake ("Undo").
  func withdraw(mediaKey: String, episode: Int) {
    withdrawn.insert("\(mediaKey)-\(episode)")
    if pending.contains(where: { $0.media.id == mediaKey && $0.episode.number == episode }) {
      save(pending.filter { $0.media.id != mediaKey || $0.episode.number != episode })
    }
  }

  /// Played again: it counts again.
  func played(_ media: Media, _ episode: EpisodeRef) { withdrawn.remove("\(media.id)-\(episode.number)") }

  /// The anime switch of each tracker.
  private static func takes(_ tracker: LibraryTracker, _ media: Media) -> Bool {
    guard media.source == .anilist else { return true }
    let settings = AppSettings.shared.values
    switch tracker {
    case .trakt: return settings.traktScrobbleAnime
    case .simkl: return settings.simklScrobbleAnime
    case .mdblist: return settings.mdblistScrobbleAnime
    }
  }

  /// The tracker was disconnected: its next account must not get them.
  func forget(_ tracker: LibraryTracker) {
    if pending.contains(where: { $0.tracker == tracker }) { save(pending.filter { $0.tracker != tracker }) }
  }

  func discardAll() { save([]) }

  func retryNow() async {
    retryDelay = 0
    await flush()
  }

  func flush() async {
    guard !flushing, !pending.isEmpty, ServiceNetworkMonitor.shared.isOnline else { return }
    // The player tells the trackers what is being watched: sending another episode would replace it.
    guard PlaybackSyncService.shared.playingItem == nil else {
      flushSoon(300)
      return
    }
    flushing = true
    var sent: [LibraryTracker: Int] = [:]
    /// Trackers that do not answer: the rest of theirs waits.
    var stopped: Set<LibraryTracker> = []
    for entry in pending where !stopped.contains(entry.tracker) {
      guard ServiceNetworkMonitor.shared.isOnline, PlaybackSyncService.shared.playingItem == nil else {
        stopped.formUnion(LibraryTracker.allCases)
        break
      }
      guard pending.contains(where: { $0.id == entry.id }) else { continue }
      // Signed out by an expired session: waits for the next sign-in.
      guard Self.isConnected(entry.tracker) else { continue }
      switch await Self.send(entry) {
      case .sent:
        remove(entry.tracker, entry.media, entry.episode)
        sent[entry.tracker, default: 0] += 1
      case .later:
        stopped.insert(entry.tracker)
      case .unknown:
        // Also when ani.zip did not answer: tried a few times.
        let attempts = entry.attempts + 1
        if attempts >= Self.maxAttempts {
          AppLog.warning(.library, "\(entry.tracker.name) does not know \(entry.title) episode \(entry.episode.number): given up")
          remove(entry.tracker, entry.media, entry.episode)
        } else {
          save(pending.map { candidate in
            var copy = candidate
            if candidate.id == entry.id { copy.attempts = attempts }
            return copy
          })
        }
      }
    }
    flushing = false
    if !sent.isEmpty {
      let text = LibraryTracker.allCases.compactMap { tracker in
        sent[tracker].map { "\(tracker.name): \($0) \($0 == 1 ? "episode" : "episodes")" }
      }.joined(separator: "\n")
      ServiceMessages.shared.post(.success, "Watched Offline, Now Sent", text)
    }
    if pending.contains(where: { Self.isConnected($0.tracker) }) {
      retryDelay = min(max(120, retryDelay * 2), 3600)
      flushSoon(retryDelay)
    } else {
      retryDelay = 0
    }
  }

  private static func isConnected(_ tracker: LibraryTracker) -> Bool {
    switch tracker {
    case .simkl: return SimklService.shared.isConnected
    case .trakt: return TraktService.shared.isConnected
    case .mdblist: return MDBListService.shared.isConnected
    }
  }

  private static func send(_ entry: Entry) async -> Outcome {
    switch entry.tracker {
    case .simkl:
      guard let target = await SimklService.shared.target(for: entry.media, episode: entry.episode) else { return .unknown }
      return outcome(await SimklService.shared.scrobble(.stop, target: target, progress: 100))
    case .trakt:
      guard let target = await TraktService.shared.target(for: entry.media, episode: entry.episode) else { return .unknown }
      // The history takes the date it was really watched.
      return outcome(await TraktService.shared.request("POST", "/sync/history", body: target.historyBody(watchedAt: entry.date)).status)
    case .mdblist:
      guard let target = await MDBListService.shared.target(for: entry.media, episode: entry.episode) else { return .unknown }
      return outcome(await MDBListService.shared.scrobble(.stop, target: target, progress: 100))
    }
  }

  private func save(_ entries: [Entry]) {
    pending = entries
    if entries.isEmpty {
      UserDefaults.standard.removeObject(forKey: Self.storageKey)
    } else if let data = try? JSONEncoder().encode(entries) {
      UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
  }

  private func flushSoon(_ delay: Double) {
    flushTask?.cancel()
    flushTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      if Task.isCancelled { return }
      // Its own task: a later `flushSoon` must not cancel the requests.
      Task { @MainActor in await ScrobbleQueue.shared.flush() }
    }
  }

  private func observeConnection() {
    withObservationTracking {
      _ = ServiceNetworkMonitor.shared.isOnline
    } onChange: {
      Task { @MainActor in
        let queue = ScrobbleQueue.shared
        queue.retryDelay = 0
        // After the lists (3 s) and My Lists (10 s).
        if !queue.pending.isEmpty { queue.flushSoon(6) }
        queue.observeConnection()
      }
    }
  }
}

extension TraktTarget {
  /// Body of /sync/history: the movie or the episode, watched at `watchedAt`.
  func historyBody(watchedAt: Date) -> [String: Any] {
    let date = ISO8601DateFormatter().string(from: watchedAt)
    if isMovie { return ["movies": [["ids": Self.jsonIds(movieIds), "watched_at": date] as [String: Any]]] }
    let episode: [String: Any] = ["number": number ?? 0, "watched_at": date]
    let seasons: [[String: Any]] = [["number": season ?? 0, "episodes": [episode]]]
    return ["shows": [["ids": Self.jsonIds(showIds), "seasons": seasons] as [String: Any]]]
  }
}
