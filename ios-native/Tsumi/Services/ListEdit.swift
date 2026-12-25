import Foundation

/// A change of an AniList / MyAnimeList entry that can wait for the connection (DownloadProgressQueue).
struct ListEdit: Codable, Hashable {
  var status: ListStatus
  var progress: Int
  /// AniList: 0-100, MyAnimeList: 0-10 (ListEntryInput). nil: not changed, not sent.
  var scoreRaw: Int?
  /// nil: not changed, not sent.
  var repeatCount: Int?
  var startedAt: FuzzyDate?
  var completedAt: FuzzyDate?
  /// Missing dates are erased (undo, episode marked as not watched) instead of kept.
  var clearsDates = false
  /// The title is removed from the list.
  var isDelete = false
  // Optional: missing in the changes kept by older versions.
  /// The user changed something else: the progress / status of the service when it is sent stays.
  var keepsProgress: Bool?
  var keepsStatus: Bool?
  /// An undo: the synced profiles got theirs back on their own.
  var skipsProfiles: Bool?

  static let delete = ListEdit(status: .current, progress: 0, isDelete: true)
}

enum ListEditLogic {
  /// Status (and rewatch count, when it changes) of an entry whose progress is set to `progress` from the episode list.
  static func marked(_ existing: ListEntry?, progress: Int, episodes: Int, released: Bool) -> (status: ListStatus, repeatCount: Int?) {
    let rewatching = existing?.status == .repeating
    if released, episodes > 0, progress >= episodes {
      return (.completed, rewatching ? (existing?.repeatCount ?? 0) + 1 : nil)
    }
    return (rewatching ? .repeating : .current, nil)
  }

  /// One waiting update, as the queue sees it: an episode watched in the player, or a change of the user (`episode` nil).
  struct Waiting: Hashable {
    var key: String
    var media: String
    var episode: Int?
  }

  /// Watched episodes that need no request: a later one of the same title is sent anyway, with no change of the user
  /// in between. `updates`: oldest first.
  static func superseded(_ updates: [Waiting]) -> Set<String> {
    var result: Set<String> = []
    var next: [String: Int] = [:]
    for update in updates.reversed() {
      guard let episode = update.episode else {
        next[update.media] = nil
        continue
      }
      if let later = next[update.media], later >= episode {
        result.insert(update.key)
      } else {
        next[update.media] = episode
      }
    }
    return result
  }
}
