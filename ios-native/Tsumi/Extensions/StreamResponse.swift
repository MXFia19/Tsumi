import Foundation

/// One server of a stream answer, before URL validation (streamData.servers entries).
struct ExtensionParsedServer: Hashable {
  var title: String?
  var streamUrl: String?
  var headers: [String: String]
}

/// Result of parseStreamResponse (common/modules/streaming.js).
struct ExtensionParsedStream: Hashable {
  var url: String
  var headers: [String: String]
  var subtitle: URL?
  /// nil for a plain string answer (no server list).
  var servers: [ExtensionParsedServer]?
  /// Every subtitle file of the answer (saved with a download); `subtitle` is the one the player loads.
  var subtitles: [ExtensionSubtitle] = []
}

struct ExtensionSubtitle: Hashable {
  var url: URL
  var label: String
  var language: String
}

/// Port of parseStreamResponse / getStreamServers. Accepted shapes:
/// - a plain URL string;
/// - `{ streams: [{ title, streamUrl, headers }], subtitles }`;
/// - `{ streams: ["DUB", url, "SUB", url], headers, subtitles }` (flat title/url pairs);
/// - `{ streamUrl, headers, subtitles }`.
enum ExtensionStreamParser {
  static func parse(_ response: Any?) throws -> ExtensionParsedStream {
    if let text = response as? String {
      return ExtensionParsedStream(url: text, headers: [:], subtitle: nil, servers: nil)
    }
    guard let object = response as? [String: Any] else { throw ExtensionFailure("Invalid stream response") }
    let subtitle = subtitleURL(object["subtitles"]) ?? subtitleURL(object["subtitle"])
    // `allSubtitles`: list of the Stremio, Seanime and Nuvio backends, whose `subtitles` is already the picked one.
    let subtitles = subtitleList([object["allSubtitles"], object["subtitles"], object["subtitle"]])

    if let streams = object["streams"] as? [Any] {
      if let first = streams.first, first is String {
        let shared = ExtensionJSON.headers(object["headers"])
        var servers: [ExtensionParsedServer] = []
        var index = 0
        while index + 1 < streams.count {
          servers.append(ExtensionParsedServer(title: ExtensionJSON.string(streams[index]), streamUrl: ExtensionJSON.string(streams[index + 1]), headers: shared))
          index += 2
        }
        if let primary = servers.first {
          return ExtensionParsedStream(url: primary.streamUrl ?? "", headers: primary.headers, subtitle: subtitle, servers: servers, subtitles: subtitles)
        }
      }
      guard let first = streams.first, !(first is NSNull) else { throw ExtensionFailure("Invalid stream response") }
      let servers = streams.map { entry -> ExtensionParsedServer in
        guard let stream = entry as? [String: Any] else { return ExtensionParsedServer(title: nil, streamUrl: nil, headers: [:]) }
        return server(from: stream)
      }
      let primary = (first as? [String: Any]).map { server(from: $0) }
      return ExtensionParsedStream(url: primary?.streamUrl ?? "", headers: primary?.headers ?? [:], subtitle: subtitle, servers: servers, subtitles: subtitles)
    }

    if let streamUrl = ExtensionJSON.truthyString(object["streamUrl"]) {
      let headers = ExtensionJSON.headers(object["headers"])
      return ExtensionParsedStream(url: streamUrl, headers: headers, subtitle: subtitle, servers: [ExtensionParsedServer(title: "Server", streamUrl: streamUrl, headers: headers)], subtitles: subtitles)
    }
    throw ExtensionFailure("Invalid stream response")
  }

  /// getStreamServers
  static func servers(_ response: Any?) -> [ExtensionParsedServer] {
    if let text = response as? String { return [ExtensionParsedServer(title: "Server", streamUrl: text, headers: [:])] }
    guard let object = response as? [String: Any] else { return [] }
    if let streams = object["streams"] as? [Any] {
      return streams.map { entry in
        if let stream = entry as? [String: Any] { return server(from: stream) }
        return ExtensionParsedServer(title: nil, streamUrl: ExtensionJSON.string(entry), headers: [:])
      }
    }
    if let streamUrl = ExtensionJSON.truthyString(object["streamUrl"]) {
      return [ExtensionParsedServer(title: "Server", streamUrl: streamUrl, headers: ExtensionJSON.headers(object["headers"]))]
    }
    return []
  }

  /// parseStreamResponse plus the fallback both Svelte callers apply
  /// (`url = typeof raw === 'string' ? raw : raw?.url || raw?.streamUrl`); nil when no URL.
  static func streamData(from raw: Any?) -> ExtensionParsedStream? {
    var parsed: ExtensionParsedStream?
    do {
      parsed = try parse(raw)
    } catch {
      let object = raw as? [String: Any]
      let url = (raw as? String) ?? ExtensionJSON.truthyString(object?["url"]) ?? ExtensionJSON.truthyString(object?["streamUrl"])
      if let url { parsed = ExtensionParsedStream(url: url, headers: [:], subtitle: nil, servers: nil) }
    }
    guard let parsed, !parsed.url.isEmpty else { return nil }
    return parsed
  }

  private static func server(from stream: [String: Any]) -> ExtensionParsedServer {
    // `streamUrl` is the Sora field; `url` is accepted too (common in hand-written modules).
    ExtensionParsedServer(
      title: ExtensionJSON.string(stream["title"]),
      streamUrl: ExtensionJSON.truthyString(stream["streamUrl"]) ?? ExtensionJSON.truthyString(stream["url"]),
      headers: ExtensionJSON.headers(stream["headers"])
    )
  }

  /// Subtitles of several fields: strings, `{ url | file | src, lang, label }`, or flat label / URL pairs.
  static func subtitleList(_ values: [Any?]) -> [ExtensionSubtitle] {
    var list: [ExtensionSubtitle] = []
    func add(_ text: String?, label: String?, language: String?) {
      guard let text, text.range(of: "^https?:", options: [.regularExpression, .caseInsensitive]) != nil,
            let url = URL.lenient(text), !list.contains(where: { $0.url == url }) else { return }
      list.append(ExtensionSubtitle(url: url, label: label ?? "", language: language ?? ""))
    }
    func collect(_ value: Any?) {
      if let text = ExtensionJSON.truthyString(value) {
        add(text, label: nil, language: nil)
      } else if let object = value as? [String: Any] {
        add(
          ExtensionJSON.truthyString(object["url"]) ?? ExtensionJSON.truthyString(object["file"]) ?? ExtensionJSON.truthyString(object["src"]),
          label: ExtensionJSON.truthyString(object["label"]) ?? ExtensionJSON.truthyString(object["name"]) ?? ExtensionJSON.truthyString(object["title"]),
          language: ExtensionJSON.truthyString(object["lang"]) ?? ExtensionJSON.truthyString(object["language"])
        )
      } else if let entries = value as? [Any] {
        var label: String?
        for entry in entries {
          if let text = ExtensionJSON.truthyString(entry) {
            if text.range(of: "^https?:", options: [.regularExpression, .caseInsensitive]) != nil {
              add(text, label: label, language: nil)
              label = nil
            } else {
              label = text
            }
          } else {
            collect(entry)
          }
        }
      }
    }
    for value in values { collect(value) }
    return list
  }

  /// Subtitle URL from a string, an array (strings or { url | file, lang }, French first) or an object.
  static func subtitleURL(_ value: Any?) -> URL? {
    if let text = ExtensionJSON.truthyString(value) { return URL.lenient(text) }
    if let object = value as? [String: Any] {
      return URL.lenient(ExtensionJSON.truthyString(object["url"]) ?? ExtensionJSON.truthyString(object["file"]) ?? ExtensionJSON.truthyString(object["src"]))
    }
    if let list = value as? [Any] {
      let french = list.first { entry in
        guard let object = entry as? [String: Any] else { return false }
        let lang = ExtensionJSON.string(object["lang"]) ?? ExtensionJSON.string(object["language"]) ?? ExtensionJSON.string(object["label"]) ?? ""
        return lang.range(of: "^(fr|fre|fra|french)", options: [.regularExpression, .caseInsensitive]) != nil
      }
      if let french, let url = subtitleURL(french) { return url }
      for entry in list {
        if let url = subtitleURL(entry) { return url }
      }
    }
    return nil
  }
}

/// Playable stream of one episode: validated servers ("Server N" titles when missing) + subtitle.
struct ExtensionStream: Hashable {
  var servers: [StreamServer]
  var subtitleURL: URL?
  /// Every subtitle file of the answer, saved with a download.
  var subtitles: [ExtensionSubtitle] = []

  /// More than one server: the user picks one (ServerSelectorModal), unless the session remembers one.
  var needsServerChoice: Bool { servers.count > 1 }

  init(servers: [StreamServer], subtitleURL: URL?) {
    self.servers = servers
    self.subtitleURL = subtitleURL
  }

  init?(parsed: ExtensionParsedStream) {
    var list: [StreamServer] = []
    if let servers = parsed.servers {
      for (index, server) in servers.enumerated() {
        guard let text = server.streamUrl, let url = URL.lenient(text) else { continue }
        let title = ExtensionJSON.nonEmpty(server.title) ?? "Server \(index + 1)"
        list.append(StreamServer(title: title, url: url, headers: server.headers))
      }
    }
    if list.isEmpty {
      guard let url = URL.lenient(parsed.url) else { return nil }
      let title = ExtensionJSON.nonEmpty(parsed.servers?.first?.title) ?? "Server"
      list = [StreamServer(title: title, url: url, headers: parsed.headers)]
    }
    servers = list
    subtitleURL = parsed.subtitle
    subtitles = parsed.subtitles
  }

  /// Index of the server remembered for this session (sessionServer), if any.
  func rememberedIndex(_ title: String?) -> Int? {
    guard let title else { return nil }
    return servers.firstIndex { $0.title == title }
  }

  /// Same server in the list of another episode: the exact title, else the only one with the same title apart from
  /// its numbers (some sources write the episode or the size in it).
  func similarIndex(_ title: String) -> Int? {
    if let exact = rememberedIndex(title) { return exact }
    func bare(_ text: String) -> String {
      text.lowercased().replacingOccurrences(of: "[0-9]+([.,][0-9]+)?", with: "#", options: .regularExpression)
    }
    let matches = servers.indices.filter { bare(servers[$0].title) == bare(title) }
    return matches.count == 1 ? matches[0] : nil
  }
}

/// "Remember selection for this session" (common/modules/session.js `sessionServer`):
/// server title reused automatically until the app quits.
@MainActor
enum StreamSessionMemory {
  static var preferredServerTitle: String?
}

/// Everything the player needs once a stream is resolved (the `files` entry of the Svelte app:
/// url/streamHeaders = servers[selectedIndex], streamServers, subtitle, activeServerIndex).
struct ResolvedPlayback: Identifiable, Hashable {
  let id = UUID()
  var media: Media
  var episode: EpisodeRef
  var servers: [StreamServer]
  var selectedIndex: Int
  var subtitleURL: URL?
  /// Subtitle files of a downloaded episode (then `subtitleURL` is nil).
  var localSubtitles: [PlayerSubtitleFile] = []
  var extensionKey: String
  /// "<title> - Episode <n>" (file name shown by the player, without ".mp4").
  var displayName: String

  var selectedServer: StreamServer? {
    guard !servers.isEmpty else { return nil }
    return servers[min(max(selectedIndex, 0), servers.count - 1)]
  }

  var streamResult: StreamResult { StreamResult(servers: servers, subtitleURL: subtitleURL) }
}

/// Pending "Select Server" step (ServerSelectorModal data).
struct PlaybackServerChoice: Identifiable {
  let id = UUID()
  var media: Media
  var episode: EpisodeRef
  var stream: ExtensionStream
  var extensionKey: String

  var servers: [StreamServer] { stream.servers }

  func playback(selecting index: Int) -> ResolvedPlayback {
    PlaybackResolver.playback(media: media, episode: episode, stream: stream, selectedIndex: index, extensionKey: extensionKey)
  }
}
