import Foundation

/// Direct video files saved in byte range parts. iOS gives no access to the partial file of a failed download task,
/// and its resume data only exists for servers sending an ETag / Last-Modified and only works with the old link: one
/// error near the end of a movie lost all of it. Here a failure (or an expired link) loses the running parts only,
/// like the Range requests of the desktop downloader. The parts are joined into the video once they are all saved.
struct DownloadParts {
  static let defaultPartSize: Int64 = 16 * 1024 * 1024
  private static let prefix = "part-"
  private static let joinedFile = "video.part"

  struct Part {
    var index: Int
    var file: String
    var range: ClosedRange<Int64>
    var size: Int64 { range.upperBound - range.lowerBound + 1 }
  }

  let folder: URL
  /// Size of the whole file.
  let total: Int64
  let partSize: Int64
  /// Name of the finished video.
  let videoFile: String

  static func isPart(_ file: String) -> Bool { file.hasPrefix(prefix) }

  var parts: [Part] {
    guard total > 0, partSize > 0 else { return [] }
    return stride(from: Int64(0), to: total, by: Int64.Stride(partSize)).enumerated().map { index, start in
      Part(index: index, file: Self.prefix + String(format: "%05d", index), range: start...(min(start + partSize, total) - 1))
    }
  }

  private var videoURL: URL { folder.appendingPathComponent(videoFile) }
  private var joinedURL: URL { folder.appendingPathComponent(Self.joinedFile) }

  private static func fileSize(_ url: URL) -> Int64? {
    // Not URL.resourceValues: it caches the size.
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
  }

  /// Parts already joined completely by a join that was interrupted.
  private func joinedCount(_ parts: [Part]) -> Int {
    let size = Self.fileSize(joinedURL) ?? 0
    return size >= total ? parts.count : Int(size / partSize)
  }

  /// Parts still to download.
  func missing() -> [Part] {
    if Self.fileSize(videoURL) == total { return [] }
    let parts = self.parts
    return parts.dropFirst(joinedCount(parts)).filter { Self.fileSize(folder.appendingPathComponent($0.file)) != $0.size }
  }

  /// Joins the saved parts, each one deleted once its bytes are written (needs the space of one more part only).
  /// Can be interrupted at any point and called again.
  func join() throws {
    if Self.fileSize(videoURL) == total { return }
    let manager = FileManager.default
    let parts = self.parts
    let done = joinedCount(parts)
    if !manager.fileExists(atPath: joinedURL.path) {
      try Data().write(to: joinedURL)
    }
    let output = try FileHandle(forWritingTo: joinedURL)
    defer { try? output.close() }
    // Drops the incomplete last part of an interrupted join.
    let start = done == parts.count ? total : Int64(done) * partSize
    try output.truncate(atOffset: UInt64(start))
    try output.seek(toOffset: UInt64(start))
    for part in parts.dropFirst(done) {
      let url = folder.appendingPathComponent(part.file)
      let input = try FileHandle(forReadingFrom: url)
      defer { try? input.close() }
      var copied: Int64 = 0
      while true {
        try Task.checkCancellation()
        let count = try autoreleasepool { () -> Int in
          guard let data = try input.read(upToCount: 2 * 1024 * 1024), !data.isEmpty else { return 0 }
          try output.write(contentsOf: data)
          return data.count
        }
        if count == 0 { break }
        copied += Int64(count)
      }
      guard copied == part.size else { throw DownloadFailure("A part of the video is incomplete.") }
      try output.synchronize()
      try? manager.removeItem(at: url)
    }
    if manager.fileExists(atPath: videoURL.path) { try manager.removeItem(at: videoURL) }
    try manager.moveItem(at: joinedURL, to: videoURL)
    // Parts left by a join interrupted between its write and its delete.
    Self.removeParts(in: folder)
  }

  /// Deletes the parts and the unfinished join (another file, or a server without Range support).
  static func removeParts(in folder: URL) {
    for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where isPart(name) || name == joinedFile {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
    }
  }

  /// Whole size in "Content-Range: bytes 0-2047/12345".
  static func total(contentRange: String?) -> Int64? {
    guard let last = contentRange?.split(separator: "/").last else { return nil }
    return Int64(last.trimmingCharacters(in: .whitespaces))
  }
}

/// The part has another size than the one asked.
struct DownloadPartMismatch: LocalizedError {
  var received: Int64
  var expected: Int64
  var errorDescription: String? { "The server sent \(received) bytes instead of \(expected) for a part of the video." }
}

/// iOS finished the transfer but the app can't read the file it hands over (background sessions of some sideloaded
/// installs): the downloads go on in a session of the app itself (DownloadCenter.leaveBackgroundSession).
struct DownloadFileUnreadable: LocalizedError {
  var reason: String
  var errorDescription: String? { "iOS did not give the downloaded file to the app (\(reason))." }
}

/// The server answered a part request with something else than this part.
struct DownloadRangeIgnored: LocalizedError {
  var errorDescription: String? { "The server does not support resuming downloads." }
}
