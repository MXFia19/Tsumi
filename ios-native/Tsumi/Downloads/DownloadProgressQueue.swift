import Foundation
import Observation

/// One list progress update waiting to be sent (Settings / Downloads can list them).
struct PendingListUpdate: Identifiable, Hashable {
  var id: String
  var title: String
  /// "Episode 5", "Watching, episode 5", "Removed from the list".
  var detail: String
  var date: Date
}

/// Changes of the AniList / MyAnimeList list that could not be sent (no connection, server down, expired session):
/// episodes watched, and changes of the user (list editor, episode list, undo). They show at once on this device, wait
/// here, and are sent in order when the connection is back, without anything to do. The movies and shows of TMDB have
/// their own queue (LibrarySync), as the scrobbles of anime (ScrobbleQueue).
///
/// Each entry belongs to the account that made it: it is only sent while that account is the current one (after a
/// profile switch it waits until the account is back), and it is dropped when that account signs out.
///
/// UI: `pendingCount` / `pending` (observable, the current account's updates), `retryPending()` and
/// `discardPending()`.
@Observable
@MainActor
final class DownloadProgressQueue {
  static let shared = DownloadProgressQueue()

  private struct Entry: Codable {
    var media: Media
    /// Episode watched, or the progress of `edit`.
    var episode: Int
    var date: Date
    /// Refusals of the service (missing in the entries of older versions). No connection does not count.
    var attempts: Int?
    /// AccountProfile.id of the account the update belongs to. Missing in the entries of older versions: those
    /// belong to the account current when they are first seen (`claimLegacyEntries`).
    var account: String?
    /// Change of the user. nil: an episode watched, never lowers the progress.
    var edit: ListEdit?
    /// What a watched episode shows on this device meanwhile.
    var planned: ListEdit?
    /// What this device showed before, put back when the change is given up.
    var before: MediaListService.LocalSnapshot?

    var key: String { "\(media.id)-\(episode)-\(date.timeIntervalSince1970)" }
  }

  private static let storageKey = "tsumi.downloads.offlineProgress"
  /// Refusals after which an update is given up.
  private static let maxAttempts = 5

  /// Updates waiting to be sent, oldest first.
  private(set) var pending: [PendingListUpdate] = []
  var pendingCount: Int { pending.count }

  @ObservationIgnored private var started = false
  @ObservationIgnored private var flushing = false
  /// Something was added while the queue was being sent.
  @ObservationIgnored private var flushAgain = false
  @ObservationIgnored private var flushTask: Task<Void, Never>?
  /// Wait before the next try after a failure, in seconds.
  @ObservationIgnored private var retryDelay: Double = 0

  private init() {
    refreshPending(load())
    // A profile switch shows that account's waiting updates and sends them.
    NotificationCenter.default.addObserver(forName: AccountStore.didChange, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.accountsChanged()
      }
    }
  }

  func start() {
    guard !started else { return }
    started = true
    claimLegacyEntries()
    observeConnection()
    flushSoon()
  }

  /// Back to the foreground.
  func checkPending() {
    if started, pendingCount > 0 { flushSoon(1) }
  }

  /// checkCompletion → Helper.updateEntry, or queued when it can't be sent now.
  func updateOrQueue(_ media: Media, episode: Int) async {
    // A Sora module result played as it is has no list entry: never sent, never queued.
    guard !media.isSoraResult else { return }
    // Movies and shows of TMDB: their list is on this device, with or without a connection (LibraryStore).
    if LibraryStore.isTrackable(media) {
      await LibraryStore.shared.recordWatched(media, episode: episode)
      return
    }
    // The account the episode was watched with, even if another profile is chosen while the update runs.
    guard let account = AccountStore.shared.current else { return }
    let lists = MediaListService.shared
    let before = lists.snapshot(media)
    // After the changes of this title that already wait.
    switch await lists.updateAfterWatching(media, episode: episode, mode: hasWaiting(media) ? .plan : .live) {
    case .done:
      return
    case .unsent(let plan):
      add(Entry(media: media, episode: episode, date: Date(), attempts: 0, account: account.id, planned: plan, before: before))
      guard let plan, AccountStore.shared.current?.id == account.id else {
        ServiceMessages.shared.post(.warning, MediaListService.queuedTitle, "Title: \(AniListService.shared.title(media))\nEpisode: \(episode)\n\(MediaListService.queuedText(account))")
        return
      }
      lists.showLocally(media, plan, account: account)
      lists.offerUndo(queued: media, before: before, account: account, episode: episode, lists.describe(media, plan))
    case .refused:
      add(Entry(media: media, episode: episode, date: Date(), attempts: 1, account: account.id))
      ServiceMessages.shared.post(.error, "Failed to Update List", "\(AniListService.shared.title(media)): episode \(episode) was not accepted, it will be tried again.")
    }
  }

  /// Keeps a change of the user.
  func enqueue(_ media: Media, edit: ListEdit, account: String, before: MediaListService.LocalSnapshot) {
    claimLegacyEntries()
    store(load() + [Entry(media: media, episode: edit.progress, date: Date(), attempts: 0, account: account, edit: edit, before: before)])
    flushSoon()
  }

  /// Whether changes of this title wait for the current account.
  func hasWaiting(_ media: Media) -> Bool { lastKey(media) != nil }

  /// The latest waiting change of a title.
  func lastKey(_ media: Media) -> String? {
    guard pendingCount > 0, let account = AccountStore.shared.current?.id else { return nil }
    return load().last { $0.account == account && $0.media.id == media.id }?.key
  }

  /// Takes a change back before it is sent. false: already sent.
  func remove(_ key: String) -> Bool {
    let entries = load()
    guard sending != key, entries.contains(where: { $0.key == key }) else { return false }
    store(entries.filter { $0.key != key })
    return true
  }

  /// A list just downloaded does not have the waiting changes: shown again over it.
  func showWaitingChanges() {
    guard pendingCount > 0, let account = AccountStore.shared.current else { return }
    let lists = MediaListService.shared
    for entry in load() where entry.account == account.id {
      if let edit = entry.edit {
        lists.showLocally(entry.media, edit, account: account)
      } else if let planned = entry.planned, planned.progress > (lists.entry(for: entry.media)?.progress ?? -1) || planned.status == .completed {
        lists.showLocally(entry.media, planned, account: account)
      }
    }
  }

  /// Sends the waiting updates now (a "Retry" button).
  func retryPending() async {
    retryDelay = 0
    await flush()
  }

  /// Drops the waiting updates of the current account (a "Discard" button: the ones `pending` lists).
  func discardPending() {
    let account = AccountStore.shared.current?.id
    let entries = load()
    store(entries.filter { !Self.isListed($0, account: account) })
    putBack(entries.filter { $0.account == account }, account)
    // The lists of this device go back to what the service has.
    Task { await MediaListService.shared.refresh() }
  }

  /// Changes given up: their titles show what they showed before the first one.
  private func putBack(_ entries: [Entry], _ account: String?) {
    guard AccountStore.shared.current?.id == account else { return }
    var seen: Set<String> = []
    for entry in entries.sorted(by: { $0.date < $1.date }) where seen.insert(entry.media.id).inserted {
      if let before = entry.before { MediaListService.shared.restore(entry.media, before) }
    }
  }

  /// An account signed out (ProfilesService): its waiting updates can no longer be sent.
  func dropAccount(_ id: String) {
    let entries = load()
    let kept = entries.filter { $0.account != id }
    if kept.count != entries.count { store(kept) }
  }

  private func add(_ entry: Entry) {
    claimLegacyEntries()
    store(load().filter { !($0.account == entry.account && $0.edit == nil && $0.media.id == entry.media.id && $0.episode == entry.episode) } + [entry])
    flushSoon()
  }

  /// Entries of older versions carry no account: they are given to the current one, which the queue used to send
  /// them for, so that a later profile switch no longer moves them to another list.
  private func claimLegacyEntries() {
    guard let account = AccountStore.shared.current?.id else { return }
    let entries = load()
    guard entries.contains(where: { $0.account == nil }) else { return }
    store(entries.map { entry in
      var copy = entry
      if copy.account == nil { copy.account = account }
      return copy
    })
  }

  private func accountsChanged() {
    refreshPending(load())
    retryDelay = 0
    if started { flushSoon() }
  }

  /// Listed in `pending` (and sent): the updates of `account`, and those not yet given to an account.
  private static func isListed(_ entry: Entry, account: String?) -> Bool {
    entry.account == nil || entry.account == account
  }

  private func observeConnection() {
    withObservationTracking {
      _ = ServiceNetworkMonitor.shared.isOnline
      _ = ServiceNetworkMonitor.shared.isAniListDown
    } onChange: {
      Task { @MainActor in
        let queue = DownloadProgressQueue.shared
        queue.retryDelay = 0
        queue.flushSoon()
        queue.observeConnection()
      }
    }
  }

  private func flushSoon(_ delay: Double = 3) {
    flushTask?.cancel()
    flushTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      if Task.isCancelled { return }
      // Its own task: a later `flushSoon` must not cancel the requests.
      Task { @MainActor in await DownloadProgressQueue.shared.flush() }
    }
  }

  /// Key of the entry being sent.
  @ObservationIgnored private var sending: String?

  func flush() async {
    if flushing {
      flushAgain = true
      return
    }
    let network = ServiceNetworkMonitor.shared
    guard network.isOnline, let account = AccountStore.shared.current else { return }
    // Sent once the service works again, or once the user logged in again.
    if account.isAniList, network.isAniListDown || !SessionToken.isAniListTokenUsable(account.token) { return }
    claimLegacyEntries()
    let entries = load().filter { $0.account == account.id }.sorted { $0.date < $1.date }
    guard !entries.isEmpty else { return }
    AppLog.info(.library, "Sending \(entries.count) list changes that waited")
    flushing = true
    flushAgain = false
    let unneeded = ListEditLogic.superseded(entries.map { ListEditLogic.Waiting(key: $0.key, media: $0.media.id, episode: $0.edit == nil ? $0.episode : nil) })
    var sent = 0
    var failed = false
    /// Titles with a change that could not be sent: their next ones wait, to stay in order.
    var blocked: Set<String> = []
    /// Episodes that a later one of the same title covers.
    var covered: [String: Set<String>] = [:]
    for entry in entries where !blocked.contains(entry.media.id) {
      // Another profile was chosen meanwhile: the rest waits for this account, the new one's updates are sent next.
      guard network.isOnline, let current = AccountStore.shared.current, current.id == account.id else {
        failed = true
        break
      }
      // Undone or discarded meanwhile.
      guard load().contains(where: { $0.key == entry.key }) else { continue }
      if unneeded.contains(entry.key) {
        // Dropped once the later episode is saved.
        covered[entry.media.id, default: []].insert(entry.key)
        continue
      }
      sending = entry.key
      let result = await send(entry, account: current)
      sending = nil
      switch result {
      case .saved:
        let done = covered.removeValue(forKey: entry.media.id) ?? []
        store(load().filter { $0.key != entry.key && !done.contains($0.key) })
        sent += 1
      case .unreachable:
        blocked.insert(entry.media.id)
        failed = true
      case .refused:
        blocked.insert(entry.media.id)
        failed = true
        refused(entry)
      }
    }
    flushing = false
    if sent > 0 {
      let service = account.isAniList ? "AniList" : "MyAnimeList"
      ServiceMessages.shared.post(.success, "List Updated", sent == 1 ? "A change made offline was sent to \(service)." : "\(sent) changes made offline were sent to \(service).")
      // Discord, the home rows and the other screens show what the service really saved.
      if !failed { Task { await MediaListService.shared.refresh() } }
    }
    if failed {
      retryDelay = min(max(60, retryDelay * 2), 1800)
      flushSoon(retryDelay)
    } else {
      retryDelay = 0
      if flushAgain { flushSoon() }
    }
  }

  private func send(_ entry: Entry, account: AccountProfile) async -> MediaListService.SaveResult {
    if let edit = entry.edit { return await MediaListService.shared.send(entry.media, edit, account: account) }
    switch await MediaListService.shared.updateAfterWatching(entry.media, episode: entry.episode, mode: .replay) {
    case .done: return .saved
    case .unsent: return .unreachable
    case .refused: return .refused
    }
  }

  private func refused(_ entry: Entry) {
    let attempts = (entry.attempts ?? 0) + 1
    guard attempts >= Self.maxAttempts else {
      store(load().map { candidate in
        var copy = candidate
        if candidate.key == entry.key { copy.attempts = attempts }
        return copy
      })
      return
    }
    store(load().filter { $0.key != entry.key })
    if !hasWaiting(entry.media) { putBack([entry], entry.account) }
    ServiceMessages.shared.post(.error, "Failed to Update Progress", "\(AniListService.shared.title(entry.media)): \(Self.detail(entry)) could not be saved to your list.")
  }

  private static func detail(_ entry: Entry) -> String {
    guard let edit = entry.edit else { return "Episode \(entry.episode)" }
    return edit.isDelete ? "Removed from the list" : "\(edit.status.label), episode \(edit.progress)"
  }

  private func load() -> [Entry] {
    guard let data = UserDefaults.standard.data(forKey: Self.storageKey) else { return [] }
    return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
  }

  private func store(_ entries: [Entry]) {
    if entries.isEmpty {
      UserDefaults.standard.removeObject(forKey: Self.storageKey)
    } else if let data = try? JSONEncoder().encode(entries) {
      UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
    refreshPending(entries)
  }

  private func refreshPending(_ entries: [Entry]) {
    let account = AccountStore.shared.current?.id
    pending = entries.filter { Self.isListed($0, account: account) }.sorted { $0.date < $1.date }.map { entry in
      PendingListUpdate(id: entry.key, title: entry.media.title.display(), detail: Self.detail(entry), date: entry.date)
    }
  }
}
