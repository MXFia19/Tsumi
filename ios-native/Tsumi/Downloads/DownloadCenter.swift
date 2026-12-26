import Foundation
import AVFoundation
import Observation
import UIKit

/// Offline downloads (desktop: common/modules/downloads/downloads.js + electron/src/main/downloads/manager.js).
/// A fresh stream is resolved with the extensions each time a download starts (source links expire). Direct files
/// use background URLSession download tasks (byte range parts, DownloadParts, so a failure or a fresh link continues
/// where it stopped; one task when the server doesn't support Range); clear HLS uses AVAssetDownloadURLSession with the variant
/// of the Download Quality setting; AES-128 HLS (keys AVFoundation does not keep offline) is saved segment by
/// segment and played through the loopback server. Subtitles, cover and metadata are saved in the item folder.
@MainActor
@Observable
final class DownloadCenter {
  static let shared = DownloadCenter()

  static let fileSessionID = "org.tsumi.app.downloads.files"
  static let assetSessionID = "org.tsumi.app.downloads.hls"
  /// Version of the app whose background session gave unreadable files (see leaveBackgroundSession).
  private static let foregroundKey = "tsumi.downloads.foregroundSession"
  /// A stream resolved by the player is used when a fresh resolution fails and it is younger than this.
  private static let seedMaxAge: TimeInterval = 15 * 60
  private static let autoRetries = 2
  private static let segmentRetries = 2
  /// Segment tasks running at once per hlsFiles download while the app is active (hundreds of background tasks
  /// created at once slow the session down). The rest start together when the app goes to the background, so
  /// the system keeps downloading while the app is suspended.
  private static let segmentWindow = 24
  /// Same for the parts of a direct file (big requests, and file hosts often limit the connections).
  private static let partWindow = 3

  /// Every download, oldest first.
  private(set) var items: [DownloadItem] = []

  @ObservationIgnored private let delegate = DownloadSessionDelegate()
  @ObservationIgnored private var fileSession: URLSession?
  /// The files are downloaded by the app itself, not by the system: only while Tsumi is open.
  private(set) var needsAppOpen = false
  @ObservationIgnored private var assetSession: AVAssetDownloadURLSession?
  @ObservationIgnored private var started = false
  /// Last tenth of each download written in the log, and why the queue waits.
  @ObservationIgnored private var loggedTenths: [String: Int] = [:]
  @ObservationIgnored private var loggedWait: String?
  /// "Download Now" on mobile data: until the next Wi-Fi connection.
  private(set) var mobileUntilWiFi = false
  /// Downloads whose transfers iOS keeps off mobile data.
  @ObservationIgnored private var restricted = Set<String>()
  /// Both background sessions reported their running tasks (pump waits for it).
  @ObservationIgnored private var reconnected = 0
  /// Items whose resolution / preparation runs in this process (token of the run, so a paused then resumed
  /// item never continues an older run).
  @ObservationIgnored private var preparing: [String: UUID] = [:]
  @ObservationIgnored private var fileTasks: [String: URLSessionDownloadTask] = [:]
  @ObservationIgnored private var segmentTasks: [String: [Int: URLSessionDownloadTask]] = [:]
  /// Bytes received by the running part tasks (by task identifier), and size of the parts already saved.
  @ObservationIgnored private var partWritten: [String: [Int: Int64]] = [:]
  @ObservationIgnored private var partSaved: [String: Int64] = [:]
  /// Parts being joined into the video.
  @ObservationIgnored private var joinTasks: [String: Task<Void, Error>] = [:]
  @ObservationIgnored private var assetTasks: [String: AVAssetDownloadTask] = [:]
  @ObservationIgnored private var segmentFailures: [String: Int] = [:]
  /// Request headers of the segment downloads of each item (to retry a segment).
  @ObservationIgnored private var segmentHeaders: [String: [String: String]] = [:]
  @ObservationIgnored private var segmentURLs: [String: [String: (url: URL, range: ClosedRange<Int64>?)]] = [:]
  /// Segments of each hlsFiles download not started yet (see `segmentWindow`).
  @ObservationIgnored private var segmentPending: [String: [HLSResource]] = [:]
  /// Tasks cancelled by this app (pause, remove, replaced task), by task identifier of each session: their
  /// completion is expected. Any other cancelled task was cancelled by the system (app force quit...): its
  /// resume data is kept and the download starts again.
  @ObservationIgnored private var ownFileCancels = Set<Int>()
  @ObservationIgnored private var ownAssetCancels = Set<Int>()
  /// index.json was read and every entry decoded: the startup sweep may delete what the index doesn't reference.
  @ObservationIgnored private var indexIntact = false
  @ObservationIgnored var backgroundCompletionHandlers: [String: () -> Void] = [:]
  @ObservationIgnored private var saveTask: Task<Void, Never>?
  @ObservationIgnored private var backgroundObserver: NSObjectProtocol?
  @ObservationIgnored private var foregroundObserver: NSObjectProtocol?

  private init() {}

  // MARK: - Lifecycle

  /// Loads the list and reconnects to the background sessions (tasks keep running while the app is closed).
  func start() {
    guard !started else { return }
    started = true
    load()
    let files = URLSessionConfiguration.background(withIdentifier: Self.fileSessionID)
    files.sessionSendsLaunchEvents = true
    files.isDiscretionary = false
    files.httpMaximumConnectionsPerHost = 4
    let fileSession = URLSession(configuration: files, delegate: delegate, delegateQueue: nil)
    self.fileSession = fileSession
    if UserDefaults.standard.string(forKey: Self.foregroundKey) == ShellAppInfo.version { useForegroundSession() }
    let assets = URLSessionConfiguration.background(withIdentifier: Self.assetSessionID)
    assets.sessionSendsLaunchEvents = true
    assets.isDiscretionary = false
    let assetSession = AVAssetDownloadURLSession(configuration: assets, assetDownloadDelegate: delegate, delegateQueue: OperationQueue.main)
    self.assetSession = assetSession
    fileSession.getAllTasks { tasks in
      let found = tasks.compactMap { $0 as? URLSessionDownloadTask }
      Task { @MainActor in DownloadCenter.shared.reattach(fileTasks: found) }
    }
    assetSession.getAllTasks { tasks in
      let found = tasks.compactMap { $0 as? AVAssetDownloadTask }
      Task { @MainActor in DownloadCenter.shared.reattach(assetTasks: found) }
    }
    DownloadProgressQueue.shared.start()
    AutoDownload.shared.start()
    DownloadKeepAlive.shared.start()
    observeConnection()
    // The segments still waiting start before the app is suspended (the session goes on without the app).
    backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        DownloadCenter.shared.startAllPendingSegments()
        DownloadCenter.shared.save(now: true)
      }
    }
    // Offline AES-HLS plays through the loopback server, whose socket iOS may reclaim while the app is suspended.
    foregroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
      DownloadLocalServer.shared.restartIfNeeded()
    }
  }

  private func useForegroundSession() {
    let configuration = URLSessionConfiguration.default
    configuration.httpMaximumConnectionsPerHost = 4
    configuration.urlCache = nil
    fileSession = URLSession(configuration: configuration, delegate: DownloadSessionDelegate(), delegateQueue: nil)
    needsAppOpen = true
  }

  /// The background session finishes its transfers but the app can't read their files: every download would fail once
  /// complete. The app downloads by itself from now on, which stops while it is closed or in the background.
  private func leaveBackgroundSession(_ error: Error) {
    guard !needsAppOpen else { return }
    let keepsAwake = DownloadKeepAlive.shared.mode != .off
    AppLog.failure(.downloads, "The background downloads of iOS don't work on this install, the app downloads by itself", error)
    UserDefaults.standard.set(ShellAppInfo.version, forKey: Self.foregroundKey)
    useForegroundSession()
    guard !keepsAwake else { return }
    ServiceMessages.shared.post(.warning, "Keep Tsumi open to download", "iOS doesn't let this install download in the background. Settings > App > Downloads > Continue in the Background can help.")
  }

  /// In the background without the background session: a transfer started now would be cut by iOS.
  private var waitsForApp: Bool { needsAppOpen && !DownloadKeepAlive.shared.isActive && UIApplication.shared.applicationState == .background }

  /// A download runs or waits its turn.
  var hasWork: Bool { items.contains { $0.status.isRunning || $0.status == .queued } }

  /// Starts the queued downloads when the connection comes back, and follows Wi-Fi / mobile data and its setting.
  private func observeConnection() {
    withObservationTracking {
      _ = ShellConnectionMonitor.shared.isOffline
      _ = ServiceNetworkMonitor.shared.isMetered
      _ = AppSettings.shared.values
    } onChange: {
      Task { @MainActor in
        let center = DownloadCenter.shared
        center.observeConnection()
        center.applyNetworkRules()
        center.pump()
      }
    }
  }

  // MARK: - Wi-Fi only

  private var allowsMobile: Bool { !AppSettings.shared.values.downloadWifiOnly || mobileUntilWiFi }

  /// On mobile data (or a personal hotspot) while downloads are kept to Wi-Fi.
  var waitsForWiFi: Bool { !allowsMobile && ServiceNetworkMonitor.shared.isMetered }

  func allowMobileUntilWiFi() {
    AppLog.info(.downloads, "Mobile data allowed until the next Wi-Fi connection")
    mobileUntilWiFi = true
    applyNetworkRules()
    pump()
  }

  /// Stops the transfers when mobile data takes over, and restarts those whose requests carry the other rule.
  private func applyNetworkRules() {
    guard reconnected >= 2 else { return }
    let network = ServiceNetworkMonitor.shared
    if mobileUntilWiFi, network.isOnline, !network.isMetered { mobileUntilWiFi = false }
    if waitsForWiFi {
      for item in items where item.status.isRunning && joinTasks[item.id] == nil {
        AppLog.info(.downloads, "\(item.id): stopped at \(Int(item.progress * 100)) %, it waits for Wi-Fi")
        suspendTransfers(item.id)
        update(item.id) { $0.status = .queued }
      }
      return
    }
    for item in items where restricted.contains(item.id) == allowsMobile {
      let id = item.id
      // A HLS download of iOS can't change its rule without starting over: only when it would stay stuck.
      if let task = assetTasks[id] {
        guard allowsMobile, network.isMetered else { continue }
        assetTasks.removeValue(forKey: id)
        ownAssetCancels.insert(task.taskIdentifier)
        task.cancel()
      } else if fileTasks[id] == nil, segmentTasks[id]?.isEmpty ?? true {
        // The saved request of a stopped file keeps the old rule.
        if allowsMobile, item.hasResumeData, item.status != .completed { update(id) { $0.hasResumeData = false } }
        continue
      }
      AppLog.info(.downloads, "\(id): starts again, mobile data is now \(allowsMobile ? "allowed" : "not allowed")")
      if let task = fileTasks.removeValue(forKey: id) {
        ownFileCancels.insert(task.taskIdentifier)
        task.cancel()
      }
      cancelSegments(id)
      preparing.removeValue(forKey: id)
      update(id) {
        if $0.status.isRunning { $0.status = .queued }
        $0.hasResumeData = false
      }
    }
  }

  /// Stops the transfers of a download, keeping what is saved.
  private func suspendTransfers(_ id: String) {
    preparing.removeValue(forKey: id)
    if let task = fileTasks.removeValue(forKey: id) {
      ownFileCancels.insert(task.taskIdentifier)
      task.cancel(byProducingResumeData: { data in
        Task { @MainActor in DownloadCenter.shared.storeResumeData(id, data) }
      })
    }
    cancelSegments(id)
    assetTasks[id]?.suspend()
  }

  /// Remembers the network rule the new transfers of a download get.
  private func noteNetworkRule(_ id: String) {
    if allowsMobile { restricted.remove(id) } else { restricted.insert(id) }
  }

  private func applyNetworkRule(to request: inout URLRequest, id: String) {
    noteNetworkRule(id)
    request.allowsCellularAccess = allowsMobile
    request.allowsExpensiveNetworkAccess = allowsMobile
  }

  private func reattach(fileTasks tasks: [URLSessionDownloadTask]) {
    AppLog.info(.downloads, "\(tasks.count) file transfers of iOS found at launch")
    for task in tasks {
      if task.originalRequest?.allowsExpensiveNetworkAccess == false, let tag = DownloadTaskTag(task.taskDescription) { restricted.insert(tag.id) }
      guard !needsAppOpen, let tag = DownloadTaskTag(task.taskDescription), let item = self.item(tag.id), item.status != .completed, item.status != .paused else {
        ownFileCancels.insert(task.taskIdentifier)
        task.cancel()
        continue
      }
      if tag.file == DownloadTaskTag.videoFile {
        fileTasks[tag.id] = task
      } else {
        segmentTasks[tag.id, default: [:]][task.taskIdentifier] = task
        if let url = task.originalRequest?.url {
          segmentURLs[tag.id, default: [:]][tag.file] = (url, tag.range)
          segmentHeaders[tag.id] = task.originalRequest?.allHTTPHeaderFields ?? [:]
        }
      }
      update(tag.id) { $0.status = .downloading }
    }
    reconnectedSession()
  }

  private func reattach(assetTasks tasks: [AVAssetDownloadTask]) {
    AppLog.info(.downloads, "\(tasks.count) HLS transfers of iOS found at launch")
    for task in tasks {
      // Unknown, finished or duplicate download: cancelled, its partial package is deleted on completion.
      guard let id = task.taskDescription, let item = self.item(id), item.status != .completed, assetTasks[id] == nil else {
        ownAssetCancels.insert(task.taskIdentifier)
        task.cancel()
        continue
      }
      assetTasks[id] = task
      noteNetworkRule(id)
      if item.status != .paused { update(id) { $0.status = .downloading } }
    }
    reconnectedSession()
  }

  private func reconnectedSession() {
    reconnected += 1
    guard reconnected == 2 else { return }
    let counts = Dictionary(grouping: items, by: { String(describing: $0.status) }).map { "\($0.value.count) \($0.key)" }.sorted()
    AppLog.info(.downloads, "\(items.count) downloads\(counts.isEmpty ? "" : ": " + counts.joined(separator: ", "))\(needsAppOpen ? ", only while the app is open" : "")")
    // Interrupted while resolving / preparing, or tasks lost: start again with a fresh link.
    for item in items where item.status.isRunning {
      let hasTasks = fileTasks[item.id] != nil || !(segmentTasks[item.id]?.isEmpty ?? true) || assetTasks[item.id] != nil
      if !hasTasks {
        if item.kind == .hlsFiles || parts(item.id) != nil, isComplete(item.id) {
          finishFiles(item.id)
        } else {
          update(item.id) { $0.status = .queued }
        }
      }
    }
    sweepOrphans()
    applyNetworkRules()
    cleanUpWatched()
    pump()
  }

  /// Startup sweep: item folders and .movpkg packages no download references (a download cancelled while its
  /// transfer started, removed while a task was landing, a crash). Only after a clean read of the index, and the
  /// packages only while no download runs (the package of a running HLS download is not referenced yet).
  private func sweepOrphans() {
    guard indexIntact else { return }
    let protected = UserDefaults.standard.stringArray(forKey: Self.protectedKey) ?? []
    let ids = Set(items.map(\.id)).union(protected)
    let assetPaths = Set(items.compactMap(\.assetPath))
    // Packages carry no download id: with entries lost, none can be told unused.
    let idle = protected.isEmpty && assetTasks.isEmpty && !items.contains { $0.status.isRunning || $0.status == .queued || ($0.status == .paused && $0.kind == .hlsAsset) }
    Task.detached(priority: .utility) {
      DownloadStorage.removeOrphans(keeping: ids, assetPaths: assetPaths, packages: idle)
    }
  }

  /// application(_:handleEventsForBackgroundURLSession:completionHandler:)
  func handleBackgroundEvents(_ identifier: String, completion: @escaping () -> Void) {
    backgroundCompletionHandlers[identifier] = completion
    start()
  }

  func backgroundEventsFinished(_ identifier: String) {
    AppLog.info(.downloads, "Background events of iOS handled")
    save(now: true)
    backgroundCompletionHandlers.removeValue(forKey: identifier)?()
  }

  // MARK: - Persistence

  private func load() {
    guard FileManager.default.fileExists(atPath: DownloadStorage.indexURL.path) else { return }
    let list: [DownloadLossyItem]
    do {
      list = try JSONDecoder().decode([DownloadLossyItem].self, from: Data(contentsOf: DownloadStorage.indexURL))
    } catch {
      AppLog.failure(.downloads, "Reading the list of downloads", error)
      protectUnlisted()
      return
    }
    let loaded = list.compactMap { $0.value }
    if loaded.count < list.count { AppLog.warning(.downloads, "\(list.count - loaded.count) unreadable downloads in the list") }
    items = loaded.sorted { $0.createdAt < $1.createdAt }
    indexIntact = loaded.count == list.count
    if !indexIntact { protectUnlisted() }
  }

  private static let protectedKey = "tsumi.downloads.protected"

  /// The list lost entries: it is copied aside, and the folders no entry names any more are never swept. The next save
  /// writes a clean but shorter list, which used to have their videos deleted at the following launch.
  private func protectUnlisted() {
    let index = DownloadStorage.indexURL
    let copy = index.deletingLastPathComponent().appendingPathComponent("index-damaged.json")
    try? FileManager.default.removeItem(at: copy)
    try? FileManager.default.copyItem(at: index, to: copy)
    let listed = Set(items.map(\.id))
    let folders = ((try? FileManager.default.contentsOfDirectory(atPath: DownloadStorage.root.path)) ?? []).filter { !listed.contains($0) }
    let known = UserDefaults.standard.stringArray(forKey: Self.protectedKey) ?? []
    UserDefaults.standard.set(Array(Set(known + folders)), forKey: Self.protectedKey)
    AppLog.warning(.downloads, "The list of downloads was damaged: a copy is kept, and so are the files it no longer names")
  }

  private func save(now: Bool = false) {
    saveTask?.cancel()
    if now {
      writeIndex()
      return
    }
    saveTask = Task { @MainActor in
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      guard !Task.isCancelled else { return }
      DownloadCenter.shared.writeIndex()
    }
  }

  private func writeIndex() {
    do {
      try JSONEncoder().encode(items).write(to: DownloadStorage.indexURL, options: .atomic)
    } catch {
      AppLog.failure(.downloads, "Saving the list of downloads", error)
    }
  }

  private func writeMetadata(_ id: String) {
    guard var item = self.item(id), let folder = try? DownloadStorage.ensureFolder(id) else { return }
    item.seed = nil
    do {
      try JSONEncoder().encode(item).write(to: folder.appendingPathComponent("metadata.json"), options: .atomic)
    } catch {
      AppLog.failure(.downloads, "\(id): saving its details", error, level: .warning)
    }
  }

  // MARK: - Lookups

  func item(_ id: String) -> DownloadItem? {
    items.first { $0.id == id }
  }

  /// Download of an episode (any status).
  func item(media: Media, episode: EpisodeRef) -> DownloadItem? {
    let id = DownloadNaming.id(mediaKey: media.id, episode: episode)
    if let exact = item(id) { return exact }
    // An absolute episode number also matches a season episode of the same number.
    return items.first { $0.media.id == media.id && $0.episode.number == episode.number && episode.season == nil }
  }

  var storageUsed: Int64 {
    items.reduce(0) { $0 + ($1.status == .completed ? ($1.sizeOnDisk ?? $1.bytes) : $1.bytes) }
  }

  private func update(_ id: String, _ change: (inout DownloadItem) -> Void) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    change(&items[index])
    save()
  }

  // MARK: - Adding

  /// Queues episodes of one title. `source` keeps the extension / search result to use; `seed` is the stream the
  /// player already resolved (fallback only). `options` are the choices of the download sheet: a failed or paused
  /// download starts over with them (what it saved can be another file).
  func download(media: Media, episodes: [(ref: EpisodeRef, title: String?)], source: DownloadSource? = nil, seed: DownloadSeed? = nil, options: DownloadOptions? = nil) {
    // Downloads are listed, resumed and re-resolved by their AniList / TMDB title: not offered for a Sora module
    // result played as it is (its player has no "Download Episode").
    guard !media.isSoraResult else { return }
    start()
    if ExtensionManager.shared.enabledExtensions().isEmpty && seed == nil {
      ServiceMessages.shared.post(.error, "No extension enabled", "Downloads use your extensions to find the episode. Add or enable one in Settings > Extensions.")
      return
    }
    var added = 0
    for episode in episodes {
      let id = DownloadNaming.id(mediaKey: media.id, episode: episode.ref)
      if options != nil, let existing = item(id), existing.status == .failed || existing.status == .paused { remove(id) }
      if let existing = item(id) {
        if existing.status == .paused, assetTasks[id] != nil {
          // A suspended HLS download goes on where it stopped (a new task would orphan its partial package).
          resume(id)
          added += 1
        } else if existing.status == .failed || existing.status == .paused {
          update(id) {
            $0.status = .queued
            $0.error = nil
            $0.attempts = 0
            $0.failedExtensions = nil
            if let seed { $0.seed = seed }
          }
          added += 1
        }
        continue
      }
      items.append(DownloadItem(id: id, media: media, episode: episode.ref, episodeTitle: episode.title, source: source, seed: seed, options: options))
      added += 1
    }
    // At once: iOS may suspend and close the app right after.
    save(now: added > 0)
    AutoDownload.shared.noteAdded(media, episodes.map(\.ref))
    let title = AniListService.shared.title(media)
    if added > 0 {
      AppLog.info(.downloads, "\(added) queued: \(media.id), episodes \(episodes.prefix(20).map { String($0.ref.number) }.joined(separator: ", ")), from \(source?.extensionKey ?? "the default extension")")
      if let options {
        AppLog.info(.downloads, "Chosen: server \(options.serverTitle ?? "the only one")\(options.allowsOtherServers ? " or another" : ""), quality \(options.quality ?? "the only one"), audio \(options.audio.map { "\($0.name) \($0.language ?? "")" } ?? "the only one")")
      }
      let detail = (episodes.count == 1 ? "\(title) - Episode \(episodes[0].ref.number)" : title) + (waitsForWiFi ? " · Waits for Wi-Fi" : "")
      ServiceMessages.shared.post(.success, added == 1 ? "Download queued" : "\(added) downloads queued", detail)
    } else {
      ServiceMessages.shared.post(.info, "Already in your downloads", title)
    }
    pump()
  }

  /// "Download Episode" of the player: the episode playing, from the result it was played from.
  func downloadFromPlayer(session: PlaybackSession, source: PlaybackSource?, extensionKey: String) {
    guard !session.media.isSoraResult else { return }
    let server = session.currentServer
    if let server, server.url.isFileURL || server.url.host == "127.0.0.1" {
      ServiceMessages.shared.post(.info, "Already downloaded", "This episode plays from your downloads.")
      return
    }
    let recipe = DownloadSource(
      extensionKey: source?.extensionKey ?? extensionKey,
      extensionName: ShellPlayback.extensionName(source?.extensionKey ?? extensionKey),
      href: source?.href,
      title: source?.title,
      serverTitle: server?.title
    )
    let seed = server.map { DownloadSeed(url: $0.url, headers: $0.headers, subtitleURL: session.subtitleURL, serverTitle: $0.title, date: Date()) }
    DownloadOptionsPresenter.shared.download(media: session.media, episodes: [(ref: session.episode, title: session.episodeTitle)], source: recipe, seed: seed)
  }

  // MARK: - Actions

  func pause(_ id: String) {
    guard let item = self.item(id), item.status != .completed else { return }
    AppLog.info(.downloads, "\(id): paused at \(Int(item.progress * 100)) %")
    suspendTransfers(id)
    update(id) {
      $0.status = .paused
      $0.error = nil
    }
  }

  func resume(_ id: String) {
    guard let item = self.item(id), item.status == .paused || item.status == .failed else { return }
    AppLog.info(.downloads, "\(id): resumed (was \(item.status))")
    if item.status == .paused, !waitsForWiFi, let task = assetTasks[id] {
      task.resume()
      update(id) { $0.status = .downloading }
      return
    }
    update(id) {
      $0.status = .queued
      $0.error = nil
      $0.attempts = 0
      $0.failedExtensions = nil
    }
    pump()
  }

  /// Cancel (running) or Delete (finished): stops the tasks and removes the files.
  func remove(_ id: String) {
    guard let item = self.item(id) else { return }
    preparing.removeValue(forKey: id)
    AppLog.info(.downloads, "\(id): deleted (was \(item.status), \(DownloadNaming.bytes(item.bytes)))")
    loggedTenths.removeValue(forKey: id)
    if let task = fileTasks.removeValue(forKey: id) {
      ownFileCancels.insert(task.taskIdentifier)
      task.cancel()
    }
    cancelSegments(id)
    // Its partial .movpkg is deleted when the cancel completes (assetCompleted).
    if let task = assetTasks.removeValue(forKey: id) {
      ownAssetCancels.insert(task.taskIdentifier)
      task.cancel()
    }
    items.removeAll { $0.id == id }
    try? FileManager.default.removeItem(at: DownloadStorage.folder(id))
    if let path = item.assetPath {
      try? FileManager.default.removeItem(at: DownloadStorage.homeURL(path))
    }
    save(now: true)
    pump()
  }

  func removeAll(mediaKey: String) {
    for item in items where item.media.id == mediaKey { remove(item.id) }
  }

  private func cancelSegments(_ id: String) {
    if let tasks = segmentTasks.removeValue(forKey: id) {
      for task in tasks.values {
        ownFileCancels.insert(task.taskIdentifier)
        task.cancel()
      }
    }
    segmentPending.removeValue(forKey: id)
    segmentURLs.removeValue(forKey: id)
    segmentHeaders.removeValue(forKey: id)
    partWritten.removeValue(forKey: id)
    partSaved.removeValue(forKey: id)
    joinTasks.removeValue(forKey: id)?.cancel()
    // The running parts are lost: the row shows what is saved.
    if parts(id) != nil { refreshPartProgress(id) }
  }

  private func storeResumeData(_ id: String, _ data: Data?) {
    guard item(id) != nil else { return }
    guard let data else {
      AppLog.info(.downloads, "\(id): the server doesn't allow to continue, it will start over")
      return
    }
    do {
      try data.write(to: DownloadStorage.ensureFolder(id).appendingPathComponent("resume.data"), options: .atomic)
      update(id) { $0.hasResumeData = true }
    } catch {
      AppLog.failure(.downloads, "\(id): saving where it stopped", error, level: .warning)
    }
  }

  // MARK: - Queue

  private var maxConcurrent: Int {
    min(max(AppSettings.shared.values.downloadMaxConcurrent, 1), 5)
  }

  func pump() {
    guard started, reconnected >= 2 else { return }
    // Offline: the queue waits (a resolution would fail and use up the retries); see observeConnection.
    let wait = ShellConnectionMonitor.shared.isOffline ? "no connection" : (waitsForApp ? "the app must be open" : (waitsForWiFi ? "Wi-Fi only" : nil))
    if wait != loggedWait, wait == nil || items.contains(where: { $0.status == .queued }) {
      loggedWait = wait
      AppLog.info(.downloads, wait.map { "The queue waits: \($0)" } ?? "The queue goes on")
    }
    guard wait == nil else { return }
    var free = maxConcurrent - items.filter { $0.status.isRunning }.count
    guard free > 0 else { return }
    for item in items where item.status == .queued {
      guard free > 0 else { break }
      free -= 1
      run(item.id)
    }
  }

  private func run(_ id: String) {
    if let task = assetTasks[id] {
      // Suspended while it waited for Wi-Fi.
      task.resume()
      update(id) {
        $0.status = .downloading
        $0.error = nil
      }
      return
    }
    AppLog.info(.downloads, "\(id): getting a link")
    update(id) {
      $0.status = .resolving
      $0.error = nil
    }
    let token = UUID()
    preparing[id] = token
    // Lets a resolution started while in the background (session events) finish.
    let background = DownloadBackgroundTask()
    background.begin("Tsumi download \(id)")
    Task { @MainActor in
      defer { background.end() }
      do {
        guard let item = self.item(id) else { return }
        let stream = try await self.resolve(item)
        guard self.preparing[id] == token, self.item(id)?.status == .resolving else { return }
        self.update(id) {
          if let source = stream.source { $0.source = source }
          $0.seed = nil
          $0.status = .downloading
        }
        _ = try DownloadStorage.ensureFolder(id)
        self.writeMetadata(id)
        await self.saveExtras(id, stream: stream)
        guard self.preparing[id] == token else { return }
        // Re-checked after every await of the transfer start: a pause / cancel meanwhile must not start a task.
        try await self.startTransferWithFallback(id, stream: stream) {
          self.preparing[id] == token && self.item(id)?.status == .downloading
        }
        // Only this run's token: a pause + resume meanwhile started a newer run.
        if self.preparing[id] == token { self.preparing.removeValue(forKey: id) }
      } catch {
        guard self.preparing[id] == token else { return }
        self.preparing.removeValue(forKey: id)
        if error is DownloadSuperseded { return }
        self.failed(id, error)
      }
    }
  }

  /// Failure: retried with a fresh link (expired links are the usual cause) unless final.
  private func failed(_ id: String, _ error: Error) {
    guard let item = self.item(id), item.status != .paused else { return }
    AppLog.failure(.downloads, "\(id): failed at \(DownloadNaming.bytes(item.bytes)) of \(DownloadNaming.bytes(item.totalBytes)) (attempt \(item.attempts + 1))", error)
    if error is DownloadFileUnreadable, !needsAppOpen {
      leaveBackgroundSession(error)
      update(id) {
        $0.status = .queued
        $0.error = nil
        $0.hasResumeData = false
      }
      pump()
      return
    }
    if ShellConnectionMonitor.shared.isOffline || waitsForApp || waitsForWiFi {
      AppLog.info(.downloads, "\(id): goes on once the connection or the app is back")
      // Connection lost, or app in the background: continue once it is back (pump runs again then).
      update(id) {
        $0.status = .queued
        $0.error = nil
      }
      return
    }
    let final = (error as? DownloadFailure)?.final ?? false
    if !final && item.attempts < Self.autoRetries {
      AppLog.info(.downloads, "\(id): new attempt with a fresh link in 4 seconds")
      update(id) {
        $0.attempts += 1
        $0.status = .queued
        $0.error = nil
      }
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        DownloadCenter.shared.pump()
      }
      return
    }
    if tryNextExtension(item, error) { return }
    AppLog.error(.downloads, "\(id): given up\(final ? "" : " after \(item.attempts + 1) attempts"): \(Self.message(error))")
    update(id) {
      $0.status = .failed
      if let failed = item.failedExtensions, !failed.isEmpty {
        $0.error = "\(failed.count + 1) extensions tried, none worked. Last one: \(Self.message(error))"
      } else {
        $0.error = Self.message(error)
      }
    }
    save(now: true)
    pump()
  }

  /// Backup extensions: the next one that has not failed for this episode, from the start. Not for a download whose
  /// source was chosen in the sheet, unless another one was allowed there.
  private func tryNextExtension(_ item: DownloadItem, _ error: Error) -> Bool {
    guard AppSettings.shared.values.extensionFallback, Self.isServerProblem(error), !(error is DownloadFileUnreadable),
          item.options == nil || item.options?.allowsOtherServers == true,
          let current = DownloadResolver.loadedExtension(for: item)?.key ?? item.source?.extensionKey else { return false }
    let failed = (item.failedExtensions ?? []) + [current]
    guard let next = ExtensionManager.shared.extensionsInOrder().first(where: { !failed.contains($0.key) }) else { return false }
    AppLog.warning(.downloads, "\(item.id): \(current) failed (\(Self.message(error))), trying \(next.key)")
    let folder = DownloadStorage.folder(item.id)
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name != item.coverFile {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
    partWritten.removeValue(forKey: item.id)
    partSaved.removeValue(forKey: item.id)
    update(item.id) {
      var fresh = DownloadItem(id: $0.id, media: $0.media, episode: $0.episode, episodeTitle: $0.episodeTitle, source: DownloadSource(extensionKey: next.key, extensionName: next.displayName), seed: nil, options: $0.options)
      fresh.createdAt = $0.createdAt
      fresh.coverFile = $0.coverFile
      fresh.failedExtensions = failed
      $0 = fresh
    }
    save(now: true)
    pump()
    return true
  }

  // MARK: - Automatic clean-up

  /// Position of the player: marks a downloaded episode as watched while the clean-up is on.
  func notePlayback(media: Media, episode: EpisodeRef, time: Double, duration: Double) {
    let settings = AppSettings.shared.values
    guard settings.downloadCleanup != "never", duration > 0, time >= duration * Double(settings.playerAutocompleteThreshold) / 100,
          let item = self.item(DownloadNaming.id(mediaKey: media.id, episode: episode)), item.status == .completed,
          Date().timeIntervalSince(item.watchedAt ?? .distantPast) > 3600 else { return }
    AppLog.info(.downloads, "\(item.id): watched")
    update(item.id) { $0.watchedAt = Date() }
  }

  /// Deletes the watched downloads the setting no longer keeps, except the episode in the player.
  func cleanUpWatched() {
    guard reconnected >= 2 else { return }
    var playing = Set<String>()
    if let controller = PlayerPresentation.shared.controller {
      for episode in [controller.session.episode, controller.loadingEpisode].compactMap({ $0 }) {
        playing.insert(DownloadNaming.id(mediaKey: controller.session.media.id, episode: episode))
      }
    }
    let expired = DownloadCleanup.expired(items, mode: AppSettings.shared.values.downloadCleanup, playing: playing)
    guard !expired.isEmpty else { return }
    let removed = expired.compactMap { item($0) }
    AppLog.info(.downloads, "Clean-up: \(removed.count) watched episodes deleted")
    for item in removed { remove(item.id) }
    let size = DownloadNaming.bytes(removed.reduce(0) { $0 + ($1.sizeOnDisk ?? $1.bytes) })
    let name = removed.count == 1 ? "\(AniListService.shared.title(removed[0].media)) - \(removed[0].displayEpisode)" : "\(removed.count) episodes"
    ServiceMessages.shared.post(.info, "Watched download deleted", "\(name), \(size) freed")
  }

  static func message(_ error: Error) -> String {
    if let failure = error as? DownloadFailure { return failure.message }
    if let http = error as? HTTPError, case .status(let code, _) = http { return DownloadNaming.httpMessage(code) }
    if let urlError = error as? URLError {
      switch urlError.code {
      case .cannotFindHost, .dnsLookupFailed:
        // The host of the link does not exist (any more): retrying the same link won't help.
        let host = urlError.failingURL?.host
        return "The video server\(host.map { " (\($0))" } ?? "") doesn't exist any more: the source gave a dead link. Pick another server or source."
      case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost:
        return "Network error while downloading. Retry to continue."
      default: break
      }
    }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
      return "Not enough storage on this device."
    }
    return error.localizedDescription.isEmpty ? "Download failed" : error.localizedDescription
  }

  // MARK: - Fresh stream

  struct ResolvedStream {
    /// Another server of the same episode, tried when the chosen one is dead.
    struct Server {
      var url: URL
      var headers: [String: String]
      var title: String?
    }

    var url: URL
    var headers: [String: String]
    var subtitleURL: URL?
    var subtitles: [ExtensionSubtitle] = []
    var source: DownloadSource?
    /// The episode's other servers, in the order to try them (DownloadResolver).
    var alternatives: [Server] = []
  }

  /// A failure of the server itself (dead host, refused, HTTP error, unsupported or wrong file): another server of
  /// the episode may work. Not the device's own problems (offline, cancelled, storage full).
  private static func isServerProblem(_ error: Error) -> Bool {
    if PlaybackResolver.isCancellation(error) { return false }
    if let urlError = error as? URLError, [.cancelled, .notConnectedToInternet, .networkConnectionLost].contains(urlError.code) { return false }
    let nsError = error as NSError
    if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError { return false }
    return true
  }

  /// The chosen server first, then the episode's other servers while a server fails before its transfer starts:
  /// a dead link (e.g. a mirror host that no longer exists) must not stop the download when another server of the
  /// same episode works. The server that worked is remembered, so a retry starts with it. Same as the desktop
  /// downloader (electron/src/main/downloads/manager.js downloadWithFallback).
  private func startTransferWithFallback(_ id: String, stream: ResolvedStream, isCurrent: () -> Bool) async throws {
    let candidates = [ResolvedStream.Server(url: stream.url, headers: stream.headers, title: stream.source?.serverTitle)] + stream.alternatives
    var lastError: Error?
    for (index, candidate) in candidates.enumerated() {
      guard isCurrent() else { return }
      var attempt = stream
      attempt.url = candidate.url
      attempt.headers = candidate.headers
      if index > 0 {
        update(id) { item in
          if var source = item.source {
            source.serverTitle = candidate.title
            item.source = source
          }
        }
      }
      do {
        try await startTransfer(id, stream: attempt, isCurrent: isCurrent)
        return
      } catch {
        if error is DownloadSuperseded || ShellConnectionMonitor.shared.isOffline || !Self.isServerProblem(error) { throw error }
        AppLog.failure(.downloads, "\(id): server \(index + 1) of \(candidates.count) (\(candidate.title ?? "unnamed"))", error, level: .warning)
        lastError = error
      }
    }
    let error = lastError ?? DownloadFailure("Download failed")
    if candidates.count > 1 {
      throw DownloadFailure("None of the \(candidates.count) servers of this episode worked. Last one: \(Self.message(error))")
    }
    throw error
  }

  private func resolve(_ item: DownloadItem) async throws -> ResolvedStream {
    do {
      return try await DownloadResolver.resolve(item)
    } catch {
      if PlaybackResolver.isCancellation(error) { throw error }
      if let seed = item.seed, Date().timeIntervalSince(seed.date) < Self.seedMaxAge {
        AppLog.failure(.downloads, "\(item.id): no fresh link, the one of the player is used", error, level: .warning)
        return ResolvedStream(url: seed.url, headers: seed.headers, subtitleURL: seed.subtitleURL, source: nil)
      }
      throw error
    }
  }

  // MARK: - Transfer

  private enum StreamKind {
    /// `size` is known only when the server supports Range requests.
    case file(size: Int64?, fileExtension: String)
    case hls(text: String, url: URL)
  }

  /// Qualities and audio tracks of a server (download sheet).
  func inspect(url: URL, headers: [String: String]) async throws -> DownloadStreamInfo {
    switch try await classify(ResolvedStream(url: url, headers: headers, subtitleURL: nil, source: nil)) {
    case .file(let size, _):
      return DownloadStreamInfo(size: size, master: nil)
    case .hls(let text, let url):
      return DownloadStreamInfo(size: nil, master: DownloadHLS.isMaster(text) ? DownloadHLS.parseMaster(text, base: url) : nil)
    }
  }

  /// What the URL serves, read from the first bytes only (a direct file is never loaded in memory).
  private func classify(_ stream: ResolvedStream) async throws -> StreamKind {
    let url = stream.url
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      throw DownloadFailure("This kind of source (\(url.scheme ?? "unknown")) can't be downloaded.", final: true)
    }
    if DownloadHLS.looksLikeDASH(url) {
      throw DownloadFailure("DASH streams (.mpd) can't be downloaded yet. Try another server or source.", final: true)
    }
    if DownloadHLS.looksLikeHLS(url) {
      return try await playlist(url, headers: stream.headers)
    }
    var request = URLRequest(url: url, timeoutInterval: 30)
    for (key, value) in stream.headers { request.setValue(value, forHTTPHeaderField: key) }
    request.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
    let (bytes, response) = try await URLSession.shared.bytes(for: request)
    defer { bytes.task.cancel() }
    let http = response as? HTTPURLResponse
    let status = http?.statusCode ?? 200
    AppLog.info(.downloads, "Link checked: HTTP \(status), \(response.mimeType ?? "unknown type"), \(http?.value(forHTTPHeaderField: "Content-Range") ?? "no part support"), \((response.url ?? url).absoluteString)")
    if !(200..<300).contains(status) { throw DownloadFailure(DownloadNaming.httpMessage(status)) }
    let mime = (response.mimeType ?? "").lowercased()
    if mime.contains("html") { throw DownloadFailure("The source returned a web page instead of a video (expired or protected link).") }
    if DownloadHLS.looksLikeDASH(response.url ?? url, mimeType: mime) {
      throw DownloadFailure("DASH streams (.mpd) can't be downloaded yet. Try another server or source.", final: true)
    }
    var head = Data()
    for try await byte in bytes {
      head.append(byte)
      if head.count >= 16 { break }
    }
    if mime.contains("mpegurl") || DownloadHLS.isPlaylist(String(decoding: head, as: UTF8.self)) {
      return try await playlist(response.url ?? url, headers: stream.headers)
    }
    // AVPlayer can't play Matroska / WebM: refused before downloading the whole file (another server may be MP4).
    if Self.isMatroska(url: response.url ?? url, mimeType: mime, head: head) {
      throw DownloadFailure("This server sends an MKV / WebM video, a format iPhone and iPad can't play. Pick another server or source.", final: true)
    }
    let size = status == 206 ? DownloadParts.total(contentRange: http?.value(forHTTPHeaderField: "Content-Range")) : nil
    return .file(size: size, fileExtension: DownloadNaming.videoExtension(url: response.url ?? url, mimeType: response.mimeType))
  }

  /// Matroska / WebM file: the EBML header (1A 45 DF A3) both formats start with, the MIME type, or the
  /// extension when neither the type nor the first bytes say otherwise (no "ftyp" box of an MP4).
  private static func isMatroska(url: URL, mimeType: String, head: Data) -> Bool {
    if head.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return true }
    if mimeType.contains("matroska") || mimeType.contains("webm") { return true }
    let generic = mimeType.isEmpty || mimeType.contains("octet-stream")
    let isMP4 = head.count >= 8 && head.subdata(in: (head.startIndex + 4)..<(head.startIndex + 8)) == Data("ftyp".utf8)
    return generic && !isMP4 && ["mkv", "mk3d", "webm"].contains(url.pathExtension.lowercased())
  }

  private func playlist(_ url: URL, headers: [String: String]) async throws -> StreamKind {
    let (data, response) = try await HTTP.data(url, headers: headers, timeout: 30)
    let text = String(decoding: data, as: UTF8.self)
    guard DownloadHLS.isPlaylist(text) else {
      if DownloadHLS.looksLikeDASH(response.url ?? url, mimeType: response.mimeType) {
        throw DownloadFailure("DASH streams (.mpd) can't be downloaded yet. Try another server or source.", final: true)
      }
      throw DownloadFailure("The source did not return a playable HLS playlist (expired or protected link).")
    }
    return .hls(text: text, url: response.url ?? url)
  }

  /// `isCurrent` is checked after every await: a download paused or cancelled meanwhile starts no task.
  private func startTransfer(_ id: String, stream: ResolvedStream, isCurrent: () -> Bool) async throws {
    let kind = try await classify(stream)
    guard isCurrent() else { throw DownloadSuperseded() }
    switch kind {
    case .file(let size, let fileExtension):
      // Resume data (paused by an older version, or a server without Range) belongs to the single task.
      if let size, size > DownloadParts.defaultPartSize, let item = self.item(id), !item.preferWholeFile, !item.hasResumeData {
        try startParts(id, stream: stream, size: size, fileExtension: fileExtension)
      } else {
        startFile(id, stream: stream)
      }
    case .hls(let text, let url):
      // Parts of a direct file from another server.
      if parts(id) != nil { DownloadParts.removeParts(in: DownloadStorage.folder(id)) }
      try await startHLS(id, stream: stream, text: text, url: url, isCurrent: isCurrent)
    }
  }

  /// Parts of a direct file saved in parts, nil for any other download.
  private func parts(_ id: String) -> DownloadParts? {
    guard let item = self.item(id), item.kind == .file, let total = item.partedSize, let partSize = item.partSize, partSize > 0,
          let file = item.mediaFile else { return nil }
    return DownloadParts(folder: DownloadStorage.folder(id), total: total, partSize: partSize, videoFile: file)
  }

  /// Downloads the missing parts of a direct file (see DownloadParts) with the segment tasks.
  private func startParts(_ id: String, stream: ResolvedStream, size: Int64, fileExtension: String) throws {
    guard let session = fileSession else { return }
    let folder = try DownloadStorage.ensureFolder(id)
    if parts(id)?.total != size {
      // First start, or the fresh link serves another file: the saved parts don't match.
      DownloadParts.removeParts(in: folder)
      update(id) {
        $0.kind = .file
        $0.mediaFile = "video.\(fileExtension)"
        $0.partedSize = size
        $0.partSize = DownloadParts.defaultPartSize
      }
    }
    guard let missing = parts(id)?.missing() else { return }
    partWritten.removeValue(forKey: id)
    partSaved.removeValue(forKey: id)
    refreshPartProgress(id)
    save()
    AppLog.info(.downloads, "\(id): \(DownloadNaming.bytes(size)) file in parts, \(missing.count) to download")
    if missing.isEmpty {
      finishFiles(id)
      return
    }
    segmentHeaders[id] = stream.headers
    segmentURLs[id] = Dictionary(uniqueKeysWithValues: missing.map { ($0.file, (url: stream.url, range: Optional($0.range))) })
    segmentPending[id] = missing.map { HLSResource(kind: .segment, url: stream.url, file: $0.file, range: $0.range) }
    startPendingSegments(id, session: session, all: UIApplication.shared.applicationState == .background)
  }

  private func startFile(_ id: String, stream: ResolvedStream) {
    guard let session = fileSession else { return }
    AppLog.info(.downloads, "\(id): whole file in one request (no part support, or resuming)")
    if parts(id) != nil {
      DownloadParts.removeParts(in: DownloadStorage.folder(id))
      update(id) {
        $0.partedSize = nil
        $0.partSize = nil
        $0.mediaFile = nil
      }
    }
    var task: URLSessionDownloadTask?
    let resumeURL = DownloadStorage.folder(id).appendingPathComponent("resume.data")
    if item(id)?.hasResumeData == true, let data = try? Data(contentsOf: resumeURL) {
      task = session.downloadTask(withResumeData: data)
      AppLog.info(.downloads, "\(id): goes on where it stopped")
    }
    try? FileManager.default.removeItem(at: resumeURL)
    if task == nil {
      var request = URLRequest(url: stream.url)
      applyNetworkRule(to: &request, id: id)
      for (key, value) in stream.headers { request.setValue(value, forHTTPHeaderField: key) }
      task = session.downloadTask(with: request)
    }
    guard let task else { return }
    if task.originalRequest?.allowsExpensiveNetworkAccess == false { restricted.insert(id) } else { restricted.remove(id) }
    task.taskDescription = DownloadTaskTag(id: id, file: DownloadTaskTag.videoFile).description
    fileTasks[id] = task
    update(id) {
      $0.kind = .file
      $0.hasResumeData = false
    }
    task.resume()
  }

  private func startHLS(_ id: String, stream: ResolvedStream, text: String, url: URL, isCurrent: () -> Bool) async throws {
    let options = item(id)?.options
    let quality = options?.quality ?? AppSettings.shared.values.downloadQuality
    let rememberedAudio = options?.audio ?? PlayerPreferences.lastAudio(for: item(id)?.media.id ?? "")
    var mediaText = text
    var mediaURL = url
    var master: HLSMaster?
    var variant: HLSVariant?
    var audio: HLSRendition?
    if DownloadHLS.isMaster(text) {
      let parsed = DownloadHLS.parseMaster(text, base: url)
      guard let chosen = DownloadHLS.pickVariant(parsed.variants, quality: quality) else {
        throw DownloadFailure("The HLS playlist lists no playable quality.", final: true)
      }
      master = parsed
      variant = chosen
      audio = DownloadHLS.pickAudio(
        parsed,
        for: chosen,
        remembered: rememberedAudio,
        preferred: AppSettings.shared.values.audioLanguage
      )
      if let wanted = options?.audio {
        let tracks = DownloadHLS.audioTracks(parsed, for: chosen)
        if let index = DownloadHLS.preferredAudio(tracks, remembered: wanted, preferred: ""), tracks[index].uri == nil {
          // The chosen track is the sound inside the video itself: no separate playlist.
          audio = nil
        }
      }
      guard case .hls(let variantText, let variantURL) = try await playlist(chosen.uri, headers: stream.headers) else { return }
      if DownloadHLS.isMaster(variantText) { throw DownloadFailure("Nested HLS master playlists are not supported.", final: true) }
      mediaText = variantText
      mediaURL = variantURL
    }
    let videoPlan = DownloadHLS.planMedia(mediaText, base: mediaURL, prefix: "v")
    var audioPlan: HLSPlan?
    if let audioURL = audio?.uri, case .hls(let audioText, let finalAudioURL) = try await playlist(audioURL, headers: stream.headers) {
      audioPlan = DownloadHLS.planMedia(audioText, base: finalAudioURL, prefix: "a")
    }
    if let drm = videoPlan.drm ?? audioPlan?.drm { throw DownloadFailure(drm, final: true) }
    guard videoPlan.segmentCount > 0 else { throw DownloadFailure("The HLS playlist has no segments.", final: true) }
    // The playlists were fetched: paused or cancelled meanwhile, no task starts.
    guard isCurrent() else { throw DownloadSuperseded() }
    let height: Int? = (variant?.height ?? 0) > 0 ? variant?.height : nil
    update(id) { $0.quality = height }
    AppLog.info(.downloads, "\(id): HLS, \(master?.variants.count ?? 1) quality(ies), picked \(height.map { "\($0)p" } ?? "the only one") for \"\(quality)\", \(videoPlan.segmentCount) segments, \(Int(videoPlan.duration.isFinite ? videoPlan.duration : 0)) s\(audioPlan == nil ? "" : ", separate audio")\(videoPlan.hasAESKey ? ", encrypted" : "")")

    if let master, let variant {
      await saveHLSSubtitles(id, tracks: DownloadHLS.subtitleTracks(master, for: variant), headers: stream.headers)
      guard isCurrent() else { throw DownloadSuperseded() }
    }

    let needsFiles = videoPlan.hasAESKey || audioPlan?.hasAESKey == true || item(id)?.preferFiles == true
    if !needsFiles {
      let asset = Self.downloadAsset(master != nil ? url : mediaURL, headers: stream.headers, allowsMobile: allowsMobile)
      var selection: AVMediaSelection?
      if let parsedMaster = master, let chosenVariant = variant, DownloadHLS.hasAudioChoice(parsedMaster, for: chosenVariant) {
        selection = await Self.audioSelection(asset, remembered: rememberedAudio)
        guard isCurrent() else { throw DownloadSuperseded() }
      }
      try startAsset(id, asset: asset, audioSelection: selection, variant: variant, duration: videoPlan.duration)
      return
    }
    try startSegments(id, video: videoPlan, audio: audioPlan, master: master, variant: variant, rendition: audio, headers: stream.headers)
  }

  /// HLS asset with the stream headers (and their User-Agent).
  private static func downloadAsset(_ playlistURL: URL, headers: [String: String], allowsMobile: Bool) -> AVURLAsset {
    var assetOptions: [String: Any] = [:]
    if !allowsMobile {
      assetOptions[AVURLAssetAllowsCellularAccessKey] = false
      assetOptions[AVURLAssetAllowsExpensiveNetworkAccessKey] = false
    }
    if !headers.isEmpty {
      assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = headers
      if let agent = headers.first(where: { $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame })?.value {
        assetOptions[AVURLAssetHTTPUserAgentKey] = agent
      }
    }
    return AVURLAsset(url: playlistURL, options: assetOptions)
  }

  /// AVAssetDownloadTask saves one audio rendition, the default one (picked by the system from the device
  /// language) unless told otherwise: this asks for the one the player would pick (the track remembered for the
  /// show, then the preferred audio language, then Japanese), so the offline episode has the audio the user wants.
  /// nil keeps the default: one rendition, nothing matches, or the playlist could not be read within 15 s.
  private static func audioSelection(_ asset: AVURLAsset, remembered: PlayerAudioMemory?) async -> AVMediaSelection? {
    let preferred = AppSettings.shared.values.audioLanguage
    // The group is first read with a time limit (cancelling the load ends it), then again from the loaded asset.
    let loading = Task { (try? await asset.loadMediaSelectionGroup(for: .audible)) != nil }
    let limit = Task {
      try? await Task.sleep(nanoseconds: 15_000_000_000)
      loading.cancel()
    }
    let loaded = await loading.value
    limit.cancel()
    guard loaded, let group = try? await asset.loadMediaSelectionGroup(for: .audible), group.options.count > 1,
          let base = try? await asset.load(.preferredMediaSelection) else { return nil }
    // Same names and tags as the player's audio menu (PlayerController.loadMediaSelection).
    let tracks = group.options.enumerated().map { index, option in
      PlayerTrackOption(
        id: index,
        name: option.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
        languageTag: option.extendedLanguageTag ?? option.locale?.identifier
      )
    }
    guard let index = PlayerLanguage.preferredAudioTrack(tracks, remembered: remembered, preferred: preferred),
          group.options.indices.contains(index),
          let selection = base.mutableCopy() as? AVMutableMediaSelection else { return nil }
    selection.select(group.options[index], in: group)
    return selection
  }

  private func startAsset(_ id: String, asset: AVURLAsset, audioSelection: AVMediaSelection?, variant: HLSVariant?, duration: Double) throws {
    guard let session = assetSession, let item = self.item(id) else { return }
    AppLog.info(.downloads, "\(id): HLS stream")
    // A previous task of this download (suspended, then queued again) is replaced: cancelled first, its partial
    // package is deleted when the cancel completes.
    if let previous = assetTasks.removeValue(forKey: id) {
      ownAssetCancels.insert(previous.taskIdentifier)
      previous.cancel()
    }
    var options: [String: Any] = [:]
    if let bandwidth = variant?.bandwidth, bandwidth > 0 {
      options[AVAssetDownloadTaskMinimumRequiredMediaBitrateKey] = bandwidth
    }
    if let audioSelection {
      options[AVAssetDownloadTaskMediaSelectionKey] = audioSelection
    }
    let title = "\(AniListService.shared.title(item.media)) - \(item.displayEpisode)"
    let artwork = item.coverFile.flatMap { try? Data(contentsOf: DownloadStorage.folder(id).appendingPathComponent($0)) }
    guard let task = session.makeAssetDownloadTask(asset: asset, assetTitle: title, assetArtworkData: artwork, options: options) else {
      throw DownloadFailure("iOS refused to download this HLS stream.")
    }
    task.taskDescription = id
    assetTasks[id] = task
    noteNetworkRule(id)
    // AVFoundation reports a fraction only: the size is estimated from the variant bitrate and the duration, so
    // the Downloads screen and Storage Used show bytes while it runs (replaced by the real size at the end).
    let bandwidth = Double(variant?.bandwidth ?? 0)
    let estimate = bandwidth > 0 && duration.isFinite && duration > 0 ? bandwidth / 8 * duration : 0
    update(id) {
      $0.kind = .hlsAsset
      $0.bytes = 0
      $0.progress = 0
      $0.totalBytes = estimate.isFinite && estimate < Double(Int64.max) ? Int64(estimate) : 0
    }
    task.resume()
  }

  private func startSegments(_ id: String, video: HLSPlan, audio: HLSPlan?, master: HLSMaster?, variant: HLSVariant?, rendition: HLSRendition?, headers: [String: String]) throws {
    guard let session = fileSession else { return }
    let folder = try DownloadStorage.ensureFolder(id)
    let resources = video.resources + (audio?.resources ?? [])
    let seconds = video.duration.isFinite ? Int(min(max(video.duration, 0), 1_000_000_000)) : 0
    let signature = "\(video.segmentCount):\(audio?.segmentCount ?? 0):\(seconds)"
    if let item = self.item(id), item.kind == .hlsFiles, let previous = item.hlsSignature, previous != signature {
      // The fresh link lists other segments (another encode / server): the saved ones don't match.
      let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
      for name in names where name.hasPrefix("v-") || name.hasPrefix("a-") {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
      }
    }
    if let audio, let rendition {
      try video.playlist.write(to: folder.appendingPathComponent("video.m3u8"), atomically: true, encoding: .utf8)
      try audio.playlist.write(to: folder.appendingPathComponent("audio.m3u8"), atomically: true, encoding: .utf8)
      try DownloadHLS.localMaster(variant: variant, audio: rendition, independentSegments: master?.independentSegments ?? false)
        .write(to: folder.appendingPathComponent("index.m3u8"), atomically: true, encoding: .utf8)
    } else {
      try video.playlist.write(to: folder.appendingPathComponent("index.m3u8"), atomically: true, encoding: .utf8)
    }
    var done = 0
    var bytes: Int64 = 0
    var remaining: [HLSResource] = []
    for resource in resources {
      let path = folder.appendingPathComponent(resource.file)
      if FileManager.default.fileExists(atPath: path.path) {
        done += 1
        bytes += DownloadStorage.size(of: path)
      } else {
        remaining.append(resource)
      }
    }
    segmentHeaders[id] = headers
    var urls: [String: (url: URL, range: ClosedRange<Int64>?)] = [:]
    for resource in resources { urls[resource.file] = (resource.url, resource.range) }
    segmentURLs[id] = urls
    update(id) {
      $0.kind = .hlsFiles
      $0.hlsSignature = signature
      $0.mediaFile = "index.m3u8"
      $0.segmentsTotal = resources.count
      $0.segmentsDone = done
      $0.bytes = bytes
      $0.progress = resources.isEmpty ? 0 : min(Double(done) / Double(resources.count), 0.999)
      $0.totalBytes = done > 0 ? Int64(Double(bytes) / Double(done) * Double(resources.count)) : 0
    }
    AppLog.info(.downloads, "\(id): HLS segments, \(remaining.count) of \(resources.count) to download")
    if remaining.isEmpty {
      finishFiles(id)
      return
    }
    segmentPending[id] = remaining
    startPendingSegments(id, session: session, all: UIApplication.shared.applicationState == .background)
  }

  /// Starts waiting segments of a download: up to `segmentWindow` running tasks, or all of them (`all`, app in
  /// the background).
  private func startPendingSegments(_ id: String, session: URLSession, all: Bool) {
    guard var pending = segmentPending[id], !pending.isEmpty else { return }
    let headers = segmentHeaders[id] ?? [:]
    let running = segmentTasks[id]?.count ?? 0
    let window = parts(id) != nil ? Self.partWindow : Self.segmentWindow
    let count = all && !needsAppOpen ? pending.count : min(max(window - running, 0), pending.count)
    guard count > 0 else { return }
    for resource in pending.prefix(count) {
      let task = segmentTask(session, id: id, file: resource.file, url: resource.url, range: resource.range, headers: headers)
      segmentTasks[id, default: [:]][task.taskIdentifier] = task
      task.resume()
    }
    pending.removeFirst(count)
    segmentPending[id] = pending.isEmpty ? nil : pending
  }

  /// The app goes to the background: every waiting segment starts (the session goes on while it is suspended).
  private func startAllPendingSegments() {
    guard let session = fileSession else { return }
    for id in Array(segmentPending.keys) {
      startPendingSegments(id, session: session, all: true)
    }
  }

  private func segmentTask(_ session: URLSession, id: String, file: String, url: URL, range: ClosedRange<Int64>?, headers: [String: String]) -> URLSessionDownloadTask {
    var request = URLRequest(url: url)
    applyNetworkRule(to: &request, id: id)
    for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
    if let range { request.setValue("bytes=\(range.lowerBound)-\(range.upperBound)", forHTTPHeaderField: "Range") }
    let task = session.downloadTask(with: request)
    task.taskDescription = DownloadTaskTag(id: id, file: file, range: range).description
    return task
  }

  // MARK: - Session events

  /// One line every 10 %.
  private func logProgress(_ item: DownloadItem) {
    guard item.progress.isFinite else { return }
    let tenth = Int(item.progress * 10)
    let last = loggedTenths[item.id] ?? 0
    guard tenth != last else { return }
    loggedTenths[item.id] = tenth
    if tenth > last { AppLog.debug(.downloads, "\(item.id): \(tenth * 10) %, \(DownloadNaming.bytes(item.bytes)) of \(DownloadNaming.bytes(item.totalBytes))") }
  }

  func fileProgress(id: String, written: Int64, expected: Int64) {
    guard let item = self.item(id), item.status == .downloading else { return }
    if let index = items.firstIndex(where: { $0.id == id }) {
      items[index].bytes = written
      items[index].totalBytes = max(expected, 0)
      items[index].progress = expected > 0 ? min(Double(written) / Double(expected), 0.999) : 0
      logProgress(items[index])
    }
  }

  func partProgress(id: String, taskIdentifier: Int, written: Int64) {
    // Not a late answer of a finished or cancelled part.
    guard item(id)?.status == .downloading, segmentTasks[id]?[taskIdentifier] != nil else { return }
    partWritten[id, default: [:]][taskIdentifier] = written
    refreshPartProgress(id)
  }

  /// Bytes and progress of a file saved in parts: the saved parts plus the running ones.
  private func refreshPartProgress(_ id: String) {
    guard let parts = parts(id), let index = items.firstIndex(where: { $0.id == id }) else { return }
    let saved = partSaved[id] ?? (parts.total - parts.missing().reduce(0) { $0 + $1.size })
    partSaved[id] = saved
    let bytes = min(saved + (partWritten[id]?.values.reduce(0, +) ?? 0), parts.total)
    items[index].bytes = bytes
    items[index].totalBytes = parts.total
    items[index].progress = min(Double(bytes) / Double(parts.total), 0.999)
    logProgress(items[index])
  }

  func fileTaskCompleted(_ result: DownloadTaskResult) {
    let id = result.tag.id
    // Cancelled by this app (pause keeps its resume data itself, remove, replaced task): nothing to report.
    if ownFileCancels.remove(result.taskIdentifier) != nil { return }
    guard let item = self.item(id), item.status != .completed else { return }
    if result.tag.file == DownloadTaskTag.videoFile {
      // Only the task the download runs now changes it (not a late answer of a replaced one). Without a known
      // task (relaunch: the answer can come before the tasks are reattached) the download must be running.
      if let current = fileTasks[id] {
        guard current.taskIdentifier == result.taskIdentifier else { return }
        fileTasks.removeValue(forKey: id)
      } else if item.status != .downloading && result.savedFile == nil {
        // A new run already prepares: only its resume data is worth keeping.
        if let data = result.resumeData { storeResumeData(id, data) }
        return
      }
      if let file = result.savedFile, result.error == nil {
        update(id) {
          $0.mediaFile = file
          $0.kind = .file
        }
        complete(id)
        return
      }
      if let data = result.resumeData, let folder = DownloadStorage.existingFolder(id) {
        try? data.write(to: folder.appendingPathComponent("resume.data"), options: .atomic)
        update(id) { $0.hasResumeData = true }
      } else if !result.cancelled && item.hasResumeData {
        // Resume data from an expired link: start over with a fresh one.
        update(id) { $0.hasResumeData = false }
      }
      if result.cancelled {
        // Cancelled by the system (app force quit...): queued again, it continues from its resume data.
        AppLog.warning(.downloads, "\(id): stopped by iOS, queued again")
        update(id) { $0.status = .queued }
        pump()
        return
      }
      let status = result.status ?? 0
      if !(200..<300).contains(status) && status > 0 {
        failed(id, DownloadFailure(DownloadNaming.httpMessage(status)))
      } else {
        failed(id, result.error ?? DownloadFailure("The download stopped unexpectedly."))
      }
      return
    }
    // HLS segment / key / init segment.
    let known = segmentTasks[id]?.removeValue(forKey: result.taskIdentifier) != nil
    partWritten[id]?.removeValue(forKey: result.taskIdentifier)
    // A late answer of an older run while a new run prepares: the new run lists the segments again.
    if !known && preparing[id] != nil { return }
    if result.cancelled {
      // Cancelled by the system (app force quit...): the segment is fetched again with a fresh link once the
      // other tasks are done (below).
      finishSegmentsIfDone(id)
      return
    }
    let failureKey = "\(id)|\(result.tag.file)"
    if let file = result.savedFile, result.error == nil {
      let path = DownloadStorage.folder(id).appendingPathComponent(file)
      if file.hasSuffix(".key"), DownloadStorage.size(of: path) != 16 {
        cancelSegments(id)
        failed(id, DownloadFailure("The stream key could not be downloaded (protected source).", final: true))
        return
      }
      segmentFailures.removeValue(forKey: failureKey)
      let size = DownloadStorage.size(of: path)
      if parts(id) != nil {
        partSaved.removeValue(forKey: id)
        refreshPartProgress(id)
        // The link works: a later failure gets all its retries again (each one continues from the saved parts).
        update(id) { $0.attempts = 0 }
      } else if let index = items.firstIndex(where: { $0.id == id }) {
        let done = (items[index].segmentsDone ?? 0) + 1
        let total = max(items[index].segmentsTotal ?? 1, 1)
        items[index].segmentsDone = done
        items[index].bytes += size
        items[index].progress = min(Double(done) / Double(total), 0.999)
        items[index].totalBytes = Int64(Double(items[index].bytes) / Double(done) * Double(total))
        logProgress(items[index])
        save()
      }
      // The next waiting segments take the place of this one.
      if let session = fileSession {
        startPendingSegments(id, session: session, all: UIApplication.shared.applicationState == .background)
      }
    } else {
      let isPart = DownloadParts.isPart(result.tag.file)
      if isPart, result.error is DownloadRangeIgnored {
        // Range worked on the first bytes but not here: the whole file with one task.
        AppLog.info(.downloads, "\(id): the server ignores the parts, whole file in one request")
        cancelSegments(id)
        update(id) { $0.preferWholeFile = true }
        failed(id, DownloadRangeIgnored())
        return
      }
      if result.error is DownloadFileUnreadable || waitsForApp || waitsForWiFi {
        // The same would happen to every other segment.
        cancelSegments(id)
        failed(id, result.error ?? DownloadFailure("The download stopped in the background."))
        return
      }
      if isPart, [429, 503, 509].contains(result.status ?? 0), !(segmentTasks[id]?.isEmpty ?? true),
         let entry = segmentURLs[id]?[result.tag.file] {
        // The host limits the connections: this part waits until a running one is done.
        AppLog.info(.downloads, "\(id): \(result.tag.file) waits, the server limits the connections (HTTP \(result.status ?? 0))")
        segmentPending[id, default: []].append(HLSResource(kind: .segment, url: entry.url, file: result.tag.file, range: entry.range))
        return
      }
      let failures = (segmentFailures[failureKey] ?? 0) + 1
      AppLog.warning(.downloads, "\(id): \(result.tag.file) failed (\(failures)), HTTP \(result.status ?? 0)\(result.error.map { ", " + AppLog.describe($0) } ?? "")")
      segmentFailures[failureKey] = failures
      let status = result.status ?? 0
      let expired = [401, 403, 404, 410].contains(status)
      if !expired, failures <= Self.segmentRetries, let session = fileSession, let entry = segmentURLs[id]?[result.tag.file] {
        let task = segmentTask(session, id: id, file: result.tag.file, url: entry.url, range: entry.range, headers: segmentHeaders[id] ?? [:])
        segmentTasks[id, default: [:]][task.taskIdentifier] = task
        task.resume()
        return
      }
      segmentFailures.removeValue(forKey: failureKey)
      cancelSegments(id)
      // The server cuts its parts its own way: the whole file with one task.
      if result.error is DownloadPartMismatch { update(id) { $0.preferWholeFile = true } }
      failed(id, status >= 400 ? DownloadFailure(DownloadNaming.httpMessage(status)) : (result.error ?? DownloadFailure("A segment could not be downloaded.")))
      return
    }
    finishSegmentsIfDone(id)
  }

  /// No segment task left and none waiting: done, or tasks lost (relaunch, system cancel) → a fresh link.
  private func finishSegmentsIfDone(_ id: String) {
    let running = !(segmentTasks[id]?.isEmpty ?? true) || !(segmentPending[id]?.isEmpty ?? true)
    guard !running, item(id)?.status == .downloading else { return }
    if isComplete(id) {
      finishFiles(id)
    } else {
      AppLog.warning(.downloads, "\(id): transfers over but files are missing, queued again")
      update(id) { $0.status = .queued }
      pump()
    }
  }

  func assetProgress(id: String, progress: Double) {
    guard let index = items.firstIndex(where: { $0.id == id }), items[index].status == .downloading else { return }
    let fraction = min(progress, 0.999)
    items[index].progress = fraction
    // Estimated bytes (startAsset), for the row and Storage Used.
    if items[index].totalBytes > 0 {
      items[index].bytes = Int64(Double(items[index].totalBytes) * fraction)
    }
    logProgress(items[index])
  }

  func assetCompleted(id: String, taskIdentifier: Int, relativePath: String?, error: Error?, cancelled: Bool) {
    let own = ownAssetCancels.remove(taskIdentifier) != nil
    // Only the task the download runs now may change it. Without a known task (relaunch: the answer can come
    // before the tasks are reattached) the answer is taken as the current one.
    var isCurrent = true
    if let current = assetTasks[id] {
      isCurrent = current.taskIdentifier == taskIdentifier
      if isCurrent { assetTasks.removeValue(forKey: id) }
    }
    let live = self.item(id).map { $0.status != .completed } ?? false
    guard live, isCurrent, !own, !cancelled else {
      // Cancelled, replaced or removed download: its package is partial and nothing references it.
      if let relativePath, relativePath != self.item(id)?.assetPath {
        try? FileManager.default.removeItem(at: DownloadStorage.homeURL(relativePath))
      }
      // Cancelled by the system (app force quit...): starts again with a fresh link.
      if cancelled, !own, isCurrent, self.item(id)?.status.isRunning == true {
        update(id) { $0.status = .queued }
        pump()
      }
      return
    }
    if let relativePath, error == nil {
      let url = DownloadStorage.homeURL(relativePath)
      DownloadStorage.excludeFromBackup(url)
      update(id) {
        $0.assetPath = relativePath
        $0.kind = .hlsAsset
      }
      complete(id)
      return
    }
    if let relativePath {
      try? FileManager.default.removeItem(at: DownloadStorage.homeURL(relativePath))
    }
    // AVFoundation could not save it (headers, unusual playlist...): the next attempt goes segment by segment.
    AppLog.info(.downloads, "\(id): iOS could not save the HLS stream, the next attempt goes segment by segment")
    update(id) { $0.preferFiles = true }
    failed(id, error ?? DownloadFailure("The HLS download stopped unexpectedly."))
  }

  // MARK: - Completion

  private func isComplete(_ id: String) -> Bool {
    if let parts = parts(id) { return parts.missing().isEmpty }
    // The saved playlists name every file of the episode. After a relaunch `segmentURLs` only knows the transfers iOS still
    // had: without this, an episode with missing parts was marked as completed.
    if let needed = playlistFiles(id) {
      return needed.allSatisfy { DownloadStorage.fileURL(id: id, file: $0) != nil }
    }
    guard let urls = segmentURLs[id], !urls.isEmpty else {
      return item(id)?.segmentsDone != nil && item(id)?.segmentsDone == item(id)?.segmentsTotal
    }
    return urls.keys.allSatisfy { DownloadStorage.fileURL(id: id, file: $0) != nil }
  }

  /// Files named by index.m3u8 and the playlists it points to, nil when there is none.
  private func playlistFiles(_ id: String) -> [String]? {
    func read(_ file: String) -> [String]? {
      guard let url = DownloadStorage.fileURL(id: id, file: file), let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
      return DownloadHLS.localFiles(in: text)
    }
    guard let index = read("index.m3u8"), !index.isEmpty else { return nil }
    return index + index.filter { $0.hasSuffix(".m3u8") }.flatMap { read($0) ?? [] }
  }

  private func finishFiles(_ id: String) {
    segmentTasks.removeValue(forKey: id)
    segmentPending.removeValue(forKey: id)
    segmentURLs.removeValue(forKey: id)
    segmentHeaders.removeValue(forKey: id)
    if let parts = parts(id) {
      joinParts(id, parts)
      return
    }
    update(id) { $0.mediaFile = "index.m3u8" }
    complete(id)
  }

  /// Every part is saved: joined off the main thread, then the download is complete. Interrupted (app closed), it
  /// goes on at the next launch (reconnectedSession).
  private func joinParts(_ id: String, _ parts: DownloadParts) {
    guard joinTasks[id] == nil else { return }
    partWritten.removeValue(forKey: id)
    partSaved.removeValue(forKey: id)
    update(id) { $0.status = .downloading }
    AppLog.info(.downloads, "\(id): every part is saved, joining them")
    let task = Task.detached(priority: .userInitiated) { try parts.join() }
    joinTasks[id] = task
    let background = DownloadBackgroundTask()
    background.begin("Tsumi download \(id)")
    Task { @MainActor in
      defer { background.end() }
      let result = await task.result
      // Paused or removed meanwhile (cancelSegments).
      guard self.joinTasks[id] == task else { return }
      self.joinTasks.removeValue(forKey: id)
      switch result {
      case .success: self.complete(id)
      case .failure(let error): self.failed(id, error)
      }
    }
  }

  private func complete(_ id: String) {
    // A run still preparing (relaunch race) must not start another transfer.
    loggedTenths.removeValue(forKey: id)
    preparing.removeValue(forKey: id)
    var size = DownloadStorage.size(of: DownloadStorage.folder(id))
    if let path = item(id)?.assetPath { size += DownloadStorage.size(of: DownloadStorage.homeURL(path)) }
    update(id) {
      $0.status = .completed
      $0.completedAt = Date()
      $0.progress = 1
      $0.error = nil
      $0.sizeOnDisk = size
      $0.bytes = size
      $0.totalBytes = size
      $0.seed = nil
    }
    AppLog.info(.downloads, "\(id): complete, \(DownloadNaming.bytes(size))")
    writeMetadata(id)
    save(now: true)
    pump()
  }

  /// Cover (for the Downloads screen offline) and subtitles, saved with the stream headers.
  private func saveExtras(_ id: String, stream: ResolvedStream) async {
    guard let item = self.item(id), let folder = try? DownloadStorage.ensureFolder(id) else { return }
    if item.coverFile == nil, let cover = item.media.images.coverLarge ?? item.media.images.cover,
       let (data, _) = try? await HTTP.data(cover, timeout: 20), !data.isEmpty {
      try? data.write(to: folder.appendingPathComponent("cover.jpg"), options: .atomic)
      update(id) { $0.coverFile = "cover.jpg" }
    }
    let old = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in old where name.hasPrefix("subtitle") { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
    var wanted = stream.subtitles
    if let main = stream.subtitleURL {
      let known = wanted.first { $0.url == main }
      wanted.removeAll { $0.url == main }
      wanted.insert(known ?? ExtensionSubtitle(url: main, label: "", language: ""), at: 0)
    }
    var saved: [DownloadSubtitle] = []
    let limited = Array(wanted.prefix(DownloadSubtitles.limit))
    for start in stride(from: 0, to: limited.count, by: 6) {
      let batch = Array(limited[start..<min(start + 6, limited.count)])
      for (index, text) in await Self.fetchTexts(batch.map { (url: $0.url, range: nil) }, headers: stream.headers) {
        let subtitle = batch[index]
        // A web page instead of the file.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<") else { continue }
        let isMain = subtitle.url == stream.subtitleURL
        let number = start + index + 1
        let file = "subtitle\(isMain ? "" : "-\(number)")." + DownloadNaming.subtitleExtension(url: subtitle.url, text: text)
        guard (try? text.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)) != nil else { continue }
        saved.append(Self.subtitle(file: file, label: subtitle.label, language: subtitle.language, isMain: isMain, number: number))
      }
      guard self.item(id) != nil else { return }
    }
    if !wanted.isEmpty { AppLog.info(.downloads, "\(id): \(saved.count) of \(wanted.count) subtitle files saved") }
    update(id) {
      $0.subtitleFile = saved.first { $0.isMain }?.file
      $0.subtitles = saved
    }
  }

  private static func subtitle(file: String, label: String, language: String, isMain: Bool, number: Int) -> DownloadSubtitle {
    let code = [language, label].map { ProviderSubtitles.languageCode($0) }.first { !$0.isEmpty }
    let named = label.trimmingCharacters(in: .whitespacesAndNewlines)
    // "fre" says less than "French".
    let name = named.count > 3 ? named : code.map { OnlineSubtitlesService.languageName($0) } ?? (named.isEmpty ? "Subtitles\(isMain ? "" : " \(number)")" : named)
    return DownloadSubtitle(file: file, name: name, language: code, isMain: isMain)
  }

  /// Text files fetched together, in order; the ones that fail are left out.
  private static func fetchTexts(_ files: [(url: URL, range: ClosedRange<Int64>?)], headers: [String: String]) async -> [(index: Int, text: String)] {
    await withTaskGroup(of: (Int, String?).self) { group in
      for (index, file) in files.enumerated() {
        var requestHeaders = headers
        if let range = file.range { requestHeaders["Range"] = "bytes=\(range.lowerBound)-\(range.upperBound)" }
        let fields = requestHeaders
        group.addTask {
          do {
            let (data, _) = try await HTTP.data(file.url, headers: fields, timeout: 15)
            return (index, data.isEmpty ? nil : PlayerSubtitleParser.decode(data))
          } catch {
            AppLog.failure(.downloads, "Subtitle file \(file.url.lastPathComponent)", error, level: .warning)
            return (index, nil)
          }
        }
      }
      var texts: [(index: Int, text: String)] = []
      for await (index, text) in group {
        if let text { texts.append((index: index, text: text)) }
      }
      return texts.sorted { $0.index < $1.index }
    }
  }

  /// Subtitles listed by the HLS stream: each language is joined into one file. At most 90 seconds before the video,
  /// the preferred language first.
  private func saveHLSSubtitles(_ id: String, tracks: [HLSRendition], headers: [String: String]) async {
    guard !tracks.isEmpty, let folder = DownloadStorage.existingFolder(id) else { return }
    let limit = Date().addingTimeInterval(90)
    let wanted = OnlineSubtitlesService.preferredLanguage(AppSettings.shared.values.subtitleLanguage)
    let ordered = tracks.filter { ProviderSubtitles.languageCode($0.language) == wanted } + tracks.filter { ProviderSubtitles.languageCode($0.language) != wanted }
    var saved = (item(id)?.subtitles ?? []).filter { !$0.file.hasPrefix("subtitle-hls") }
    let before = saved.count
    for (number, track) in ordered.prefix(DownloadSubtitles.limit).enumerated() {
      guard Date() < limit, let url = track.uri else { break }
      guard case .hls(let text, let base)? = try? await playlist(url, headers: headers) else { continue }
      let plan = DownloadHLS.planMedia(text, base: base, prefix: "s")
      guard plan.drm == nil, !plan.hasAESKey, !plan.resources.contains(where: { $0.kind != .segment }) else {
        AppLog.info(.downloads, "\(id): subtitles \(track.name) are in a format that can't be saved")
        continue
      }
      var segments: [String] = []
      for start in stride(from: 0, to: plan.resources.count, by: 8) {
        guard Date() < limit else { break }
        let batch = plan.resources[start..<min(start + 8, plan.resources.count)].map { (url: $0.url, range: $0.range) }
        let texts = await Self.fetchTexts(batch, headers: headers)
        // Dead playlist.
        if texts.isEmpty { break }
        segments.append(contentsOf: texts.map(\.text))
      }
      guard segments.count * 10 >= plan.resources.count * 9, let merged = DownloadSubtitles.mergeVTT(segments) else {
        AppLog.warning(.downloads, "\(id): subtitles \(track.name) not saved (\(segments.count) of \(plan.resources.count) parts)")
        continue
      }
      let file = "subtitle-hls\(number + 1).vtt"
      guard item(id) != nil, (try? merged.write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)) != nil else { return }
      saved.append(Self.subtitle(file: file, label: track.name, language: track.language, isMain: false, number: number + 1))
    }
    AppLog.info(.downloads, "\(id): \(saved.count - before) of \(tracks.count) subtitle tracks of the stream saved")
    update(id) { $0.subtitles = saved }
  }

  // MARK: - Offline playback

  /// The download of an episode as a playback (local file, .movpkg or loopback URL), nil when not downloaded.
  func localPlayback(media: Media, episode: EpisodeRef) async -> ResolvedPlayback? {
    guard let item = self.item(media: media, episode: episode), item.status == .completed else { return nil }
    var url: URL?
    switch item.kind {
    case .file:
      url = item.mediaFile.flatMap { DownloadStorage.fileURL(id: item.id, file: $0) }
    case .hlsAsset:
      url = item.assetPath.map { DownloadStorage.homeURL($0) }
      // Deleted from the iPhone's storage settings: same as a missing file.
      if let package = url, !FileManager.default.fileExists(atPath: package.path) {
        AppLog.warning(.downloads, "\(item.id): its HLS package is gone from the device")
        url = nil
      }
    case .hlsFiles:
      if let port = await DownloadLocalServer.shared.ensureRunning() {
        url = DownloadLocalServer.url(port: port, id: item.id, file: item.mediaFile ?? "index.m3u8")
      }
    case .none:
      url = nil
    }
    guard let url else {
      AppLog.error(.downloads, "\(item.id): downloaded but its file is not found (\(item.kind.map { String(describing: $0) } ?? "no kind"), \(item.mediaFile ?? item.assetPath ?? "no file"))")
      return nil
    }
    AppLog.info(.downloads, "\(item.id): plays from the device")
    let files = item.subtitles ?? item.subtitleFile.map { [DownloadSubtitle(file: $0, name: "Subtitles", isMain: true)] } ?? []
    let subtitles = files.compactMap { entry in
      DownloadStorage.fileURL(id: item.id, file: entry.file).map { PlayerSubtitleFile(url: $0, name: entry.name, language: entry.language, isExtra: !entry.isMain) }
    }
    let key = item.source?.extensionKey ?? "downloads"
    let current = MediaStore.shared.media(media.id) ?? item.media
    return ResolvedPlayback(
      media: current,
      episode: item.episode,
      servers: [StreamServer(title: "Downloaded", url: url, headers: [:])],
      selectedIndex: 0,
      subtitleURL: nil,
      localSubtitles: subtitles,
      extensionKey: key,
      displayName: "\(ExtensionContext.shared.displayTitle(current)) - Episode \(item.episode.number)"
    )
  }

  /// playAnime hook: a downloaded episode plays from disk (also offline). False when it isn't downloaded.
  func playIfDownloaded(media: Media, episode: EpisodeRef) -> Bool {
    start()
    guard let item = self.item(media: media, episode: episode), item.status == .completed else { return false }
    play(item)
    return true
  }

  func play(_ item: DownloadItem) {
    Task { @MainActor in
      guard let playback = await DownloadCenter.shared.localPlayback(media: item.media, episode: item.episode) else {
        ServiceMessages.shared.post(.error, "Can't play the download", "The downloaded file is missing. Delete it and download the episode again.")
        return
      }
      let source = item.source.flatMap { source in
        source.href.map { PlaybackSource(extensionKey: source.extensionKey, href: $0, title: source.title) }
      }
      PlaybackRequestCoordinator.shared.deliver(playback, source: source)
    }
  }
}

/// What a server offers (DownloadCenter.inspect).
struct DownloadStreamInfo {
  /// Direct file whose size is known.
  var size: Int64?
  /// HLS stream with several qualities or audio tracks.
  var master: HLSMaster?

  var variants: [HLSVariant] { master?.variants ?? [] }
}

/// Fresh stream for a download (DefaultLoadingModal steps), from the remembered search result when there is one.
@MainActor
enum DownloadResolver {
  /// Extension of the download's source, else the default one, else the first one.
  static func loadedExtension(for item: DownloadItem) -> LoadedExtension? {
    let ordered = ExtensionManager.shared.extensionsInOrder()
    return ordered.first { $0.key == item.source?.extensionKey } ?? ordered.first
  }

  /// `exactSeason`, `requiresTitle`: for a download nobody asked for by hand (AutoDownload), rather nothing than another
  /// title or season.
  static func resolve(_ item: DownloadItem, exactSeason: Bool = false, requiresTitle: Bool = false) async throws -> DownloadCenter.ResolvedStream {
    await ExtensionManager.shared.awaitPendingLoads()
    let ext = loadedExtension(for: item)
    if item.options != nil, let source = item.source, ext?.key != source.extensionKey {
      throw DownloadFailure("\(source.extensionName ?? source.extensionKey), the extension you chose, is off or removed. Enable it, or choose another source.", final: true)
    }
    guard let ext else {
      throw DownloadFailure("No extension enabled to find this episode. Add or enable one in Settings > Extensions.", final: true)
    }
    let found: PlaybackSourceStream
    do {
      if let source = item.source, source.extensionKey == ext.key, let href = source.href {
        found = try await PlaybackResolver.resolveSourceStream(ext, href: href, episode: item.episode, title: source.title, strict: true, exact: exactSeason)
      } else {
        let title = ExtensionContext.shared.displayTitle(item.media)
        let results = try await PlaybackResolver.scoredResults(ext, title: title, media: item.media)
        // A backup extension must know the title itself: nobody checks the result.
        let isBackup = requiresTitle || item.failedExtensions?.isEmpty == false
        guard let best = isBackup ? PlaybackResolver.sameTitle(results, media: item.media) : results.first else {
          throw DownloadFailure("\(title) was not found on \(ext.displayName).", final: true)
        }
        found = try await PlaybackResolver.resolveSourceStream(ext, href: best.href, episode: item.episode, title: best.title, strict: true, exact: exactSeason)
      }
    } catch let error as PlaybackResolutionError {
      switch error {
      case .noEpisodes: throw DownloadFailure("Episode \(item.episode.number) was not found on \(ext.displayName).", final: true)
      case .noStreamURL: throw DownloadFailure("\(ext.displayName) returned no stream for this episode.")
      default: throw DownloadFailure(error.localizedDescription)
      }
    }
    let stream = found.stream
    let wanted = item.options?.serverTitle
    let onlyWanted = wanted != nil && item.options?.allowsOtherServers == false
    let index: Int
    if let wanted, let match = stream.similarIndex(wanted) {
      index = match
    } else if let wanted, onlyWanted {
      throw DownloadFailure("The server you chose (\(wanted)) is not available for this episode. Choose another source.", final: true)
    } else {
      index = stream.rememberedIndex(item.source?.serverTitle)
        ?? stream.rememberedIndex(StreamSessionMemory.preferredServerTitle)
        ?? 0
    }
    let chosen = min(max(index, 0), stream.servers.count - 1)
    let server = stream.servers[chosen]
    AppLog.info(.downloads, "\(item.id): link found on \(ext.key), server \(chosen + 1) of \(stream.servers.count) (\(server.title))")
    // The other servers, in the extension's order, for a dead first one (resolve.js orderServerIndexes).
    let alternatives = stream.servers.indices
      .filter { $0 != chosen && !onlyWanted }
      .map { DownloadCenter.ResolvedStream.Server(url: stream.servers[$0].url, headers: stream.servers[$0].headers, title: stream.servers[$0].title) }
    return DownloadCenter.ResolvedStream(
      url: server.url,
      headers: server.headers,
      subtitleURL: stream.subtitleURL,
      subtitles: stream.subtitles,
      source: DownloadSource(extensionKey: ext.key, extensionName: ext.displayName, href: found.source.href, title: found.source.title, serverTitle: server.title),
      alternatives: alternatives
    )
  }
}

/// UIApplication background task ended on expiration or when the work is done.
@MainActor
final class DownloadBackgroundTask {
  private var identifier: UIBackgroundTaskIdentifier = .invalid

  func begin(_ name: String) {
    identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
      self?.end()
    }
  }

  func end() {
    guard identifier != .invalid else { return }
    UIApplication.shared.endBackgroundTask(identifier)
    identifier = .invalid
  }
}

/// The download was paused or cancelled (or a newer run took over) while its transfer was starting: no task is
/// created and nothing is reported.
private struct DownloadSuperseded: Error {}

/// Index entry that can't be read is dropped instead of losing the whole list.
private struct DownloadLossyItem: Decodable {
  let value: DownloadItem?

  init(from decoder: Decoder) throws {
    value = try? DownloadItem(from: decoder)
  }
}
