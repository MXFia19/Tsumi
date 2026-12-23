import SwiftUI

// Sleep timer of the player (Services/SleepTimer.swift, PlayerPage.svelte): its menu in the bottom bar, and the card that
// says the playback is about to stop, then why it did.

/// Moon button and its menu, with the time left. The menu and the time are separate views: a menu redrawn while it is
/// open loses its scroll position, and the time changes every second in the last minute.
@MainActor
struct PlayerSleepMenu: View {
  let isMovie: Bool
  let onInteraction: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      PlayerSleepChoices(isMovie: isMovie, onInteraction: onInteraction)
      PlayerSleepTimeLeft()
    }
  }
}

@MainActor
private struct PlayerSleepChoices: View {
  let isMovie: Bool
  let onInteraction: () -> Void

  var body: some View {
    let choice = SleepTimer.shared.choice
    Menu {
      Section("Sleep Timer") {
        option("Off", nil, current: choice)
        ForEach(SleepTimer.minutes, id: \.self) { minutes in
          option("\(minutes) minutes", .minutes(minutes), current: choice)
        }
        option(isMovie ? "End of the movie" : "End of the episode", .episode, current: choice)
      }
    } label: {
      Image(systemName: choice == nil ? "moon" : "moon.fill")
        .font(.system(size: 19, weight: .semibold))
        .foregroundStyle(choice == nil ? Color.white : BrowsePalette.tertiary)
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
    }
    .accessibilityLabel("Sleep Timer")
  }

  private func option(_ title: String, _ value: SleepChoice?, current: SleepChoice?) -> some View {
    Button {
      onInteraction()
      SleepTimer.shared.set(value)
    } label: {
      if value == current {
        Label(title, systemImage: "checkmark")
      } else {
        Text(title)
      }
    }
  }
}

@MainActor
private struct PlayerSleepTimeLeft: View {
  var body: some View {
    let text = SleepTimer.shared.leftText
    if !text.isEmpty {
      Text(text)
        .font(.footnote.weight(.bold).monospacedDigit())
        .foregroundStyle(BrowsePalette.tertiary)
        .lineLimit(1)
        .fixedSize()
        .padding(.trailing, 4)
        .accessibilityLabel("Sleep timer: \(text) left")
    }
  }
}

/// "Stopping in 45 s", then "Stopped by the sleep timer" until the video plays again.
@MainActor
struct PlayerSleepCard: View {
  let controller: PlayerController

  var body: some View {
    let left = SleepTimer.shared.left
    let isStopping = (left ?? Int.max) <= SleepTimer.warning
    if controller.phase == .ready && (controller.slept || isStopping) {
      HStack(spacing: 10) {
        Image(systemName: "moon.fill")
          .font(.system(size: 17, weight: .semibold))
        if controller.slept {
          title("Stopped by the sleep timer")
          if !controller.hasEnded || controller.hasNext {
            button(controller.hasEnded ? "Next episode" : "Keep watching", isMain: true) { controller.keepWatching() }
          }
        } else {
          title("Stopping in \(left ?? 0) s")
          button("15 more minutes", isMain: true) { SleepTimer.shared.extend(15) }
          button("Turn off", isMain: false) { SleepTimer.shared.set(nil) }
        }
      }
      .foregroundStyle(.white)
      .padding(12)
      .background(Color(white: 0.1).opacity(0.94), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .accessibilityElement(children: .contain)
    }
  }

  private func title(_ text: String) -> some View {
    Text(text)
      .font(.subheadline.weight(.semibold).monospacedDigit())
      .lineLimit(1)
  }

  private func button(_ title: String, isMain: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(.subheadline.weight(isMain ? .bold : .semibold))
        .foregroundStyle(isMain ? Color.black : Color.white)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .frame(minHeight: 36)
        .background(Capsule().fill(Color.white.opacity(isMain ? 1 : 0.16)))
    }
    .buttonStyle(.plain)
  }
}
