import SwiftUI
import UIKit

// Settings > Trackers (common/routes/settings/tabs/TrackersTab.svelte): AniList / MyAnimeList progress (auto-complete,
// cross-device resume through the note of the list entry, PlaybackSyncService), My Lists (ShellLibrarySettings.swift) and
// the Trakt, Simkl and MDBList accounts (TraktService, SimklService, MDBListService).

@MainActor
struct ShellTrackersSettingsView: View {
  var body: some View {
    Form {
      ShellWaitingChangesSection()
      ShellSyncSettingsSection()
      ShellLibrarySettingsSection()
      ShellTraktSettingsSection()
      ShellSimklSettingsSection()
      ShellMDBListSettingsSection()
    }
    .navigationTitle("Trackers")
  }
}

/// What was changed or watched without a connection and waits to be sent. Hidden when there is nothing.
@MainActor
struct ShellWaitingChangesSection: View {
  @State private var isSending = false
  @State private var confirmsDiscard = false
  private static let shown = 8

  var body: some View {
    let lists = DownloadProgressQueue.shared.pending
    let trackers = ScrobbleQueue.shared.pending
    let rows = lists.map { (id: $0.id, title: $0.title, detail: $0.detail) }
      + trackers.map { (id: $0.id, title: $0.title, detail: "\($0.tracker.name), episode \($0.episode.number)") }
      + PositionQueue.shared.pending.map { (id: $0.id, title: $0.title, detail: $0.detail) }
    if !rows.isEmpty {
      Section {
        ForEach(rows.prefix(Self.shown), id: \.id) { row in
          VStack(alignment: .leading, spacing: 2) {
            Text(row.title).lineLimit(1)
            Text(row.detail)
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
        }
        if rows.count > Self.shown {
          Text("and \(rows.count - Self.shown) more")
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        Button {
          isSending = true
          Task {
            await DownloadProgressQueue.shared.retryPending()
            await ScrobbleQueue.shared.retryNow()
            await PositionQueue.shared.retryNow()
            isSending = false
          }
        } label: {
          HStack {
            Text("Send Now")
            if isSending {
              Spacer()
              ProgressView()
            }
          }
        }
        .disabled(isSending || !ServiceNetworkMonitor.shared.isOnline)
        Button("Discard", role: .destructive) { confirmsDiscard = true }
          .disabled(isSending)
          .confirmationDialog("Discard the changes that were not sent?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
              DownloadProgressQueue.shared.discardPending()
              ScrobbleQueue.shared.discardAll()
              PositionQueue.shared.discardAll()
            }
          }
      } header: {
        Text("Waiting to Be Sent")
      } footer: {
        Text("Made without a connection. They are sent by themselves when the connection is back.")
      }
    }
  }
}

/// "AniList & MyAnimeList": auto-complete and "Sync playback position across devices".
@MainActor
struct ShellSyncSettingsSection: View {
  var body: some View {
    let autocomplete = AppSettings.shared.values.playerAutocomplete
    return Section {
      ShellSettingToggle(
        title: "Auto-Complete Episodes",
        description: "Automatically marks episodes as complete when you finish watching them: on AniList or MyAnimeList for anime (you must be logged in), in My Lists for movies and series.",
        isOn: ShellBind.value(\.playerAutocomplete)
      )
      if autocomplete {
        ShellSettingCard(
          title: "Auto-Complete Threshold",
          description: "The percentage of an episode that must be watched before it is automatically marked as complete. A higher value means more of the episode must be watched."
        ) {
          ShellClampedNumberField(value: thresholdBinding, range: 1...100, step: 1, unit: "%")
        }
      }
      ShellSettingToggle(
        title: "Sync playback position across devices",
        description: "Keeps the position of the episode you are watching in the note of its AniList entry (the comments on MyAnimeList), so you can stop on one device and resume at the same second on another one.\nTsumi only adds, updates and removes its own \"[Tsumi]\" line: the rest of your note is never changed. The line is removed once the episode is completed. Only for titles on your list.",
        isOn: ShellBind.value(\.syncPlaybackPosition)
      )
    } header: {
      Text("AniList & MyAnimeList")
    }
  }

  private var thresholdBinding: Binding<Double> {
    Binding(
      get: { Double(AppSettings.shared.values.playerAutocompleteThreshold) },
      set: { AppSettings.shared.values.playerAutocompleteThreshold = Int($0.rounded()) }
    )
  }
}

/// Trakt account (sign-in with PKCE in an ASWebAuthenticationSession) and scrobbling switches.
@MainActor
struct ShellTraktSettingsSection: View {
  var body: some View {
    let trakt = TraktService.shared
    _ = AppSettings.shared.values
    return Section {
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Trakt Account")
            .font(.body.weight(.semibold))
          Text(statusText(trakt))
            .font(.footnote)
            .foregroundStyle(Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        controls(trakt)
      }
      .padding(.vertical, 2)
      if let error = trakt.lastError {
        Text(error)
          .font(.footnote)
          .foregroundStyle(Color.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      if trakt.isConnected {
        ShellLibrarySyncRows(tracker: .trakt)
        ShellSettingToggle(
          title: "Scrobble to Trakt",
          description: "Tells Trakt what you are watching (shows and movies): it shows \"watching now\" on your profile, marks them watched past 80%, and saves your progress when you pause or leave the player.",
          isOn: ShellBind.value(\.traktScrobble)
        )
        ShellSettingToggle(
          title: "Scrobble Anime to Trakt",
          description: "Also scrobbles anime, matched to their Trakt show and episode through the TVDB / TMDB mappings of ani.zip. Some anime have no mapping or a different episode numbering and are skipped.",
          isOn: ShellBind.value(\.traktScrobbleAnime)
        )
        .disabled(!AppSettings.shared.values.traktScrobble)
      }
    } header: {
      Text("Trakt")
    } footer: {
      // The notice is required by the Trakt API Use Policy.
      Text("Connect your Trakt account to scrobble the shows and movies you watch, sync your lists, and resume where you left off on another device.\nTsumi uses Trakt but is not endorsed or certified by Trakt.")
    }
  }

  private func statusText(_ trakt: TraktService) -> String {
    switch trakt.state {
    case .unavailable:
      return "Trakt is not available in this build."
    case .disconnected:
      return "Not connected"
    case .linking:
      return "Waiting for Trakt…"
    case .connected:
      return trakt.userName.isEmpty ? "Connected" : "Connected as \(trakt.userName)"
    }
  }

  @ViewBuilder
  private func controls(_ trakt: TraktService) -> some View {
    switch trakt.state {
    case .unavailable:
      EmptyView()
    case .disconnected:
      Button("Connect") { trakt.link() }
        .buttonStyle(.bordered)
    case .linking:
      HStack(spacing: 10) {
        ProgressView()
        Button("Cancel") { trakt.cancelLink() }
          .buttonStyle(.borderless)
      }
    case .connected:
      Button("Disconnect", role: .destructive) { trakt.unlink() }
        .buttonStyle(.bordered)
    }
  }
}

/// Simkl account (sign-in with a code typed on simkl.com/pin, SimklService) and scrobbling switches.
@MainActor
struct ShellSimklSettingsSection: View {
  var body: some View {
    let simkl = SimklService.shared
    _ = AppSettings.shared.values
    return Section {
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text("Simkl Account")
            .font(.body.weight(.semibold))
          Text(statusText(simkl))
            .font(.footnote)
            .foregroundStyle(Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        controls(simkl)
      }
      .padding(.vertical, 2)
      if simkl.state == .linking, let code = simkl.userCode {
        VStack(alignment: .leading, spacing: 8) {
          Text("Sign in to Simkl in Safari and enter this code, then come back here.")
            .font(.footnote)
            .foregroundStyle(Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 12) {
            Text(code)
              .font(.title2.monospaced().weight(.bold))
              .textSelection(.enabled)
              .accessibilityLabel(Text("Code \(code)"))
            Spacer(minLength: 8)
            Button {
              UIPasteboard.general.string = code
            } label: {
              Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.borderless)
            Button("Open Simkl") { simkl.openSignIn() }
              .buttonStyle(.bordered)
          }
        }
        .padding(.vertical, 2)
      }
      if let error = simkl.lastError {
        Text(error)
          .font(.footnote)
          .foregroundStyle(Color.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      if simkl.isConnected {
        ShellLibrarySyncRows(tracker: .simkl)
        ShellSettingToggle(
          title: "Scrobble to Simkl",
          description: "Tells Simkl what you are watching (shows and movies of TMDB): it shows it on your profile and marks it watched past 80%.",
          isOn: ShellBind.value(\.simklScrobble)
        )
        ShellSettingToggle(
          title: "Scrobble Anime to Simkl",
          description: "Also scrobbles anime, found on Simkl by their AniList and MyAnimeList ids, with the episode numbers of AniList.",
          isOn: ShellBind.value(\.simklScrobbleAnime)
        )
        .disabled(!AppSettings.shared.values.simklScrobble)
      }
    } header: {
      Text("Simkl")
    } footer: {
      Text("Connect your Simkl account to scrobble the anime, shows and movies you watch, and sync your movies and series lists: Simkl shows what you are watching and marks it watched past 80%.")
    }
  }

  private func statusText(_ simkl: SimklService) -> String {
    switch simkl.state {
    case .unavailable:
      return "Simkl is not available in this build."
    case .disconnected:
      return "Not connected"
    case .linking:
      return simkl.userCode == nil ? "Asking Simkl for a code…" : "Waiting for Simkl…"
    case .connected:
      return simkl.userName.isEmpty ? "Connected" : "Connected as \(simkl.userName)"
    }
  }

  @ViewBuilder
  private func controls(_ simkl: SimklService) -> some View {
    switch simkl.state {
    case .unavailable:
      EmptyView()
    case .disconnected:
      Button("Connect") { simkl.link() }
        .buttonStyle(.bordered)
    case .linking:
      HStack(spacing: 10) {
        ProgressView()
        Button("Cancel") { simkl.cancelLink() }
          .buttonStyle(.borderless)
      }
    case .connected:
      Button("Disconnect", role: .destructive) { simkl.unlink() }
        .buttonStyle(.bordered)
    }
  }
}

/// MDBList account (sign-in with MDBList, or the API key of the user, MDBListService) and scrobbling switches.
@MainActor
struct ShellMDBListSettingsSection: View {
  @State private var key = ""
  /// The API key field instead of the sign-in with MDBList.
  @State private var useKey = false
  @Environment(\.openURL) private var openURL

  var body: some View {
    let mdblist = MDBListService.shared
    _ = AppSettings.shared.values
    let showsKeyForm = mdblist.state == .checking || (mdblist.state == .disconnected && (useKey || !mdblist.isSignInAvailable))
    return Section {
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          Text("MDBList Account")
            .font(.body.weight(.semibold))
          Text(statusText(mdblist))
            .font(.footnote)
            .foregroundStyle(Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 8)
        controls(mdblist)
      }
      .padding(.vertical, 2)
      if showsKeyForm {
        HStack(spacing: 10) {
          SecureField("API key", text: $key)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.go)
            .onSubmit { connect(mdblist) }
            .disabled(mdblist.state == .checking)
          Button("Connect") { connect(mdblist) }
            .buttonStyle(.bordered)
            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || mdblist.state == .checking)
        }
        Button {
          if let url = URL(string: "https://mdblist.com/preferences/#api") { openURL(url) }
        } label: {
          Label("Get your API key", systemImage: "key")
        }
        if mdblist.isSignInAvailable {
          Button {
            useKey = false
          } label: {
            Label("Sign in with MDBList instead", systemImage: "person.crop.circle")
          }
          .disabled(mdblist.state == .checking)
        }
      } else if mdblist.state == .disconnected {
        Button {
          useKey = true
        } label: {
          Label("Use an API key instead", systemImage: "key")
        }
      }
      if let error = mdblist.lastError {
        Text(error)
          .font(.footnote)
          .foregroundStyle(Color.red)
          .fixedSize(horizontal: false, vertical: true)
      }
      if mdblist.isConnected {
        ShellLibrarySyncRows(tracker: .mdblist)
        ShellSettingToggle(
          title: "Scrobble to MDBList",
          description: "Tells MDBList what you are watching (shows and movies): it marks them watched past 80% and saves your progress when you pause or leave the player.",
          isOn: ShellBind.value(\.mdblistScrobble)
        )
        ShellSettingToggle(
          title: "Scrobble Anime to MDBList",
          description: "Also scrobbles anime, matched to their show and episode through the TVDB / TMDB mappings of ani.zip. Some anime have no mapping or a different episode numbering and are skipped.",
          isOn: ShellBind.value(\.mdblistScrobbleAnime)
        )
        .disabled(!AppSettings.shared.values.mdblistScrobble)
      }
    } header: {
      Text("MDBList")
    } footer: {
      if mdblist.isSignInAvailable {
        Text("Connect your MDBList account to scrobble the shows and movies you watch: MDBList marks them watched past 80% and saves your progress when you pause or leave the player.\nSign in with MDBList, or use your API key (MDBList > Preferences > API Access). Your account stays on this device, in the Keychain.")
      } else {
        Text("Connect your MDBList account with your API key (MDBList > Preferences > API Access) to scrobble the shows and movies you watch: MDBList marks them watched past 80% and saves your progress when you pause or leave the player.\nThe key stays on this device, in the Keychain.")
      }
    }
  }

  private func statusText(_ mdblist: MDBListService) -> String {
    switch mdblist.state {
    case .disconnected:
      return "Not connected"
    case .linking:
      return "Waiting for MDBList…"
    case .checking:
      return "Checking the key…"
    case .connected:
      return mdblist.userName.isEmpty ? "Connected" : "Connected as \(mdblist.userName)"
    }
  }

  @ViewBuilder
  private func controls(_ mdblist: MDBListService) -> some View {
    switch mdblist.state {
    case .disconnected:
      if mdblist.isSignInAvailable && !useKey {
        Button("Connect") { mdblist.link() }
          .buttonStyle(.bordered)
      }
    case .linking:
      HStack(spacing: 10) {
        ProgressView()
        Button("Cancel") { mdblist.cancelLink() }
          .buttonStyle(.borderless)
      }
    case .checking:
      ProgressView()
    case .connected:
      Button("Disconnect", role: .destructive) { mdblist.unlink() }
        .buttonStyle(.bordered)
    }
  }

  private func connect(_ mdblist: MDBListService) {
    let text = key
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, mdblist.state != .checking else { return }
    Task { @MainActor in
      await mdblist.connect(text)
      if mdblist.isConnected {
        key = ""
        useKey = false
      }
    }
  }
}
