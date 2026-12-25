import SwiftUI
import UIKit

/// "Test Extensions": what each enabled extension does with a well-known title (search, episodes, video link, answer of
/// the video server).
@MainActor
@Observable
final class ExtensionTestModel {
  enum Step: Int, CaseIterable {
    case load, search, episodes, video

    var label: String {
      switch self {
      case .load: return "Loading"
      case .search: return "Search"
      case .episodes: return "Episodes"
      case .video: return "Video"
      }
    }
  }

  struct Row: Identifiable {
    var id: String
    var name: String
    var running = true
    /// Last step that worked.
    var reached: Step?
    /// Why the next step failed.
    var problem: String?
    /// What was found ("One Piece, 3 servers").
    var detail = ""
    var seconds: Int?

    var passed: Bool { reached == .video }
  }

  private(set) var rows: [Row] = []
  private(set) var running = false
  @ObservationIgnored private var task: Task<Void, Never>?

  /// Titles nearly every source has. The next one is tried when one is not found: many extensions have a single kind.
  private static let episodes: [EpisodeRef] = [
    // One Piece, Breaking Bad, Inception
    EpisodeRef(number: 1, season: nil, localEpisode: nil),
    EpisodeRef(number: 1, season: 1, localEpisode: 1),
    EpisodeRef(number: 1, season: nil, localEpisode: nil)
  ]

  func start() {
    cancel()
    let installed = ExtensionManager.shared.installed.filter(\.enabled)
    rows = installed.map { Row(id: $0.key, name: $0.displayName) }
    guard !rows.isEmpty else { return }
    running = true
    AppLog.info(.extensions, "Test of \(rows.count) extensions")
    task = Task { [weak self] in
      let manager = ExtensionManager.shared
      await manager.awaitPendingLoads(manager.enabledKeys)
      let samples = await Self.samples()
      if Task.isCancelled { return }
      await withTaskGroup(of: Void.self) { group in
        var waiting = installed.map(\.key)[...]
        func next() {
          guard let key = waiting.popFirst() else { return }
          group.addTask { await self?.test(key, samples: samples) }
        }
        for _ in 0..<3 { next() }
        while await group.next() != nil { next() }
      }
      if Task.isCancelled { return }
      self?.running = false
    }
  }

  func cancel() {
    task?.cancel()
    task = nil
    running = false
  }

  private static func samples() async -> [(media: Media, episode: EpisodeRef)] {
    async let anime = AniListService.shared.media(id: 21)
    async let show = TMDBService.shared.media(id: 1396, type: .tv)
    async let movie = TMDBService.shared.media(id: 27205, type: .movie)
    let found = [(try? await anime) ?? nil, await show, await movie]
    return zip(episodes, found).compactMap { episode, media in media.map { (media: $0, episode: episode) } }
  }

  private func update(_ key: String, _ change: (inout Row) -> Void) {
    guard !Task.isCancelled, let index = rows.firstIndex(where: { $0.id == key }) else { return }
    change(&rows[index])
  }

  private func test(_ key: String, samples: [(media: Media, episode: EpisodeRef)]) async {
    let started = Date()
    guard let ext = ExtensionManager.shared.loadedExtension(key) else {
      update(key) {
        $0.running = false
        $0.problem = ExtensionManager.shared.loadErrors[key] ?? "The extension could not be loaded."
      }
      AppLog.warning(.extensions, "Test of \(key): not loaded")
      return
    }
    var best: (reached: Step, problem: String?, detail: String) = (.load, samples.isEmpty ? "AniList and TMDB don't answer: no title to test with. Check the connection." : nil, "")
    for sample in samples {
      if Task.isCancelled { return }
      let result = await Self.attempt(ext, media: sample.media, episode: sample.episode)
      if best.problem == nil && best.reached == .load || result.reached.rawValue > best.reached.rawValue { best = result }
      if best.reached == .video { break }
    }
    let seconds = Int(Date().timeIntervalSince(started).rounded())
    let final = best
    update(key) {
      $0.running = false
      $0.reached = final.reached
      $0.problem = final.problem
      $0.detail = final.detail
      $0.seconds = seconds
    }
    if !Task.isCancelled {
      AppLog.info(.extensions, "Test of \(key): \(final.reached == .video ? "works" : "failed after \(final.reached.label)") in \(seconds) s, \(final.detail) \(final.problem ?? "")")
    }
  }

  private static func attempt(_ ext: LoadedExtension, media: Media, episode: EpisodeRef) async -> (reached: Step, problem: String?, detail: String) {
    let title = ExtensionContext.shared.displayTitle(media)
    var reached = Step.load
    do {
      let results = try await PlaybackResolver.withDeadline(40) { try await PlaybackResolver.scoredResults(ext, title: title, media: media) }
      guard let best = results.first else { return (reached, "The search finds nothing, not even \(title). The site may have changed or closed.", "") }
      reached = .search
      let episodes = try await PlaybackResolver.withDeadline(40) { try await ExtensionCalls.extractEpisodes(ext, href: best.href) }
      guard let first = PlaybackResolver.matchEpisode(episodes, for: episode) ?? episodes.first else {
        return (reached, "\"\(best.title)\" is found, but without any episode.", title)
      }
      reached = .episodes
      let stream = try await PlaybackResolver.withDeadline(60) { try await PlaybackResolver.fetchStream(ext, episodeHref: first.href) }
      var problem = "No video link."
      for server in stream.servers.prefix(4) {
        do {
          _ = try await DownloadCenter.shared.inspect(url: server.url, headers: server.headers)
          let count = stream.servers.count
          return (.video, nil, "\(title), \(count == 1 ? "1 server" : "\(count) servers")")
        } catch {
          problem = DownloadCenter.message(error)
        }
      }
      return (reached, "A link is found, but the video doesn't answer: \(problem)", title)
    } catch {
      let message = error.localizedDescription
      return (reached, message.isEmpty ? "Unknown error" : message, reached == .load ? "" : title)
    }
  }

  /// Text to paste in a message.
  var report: String {
    let lines = rows.map { row -> String in
      let mark = row.running ? "…" : (row.passed ? "✅" : "❌")
      let reason = row.problem.map { ": \($0)" } ?? (row.detail.isEmpty ? "" : ": \(row.detail)")
      return "\(mark) \(row.name)\(reason)\(row.seconds.map { " (\($0) s)" } ?? "")"
    }
    return (["Tsumi \(ShellAppInfo.version), test of the extensions"] + lines).joined(separator: "\n")
  }
}

@MainActor
struct ExtensionTestView: View {
  @State private var model = ExtensionTestModel()
  @State private var copied = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      List {
        Section {
          ForEach(model.rows) { row in
            ExtensionTestRow(row: row)
          }
        } footer: {
          Text("Each enabled extension looks for a well-known title, lists its episodes and asks for a video. A site can be down for a moment: test again later before removing an extension.")
        }
        Section {
          Button("Test Again") {
            copied = false
            model.start()
          }
          .disabled(model.running)
          Button(copied ? "Report Copied" : "Copy Report") {
            UIPasteboard.general.string = model.report
            copied = true
          }
          .disabled(model.running || model.rows.isEmpty)
        }
      }
      .navigationTitle("Test Extensions")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .onAppear { if model.rows.isEmpty { model.start() } }
    .onDisappear { model.cancel() }
  }
}

private struct ExtensionTestRow: View {
  let row: ExtensionTestModel.Row

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      Group {
        if row.running {
          ProgressView()
        } else {
          Image(systemName: row.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
            .foregroundStyle(row.passed ? ExtensionPalette.success : ExtensionPalette.danger)
        }
      }
      .frame(width: 24, height: 24)
      .accessibilityLabel(row.running ? "Testing" : (row.passed ? "Works" : "Doesn't work"))
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(row.name)
            .font(.headline)
          Spacer(minLength: 8)
          if let seconds = row.seconds {
            Text("\(seconds) s")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
        }
        if !row.running, row.reached != nil {
          Text(steps)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        if let problem = row.problem {
          Text(problem)
            .font(.footnote)
            .foregroundStyle(ExtensionPalette.danger)
        } else if !row.detail.isEmpty {
          Text(row.detail)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }
    }
    .padding(.vertical, 2)
  }

  /// "Search ✓ · Episodes ✓ · Video ✗"
  private var steps: String {
    let reached = row.reached?.rawValue ?? 0
    return [ExtensionTestModel.Step.search, .episodes, .video]
      .filter { $0.rawValue <= reached + 1 }
      .map { "\($0.label) \($0.rawValue <= reached ? "✓" : "✗")" }
      .joined(separator: " · ")
  }
}
