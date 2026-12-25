import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit

// Swipe up or down on the video: brightness on the left half, volume on the right half; and the screen lock against
// touches by mistake. iOS only.

/// Level being changed by a swipe.
struct PlayerLevelFeedback: Equatable {
  enum Kind { case brightness, volume }
  var kind: Kind
  var value: Double
}

@MainActor
@Observable
final class PlayerLevels {
  private(set) var feedback: PlayerLevelFeedback?

  private struct Swipe {
    var start: CGPoint
    /// Movement already made when the swipe is recognized.
    var origin: CGFloat
    /// nil: not a swipe for us (sideways, from the edge of the screen).
    var kind: PlayerLevelFeedback.Kind?
    var base: Double = 0
    var lastValue: Double = 0
  }

  @ObservationIgnored private var swipe: Swipe?
  @ObservationIgnored private var hideTask: Task<Void, Never>?
  /// Brightness before the first swipe, given back when the player or the app is left.
  @ObservationIgnored private var originalBrightness: CGFloat?
  @ObservationIgnored private var chosenBrightness: CGFloat?
  @ObservationIgnored private var restoredBrightness: CGFloat?
  @ObservationIgnored fileprivate weak var volumeView: MPVolumeView?

  /// Part of the height from the top and the bottom left to Notification Center and the Home gesture.
  private static let edge: CGFloat = 0.1
  /// Part of the height for the whole range.
  private static let range: CGFloat = 0.75

  func changed(_ value: DragGesture.Value, in size: CGSize, controller: PlayerController) {
    if swipe?.start != value.startLocation { swipe = begin(value, in: size) }
    guard var current = swipe, let kind = current.kind, size.height > 0 else { return }
    let delta = Double(-(value.translation.height - current.origin) / (size.height * Self.range))
    let level = min(max(current.base + delta, 0), 1)
    // Past the end: going back answers at once.
    if level == 0 || level == 1 { current.base = level - delta }
    let raises = level > current.lastValue || (level == 1 && delta > 0)
    current.lastValue = level
    swipe = current
    switch kind {
    case .brightness: setBrightness(level)
    case .volume: setVolume(level, raises: raises, controller: controller)
    }
    show(PlayerLevelFeedback(kind: kind, value: level))
  }

  func ended() {
    // The first step may have come before the access to the volume.
    if let swipe, swipe.kind == .volume, let slider = volumeSlider, swipe.lastValue != swipe.base { apply(swipe.lastValue, to: slider) }
    swipe = nil
  }

  private func begin(_ value: DragGesture.Value, in size: CGSize) -> Swipe {
    var started = Swipe(start: value.startLocation, origin: value.translation.height)
    let height = value.startLocation.y / max(size.height, 1)
    guard abs(value.translation.height) > abs(value.translation.width) * 1.3, height > Self.edge, height < 1 - Self.edge else { return started }
    let kind: PlayerLevelFeedback.Kind = value.startLocation.x < size.width / 2 ? .brightness : .volume
    started.kind = kind
    started.base = kind == .brightness ? Double(UIScreen.main.brightness) : Double(AVAudioSession.sharedInstance().outputVolume)
    started.lastValue = started.base
    return started
  }

  // MARK: Brightness

  private func setBrightness(_ value: Double) {
    if originalBrightness == nil { originalBrightness = UIScreen.main.brightness }
    chosenBrightness = CGFloat(value)
    UIScreen.main.brightness = CGFloat(value)
  }

  /// The player or the app is left.
  func restoreBrightness() {
    guard let original = originalBrightness else { return }
    originalBrightness = nil
    restoredBrightness = original
    UIScreen.main.brightness = original
  }

  /// Back in the app with the player still open.
  func reapplyBrightness() {
    guard originalBrightness == nil, let chosen = chosenBrightness else { return }
    // Changed meanwhile (Control Center): that choice stays.
    if let restored = restoredBrightness, abs(UIScreen.main.brightness - restored) > 0.02 {
      chosenBrightness = nil
      return
    }
    setBrightness(Double(chosen))
  }

  // MARK: Volume

  /// Volume of the iPhone: its only access is the slider of MPVolumeView, on screen during the swipe.
  private func setVolume(_ value: Double, raises: Bool, controller: PlayerController) {
    if raises, controller.isMuted { controller.toggleMute() }
    if let slider = volumeSlider { apply(value, to: slider) }
  }

  private var volumeSlider: UISlider? { volumeView?.subviews.compactMap { $0 as? UISlider }.first }

  private func apply(_ value: Double, to slider: UISlider) {
    slider.setValue(Float(value), animated: false)
    slider.sendActions(for: .valueChanged)
  }

  private func show(_ value: PlayerLevelFeedback) {
    feedback = value
    hideTask?.cancel()
    hideTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 900_000_000)
      if !Task.isCancelled { self?.feedback = nil }
    }
  }
}

/// Bar at the top of the video while the level changes.
@MainActor
struct PlayerLevelIndicator: View {
  let levels: PlayerLevels

  var body: some View {
    if let feedback = levels.feedback {
      ZStack {
        if feedback.kind == .volume {
          // On screen, iOS gives access to the volume and does not show its own indicator.
          PlayerVolumeAccess(levels: levels)
            .frame(width: 1, height: 1)
            .opacity(0.02)
        }
        VStack {
          HStack(spacing: 10) {
            Image(systemName: icon(feedback))
              .frame(width: 24)
            ProgressView(value: feedback.value)
              .tint(.white)
              .frame(width: 130)
            Text("\(Int((feedback.value * 100).rounded()))%")
              .font(.footnote.monospacedDigit())
              .frame(width: 42, alignment: .trailing)
          }
          .foregroundStyle(.white)
          .padding(.horizontal, 16)
          .padding(.vertical, 9)
          .background(Capsule().fill(Color.black.opacity(0.6)))
          .padding(.top, 72)
          Spacer(minLength: 0)
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
    }
  }

  private func icon(_ feedback: PlayerLevelFeedback) -> String {
    switch feedback.kind {
    case .brightness: return feedback.value < 0.5 ? "sun.min.fill" : "sun.max.fill"
    case .volume: return feedback.value == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }
  }
}

private struct PlayerVolumeAccess: UIViewRepresentable {
  let levels: PlayerLevels

  func makeUIView(context: Context) -> MPVolumeView {
    let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 100, height: 30))
    levels.volumeView = view
    return view
  }

  func updateUIView(_ view: MPVolumeView, context: Context) {}
}

/// Locked screen: covers the player, a tap shows the unlock button for a moment.
@MainActor
struct PlayerLockLayer: View {
  @Binding var showsButton: Bool
  let onTap: () -> Void
  let onUnlock: () -> Void

  var body: some View {
    ZStack(alignment: .bottom) {
      Color.clear
        .contentShape(Rectangle())
        .ignoresSafeArea()
        .onTapGesture(perform: onTap)
        .accessibilityHidden(true)
      Button(action: onUnlock) {
        Label("Unlock", systemImage: "lock.open.fill")
          .font(.headline)
          .foregroundStyle(.white)
          .padding(.horizontal, 22)
          .padding(.vertical, 12)
          .background(Capsule().fill(Color.black.opacity(0.65)))
      }
      .buttonStyle(.plain)
      .padding(.bottom, 32)
      // Never fully hidden: VoiceOver would not find it.
      .opacity(showsButton ? 1 : 0.02)
      .allowsHitTesting(showsButton || UIAccessibility.isVoiceOverRunning)
    }
    .animation(.easeInOut(duration: 0.2), value: showsButton)
  }
}
