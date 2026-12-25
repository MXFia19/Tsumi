import SwiftUI

// Settings > Player (common/routes/settings/tabs/PlayerTab.svelte); Watch Together is in Settings > Social
// (ShellSocialSettingsView.swift), auto-complete in Settings > Trackers (ShellSyncSettingsView.swift). The libass options (default font,
// missing fonts, fast rendering, render resolution), Deband and the external player executable do not
// exist on iOS; "Auto Picture in Picture" is the iOS addition of the player module.

@MainActor
struct ShellPlayerSettingsView: View {
  var body: some View {
    _ = AppSettings.shared.values
    return Form {
      Section {
        ShellSettingPicker(
          title: "Preferred Subtitle Language",
          description: "What subtitle language to automatically select when a video is loaded if it exists. This won't find sources with this language automatically. If not found defaults to English.",
          options: ShellPlayerSettingsView.subtitleLanguages,
          selection: ShellBind.value(\.subtitleLanguage)
        )
        ShellSettingToggle(
          title: "Automatic Online Subtitles",
          description: "Automatically adds online subtitles in your Preferred Subtitle Language (English when it is set to None) when the video's source doesn't provide any. You can always search online subtitles from the player's subtitle menu.",
          isOn: ShellBind.value(\.onlineSubtitlesAuto)
        )
      } header: {
        Text("Language Settings")
      }
      ShellSubtitleAppearanceSection()
      ShellStreamingQualitySection()
      ShellPlaybackSettingsSection()
      ShellPictureInPictureSection()
    }
    .navigationTitle("Player")
  }

  static let subtitleLanguages: [ShellOption] = [
    ShellOption("", "None"),
    ShellOption("eng", "English"),
    ShellOption("jpn", "Japanese"),
    ShellOption("chi", "Chinese"),
    ShellOption("por", "Portuguese"),
    ShellOption("spa", "Spanish (Spain)"),
    ShellOption("lat", "Spanish (Latin America)"),
    ShellOption("ger", "German"),
    ShellOption("pol", "Polish"),
    ShellOption("cze", "Czech"),
    ShellOption("dan", "Danish"),
    ShellOption("gre", "Greek"),
    ShellOption("fin", "Finnish"),
    ShellOption("fre", "French"),
    ShellOption("hun", "Hungarian"),
    ShellOption("ita", "Italian"),
    ShellOption("kor", "Korean"),
    ShellOption("dut", "Dutch"),
    ShellOption("nor", "Norwegian"),
    ShellOption("rum", "Romanian"),
    ShellOption("rus", "Russian"),
    ShellOption("slo", "Slovak"),
    ShellOption("swe", "Swedish"),
    ShellOption("ara", "Arabic"),
    ShellOption("idn", "Indonesian")
  ]
}

/// Look of the subtitles, with an example (PlayerSubtitleStyle).
@MainActor
struct ShellSubtitleAppearanceSection: View {
  var body: some View {
    let style = PlayerSubtitleStyle(AppSettings.shared.values)
    return Section {
      GeometryReader { proxy in
        PlayerSubtitleOverlay(
          cues: [PlayerSubtitleCue(id: 0, start: 0, end: 1, text: "This is how subtitles look.", isTop: false, italic: false)],
          size: proxy.size,
          raised: false,
          style: style
        )
      }
      .frame(height: 150)
      .background(LinearGradient(colors: [.indigo, .orange], startPoint: .top, endPoint: .bottom))
      .listRowInsets(EdgeInsets())
      .accessibilityHidden(true)
      picker("Text Size", "Size of the subtitles. Also in the player's subtitle menu.", PlayerSubtitleStyle.sizes, \.subtitleSize)
      picker("Text Color", "Color of the subtitles.", PlayerSubtitleStyle.colors, \.subtitleColor)
      picker("Background", "Black box behind the text, easier to read on a bright picture.", PlayerSubtitleStyle.backgrounds, \.subtitleBackground)
      picker("Position", "Moves the subtitles up.", PlayerSubtitleStyle.heights, \.subtitleHeight)
      ShellSettingToggle(
        title: "Also for Styled Subtitles",
        description: "Many anime subtitles (ASS) come with their own fonts and colors. Turn this on to use your choices for their dialogue too. Signs placed on the picture keep their look.",
        isOn: ShellBind.value(\.subtitleOverrideStyled)
      )
    } header: {
      Text("Subtitle Appearance")
    }
    .onChange(of: style) { _, _ in
      PlayerPresentation.shared.controller?.applyAppearance()
    }
  }

  private func picker(_ title: String, _ description: String, _ options: [(String, String)], _ value: WritableKeyPath<SettingsValues, String>) -> some View {
    ShellSettingPicker(title: title, description: description, options: options.map { ShellOption($0.0, $0.1) }, selection: ShellBind.value(value))
  }
}

/// Highest quality of the streams (PlayerQualityLimit).
@MainActor
struct ShellStreamingQualitySection: View {
  var body: some View {
    let values = AppSettings.shared.values
    return Section {
      ShellSettingPicker(
        title: "Highest Quality",
        description: "A lower quality loads faster. The quality still goes down by itself when the connection is slow.",
        options: PlayerQualityLimit.options.map { ShellOption($0.0, $0.1) },
        selection: ShellBind.value(\.streamQuality)
      )
      ShellSettingPicker(
        title: "Highest Quality on Mobile Data",
        description: "Lower it to use less of your data plan. It can't go above the one set just before.",
        options: PlayerQualityLimit.mobileOptions.map { ShellOption($0.0, $0.1) },
        selection: ShellBind.value(\.streamQualityMobile)
      )
    } header: {
      Text("Streaming Quality")
    } footer: {
      Text("Only for sources that offer several qualities in one stream. When a source has one server per quality, choose the server. Downloads have their own setting.")
    }
    .onChange(of: values.streamQuality + values.streamQualityMobile) { _, _ in
      PlayerPresentation.shared.controller?.applyAppearance()
    }
  }
}

/// "Playback Settings" group.
@MainActor
struct ShellPlaybackSettingsSection: View {
  var body: some View {
    let holdSpeedUp = AppSettings.shared.values.playerHoldSpeedUp
    return Section {
      ShellSettingToggle(
        title: "Autoplay Next Episode",
        description: "Automatically starts playing next episode when a video ends.",
        isOn: ShellBind.value(\.playerAutoplay)
      )
      ShellSettingToggle(
        title: "Pause On Lost Focus",
        description: "Pauses/Resumes video playback when tabbing in/out of the app.",
        isOn: ShellBind.value(\.playerPause)
      )
      ShellSettingCard(
        title: "Seek Duration",
        description: "Seconds to skip forward or backward when using the seek buttons or keyboard shortcuts. Higher values might negatively impact buffering speeds."
      ) {
        ShellClampedNumberField(value: ShellBind.value(\.playerSeek), range: 0.2...360, step: 0.1, unit: "sec")
      }
      ShellSettingToggle(
        title: "Auto-Skip Intro/Outro",
        description: "Attempt to automatically skip intros, recaps, credits and previews. Skip times come from the video file when it has chapters, otherwise from AniSkip (anime) and TheIntroDB (shows, movies and anime). This WILL sometimes skip incorrect chapters, as some of the chapter data is community sourced.",
        isOn: ShellBind.value(\.playerSkip)
      )
      ShellSettingToggle(
        title: "Swipe for Brightness and Volume",
        description: "Swipe up or down on the left half of the video for the brightness, on the right half for the volume. Your brightness comes back when you leave the player.",
        isOn: ShellBind.value(\.playerSwipeLevels)
      )
      ShellSettingToggle(
        title: "Hold to Speed Up",
        description: "Press and hold the video (or hold Space on a keyboard) to play faster until you let go. A short tap still works as before. Not available while you watch in sync with a Watch Together lobby.",
        isOn: ShellBind.value(\.playerHoldSpeedUp)
      )
      if holdSpeedUp {
        ShellSettingPicker(
          title: "Hold Speed",
          description: "The playback speed while the video is held.",
          options: PlayerHoldSpeed.speeds.map { ShellOption(String($0), PlayerHoldSpeed.label($0)) },
          selection: holdSpeedBinding
        )
      }
    } header: {
      Text("Playback Settings")
    }
  }

  /// playerHoldSpeed (a number) as the picker's string value.
  private var holdSpeedBinding: Binding<String> {
    Binding(
      get: { String(PlayerHoldSpeed.speed(AppSettings.shared.values.playerHoldSpeed)) },
      set: { AppSettings.shared.values.playerHoldSpeed = PlayerHoldSpeed.speed(Double($0) ?? PlayerHoldSpeed.defaultSpeed) }
    )
  }
}

/// iOS addition of the player module (PlayerPreferences.autoPictureInPicture). Off by default, so leaving the
/// app follows "Pause On Lost Focus" like the Svelte app; when it is on, the video keeps playing in PiP (the
/// Svelte handleVisibility does not pause while in Picture in Picture).
@MainActor
struct ShellPictureInPictureSection: View {
  @State private var autoPictureInPicture = PlayerPreferences.autoPictureInPicture

  var body: some View {
    Section {
      ShellSettingToggle(
        title: "Auto Picture in Picture",
        description: "Keeps the video playing in a floating window when you leave the app during playback. Pause On Lost Focus does not apply while the floating window is shown.",
        isOn: $autoPictureInPicture
      )
    } header: {
      Text("Picture in Picture")
    }
    .onChange(of: autoPictureInPicture) { _, value in
      PlayerPreferences.autoPictureInPicture = value
    }
  }
}

/// "Watch Together Settings" of Settings > Social (SocialTab.svelte `w2gAutoSync`, common/routes/w2g/PROTOCOL.md
/// "Auto-sync").
@MainActor
struct ShellWatchTogetherSettingsSection: View {
  var body: some View {
    Section {
      ShellSettingToggle(
        title: "Auto-Sync",
        description: "In a Watch Together lobby, jumps to the host’s position when your video drifts more than 2 seconds away while you both play the same episode. At most once every 10 seconds, and nobody else is told.",
        isOn: ShellBind.value(\.w2gAutoSync)
      )
      // SocialTab.svelte w2gVoiceDucking / w2gPushToTalk (PROTOCOL.md v2.4 voice chat).
      ShellSettingToggle(
        title: "Lower the Video While Someone Speaks",
        description: "In Watch Together voice chat, plays the video at 30% of its volume while another member is talking.",
        isOn: ShellBind.value(\.w2gVoiceDucking)
      )
      ShellSettingToggle(
        title: "Push-to-Talk",
        description: "In Watch Together voice chat, your microphone only sends sound while you hold the talk button.",
        isOn: ShellBind.value(\.w2gPushToTalk)
      )
      // SocialTab.svelte w2gRelay (PROTOCOL.md v2.8 stream links; the v2.7 video relay is desktop only).
      ShellSettingToggle(
        title: "Share My Episode With the Website",
        description: "Members who joined your Watch Together lobby from the website, without the app, get the link of the episode you play, and their browser plays it when it can. Links opened with something of yours (downloads, an addon or debrid key, a cookie) are never given.",
        isOn: ShellBind.value(\.w2gRelay)
      )
      // SocialTab.svelte w2gTurnUrl / w2gTurnUsername / w2gTurnCredential (PROTOCOL.md v2.5, optional, empty by default).
      VStack(alignment: .leading, spacing: 6) {
        Text("TURN Server")
        Text("Optional relay for Watch Together when members cannot connect directly (mobile networks, strict firewalls): a turn: or turns: URL, with its username and credential. Leave empty to connect directly. Used from the next lobby.")
          .font(.footnote)
          .foregroundStyle(.secondary)
        TextField("turn:example.com:3478", text: ShellBind.value(\.w2gTurnUrl))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .keyboardType(.URL)
          .textFieldStyle(.roundedBorder)
        TextField("Username", text: ShellBind.value(\.w2gTurnUsername))
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .textFieldStyle(.roundedBorder)
        SecureField("Credential", text: ShellBind.value(\.w2gTurnCredential))
          .textFieldStyle(.roundedBorder)
      }
    } header: {
      Text("Watch Together Settings")
    }
  }
}
