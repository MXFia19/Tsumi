import SwiftUI

// My Lists (routes/library/LibraryPage.svelte): the movies & series library (LibraryStore) by status, custom list,
// favourites and upcoming episodes, and the anime lists of the AniList / MyAnimeList account. A tab on regular width
// (iPad), pushed from Home on compact width. Its filters stay while the app runs (LibraryViewState).

@MainActor
struct LibraryView: View {
  @State private var search = ""
  @State private var shown = LibraryView.pageSize

  static let pageSize = 60

  /// The filters, without the custom list once it does not exist any more: a deleted list leaves the screen on the
  /// status tab behind it. Ignored here only, nothing is written back to the shared filters.
  private var filter: LibraryViewFilter {
    var filter = LibraryViewState.shared.filter
    if let list = filter.list, !LibraryStore.shared.lists.contains(list) { filter.list = nil }
    return filter
  }

  private func show(_ change: (inout LibraryViewFilter) -> Void) {
    var next = filter
    change(&next)
    shown = Self.pageSize
    LibraryViewState.shared.filter = next
  }

  var body: some View {
    let filter = self.filter
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        typePicker(filter.type)
        if filter.type == .anime {
          LibraryAnimeLists()
        } else {
          library(filter)
        }
        Color.clear.frame(height: 20)
      }
      .padding(.top, 8)
    }
    .background(BrowsePalette.background)
    .scrollIndicators(.hidden)
    .scrollDismissesKeyboard(.immediately)
    .refreshable {
      await refresh()
    }
    .navigationTitle("My Lists")
    .navigationBarTitleDisplayMode(.inline)
    .onChange(of: search) { _, _ in
      shown = Self.pageSize
    }
  }

  /// Pull to refresh: the connected trackers, then the titles whose TMDB data is old.
  private func refresh() async {
    if filter.type == .anime {
      await MediaListService.shared.refresh()
      return
    }
    await LibrarySync.shared.sync()
    await LibraryStore.shared.refreshLibrary()
  }

  private func typePicker(_ selected: LibraryType) -> some View {
    LibraryChipRow {
      ForEach(LibraryType.allCases) { type in
        LibraryChip(title: type.label, isActive: type == selected, isStrong: true) {
          show { $0.type = type }
        }
      }
    }
  }

  // MARK: Movies & series

  @ViewBuilder
  private func library(_ filter: LibraryViewFilter) -> some View {
    let content = LibraryContent(entries: Array(LibraryStore.shared.entries.values), filter: filter, search: search)
    LibraryToolRow(search: $search, sort: sortBinding, isSortDisabled: filter.tab == .upcoming && filter.list == nil)
    tabs(filter, content)
    LibraryListsRow(selected: filter.list, entries: content.typed) { list in
      show { $0.list = list }
    }
    let stats = content.statsText
    if !stats.isEmpty {
      Text(stats)
        .font(.footnote)
        .foregroundStyle(BrowsePalette.muted)
        .padding(.horizontal, 16)
    }
    if content.entries.isEmpty {
      LibraryEmptyText(search: search, isCustomList: filter.list != nil, hasTitles: content.hasTitles)
    } else {
      LibraryGrid(entries: content.entries, shown: $shown)
    }
  }

  private var sortBinding: Binding<String> {
    Binding(
      get: { LibraryViewState.shared.filter.sort },
      set: { value in show { $0.sort = value } }
    )
  }

  private func tabs(_ filter: LibraryViewFilter, _ content: LibraryContent) -> some View {
    LibraryChipRow {
      ForEach(content.tabs) { tab in
        LibraryChip(title: tab.label, count: content.count(tab), isActive: filter.list == nil && tab == filter.tab) {
          show {
            $0.tab = tab
            $0.list = nil
          }
        }
      }
    }
  }
}

/// What the screen shows for its filters.
@MainActor
struct LibraryContent {
  /// Titles of the type, whatever their list.
  let typed: [LibraryEntry]
  /// Titles of the list shown, in order.
  let entries: [LibraryEntry]
  let tabs: [LibraryTab]
  private let counts: [LibraryTab: Int]
  private let stats: LibraryStats
  private let type: LibraryType

  init(entries all: [LibraryEntry], filter: LibraryViewFilter, search: String) {
    let typed = LibraryLogic.filterEntries(all, LibraryFilter(type: filter.type.tmdbType))
    let stats = LibraryLogic.libraryStats(typed)
    let upcoming = LibraryLogic.upcomingEpisodes(typed, today: LibraryLogic.today())
    var counts: [LibraryTab: Int] = [:]
    for (status, count) in stats.counts { counts[.status(status)] = count }
    counts[.all] = typed.filter { $0.status != nil }.count
    counts[.favourites] = typed.filter { $0.favourite }.count
    counts[.upcoming] = upcoming.count
    self.typed = typed
    self.stats = stats
    self.counts = counts
    type = filter.type
    // Rewatching is a rare status: its tab shows once used.
    tabs = LibraryTab.allTabs.filter { $0.isPermanent || $0 == filter.tab || (counts[$0] ?? 0) > 0 }
    entries = Self.listed(typed, upcoming: upcoming, filter: filter, search: search)
  }

  private static func listed(_ typed: [LibraryEntry], upcoming: [LibraryEntry], filter: LibraryViewFilter, search: String) -> [LibraryEntry] {
    var wanted = LibraryFilter()
    wanted.search = search
    if let list = filter.list {
      wanted.list = list
      return LibraryLogic.sortEntries(LibraryLogic.filterEntries(typed, wanted), by: filter.sort)
    }
    switch filter.tab {
    case .upcoming: return LibraryLogic.filterEntries(upcoming, wanted)
    case .favourites: wanted.favourite = true
    case .all: wanted.statuses = LibraryLogic.statuses
    case .status(let status): wanted.statuses = [status]
    }
    return LibraryLogic.sortEntries(LibraryLogic.filterEntries(typed, wanted), by: filter.sort)
  }

  func count(_ tab: LibraryTab) -> Int {
    counts[tab] ?? 0
  }

  var hasTitles: Bool {
    count(.all) > 0 || count(.favourites) > 0
  }

  /// "12 movies · 340 episodes · 12 d 4 h watched · 8.5 / 10 on average", "" when nothing was watched.
  var statsText: String {
    guard stats.movies > 0 || stats.episodes > 0 else { return "" }
    var parts: [String] = []
    if type != .tv { parts.append("\(stats.movies) \(stats.movies == 1 ? "movie" : "movies")") }
    if type != .movie { parts.append("\(stats.episodes) \(stats.episodes == 1 ? "episode" : "episodes")") }
    if stats.minutes > 0 { parts.append(Self.timeText(stats.minutes) + " watched") }
    if stats.meanScore > 0 { parts.append(LibraryStore.scoreText(stats.meanScore) + " / 10 on average") }
    return parts.joined(separator: " \u{00B7} ")
  }

  /// "12 d 4 h" of watching.
  private static func timeText(_ minutes: Int) -> String {
    let hours = Int((Double(minutes) / 60).rounded())
    let days = hours / 24
    if days > 0 { return "\(days) d \(hours % 24) h" }
    return hours > 0 ? "\(hours) h" : "\(minutes) min"
  }
}

// MARK: - Rows of the screen

/// Chips on one line, scrolled sideways.
@MainActor
struct LibraryChipRow<Content: View>: View {
  let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        content
      }
      .padding(.horizontal, 16)
    }
  }
}

@MainActor
struct LibraryChip: View {
  let title: String
  /// Shown next to the title unless it is 0.
  var count = 0
  let isActive: Bool
  var isStrong = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Text(title)
          .lineLimit(1)
        if count > 0 {
          Text(String(count))
            .opacity(0.7)
        }
      }
      .font(.subheadline.weight(isStrong || isActive ? .bold : .semibold))
      .foregroundStyle(isActive ? Color.black : Color.white)
      .padding(.horizontal, 12)
      .frame(height: 36)
      .background(isActive ? BrowsePalette.secondary : BrowsePalette.cardStrong, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(isActive ? .isSelected : [])
  }
}

/// Search, sort and "Sync with your trackers" (with a connected tracker only).
@MainActor
struct LibraryToolRow: View {
  @Binding var search: String
  @Binding var sort: String
  let isSortDisabled: Bool

  var body: some View {
    HStack(spacing: 10) {
      BrowseSearchField(text: $search, placeholder: "Search in your lists")
      Menu {
        Picker("Sort", selection: $sort) {
          ForEach(LibraryViewFilter.sorts) { option in
            Text(option.label).tag(option.id)
          }
        }
      } label: {
        BrowseIconLabel(systemImage: "arrow.up.arrow.down")
      }
      .accessibilityLabel("Sort")
      .disabled(isSortDisabled)
      if !LibrarySync.shared.activeTrackers.isEmpty {
        syncButton
      }
    }
    .padding(.horizontal, 16)
  }

  @ViewBuilder
  private var syncButton: some View {
    if LibrarySync.shared.isBusy {
      ProgressView()
        .tint(.white)
        .frame(width: 40, height: 40)
        .accessibilityLabel("Syncing with your trackers…")
    } else {
      BrowseIconButton(systemImage: "arrow.triangle.2.circlepath", label: "Sync with your trackers") {
        Task { await LibrarySync.shared.sync() }
      }
    }
  }
}

/// Custom lists: tap to show one (again to leave it), create, rename and delete them.
@MainActor
struct LibraryListsRow: View {
  let selected: String?
  let entries: [LibraryEntry]
  let onSelect: (String?) -> Void
  @State private var name = ""
  @State private var creates = false
  @State private var renames = false
  @State private var deletes = false

  var body: some View {
    LibraryChipRow {
      ForEach(LibraryStore.shared.lists, id: \.self) { list in
        LibraryChip(title: list, count: count(list), isActive: list == selected) {
          onSelect(list == selected ? nil : list)
        }
      }
      newButton
      if let selected {
        renameButton(selected)
        deleteButton(selected)
      }
    }
  }

  private func count(_ list: String) -> Int {
    entries.filter { $0.lists.contains(list) }.count
  }

  private func label(_ title: String, _ systemImage: String, color: Color = .white) -> some View {
    Label(title, systemImage: systemImage)
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(color)
      .padding(.horizontal, 6)
      .frame(height: 36)
      .contentShape(Rectangle())
  }

  private var newButton: some View {
    Button {
      name = ""
      creates = true
    } label: {
      label("New list", "plus")
    }
    .buttonStyle(.plain)
    .alert("New list", isPresented: $creates) {
      TextField("Name of the list", text: $name)
      Button("Create") { create() }
      Button("Cancel", role: .cancel) {}
    }
  }

  private func renameButton(_ list: String) -> some View {
    Button {
      name = list
      renames = true
    } label: {
      label("Rename", "pencil")
    }
    .buttonStyle(.plain)
    .alert("Rename", isPresented: $renames) {
      TextField("Name of the list", text: $name)
      Button("Rename") { select(LibraryStore.shared.renameList(list, to: name)) }
      Button("Cancel", role: .cancel) {}
    }
  }

  private func deleteButton(_ list: String) -> some View {
    Button {
      deletes = true
    } label: {
      label("Delete", "trash", color: BrowsePalette.danger)
    }
    .buttonStyle(.plain)
    .confirmationDialog(list, isPresented: $deletes, titleVisibility: .visible) {
      Button("Delete the list", role: .destructive) { LibraryStore.shared.deleteList(list) }
      Button("Cancel", role: .cancel) {}
    }
  }

  /// A name already used shows its list.
  private func create() {
    let store = LibraryStore.shared
    select(LibraryLogic.existingList(name, in: store.lists) ?? store.createList(name))
  }

  /// The list just created or renamed is shown. "": the name could not be used.
  private func select(_ saved: String) {
    if !saved.isEmpty { onSelect(saved) }
  }
}

/// Cards of the list, more of them at the end of the page.
@MainActor
struct LibraryGrid: View {
  let entries: [LibraryEntry]
  @Binding var shown: Int
  @AppStorage(BrowseCardMode.storageKey) private var cardMode = BrowseCardMode.small.rawValue

  private var style: BrowseCardStyle {
    cardMode == BrowseCardMode.full.rawValue ? .full : .small
  }

  private var columns: [GridItem] {
    switch style {
    case .full: return [GridItem(.adaptive(minimum: 320), spacing: 12)]
    case .small: return [GridItem(.adaptive(minimum: 105, maximum: 180), spacing: 12)]
    }
  }

  var body: some View {
    let cards = LibraryCard.cards(Array(entries.prefix(shown))) { LibraryLogic.cardLabel($0) }
    LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
      ForEach(cards) { card in
        BrowseMediaCard(media: card.media, style: style, libraryLabel: card.label)
      }
      if shown < entries.count {
        ProgressView()
          .tint(.white)
          .frame(maxWidth: .infinity, minHeight: 80)
          .id(shown)
          .onAppear { shown += LibraryView.pageSize }
      }
    }
    .padding(.horizontal, 16)
  }
}

/// Nothing to show: no match, an empty list, or a library not started yet.
@MainActor
struct LibraryEmptyText: View {
  let search: String
  let isCustomList: Bool
  let hasTitles: Bool

  var body: some View {
    Group {
      if !search.isEmpty {
        text("No title of this list matches \"\(search)\".")
      } else if hasTitles {
        text(isCustomList ? "This list is empty: add titles to it with the list editor of a movie or a series." : "Nothing here yet.")
      } else {
        start
      }
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 16)
  }

  private func text(_ value: String) -> some View {
    Text(value)
      .font(.subheadline)
      .foregroundStyle(BrowsePalette.muted)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var start: some View {
    let hasTracker = !LibrarySync.shared.activeTrackers.isEmpty
    let connect = hasTracker ? "" : " Connect Trakt, Simkl or MDBList to bring the lists you already have."
    return VStack(alignment: .leading, spacing: 10) {
      Text("No movies or series yet")
        .font(.headline)
        .foregroundStyle(.white)
      text("Open a movie or a series and choose Watch Later, or start watching it: it shows up here with your progress." + connect)
      HStack(spacing: 10) {
        Button("Find something to watch") { ShellNavigation.showTab(.search) }
          .buttonStyle(.borderedProminent)
        if !hasTracker {
          Button("Open Settings") { ShellNavigation.openSettings(.trackers) }
            .buttonStyle(.bordered)
        }
      }
    }
  }
}

// MARK: - Anime

/// Rows of the anime lists, the ones Home can show: they come from AniList or MyAnimeList.
@MainActor
struct LibraryAnimeLists: View {
  @State private var rows = LibraryAnimeRows()

  var body: some View {
    Group {
      // Without an account there is nothing to load.
      if ProfilesService.shared.isAuthorized {
        lists
      } else {
        logIn
      }
    }
    .padding(.top, 8)
  }

  private var lists: some View {
    let service = Services.shared.sections
    let reloadKey = "library-\(service.revision)"
    return VStack(alignment: .leading, spacing: 26) {
      ForEach(service.animeLists) { section in
        BrowseHomeSectionRow(row: rows.row(for: section), reloadKey: reloadKey)
      }
    }
  }

  private var logIn: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Your anime lists come from your AniList or MyAnimeList account.")
        .font(.subheadline)
        .foregroundStyle(BrowsePalette.muted)
        .fixedSize(horizontal: false, vertical: true)
      Button("Log in") { AppRouter.shared.showProfiles = true }
        .buttonStyle(.borderedProminent)
    }
    .padding(.horizontal, 16)
  }
}

/// Keeps the rows already loaded (like BrowseHomeModel).
@MainActor
final class LibraryAnimeRows {
  private var rows: [String: BrowseSectionRowModel] = [:]

  func row(for section: HomeSection) -> BrowseSectionRowModel {
    if let existing = rows[section.title] {
      existing.section = section
      return existing
    }
    let created = BrowseSectionRowModel(section: section)
    rows[section.title] = created
    return created
  }
}
