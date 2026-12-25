import SwiftUI

// Controls overlay of the player (top bar, middle buttons, seekbar and bottom bar of PlayerPage.svelte).

@MainActor
struct PlayerControlsOverlay: View {
  let controller: PlayerController
  /// Any interaction restarts the auto-hide timer (resetImmerse).
  let onInteraction: () -> Void
  let onShowEpisodes: () -> Void
  let onImportSubtitles: () -> Void
  let onShowSubtitleOffset: () -> Void
  let onShowKeybinds: () -> Void
  /// Opens the Watch Together panel; the button only shows while in a lobby.
  var onShowWatchTogether: (() -> Void)? = nil
  /// "Search Online Subtitles…" (PlayerOnlineSubtitles.swift).
  var onSearchOnlineSubtitles: (() -> Void)? = nil
  /// Locks the screen against touches by mistake (PlayerLockLayer).
  var onLock: (() -> Void)? = nil

  var body: some View {
    ZStack {
      VStack(spacing: 0) {
        LinearGradient(colors: [Color.black.opacity(0.75), Color.clear], startPoint: .top, endPoint: .bottom)
          .frame(height: 150)
        Spacer(minLength: 0)
        LinearGradient(colors: [Color.clear, Color.black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
          .frame(height: 190)
      }
      .ignoresSafeArea()
      .allowsHitTesting(false)

      VStack(spacing: 0) {
        topBar
        Spacer(minLength: 0)
        if controller.isReady && !controller.isLoadingEpisode && controller.fillerPrompt == nil {
          centerControls
        }
        Spacer(minLength: 0)
        bottomBar
      }
      .padding(.horizontal, 18)
      .padding(.vertical, 8)
    }
    .foregroundStyle(.white)
  }

  // MARK: - Top bar

  private var topBar: some View {
    HStack(alignment: .center, spacing: 12) {
      iconButton("xmark", label: "Exit", size: 22) { controller.close() }
      if controller.canMinimize {
        // Leaves the player without stopping it: in-app miniplayer (Miniplayer.svelte).
        iconButton("chevron.down", label: "Minimize", size: 20) { controller.minimize() }
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(controller.displayTitle)
          .font(.headline)
          .lineLimit(1)
        if let line = controller.episodeLine {
          Text(line)
            .font(.subheadline)
            .foregroundStyle(.white.opacity(0.7))
            .lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      if let onShowWatchTogether, WatchTogetherClient.shared.isInLobby {
        W2GPlayerButton(unread: WatchTogetherClient.shared.unreadCount) {
          onInteraction()
          onShowWatchTogether()
        }
      }
      if let onLock {
        iconButton("lock.fill", label: "Lock Screen") { onLock() }
      }
      if controller.canOpenDetails {
        iconButton("eye", label: "Now Playing") { controller.openDetails() }
      }
      PlayerAirPlayButton()
        .frame(width: 40, height: 40)
        .accessibilityLabel("AirPlay")
      if controller.isPictureInPictureSupported {
        iconButton(controller.isPictureInPictureActive ? "pip.exit" : "pip.enter", label: "Popout Window") {
          controller.togglePictureInPicture()
        }
        .disabled(!controller.isPictureInPicturePossible && !controller.isPictureInPictureActive)
        .opacity(controller.isPictureInPicturePossible || controller.isPictureInPictureActive ? 1 : 0.4)
      }
    }
  }

  // MARK: - Middle

  private var playIcon: String {
    if controller.hasEnded { return "arrow.clockwise" }
    return controller.isPlaying ? "pause.fill" : "play.fill"
  }

  private var centerControls: some View {
    HStack(spacing: 34) {
      centerButton("gobackward", size: 28, label: "Rewind") { controller.rewind() }
      centerButton("backward.end.fill", size: 28, label: "Last") {
        Task { await controller.playPrevious() }
      }
      .opacity(controller.hasLast ? 1 : 0)
      .disabled(!controller.hasLast)
      centerButton(playIcon, size: 50, label: "Play/Pause") { controller.togglePlayPause() }
      centerButton("forward.end.fill", size: 28, label: "Next") {
        Task { await controller.playNext() }
      }
      .opacity(controller.hasNext ? 1 : 0)
      .disabled(!controller.hasNext)
      centerButton("goforward", size: 28, label: "Seek") { controller.forward() }
    }
  }

  private func centerButton(_ systemName: String, size: CGFloat, label: String, action: @escaping () -> Void) -> some View {
    Button {
      onInteraction()
      action()
    } label: {
      Image(systemName: systemName)
        .font(.system(size: size, weight: .semibold))
        .frame(width: size + 30, height: size + 30)
        .contentShape(Rectangle())
        .shadow(color: .black.opacity(0.5), radius: 6)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }

  // MARK: - Bottom bar

  private var timeLabel: String {
    let total = controller.safeDuration
    let full = PlayerTime.full(for: total)
    let time = controller.displayTime
    // Whole seconds: the two times change together, whatever the fraction of the duration.
    let left = total.rounded(.down) - time.rounded(.down)
    return "\(PlayerTime.format(time, full: full)) / \(PlayerTime.format(left, full: full))"
  }

  private var bottomBar: some View {
    VStack(spacing: 4) {
      PlayerScrubber(controller: controller, onInteraction: onInteraction)
        .frame(height: 30)
      HStack(spacing: 6) {
        Text(timeLabel)
          .font(.system(size: 14, weight: .medium).monospacedDigit())
        if controller.playbackRate != 1 {
          Text(String(format: "x%.1f", Double(controller.playbackRate)))
            .font(.system(size: 14, weight: .medium).monospacedDigit())
            .padding(.leading, 8)
        }
        Spacer(minLength: 4)
        PlayerMenuButtons(
          controller: controller,
          onInteraction: onInteraction,
          onShowEpisodes: onShowEpisodes,
          onImportSubtitles: onImportSubtitles,
          onShowSubtitleOffset: onShowSubtitleOffset,
          onShowKeybinds: onShowKeybinds,
          onSearchOnlineSubtitles: onSearchOnlineSubtitles
        )
        .equatable()
      }
    }
  }

  // MARK: - Helpers

  private func iconButton(_ systemName: String, label: String, size: CGFloat = 19, action: @escaping () -> Void) -> some View {
    Button {
      onInteraction()
      action()
    } label: {
      Image(systemName: systemName)
        .font(.system(size: size, weight: .semibold))
        .frame(width: 40, height: 40)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(label)
  }
}

/// Servers, audio, subtitles, speed, episodes and More at the end of the bottom bar. A view of its own, kept out of
/// the bar's redraws (`.equatable()`): the bar shows the time and is redrawn ten times a second while playing, and a
/// menu rebuilt while it is open goes back to where it opened, so a menu taller than the screen (More, or many
/// subtitle tracks, on an iPhone in landscape) could not be scrolled. The menus still follow what they show
/// (Observation: the values are read in `body`).
@MainActor
struct PlayerMenuButtons: View, Equatable {
  let controller: PlayerController
  let onInteraction: () -> Void
  let onShowEpisodes: () -> Void
  let onImportSubtitles: () -> Void
  let onShowSubtitleOffset: () -> Void
  let onShowKeybinds: () -> Void
  let onSearchOnlineSubtitles: (() -> Void)?

  /// Same player: nothing to redraw (the actions only open the player's sheets and panels, the same for the
  /// player's whole life).
  nonisolated static func == (lhs: PlayerMenuButtons, rhs: PlayerMenuButtons) -> Bool {
    lhs.controller === rhs.controller
  }

  var body: some View {
    HStack(spacing: 6) {
      if controller.session.servers.count > 1 {
        serverMenu
      }
      if controller.audioTracks.count > 1 {
        audioMenu
      }
      subtitleMenu
      speedMenu
      if controller.canLoadEpisodes || !controller.episodeList.isEmpty {
        Button {
          onInteraction()
          onShowEpisodes()
        } label: {
          menuIcon("list.bullet")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Episodes")
      }
      PlayerSleepMenu(isMovie: controller.session.media.isMovie, onInteraction: onInteraction)
      moreMenu
    }
  }

  private var serverMenu: some View {
    let active = controller.activeServerIndex
    return Menu {
      Section("Servers") {
        ForEach(controller.session.servers.indices, id: \.self) { index in
          Button {
            onInteraction()
            controller.switchServer(to: index)
          } label: {
            menuLabel(controller.serverName(index), selected: index == active)
          }
        }
      }
    } label: {
      menuIcon("server.rack")
    }
    .accessibilityLabel("Servers")
  }

  private var audioMenu: some View {
    let selected = controller.selectedAudioTrack
    let tracks = controller.audioTracks
    return Menu {
      Section("Audio Tracks") {
        ForEach(tracks) { track in
          Button {
            onInteraction()
            controller.selectAudio(track.id)
          } label: {
            // "Main (French)": the language is added when the name does not already say it (PC audioTrackLabel).
            menuLabel(PlayerLanguage.audioLabel(name: track.name, tag: track.languageTag, index: track.id), selected: selected == track.id)
          }
        }
      }
    } label: {
      menuIcon("waveform")
    }
    .accessibilityLabel("Audio Tracks")
  }

  private var subtitleMenu: some View {
    let choice = controller.subtitleChoice
    let embedded = controller.embeddedSubtitleTracks
    let external = controller.externalSubtitleTracks
    let subtitleSize = AppSettings.shared.values.subtitleSize
    return Menu {
      Section("Subtitles") {
        Button {
          onInteraction()
          controller.selectSubtitle(.off)
        } label: {
          menuLabel("OFF", selected: choice == .off)
        }
        ForEach(embedded) { track in
          Button {
            onInteraction()
            controller.selectSubtitle(.embedded(track.id))
          } label: {
            menuLabel(track.name, selected: choice == .embedded(track.id))
          }
        }
        ForEach(external) { track in
          Button {
            onInteraction()
            controller.selectSubtitle(.external(track.id))
          } label: {
            menuLabel(track.name, selected: choice == .external(track.id))
          }
        }
      }
      Section {
        if let onSearchOnlineSubtitles {
          Button {
            onInteraction()
            onSearchOnlineSubtitles()
          } label: {
            Label("Search Online Subtitles…", systemImage: "globe")
          }
        }
        Button {
          onInteraction()
          onImportSubtitles()
        } label: {
          Label("Add Subtitles", systemImage: "doc.badge.plus")
        }
        Button {
          onInteraction()
          controller.pasteSubtitles()
        } label: {
          Label("Paste Subtitles", systemImage: "doc.on.clipboard")
        }
        Button {
          onInteraction()
          onShowSubtitleOffset()
        } label: {
          Label("Subtitle Offset", systemImage: "plus.forwardslash.minus")
        }
        Menu {
          ForEach(PlayerSubtitleStyle.sizes, id: \.0) { size in
            Button {
              onInteraction()
              controller.setSubtitleSize(size.0)
            } label: {
              menuLabel(size.1, selected: subtitleSize == size.0)
            }
          }
        } label: {
          Label("Text Size", systemImage: "textformat.size")
        }
      }
    } label: {
      menuIcon(choice == .off ? "captions.bubble" : "captions.bubble.fill")
    }
    .accessibilityLabel("Subtitles")
  }

  private var speedMenu: some View {
    let current = controller.playbackRate
    return Menu {
      Section("Playback Speed") {
        ForEach(PlayerController.speedOptions, id: \.self) { rate in
          Button {
            onInteraction()
            controller.setRate(rate)
          } label: {
            menuLabel(PlayerController.rateLabel(rate), selected: abs(current - rate) < 0.001)
          }
        }
      }
    } label: {
      menuIcon("speedometer")
    }
    .accessibilityLabel("Playback Speed")
  }

  private var moreMenu: some View {
    let videoFill = controller.videoFill
    let canOpenDetails = controller.canOpenDetails
    let download = controller.onDownloadEpisode
    let mobile = ServiceNetworkMonitor.shared.isMetered
    let limits = mobile ? PlayerQualityLimit.mobileOptions : PlayerQualityLimit.options
    let limit = mobile ? AppSettings.shared.values.streamQualityMobile : AppSettings.shared.values.streamQuality
    return Menu {
      if controller.hasQualityLimit {
        Menu {
          Section(mobile ? "On Mobile Data" : "On Wi-Fi") {
            ForEach(limits, id: \.0) { option in
              Button {
                onInteraction()
                controller.setQualityLimit(option.0, mobile: mobile)
              } label: {
                menuLabel(option.1, selected: limit == option.0)
              }
            }
          }
        } label: {
          Label("Quality", systemImage: "slider.horizontal.3")
        }
      }
      Button {
        onInteraction()
        controller.skip()
      } label: {
        Label("Skip Intro/90s", systemImage: "forward.end.alt")
      }
      Menu {
        ForEach(PlayerExternalApp.allCases) { app in
          Button(app.name) {
            controller.openInExternalPlayer(app)
          }
        }
      } label: {
        Label("External Player", systemImage: "arrow.up.forward.app")
      }
      Button {
        onInteraction()
        controller.toggleVideoFill()
      } label: {
        menuLabel("Video Cover", selected: videoFill)
      }
      Button {
        onInteraction()
        controller.toggleStats()
      } label: {
        Label("Toggle Stats", systemImage: "chart.bar")
      }
      Button {
        onInteraction()
        controller.takeScreenshot()
      } label: {
        Label("Save Screenshot to Clipboard", systemImage: "camera")
      }
      if canOpenDetails {
        Button {
          controller.openDetails()
        } label: {
          Label("Now Playing", systemImage: "eye")
        }
      }
      if let download {
        Button {
          onInteraction()
          download()
        } label: {
          Label("Download Episode", systemImage: "arrow.down.to.line")
        }
      }
      Button {
        onShowKeybinds()
      } label: {
        Label("Keybinds", systemImage: "keyboard")
      }
    } label: {
      menuIcon("ellipsis.circle")
    }
    .accessibilityLabel("More")
  }

  // MARK: - Helpers

  @ViewBuilder
  private func menuLabel(_ title: String, selected: Bool) -> some View {
    if selected {
      Label(title, systemImage: "checkmark")
    } else {
      Text(title)
    }
  }

  private func menuIcon(_ systemName: String) -> some View {
    Image(systemName: systemName)
      .font(.system(size: 19, weight: .semibold))
      .foregroundStyle(.white)
      .frame(width: 40, height: 40)
      .contentShape(Rectangle())
  }
}

/// Seekbar with buffered range, chapter marks, skippable chapters and a scrub preview (perfect-seekbar).
@MainActor
struct PlayerScrubber: View {
  let controller: PlayerController
  let onInteraction: () -> Void
  @State private var dragFraction: CGFloat?
  /// True while the finger is down. Reset by SwiftUI also when the drag is cancelled (system gesture, a sheet
  /// or alert taking the touch), where `onEnded` never runs: the scrub is then ended where it was.
  @GestureState private var dragging = false

  init(controller: PlayerController, onInteraction: @escaping () -> Void) {
    self.controller = controller
    self.onInteraction = onInteraction
  }

  var body: some View {
    GeometryReader { proxy in
      let width = max(proxy.size.width, 1)
      let total = controller.safeDuration
      let progress: CGFloat = total > 0 ? CGFloat(min(max(controller.displayTime / total, 0), 1)) : 0
      let fraction = dragFraction ?? progress
      let buffered: CGFloat = total > 0 ? CGFloat(min(max(controller.bufferedTime / total, 0), 1)) : 0
      let accent: Color = controller.isEpisodeWatched ? Color.green.opacity(0.8) : Color.accentColor
      let segments = controller.scrubberSegments
      let knob: CGFloat = dragFraction == nil ? 12 : 18

      ZStack(alignment: .leading) {
        Capsule()
          .fill(Color.white.opacity(0.22))
          .frame(width: width, height: 4)
        Capsule()
          .fill(Color.white.opacity(0.45))
          .frame(width: width * buffered, height: 4)
        ForEach(segments) { segment in
          if segment.skippable {
            Rectangle()
              .fill(Color.yellow.opacity(0.4))
              .frame(width: max(width * CGFloat(segment.end - segment.start), 1), height: 4)
              .offset(x: width * CGFloat(segment.start))
          }
        }
        Capsule()
          .fill(accent)
          .frame(width: width * fraction, height: 4)
        ForEach(segments) { segment in
          if segment.start > 0 {
            Rectangle()
              .fill(Color.black.opacity(0.8))
              .frame(width: 2, height: 6)
              .offset(x: width * CGFloat(segment.start) - 1)
          }
        }
        Circle()
          .fill(accent)
          .frame(width: knob, height: knob)
          .offset(x: width * fraction - knob / 2)
      }
      .frame(width: width, height: proxy.size.height)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 0)
          .updating($dragging) { _, state, _ in
            state = true
          }
          .onChanged { value in
            let newFraction = min(max(value.location.x / width, 0), 1)
            // Also after the controller ended a scrub itself (app resigned active) while the finger stayed down.
            if dragFraction == nil || !controller.isScrubbing { controller.beginScrubbing() }
            dragFraction = newFraction
            onInteraction()
            controller.scrub(to: Double(newFraction) * total)
          }
          .onEnded { value in
            let newFraction = min(max(value.location.x / width, 0), 1)
            dragFraction = nil
            controller.endScrubbing(at: Double(newFraction) * total)
            onInteraction()
          }
      )
      .onChange(of: dragging) { _, active in
        // Cancelled drag (no onEnded): ends at the last scrubbed position.
        guard !active, dragFraction != nil else { return }
        dragFraction = nil
        controller.finishScrubbing()
      }
      .onDisappear {
        dragFraction = nil
        controller.finishScrubbing()
      }
      .overlay(alignment: .topLeading) {
        if let dragFraction {
          let bubbleWidth: CGFloat = 168
          let x = min(max(width * dragFraction - bubbleWidth / 2, 0), max(width - bubbleWidth, 0))
          previewBubble(time: Double(dragFraction) * total)
            .frame(width: bubbleWidth)
            .offset(x: x, y: controller.scrubPreview == nil ? -58 : -150)
            .allowsHitTesting(false)
        }
      }
    }
  }

  private func previewBubble(time: Double) -> some View {
    VStack(spacing: 4) {
      if let image = controller.scrubPreview {
        Image(uiImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(width: 156)
          .clipShape(RoundedRectangle(cornerRadius: 6))
      }
      Text(PlayerTime.format(time, full: PlayerTime.full(for: controller.safeDuration)))
        .font(.caption.monospacedDigit().weight(.semibold))
      if let chapter = controller.chapterTitle(at: time) {
        Text(chapter)
          .font(.caption2)
          .lineLimit(1)
      }
    }
    .foregroundStyle(.white)
    .padding(6)
    .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 8))
  }
}
