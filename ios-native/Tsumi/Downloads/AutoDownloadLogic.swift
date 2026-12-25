import Foundation

/// Place of an episode in its title: season 0 for anime, whose episodes are numbered in one go. Shows are followed by
/// season and episode: their absolute numbers move when TMDB adds an episode to an older season.
struct AutoDownloadMark: Codable, Hashable, Comparable {
  var season: Int
  var episode: Int

  static func < (left: AutoDownloadMark, right: AutoDownloadMark) -> Bool {
    (left.season, left.episode) < (right.season, right.episode)
  }
}

/// Rules of the automatic downloads, without any I/O.
enum AutoDownloadLogic {
  /// A released episode the source still does not have after this long is given up.
  static let patience: TimeInterval = 14 * 24 * 3600
  /// Episodes released at once after a long absence: only the first ones, not a whole season by surprise.
  static let maxNew = 12

  /// Released episodes after `last`, oldest first, once each.
  static func fresh(_ released: [AutoDownloadMark], after last: AutoDownloadMark) -> [AutoDownloadMark] {
    Array(Set(released.filter { $0 > last })).sorted().prefix(maxNew).map { $0 }
  }

  /// Wait before asking the source again: it usually has the episode a few hours after its release.
  static func retryDelay(waitingFor age: TimeInterval) -> TimeInterval {
    if age < 24 * 3600 { return 30 * 60 }
    return age < 3 * 24 * 3600 ? 3 * 3600 : 12 * 3600
  }

  static func isGivenUp(waitingFor age: TimeInterval) -> Bool { age > patience }
}
