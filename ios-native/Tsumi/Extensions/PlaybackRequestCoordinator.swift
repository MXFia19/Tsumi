import SwiftUI
import Observation

/// State of the compact "default extension" dialog (DefaultLoadingModal.svelte).
@MainActor
@Observable
final class DefaultLoadingModel {
  let media: Media
  let episode: EpisodeRef
  var statusText = "Connecting to extension..."
  /// The default extension failed and its backups are being tried: why it failed.
  var backupReason: String?
  /// Episode shown instead of "Episode N": a module result with seasons plays by its place in the list, the dialog
  /// names its season and number ("S2E1", SoraResultEpisode.seasonName).
  let episodeName: String?

  init(media: Media, episode: EpisodeRef, episodeName: String? = nil) {
    self.media = media
    self.episode = episode
    self.episodeName = episodeName
  }

  var title: String { ExtensionContext.shared.displayTitle(media) }
}

/// State of the extension results sheet (ExtensionModal.svelte + ExtensionResults.svelte).
@MainActor
@Observable
final class ExtensionPickerModel {
  let media: Media
  let episode: EpisodeRef
  /// The default extension failed: banner + reason (search.defaultFailed / failReason).
  let defaultFailed: Bool
  let failReason: String?
  /// Title of that banner ("Default extension failed", or the Sora module a title was opened from).
  let failTitle: String

  /// Some extensions are still searching (the groups already found are shown meanwhile).
  var loading = true
  /// Results per extension, starred first then in the order of the settings, added as they come.
  var groups: [ExtensionResultGroup] = []
  /// Extensions still searching (names).
  var pendingNames: [String] = []
  /// Extensions that failed or did not answer in time (names).
  var failedNames: [String] = []
  var playingResultID: String?
  var expandedGroups: Set<String> = []
  /// Error toast of selectResult ("No episodes found for this title", "Stream failed: ...").
  var errorMessage: String?
  /// Server selector opened on top of the results.
  var serverChoice: PlaybackServerChoice?
  var hasEnabledExtensions = true

  @ObservationIgnored var onPlayback: ((ResolvedPlayback) -> Void)?
  /// Result behind the playback passed to `onPlayback` (kept for the next / previous episode).
  @ObservationIgnored private(set) var lastSource: PlaybackSource?
  /// Result behind `serverChoice`.
  @ObservationIgnored private var serverChoiceSource: (id: UUID, source: PlaybackSource)?
  @ObservationIgnored private var searchTask: Task<Void, Never>?
  @ObservationIgnored private var selectTask: Task<Void, Never>?
  @ObservationIgnored private var started = false

  init(media: Media, episode: EpisodeRef, defaultFailed: Bool = false, failReason: String? = nil, failTitle: String = "Default extension failed") {
    self.media = media
    self.episode = episode
    self.defaultFailed = defaultFailed
    self.failReason = failReason
    self.failTitle = failTitle
  }

  var title: String { ExtensionContext.shared.displayTitle(media) }

  /// Starts the search once (the view calls it on appear).
  func start() {
    guard !started else { return }
    started = true
    searchTask = Task { [weak self] in await self?.searchExtensions() }
  }

  /// Longest wait for one extension's search: a stuck or very slow extension no longer holds the results back.
  static let searchDeadline: TimeInterval = 40

  /// searchExtensions: every enabled extension at once; each group is shown as soon as its extension answers,
  /// starred first, then in the order of the settings.
  func searchExtensions() async {
    loading = true
    groups = []
    pendingNames = []
    failedNames = []
    let manager = ExtensionManager.shared
    // The enabled extensions only; those whose load hangs run from their offline copy after a few seconds.
    await manager.awaitPendingLoads(manager.enabledKeys)
    let title = self.title
    let media = self.media
    let enabled = manager.enabledExtensionsStarredFirst()
    hasEnabledExtensions = !enabled.isEmpty
    AppLog.info(.extensions, "Searching \"\(title)\" on \(enabled.count) extension(s): \(enabled.map(\.key).joined(separator: ", "))")
    guard !title.isEmpty, !enabled.isEmpty else {
      loading = false
      return
    }
    let starred = manager.starredKey
    let deadline = Self.searchDeadline
    var order: [String: Int] = [:]
    for (index, ext) in enabled.enumerated() where order[ext.key] == nil {
      order[ext.key] = index
    }
    var pending = enabled.map { (key: $0.key, name: $0.displayName) }
    pendingNames = pending.map { $0.name }
    await withTaskGroup(of: (key: String, group: ExtensionResultGroup?, failed: Bool).self) { group in
      for ext in enabled {
        group.addTask {
          do {
            let found = try await PlaybackResolver.withDeadline(deadline) {
              try await PlaybackResolver.resultGroup(ext, title: title, media: media, starredKey: starred)
            }
            return (key: ext.key, group: found, failed: false)
          } catch {
            AppLog.failure(.extensions, "Extension \(ext.key) search failed", error)
            return (key: ext.key, group: nil, failed: !PlaybackResolver.isCancellation(error))
          }
        }
      }
      for await answer in group {
        let name = pending.first { $0.key == answer.key }?.name
        pending.removeAll { $0.key == answer.key }
        pendingNames = pending.map { $0.name }
        if let found = answer.group {
          insert(found, order: order)
        } else if answer.failed, let name {
          failedNames.append(name)
        }
      }
    }
    pendingNames = []
    loading = false
  }

  /// Keeps `groups` starred first, then in the order of the settings, whatever order the answers come in.
  private func insert(_ group: ExtensionResultGroup, order: [String: Int]) {
    func rank(_ item: ExtensionResultGroup) -> (Int, Int) {
      (item.isStarred ? 0 : 1, order[item.extensionKey] ?? Int.max)
    }
    let index = groups.firstIndex { rank($0) > rank(group) } ?? groups.count
    groups.insert(group, at: index)
  }

  func isExpanded(_ key: String) -> Bool { expandedGroups.contains(key) }

  func toggleGroup(_ key: String) {
    if expandedGroups.contains(key) { expandedGroups.remove(key) } else { expandedGroups.insert(key) }
  }

  /// selectResult: episodes -> stream -> server choice or playback.
  func select(_ result: ExtensionSearchResult) {
    guard playingResultID == nil else { return }
    guard let ext = ExtensionManager.shared.loadedExtension(result.extensionKey) else {
      errorMessage = "Stream failed: Extension \(result.extensionKey) not loaded"
      return
    }
    playingResultID = result.id
    AppLog.info(.extensions, "Result picked: \"\(result.title)\" of \(result.extensionKey)")
    errorMessage = nil
    let media = self.media
    let episode = self.episode
    selectTask = Task { [weak self] in
      do {
        let found = try await PlaybackResolver.resolveSourceStream(ext, href: result.href, episode: episode, title: result.title)
        guard let self, !Task.isCancelled else { return }
        self.playingResultID = nil
        switch PlaybackResolver.nextStep(media: media, episode: found.episode, stream: found.stream, extensionKey: ext.key) {
        case .ready(let playback):
          self.lastSource = found.source
          self.onPlayback?(playback)
        case .chooseServer(let choice):
          self.serverChoiceSource = (id: choice.id, source: found.source)
          self.serverChoice = choice
        }
      } catch {
        guard let self else { return }
        self.playingResultID = nil
        if PlaybackResolver.isCancellation(error) { return }
        AppLog.failure(.extensions, "\(ext.key) could not open episode \(episode.number) of \(media.title.display())", error)
        self.errorMessage = PlaybackResolver.manualFailureMessage(error)
      }
    }
  }

  /// Server picked in the selector opened from the results.
  func chooseServer(_ choice: PlaybackServerChoice, index: Int) {
    lastSource = serverChoiceSource?.id == choice.id ? serverChoiceSource?.source : nil
    serverChoice = nil
    onPlayback?(choice.playback(selecting: index))
  }

  func cancel() {
    searchTask?.cancel()
    selectTask?.cancel()
  }
}

/// What the coordinator currently shows.
struct PlaybackRequestPresentation: Identifiable {
  enum Kind {
    case loading(DefaultLoadingModel)
    case picker(ExtensionPickerModel)
    case server(PlaybackServerChoice)
  }

  let id = UUID()
  let kind: Kind
}

/// Entry point of playback (playAnime in ExtensionModal.svelte): with a default extension it
/// auto-plays (DefaultLoadingView), falling back to the results sheet (ExtensionPickerView) with a
/// "Default extension failed" banner; several servers open the server selector. The resolved
/// stream is published in `ready` and passed to `onReady`; the app hands it to the player, and
/// `source(for:)` tells which search result it came from (used for the next / previous episode).
///
/// The shell presents `presentation` (ShellPlaybackDialogHost on the top layer); call
/// `PlaybackRequestCoordinator.shared.play(media:episode:force:)`.
@MainActor
@Observable
final class PlaybackRequestCoordinator {
  static let shared = PlaybackRequestCoordinator()

  /// Sheet currently shown (loading dialog, results, or server selector).
  var presentation: PlaybackRequestPresentation?
  /// Last resolved playback (also sent to `onReady`). The app can clear it with `consumeReady()`.
  private(set) var ready: ResolvedPlayback?

  /// Called on the main actor when a playback is ready (open the player, share with Watch Together...).
  @ObservationIgnored var onReady: ((ResolvedPlayback) -> Void)?
  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var activePicker: ExtensionPickerModel?
  /// Search result of the last delivered playback.
  @ObservationIgnored private var deliveredSource: (id: UUID, source: PlaybackSource)?
  /// Search result behind a server selector opened by the default flow.
  @ObservationIgnored private var serverChoiceSources: [UUID: PlaybackSource] = [:]

  private init() {}

  /// playAnime(media, episode, force): `force` skips the default extension and shows every result.
  func play(media: Media, episode: EpisodeRef, force: Bool = false) {
    AppLog.info(.player, "Opening episode \(episode.number) of \(media.title.display()) (\(media.id))")
    // A Sora module result played as it is has no AniList / TMDB title to search the extensions for (nor
    // downloads): its own module plays the episode its module page listed, or nothing.
    if media.isSoraResult {
      if let found = SoraResultSessions.shared.episode(episode, for: media.id) {
        playSoraResult(media, episode: found.episode, source: found.source)
      }
      return
    }
    // A downloaded episode plays from disk (also offline); force (long press) still opens the extensions.
    if !force && DownloadCenter.shared.playIfDownloaded(media: media, episode: episode) { return }
    cancelRunningWork()
    // Opened from a Sora module result of the Search page: that module and result first, before the default extension
    // (SoraSearchSource.swift). Force (long press) still opens every extension.
    if !force, let preferred = SoraPreferredSources.shared.source(for: media.id) {
      let model = DefaultLoadingModel(media: media, episode: episode)
      presentation = PlaybackRequestPresentation(kind: .loading(model))
      task = Task { [weak self] in await self?.playPreferred(model, source: preferred) }
      return
    }
    if AppSettings.shared.values.defaultExtension != nil && !force {
      let model = DefaultLoadingModel(media: media, episode: episode)
      presentation = PlaybackRequestPresentation(kind: .loading(model))
      task = Task { [weak self] in await self?.autoPlay(model) }
    } else {
      openPicker(media: media, episode: episode, defaultFailed: false, failReason: nil)
    }
  }

  /// Episode of a Sora module result played as it is (module page, SoraResultView): the loading dialog, then
  /// `extractStreamUrl` of that episode href in that module, the server choice and the player. No other extension
  /// is searched: a failure is shown as a toast and the module page stays.
  func playSoraResult(_ media: Media, episode: SoraResultEpisode, source: PlaybackSource) {
    cancelRunningWork()
    let model = DefaultLoadingModel(media: media, episode: episode.ref, episodeName: episode.seasonName)
    presentation = PlaybackRequestPresentation(kind: .loading(model))
    task = Task { [weak self] in await self?.playSoraEpisode(model, episodeHref: episode.href, source: source) }
  }

  /// playAnime(media, number): absolute episode number (NaN in the Svelte app became 1; episode 0 is kept).
  func play(media: Media, episodeNumber: Int, force: Bool = false) {
    let number = episodeNumber < 0 ? 1 : episodeNumber
    play(media: media, episode: EpisodeRef(number: number, season: nil, localEpisode: nil), force: force)
  }

  /// Search result the playback was resolved from (nil when unknown).
  func source(for playback: ResolvedPlayback) -> PlaybackSource? {
    guard let deliveredSource, deliveredSource.id == playback.id else { return nil }
    return deliveredSource.source
  }

  /// Returns and clears the last resolved playback.
  func consumeReady() -> ResolvedPlayback? {
    let value = ready
    ready = nil
    return value
  }

  /// Closes whatever is shown and stops the running resolution.
  func dismiss() {
    cancelRunningWork()
    if presentation != nil { AppLog.info(.player, "Opening of the episode cancelled") }
    presentation = nil
  }

  /// Called when a sheet goes away: if nothing replaced it, the user closed it, so stop the work.
  func sheetDidDismiss() {
    if presentation == nil { cancelRunningWork() }
  }

  // MARK: Flow

  private func autoPlay(_ model: DefaultLoadingModel) async {
    do {
      let resolved = try await PlaybackResolver.resolveWithDefaultSource(media: model.media, episode: model.episode) { [weak model] status in
        model?.statusText = status
      }
      guard !Task.isCancelled, isShowing(model) else { return }
      switch PlaybackResolver.nextStep(media: model.media, episode: resolved.episode, stream: resolved.stream, extensionKey: resolved.source.extensionKey) {
      case .ready(let playback):
        deliver(playback, source: resolved.source)
      case .chooseServer(let choice):
        serverChoiceSources = [choice.id: resolved.source]
        presentation = PlaybackRequestPresentation(kind: .server(choice))
      }
    } catch {
      guard isShowing(model), !PlaybackResolver.isCancellation(error) else { return }
      AppLog.failure(.extensions, "Default extension auto-play failed", error)
      let reason = PlaybackResolver.failureReason(error)
      if AppSettings.shared.values.extensionFallback, await playBackup(model, reason: reason) { return }
      guard !Task.isCancelled, isShowing(model) else { return }
      openPicker(media: model.media, episode: model.episode, defaultFailed: true, failReason: reason)
    }
  }

  /// Tries the other extensions one after the other, in the order of the settings. False when none has the episode.
  private func playBackup(_ model: DefaultLoadingModel, reason: String) async -> Bool {
    let manager = ExtensionManager.shared
    guard !manager.backups.isEmpty else { return false }
    model.backupReason = reason
    model.statusText = "Trying the other extensions..."
    await manager.awaitPendingLoads(manager.enabledKeys)
    let defaultKey = manager.defaultKey
    for ext in manager.extensionsInOrder() where ext.key != defaultKey {
      guard !Task.isCancelled, isShowing(model) else { return true }
      model.statusText = "Trying \(ext.displayName)..."
      do {
        let found = try await PlaybackResolver.resolveBackup(ext, media: model.media, episode: model.episode)
        guard !Task.isCancelled, isShowing(model) else { return true }
        AppLog.info(.extensions, "\(ext.key) replaces the default extension: \"\(found.source.title ?? "")\"")
        ServiceMessages.shared.post(.info, "Played from \(ext.displayName)", "\(defaultKey.map { ShellPlayback.extensionName($0) } ?? "The default extension") failed: \(reason)")
        switch PlaybackResolver.nextStep(media: model.media, episode: found.episode, stream: found.stream, extensionKey: ext.key) {
        case .ready(let playback):
          deliver(playback, source: found.source)
        case .chooseServer(let choice):
          serverChoiceSources = [choice.id: found.source]
          presentation = PlaybackRequestPresentation(kind: .server(choice))
        }
        return true
      } catch {
        if PlaybackResolver.isCancellation(error) { return true }
        AppLog.failure(.extensions, "Backup extension \(ext.key)", error, level: .warning)
      }
    }
    return false
  }

  /// "Choose Manually" while the backups are tried.
  func chooseManually(_ model: DefaultLoadingModel) {
    guard isShowing(model) else { return }
    cancelRunningWork()
    openPicker(media: model.media, episode: model.episode, defaultFailed: true, failReason: model.backupReason)
  }

  /// The Sora module result the title was opened from (ExtensionResults.svelte playPreferred). When it fails, every
  /// extension is searched and listed, with the reason in the banner.
  private func playPreferred(_ model: DefaultLoadingModel, source: PlaybackSource) async {
    do {
      let resolved = try await PlaybackResolver.resolvePreferredSource(source, episode: model.episode) { [weak model] status in
        model?.statusText = status
      }
      guard !Task.isCancelled, isShowing(model) else { return }
      switch PlaybackResolver.nextStep(media: model.media, episode: resolved.episode, stream: resolved.stream, extensionKey: resolved.source.extensionKey) {
      case .ready(let playback):
        deliver(playback, source: resolved.source)
      case .chooseServer(let choice):
        serverChoiceSources = [choice.id: resolved.source]
        presentation = PlaybackRequestPresentation(kind: .server(choice))
      }
    } catch {
      guard isShowing(model), !PlaybackResolver.isCancellation(error) else { return }
      AppLog.failure(.extensions, "Sora module result failed", error)
      openPicker(
        media: model.media,
        episode: model.episode,
        defaultFailed: true,
        failReason: PlaybackResolver.failureReason(error),
        failTitle: "\(SoraSearchSource.moduleName(source.extensionKey)) failed"
      )
    }
  }

  private func playSoraEpisode(_ model: DefaultLoadingModel, episodeHref: String, source: PlaybackSource) async {
    do {
      let stream = try await PlaybackResolver.resolveSoraResultEpisode(source, episodeHref: episodeHref) { [weak model] status in
        model?.statusText = status
      }
      guard !Task.isCancelled, isShowing(model) else { return }
      switch PlaybackResolver.nextStep(media: model.media, episode: model.episode, stream: stream, extensionKey: source.extensionKey) {
      case .ready(let playback):
        deliver(playback, source: source)
      case .chooseServer(let choice):
        serverChoiceSources = [choice.id: source]
        presentation = PlaybackRequestPresentation(kind: .server(choice))
      }
    } catch {
      guard isShowing(model), !PlaybackResolver.isCancellation(error) else { return }
      AppLog.failure(.extensions, "Sora module episode failed", error)
      presentation = nil
      ServiceMessages.shared.post(.error, PlaybackResolver.manualFailureMessage(error), "\(model.title) (\(SoraSearchSource.moduleName(source.extensionKey)))")
    }
  }

  private func openPicker(media: Media, episode: EpisodeRef, defaultFailed: Bool, failReason: String?, failTitle: String? = nil) {
    AppLog.info(.extensions, "List of results opened\(failReason.map { " (\($0))" } ?? "")")
    let model = ExtensionPickerModel(media: media, episode: episode, defaultFailed: defaultFailed, failReason: failReason, failTitle: failTitle ?? "Default extension failed")
    model.onPlayback = { [weak self, weak model] playback in
      guard let self, let model, self.activePicker === model, self.presentation != nil else { return }
      self.deliver(playback, source: model.lastSource)
    }
    activePicker = model
    presentation = PlaybackRequestPresentation(kind: .picker(model))
  }

  /// Server picked in the selector opened by the default flow (ServerSelectorModal onSelect).
  func chooseServer(_ choice: PlaybackServerChoice, index: Int) {
    AppLog.info(.player, "Server \(index + 1) picked in the list")
    deliver(choice.playback(selecting: index), source: serverChoiceSources[choice.id])
  }

  /// launchPlayer: close the dialogs and publish the playback.
  func deliver(_ playback: ResolvedPlayback) {
    deliver(playback, source: nil)
  }

  /// launchPlayer, remembering the search result the playback came from.
  func deliver(_ playback: ResolvedPlayback, source: PlaybackSource?) {
    cancelRunningWork()
    presentation = nil
    serverChoiceSources = [:]
    deliveredSource = source.map { (id: playback.id, source: $0) }
    ready = playback
    onReady?(playback)
  }

  private func isShowing(_ model: DefaultLoadingModel) -> Bool {
    if let presentation, case .loading(let current) = presentation.kind { return current === model }
    return false
  }

  private func cancelRunningWork() {
    task?.cancel()
    task = nil
    activePicker?.cancel()
    activePicker = nil
  }
}

/// Sheet content for one presentation.
@MainActor
struct PlaybackRequestSheetView: View {
  let presentation: PlaybackRequestPresentation

  var body: some View {
    // `.id`: every request gets fresh views, so a sheet opened again never shows the state (title, header
    // image, expanded groups) of the previous request.
    switch presentation.kind {
    case .loading(let model):
      DefaultLoadingView(model: model)
        .id(presentation.id)
        .presentationDetents([.height(model.backupReason == nil ? 260 : 310)])
        .presentationDragIndicator(.visible)
    case .picker(let model):
      ExtensionPickerView(model: model, onClose: { PlaybackRequestCoordinator.shared.dismiss() })
        .id(presentation.id)
        .presentationDetents([.large])
    case .server(let choice):
      ServerPickerView(
        servers: choice.servers,
        onSelect: { index in PlaybackRequestCoordinator.shared.chooseServer(choice, index: index) },
        onBack: { PlaybackRequestCoordinator.shared.dismiss() }
      )
      .id(presentation.id)
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
  }
}
