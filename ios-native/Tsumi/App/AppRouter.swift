import SwiftUI
import Observation

/// Main tabs, same order as the desktop sidebar (common/components/navigation/Sidebar.svelte).
enum AppTab: String, Hashable, CaseIterable {
  case home
  case search
  case schedule
  case catalogs
  /// My Lists. A tab on regular width only (ShellNavigation.normalize).
  case library
  case watchTogether
  case settings
}

/// App-wide navigation shared by every screen: which tab is shown, which title's details are open,
/// and what the Search tab should show (e.g. "see all" of a home section).
@MainActor
@Observable
final class AppRouter {
  static let shared = AppRouter()

  var selectedTab: AppTab = .home {
    didSet { if selectedTab != oldValue { AppLog.info(.navigation, "Tab: \(selectedTab.rawValue)") } }
  }
  /// Details sheet (DetailsModal.svelte equivalent).
  var presentedMedia: Media?
  /// Page of an actor, a director... over the details (PersonView).
  private(set) var presentedPerson: PersonPage?
  /// The pages the titles shown were opened from, for their button back to it.
  private(set) var personTrail: [PersonStep] = []
  /// Set before switching to the Search tab to show a section's full list or a preset query.
  var pendingSearch: PendingSearch?
  var showNotifications = false {
    didSet { if showNotifications && !oldValue { AppLog.info(.navigation, "Notifications opened") } }
  }
  var showProfiles = false {
    didSet { if showProfiles && !oldValue { AppLog.info(.navigation, "Profiles opened") } }
  }

  private init() {}

  func open(_ media: Media) {
    AppLog.info(.navigation, "Details of \(media.title.display()) (\(media.id))")
    if let current = presentedMedia {
      if let person = presentedPerson {
        person.openedMediaId = media.id
        personTrail.append(PersonStep(media: current, person: person))
      }
    } else {
      personTrail = []
    }
    presentedPerson = nil
    presentedMedia = media
  }

  /// A name of the "Cast & Crew" list: the page of the person, over the details of the title.
  func openPerson(_ person: TitlePerson) {
    guard presentedMedia != nil else { return }
    AppLog.info(.navigation, "Page of \(person.name) (\(person.id))")
    presentedPerson = PersonPage(person)
  }

  func closePerson() {
    presentedPerson = nil
  }

  /// From a title opened on the page of a person, back to that page as it was left.
  func backToPerson() {
    guard let step = personTrail.popLast() else { return }
    presentedMedia = step.media
    presentedPerson = step.person
  }

  func closeDetails() {
    presentedMedia = nil
  }

  func show(_ tab: AppTab) {
    presentedMedia = nil
    selectedTab = tab
  }

  /// Opens the Search tab on a given home section (its "see all" list).
  func showAll(sectionTitle: String) {
    AppLog.info(.navigation, "Full list of \(sectionTitle)")
    pendingSearch = PendingSearch(sectionTitle: sectionTitle, query: nil)
    showSearchPage()
  }

  /// Opens the Search tab with a query (genre/tag/studio chips in the details view...).
  func search(_ query: MediaQuery) {
    pendingSearch = PendingSearch(sectionTitle: nil, query: query)
    showSearchPage()
  }

  /// The Search page itself: whatever was pushed on the Search stack (Catalogs, Downloads) is popped, else the
  /// list opened behind it.
  private func showSearchPage() {
    ShellState.shared.setPath(NavigationPath(), for: .search)
    show(.search)
  }
}

/// A title and the page of one of its people, opened over it.
struct PersonStep {
  let media: Media
  let person: PersonPage
}

struct PendingSearch: Identifiable, Hashable {
  let id = UUID()
  var sectionTitle: String?
  var query: MediaQuery?
}
