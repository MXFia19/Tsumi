import Foundation
import Observation
import SwiftUI

/// Titles whose new episodes are downloaded on their own ("Download New Episodes Automatically" in the download menu of
/// the details). A released episode is first looked for on the source, again and again until it is there, and only then
/// joins the download queue: that queue keeps its own rules (Wi-Fi only, simultaneous downloads, clean-up).
@Observable
@MainActor
final class AutoDownload {
  static let shared = AutoDownload()

  struct Waiting: Codable, Hashable {
    var mark: AutoDownloadMark
    var episode: EpisodeRef
    var title: String?
    var since: Date
    var nextTry: Date
  }

  struct Title: Codable, Identifiable, Hashable {
    var media: Media
    var date: Date
    /// Last episode already dealt with. nil: not known yet, nothing is downloaded before it is.
    var last: AutoDownloadMark?
    var waiting: [Waiting] = []
    /// Source and choices of the last download of this title.
    var source: DownloadSource?
    var options: DownloadOptions?

    /// Season that source was used for: its list may not tell the seasons apart.
    var sourceSeason: Int?

    var id: String { media.id }
  }

  private static let storageKey = "tsumi.downloads.autoTitles"
  private static let staleAfter: TimeInterval = 20 * 60

  private(set) var titles: [Title] = []
  private(set) var isChecking = false

  @ObservationIgnored private var loop: Task<Void, Never>?
  @ObservationIgnored private var lastCheck = Date.distantPast

  private init() {
    if let data = UserDefaults.standard.data(forKey: Self.storageKey) {
      titles = (try? JSONDecoder().decode([Title].self, from: data)) ?? []
    }
  }

  func start() {
    guard loop == nil else { return }
    loop = Task { @MainActor in
      // After the lists and the extensions of the launch.
      try? await Task.sleep(nanoseconds: 25_000_000_000)
      while !Task.isCancelled {
        await AutoDownload.shared.checkIfStale()
        try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
      }
    }
  }

  // MARK: Titles

  /// Not for a movie, nor for a title that has ended.
  static func canFollow(_ media: Media) -> Bool {
    !media.isSoraResult && !media.isMovie && media.episodes != 1 && media.status != .finished && media.status != .cancelled
  }

  func isFollowing(_ media: Media) -> Bool { titles.contains { $0.id == media.id } }

  func follow(_ media: Media) {
    guard Self.canFollow(media), !isFollowing(media) else { return }
    var title = Title(media: media, date: Date())
    if media.source != .tmdb {
      title.last = AutoDownloadMark(season: 0, episode: AnimeHelpers.maxEpisode(media, playable: true))
    }
    let latest = DownloadCenter.shared.items.filter { $0.media.id == media.id }.max { $0.createdAt < $1.createdAt }
    title.source = latest?.source
    title.options = latest?.options
    title.sourceSeason = latest?.episode.season
    save(titles + [title])
    AppLog.info(.downloads, "New episodes of \(media.id) are downloaded automatically, after \(title.last.map { "episode \($0.episode)" } ?? "the last one released")")
    ServiceMessages.shared.post(.success, "New episodes will be downloaded", AniListService.shared.title(media))
    if title.last == nil { Task { @MainActor in await check() } }
  }

  func unfollow(_ id: String) {
    AppLog.info(.downloads, "New episodes of \(id) are no longer downloaded automatically")
    save(titles.filter { $0.id != id })
  }

  /// Choices made in the download sheet: the next episodes come from there too.
  func noteChoice(_ media: Media, source: DownloadSource, options: DownloadOptions, season: Int?) {
    update(media.id) {
      $0.source = source
      $0.options = options
      $0.sourceSeason = season
    }
  }

  /// Queued, by hand or from here: no longer waited for, even if it is deleted later.
  func noteAdded(_ media: Media, _ episodes: [EpisodeRef]) {
    update(media.id) { value in
      value.waiting.removeAll { waiting in
        episodes.contains { waiting.mark == Self.mark(of: $0) }
      }
    }
  }

  private static func mark(of episode: EpisodeRef) -> AutoDownloadMark {
    AutoDownloadMark(season: episode.season ?? 0, episode: episode.localEpisode ?? episode.number)
  }

  // MARK: Check

  func checkIfStale() async {
    if Date().timeIntervalSince(lastCheck) >= Self.staleAfter { await check() }
  }

  func check() async {
    guard !titles.isEmpty, !isChecking, ServiceNetworkMonitor.shared.isOnline else { return }
    isChecking = true
    defer { isChecking = false }
    await findReleases()
    if Task.isCancelled { return }
    lastCheck = Date()
    await lookForWaiting()
    removeEnded()
  }

  private func findReleases() async {
    let ids = titles.compactMap { $0.media.source == .tmdb ? nil : $0.media.anilistId }
    var fresh: [String: Media] = [:]
    if !ids.isEmpty {
      var variables = AniListVariables()
      variables.id = ids
      // AniList down: the release dates already known are used.
      for media in (try? await AniListService.shared.searchAllIDs(variables)) ?? [] { fresh[media.id] = media }
    }
    for title in titles {
      if Task.isCancelled { return }
      var media = fresh[title.id] ?? MediaStore.shared.media(title.id) ?? title.media
      let (released, newest, status) = await Self.released(media)
      if let status { media.status = status }
      // Stopped meanwhile.
      guard let current = titles.first(where: { $0.id == title.id }) else { continue }
      guard let last = current.last, let newest else {
        update(title.id) {
          $0.media = media
          if $0.last == nil { $0.last = newest }
        }
        continue
      }
      let now = Date()
      let added = AutoDownloadLogic.fresh(released.map(\.mark), after: last).compactMap { mark -> Waiting? in
        guard let found = released.first(where: { $0.mark == mark }) else { return nil }
        return Waiting(mark: mark, episode: found.ref, title: found.title, since: now, nextTry: now)
      }
      if !added.isEmpty { AppLog.info(.downloads, "\(title.id): released since the last check: \(added.map { String($0.episode.number) }.joined(separator: ", "))") }
      update(title.id) {
        $0.media = media
        $0.last = max(last, added.last?.mark ?? last)
        $0.waiting += added
      }
    }
  }

  private typealias Release = (mark: AutoDownloadMark, ref: EpisodeRef, title: String?)

  /// Released episodes, the newest one (season 0 episode 0: none yet; nil: not known now) and the status when it is
  /// fresher than the one of `media`.
  private static func released(_ media: Media) async -> (list: [Release], newest: AutoDownloadMark?, status: MediaStatus?) {
    if media.source == .tmdb {
      guard let id = media.tmdbId, let details = await TMDBService.shared.details(id: id, type: .tv) else { return ([], nil, nil) }
      let now = Date()
      let episodes = await MediaDetailsService.shared.quickEpisodes(for: media)
      let list = episodes.compactMap { info -> Release? in
        guard let season = info.season, season > 0, let local = info.localEpisode else { return nil }
        // Without a date: out when a later one of its season is.
        let isOut = info.airDate.map { $0 <= now } ?? episodes.contains {
          $0.season == season && ($0.localEpisode ?? 0) > local && ($0.airDate.map { $0 <= now } ?? false)
        }
        return isOut ? (mark: AutoDownloadMark(season: season, episode: local), ref: info.ref, title: info.title) : nil
      }
      // Also what TMDB calls the last one: a season may have failed to load.
      var newest = list.map(\.mark).max() ?? AutoDownloadMark(season: 0, episode: 0)
      if let known = details.lastEpisodeToAir, let season = known.seasonNumber, let episode = known.episodeNumber {
        newest = max(newest, AutoDownloadMark(season: season, episode: episode))
      }
      return (list, newest, details.status == .unknown ? nil : details.status)
    }
    let count = AnimeHelpers.maxEpisode(media, playable: true)
    let list = count > 0 ? (1...count).map { (mark: AutoDownloadMark(season: 0, episode: $0), ref: EpisodeRef(number: $0, season: nil, localEpisode: nil), title: String?.none) } : []
    return (list, AutoDownloadMark(season: 0, episode: count), nil)
  }

  /// Asks the source for each episode it did not have yet.
  private func lookForWaiting() async {
    for title in titles {
      for waiting in title.waiting {
        guard ServiceNetworkMonitor.shared.isOnline, !Task.isCancelled else { return }
        guard titles.contains(where: { $0.id == title.id }) else { break }
        let progress = MediaStore.shared.media(title.id)?.listEntry?.progress ?? title.media.listEntry?.progress ?? 0
        if progress >= waiting.episode.number || DownloadCenter.shared.item(media: title.media, episode: waiting.episode) != nil {
          drop(waiting, of: title.id)
          continue
        }
        if waiting.nextTry <= Date() { await look(for: waiting, of: title) }
      }
    }
  }

  private func look(for waiting: Waiting, of title: Title) async {
    await ExtensionManager.shared.awaitPendingLoads()
    let extensions = ExtensionManager.shared.enabledExtensions()
    guard !extensions.isEmpty else { return }
    var source = title.source
    var options = title.options
    // Nobody is there to pick another server.
    options?.allowsOtherServers = true
    if let key = source?.extensionKey, !extensions.contains(where: { $0.key == key }) {
      source = nil
      options?.serverTitle = nil
    }
    let id = DownloadNaming.id(mediaKey: title.id, episode: waiting.episode)
    let probe = DownloadItem(id: id, media: title.media, episode: waiting.episode, episodeTitle: waiting.title, source: source, seed: nil, options: options)
    do {
      let isSameSeason = title.sourceSeason == waiting.episode.season
      let stream = try await DownloadResolver.resolve(probe, exactSeason: !isSameSeason || source == nil, requiresTitle: true)
      guard titles.contains(where: { $0.id == title.id }) else { return }
      // Added by hand meanwhile.
      guard DownloadCenter.shared.item(id) == nil else {
        drop(waiting, of: title.id)
        return
      }
      DownloadCenter.shared.download(media: title.media, episodes: [(ref: waiting.episode, title: waiting.title)], source: stream.source ?? source, options: options)
      drop(waiting, of: title.id)
    } catch {
      // Not the source's fault: tried again at the next check.
      guard ServiceNetworkMonitor.shared.isOnline, !Task.isCancelled else { return }
      let age = Date().timeIntervalSince(waiting.since)
      if AutoDownloadLogic.isGivenUp(waitingFor: age) {
        AppLog.warning(.downloads, "\(id): never found on the source, given up")
        drop(waiting, of: title.id)
        return
      }
      let delay = AutoDownloadLogic.retryDelay(waitingFor: age)
      AppLog.info(.downloads, "\(id): not on the source yet (\(DownloadCenter.message(error))), next try in \(Int(delay / 60)) minutes")
      update(title.id) { value in
        guard let index = value.waiting.firstIndex(where: { $0.mark == waiting.mark }) else { return }
        value.waiting[index].nextTry = Date().addingTimeInterval(delay)
      }
    }
  }

  private func removeEnded() {
    let ended = titles.filter { ($0.media.status == .finished || $0.media.status == .cancelled) && $0.waiting.isEmpty }
    guard !ended.isEmpty else { return }
    for title in ended {
      AppLog.info(.downloads, "\(title.id) has ended: nothing left to download automatically")
      ServiceMessages.shared.post(.info, "No more new episodes to download", "\(AniListService.shared.title(title.media)) has ended.")
    }
    save(titles.filter { title in !ended.contains { $0.id == title.id } })
  }

  // MARK: Storage

  private func drop(_ waiting: Waiting, of id: String) {
    update(id) { $0.waiting.removeAll { $0.mark == waiting.mark } }
  }

  private func update(_ id: String, _ change: (inout Title) -> Void) {
    guard let index = titles.firstIndex(where: { $0.id == id }) else { return }
    var copy = titles
    change(&copy[index])
    if copy[index] != titles[index] { save(copy) }
  }

  private func save(_ values: [Title]) {
    titles = values
    if values.isEmpty {
      UserDefaults.standard.removeObject(forKey: Self.storageKey)
    } else if let data = try? JSONEncoder().encode(values) {
      UserDefaults.standard.set(data, forKey: Self.storageKey)
    }
  }
}

/// "New Episodes" of the Downloads screen: the titles followed, and what is expected.
@MainActor
struct AutoDownloadSection: View {
  var body: some View {
    let titles = AutoDownload.shared.titles
    if !titles.isEmpty {
      Section {
        ForEach(titles) { title in
          VStack(alignment: .leading, spacing: 2) {
            Text(AniListService.shared.title(title.media))
              .font(.subheadline.weight(.semibold))
              .lineLimit(1)
            Text(Self.status(title))
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(2)
          }
          .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
              AutoDownload.shared.unfollow(title.id)
            } label: {
              Label("Stop", systemImage: "xmark")
            }
          }
        }
      } header: {
        Text("New Episodes")
      } footer: {
        Text("Downloaded on their own once your source has them. While Tsumi is closed, iOS decides when it may look; it always does when you open the app. Swipe a title to stop.")
      }
    }
  }

  private static func status(_ title: AutoDownload.Title) -> String {
    if let first = title.waiting.first {
      let name = first.mark.season > 0 ? "S\(first.mark.season) E\(first.mark.episode)" : "Episode \(first.mark.episode)"
      let more = title.waiting.count > 1 ? " and \(title.waiting.count - 1) more" : ""
      return "\(name)\(more): out, not on the source yet"
    }
    if let next = title.media.nextAiring, next.airingAt > Date() {
      return "Episode \(next.episode) airs \(next.airingAt.formatted(date: .abbreviated, time: .shortened))"
    }
    return "Waiting for the next episode"
  }
}
