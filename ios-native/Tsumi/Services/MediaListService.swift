import Foundation
import Observation

// Port of common/modules/helper.js (abstraction over AniList vs MyAnimeList: isAuthorized, userLists,
// status / sort mapping, entry updates with profile syncing, automatic progress update after watching,
// getPaginatedMediaList, getFuzzyDate) plus the list parts of anilist.js / myanimelist.js
// (userLists refreshed every 15 minutes, sortListEntries, MAL custom sorts) and of Scoring.svelte
// (save / delete with toasts) and anime.js (setStatus, playMedia start episode).

/// One entry of the user's list (AniList MediaListCollection entry or MyAnimeList animelist node).
struct UserListItem: Codable, Hashable, Identifiable {
  var id: String
  /// AniList: the full media (with its list entry). MyAnimeList: nil (resolved by MAL id when needed).
  var media: Media?
  var anilistId: Int?
  var malId: Int?
  var listEntryId: Int?
  var status: ListStatus
  var progress: Int
  /// 0-10 scale.
  var score: Double
  var repeatCount: Int
  var updatedAt: Date?
  var startedAt: FuzzyDate?
  var completedAt: FuzzyDate?
  var isRewatching: Bool
  var title: String?
  var alternativeTitles: [String]
  var malMediaType: String?
  var malNumEpisodes: Int?
  /// Seconds.
  var malAverageEpisodeDuration: Int?
  var malStartSeason: String?
  var malStartYear: Int?
  var malAiringStatus: String?
  var cover: URL?

  init(id: String, media: Media? = nil, anilistId: Int? = nil, malId: Int? = nil, listEntryId: Int? = nil, status: ListStatus, progress: Int, score: Double, repeatCount: Int, updatedAt: Date? = nil, startedAt: FuzzyDate? = nil, completedAt: FuzzyDate? = nil, isRewatching: Bool = false, title: String? = nil, alternativeTitles: [String] = [], malMediaType: String? = nil, malNumEpisodes: Int? = nil, malAverageEpisodeDuration: Int? = nil, malStartSeason: String? = nil, malStartYear: Int? = nil, malAiringStatus: String? = nil, cover: URL? = nil) {
    self.id = id
    self.media = media
    self.anilistId = anilistId
    self.malId = malId
    self.listEntryId = listEntryId
    self.status = status
    self.progress = progress
    self.score = score
    self.repeatCount = repeatCount
    self.updatedAt = updatedAt
    self.startedAt = startedAt
    self.completedAt = completedAt
    self.isRewatching = isRewatching
    self.title = title
    self.alternativeTitles = alternativeTitles
    self.malMediaType = malMediaType
    self.malNumEpisodes = malNumEpisodes
    self.malAverageEpisodeDuration = malAverageEpisodeDuration
    self.malStartSeason = malStartSeason
    self.malStartYear = malStartYear
    self.malAiringStatus = malAiringStatus
    self.cover = cover
  }

  var listEntry: ListEntry {
    ListEntry(status: status, progress: progress, score: score, repeatCount: repeatCount, updatedAt: updatedAt)
  }

  enum CodingKeys: String, CodingKey {
    case id, media, anilistId, malId, listEntryId, status, progress, score, repeatCount, updatedAt, startedAt
    case completedAt, isRewatching, title, alternativeTitles, malMediaType, malNumEpisodes, malAverageEpisodeDuration
    case malStartSeason, malStartYear, malAiringStatus, cover
  }

  static func fromAniList(_ media: Media, extras: MediaExtras) -> UserListItem? {
    guard let entry = media.listEntry else { return nil }
    return UserListItem(id: media.id, media: media, anilistId: media.anilistId, malId: media.malId, listEntryId: extras.listEntryId, status: entry.status, progress: entry.progress, score: entry.score ?? 0, repeatCount: entry.repeatCount ?? 0, updatedAt: entry.updatedAt, startedAt: extras.startedAt, completedAt: extras.completedAt, isRewatching: entry.status == .repeating, title: media.title.display(), alternativeTitles: media.title.all, cover: media.images.cover)
  }

  static func fromMAL(_ item: [String: Any]) -> UserListItem? {
    guard let node = item.dict("node"), let malId = node.int("id") else { return nil }
    let rawStatus = node.dict("my_list_status") ?? item.dict("list_status")
    let rewatching = rawStatus?.bool("is_rewatching") ?? false
    guard let listStatus = rawStatus, let status = MALStatusMap.fromMAL(listStatus.string("status"), rewatching: rewatching) else { return nil }
    let alternative = node.dict("alternative_titles")
    var titles: [String] = ServiceJSON.strings(alternative, "synonyms")
    if let english = alternative?.string("en"), !english.isEmpty { titles.append(english) }
    if let japanese = alternative?.string("ja"), !japanese.isEmpty { titles.append(japanese) }
    let season = node.dict("start_season")
    let picture = node.dict("main_picture")
    return UserListItem(id: "mal-\(malId)", malId: malId, status: status, progress: listStatus.int("num_episodes_watched") ?? 0, score: listStatus.double("score") ?? 0, repeatCount: listStatus.int("num_times_rewatched") ?? 0, updatedAt: ServiceDates.parse(listStatus.string("updated_at")), startedAt: FuzzyDate.parse(isoDay: listStatus.string("start_date")), completedAt: FuzzyDate.parse(isoDay: listStatus.string("finish_date")), isRewatching: rewatching, title: node.string("title"), alternativeTitles: titles, malMediaType: node.string("media_type"), malNumEpisodes: node.int("num_episodes"), malAverageEpisodeDuration: node.int("average_episode_duration"), malStartSeason: season?.string("season"), malStartYear: season?.int("year"), malAiringStatus: node.string("status"), cover: URL.lenient(picture?.string("large") ?? picture?.string("medium")))
  }
}

extension UserListItem {
  /// Tolerant decoding of the cached lists: only the id and the status are required.
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(String.self, forKey: .id),
      media: container.svcValue(Media.self, .media),
      anilistId: container.svcLossyInt(.anilistId),
      malId: container.svcLossyInt(.malId),
      listEntryId: container.svcLossyInt(.listEntryId),
      status: try container.decode(ListStatus.self, forKey: .status),
      progress: container.svcLossyInt(.progress) ?? 0,
      score: container.svcLossyDouble(.score) ?? 0,
      repeatCount: container.svcLossyInt(.repeatCount) ?? 0,
      updatedAt: container.svcValue(Date.self, .updatedAt),
      startedAt: container.svcValue(FuzzyDate.self, .startedAt),
      completedAt: container.svcValue(FuzzyDate.self, .completedAt),
      isRewatching: container.svcLossyBool(.isRewatching) ?? false,
      title: container.svcValue(String.self, .title),
      alternativeTitles: container.svcArray(String.self, .alternativeTitles),
      malMediaType: container.svcValue(String.self, .malMediaType),
      malNumEpisodes: container.svcLossyInt(.malNumEpisodes),
      malAverageEpisodeDuration: container.svcLossyInt(.malAverageEpisodeDuration),
      malStartSeason: container.svcValue(String.self, .malStartSeason),
      malStartYear: container.svcLossyInt(.malStartYear),
      malAiringStatus: container.svcValue(String.self, .malAiringStatus),
      cover: container.svcValue(URL.self, .cover)
    )
  }
}

/// The current user's lists.
struct UserLists: Codable, Hashable {
  var service: Viewer.Service
  var userId: Int
  var items: [UserListItem]
  var fetchedAt: Date

  func entries(_ statuses: Set<ListStatus>) -> [UserListItem] {
    items.filter { statuses.contains($0.status) }
  }
}

/// AniList list sorts that only exist on the user's own list (helper.js isUserSort).
enum UserListSorts {
  static let all: Set<String> = ["UPDATED_TIME_DESC", "STARTED_ON_DESC", "FINISHED_ON_DESC", "PROGRESS_DESC", "USER_SCORE_DESC"]

  static func isUserSort(_ sort: String?) -> Bool {
    guard let sort else { return false }
    return all.contains(sort)
  }
}

/// Local filters of getPaginatedMediaList (user list sections, Search page on a list section).
struct ListFilter: Hashable {
  var search: String?
  var genres: [String] = []
  var tags: [String] = []
  var season: String?
  var year: Int?
  var formats: [String] = []
  var formatsNot: [String] = []
  var status: [String] = []
  var statusNot: [String] = []
  var continueWatching: Bool = false
  /// hideSubs: only dubbed media (MAL-Dubs).
  var dubOnly: Bool = false
  var sort: String?
}

@Observable
@MainActor
final class MediaListService {
  static let shared = MediaListService()

  static var userSorts: Set<String> { UserListSorts.all }

  private(set) var lists: UserLists?
  private(set) var isLoading = false
  private(set) var revision = 0
  private(set) var lastError: String?

  @ObservationIgnored private var timerTask: Task<Void, Never>?
  @ObservationIgnored private var started = false
  /// Incremented by every local list change after a save / delete: a list download that started before it may
  /// predate it and must not overwrite it (see `refresh`).
  @ObservationIgnored private var saveCounter = 0
  /// Last answer (or failure) of a list download.
  @ObservationIgnored private var lastRefresh = Date.distantPast

  private init() {}

  var isAuthorized: Bool { AccountStore.shared.isAuthorized }
  var isAniList: Bool { AccountStore.shared.isAniList }
  var isMAL: Bool { AccountStore.shared.isMAL }

  static func isUserSort(_ sort: String?) -> Bool {
    UserListSorts.isUserSort(sort)
  }

  // MARK: - Loading

  /// Loads the cached lists, refreshes them, then refreshes every 15 minutes.
  func start() {
    guard !started else { return }
    started = true
    Task {
      await loadCached()
      await refresh()
    }
    timerTask = Task {
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 15 * 60 * 1_000_000_000)
        if Task.isCancelled { break }
        await refresh()
      }
    }
  }

  /// Back to the foreground: the 15 minute loop does not run while the app is suspended, and an episode may have been
  /// counted on another device meanwhile.
  func checkIfStale() {
    guard started, !isLoading, Date().timeIntervalSince(lastRefresh) > 5 * 60 else { return }
    Task { await refresh() }
  }

  /// Called after a login / profile switch / logout.
  func accountChanged() {
    lists = nil
    ServiceListOverlay.set(nil)
    revision += 1
    Task {
      await loadCached()
      await refresh()
    }
  }

  private var cacheKey: String? {
    guard let current = AccountStore.shared.current else { return nil }
    return "lists.v1." + current.id
  }

  private func loadCached() async {
    guard let key = cacheKey else { return }
    if let cached = await DiskCache.shared.get(key, as: UserLists.self, allowExpired: true), lists == nil {
      apply(cached)
    }
  }

  /// getUserLists of the active client.
  func refresh() async {
    guard let account = AccountStore.shared.current else {
      if lists != nil { apply(nil) }
      return
    }
    // Without a valid session AniList answers with public data, whose media carry no list entry: the list would look
    // empty and replace the saved one. The one on the device stays until the profile logs in again.
    if account.isAniList, !SessionToken.isAniListTokenUsable(account.token) {
      AppLog.warning(.library, "The AniList session has expired: the saved lists are kept as they are")
      return
    }
    isLoading = true
    defer {
      isLoading = false
      lastRefresh = Date()
    }
    // A list downloaded while an entry was saved may predate that save: it is downloaded again (up to twice)
    // instead of putting the old progress back.
    for _ in 0..<3 {
      let saves = saveCounter
      do {
        let items: [UserListItem]
        if account.isAniList {
          items = try await AniListService.shared.userLists(userId: account.viewer.id)
        } else {
          items = try await MyAnimeListService.shared.userLists(sort: "list_updated_at")
        }
        guard AccountStore.shared.current?.id == account.id else { return }
        // The session expired during this very request (see above).
        if account.isAniList, !SessionToken.isAniListTokenUsable(account.token) { return }
        if saveCounter != saves { continue }
        let fresh = UserLists(service: account.viewer.service, userId: account.viewer.id, items: Self.sort(items, by: "UPDATED_TIME_DESC"), fetchedAt: Date())
        AppLog.info(.library, "\(account.viewer.service.rawValue) lists loaded: \(items.count) titles")
        apply(fresh)
        lastError = nil
        if let key = cacheKey {
          await DiskCache.shared.set(key, fresh, ttl: 14 * 60)
        }
        // The changes still waiting for the connection are not in the answer.
        DownloadProgressQueue.shared.showWaitingChanges()
        return
      } catch {
        AppLog.failure(.library, "Loading the \(account.viewer.service.rawValue) lists", error)
        lastError = error.localizedDescription
        return
      }
    }
  }

  private func apply(_ value: UserLists?) {
    lists = value
    ServiceListOverlay.set(value)
    if value?.service == .myanimelist {
      MediaStore.shared.reapplyOverlay()
    }
    revision += 1
    HomeSectionsService.shared.listsChanged()
  }

  private func persist() {
    guard let key = cacheKey, let lists else { return }
    Task {
      await DiskCache.shared.set(key, lists, ttl: 14 * 60)
    }
  }

  // MARK: - Reads

  func item(for media: Media) -> UserListItem? {
    guard let lists else { return nil }
    if let id = media.anilistId, let item = lists.items.first(where: { $0.anilistId == id }) { return item }
    if lists.service == .myanimelist, let malId = media.malId { return lists.items.first { $0.malId == malId } }
    return nil
  }

  /// List entry of a media (store first, as mediaCache in the Svelte app). The movies and shows of TMDB have theirs
  /// in the library (LibraryStore).
  func entry(for media: Media) -> ListEntry? {
    if LibraryStore.isTrackable(media) { return LibraryLogic.listEntryOf(LibraryStore.shared.entry(of: media)) }
    if let stored = MediaStore.shared.media(media.id), let entry = stored.listEntry { return entry }
    // Also right after an offline profile switch, which clears the entries of the store.
    if let item = item(for: media) { return item.listEntry }
    return MediaStore.shared.media(media.id) == nil ? media.listEntry : nil
  }

  /// Helper.userLists: the items of some statuses, sorted by an AniList list sort.
  func items(_ statuses: [ListStatus], sort: String = "UPDATED_TIME_DESC") -> [UserListItem] {
    let selected = (lists?.items ?? []).filter { statuses.contains($0.status) }
    return Self.sort(selected, by: sort)
  }

  /// sortListEntries / MAL custom sorts: descending, empty values last (PROGRESS_DESC ascending distance).
  static func sort(_ items: [UserListItem], by sort: String) -> [UserListItem] {
    func value(_ item: UserListItem) -> Double {
      switch sort {
      case "STARTED_ON_DESC": return Double(item.startedAt?.sortValue ?? 0)
      case "FINISHED_ON_DESC": return Double(item.completedAt?.sortValue ?? 0)
      case "USER_SCORE_DESC": return item.score
      case "PROGRESS_DESC":
        if let media = item.media { return AnimeHelpers.progressSortValue(media) }
        if item.progress == 0 { return Double.infinity }
        let total = item.malNumEpisodes ?? 0
        if total == 0 { return -Double(item.progress) }
        let distance = total - item.progress
        return distance <= 0 ? -Double.infinity : Double(distance) + Double(item.progress) / 100_000
      default: return item.updatedAt?.timeIntervalSince1970 ?? 0
      }
    }
    if sort == "PROGRESS_DESC" {
      return items.sorted { value($0) < value($1) }
    }
    return items.sorted { lhs, rhs in
      let left = value(lhs)
      let right = value(rhs)
      if left == 0 && right != 0 { return false }
      if right == 0 && left != 0 { return true }
      return left > right
    }
  }

  // MARK: - Dates (getFuzzyDate)

  /// Started today when watching, completed today when completed; fixes start > completion.
  static func fuzzyDates(startedAt: FuzzyDate?, completedAt: FuzzyDate?, status: ListStatus) -> (startedAt: FuzzyDate?, completedAt: FuzzyDate?) {
    let today = FuzzyDate.from(Date())
    var started = (startedAt?.isComplete ?? false) ? startedAt : ((status == .current || status == .repeating) ? today : nil)
    var completed = (completedAt?.isComplete ?? false) ? completedAt : (status == .completed ? today : nil)
    if let start = started?.isoDay, let end = completed?.isoDay, start > end {
      completed = today
      started = FuzzyDate.from(Date().addingTimeInterval(-86400))
    }
    return (started, completed)
  }

  // MARK: - Mutations

  /// Scoring.svelte saveEntry: saves status / progress / score (0-10), with toasts and profile syncing.
  @discardableResult
  func save(_ media: Media, status: ListStatus, progress: Int, score: Double, repeatCount: Int? = nil) async -> Bool {
    // A Sora module result played as it is has no AniList / MyAnimeList entry.
    guard !media.isSoraResult else { return false }
    guard let account = AccountStore.shared.current else {
      ServiceMessages.shared.post(.error, "Failed to Update List", "You need to be logged in.")
      return false
    }
    let current = MediaStore.shared.media(media.id) ?? media
    let existing = entry(for: current)
    let repeatValue = repeatCount ?? existing?.repeatCount ?? 0
    // The editor shows the stored score rounded to 0-10: an untouched score is not sent back (85 would become 90),
    // nor an untouched rewatch count.
    let scoreChanged = score.rounded() != (existing?.score ?? 0).rounded()
    let repeatChanged = repeatValue != (existing?.repeatCount ?? 0)
    let maxEpisode = AnimeHelpers.maxEpisode(current)
    let description = describe(current, status: status, progress: progress, score: score)
    if existing?.status == status && existing?.progress == progress && !scoreChanged && !repeatChanged {
      ServiceMessages.shared.post(.warning, "No Changes to List", description)
      return false
    }
    let sentScore: Double? = scoreChanged ? score : nil
    let sentRepeat: Int? = repeatChanged ? repeatValue : nil
    let input = makeInput(current, status: status, progress: progress, score: sentScore, repeatCount: sentRepeat, account: account)
    switch await saveOrQueue(current, input: input, account: account, keepsProgress: existing?.progress == progress, keepsStatus: existing?.status == status) {
    case .saved:
      ServiceMessages.shared.dismiss(topic: Self.topic(current))
      ServiceMessages.shared.post(.success, "List Updated", description)
      await syncProfiles(current, status: status, progress: progress, score: sentScore, repeatCount: sentRepeat, delete: false, description: description, startedAt: input.startedAt, completedAt: input.completedAt)
      return true
    case .queued:
      ServiceMessages.shared.dismiss(topic: Self.topic(current))
      ServiceMessages.shared.post(.warning, Self.queuedTitle, "\(description)\n\(Self.queuedText(account))")
      return true
    case .refused:
      ServiceMessages.shared.post(.error, "Failed to Update List", description)
      return false
    }
  }

  /// Scoring.svelte deleteEntry.
  @discardableResult
  func delete(_ media: Media) async -> Bool {
    guard let account = AccountStore.shared.current else { return false }
    let current = MediaStore.shared.media(media.id) ?? media
    guard entry(for: current) != nil else { return false }
    let description = "\(AniListService.shared.title(current)) has been deleted from your list."
    ServiceMessages.shared.dismiss(topic: Self.topic(current))
    switch await deleteOrQueue(current, account: account) {
    case .saved:
      ServiceMessages.shared.post(.warning, "List Updated", description)
      await syncProfiles(current, status: .current, progress: 0, score: nil, repeatCount: nil, delete: true, description: description)
      return true
    case .queued:
      ServiceMessages.shared.post(.warning, Self.queuedTitle, "\(description)\n\(Self.queuedText(account))")
      return true
    case .refused:
      ServiceMessages.shared.post(.error, "Failed to Update List", description)
      return false
    }
  }

  /// anime.js setStatus: changes the status keeping the score / repeat count (neither is sent, no toast).
  @discardableResult
  func setStatus(_ status: ListStatus, media: Media, progress: Int? = nil) async -> Bool {
    guard !media.isSoraResult, let account = AccountStore.shared.current else { return false }
    let current = MediaStore.shared.media(media.id) ?? media
    let existing = entry(for: current)
    let input = makeInput(current, status: status, progress: progress ?? existing?.progress ?? 0, score: nil, repeatCount: nil, account: account)
    return await saveOrQueue(current, input: input, account: account) != .refused
  }

  /// "Mark as watched up to here" / "Mark as not watched from here" of the episode list: `progress` episodes watched,
  /// counted like the list (an episode 0 counts for one).
  func markProgress(_ media: Media, _ progress: Int) async {
    guard !media.isSoraResult, media.source == .anilist, let account = AccountStore.shared.current else { return }
    let current = MediaStore.shared.media(media.id) ?? media
    let before = snapshot(current)
    let maxEpisode = AnimeHelpers.maxEpisode(current)
    let target = maxEpisode > 0 ? min(max(progress, 0), maxEpisode) : max(progress, 0)
    // The real episode count: without one, the last aired episode of a running show does not complete it.
    let total = current.episodes ?? (current.status == .finished ? maxEpisode : 0)
    let plan = ListEditLogic.marked(before.entry, progress: target, episodes: total, released: current.status != .notYetReleased)
    var input = makeInput(current, status: plan.status, progress: target, score: nil, repeatCount: plan.repeatCount, account: account)
    if before.entry?.status == .completed, plan.status != .completed {
      input.completedAt = nil
      input.clearsDates = true
    }
    let description = describe(current, status: plan.status, progress: target, score: before.entry?.score ?? 0)
    switch await saveOrQueue(current, input: input, account: account) {
    case .saved:
      let sync = Task { @MainActor in
        await self.syncProfiles(current, status: input.status, progress: target, score: nil, repeatCount: input.repeatCount, delete: false, remembers: true, description: description, startedAt: input.startedAt, completedAt: input.completedAt, clearsDates: input.clearsDates)
      }
      let previous = before.entry.map {
        RemoteListEntry(status: $0.status, progress: $0.progress, repeatCount: $0.repeatCount ?? 0, startedAt: before.startedAt, completedAt: before.completedAt)
      }
      offerUndo(Applied(media: current, account: account, previous: previous, input: input, sync: sync), description)
    case .queued:
      offerUndo(queued: current, before: before, account: account, description)
    case .refused:
      ServiceMessages.shared.post(.error, "Failed to Update List", description)
    }
  }

  // MARK: Changes that wait for the connection

  /// Answer of the service to a change.
  enum SaveResult {
    case saved
    /// The service answered no: sending it again would not help.
    case refused
    /// No connection, server error, expired session: worth sending again.
    case unreachable
  }

  enum EditResult {
    case saved
    /// Shown on this device and sent later (DownloadProgressQueue).
    case queued
    case refused
  }

  /// Entry of a synced profile before an automatic update.
  struct SyncedEntry {
    var profile: AccountProfile
    var entry: RemoteListEntry?
  }

  static let queuedTitle = "Saved on This Device"

  static func queuedText(_ account: AccountProfile) -> String {
    if account.isAniList, !SessionToken.isAniListTokenUsable(account.token) {
      return "It will be sent to AniList once you log in again."
    }
    return "It will be sent to \(account.isAniList ? "AniList" : "MyAnimeList") when the connection is back."
  }

  /// Topic of the toasts about a title: a new one takes the place of the last "Undo".
  static func topic(_ media: Media) -> String { "list-\(media.id)" }

  /// "Title / Status / Episode / Your Score" of the toasts.
  private func describe(_ media: Media, status: ListStatus, progress: Int, score: Double) -> String {
    let maxEpisode = AnimeHelpers.maxEpisode(media)
    let rated = score != 0 ? "\nYour Score: \(Self.scoreText(score))" : ""
    return "Title: \(AniListService.shared.title(media))\nStatus: \(status.label)\nEpisode: \(progress) / \(maxEpisode > 0 ? String(maxEpisode) : "?")\(rated)"
  }

  func describe(_ media: Media, _ edit: ListEdit) -> String {
    describe(media, status: edit.status, progress: edit.progress, score: entry(for: media)?.score ?? 0)
  }

  /// Whether an error is an answer of the service about the change itself.
  private static func isRefusal(_ error: Error, _ account: AccountProfile) -> Bool {
    if account.isAniList, !SessionToken.isAniListTokenUsable(account.token) || ServiceNetworkMonitor.shared.isAniListDown { return false }
    guard ServiceNetworkMonitor.shared.isOnline else { return false }
    if case .api(_)? = error as? ServiceError { return true }
    if case .status(let code, _)? = error as? HTTPError { return code == 400 || code == 404 || code == 422 }
    return false
  }

  private static func edit(_ input: ListEntryInput) -> ListEdit {
    ListEdit(status: input.status, progress: input.progress, scoreRaw: input.scoreRaw, repeatCount: input.repeatCount, startedAt: input.startedAt, completedAt: input.completedAt, clearsDates: input.clearsDates)
  }

  /// Saves now, or shows the change here and keeps it for later. A title with changes already waiting gets this one
  /// after them, so that an older change is never sent last.
  private func saveOrQueue(_ media: Media, input: ListEntryInput, account: AccountProfile, keepsProgress: Bool = false, keepsStatus: Bool = false, isUndo: Bool = false) async -> EditResult {
    let queue = DownloadProgressQueue.shared
    if !queue.hasWaiting(media) {
      switch await performSave(media, input: input, account: account) {
      case .saved: return .saved
      case .refused: return .refused
      case .unreachable: break
      }
    }
    var edit = Self.edit(input)
    if keepsProgress { edit.keepsProgress = true }
    if keepsStatus { edit.keepsStatus = true }
    if isUndo { edit.skipsProfiles = true }
    queue.enqueue(media, edit: edit, account: account.id, before: snapshot(media))
    showLocally(media, edit, account: account)
    return .queued
  }

  private func deleteOrQueue(_ media: Media, account: AccountProfile, isUndo: Bool = false) async -> EditResult {
    let queue = DownloadProgressQueue.shared
    if !queue.hasWaiting(media) {
      switch await performDelete(media, account: account) {
      case .saved: return .saved
      case .refused: return .refused
      case .unreachable: break
      }
    }
    var edit = ListEdit.delete
    if isUndo { edit.skipsProfiles = true }
    queue.enqueue(media, edit: edit, account: account.id, before: snapshot(media))
    showLocally(media, .delete, account: account)
    return .queued
  }

  private func performDelete(_ media: Media, account: AccountProfile) async -> SaveResult {
    AppLog.info(.library, "Removing \(media.title.display()) from the \(account.viewer.service.rawValue) list")
    do {
      var removed = true
      if account.isAniList {
        var listEntryId = MediaStore.shared.extras(media.id)?.listEntryId ?? item(for: media)?.listEntryId
        // Not known here (removed on this device while offline): asked, nothing to do when it is already gone.
        if listEntryId == nil, let mediaId = media.anilistId {
          listEntryId = try await AniListService.shared.listEntry(mediaId: mediaId, token: account.token)?.id
        }
        if let listEntryId {
          removed = try await AniListService.shared.deleteEntry(listEntryId: listEntryId, token: account.token)
        }
      } else if let malId = media.malId {
        removed = try await MyAnimeListService.shared.deleteEntry(malId: malId, profile: account)
      } else {
        return .refused
      }
      guard removed else { return .refused }
    } catch {
      AppLog.failure(.library, "Removing \(media.id) from the list", error)
      return Self.isRefusal(error, account) ? .refused : .unreachable
    }
    guard AccountStore.shared.current?.id == account.id else { return .saved }
    MediaStore.shared.setListEntry(media.id, entry: nil)
    removeLocal(media)
    if account.viewer.service == .myanimelist { scheduleMALRefresh() }
    return .saved
  }

  /// Sends a change that waited (DownloadProgressQueue), without toast.
  func send(_ media: Media, _ edit: ListEdit, account: AccountProfile) async -> SaveResult {
    if edit.isDelete {
      let result = await performDelete(media, account: account)
      if result == .saved, edit.skipsProfiles != true {
        await syncProfiles(media, status: .current, progress: 0, score: nil, repeatCount: nil, delete: true, description: AniListService.shared.title(media))
      }
      return result
    }
    var edit = edit
    if edit.keepsProgress == true || edit.keepsStatus == true {
      // Another device may have moved on: only what the user changed here is replaced.
      do {
        if let theirs = try await remoteEntry(media, profile: account) {
          if edit.keepsProgress == true, theirs.progress != edit.progress {
            AppLog.info(.library, "\(media.id) is at episode \(theirs.progress) on the service: kept")
            edit.progress = theirs.progress
          }
          if edit.keepsStatus == true, theirs.status != edit.status {
            edit.status = theirs.status
            edit.startedAt = theirs.startedAt
            edit.completedAt = theirs.completedAt
          }
        }
      } catch {
        AppLog.failure(.library, "Reading the entry of \(media.id) before its change", error, level: .warning)
        return .unreachable
      }
    }
    let input = ListEntryInput(anilistId: media.anilistId, malId: media.malId, status: edit.status, progress: edit.progress, scoreRaw: edit.scoreRaw, repeatCount: edit.repeatCount, startedAt: edit.startedAt, completedAt: edit.completedAt, clearsDates: edit.clearsDates)
    let result = await performSave(media, input: input, account: account)
    if result == .saved, edit.skipsProfiles != true {
      let score = edit.scoreRaw.map { account.isAniList ? Double($0) / 10 : Double($0) }
      await syncProfiles(media, status: edit.status, progress: edit.progress, score: score, repeatCount: edit.repeatCount, delete: false, description: describe(media, edit), startedAt: edit.startedAt, completedAt: edit.completedAt, clearsDates: edit.clearsDates)
    }
    return result
  }

  /// Shows a waiting change in the lists of this device.
  func showLocally(_ media: Media, _ edit: ListEdit, account: AccountProfile) {
    guard AccountStore.shared.current?.id == account.id else { return }
    if edit.isDelete {
      MediaStore.shared.setListEntry(media.id, entry: nil)
      removeLocal(media)
      return
    }
    let previous = entry(for: media)
    let score = edit.scoreRaw.map { account.isAniList ? Double($0) / 10 : Double($0) } ?? previous?.score
    let shown = ListEntry(status: edit.status, progress: edit.progress, score: score, repeatCount: edit.repeatCount ?? previous?.repeatCount, updatedAt: Date())
    MediaStore.shared.setListEntry(media.id, entry: shown) { extras in
      extras.startedAt = edit.startedAt
      extras.completedAt = edit.completedAt
    }
    updateLocal(media, entry: shown, listEntryId: nil, startedAt: edit.startedAt, completedAt: edit.completedAt)
  }

  /// What this device shows for a title, to put it back when a waiting change is undone.
  struct LocalSnapshot: Codable {
    var entry: ListEntry?
    var listEntryId: Int?
    var startedAt: FuzzyDate?
    var completedAt: FuzzyDate?
    var item: UserListItem?
  }

  func snapshot(_ media: Media) -> LocalSnapshot {
    let extras = MediaStore.shared.extras(for: media)
    let item = item(for: media)
    return LocalSnapshot(entry: entry(for: media), listEntryId: extras.listEntryId, startedAt: extras.startedAt ?? item?.startedAt, completedAt: extras.completedAt ?? item?.completedAt, item: item)
  }

  func restore(_ media: Media, _ before: LocalSnapshot) {
    MediaStore.shared.setListEntry(media.id, entry: before.entry) { extras in
      extras.listEntryId = before.listEntryId
      extras.startedAt = before.startedAt
      extras.completedAt = before.completedAt
    }
    removeLocal(media)
    guard let item = before.item, var current = lists else { return }
    current.items.insert(item, at: 0)
    apply(current)
    persist()
  }

  // MARK: Undo

  /// A change that was sent, with what is needed to take it back.
  private struct Applied {
    var media: Media
    var account: AccountProfile
    /// The entry before it, nil when the title was not on the list.
    var previous: RemoteListEntry?
    var input: ListEntryInput
    /// The entries the synced profiles had.
    var sync: Task<[SyncedEntry], Never>
  }

  private func offerUndo(_ applied: Applied, _ description: String) {
    ServiceMessages.shared.post(.success, "List Updated", description, actionLabel: "Undo", topic: Self.topic(applied.media)) {
      Task { @MainActor in await MediaListService.shared.undo(applied) }
    }
  }

  /// Same for a change that waits for the connection: taken out of the queue, nothing is sent.
  /// `episode`: the one watched, whose scrobbles may wait too.
  func offerUndo(queued media: Media, before: LocalSnapshot, account: AccountProfile, episode: Int? = nil, _ description: String) {
    let key = DownloadProgressQueue.shared.lastKey(media)
    ServiceMessages.shared.post(.warning, Self.queuedTitle, "\(description)\n\(Self.queuedText(account))", actionLabel: "Undo", topic: Self.topic(media)) {
      guard AccountStore.shared.current?.id == account.id, let key, DownloadProgressQueue.shared.remove(key) else {
        ServiceMessages.shared.post(.warning, "Too Late to Undo", "The change was sent meanwhile. You can still edit it in the list editor.")
        return
      }
      if let episode { ScrobbleQueue.shared.withdraw(mediaKey: media.id, episode: episode) }
      MediaListService.shared.restore(media, before)
      ServiceMessages.shared.post(.success, "Change Undone", AniListService.shared.title(media))
    }
  }

  private func undo(_ applied: Applied) async {
    let media = applied.media
    let title = AniListService.shared.title(media)
    let now = entry(for: media)
    guard AccountStore.shared.current?.id == applied.account.id, now?.status == applied.input.status, now?.progress == applied.input.progress else {
      ServiceMessages.shared.post(.warning, "Too Late to Undo", "\(title) changed meanwhile. You can still edit it in the list editor.")
      return
    }
    // The synced profiles first get the change, then its undo.
    let synced = await applied.sync.value
    let result: EditResult
    if let previous = applied.previous {
      result = await saveOrQueue(media, input: Self.input(media, previous), account: applied.account, isUndo: true)
    } else {
      result = await deleteOrQueue(media, account: applied.account, isUndo: true)
    }
    if result == .refused {
      ServiceMessages.shared.post(.error, "Failed to Undo", title)
      return
    }
    for change in synced { await undoSynced(media, change) }
    ServiceMessages.shared.post(.success, "Change Undone", title)
  }

  private static func input(_ media: Media, _ entry: RemoteListEntry) -> ListEntryInput {
    ListEntryInput(anilistId: media.anilistId, malId: media.malId, status: entry.status, progress: entry.progress, scoreRaw: nil, repeatCount: entry.repeatCount, startedAt: entry.startedAt, completedAt: entry.completedAt, clearsDates: true)
  }

  /// Puts the entry of a synced profile back.
  private func undoSynced(_ media: Media, _ change: SyncedEntry) async {
    let profile = change.profile
    do {
      if let previous = change.entry {
        let input = Self.input(media, previous)
        if profile.isAniList {
          _ = try await AniListService.shared.saveEntry(input, token: profile.token)
        } else if let malId = media.malId {
          _ = try await MyAnimeListService.shared.saveEntry(malId: malId, input: input, profile: profile)
        }
      } else if profile.isAniList {
        guard let mediaId = media.anilistId, let id = try await AniListService.shared.listEntry(mediaId: mediaId, token: profile.token)?.id else { return }
        _ = try await AniListService.shared.deleteEntry(listEntryId: id, token: profile.token)
      } else if let malId = media.malId {
        _ = try await MyAnimeListService.shared.deleteEntry(malId: malId, profile: profile)
      }
    } catch {
      AppLog.failure(.library, "Undoing the change of a synced profile", error)
      ServiceMessages.shared.post(.error, "Failed to Undo for \(profile.viewer.name)", AniListService.shared.title(media))
    }
  }

  // MARK: Progress after watching

  enum WatchMode {
    /// Right after the episode.
    case live
    /// Sent from the queue: no toast (the queue posts one for all of them).
    case replay
    /// Only works out what changes, for an update that has to wait its turn.
    case plan
  }

  enum WatchResult {
    /// Saved, or nothing to change.
    case done
    /// To send later. `ListEdit`: what to show meanwhile, nil when it is not known.
    case unsent(ListEdit?)
    case refused
  }

  /// Helper.updateEntry: automatic progress update after an episode was watched (playerAutocomplete). The score is
  /// never sent (it is read rounded), so it never changes here.
  func updateAfterWatching(_ media: Media, episode: Int, mode: WatchMode = .live) async -> WatchResult {
    // Nothing to update for a Sora module result played as it is.
    guard !media.isSoraResult, let account = AccountStore.shared.current, media.source == .anilist,
          let anilistId = media.anilistId else { return .done }
    let online = ServiceNetworkMonitor.shared.isOnline
    let cached = await AniListService.shared.requestMedia(id: anilistId) ?? media
    if cached.status == .cancelled { return .done }
    if !account.isAniList, cached.malId == nil {
      AppLog.warning(.library, "\(cached.title.display()) has no MyAnimeList id: its progress can't be saved there")
      return .done
    }
    let zeroEpisode = await AnimeHelpers.hasZeroEpisode(cached) != nil
    let singleEpisode = ((cached.episodes == nil && episode == 1) || (cached.format == .movie && cached.episodes == 1)) ? 1 : 0
    let watched = episode != 0 ? episode : singleEpisode
    let videoEpisode = watched + (zeroEpisode ? 1 : 0)
    let maxEpisode = AnimeHelpers.maxEpisode(cached)
    let mediaEpisode = maxEpisode > 0 ? maxEpisode : singleEpisode
    guard videoEpisode > 0, mediaEpisode > 0, videoEpisode <= mediaEpisode else {
      // Offline, the title or its episode 0 may only not be known yet.
      return online ? .done : .unsent(nil)
    }
    // The entry may have moved on another device since the list was loaded: the service's own copy decides, so its
    // progress is never lowered.
    let local = entry(for: cached)
    var remote: RemoteListEntry?
    var isRead = false
    if mode != .plan, online, !account.isAniList || SessionToken.isAniListTokenUsable(account.token) {
      do {
        remote = try await remoteEntry(cached, profile: account)
        isRead = true
      } catch {
        AppLog.failure(.library, "Reading the entry of \(cached.id) before its update", error, level: .warning)
      }
    }
    guard AccountStore.shared.current?.id == account.id else { return .unsent(nil) }
    guard isRead else {
      // This device already shows the change of a waiting update: it can't tell whether it was sent.
      if mode == .replay { return .unsent(nil) }
      guard let plan = Self.watchPlan(local, episode: videoEpisode, of: mediaEpisode, single: singleEpisode == 1, media: cached) else { return .done }
      return .unsent(Self.edit(makeInput(cached, status: plan.status, progress: videoEpisode, score: nil, repeatCount: plan.repeatCount, account: account)))
    }
    let existing = remote.map {
      ListEntry(status: $0.status, progress: $0.progress, score: local?.score, repeatCount: $0.repeatCount, updatedAt: local?.updatedAt)
    }
    if mode == .live, existing?.progress != local?.progress || existing?.status != local?.status {
      AppLog.info(.library, "\(cached.title.display()) changed on another device: episode \(existing?.progress ?? 0) there, \(local?.progress ?? 0) here")
      Task { await refresh() }
    }
    guard let plan = Self.watchPlan(existing, episode: videoEpisode, of: mediaEpisode, single: singleEpisode == 1, media: cached) else { return .done }
    let input = makeInput(cached, status: plan.status, progress: videoEpisode, score: nil, repeatCount: plan.repeatCount, account: account)
    let description = describe(cached, status: plan.status, progress: videoEpisode, score: existing?.score ?? 0)
    switch await performSave(cached, input: input, account: account) {
    case .saved: break
    case .refused: return .refused
    case .unreachable: return .unsent(mode == .replay ? nil : Self.edit(input))
    }
    let sync = Task { @MainActor in
      await self.syncProfiles(cached, status: plan.status, progress: videoEpisode, score: nil, repeatCount: nil, delete: false, automatic: true, description: description, startedAt: input.startedAt, completedAt: input.completedAt)
    }
    if mode == .live {
      offerUndo(Applied(media: cached, account: account, previous: remote, input: input, sync: sync), description)
    }
    _ = await sync.value
    return .done
  }

  /// What a watched episode changes, nil when nothing: already there or further.
  private static func watchPlan(_ existing: ListEntry?, episode: Int, of episodes: Int, single: Bool, media: Media) -> (status: ListStatus, repeatCount: Int?)? {
    if let progress = existing?.progress {
      if progress > episode { return nil }
      if progress == episode && episode != episodes && !single { return nil }
    }
    var status: ListStatus = existing?.status == .repeating ? .repeating : .current
    var repeatCount: Int?
    if episode == episodes && media.status != .notYetReleased {
      status = .completed
      if existing?.status == .repeating { repeatCount = (existing?.repeatCount ?? 0) + 1 }
    }
    guard existing?.status != status || existing?.progress != episode || repeatCount != nil else { return nil }
    return (status, repeatCount)
  }

  /// playMedia: episode to start from (continues after the progress, zero episode aware).
  /// A completed entry is switched to Rewatching with progress 0.
  /// `restart`: false only asks, a completed entry is not touched.
  func startEpisode(for media: Media, restart: Bool = true) async -> Int {
    guard media.source == .anilist else { return 1 }
    let current = MediaStore.shared.media(media.id) ?? media
    let zeroEpisode = await AnimeHelpers.hasZeroEpisode(current) != nil
    var episode = zeroEpisode ? 0 : 1
    if let existing = entry(for: current), existing.progress > 0 {
      if existing.status == .completed {
        if restart { await setStatus(.repeating, media: current, progress: 0) }
      } else {
        let next = existing.progress + (zeroEpisode ? 0 : 1)
        let playable = AnimeHelpers.maxEpisode(current, playable: true)
        episode = min(playable > 0 ? playable : next, next)
      }
    }
    return episode
  }

  private static func scoreText(_ score: Double) -> String {
    score.rounded() == score ? String(Int(score)) : String(score)
  }

  /// Score of a list mutation: AniList scoreRaw (0-100) or MyAnimeList 0-10, from a 0-10 score.
  private static func rawScore(_ score: Double, aniList: Bool) -> Int {
    aniList ? Int((score * 10).rounded()) : Int(score.rounded())
  }

  /// `score` (0-10) and `repeatCount` are only sent when given: nil keeps the stored values.
  private func makeInput(_ media: Media, status: ListStatus, progress: Int, score: Double?, repeatCount: Int?, account: AccountProfile) -> ListEntryInput {
    let extras = MediaStore.shared.extras(for: media)
    let dates = Self.fuzzyDates(startedAt: extras.startedAt ?? item(for: media)?.startedAt, completedAt: extras.completedAt ?? item(for: media)?.completedAt, status: status)
    let raw = score.map { Self.rawScore($0, aniList: account.isAniList) }
    return ListEntryInput(anilistId: media.anilistId, malId: media.malId, status: status, progress: progress, scoreRaw: raw, repeatCount: repeatCount, startedAt: dates.startedAt, completedAt: dates.completedAt)
  }

  /// Helper.entry for the current account; updates the store and the local lists (only after a successful save).
  private func performSave(_ media: Media, input: ListEntryInput, account: AccountProfile) async -> SaveResult {
    AppLog.info(.library, "Saving \(media.title.display()) on \(account.viewer.service.rawValue): \(input.status.rawValue), episode \(input.progress)")
    do {
      if account.isAniList {
        let saved = try await AniListService.shared.saveEntry(input, token: account.token)
        // Another profile was chosen meanwhile: saved for the right one, but not to show in this one's list.
        guard AccountStore.shared.current?.id == account.id else { return .saved }
        MediaStore.shared.setListEntry(media.id, entry: saved.listEntry) { extras in
          extras.listEntryId = saved.id ?? extras.listEntryId
          extras.startedAt = saved.startedAt
          extras.completedAt = saved.completedAt
        }
        updateLocal(media, entry: saved.listEntry, listEntryId: saved.id, startedAt: saved.startedAt, completedAt: saved.completedAt)
      } else {
        guard let malId = media.malId else { return .refused }
        let previous = entry(for: media)
        let ok = try await MyAnimeListService.shared.saveEntry(malId: malId, input: input, profile: account)
        guard ok else { return .refused }
        guard AccountStore.shared.current?.id == account.id else { return .saved }
        // Fields left out of the request kept their stored values.
        let score = input.scoreRaw.map { Double($0) } ?? previous?.score
        let repeatCount = input.repeatCount ?? previous?.repeatCount
        let entry = ListEntry(status: input.status, progress: input.progress, score: score, repeatCount: repeatCount, updatedAt: Date())
        MediaStore.shared.setListEntry(media.id, entry: entry) { extras in
          extras.startedAt = input.startedAt
          extras.completedAt = input.completedAt
        }
        updateLocal(media, entry: entry, listEntryId: nil, startedAt: input.startedAt, completedAt: input.completedAt)
        scheduleMALRefresh()
      }
      AppNotificationsService.shared.markRead(mediaId: media.anilistId, episode: input.progress, episodes: media.episodes)
      return .saved
    } catch {
      AppLog.failure(.library, "Saving the list entry of \(media.id)", error)
      lastError = error.localizedDescription
      return Self.isRefusal(error, account) ? .refused : .unreachable
    }
  }

  /// Syncs a change to the other profiles whose "Sync List Entries" switch is on. The entry's dates are the
  /// ones sent for the current account (Scoring.svelte / helper.js `...variables`), so a synced profile keeps
  /// the real start / completion dates instead of getting today. `score` / `repeatCount` nil are not sent.
  /// `automatic` (progress after watching): each profile's own entry is read first and never lowered. Returns what those
  /// entries were (automatic updates, and `remembers`), for the undo.
  @discardableResult
  private func syncProfiles(_ media: Media, status: ListStatus, progress: Int, score: Double?, repeatCount: Int?, delete: Bool, automatic: Bool = false, remembers: Bool = false, description: String, startedAt: FuzzyDate? = nil, completedAt: FuzzyDate? = nil, clearsDates: Bool = false) async -> [SyncedEntry] {
    var replaced: [SyncedEntry] = []
    let store = AccountStore.shared
    let targets = store.others.filter { store.syncIds.contains($0.viewer.id) && !$0.reauth }
    for profile in targets {
      var success = false
      var before: SyncedEntry?
      do {
        if delete {
          if profile.isAniList {
            // That profile's entry of this media only (not its whole list).
            guard let mediaId = media.anilistId else { continue }
            if let listEntryId = try await AniListService.shared.listEntry(mediaId: mediaId, token: profile.token)?.id {
              success = try await AniListService.shared.deleteEntry(listEntryId: listEntryId, token: profile.token)
            } else {
              continue
            }
          } else if let malId = media.malId {
            success = try await MyAnimeListService.shared.deleteEntry(malId: malId, profile: profile)
          }
        } else {
          var targetStatus = status
          var targetRepeat = repeatCount
          var dates = Self.fuzzyDates(startedAt: startedAt, completedAt: completedAt, status: status)
          if automatic {
            let theirs = try await remoteEntry(media, profile: profile)
            guard let plan = Self.automaticSync(theirs, status: status, progress: progress) else { continue }
            before = SyncedEntry(profile: profile, entry: theirs)
            targetStatus = plan.status
            targetRepeat = plan.repeatCount
            if let theirs {
              dates = Self.fuzzyDates(startedAt: theirs.startedAt, completedAt: theirs.completedAt, status: plan.status)
            } else {
              dates = Self.fuzzyDates(startedAt: nil, completedAt: nil, status: plan.status)
            }
          }
          if remembers { before = SyncedEntry(profile: profile, entry: try await remoteEntry(media, profile: profile)) }
          let raw = score.map { Self.rawScore($0, aniList: profile.isAniList) }
          if profile.isAniList {
            let input = ListEntryInput(anilistId: media.anilistId, malId: media.malId, status: targetStatus, progress: progress, scoreRaw: raw, repeatCount: targetRepeat, startedAt: dates.startedAt, completedAt: dates.completedAt, clearsDates: clearsDates)
            _ = try await AniListService.shared.saveEntry(input, token: profile.token)
            success = true
          } else if let malId = media.malId {
            let input = ListEntryInput(anilistId: media.anilistId, malId: malId, status: targetStatus, progress: progress, scoreRaw: raw, repeatCount: targetRepeat, startedAt: dates.startedAt, completedAt: dates.completedAt)
            success = try await MyAnimeListService.shared.saveEntry(malId: malId, input: input, profile: profile)
          }
        }
      } catch {
        AppLog.failure(.library, "Saving the list entry of a synced profile", error)
        success = false
      }
      if !success {
        let service = profile.isAniList ? "AniList" : "MyAnimeList"
        ServiceMessages.shared.post(.error, "Failed to Update List for \(profile.viewer.name) (\(service))", description)
      } else if let before {
        replaced.append(before)
      }
    }
    return replaced
  }

  /// List entry of `media` on another profile (nil: not on its list). Throws when it could not be read.
  private func remoteEntry(_ media: Media, profile: AccountProfile) async throws -> RemoteListEntry? {
    if profile.isAniList {
      guard let id = media.anilistId else { throw ServiceError.api("This title has no AniList id.") }
      return try await AniListService.shared.listEntry(mediaId: id, token: profile.token)
    }
    guard let malId = media.malId else { throw ServiceError.api("This title has no MyAnimeList id.") }
    guard let item = try await MyAnimeListService.shared.listStatus(malId: malId, profile: profile) else { return nil }
    return RemoteListEntry(status: item.status, progress: item.progress, repeatCount: item.repeatCount, startedAt: item.startedAt, completedAt: item.completedAt)
  }

  /// What an automatic progress update (`status` at episode `progress` on the current profile) changes on another
  /// profile's entry, nil when nothing: that entry is already there or ahead (further episode, or completed while this
  /// one is still watching), so it is never lowered. A rewatch of this profile is a first watch on a profile that never
  /// finished it, and completing it counts a rewatch only on a profile that was rewatching too.
  static func automaticSync(_ theirs: RemoteListEntry?, status: ListStatus, progress: Int) -> (status: ListStatus, repeatCount: Int?)? {
    guard let theirs else {
      return (status == .repeating ? .current : status, nil)
    }
    if theirs.progress > progress { return nil }
    if theirs.status == .completed && status != .completed { return nil }
    if theirs.progress == progress && (theirs.status == status || (theirs.status == .repeating && status == .current)) { return nil }
    switch status {
    case .completed:
      return (.completed, theirs.status == .repeating ? theirs.repeatCount + 1 : nil)
    case .current, .repeating:
      return (theirs.status == .repeating ? .repeating : .current, nil)
    default:
      return (status, nil)
    }
  }

  private func updateLocal(_ media: Media, entry: ListEntry, listEntryId: Int?, startedAt: FuzzyDate?, completedAt: FuzzyDate?) {
    saveCounter += 1
    guard var current = lists else { return }
    let previous = item(for: media)
    current.items.removeAll { candidate in
      (media.anilistId != nil && candidate.anilistId == media.anilistId) || (current.service == .myanimelist && media.malId != nil && candidate.malId == media.malId)
    }
    var updatedMedia = MediaStore.shared.media(media.id) ?? media
    updatedMedia.listEntry = entry
    let newItem = UserListItem(id: current.service == .anilist ? media.id : "mal-\(media.malId ?? 0)", media: current.service == .anilist ? updatedMedia : nil, anilistId: media.anilistId, malId: media.malId, listEntryId: listEntryId ?? previous?.listEntryId, status: entry.status, progress: entry.progress, score: entry.score ?? 0, repeatCount: entry.repeatCount ?? 0, updatedAt: entry.updatedAt ?? Date(), startedAt: startedAt, completedAt: completedAt, isRewatching: entry.status == .repeating, title: previous?.title ?? media.title.display(), alternativeTitles: previous?.alternativeTitles ?? media.title.all, malMediaType: previous?.malMediaType, malNumEpisodes: previous?.malNumEpisodes ?? media.episodes, malAverageEpisodeDuration: previous?.malAverageEpisodeDuration, malStartSeason: previous?.malStartSeason, malStartYear: previous?.malStartYear, malAiringStatus: previous?.malAiringStatus, cover: previous?.cover ?? media.images.cover)
    current.items.insert(newItem, at: 0)
    apply(current)
    persist()
  }

  private func removeLocal(_ media: Media) {
    saveCounter += 1
    guard var current = lists else { return }
    current.items.removeAll { candidate in
      (media.anilistId != nil && candidate.anilistId == media.anilistId) || (current.service == .myanimelist && media.malId != nil && candidate.malId == media.malId)
    }
    apply(current)
    persist()
  }

  /// myanimelist.js refetches the whole list after every change.
  private func scheduleMALRefresh() {
    Task {
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      await refresh()
    }
  }

  // MARK: - Pagination (getPaginatedMediaList)

  /// Filters list items locally, then pages them (user sorts) or resolves them through an AniList id search.
  func paginatedMedia(page: Int, perPage: Int, filter: ListFilter, items: [UserListItem]) async throws -> MediaPage {
    var dubbed: Set<Int> = []
    if filter.dubOnly {
      dubbed = Set(await MALDubsService.shared.lists().dubbed)
    }
    let userSort = Self.isUserSort(filter.sort)
    if lists?.service != .myanimelist {
      let medias = items.compactMap { $0.media }.map { MediaStore.shared.media($0.id) ?? $0 }.filter { Self.matches($0, filter: filter, dubbed: dubbed) }
      if medias.isEmpty { return MediaPage.empty }
      if userSort {
        let start = max(0, (page - 1) * perPage)
        let end = min(medias.count, start + perPage)
        return MediaPage(items: start < end ? Array(medias[start..<end]) : [], hasNextPage: medias.count > start + perPage)
      }
      var variables = Self.searchVariables(filter, includeFormat: true)
      variables.page = page
      variables.perPage = perPage
      variables.id = medias.compactMap { $0.anilistId }
      return try await AniListService.shared.searchIDs(variables)
    }
    let ids = items.filter { Self.matchesMAL($0, filter: filter, dubbed: dubbed) }.compactMap { $0.malId }
    if ids.isEmpty { return MediaPage.empty }
    if userSort {
      let start = max(0, (page - 1) * perPage)
      let end = min(ids.count, start + perPage)
      let paginated = start < end ? Array(ids[start..<end]) : []
      if paginated.isEmpty { return MediaPage.empty }
      var variables = Self.searchVariables(filter, includeFormat: false)
      variables.sort = nil
      variables.page = 1
      variables.perPage = perPage
      variables.idMal = paginated
      let result = try await AniListService.shared.searchIDs(variables)
      let order = Dictionary(paginated.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
      let sorted = result.items.sorted { (order[$0.malId ?? -1] ?? Int.max) < (order[$1.malId ?? -1] ?? Int.max) }
      return MediaPage(items: sorted, hasNextPage: ids.count > end)
    }
    var variables = Self.searchVariables(filter, includeFormat: true)
    variables.page = page
    variables.perPage = perPage
    variables.idMal = ids
    return try await AniListService.shared.searchIDs(variables)
  }

  private static func searchVariables(_ filter: ListFilter, includeFormat: Bool) -> AniListVariables {
    var variables = AniListVariables()
    variables.sort = isUserSort(filter.sort) ? nil : filter.sort
    variables.search = filter.search
    variables.season = filter.season
    variables.year = filter.year
    if !filter.genres.isEmpty { variables.genre = filter.genres }
    if !filter.tags.isEmpty { variables.tag = filter.tags }
    if includeFormat && !filter.formats.isEmpty { variables.format = filter.formats }
    if !filter.status.isEmpty { variables.status = filter.status }
    return variables
  }

  private static func matches(_ media: Media, filter: ListFilter, dubbed: Set<Int>) -> Bool {
    if filter.dubOnly && !dubbed.contains(media.malId ?? -1) { return false }
    if !ServiceText.matchKeys(media.title.all, phrase: filter.search) { return false }
    let genres = Set(media.genres.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    if !filter.genres.allSatisfy({ genres.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }) { return false }
    let tags = Set(media.tags.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    if !filter.tags.allSatisfy({ tags.contains($0.trimmingCharacters(in: .whitespaces).lowercased()) }) { return false }
    if let season = filter.season, media.season?.rawValue != season { return false }
    if let year = filter.year, media.seasonYear != year { return false }
    if !filter.formats.isEmpty && !filter.formats.contains(media.format.rawValue) { return false }
    if filter.formatsNot.contains(media.format.rawValue) { return false }
    if !filter.status.isEmpty && !filter.status.contains(media.status.rawValue) { return false }
    if filter.statusNot.contains(media.status.rawValue) { return false }
    if filter.continueWatching {
      if media.status == .finished { return true }
      guard let progress = media.listEntry?.progress else { return false }
      // Episodes out: the one before the next airing, or the stored next airing itself once its time has passed.
      // Without a next airing (hiatus, AniList not updated yet) the last aired one, so the show is not dropped.
      let aired: Int
      if let next = media.nextAiring {
        aired = next.airingAt > Date() ? next.episode - 1 : next.episode
      } else {
        aired = AnimeHelpers.maxEpisode(media, playable: true)
      }
      return progress < aired
    }
    return true
  }

  /// MyAnimeList node filters (TV_SHORT = TV episodes under 20 minutes).
  private static func matchesMAL(_ item: UserListItem, filter: ListFilter, dubbed: Set<Int>) -> Bool {
    if filter.dubOnly && !dubbed.contains(item.malId ?? -1) { return false }
    if !ServiceText.matchKeys([item.title ?? ""] + item.alternativeTitles, phrase: filter.search) { return false }
    if let season = filter.season, season.lowercased() != item.malStartSeason?.lowercased() { return false }
    if let year = filter.year, year != item.malStartYear { return false }
    let type = (item.malMediaType ?? "").uppercased()
    let duration = item.malAverageEpisodeDuration ?? 0
    func formatMatches(_ formats: [String]) -> Bool {
      let included = formats.contains(type) || (formats.contains("TV_SHORT") && type == "TV" && duration < 1200)
      let longEnough = !formats.contains("TV") || formats.contains("TV_SHORT") || duration >= 1200
      return included && longEnough
    }
    if !filter.formats.isEmpty && !formatMatches(filter.formats) { return false }
    if !filter.formatsNot.isEmpty && formatMatches(filter.formatsNot) { return false }
    let airing = MALStatusMap.airing(item.malAiringStatus)?.rawValue
    if !filter.status.isEmpty && !filter.status.contains(airing ?? "") { return false }
    if let airing, filter.statusNot.contains(airing) { return false }
    return true
  }
}
