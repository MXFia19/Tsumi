import SwiftUI
import UIKit

// Settings > App > Logs: what the app logged (Core/AppLog.swift), exported or reset like "Log Output" of AppTab.svelte.

/// The log as a file, with the app and device it comes from.
enum ShellLogFile {
  static func text() async -> String {
    let header = await MainActor.run { "Tsumi \(ShellAppInfo.versionLine), \(AppLogSession.model)\n\(AppLogSession.deviceState)\n\n" }
    return header + (await AppLog.store.text())
  }

  static func write() async throws -> URL {
    let content = await text()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tsumi-logs.txt")
    try Data(content.utf8).write(to: url, options: .atomic)
    return url
  }
}

/// System screens for a file that already exists. ShareLink with a file written on demand opened nothing on a
/// sideloaded install.
@MainActor
enum ShellFileExport {
  static func saveToFiles(_ url: URL) {
    present(UIDocumentPickerViewController(forExporting: [url], asCopy: true))
  }

  static func share(_ url: URL) {
    present(UIActivityViewController(activityItems: [url], applicationActivities: nil))
  }

  private static func present(_ controller: UIViewController) {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let windows = scenes.flatMap(\.windows)
    guard var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController else { return }
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    // iPad: the share sheet is a popover and needs an anchor.
    if let popover = controller.popoverPresentationController {
      popover.sourceView = top.view
      popover.sourceRect = CGRect(x: top.view.bounds.maxX - 40, y: 60, width: 1, height: 1)
    }
    top.present(controller, animated: true)
  }
}

@MainActor
struct ShellLogsView: View {
  @State private var lines: [AppLogLine] = []
  @State private var loaded = false
  @State private var problemsOnly = false
  /// nil: every category.
  @State private var category: String?
  @State private var search = ""
  @State private var confirmReset = false

  private var shown: [AppLogLine] {
    let query = search.trimmingCharacters(in: .whitespaces)
    return lines.filter { line in
      if problemsOnly && line.level != .error && line.level != .warning { return false }
      if let category, line.category != category { return false }
      return query.isEmpty || line.message.localizedCaseInsensitiveContains(query) || line.category.localizedCaseInsensitiveContains(query)
    }
  }

  private var categories: [String] {
    Set(lines.map(\.category)).sorted()
  }

  var body: some View {
    let shown = self.shown
    List {
      Section {
        Picker("Show", selection: $problemsOnly) {
          Text("Everything").tag(false)
          Text("Problems").tag(true)
        }
        .pickerStyle(.segmented)
        Picker("Category", selection: $category) {
          Text("All").tag(String?.none)
          ForEach(categories, id: \.self) { name in
            Text(name).tag(String?.some(name))
          }
        }
      } footer: {
        Text("The logs stay on this device until you share them. Links are shortened, and passwords, tokens and keys are hidden. Titles, your searches and the names of your extensions are readable.")
      }
      Section {
        if loaded && shown.isEmpty {
          Text(lines.isEmpty ? "Nothing logged yet" : "No matching line")
            .foregroundStyle(Color.secondary)
        }
        ForEach(shown) { line in
          ShellLogRow(line: line)
        }
      }
    }
    .navigationTitle("Logs")
    .searchable(text: $search)
    .refreshable { await load() }
    .task { await load() }
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button(role: .destructive) {
          confirmReset = true
        } label: {
          Label("Reset Logs", systemImage: "trash")
        }
        .disabled(lines.isEmpty)
        Menu {
          Button("Save to Files", systemImage: "folder") { export(ShellFileExport.saveToFiles) }
          Button("Share", systemImage: "square.and.arrow.up") { export(ShellFileExport.share) }
          Button("Copy", systemImage: "doc.on.doc") {
            Task { @MainActor in ShellClipboard.copy(await ShellLogFile.text(), detail: "logs") }
          }
        } label: {
          Label("Export Logs", systemImage: "square.and.arrow.up")
        }
        .disabled(lines.isEmpty)
      }
    }
    .confirmationDialog("Reset Logs", isPresented: $confirmReset, titleVisibility: .visible) {
      Button("Confirm Reset", role: .destructive) {
        Task { @MainActor in
          await AppLog.store.clear()
          category = nil
          await load()
        }
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  private func export(_ open: @escaping @MainActor (URL) -> Void) {
    Task { @MainActor in
      do {
        let url = try await ShellLogFile.write()
        // The menu closes first: nothing can be presented over it.
        try? await Task.sleep(nanoseconds: 400_000_000)
        open(url)
      } catch {
        ServiceMessages.shared.post(.error, "Could not export the logs", error.localizedDescription)
      }
    }
  }

  private func load() async {
    lines = await Task.detached(priority: .userInitiated) {
      AppLogStore.parse(await AppLog.store.text())
    }.value
    loaded = true
  }
}

private struct ShellLogRow: View {
  let line: AppLogLine

  private var color: Color {
    switch line.level {
    case .error: return .red
    case .warning: return .orange
    case .info: return .blue
    case .debug: return .gray
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        Text(line.level.rawValue)
          .foregroundStyle(color)
          .fontWeight(.semibold)
        Text(line.category)
        Spacer(minLength: 8)
        Text(line.time)
          .monospacedDigit()
      }
      .font(.caption2)
      .foregroundStyle(Color.secondary)
      Text(line.message)
        .font(.footnote)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}
