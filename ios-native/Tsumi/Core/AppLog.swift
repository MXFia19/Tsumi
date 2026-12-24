import Foundation

/// Log of the app (Settings > App > Logs): one file on the device, never sent anywhere. The user exports it when
/// something doesn't work, so nothing private may reach it: every message goes through `AppLogScrubber` (links are cut
/// to their host, tokens, keys and e-mail addresses are masked).
/// Thread-safe, never blocks the caller.
enum AppLog {
  enum Level: String, CaseIterable, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
  }

  enum Category: String, Sendable {
    case app = "App"
    /// Screens opened, tabs, links.
    case navigation = "Navigation"
    case settings = "Settings"
    case crash = "Crash"
    case network = "Network"
    /// Toasts shown to the user (or hidden by the Toast Levels setting).
    case message = "Message"
    case extensions = "Extensions"
    /// console.log... of the extensions' own code.
    case console = "Extension console"
    case player = "Player"
    case downloads = "Downloads"
    case accounts = "Accounts"
    case library = "Library"
    case watchTogether = "Watch Together"
    case discord = "Discord"
  }

  static let store = AppLogStore(folder: AppLogStore.defaultFolder)

  static func debug(_ category: Category, _ message: String) { store.add(.debug, category, message) }
  static func info(_ category: Category, _ message: String) { store.add(.info, category, message) }
  static func warning(_ category: Category, _ message: String) { store.add(.warning, category, message) }
  static func error(_ category: Category, _ message: String) { store.add(.error, category, message) }

  /// "What failed: why [domain code < underlying domain code]". Cancelled work is not a failure: not logged.
  static func failure(_ category: Category, _ what: String, _ error: Error, level: Level = .error) {
    if isCancellation(error) { return }
    store.add(level, category, "\(what): \(describe(error))")
  }

  static func isCancellation(_ error: Error) -> Bool {
    if error is CancellationError { return true }
    let nsError = error as NSError
    return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
  }

  /// "1.24 s" since `date`.
  static func elapsed(since date: Date) -> String {
    String(format: "%.2f s", max(Date().timeIntervalSince(date), 0))
  }

  static func bytes(_ count: Int) -> String {
    if count < 1000 { return "\(count) B" }
    if count < 1_000_000 { return "\(count / 1000) KB" }
    return String(format: "%.1f MB", Double(count) / 1_000_000)
  }

  static func describe(_ error: Error) -> String {
    var codes: [String] = []
    var current: NSError? = error as NSError
    while let item = current, codes.count < 5 {
      codes.append("\(item.domain) \(item.code)")
      current = item.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    return "\(error.localizedDescription) [\(codes.joined(separator: " < "))]"
  }
}

/// Removes what must not be in a file people send to someone else.
enum AppLogScrubber {
  private static func regex(_ pattern: String) -> NSRegularExpression? {
    try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
  }

  private static let links = regex(#"\b(?:https?|wss?)://[^\s"'<>\\`]*[^\s"'<>\\`:.,;)\]]"#)
  private static let privateLinks = regex(#"\b(?:magnet:|tsumi:|stremio:)[^\s"'<>\\`]+"#)
  private static let bearer = regex(#"\bbearer\s+[\w\-.~+/=]+"#)
  private static let keyValues = regex(#"((?:token|api[_-]?key|password|passwd|pwd|secret|authorization|cookie|credential)"?\s*[=:]\s*"?)[^\s"&,;}]+"#)
  private static let emails = regex(#"[\w.+\-]+@[\w\-]+\.[\w.\-]+"#)
  private static let longTokens = regex(#"(?<![A-Za-z0-9_\-])(?=[A-Za-z_\-]*[0-9])[A-Za-z0-9_\-]{32,}"#)

  static func scrub(_ text: String) -> String {
    var result = text
    if let links {
      let matches = links.matches(in: result, range: NSRange(result.startIndex..., in: result))
      for match in matches.reversed() {
        guard let range = Range(match.range, in: result) else { continue }
        result.replaceSubrange(range, with: link(String(result[range])))
      }
    }
    result = replace(privateLinks, in: result, with: "(private link)")
    result = replace(bearer, in: result, with: "Bearer ***")
    result = replace(keyValues, in: result, with: "$1***")
    result = replace(emails, in: result, with: "***@***")
    return replace(longTokens, in: result, with: "***")
  }

  private static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
    guard let regex else { return text }
    return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
  }

  /// Public APIs of the app: their paths help and hold no secret.
  private static let readableHosts = ["anilist.co", "myanimelist.net", "themoviedb.org", "tmdb.org", "trakt.tv", "simkl.com", "mdblist.com",
                                      "ani.zip", "kitsu.io", "kitsu.app", "jikan.moe", "tvmaze.com", "theintrodb.org", "aniskip.com", "github.com",
                                      "api.github.com", "githubusercontent.com", "github.io"]

  /// https://user:pass@host/live/name/key/file.m3u8?token=x → https://host/***/***/***/***.m3u8?***
  /// Addon and video links keep accounts, passwords and keys in their path: only the paths of `readableHosts` are kept.
  static func link(_ text: String) -> String {
    guard let separator = text.range(of: "://") else { return "***" }
    let scheme = text[..<separator.lowerBound]
    let rest = text[separator.upperBound...]
    let end = rest.firstIndex(where: { $0 == "?" || $0 == "#" }) ?? rest.endIndex
    let parts = rest[..<end].split(separator: "/", omittingEmptySubsequences: false)
    let host = parts.first?.split(separator: "@").last.map(String.init) ?? ""
    let name = host.split(separator: ":").first?.lowercased() ?? ""
    let readable = readableHosts.contains { name == $0 || name.hasSuffix("." + $0) }
    let path = parts.dropFirst().map { part -> String in
      part.isEmpty || (readable && isHarmless(part)) ? String(part) : "***" + mediaExtension(part)
    }
    return "\(scheme)://" + ([host] + path).joined(separator: "/") + (end < rest.endIndex ? "?***" : "")
  }

  private static func isHarmless(_ part: Substring) -> Bool {
    guard part.count <= 24, part.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }) else { return false }
    return part.count < 10 || !part.contains(where: \.isNumber) || part.allSatisfy(\.isNumber)
  }

  /// The type of a masked file, useful to understand a playback problem.
  private static func mediaExtension(_ part: Substring) -> String {
    guard let dot = part.lastIndex(of: ".") else { return "" }
    let suffix = part[dot...].lowercased()
    return [".m3u8", ".mpd", ".mp4", ".mkv", ".webm", ".ts", ".vtt", ".srt", ".ass", ".json", ".js"].contains(suffix) ? suffix : ""
  }
}

struct AppLogLine: Identifiable, Hashable, Sendable {
  let id: Int
  var time: String
  var level: AppLog.Level
  var category: String
  var message: String
}

/// tsumi.log and, once it is full, tsumi-previous.log: 6 MB at most in all.
final class AppLogStore: @unchecked Sendable {
  static var defaultFolder: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
    return base.appendingPathComponent("Logs", isDirectory: true)
  }

  private static let maxMessage = 2000
  private static let maxConsoleMessage = 400
  /// Lines an extension's console may write in 10 seconds (some print in a loop).
  private static let consoleLimit = 60

  private let folder: URL
  private let maxFileSize: Int
  private let queue = DispatchQueue(label: "org.tsumi.log", qos: .utility)
  // Only used on `queue`.
  private var handle: FileHandle?
  private var size = 0
  private var last: (level: AppLog.Level, category: AppLog.Category, message: String)?
  private var repeats = 0
  private var consoleWindow = (start: Date.distantPast, count: 0)
  private let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    return formatter
  }()

  init(folder: URL, maxFileSize: Int = 3_000_000) {
    self.folder = folder
    self.maxFileSize = maxFileSize
  }

  private var currentURL: URL { folder.appendingPathComponent("tsumi.log") }
  private var previousURL: URL { folder.appendingPathComponent("tsumi-previous.log") }

  func add(_ level: AppLog.Level, _ category: AppLog.Category, _ message: String) {
    let date = Date()
    queue.async { self.record(level, category, message, date) }
  }

  private func record(_ level: AppLog.Level, _ category: AppLog.Category, _ message: String, _ date: Date) {
    if category == .console {
      if date.timeIntervalSince(consoleWindow.start) > 10 { consoleWindow = (date, 0) }
      consoleWindow.count += 1
      if consoleWindow.count == Self.consoleLimit + 1 { write(.warning, category, "Too many messages, the next ones are skipped for a few seconds", date) }
      if consoleWindow.count > Self.consoleLimit { return }
    }
    let limit = category == .console ? Self.maxConsoleMessage : Self.maxMessage
    // Masked before it is cut: half a token would not be recognized.
    var text = AppLogScrubber.scrub(String(message.prefix(limit * 4)))
    if text.count > limit { text = text.prefix(limit) + "…" }
    // One line per entry.
    text = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ⏎ ")
    if let last, last.level == level, last.category == category, last.message == text {
      repeats += 1
      return
    }
    flushRepeats(date)
    last = (level, category, text)
    write(level, category, text, date)
  }

  private func flushRepeats(_ date: Date) {
    guard repeats > 0, let last else { return }
    write(last.level, last.category, "(same message \(repeats) more time\(repeats == 1 ? "" : "s"))", date)
    repeats = 0
  }

  private func write(_ level: AppLog.Level, _ category: AppLog.Category, _ text: String, _ date: Date) {
    let line = "\(formatter.string(from: date)) \(level.rawValue) [\(category.rawValue)] \(text)\n"
    #if DEBUG
    print(line, terminator: "")
    #endif
    let data = Data(line.utf8)
    if size + data.count > maxFileSize { rotate() }
    guard let handle = openHandle() else { return }
    do {
      try handle.write(contentsOf: data)
      size += data.count
    } catch {
      // Storage full: tried again with the next line.
      try? handle.close()
      self.handle = nil
    }
  }

  private func openHandle() -> FileHandle? {
    if let handle { return handle }
    let manager = FileManager.default
    if !manager.fileExists(atPath: folder.path) {
      // Readable while the device is locked (background downloads), left out of the backups.
      #if os(iOS)
      try? manager.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
      var target = folder
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? target.setResourceValues(values)
      #else
      try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
      #endif
    }
    if !manager.fileExists(atPath: currentURL.path) { _ = manager.createFile(atPath: currentURL.path, contents: nil) }
    guard let opened = try? FileHandle(forWritingTo: currentURL) else { return nil }
    size = Int((try? opened.seekToEnd()) ?? 0)
    handle = opened
    return opened
  }

  private func rotate() {
    try? handle?.close()
    handle = nil
    size = 0
    try? FileManager.default.removeItem(at: previousURL)
    try? FileManager.default.moveItem(at: currentURL, to: previousURL)
  }

  /// Everything logged so far, oldest first.
  func text() async -> String {
    await withCheckedContinuation { continuation in
      queue.async {
        self.flushRepeats(Date())
        let parts = [self.previousURL, self.currentURL].compactMap { try? Data(contentsOf: $0) }
        continuation.resume(returning: parts.map { String(decoding: $0, as: UTF8.self) }.joined())
      }
    }
  }

  func clear() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async {
        try? self.handle?.close()
        self.handle = nil
        self.size = 0
        self.last = nil
        self.repeats = 0
        try? FileManager.default.removeItem(at: self.previousURL)
        try? FileManager.default.removeItem(at: self.currentURL)
        continuation.resume()
      }
    }
  }

  /// Lines for the Logs screen, newest first.
  static func parse(_ text: String, limit: Int = 10_000) -> [AppLogLine] {
    var result: [AppLogLine] = []
    for (index, line) in text.split(separator: "\n").enumerated().reversed() {
      if result.count >= limit { break }
      // "yyyy-MM-dd HH:mm:ss.SSS LEVEL [Category] message"
      let fields = line.split(separator: " ", maxSplits: 3)
      guard fields.count == 4, let level = AppLog.Level(rawValue: String(fields[2])), fields[3].hasPrefix("["),
            let close = fields[3].firstIndex(of: "]") else { continue }
      result.append(AppLogLine(
        id: index,
        time: "\(fields[0].dropFirst(5)) \(fields[1])",
        level: level,
        category: String(fields[3][fields[3].index(after: fields[3].startIndex)..<close]),
        message: String(fields[3][fields[3].index(after: close)...]).trimmingCharacters(in: .whitespaces)
      ))
    }
    return result
  }
}
