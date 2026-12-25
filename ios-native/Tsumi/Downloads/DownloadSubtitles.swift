import Foundation

/// Subtitle file saved with a download.
struct DownloadSubtitle: Codable, Hashable {
  var file: String
  var name: String
  var language: String?
  /// The one the extension gives the player (the others are only offered in the subtitle menu).
  var isMain: Bool = false
}

enum DownloadSubtitles {
  /// Files kept for one episode.
  static let limit = 40

  /// WebVTT of an HLS subtitle rendition, cut in segments, as one file. Cue times: each segment can carry an
  /// X-TIMESTAMP-MAP (LOCAL time = MPEGTS clock); the first segment is the origin, the shift of the others is relative
  /// to it. nil when no segment is WebVTT or there is no cue.
  static func mergeVTT(_ segments: [String]) -> String? {
    var output = ["WEBVTT", ""]
    var seen = Set<String>()
    var origin: Double?
    var cues = 0
    for segment in segments {
      let text = segment.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}\n "))
      guard text.hasPrefix("WEBVTT") else { continue }
      let shift = timestampShift(text)
      if origin == nil { origin = shift ?? 0 }
      let offset = shift.map { $0 - (origin ?? 0) } ?? 0
      for block in text.components(separatedBy: "\n\n") {
        let lines = block.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard let first = lines.first else { continue }
        if first.hasPrefix("STYLE") {
          if seen.insert(block).inserted { output.append(contentsOf: lines + [""]) }
          continue
        }
        guard let index = lines.firstIndex(where: { $0.contains("-->") }), index <= 1 || first.hasPrefix("WEBVTT"),
              let timing = shifted(lines[index], by: offset) else { continue }
        let cue = [timing] + lines[(index + 1)...]
        // A cue across two segments is written in both.
        guard cue.count > 1, seen.insert(cue.joined(separator: "\n")).inserted else { continue }
        output.append(contentsOf: cue + [""])
        cues += 1
      }
    }
    return cues > 0 ? output.joined(separator: "\n") : nil
  }

  /// X-TIMESTAMP-MAP=LOCAL:00:00:00.000,MPEGTS:900000 in seconds (MPEGTS - LOCAL).
  static func timestampShift(_ text: String) -> Double? {
    guard let line = text.components(separatedBy: "\n").prefix(6).first(where: { $0.hasPrefix("X-TIMESTAMP-MAP=") }) else { return nil }
    var local = 0.0
    var ticks: Double?
    for part in line.dropFirst("X-TIMESTAMP-MAP=".count).components(separatedBy: ",") {
      if part.hasPrefix("LOCAL:") { local = seconds(String(part.dropFirst(6))) ?? 0 }
      if part.hasPrefix("MPEGTS:") { ticks = Double(part.dropFirst(7).trimmingCharacters(in: .whitespaces)) }
    }
    guard let ticks, ticks.isFinite else { return nil }
    return ticks / 90_000 - local
  }

  /// "00:01.000 --> 00:02.000 align:start" moved by `offset` seconds.
  private static func shifted(_ line: String, by offset: Double) -> String? {
    guard let arrow = line.range(of: "-->") else { return nil }
    let end = line[arrow.upperBound...].trimmingCharacters(in: .whitespaces)
    let pieces = end.split(separator: " ", maxSplits: 1).map(String.init)
    guard let from = seconds(line[..<arrow.lowerBound].trimmingCharacters(in: .whitespaces)),
          let to = pieces.first.flatMap({ seconds($0) }) else { return nil }
    let start = max(from + offset, 0)
    let stop = max(to + offset, start)
    return "\(clock(start)) --> \(clock(stop))" + (pieces.count > 1 ? " \(pieces[1])" : "")
  }

  /// "[hh:]mm:ss.mmm"
  static func seconds(_ text: String) -> Double? {
    let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 2 || parts.count == 3 else { return nil }
    var total = 0.0
    for part in parts {
      guard let value = Double(part), value.isFinite, value >= 0, value < 1_000_000 else { return nil }
      total = total * 60 + value
    }
    return total
  }

  static func clock(_ value: Double) -> String {
    let millis = Int((min(max(value, 0), 3_600_000) * 1000).rounded())
    return String(format: "%02ld:%02ld:%02ld.%03ld", millis / 3_600_000, millis / 60_000 % 60, millis / 1000 % 60, millis % 1000)
  }
}
