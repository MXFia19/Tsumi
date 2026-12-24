import SwiftUI
import Observation

// "For You" rows of Home (routes/home/components/ForYouSection.svelte): suggestions from what the user rated, finished
// and favourited, with the title each one resembles. They follow the lists by themselves (a title just added to one
// leaves the row, a new rating brings others) and are hidden while there is nothing to suggest.

@MainActor
@Observable
final class ForYouRowModel {
  let row: ForYouRow
  private(set) var cards: [ForYouCard] = []
  /// State (ForYouService.state) the row has nothing to show for: no answer, or no suggestion.
  private(set) var hiddenState: String?
  @ObservationIgnored private var failed = false
  @ObservationIgnored private var loadedKey: String?
  @ObservationIgnored private var account: String?

  init(row: ForYouRow) {
    self.row = row
  }

  func isVisible(_ state: String) -> Bool {
    !state.isEmpty && (!cards.isEmpty || hiddenState != state)
  }

  /// The cards shown stay until the new ones are found: the row does not blink.
  func load(state: String, key: String) async {
    if loadedKey == key { return }
    // Another profile: not the suggestions of the previous one until its own are found.
    if row == .anime, account != AccountStore.shared.current?.id {
      account = AccountStore.shared.current?.id
      cards = []
    }
    do {
      let found = try await ForYouService.load(row)
      if Task.isCancelled { return }
      loadedKey = key
      failed = false
      if found != cards { cards = found }
      hiddenState = found.isEmpty ? state : nil
    } catch {
      AppLog.failure(.library, "For You row failed", error, level: .warning)
      if Task.isCancelled { return }
      // No answer: what is already there stays, else the row tries again at the next visit of Home.
      failed = true
      loadedKey = nil
      if cards.isEmpty { hiddenState = state }
    }
  }

  /// Shows a row that got no answer again: it loads when it appears.
  func retry() {
    guard failed else { return }
    failed = false
    hiddenState = nil
  }
}

@MainActor
struct ForYouHomeRowView: View {
  let model: ForYouRowModel
  /// Incremented by pull to refresh.
  let refreshToken: Int
  @AppStorage(BrowseCardMode.storageKey) private var cardMode = BrowseCardMode.small.rawValue

  private var style: BrowseCardStyle {
    cardMode == BrowseCardMode.full.rawValue ? .full : .small
  }

  var body: some View {
    let state = ForYouService.state(model.row)
    let key = "\(state)#\(refreshToken)"
    if model.isVisible(state) {
      VStack(alignment: .leading, spacing: 10) {
        BrowseSectionRowHeader(title: model.row.title) {
          AppRouter.shared.showAll(sectionTitle: model.row.title)
        }
        if model.cards.isEmpty {
          skeletons
        } else {
          gallery
        }
      }
      .task(id: key) {
        await model.load(state: state, key: key)
      }
    }
  }

  private var skeletons: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(alignment: .top, spacing: 14) {
        ForEach(0..<6, id: \.self) { _ in
          if style == .full {
            BrowseFullCardSkeleton(width: 330)
          } else {
            BrowseSmallCardSkeleton(width: 128)
          }
        }
      }
      .padding(.horizontal, 16)
    }
    .disabled(true)
  }

  private var gallery: some View {
    let width: CGFloat = style == .full ? 330 : 128
    return ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: 14) {
        ForEach(model.cards) { card in
          BrowseMediaCard(media: card.media, style: style, width: width, libraryLabel: card.label)
        }
      }
      .padding(.horizontal, 16)
    }
  }
}
