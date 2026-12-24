import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Settings > App > Logs: what the app logged (Core/AppLog.swift), exported or reset like "Log Output" of AppTab.svelte.

/// The log as a file for the share sheet, with the app and device it comes from.
struct ShellLogFile: Transferable {
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(exportedContentType: .plainText) { (_: ShellLogFile) in
      SentTransferredFile(try await ShellLogFile.write())
    }
  }

  private static func write() async throws -> URL {
    let header = await MainActor.run { "Tsumi \(ShellAppInfo.versionLine), \(AppLogSession.model)\n\n" }
    let text = await AppLog.store.text()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
    try Data((header + text).utf8).write(to: url, options: .atomic)
    return url
  }

  static let fileName = "tsumi-logs.txt"
}

@MainActor
struct ShellLogsView: View {
  @State private var lines: [AppLogLine] = []
  @State private var loaded = false
  @State private var problemsOnly = false
  @State private var search = ""
  @State private var confirmReset = false

  private var shown: [AppLogLine] {
    let query = search.trimmingCharacters(in: .whitespaces)
    return lines.filter { line in
      if problemsOnly && line.level != .error && line.level != .warning { return false }
      return query.isEmpty || line.message.localizedCaseInsensitiveContains(query) || line.category.localizedCaseInsensitiveContains(query)
    }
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
      } footer: {
        Text("The logs stay on this device until you share them. Links are shortened, and passwords, tokens and keys are hidden. Titles and the names of your extensions are readable.")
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
        ShareLink(item: ShellLogFile(), preview: SharePreview(ShellLogFile.fileName)) {
          Label("Export Logs", systemImage: "square.and.arrow.up")
        }
        .disabled(lines.isEmpty)
      }
    }
    .confirmationDialog("Reset Logs", isPresented: $confirmReset, titleVisibility: .visible) {
      Button("Confirm Reset", role: .destructive) {
        Task { @MainActor in
          await AppLog.store.clear()
          await load()
        }
      }
      Button("Cancel", role: .cancel) {}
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
