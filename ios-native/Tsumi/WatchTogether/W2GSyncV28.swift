import Foundation

// Watch Together v2.8 (common/routes/w2g/PROTOCOL.md "v2.8"): the link of the episode an app gives the members who
// watch from the website, so their browser plays it itself. Ported one to one from
// common/routes/w2g/components/sync.js (`LINKS_FEATURE`, `LINK_NEEDS`, `MAX_LINK_*`, the `linkAsk` cleaner, the `relay`
// rate limit) and links.js (`isPublicLink`, `hostsOf`, `guessLinkType`, `shareableLink`), same values and rules. Only
// the website asks for links and plays them: an app answers `linkAsk`, it never reads `linkInfo`.

extension W2GSync {
  /// `init.features` of a member that answers `linkAsk` with the link of the episode it plays.
  static let linksFeature = "links"
  /// `linkInfo.needs`: headers the stream wants that a browser can't set (it sends its own, or none).
  static let linkNeeds = ["referer", "origin", "user-agent"]
  static let maxLinkLength = 4096
  /// Subtitle files of one `linkInfo`.
  static let maxLinkSubtitles = 8
  static let maxLinkLabel = 60

  /// Headers that change nothing for the server, or that the browser sends itself (links.js HARMLESS_HEADERS). A
  /// stream that wants any other one (Cookie, Authorization, a token header) is opened with something of the user's:
  /// its link is not given.
  static let harmlessLinkHeaders: Set<String> = [
    "accept", "accept-language", "accept-encoding", "range", "cache-control", "pragma", "connection",
    "dnt", "sec-fetch-dest", "sec-fetch-mode", "sec-fetch-site", "sec-ch-ua", "sec-ch-ua-mobile", "sec-ch-ua-platform"
  ]
  /// Query parameters that hold an account's key or password, not the signature of one link (links.js SECRET_PARAMS).
  static let secretLinkParams: Set<String> = ["apikey", "api_key", "api-key", "password", "passwd", "pass", "pwd"]

  private static let videoFileExtensions: Set<String> = [
    "mp4", "m4v", "mkv", "webm", "mov", "avi", "flv", "wmv", "ts", "m2ts", "mpd", "mp3", "m4a", "aac", "ogg", "ogv"
  ]

  /// An http(s) link to a public host, without a user name or password in it (links.js isPublicLink). Links to the
  /// device or its network mean nothing to anyone else, and the website never opens one.
  static func isPublicLink(_ value: String) -> Bool {
    guard value.utf16.count <= maxLinkLength, let components = URLComponents(string: value),
          let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
    guard (components.user ?? "").isEmpty, (components.password ?? "").isEmpty,
          let host = components.host, !host.isEmpty else { return false }
    return ExtensionNetworkPolicy.hostKind(host) == .publicHost
  }

  /// Hosts of the given links, lower case, once each (links.js hostsOf): those of the Stremio addons, whose links carry
  /// the addon's configuration (a debrid key, a token) in their path.
  static func linkHosts(_ urls: [String]) -> [String] {
    var hosts: [String] = []
    for value in urls {
      guard let host = URLComponents(string: value)?.host?.lowercased(), !host.isEmpty, !hosts.contains(host) else { continue }
      hosts.append(host)
    }
    return hosts
  }

  /// "hls" for an HLS playlist, "file" for a video file, nil when the link doesn't say (links.js guessLinkType,
  /// streamkind.js streamKindFromUrl).
  static func guessLinkType(_ url: String) -> String? {
    if url.lowercased().contains(".m3u8") { return "hls" }
    let path = URLComponents(string: url)?.percentEncodedPath
      ?? String(url.split(whereSeparator: { $0 == "?" || $0 == "#" }).first ?? "")
    guard let dot = path.lastIndex(of: ".") else { return nil }
    return videoFileExtensions.contains(path[path.index(after: dot)...].lowercased()) ? "file" : nil
  }

  /// Whether a link can be given: public, not on a private host, no account key in its query.
  private static func isShareableLink(_ value: String, privateHosts: [String]) -> Bool {
    guard isPublicLink(value), let components = URLComponents(string: value), let host = components.host?.lowercased() else { return false }
    if privateHosts.contains(host) { return false }
    return !(components.queryItems ?? []).contains { secretLinkParams.contains($0.name.lowercased()) }
  }

  /// What an app answers to `linkAsk` (links.js shareableLink): the link of its stream, or why it gives none.
  static func shareableLink(_ stream: W2GLinkStream?) -> W2GLinkAnswer {
    guard let stream, !stream.url.isEmpty else { return .refused(.idle) }
    let privateHosts = stream.privateHosts
    guard isShareableLink(stream.url, privateHosts: privateHosts) else { return .refused(.privateLink) }
    var needs = Set<String>()
    for (name, value) in stream.headers where !value.isEmpty {
      let lower = name.lowercased()
      if linkNeeds.contains(lower) {
        needs.insert(lower)
      } else if !harmlessLinkHeaders.contains(lower) {
        return .refused(.privateLink)
      }
    }
    var subtitles: [W2GLinkSubtitle] = []
    for subtitle in stream.subtitles {
      if subtitles.count >= maxLinkSubtitles { break }
      guard isShareableLink(subtitle.url, privateHosts: privateHosts), !subtitles.contains(where: { $0.url == subtitle.url }) else { continue }
      let label = String(subtitle.label.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxLinkLabel))
      subtitles.append(W2GLinkSubtitle(url: subtitle.url, label: label))
    }
    let type = stream.type == "hls" || stream.type == "file" ? stream.type : guessLinkType(stream.url)
    return .link(W2GSharedLink(url: stream.url, type: type, needs: linkNeeds.filter { needs.contains($0) }, subtitles: subtitles))
  }
}

// MARK: - v2.8 values

/// What the player plays, for `linkAsk` (links.js LinkStream).
struct W2GLinkStream {
  var url: String
  /// Headers the stream is opened with: only their names leave the device (`needs`), never their values.
  var headers: [String: String] = [:]
  /// "hls" or "file" when the player knows, nil to guess from the link.
  var type: String?
  var subtitles: [W2GLinkSubtitle] = []
  /// Hosts whose links carry the user's configuration (the Stremio addons, `W2GSync.linkHosts`).
  var privateHosts: [String] = []
}

struct W2GLinkSubtitle: Equatable {
  var url: String
  var label: String
}

/// The link given to a website member (links.js SharedLink).
struct W2GSharedLink: Equatable {
  var url: String
  var type: String?
  var needs: [String]
  var subtitles: [W2GLinkSubtitle]

  /// `linkInfo` payload.
  func json(id: String, mediaKey: String) -> W2GJSON {
    .dict([
      ("id", .text(id)),
      ("mediaKey", .text(mediaKey)),
      ("url", .text(url)),
      ("type", type.map { W2GJSON.text($0) } ?? .null),
      ("needs", .array(needs.map { W2GJSON.text($0) })),
      ("subtitles", .array(subtitles.map { W2GJSON.dict([("url", .text($0.url)), ("label", .text($0.label))]) }))
    ])
  }
}

/// `linkInfo.reason`: off (sharing turned off), idle (no episode in the player), private (a link opened with something
/// of the user's: a download, an addon's configuration, a cookie or key).
enum W2GLinkRefusal: String {
  case off
  case idle
  case privateLink = "private"

  /// `linkInfo` payload.
  func json(id: String) -> W2GJSON {
    .dict([("id", .text(id)), ("reason", .text(rawValue))])
  }
}

enum W2GLinkAnswer: Equatable {
  case link(W2GSharedLink)
  case refused(W2GLinkRefusal)
}
