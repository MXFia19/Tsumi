import Foundation
import Observation

// Port of common/modules/sleeptimer.js: the playback stops after a while, or at the end of the episode. One for the app:
// it goes on from one episode to the next. The player shows it and stops the playback (PlayerController, PlayerSleep.swift).

enum SleepChoice: Hashable {
  case minutes(Int)
  /// The end of the episode, or of the movie.
  case episode
}

@MainActor
@Observable
final class SleepTimer {
  static let shared = SleepTimer()

  static let minutes = [15, 30, 45, 60, 90]
  /// Seconds before the end from which the player offers more time.
  static let warning = 60

  /// What was chosen, nil: no timer.
  private(set) var choice: SleepChoice?
  /// Seconds left, nil without a timer and for the end of the episode.
  private(set) var left: Int?
  /// "29 min", "45 s", "" for the end of the episode. Changes less often than `left`: the player's bar follows it.
  private(set) var leftText = ""

  /// Stops the playback. False: not now (the next episode is loading), asked again a second later.
  @ObservationIgnored private var onSleep: (() -> Bool)?
  @ObservationIgnored private weak var player: AnyObject?
  @ObservationIgnored private var endsAt = Date.distantFuture
  @ObservationIgnored private var task: Task<Void, Never>?

  private init() {}

  /// The player the timer stops, the last one opened.
  func attach(_ player: AnyObject, onSleep: @escaping () -> Bool) {
    self.player = player
    self.onSleep = onSleep
  }

  func detach(_ player: AnyObject) {
    guard self.player === player else { return }
    self.player = nil
    onSleep = nil
  }

  func set(_ choice: SleepChoice?) {
    task?.cancel()
    task = nil
    self.choice = choice
    guard case .minutes(let minutes)? = choice else {
      show(nil)
      return
    }
    endsAt = Date().addingTimeInterval(Double(minutes) * 60)
    show(minutes * 60)
    task = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if Task.isCancelled { return }
        self?.tick()
      }
    }
  }

  /// More time, from now: the menu keeps the first choice.
  func extend(_ minutes: Int) {
    guard task != nil else { return }
    endsAt = Date().addingTimeInterval(Double(minutes) * 60)
    tick()
  }

  /// From the clock, not from the ticks: they stop while the app is suspended.
  func tick() {
    guard task != nil else { return }
    let seconds = max(0, Int(endsAt.timeIntervalSinceNow.rounded(.up)))
    if seconds > 0 {
      show(seconds)
    } else if onSleep?() ?? true {
      set(nil)
    }
  }

  /// Nothing starts by itself after this episode.
  var stopsAfterEpisode: Bool { choice == .episode }

  private func show(_ seconds: Int?) {
    if left != seconds { left = seconds }
    let text = Self.text(seconds)
    if leftText != text { leftText = text }
  }

  static func text(_ seconds: Int?) -> String {
    guard let seconds else { return "" }
    return seconds > warning ? "\((seconds + 59) / 60) min" : "\(seconds) s"
  }
}
