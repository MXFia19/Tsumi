import SwiftUI
import Observation

// Page of an actor, a director... (modals/person/PersonModal.svelte): who they are and their filmography, with what the
// user has already seen. Opened from the "Cast & Crew" list of the details, over them and in the same sheet
// (MediaDetailView), so the playback dialogs still have their place. The page object keeps its data and its filters:
// coming back from a title finds the page as it was left (AppRouter.backToPerson).

@MainActor
@Observable
final class PersonPage {
  enum Kind: String, CaseIterable, Identifiable {
    case both, movie, tv

    var id: String { rawValue }

    var label: String {
      switch self {
      case .both: return "All"
      case .movie: return "Movies"
      case .tv: return "Series"
      }
    }

    var type: TMDBType? { TMDBType(rawValue: rawValue) }
  }

  nonisolated static let pageSize = 40

  let id = UUID()
  let person: TitlePerson
  private(set) var details: PersonDetails?
  private(set) var failed = false
  /// nil: the first group, the one the person is known for.
  private(set) var group: CreditGroup?
  private(set) var kind = Kind.both
  private(set) var sort = CreditSort.popular
  private(set) var hideSeen = false
  private(set) var shown = PersonPage.pageSize
  /// Medias of the credits already shown, by credit key.
  private(set) var medias: [String: Media] = [:]
  /// Title opened from the page, scrolled to when coming back.
  @ObservationIgnored var openedMediaId: String?
  private(set) var index = AnimapIndex()

  init(_ person: TitlePerson) {
    self.person = person
  }

  func load() async {
    guard details == nil else { return }
    failed = false
    // Which titles are anime, opened and tracked as such.
    let index = await AnimeMappingsService.shared.animapIndex()
    let found = await TMDBService.shared.person(id: person.id)
    if Task.isCancelled { return }
    self.index = index
    details = found
    failed = found == nil
  }

  // Each filter starts again from the first titles.

  func select(group: CreditGroup) {
    self.group = group
    shown = Self.pageSize
  }

  func select(kind: Kind) {
    self.kind = kind
    shown = Self.pageSize
  }

  func select(sort: CreditSort) {
    self.sort = sort
    shown = Self.pageSize
  }

  func toggleHideSeen() {
    hideSeen.toggle()
    shown = Self.pageSize
  }

  func showMore() {
    shown += Self.pageSize
  }

  /// Cards of the titles shown: their data comes a page at a time.
  func loadMedias(_ credits: [PersonCredit]) async {
    let missing = credits.filter { medias[$0.key] == nil }
    if missing.isEmpty { return }
    let found = await PeopleService.medias(missing, index: index)
    if Task.isCancelled { return }
    medias.merge(found) { _, new in new }
  }
}

/// What the page shows for its filters.
@MainActor
struct PersonFilmography {
  let groups: [CreditGroupCount]
  let group: CreditGroup?
  let hasBoth: Bool
  let released: Int
  let seen: Int
  let credits: [PersonCredit]

  init(_ page: PersonPage) {
    // The anime lists are not observable by themselves.
    _ = MediaListService.shared.revision
    let details = page.details
    let credits = (details?.credits ?? []).filter { $0.media.images.cover != nil && BrowseMediaInfo.passesAdultFilter($0.media) }
    let groups = PeopleLogic.groups(credits, department: details?.department ?? "")
    let current = groups.first { $0.group == page.group }?.group ?? groups.first?.group
    let inGroup = credits.filter { $0.group == current }
    let hasBoth = Set(inGroup.map { $0.type }).count > 1
    let type = hasBoth ? page.kind.type : nil
    let typed = inGroup.filter { type == nil || $0.type == type }
    let today = LibraryLogic.today()
    let released = typed.filter { PeopleLogic.isReleased($0, today: today) }
    let seen = Set(released.filter { PeopleService.isSeen($0, index: page.index) }.map { $0.key })
    self.groups = groups
    group = current
    self.hasBoth = hasBoth
    self.released = released.count
    self.seen = seen.count
    self.credits = PeopleLogic.sorted(page.hideSeen ? typed.filter { !seen.contains($0.key) } : typed, by: page.sort)
  }
}

@MainActor
struct PersonView: View {
  let page: PersonPage

  var body: some View {
    let filmography = PersonFilmography(page)
    let shown = Array(filmography.credits.prefix(page.shown))
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          PersonHeader(page: page)
          if page.failed {
            failure
          } else if page.details != nil && filmography.groups.isEmpty {
            text("No titles on TMDB yet.")
          } else {
            PersonFilters(page: page, filmography: filmography)
            grid(shown, total: filmography.credits.count)
          }
          Color.clear.frame(height: 30)
        }
        .padding(.top, 60)
      }
      .scrollIndicators(.hidden)
      .onAppear { restore(proxy) }
    }
    .background(BrowsePalette.background)
    .overlay(alignment: .top) { bar }
    .task {
      await page.load()
    }
    .task(id: shown.map { $0.id }) {
      await page.loadMedias(shown)
    }
  }

  /// Back to the title on the left, close everything on the right.
  private var bar: some View {
    HStack {
      BrowseBackButton(title: AppRouter.shared.presentedMedia.map { BrowseMediaInfo.title($0) } ?? "Back") {
        AppRouter.shared.closePerson()
      }
      Spacer(minLength: 60)
    }
    .padding(.top, 14)
    .padding(.horizontal, 16)
  }

  private var failure: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("TMDB did not answer.")
        .font(.subheadline)
        .foregroundStyle(BrowsePalette.muted)
      Button("Retry") {
        Task { await page.load() }
      }
      .buttonStyle(.bordered)
      .tint(.white)
    }
    .padding(.horizontal, 16)
  }

  private func text(_ value: String) -> some View {
    Text(value)
      .font(.subheadline)
      .foregroundStyle(BrowsePalette.muted)
      .padding(.horizontal, 16)
      .padding(.vertical, 12)
  }

  @ViewBuilder
  private func grid(_ credits: [PersonCredit], total: Int) -> some View {
    if page.details != nil && credits.isEmpty {
      text("You have seen them all.")
    } else {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 180), spacing: 12)], alignment: .leading, spacing: 18) {
        if page.details == nil {
          ForEach(0..<9, id: \.self) { _ in
            BrowseSmallCardSkeleton(width: 105)
          }
        }
        ForEach(credits) { credit in
          PersonCreditCard(credit: credit, media: page.medias[credit.key])
            .id(credit.id)
        }
        if credits.count < total {
          ProgressView()
            .tint(.white)
            .frame(maxWidth: .infinity, minHeight: 80)
            .id(credits.count)
            .onAppear { page.showMore() }
        }
      }
      .padding(.horizontal, 16)
    }
  }

  /// Back from a title: the page where it was, around this title.
  private func restore(_ proxy: ScrollViewProxy) {
    guard let opened = page.openedMediaId else { return }
    page.openedMediaId = nil
    let credits = PersonFilmography(page).credits.prefix(page.shown)
    // The first rows are on screen anyway, with the name above them.
    guard let place = credits.firstIndex(where: { page.medias[$0.key]?.id == opened }), place > 5 else { return }
    let id = credits[place].id
    // Once the grid is laid out.
    Task { @MainActor in
      proxy.scrollTo(id, anchor: .center)
    }
  }
}

/// A title with the role of the person. The TMDB data shows until the title itself is known (an anime comes from AniList).
@MainActor
struct PersonCreditCard: View {
  let credit: PersonCredit
  let media: Media?

  var body: some View {
    let roles = credit.roles.joined(separator: ", ")
    BrowseMediaCard(media: media ?? credit.media, style: .small, libraryLabel: roles.isEmpty ? nil : roles)
      .disabled(media == nil)
  }
}

/// Photo, name, dates and biography.
@MainActor
struct PersonHeader: View {
  let page: PersonPage
  @State private var readMore = false

  var body: some View {
    let details = page.details
    let facts = details.map { PeopleLogic.facts($0, today: LibraryLogic.today()) } ?? []
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 14) {
        BrowsePersonPhoto(path: page.person.image ?? details?.image, size: "w342")
          .frame(width: 112, height: 168)
        VStack(alignment: .leading, spacing: 6) {
          Text(page.person.name)
            .font(.title2.weight(.heavy))
            .foregroundStyle(.white)
            .fixedSize(horizontal: false, vertical: true)
          if let department = details?.department, !department.isEmpty {
            Text(department)
              .font(.subheadline.weight(.semibold))
              .foregroundStyle(BrowsePalette.muted)
          }
          ForEach(facts, id: \.self) { fact in
            Text(fact)
              .font(.footnote)
              .foregroundStyle(BrowsePalette.muted)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        Spacer(minLength: 0)
      }
      if let biography = details?.biography, !biography.isEmpty {
        Text(biography)
          .font(.subheadline)
          .foregroundStyle(.white.opacity(0.9))
          .lineLimit(readMore ? nil : 4)
          .fixedSize(horizontal: false, vertical: true)
        if biography.count > 180 {
          Button(readMore ? "Show less" : "Read more") { readMore.toggle() }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(BrowsePalette.tertiary)
        }
      }
    }
    .padding(.horizontal, 16)
  }
}

/// Role, type, sort and what was seen.
@MainActor
struct PersonFilters: View {
  let page: PersonPage
  let filmography: PersonFilmography

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if !filmography.groups.isEmpty {
        LibraryChipRow {
          ForEach(filmography.groups) { item in
            LibraryChip(title: item.group.label, count: item.count, isActive: item.group == filmography.group) {
              page.select(group: item.group)
            }
          }
        }
        LibraryChipRow {
          if filmography.hasBoth {
            ForEach(PersonPage.Kind.allCases) { kind in
              LibraryChip(title: kind.label, isActive: kind == page.kind) { page.select(kind: kind) }
            }
          }
          sortMenu
          if filmography.seen > 0 {
            LibraryChip(title: "Hide seen", isActive: page.hideSeen) { page.toggleHideSeen() }
          }
        }
        if filmography.released > 0 {
          progress
        }
      }
    }
  }

  private var sortMenu: some View {
    let sort = Binding<CreditSort>(get: { page.sort }, set: { page.select(sort: $0) })
    return Menu {
      Picker("Sort", selection: sort) {
        ForEach(CreditSort.allCases) { option in
          Text(option.label).tag(option)
        }
      }
    } label: {
      Label(page.sort.label, systemImage: "arrow.up.arrow.down")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(BrowsePalette.cardStrong, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
    .accessibilityLabel("Sort")
  }

  private var progress: some View {
    HStack(spacing: 10) {
      ProgressView(value: Double(filmography.seen), total: Double(max(filmography.released, 1)))
        .tint(BrowsePalette.success)
        .frame(width: 110)
      Text("\(filmography.seen) of \(filmography.released) seen")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(BrowsePalette.muted)
    }
    .padding(.horizontal, 16)
    .accessibilityElement(children: .combine)
  }
}

/// Photo of a person from its TMDB path.
struct BrowsePersonPhoto: View {
  let path: String?
  let size: String

  var body: some View {
    ZStack {
      Rectangle().fill(BrowsePalette.skeleton)
      if let url = TMDBService.image(path, size: size) {
        BrowseImage([url], placeholder: BrowsePalette.skeleton)
      } else {
        Image(systemName: "person.fill")
          .font(.largeTitle)
          .foregroundStyle(BrowsePalette.dimmed)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
  }
}

/// "‹ Christopher Nolan": where the back button of the sheet goes.
struct BrowseBackButton: View {
  let title: String
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 6) {
        Image(systemName: "chevron.left")
          .font(.system(size: 15, weight: .bold))
        Text(title)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
      }
      .foregroundStyle(.white)
      .padding(.horizontal, 14)
      .frame(height: 36)
      .background(Color.black.opacity(0.6), in: Capsule())
      .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Back to \(title)")
  }
}
