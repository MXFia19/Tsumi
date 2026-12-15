import SwiftUI
import UniformTypeIdentifiers

// Settings of My Lists, the movies & series library, in Settings > Trackers: notifications and backup
// (routes/settings/components/LibrarySettings.svelte, LibraryStore) and its sync with each connected tracker
// (LibrarySyncCard.svelte, LibrarySync).

/// Backup of My Lists handed to the share sheet (Files, AirDrop...): written when it is shared.
struct ShellLibraryBackup: Transferable {
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(exportedContentType: .json) { (_: ShellLibraryBackup) in
      SentTransferredFile(try await ShellLibraryBackup.write())
    }
  }

  @MainActor
  private static func write() throws -> URL {
    guard let data = LibraryStore.shared.exportLibrary() else { throw CocoaError(.fileWriteUnknown) }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    try data.write(to: url, options: .atomic)
    return url
  }

  static var fileName: String { "tsumi-my-lists-\(LibraryLogic.today()).json" }
}

/// "My Lists (Movies & Series)": new-episode notifications and backup.
@MainActor
struct ShellLibrarySettingsSection: View {
  @State private var showImporter = false

  var body: some View {
    _ = AppSettings.shared.values
    return Section {
      ShellSettingToggle(
        title: "New Episode Notifications",
        description: "Notifies you when a new episode of a series you are watching, or have completed, comes out. The dates come from TMDB.",
        isOn: ShellBind.value(\.libraryNotify)
      )
      backup
    } header: {
      Text("My Lists (Movies & Series)")
    }
  }

  private var backup: some View {
    VStack(alignment: .leading, spacing: 10) {
      ShellSettingText(
        title: "Backup",
        description: "Your movies and series are kept on this device, with or without an account. Export them to a file to keep a copy or move them to another device. Importing adds to what is here: a title in both keeps its latest change."
      )
      HStack(spacing: 12) {
        ShareLink(item: ShellLibraryBackup(), preview: SharePreview(ShellLibraryBackup.fileName)) {
          Text("Export")
        }
        .buttonStyle(.bordered)
        .disabled(LibraryStore.shared.entries.isEmpty)
        Button("Import") { showImporter = true }
          .buttonStyle(.bordered)
      }
    }
    .padding(.vertical, 2)
    .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json, .plainText]) { result in
      importFile(result)
    }
  }

  private func importFile(_ result: Result<URL, Error>) {
    guard case .success(let url) = result else { return }
    // A file picked outside the app (iCloud Drive...) is only readable inside its security scope.
    let scoped = url.startAccessingSecurityScopedResource()
    let content = try? Data(contentsOf: url)
    if scoped { url.stopAccessingSecurityScopedResource() }
    guard let data = content, let added = LibraryStore.shared.importLibrary(data) else {
      ServiceMessages.shared.post(.error, "Could not import My Lists", "This file is not a backup of My Lists.")
      return
    }
    let detail = added > 0 ? "\(added) \(added == 1 ? "title" : "titles") added or updated." : "Every title of this backup was already here."
    ServiceMessages.shared.post(.success, "My Lists imported", detail)
  }
}

/// Sync of the library with a connected tracker: rows of its section in Settings > Trackers.
@MainActor
struct ShellLibrarySyncRows: View {
  let tracker: LibraryTracker
  @State private var confirmsSend = false

  var body: some View {
    let isOn = enabled
    ShellSettingToggle(title: "Sync Movies & Series with \(tracker.name)", description: description, isOn: isOn)
    if isOn.wrappedValue {
      controls(LibrarySync.shared.status(tracker))
    }
  }

  private var enabled: Binding<Bool> {
    switch tracker {
    case .simkl: return ShellBind.value(\.simklLibrary)
    case .trakt: return ShellBind.value(\.traktLibrary)
    case .mdblist: return ShellBind.value(\.mdblistLibrary)
    }
  }

  private var description: String {
    let name = tracker.name
    return "Keeps your movies and series (My Lists) and your \(name) account together: watched, watch later, dropped and your scores. Checked every 15 minutes and after each change.\n"
      + "Only what you change in Tsumi is sent. Taking a title off your list never erases its history on \(name); marking an episode as not watched does.\n"
      + "\"Send my library\" sends everything on My Lists, even what you added before connecting \(name)."
  }

  private func statusText(_ status: LibrarySync.Status) -> String {
    if status.busy { return status.text.isEmpty ? "Syncing…" : status.text }
    var parts: [String] = []
    if let at = status.at {
      // The text does not follow the clock: no count of seconds.
      let isRecent = Date().timeIntervalSince(at) < 60
      parts.append("Synced " + (isRecent ? "just now" : ServiceText.since(at)))
    } else {
      parts.append("Not synced yet")
    }
    if status.pending > 0 { parts.append("\(status.pending) \(status.pending == 1 ? "title" : "titles") to send") }
    return parts.joined(separator: " \u{00B7} ")
  }

  private func controls(_ status: LibrarySync.Status) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        if status.busy { ProgressView() }
        Text(statusText(status))
          .font(.footnote)
          .foregroundStyle(Color.secondary)
      }
      HStack(spacing: 12) {
        Button("Sync now") {
          Task { await LibrarySync.shared.sync(tracker) }
        }
        .buttonStyle(.bordered)
        Button("Send my library") { confirmsSend = true }
          .buttonStyle(.bordered)
      }
      .disabled(status.busy)
      if !status.error.isEmpty {
        Text(status.error)
          .font(.footnote)
          .foregroundStyle(Color.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(.vertical, 2)
    .confirmationDialog("Send my library", isPresented: $confirmsSend, titleVisibility: .visible) {
      Button("Send to \(tracker.name)") {
        Task { await LibrarySync.shared.sendLibrary(tracker) }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Every movie and series of My Lists that \(tracker.name) does not have yet is added to your account.")
    }
  }
}
