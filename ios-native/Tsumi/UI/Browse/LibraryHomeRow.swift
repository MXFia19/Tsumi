import SwiftUI

// Home rows of My Lists (components/library and modules/library/sections.js libraryCards): "Continue Watching", "Watch
// Later" and "Upcoming Episodes" of the movies and series. Each follows the library by itself and is hidden while empty.

/// A library title with the text above its name.
struct LibraryCard: Identifiable {
  let id: String
  let media: Media
  let label: String?

  /// Cards of entries, in order.
  @MainActor
  static func cards(_ entries: [LibraryEntry], label: (LibraryEntry) -> String) -> [LibraryCard] {
    let medias = LibraryStore.shared.medias(of: entries)
    return zip(entries, medias).map { entry, media in
      let text = label(entry)
      return LibraryCard(id: entry.key, media: media, label: text.isEmpty ? nil : text)
    }
  }
}

@MainActor
struct LibraryHomeRowView: View {
  let row: LibraryHomeRow
  /// Sort and formats of the row in the home layout.
  let variables: SectionQuery
  @AppStorage(BrowseCardMode.storageKey) private var cardMode = BrowseCardMode.small.rawValue
  @State private var shown = BrowseSectionRowModel.pageSize

  private var style: BrowseCardStyle {
    cardMode == BrowseCardMode.full.rawValue ? .full : .small
  }

  var body: some View {
    let entries = row.entries(Array(LibraryStore.shared.entries.values), variables: variables)
    if !entries.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        BrowseSectionRowHeader(title: row.title) { showAll() }
        gallery(entries)
      }
    }
  }

  private func gallery(_ entries: [LibraryEntry]) -> some View {
    let cards = LibraryCard.cards(Array(entries.prefix(shown))) { row.label($0) }
    let width: CGFloat = style == .full ? 330 : 128
    return ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: 14) {
        ForEach(cards) { card in
          BrowseMediaCard(media: card.media, style: style, width: width, libraryLabel: card.label)
        }
        if shown < entries.count {
          ProgressView()
            .tint(.white)
            .frame(width: 60, height: 160)
            .id(shown)
            .onAppear { shown += BrowseSectionRowModel.pageSize }
        }
      }
      .padding(.horizontal, 16)
    }
  }

  /// The whole list, on the My Lists screen.
  private func showAll() {
    var filter = LibraryViewState.shared.filter
    filter.type = .both
    filter.tab = row.tab
    filter.list = nil
    ShellNavigation.openLibrary(filter)
  }
}
