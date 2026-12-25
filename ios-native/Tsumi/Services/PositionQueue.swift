import Foundation
import Observation

/// Where an episode was stopped without a connection: kept here and written for the other devices when it is back, in the
/// note of the AniList / MyAnimeList entry (anime) or on Trakt (movies and shows). A position another device wrote later
/// is never replaced.
@Observable
@MainActor
final class PositionQueue {
  static let shared = PositionQueue()

  struct Entry: Codable, Identifiable, Hashable {
    /// AccountProfile.id for a note, nil for Trakt.
    var account: String?
    var media: Media
    var episode: EpisodeRef
    /// nil: the episode was finished, its line of the note goes away.
    var position: NotePosition?
    var date: Date
    var attempts = 0

    var id: String { "position-\(account ?? "trakt")-\(media.id)" }
    var title: String { media.title.display() }
    var detail: String {
      guard let position else { return "Episode \(episode.number) finished" }
      return "Position \(PlaybackPositionNote.formatClock(position.time))" + (media.isMovie ? "" : ", episode \(episode.number)")
    }
  }

  private static let storageKey = "tsumi.trackers.offlinePositions"
  private static let maxAttempts = 5
  private static let maxEntries = 200

  private(set) var pending: [Entry] = []

  @ObservationIgnored private var started = false
  @ObservationIgnored private var flushing = false
  @ObservationIgnored private var flushTask: Task<Void, Never>?
  @ObservationIgnored private var retryDelay: Double = 0

  private init() {
    if let data = UserDefaults.standard.data(forKey: Self.storageKey) {
      pending = (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }
  }

  func start() {
    guard !started else { return }
    started = true
    observeConnection()
    flushSoon(14)
  }

  func checkPending() {
    if started, !pending.isEmpty { flushSoon(6) }
  }

  /// Replaces what was kept for this title: only the last position matters.
  func add(account: String?, media: Media, episode: EpisodeRef, position: NotePosition?) {
    let entry = Entry(account: account, media: media, episode: episode, position: position, date: position?.at ?? Date())
    AppLog.debug(.library, "Kept for later: \(entry.title), \(entry.detail)")
    save(Array((pending.filter { $0.id != entry.id } + [entry]).suffix(Self.maxEntries)))
    flushSoon(60)
  }

  /// Written after all.
  func remove(account: String?, media: Media) {
    let id = Entry(account: account, media: media, episode: EpisodeRef(number: 0, season: nil, localEpisode: nil), position: nil, date: Date()).id
    if pending.contains(where: { $0.id == id }) { save(pending.filter { $0.id != id }) }
  }

  /// The account signed out (nil: Trakt).
  func dropAccount(_ account: String?) {
    if pending.contains(where: { $0.account == account }) { save(pending.filter { $0.account != account }) }
  }

  func discardAll() { save([]) }

  func retryNow() async {
    retryDelay = 0
    await flush()
  }

  private var sendable: [Entry] {
    let account = AccountStore.shared.current?.id
    return pending.filter { $0.account == nil ? TraktService.shared.isConnected : $0.account == account }
  }

  func flush() async {
    guard !flushing, !sendable.isEmpty, ServiceNetworkMonitor.shared.isOnline else { return }
    // The player writes its own positions.
    guard PlaybackSyncService.shared.playingItem == nil else {
      flushSoon(300)
      return
    }
    flushing = true
    for entry in sendable {
      guard ServiceNetworkMonitor.shared.isOnline, PlaybackSyncService.shared.playingItem == nil, pending.contains(entry) else { continue }
      let result = entry.account == nil ? await PlaybackSyncService.shared.sendTraktPosition(entry) : await PlaybackSyncService.shared.sendNotePosition(entry)
      // Replaced meanwhile by a newer one.
      guard pending.contains(entry) else { continue }
      switch result {
      case .saved, .refused:
        save(pending.filter { $0.id != entry.id })
      case .notListed:
        // The entry may be about to be created by the list changes that wait too.
        if entry.attempts + 1 >= Self.maxAttempts || (entry.account != nil && DownloadProgressQueue.shared.pending.isEmpty) {
          save(pending.filter { $0.id != entry.id })
        } else {
          save(pending.map { candidate in
            var copy = candidate
            if candidate.id == entry.id { copy.attempts += 1 }
            return copy
          })
        }
      case .failed:
        break
      }
    }
    flushing = false
    if sendable.isEmpty {
      retryDelay = 0
    } else {
      retryDelay = min(max(120, retryDelay * 2), 3600)
      flushSoon(retryDelay)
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
      Task { @MainActor in await PositionQueue.shared.flush() }
    }
  }

  private func observeConnection() {
    withObservationTracking {
      _ = ServiceNetworkMonitor.shared.isOnline
    } onChange: {
      Task { @MainActor in
        let queue = PositionQueue.shared
        queue.retryDelay = 0
        // After the list changes (3 s) and the watched episodes (6 s).
        if !queue.pending.isEmpty { queue.flushSoon(12) }
        queue.observeConnection()
      }
    }
  }
}
