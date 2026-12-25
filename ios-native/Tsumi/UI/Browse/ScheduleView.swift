import SwiftUI
import Observation

// routes/SchedulePage.svelte: airing schedule of the week (sub or dub schedule, plus western shows on the
// air), with the SearchBar filters it keeps (source, title, genres / tags, formats, hide / show my anime,
// dubbed audio), persisted as lastSchedule. Entries are grouped by day with their time and countdown.

@MainActor
@Observable
final class BrowseScheduleModel {
  enum Phase: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
  }

  struct RunKey: Equatable {
    var filters: BrowseSearchFilters
    var generation: Int
    /// "Hide / Show My Anime" depend on the profile.
    var account: String?
  }

  struct Day: Identifiable {
    var id: Date { date }
    let date: Date
    let title: String
    let items: [AiringEpisode]
  }

  static let storageKey = "tsumi.browse.lastSchedule"

  var filters: BrowseSearchFilters
  private(set) var entries: [AiringEpisode] = []
  private(set) var phase: Phase = .idle
  private(set) var hasNextPage = false
  private(set) var isLoadingMore = false
  private(set) var page = 0
  private var generation = 0
  @ObservationIgnored private var lastRunKey: RunKey? = nil
  @ObservationIgnored private var loadedAt: Date? = nil
  @ObservationIgnored private var token = 0

  let context: BrowseFilterContext = {
    var context = BrowseFilterContext()
    context.isSchedule = true
    return context
  }()

  init() {
    filters = BrowseSearchFilters.load(key: Self.storageKey, fallback: BrowseSearchFilters.scheduleDefault)
  }

  var runKey: RunKey {
    RunKey(filters: filters, generation: generation, account: AccountStore.shared.current?.id)
  }

  var badges: [BrowseFilterBadge] {
    BrowseFilterBadge.badges(filters, sectionTitle: nil)
  }

  /// Entries matching the local filters (title search and excluded formats), grouped by day.
  var days: [Day] {
    let text = filters.trimmedText.lowercased()
    let excludedFormats = Set(filters.formatsNot)
    let visible = entries.filter { item in
      if excludedFormats.contains(item.media.format.rawValue) { return false }
      if text.isEmpty { return true }
      let titles = item.media.title.all + item.media.synonyms
      return titles.contains { $0.lowercased().contains(text) }
    }
    let calendar = Calendar.current
    var grouped: [Date: [AiringEpisode]] = [:]
    // Suspended dubs have no real date (their predicted node is years ahead): listed last, without a day.
    var suspended: [AiringEpisode] = []
    for item in visible {
      if item.delayedIndefinitely {
        suspended.append(item)
        continue
      }
      grouped[calendar.startOfDay(for: item.airingAt), default: []].append(item)
    }
    var result = grouped.keys.sorted().map { date in
      let items = (grouped[date] ?? []).sorted { $0.airingAt < $1.airingAt }
      return Day(date: date, title: BrowseText.dayTitle(date), items: items)
    }
    if !suspended.isEmpty {
      result.append(Day(date: Date.distantFuture, title: "Suspended", items: suspended))
    }
    return result
  }

  func reset() {
    filters = BrowseSearchFilters()
    generation += 1
  }

  func retry() {
    lastRunKey = nil
    generation += 1
  }

  func remove(_ badge: BrowseFilterBadge) {
    BrowseFilterBadge.remove(badge, from: &filters)
  }

  func toggleHideMyAnime() {
    filters.hideMyAnime.toggle()
    if filters.hideMyAnime { filters.showMyAnime = false }
  }

  func toggleShowMyAnime() {
    filters.showMyAnime.toggle()
    if filters.showMyAnime { filters.hideMyAnime = false }
  }

  /// Only the text filter is local: it applies without a new request.
  private func requestKey(_ key: RunKey) -> RunKey {
    var copy = key
    copy.filters.text = ""
    copy.filters.formatsNot = []
    return copy
  }

  /// Identity of the request (runKey without the local filters). The view keys its task on it: keying it on
  /// runKey restarted the task on every typed letter, and a keystroke during the first load cancelled that
  /// load while the new task returned early on the unchanged request (stuck on the skeletons).
  var requestRunKey: RunKey {
    requestKey(runKey)
  }

  func saveFilters() {
    filters.save(key: Self.storageKey)
  }

  /// Pull-to-refresh: reloads now and returns once the new entries (or the error) are in.
  func refresh() async {
    lastRunKey = nil
    await runIfNeeded()
  }

  /// Loaded more than an hour ago, or on another day.
  private var isStale: Bool {
    guard phase == .loaded, let loadedAt else { return false }
    return Date().timeIntervalSince(loadedAt) > 3600 || !Calendar.current.isDateInToday(loadedAt)
  }

  func runIfNeeded() async {
    saveFilters()
    let key = requestRunKey
    if key == lastRunKey && !isStale { return }
    if lastRunKey != nil {
      try? await Task.sleep(nanoseconds: 500_000_000)
      if Task.isCancelled { return }
    }
    // Its own task: leaving the screen meanwhile must not leave it loading for good.
    await Task { @MainActor in await self.run(key) }.value
  }

  private func run(_ key: RunKey) async {
    lastRunKey = key
    token += 1
    let current = token
    phase = .loading
    entries = []
    page = 0
    hasNextPage = false
    isLoadingMore = false
    do {
      let result = try await Services.shared.sections.schedule(filters.scheduleFilter, page: 1)
      guard current == token else { return }
      if Task.isCancelled {
        lastRunKey = nil
        return
      }
      entries = result.items
      page = 1
      hasNextPage = result.hasNextPage
      loadedAt = Date()
      phase = .loaded
    } catch {
      AppLog.failure(.library, "Schedule screen failed", error, level: .warning)
      guard current == token else { return }
      if Task.isCancelled {
        lastRunKey = nil
        return
      }
      phase = .failed(error.localizedDescription)
    }
  }

  /// Next western page (anime are all on the first page).
  func loadMore(attempt: Int = 0) async {
    guard hasNextPage, !isLoadingMore, phase == .loaded else { return }
    isLoadingMore = true
    let current = token
    do {
      let result = try await Services.shared.sections.schedule(filters.scheduleFilter, page: page + 1)
      guard current == token else { return }
      isLoadingMore = false
      page += 1
      var seen = Set(entries.map { $0.media.id })
      var added = 0
      for item in result.items where !seen.contains(item.media.id) {
        entries.append(item)
        seen.insert(item.media.id)
        added += 1
      }
      entries.sort { $0.airingAt < $1.airingAt }
      hasNextPage = result.hasNextPage && added > 0
    } catch {
      AppLog.failure(.library, "Next page of the schedule failed", error, level: .warning)
      // Tried again a few times: the connection may only be weak.
      if attempt < 3 { try? await Task.sleep(nanoseconds: UInt64(3 + attempt * 7) * 1_000_000_000) }
      guard current == token else { return }
      isLoadingMore = false
      if attempt < 3 { return await loadMore(attempt: attempt + 1) }
      hasNextPage = false
    }
  }
}

@MainActor
struct ScheduleView: View {
  @State private var model = BrowseScheduleModel()
  @State private var showFilters = false
  @AppStorage(BrowseCardMode.storageKey) private var cardMode = BrowseCardMode.small.rawValue
  @Environment(\.scenePhase) private var scenePhase

  private var style: BrowseCardStyle {
    cardMode == BrowseCardMode.full.rawValue ? .full : .small
  }

  var body: some View {
    ScrollView {
      // Plain stack: the only lazy container is the grid of BrowseScheduleContent (with its pinned day
      // headers), so the content height is not mis-estimated.
      VStack(alignment: .leading, spacing: 16) {
        BrowseScheduleHeader(model: model, showFilters: $showFilters)
        BrowseScheduleContent(model: model, style: style)
      }
      .padding(.bottom, 24)
    }
    .background(BrowsePalette.background)
    .scrollDismissesKeyboard(.immediately)
    .refreshable {
      // Waits for the reload so the spinner stays until the new schedule is in.
      await model.refresh()
    }
    .navigationTitle("Schedule")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(isPresented: $showFilters) {
      BrowseFilterSheet(filters: $model.filters, context: model.context, onReset: { model.reset() })
    }
    .task(id: model.requestRunKey) {
      await model.runIfNeeded()
    }
    .onChange(of: scenePhase) { _, phase in
      // The app came back after hours: the week may have changed.
      if phase == .active { Task { await model.runIfNeeded() } }
    }
    .onChange(of: model.filters) { _, _ in
      // The local filters (title, excluded formats) do not restart the task: saved here.
      model.saveFilters()
    }
  }
}

/// Source, title and buttons of the schedule (SearchBar.svelte with scheduleList).
@MainActor
struct BrowseScheduleHeader: View {
  @Bindable var model: BrowseScheduleModel
  @Binding var showFilters: Bool
  @AppStorage(BrowseCardMode.storageKey) private var cardMode = BrowseCardMode.small.rawValue

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        BrowseSourceMenu(western: $model.filters.western)
        BrowseSearchField(text: $model.filters.text)
      }
      buttons
      BrowseFilterBadgesView(badges: model.badges) { badge in
        model.remove(badge)
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 8)
  }

  private var buttons: some View {
    let authorized = ProfilesService.shared.isAuthorized
    let active = !model.badges.isEmpty
    return HStack(spacing: 8) {
      BrowseIconButton(systemImage: "slider.horizontal.3", active: model.filters.activeCount > 0, badge: model.filters.activeCount, label: "Advanced Search") {
        showFilters = true
      }
      BrowseReleaseMenu(release: $model.filters.release)
      BrowseIconButton(systemImage: model.filters.showMyAnime ? "hourglass" : "eye.slash", active: model.filters.hideMyAnime || model.filters.showMyAnime, tint: model.filters.showMyAnime ? BrowsePalette.partialDub : BrowsePalette.tertiary, label: model.filters.showMyAnime ? "Show My Anime" : "Hide My Anime") {
        model.toggleHideMyAnime()
      }
      .contextMenu {
        Button {
          model.toggleShowMyAnime()
        } label: {
          Label("Show My Anime", systemImage: "hourglass")
        }
      }
      .disabled(!authorized)
      BrowseIconButton(systemImage: "mic", active: model.filters.dubOnly, label: "Dubbed Audio") {
        model.filters.dubOnly.toggle()
      }
      BrowseIconButton(systemImage: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle", active: active, tint: BrowsePalette.danger, label: "Reset Filters") {
        model.reset()
      }
      .disabled(!active)
      Spacer(minLength: 0)
      // Small / Large cards (SearchBar.svelte, shown on the Schedule page too).
      BrowseCardModeButtons(cardMode: $cardMode)
    }
  }
}

/// Release select of the schedule search bar (SearchBar.svelte with scheduleList): episodes, movies in theaters,
/// movies on digital. Also in the Filters sheet; a choice other than Any shows as a removable badge.
@MainActor
struct BrowseReleaseMenu: View {
  @Binding var release: ScheduleRelease?

  var body: some View {
    let current = release ?? .any
    return Menu {
      Section("Release") {
        ForEach(ScheduleRelease.allCases) { option in
          Button {
            release = option == .any ? nil : option
          } label: {
            if option == current {
              Label(option.label, systemImage: "checkmark")
            } else {
              Text(option.label)
            }
          }
        }
      }
    } label: {
      BrowseIconLabel(systemImage: "movieclapper", active: current != .any)
    }
    .accessibilityLabel("Release")
    .accessibilityValue(current.label)
    .accessibilityHint("Movies show up at their theatrical release and again at their digital release")
  }
}

/// Day sections with the airing cards.
@MainActor
struct BrowseScheduleContent: View {
  let model: BrowseScheduleModel
  let style: BrowseCardStyle

  private var columns: [GridItem] {
    switch style {
    case .small: return [GridItem(.adaptive(minimum: 105, maximum: 180), spacing: 12)]
    case .full: return [GridItem(.adaptive(minimum: 320), spacing: 12)]
    }
  }

  var body: some View {
    let days = model.days
    if days.isEmpty {
      placeholder
        .padding(.horizontal, 16)
    } else {
      // A single lazy grid: one section per day with its pinned header, the next-page loader as the footer
      // of a last empty section (created only when scrolled near, so pages are not loaded eagerly).
      LazyVGrid(columns: columns, alignment: .leading, spacing: 18, pinnedViews: [.sectionHeaders]) {
        ForEach(days) { day in
          Section {
            ForEach(day.items) { item in
              BrowseMediaCard(media: item.media, style: style, airing: item)
            }
          } header: {
            BrowseScheduleDayHeader(title: day.title, count: day.items.count)
              .padding(.horizontal, -16)
          }
        }
        if model.hasNextPage {
          Section {
            EmptyView()
          } footer: {
            ProgressView()
              .tint(.white)
              .frame(maxWidth: .infinity, minHeight: 80)
              .id(model.page)
              .onAppear {
                Task { await model.loadMore() }
              }
          }
        }
      }
      .padding(.horizontal, 16)
    }
  }

  @ViewBuilder
  private var placeholder: some View {
    switch model.phase {
    case .idle, .loading:
      LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
        ForEach(0..<9, id: \.self) { _ in
          BrowseSmallCardSkeleton()
        }
      }
    case .failed(let message):
      BrowseErrorCard(kind: .failed(message), height: 300, onRetry: { model.retry() })
    case .loaded:
      BrowseErrorCard(kind: .noResults, height: 300)
    }
  }
}

struct BrowseScheduleDayHeader: View {
  let title: String
  let count: Int

  var body: some View {
    HStack {
      Text(title)
        .font(.title3.weight(.semibold))
        .foregroundStyle(.white)
      Spacer()
      Text("\(count) airing")
        .font(.footnote)
        .foregroundStyle(BrowsePalette.muted)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .background(BrowsePalette.background.opacity(0.94))
  }
}
