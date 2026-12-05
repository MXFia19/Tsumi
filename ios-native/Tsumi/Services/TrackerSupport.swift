import Foundation

// Helpers of the trackers other than Trakt (SimklService.swift, MDBListService.swift): sign-in with a code (OAuth 2.0
// device authorization grant, RFC 8628), API keys and scrobble bodies. Port of electron/src/main/deviceAuth.js and
// common/modules/sync/scrobbletargets.js.

enum DeviceAuth {
  static let grant = "urn:ietf:params:oauth:grant-type:device_code"

  struct Start {
    var deviceCode: String
    var userCode: String
    var url: URL
    var expiresIn: TimeInterval
    var interval: TimeInterval
  }

  enum Outcome {
    case done
    case pending
    case slow
    case expired
    case denied
    case error
  }

  /// Answer of the device authorization endpoint; nil when it is not one (or its page is not https).
  static func start(_ json: [String: Any]?) -> Start? {
    guard let json, let deviceCode = json.string("device_code"), !deviceCode.isEmpty,
          let userCode = json.string("user_code"), !userCode.isEmpty else { return nil }
    guard let url = httpsURL(json.string("verification_uri_complete")) ?? httpsURL(json.string("verification_uri")) else { return nil }
    let expiresIn = json.double("expires_in") ?? 0
    let interval = json.double("interval") ?? 0
    return Start(
      deviceCode: deviceCode,
      userCode: String(userCode.prefix(32)),
      url: url,
      expiresIn: expiresIn > 0 ? min(expiresIn, 3600) : 600,
      interval: interval >= 1 ? min(interval, 60) : 5
    )
  }

  /// Only https pages are opened (the answer comes from the network).
  static func httpsURL(_ text: String?) -> URL? {
    guard let text, let url = URL(string: text), url.scheme?.lowercased() == "https", url.host != nil else { return nil }
    return url
  }

  /// What an answer of the token endpoint means while the sign-in waits for the user.
  static func outcome(status: Int, json: [String: Any]?) -> Outcome {
    if (200..<300).contains(status) { return json?.string("access_token") != nil ? .done : .error }
    switch json?.string("error") ?? "" {
    case "authorization_pending": return .pending
    case "slow_down": return .slow
    case "expired_token": return .expired
    case "access_denied": return .denied
    default:
      // A server error or a rate limit is not the end of the sign-in: asked again at the next interval.
      return status == 429 || status >= 500 || status == 0 ? .pending : .error
    }
  }

  /// OAuth error code reduced to a short word that is safe to show (never the description).
  static func errorWord(_ json: [String: Any]?) -> String {
    String((json?.string("error") ?? "").filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") }.prefix(40))
  }

  /// An API key typed or pasted in the settings: trimmed, letters, digits, - and _ only; nil when it can't be a key.
  static func cleanAPIKey(_ text: String) -> String? {
    let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard (8...128).contains(key.count), key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }) else { return nil }
    return key
  }

  /// Body of an application/x-www-form-urlencoded request.
  static func formBody(_ fields: [(String, String)]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    let text = fields.map { key, value in
      "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
    }.joined(separator: "&")
    return Data(text.utf8)
  }
}

enum ScrobbleBody {
  /// Percentage sent to a tracker: 0-100, two decimals at most.
  static func progress(_ value: Double) -> Double {
    let clamped = min(100, max(0, value.isFinite ? value : 0))
    return (clamped * 100).rounded() / 100
  }
}

/// Scrobble action (session.js start / pause / stop).
enum ScrobbleAction {
  case start
  case pause
  case stop

  var path: String {
    switch self {
    case .start: return "start"
    case .pause: return "pause"
    case .stop: return "stop"
    }
  }
}
