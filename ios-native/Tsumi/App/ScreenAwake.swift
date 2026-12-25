import UIKit

/// Keeps the iPhone from locking itself while something needs the screen on. Each user has its own reason: closing the
/// player no longer turns the lock back on under downloads that only run while the app is open, and the other way round.
@MainActor
enum ScreenAwake {
  enum Reason: Hashable {
    case player
    case downloads
  }

  private static var reasons: Set<Reason> = []

  static func set(_ reason: Reason, _ isNeeded: Bool) {
    if isNeeded { reasons.insert(reason) } else { reasons.remove(reason) }
    UIApplication.shared.isIdleTimerDisabled = !reasons.isEmpty
  }
}
