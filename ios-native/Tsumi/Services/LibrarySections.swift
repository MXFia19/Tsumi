import Foundation
import Observation

// Port of common/modules/library/sections.js: what the My Lists screen shows (its filters, kept while the app runs) and
// the Home rows of the movies & series library, each hidden while it is empty (UI/Browse/LibraryView.swift,
// UI/Browse/LibraryHomeRow.swift).

/// Titles of the My Lists screen. Anime come from the AniList / MyAnimeList account.
enum LibraryType: String, CaseIterable, Identifiable {
  case both
  case movie
  case tv
  case anime

  var id: String { rawValue }

  var label: String {
    switch self {
    case .both: return "Movies & Series"
    case .movie: return "Movies"
    case .tv: return "Series"
    case .anime: return "Anime"
    }
  }

  /// Type of the library titles, nil for both.
  var tmdbType: TMDBType? {
    switch self {
    case .movie: return .movie
    case .tv: return .tv
    case .both, .anime: return nil
    }
  }
}

/// Lists of the My Lists screen.
enum LibraryTab: Hashable, Identifiable {
  case all
  case status(ListStatus)
  case favourites
  case upcoming

  static let allTabs: [LibraryTab] = [
    .all, .status(.current), .status(.repeating), .status(.planning), .status(.completed), .status(.paused), .status(.dropped),
    .favourites, .upcoming
  ]

  var id: String {
    switch self {
    case .all: return "ALL"
    case .status(let status): return status.rawValue
    case .favourites: return "FAVOURITES"
    case .upcoming: return "UPCOMING"
    }
  }

  var label: String {
    switch self {
    case .all: return "All"
    case .status(let status): return LibraryLogic.statusName(status)
    case .favourites: return "Favourites"
    case .upcoming: return "Upcoming"
    }
  }

  /// Shown even while it is empty (the others show once used).
  var isPermanent: Bool {
    switch self {
    case .upcoming, .status(.repeating), .status(.paused), .status(.dropped): return false
    default: return true
    }
  }
}

/// Filters of the My Lists screen.
struct LibraryViewFilter: Hashable {
  var type: LibraryType = .both
  var tab: LibraryTab = .all
  /// Custom list, shown instead of the tab.
  var list: String?
  var sort = "UPDATED_TIME_DESC"

  struct Sort: Identifiable, Hashable {
    let id: String
    let label: String
  }

  static let sorts: [Sort] = [
    Sort(id: "UPDATED_TIME_DESC", label: "Last Updated"),
    Sort(id: "ADDED_TIME_DESC", label: "Date Added"),
    Sort(id: "TITLE_ROMAJI", label: "Title"),
    Sort(id: "USER_SCORE_DESC", label: "Your Score"),
    Sort(id: "SCORE_DESC", label: "Score"),
    Sort(id: "START_DATE_DESC", label: "Release Date"),
    Sort(id: "STARTED_ON_DESC", label: "Start Date"),
    Sort(id: "FINISHED_ON_DESC", label: "Completed Date")
  ]
}

/// The filters of the My Lists screen while the app runs (`libraryView`).
@Observable
@MainActor
final class LibraryViewState {
  static let shared = LibraryViewState()

  var filter = LibraryViewFilter()

  private init() {}
}

/// A Home row of the library.
struct LibraryHomeRow: Hashable {
  let title: String
  /// Tab of the My Lists screen with the whole list.
  let tab: LibraryTab

  static let all: [LibraryHomeRow] = [
    LibraryHomeRow(title: "Continue Watching - Movies & Series", tab: .status(.current)),
    LibraryHomeRow(title: "Watch Later - Movies & Series", tab: .status(.planning)),
    LibraryHomeRow(title: "Upcoming Episodes - Movies & Series", tab: .upcoming)
  ]

  /// The order of the upcoming episodes is the one of their dates.
  var defaultSort: String { tab == .upcoming ? "N/A" : "UPDATED_TIME_DESC" }

  /// Titles of the row, in order. `variables`: its sort and formats in the home layout.
  func entries(_ all: [LibraryEntry], variables: SectionQuery) -> [LibraryEntry] {
    let found: [LibraryEntry]
    switch tab {
    case .upcoming: found = LibraryLogic.upcomingEpisodes(all, today: LibraryLogic.today())
    case .status(.planning): found = LibraryLogic.filterEntries(all, LibraryFilter(statuses: [.planning]))
    default: found = LibraryLogic.continueWatching(all)
    }
    let formats = variables.formats
    var type: TMDBType?
    if formats == [MediaFormat.movie.rawValue] {
      type = .movie
    } else if !formats.isEmpty && !formats.contains(MediaFormat.movie.rawValue) {
      type = .tv
    }
    let typed = type == nil ? found : found.filter { $0.type == type }
    return tab == .upcoming ? typed : LibraryLogic.sortEntries(typed, by: variables.sort ?? defaultSort)
  }

  /// Text above the title of a card.
  func label(_ entry: LibraryEntry) -> String {
    tab == .status(.current) ? LibraryLogic.leftLabel(entry) : LibraryLogic.upcomingLabel(entry, today: LibraryLogic.today())
  }
}

extension LibraryLogic {
  /// Text of a card of the My Lists screen: what is left of a started show, or the next release.
  static func cardLabel(_ entry: LibraryEntry) -> String {
    let upcoming = upcomingLabel(entry, today: today())
    guard entry.status == .current || entry.status == .repeating else { return upcoming }
    if !continueWatching([entry]).isEmpty { return leftLabel(entry) }
    return upcoming.isEmpty ? "Up to date" : upcoming
  }
}
