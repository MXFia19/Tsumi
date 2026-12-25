import SwiftUI

// My Lists on the cards, the banner and the details of a movie or a series of TMDB (LibraryStore): "Watch Later"
// (components/library/LibraryButtons.svelte) and "Mark as watched" of the episode list (EpisodeList.svelte). Its favourite
// and list editor buttons are the ones of the anime (BrowseFavouriteButton, BrowseListEditorButton). Anime have their
// lists on AniList or MyAnimeList: nothing is shown for them here.

/// State of "Watch Later": shown while the title has no status, or is only planned. A title already started has its
/// status in the list editor.
@MainActor
enum LibraryWatchLater {
  /// Whether the title is planned, nil when the button is not shown. Observable.
  static func isPlanned(_ media: Media) -> Bool? {
    guard LibraryStore.isTrackable(media) else { return nil }
    guard let status = LibraryStore.shared.entry(of: media)?.status else { return false }
    return status == .planning ? true : nil
  }

  static func label(_ planned: Bool) -> String {
    planned ? "Remove from Watch Later" : "Watch Later"
  }
}

/// Square button of the banner and the details.
@MainActor
struct LibraryWatchLaterButton: View {
  let media: Media
  var size: CGFloat = 44

  var body: some View {
    if let planned = LibraryWatchLater.isPlanned(media) {
      Button {
        LibraryStore.shared.toggleWatchLater(media)
      } label: {
        Image(systemName: planned ? "clock.fill" : "clock")
          .font(.system(size: size * 0.4, weight: .semibold))
          .foregroundStyle(planned ? BrowsePalette.tertiary : Color.white)
          .frame(width: size, height: size)
          .background(BrowsePalette.cardStrong, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
      .buttonStyle(.plain)
      .accessibilityLabel(LibraryWatchLater.label(planned))
    }
  }
}

/// Entry of the context menus.
@MainActor
struct LibraryWatchLaterMenuButton: View {
  let media: Media

  var body: some View {
    if let planned = LibraryWatchLater.isPlanned(media) {
      Button {
        LibraryStore.shared.toggleWatchLater(media)
      } label: {
        Label(LibraryWatchLater.label(planned), systemImage: planned ? "minus.circle" : "clock")
      }
    }
  }
}

/// "Mark as watched" of an episode. Every episode before the last one watched counts as watched: the text says what
/// the button changes.
@MainActor
struct LibraryEpisodeMark {
  let media: Media
  /// Counted across the seasons.
  let episode: Int
  let seenEpisodes: Int

  /// Episodes watched, nil when the title can't be on a list (no account). Observable.
  static func seenEpisodes(_ media: Media) -> Int? {
    guard LibraryStore.isTrackable(media) else {
      return BrowseMediaInfo.canEditList(media) ? (BrowseMediaInfo.entry(media)?.progress ?? 0) : nil
    }
    guard let entry = LibraryStore.shared.entry(of: media), entry.status != nil else { return 0 }
    return entry.progress
  }

  var isSeen: Bool { episode <= seenEpisodes }

  var label: String {
    if media.isMovie { return isSeen ? "Mark as not watched" : "Mark as watched" }
    if isSeen { return episode < seenEpisodes ? "Mark as not watched from here" : "Mark as not watched" }
    return episode > seenEpisodes + 1 ? "Mark as watched up to here" : "Mark as watched"
  }

  func toggle() {
    let target = media
    let progress = isSeen ? episode - 1 : episode
    Task { @MainActor in
      if LibraryStore.isTrackable(target) {
        await LibraryStore.shared.setProgress(target, progress)
      } else {
        await MediaListService.shared.markProgress(target, progress)
      }
    }
  }
}

/// Eye button of an episode card.
@MainActor
struct LibraryEpisodeMarkButton: View {
  let mark: LibraryEpisodeMark

  var body: some View {
    Button {
      mark.toggle()
    } label: {
      Image(systemName: mark.isSeen ? "eye.slash" : "eye")
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .frame(width: 32, height: 32)
        .background(Circle().fill(Color.black.opacity(0.45)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(mark.label)
  }
}

/// The same for VoiceOver: an episode card is a single element.
@MainActor
struct LibraryEpisodeMarkAction: ViewModifier {
  let mark: LibraryEpisodeMark?

  func body(content: Content) -> some View {
    if let mark {
      content.accessibilityAction(named: Text(mark.label)) { mark.toggle() }
    } else {
      content
    }
  }
}
