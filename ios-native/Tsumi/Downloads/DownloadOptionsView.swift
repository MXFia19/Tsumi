import SwiftUI

// "Download" sheet: source (extension, search result, server), quality and audio track, read from the first episode
// asked for and applied to all of them. Settings > App > Downloads > "Ask Before Downloading" turns it off.

struct DownloadOptionsRequest: Identifiable {
  let id = UUID()
  var media: Media
  var episodes: [(ref: EpisodeRef, title: String?)]
  /// Selected at first: what the player plays, or what a failed download used.
  var source: DownloadSource?
  /// Stream of the player, kept as a fallback while its own source stays selected.
  var seed: DownloadSeed?
}

/// Request shown by the top layer of the shell (ShellPlaybackDialogHost).
@MainActor
@Observable
final class DownloadOptionsPresenter {
  static let shared = DownloadOptionsPresenter()

  var request: DownloadOptionsRequest?

  /// Download button of an episode, Download Next Episodes, Download Episode of the player: asks first, or queues with
  /// the default choices when the setting is off (or offline: nothing can be listed).
  func download(media: Media, episodes: [(ref: EpisodeRef, title: String?)], source: DownloadSource? = nil, seed: DownloadSeed? = nil) {
    guard !media.isSoraResult, !episodes.isEmpty else { return }
    let asks = AppSettings.shared.values.downloadAsk
      && !ShellConnectionMonitor.shared.isOffline
      && !ExtensionManager.shared.installed.filter(\.enabled).isEmpty
    guard asks else {
      DownloadCenter.shared.download(media: media, episodes: episodes, source: source, seed: seed)
      return
    }
    request = DownloadOptionsRequest(media: media, episodes: episodes, source: source, seed: seed)
  }

  /// "Choose Another Source" of a failed or paused download, which the new choices replace.
  func change(_ item: DownloadItem) {
    request = DownloadOptionsRequest(media: item.media, episodes: [(ref: item.episode, title: item.episodeTitle)], source: item.source, seed: nil)
  }
}

@MainActor
@Observable
final class DownloadOptionsModel {
  enum Step: Equatable {
    case loading
    case ready
    case failed(String)
  }

  let request: DownloadOptionsRequest
  private(set) var extensions: [LoadedExtension] = []
  private(set) var extensionKey = ""
  private(set) var results: [ExtensionSearchResult] = []
  private(set) var resultID = ""
  private(set) var servers: [StreamServer] = []
  private(set) var serverIndex = 0
  private(set) var info: DownloadStreamInfo?
  private(set) var quality = ""
  private(set) var audioIndex = 0
  /// Another server may be used when the chosen one fails or is missing.
  var allowsOtherServers = false

  private(set) var search: Step = .loading
  private(set) var stream: Step = .loading
  private(set) var check: Step = .loading

  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var didStart = false

  init(request: DownloadOptionsRequest) {
    self.request = request
  }

  var canDownload: Bool { search == .ready && stream == .ready && check == .ready }

  private var ext: LoadedExtension? { extensions.first { $0.key == extensionKey } }
  private var result: ExtensionSearchResult? { results.first { $0.id == resultID } }
  private var firstEpisode: EpisodeRef { request.episodes[0].ref }

  // MARK: Choices

  func start() {
    guard !didStart else { return }
    didStart = true
    run { model in
      let manager = ExtensionManager.shared
      await manager.awaitPendingLoads()
      if Task.isCancelled { return }
      model.extensions = manager.enabledExtensionsStarredFirst()
      let wanted = [model.request.source?.extensionKey, AppSettings.shared.values.defaultExtension].compactMap { $0 }
      let key = wanted.first { key in model.extensions.contains { $0.key == key } } ?? model.extensions.first?.key
      guard let key else {
        model.search = .failed("No extension is loaded. Add or enable one in Settings > Extensions.")
        return
      }
      model.extensionKey = key
      await model.loadResults()
    }
  }

  func pickExtension(_ key: String) {
    guard key != extensionKey else { return }
    extensionKey = key
    run { await $0.loadResults() }
  }

  func pickResult(_ id: String) {
    guard id != resultID else { return }
    resultID = id
    run { await $0.loadServers() }
  }

  func pickServer(_ index: Int) {
    guard index != serverIndex, servers.indices.contains(index) else { return }
    serverIndex = index
    run { await $0.loadInfo() }
  }

  func pickQuality(_ value: String) {
    guard value != quality else { return }
    // The same track in the audio list of the other quality.
    let current = audioTracks.indices.contains(audioIndex) ? audioTracks[audioIndex] : nil
    quality = value
    selectAudio(preferred: current.map { PlayerAudioMemory(name: $0.name, language: PlayerLanguage.normalizedTag($0.language)) })
  }

  func pickAudio(_ index: Int) {
    if audioTracks.indices.contains(index) { audioIndex = index }
  }

  func retry() {
    if case .failed = search { return run { await $0.loadResults() } }
    if case .failed = stream { return run { await $0.loadServers() } }
    run { await $0.loadInfo() }
  }

  func cancel() {
    task?.cancel()
  }

  // MARK: Loading

  private func run(_ work: @escaping @MainActor (DownloadOptionsModel) async -> Void) {
    task?.cancel()
    task = Task { @MainActor [weak self] in
      guard let self else { return }
      await work(self)
    }
  }

  private func loadResults() async {
    guard let ext else { return }
    search = .loading
    results = []
    resultID = ""
    clearServers()
    let media = request.media
    let title = ExtensionContext.shared.displayTitle(media)
    // The result already used comes first, even when the search does not list it.
    var known: ExtensionSearchResult?
    if let source = request.source, source.extensionKey == ext.key, let href = source.href {
      known = ExtensionSearchResult(id: "\(ext.key)#known", title: source.title ?? title, imageURL: nil, href: href, extensionKey: ext.key, score: PlaybackResolver.titleScore(title, source.title ?? title))
    }
    var found: [ExtensionSearchResult] = []
    var problem: String?
    do {
      found = try await PlaybackResolver.withDeadline(40) {
        try await PlaybackResolver.scoredResults(ext, title: title, media: media)
      }
    } catch {
      if Task.isCancelled { return }
      AppLog.failure(.downloads, "Download options: search on \(ext.key)", error, level: .warning)
      problem = error.localizedDescription
    }
    if Task.isCancelled { return }
    if let known, !found.contains(where: { $0.href == known.href }) { found.insert(known, at: 0) }
    results = found
    guard let first = found.first(where: { $0.href == known?.href }) ?? found.first else {
      search = .failed(problem ?? "\(title) was not found on \(ext.displayName). Try another extension.")
      return
    }
    search = .ready
    resultID = first.id
    await loadServers()
  }

  private func clearServers() {
    stream = .loading
    servers = []
    serverIndex = 0
    clearInfo()
  }

  private func clearInfo() {
    check = .loading
    info = nil
    quality = ""
    audioIndex = 0
  }

  private func loadServers() async {
    guard let ext, let result else { return }
    clearServers()
    do {
      let found = try await PlaybackResolver.resolveSourceStream(ext, href: result.href, episode: firstEpisode, title: result.title, strict: true)
      if Task.isCancelled { return }
      servers = found.stream.servers
      let used = request.source?.extensionKey == ext.key ? request.source?.serverTitle : nil
      serverIndex = found.stream.rememberedIndex(used) ?? found.stream.rememberedIndex(StreamSessionMemory.preferredServerTitle) ?? 0
      stream = .ready
      await loadInfo()
    } catch {
      if Task.isCancelled { return }
      AppLog.failure(.downloads, "Download options: servers of \"\(result.title)\" on \(ext.key)", error, level: .warning)
      switch error as? PlaybackResolutionError {
      case .noEpisodes?: stream = .failed("Episode \(firstEpisode.number) is not in this result. Pick another one.")
      case .noStreamURL?: stream = .failed("\(ext.displayName) gave no video for this episode.")
      default: stream = .failed(error.localizedDescription)
      }
    }
  }

  private func loadInfo() async {
    guard servers.indices.contains(serverIndex) else { return }
    clearInfo()
    let server = servers[serverIndex]
    do {
      let found = try await DownloadCenter.shared.inspect(url: server.url, headers: server.headers)
      if Task.isCancelled { return }
      info = found
      let wanted = AppSettings.shared.values.downloadQuality
      let values = qualities.map(\.value)
      if !values.isEmpty {
        let height = DownloadHLS.pickVariant(found.variants, quality: wanted)?.height ?? 0
        quality = values.contains(String(height)) ? String(height) : (wanted == "lowest" ? "lowest" : "highest")
      }
      selectAudio(preferred: PlayerPreferences.lastAudio(for: request.media.id))
      check = .ready
      AppLog.info(.downloads, "Download options: \(extensionKey), server \(serverIndex + 1) of \(servers.count), qualities [\(values.joined(separator: ", "))], audio [\(audioTracks.map(\.name).joined(separator: ", "))]")
    } catch {
      if Task.isCancelled { return }
      AppLog.failure(.downloads, "Download options: server \(serverIndex + 1) of \(servers.count) (\(server.title))", error, level: .warning)
      check = .failed(DownloadCenter.message(error))
    }
  }

  // MARK: Quality and audio

  /// Qualities of the HLS stream, best first. Empty when there is a single one.
  var qualities: [(value: String, label: String)] {
    guard let variants = info?.variants, variants.count > 1 else { return [] }
    let heights = Set(variants.map(\.height).filter { $0 > 0 }).sorted(by: >)
    if heights.isEmpty { return [("highest", "Highest"), ("lowest", "Lowest")] }
    return heights.count > 1 ? heights.map { (String($0), Self.label($0, variants)) } : []
  }

  /// "1080p · 5.2 Mb/s"
  private static func label(_ height: Int, _ variants: [HLSVariant]) -> String {
    let bandwidth = variants.filter { $0.height == height }.map(\.bandwidth).max() ?? 0
    return bandwidth > 0 ? "\(height)p · \(String(format: "%.1f", Double(bandwidth) / 1_000_000)) Mb/s" : "\(height)p"
  }

  /// Shown when there is no quality to choose.
  var singleQuality: String {
    if let size = info?.size { return "Single quality · \(DownloadNaming.bytes(size))" }
    if let height = info?.variants.map(\.height).max(), height > 0 { return "\(height)p only" }
    return "Single quality"
  }

  /// Audio tracks of the selected quality. Empty when there is nothing to choose.
  var audioTracks: [HLSRendition] {
    guard let master = info?.master,
          let variant = DownloadHLS.pickVariant(master.variants, quality: quality.isEmpty ? "highest" : quality) else { return [] }
    let tracks = DownloadHLS.audioTracks(master, for: variant)
    return tracks.count > 1 ? tracks : []
  }

  static func audioLabel(_ track: HLSRendition, index: Int) -> String {
    let language = PlayerLanguage.normalizedTag(track.language).map { PlayerLanguage.englishName($0) } ?? ""
    if track.name.isEmpty { return language.isEmpty ? "Track \(index + 1)" : language }
    return language.isEmpty || track.name.localizedCaseInsensitiveContains(language) ? track.name : "\(track.name) (\(language))"
  }

  private func selectAudio(preferred: PlayerAudioMemory?) {
    let tracks = audioTracks
    audioIndex = DownloadHLS.preferredAudio(tracks, remembered: preferred, preferred: AppSettings.shared.values.audioLanguage)
      ?? tracks.firstIndex { $0.isDefault } ?? 0
  }

  // MARK: Download

  func download() {
    guard canDownload, let ext, let result, servers.indices.contains(serverIndex) else { return }
    let server = servers[serverIndex]
    let tracks = audioTracks
    let track = tracks.indices.contains(audioIndex) ? tracks[audioIndex] : nil
    let options = DownloadOptions(
      serverTitle: servers.count > 1 ? server.title : nil,
      allowsOtherServers: allowsOtherServers,
      quality: qualities.isEmpty ? nil : quality,
      audioName: track?.name,
      audioLanguage: track?.language
    )
    let source = DownloadSource(extensionKey: ext.key, extensionName: ext.displayName, href: result.href, title: result.title, serverTitle: server.title)
    let used = request.source
    AutoDownload.shared.noteChoice(request.media, source: source, options: options, season: firstEpisode.season)
    let keepsSeed = used?.extensionKey == ext.key && used?.href == result.href && used?.serverTitle == server.title
    DownloadCenter.shared.download(media: request.media, episodes: request.episodes, source: source, seed: keepsSeed ? request.seed : nil, options: options)
  }
}

@MainActor
struct DownloadOptionsView: View {
  @State private var model: DownloadOptionsModel
  @Environment(\.dismiss) private var dismiss

  init(request: DownloadOptionsRequest) {
    _model = State(initialValue: DownloadOptionsModel(request: request))
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          VStack(alignment: .leading, spacing: 3) {
            Text(ExtensionContext.shared.displayTitle(model.request.media))
              .font(.headline)
              .lineLimit(2)
            Text(episodesLine)
              .font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }
        sourceSection
        qualitySection
        audioSection
      }
      .navigationTitle("Download")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Download") {
            model.download()
            dismiss()
          }
          .disabled(!model.canDownload)
        }
      }
    }
    .presentationDetents([.large])
    .presentationDragIndicator(.visible)
    .onAppear { model.start() }
    .onDisappear { model.cancel() }
  }

  private var episodesLine: String {
    let episodes = model.request.episodes
    func name(_ ref: EpisodeRef) -> String {
      if let season = ref.season, let local = ref.localEpisode { return "S\(season) E\(local)" }
      return "Episode \(ref.number)"
    }
    guard episodes.count > 1, let last = episodes.last else {
      return model.request.media.isMovie ? "Movie" : name(episodes[0].ref)
    }
    return "\(episodes.count) episodes (\(episodes[0].ref.number)-\(last.ref.number)), same choices for all"
  }

  private var sourceSection: some View {
    Section {
      if !model.extensions.isEmpty {
        Picker("Extension", selection: Binding(get: { model.extensionKey }, set: { model.pickExtension($0) })) {
          ForEach(model.extensions) { ext in
            Text(ext.displayName).tag(ext.key)
          }
        }
        .pickerStyle(.navigationLink)
      }
      switch model.search {
      case .loading:
        loadingRow("Searching…")
      case .failed(let message):
        problemRow(message)
      case .ready:
        Picker("Result", selection: Binding(get: { model.resultID }, set: { model.pickResult($0) })) {
          ForEach(model.results) { result in
            Text("\(result.title) · \(result.score)% match").tag(result.id)
          }
        }
        .pickerStyle(.navigationLink)
        serverRows
      }
    } header: {
      Text("Source")
    } footer: {
      Text("Some extensions list the languages (dub, sub) as separate results or servers.")
    }
  }

  @ViewBuilder
  private var serverRows: some View {
    switch model.stream {
    case .loading:
      loadingRow("Getting the servers…")
    case .failed(let message):
      problemRow(message)
    case .ready:
      if model.servers.count > 1 {
        Picker("Server", selection: Binding(get: { model.serverIndex }, set: { model.pickServer($0) })) {
          ForEach(Array(model.servers.enumerated()), id: \.offset) { index, server in
            Text(server.title.isEmpty ? "Server \(index + 1)" : server.title).tag(index)
          }
        }
        .pickerStyle(.navigationLink)
      }
      let usesBackups = AppSettings.shared.values.extensionFallback && model.extensions.count > 1
      if usesBackups || model.servers.count > 1 {
        Toggle(usesBackups ? "Use another server or extension if this one fails" : "Use another server if this one fails", isOn: $model.allowsOtherServers)
      }
    }
  }

  @ViewBuilder
  private var qualitySection: some View {
    if model.stream == .ready {
      Section("Quality") {
        switch model.check {
        case .loading:
          loadingRow("Checking the video…")
        case .failed(let message):
          problemRow(message)
        case .ready:
          if model.qualities.isEmpty {
            Text(model.singleQuality)
              .foregroundStyle(.secondary)
          } else {
            Picker("Quality", selection: Binding(get: { model.quality }, set: { model.pickQuality($0) })) {
              ForEach(model.qualities, id: \.value) { quality in
                Text(quality.label).tag(quality.value)
              }
            }
            .pickerStyle(.inline)
            .labelsHidden()
          }
        }
      }
    }
  }

  @ViewBuilder
  private var audioSection: some View {
    if model.stream == .ready && model.check == .ready {
      let tracks = model.audioTracks
      Section("Audio") {
        if tracks.isEmpty {
          Text(model.info?.master == nil ? "Audio included in the video" : "Single audio track")
            .foregroundStyle(.secondary)
        } else {
          Picker("Audio", selection: Binding(get: { model.audioIndex }, set: { model.pickAudio($0) })) {
            ForEach(Array(tracks.enumerated()), id: \.offset) { index, track in
              Text(DownloadOptionsModel.audioLabel(track, index: index)).tag(index)
            }
          }
          .pickerStyle(.inline)
          .labelsHidden()
        }
      }
    }
  }

  private func loadingRow(_ text: String) -> some View {
    HStack(spacing: 10) {
      ProgressView()
      Text(text)
        .foregroundStyle(.secondary)
    }
  }

  private func problemRow(_ message: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(message, systemImage: "exclamationmark.triangle.fill")
        .font(.subheadline)
        .foregroundStyle(BrowsePalette.danger)
      if !model.extensions.isEmpty {
        Button("Try Again") { model.retry() }
          .buttonStyle(.borderless)
      }
    }
  }
}
