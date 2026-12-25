import Foundation
import Observation
import UIKit

// Port of electron/src/main/simkl.js (account: sign-in with the device flow of Simkl AUTH V2, tokens, refresh,
// requests) and common/modules/sync/simkl.js (scrobbling targets, scrobbles). The tokens are kept in the Keychain.
// The Client ID comes from the build: Info.plist SimklClientID = $(SIMKL_CLIENT_ID), set by the CI from the repository
// secret (a Simkl app of the "Mobile, desktop & browser apps" type). Empty: "Simkl is not available in this build".
// There is no client secret: the user types a code on simkl.com/pin.

/// What Simkl calls an episode or a movie: shows and movies of TMDB like Trakt, anime by their own ids with the
/// episode of the app (Simkl numbers every season of an anime from 1, like AniList).
enum SimklTarget {
  case standard(TraktTarget)
  case anime(anilistId: Int, malId: Int?, number: Int)

  /// Body of a scrobble request (without the progress).
  var body: [String: Any] {
    switch self {
    case .standard(let target):
      return target.body
    case .anime(let anilistId, let malId, let number):
      var ids: [String: Any] = ["anilist": anilistId]
      if let malId, malId > 0 { ids["mal"] = malId }
      return ["anime": ["ids": ids], "episode": ["number": max(1, number)]]
    }
  }
}

@Observable
@MainActor
final class SimklService {
  static let shared = SimklService()

  enum State: Equatable {
    case unavailable
    case disconnected
    /// Waiting for the user to type the code on Simkl.
    case linking
    case connected
  }

  private struct Token: Codable {
    var access: String
    var refresh: String
    var expiresAt: Date
    var user: String
  }

  private(set) var state: State = .unavailable {
    didSet {
      // The case only: some carry a code or a name.
      let name = String(describing: state).prefix(while: \.isLetter)
      if name != String(describing: oldValue).prefix(while: \.isLetter) { AppLog.info(.accounts, "Simkl: \(name)") }
    }
  }
  private(set) var userName = ""
  private(set) var lastError: String?
  /// Code to type on Simkl during the sign-in (nil before Simkl gave it).
  private(set) var userCode: String?
  @ObservationIgnored private var signInURL: URL?

  private let clientId: String
  @ObservationIgnored private var token: Token?
  @ObservationIgnored private var linkTask: Task<Void, Never>?
  @ObservationIgnored private var linkGeneration = 0
  @ObservationIgnored private var refreshTask: Task<Bool, Never>?
  @ObservationIgnored private var lastWrite = Date.distantPast
  @ObservationIgnored private var scrobbleSequence = 0

  private static let api = "https://api.simkl.com"
  private static let keychainAccount = "simkl.v2"
  /// Read and write access: without media:write, Simkl only allows reading (no scrobble).
  private static let scope = "media:read media:write"
  /// Simkl allows one POST per second.
  private static let writeSpacing: TimeInterval = 1.1
  /// Simkl locks the writes of a user for 20 s after each one.
  nonisolated static let writeLock: TimeInterval = 21

  var isAvailable: Bool { !clientId.isEmpty }
  var isConnected: Bool { state == .connected }

  private init() {
    clientId = Self.credential("SimklClientID")
    guard !clientId.isEmpty else { return }
    if let data = TsumiKeychain.data(for: Self.keychainAccount), let saved = try? JSONDecoder().decode(Token.self, from: data) {
      token = saved
      userName = saved.user
      state = .connected
    } else {
      state = .disconnected
    }
  }

  /// Info.plist value; an unexpanded "$(…)" or blank value means "not set".
  private static func credential(_ key: String) -> String {
    let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return value.hasPrefix("$(") ? "" : value
  }

  private var appVersion: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1"
  }

  /// client_id, app-name and app-version: required on every request.
  private func url(_ path: String) -> URL? {
    var components = URLComponents(string: Self.api + path)
    var items = components?.queryItems ?? []
    items.append(URLQueryItem(name: "client_id", value: clientId))
    items.append(URLQueryItem(name: "app-name", value: "tsumi"))
    items.append(URLQueryItem(name: "app-version", value: appVersion))
    components?.queryItems = items
    return components?.url
  }

  private func headers(auth: Bool) -> [String: String] {
    var headers = [
      "Content-Type": "application/json",
      "User-Agent": "Tsumi/\(appVersion) (iOS)",
      "simkl-api-key": clientId
    ]
    if auth, let token { headers["Authorization"] = "Bearer " + token.access }
    return headers
  }

  /// OAuth request (device, token, refresh, revoke): form-encoded, with the Client ID only.
  private func postForm(_ path: String, _ fields: [(String, String)]) async throws -> (Data, HTTPURLResponse) {
    guard let url = url(path) else { throw ServiceError.invalidResponse }
    var headers = headers(auth: false)
    headers["Content-Type"] = "application/x-www-form-urlencoded"
    return try await HTTP.data(url, method: "POST", headers: headers, body: DeviceAuth.formBody(fields), timeout: 30, allowErrorStatus: true)
  }

  // MARK: - Account

  /// Sign-in with the device flow: Simkl gives a code, its page opens in Safari, and the app asks for the token every
  /// few seconds until the user allowed it there.
  func link() {
    guard isAvailable, linkTask == nil else { return }
    lastError = nil
    linkGeneration += 1
    let generation = linkGeneration
    linkTask = Task { @MainActor [weak self] in
      await self?.runLink()
      if self?.linkGeneration == generation { self?.linkTask = nil }
    }
  }

  private func runLink() async {
    state = .linking
    do {
      let (data, response) = try await postForm("/oauth2/device", [("client_id", clientId), ("scope", Self.scope)])
      if Task.isCancelled { return }
      let json = ServiceJSON.object(data)
      guard (200..<300).contains(response.statusCode), let start = DeviceAuth.start(json) else {
        let word = DeviceAuth.errorWord(json)
        throw ServiceError.api("Simkl refused the sign-in (\(word.isEmpty ? String(response.statusCode) : word)), try again.")
      }
      userCode = start.userCode
      signInURL = start.url
      openSignIn()
      let deadline = Date().addingTimeInterval(start.expiresIn)
      var interval = start.interval
      while true {
        try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        // Simkl never says when the user refuses: the code just stops working.
        if Date() >= deadline { throw ServiceError.api("The Simkl code expired, try again.") }
        let result = try? await postForm("/oauth2/token", [("grant_type", DeviceAuth.grant), ("device_code", start.deviceCode), ("client_id", clientId)])
        if Task.isCancelled { return }
        let answer = result.flatMap { ServiceJSON.object($0.0) }
        switch DeviceAuth.outcome(status: result?.1.statusCode ?? 0, json: answer) {
        case .pending:
          continue
        case .slow:
          interval += 5
          continue
        case .expired:
          throw ServiceError.api("The Simkl code expired, try again.")
        case .denied:
          throw ServiceError.api("Access was denied on Simkl.")
        case .error:
          let word = DeviceAuth.errorWord(answer)
          throw ServiceError.api("Simkl refused the sign-in (\(word.isEmpty ? String(result?.1.statusCode ?? 0) : word)), try again.")
        case .done:
          guard let answer, saveToken(answer, previous: nil) else { throw ServiceError.api("Simkl sent an unreadable answer, try again.") }
          userCode = nil
          signInURL = nil
          await loadUser()
          if Task.isCancelled { return }
          state = .connected
          return
        }
      }
    } catch {
      if Task.isCancelled || error is CancellationError { return }
      AppLog.failure(.accounts, "Simkl sign-in", error)
      lastError = error.localizedDescription
      userCode = nil
      signInURL = nil
      state = token != nil ? .connected : .disconnected
    }
  }

  /// Opens the Simkl page of the running sign-in (again).
  func openSignIn() {
    guard let signInURL else { return }
    UIApplication.shared.open(signInURL)
  }

  func cancelLink() {
    linkTask?.cancel()
    linkTask = nil
    linkGeneration += 1
    lastError = nil
    userCode = nil
    signInURL = nil
    if case .linking = state { state = token != nil ? .connected : .disconnected }
  }

  func unlink() {
    cancelLink()
    let old = token
    token = nil
    userName = ""
    TsumiKeychain.remove(Self.keychainAccount)
    LibrarySync.shared.forget(.simkl)
    if isAvailable { state = .disconnected }
    if let old {
      let fields = [("token", old.refresh), ("client_id", clientId)]
      Task { _ = try? await self.postForm("/oauth2/revoke", fields) }
    }
  }

  /// Name shown in Settings ("Connected as …").
  private func loadUser() async {
    guard let url = url("/users/settings"),
          let result = try? await HTTP.data(url, headers: headers(auth: true), allowErrorStatus: true),
          (200..<300).contains(result.1.statusCode),
          let json = ServiceJSON.object(result.0), let user = json.dict("user") else { return }
    let name = String((user.string("name") ?? "").prefix(80))
    userName = name
    token?.user = name
    persist()
  }

  @discardableResult
  private func saveToken(_ json: [String: Any], previous: Token?) -> Bool {
    guard let access = json.string("access_token"), !access.isEmpty,
          let refresh = json.string("refresh_token") ?? previous?.refresh, !refresh.isEmpty else { return false }
    let expiresIn = json.double("expires_in").flatMap { $0 > 0 ? $0 : nil } ?? 7 * 86_400
    token = Token(access: access, refresh: refresh, expiresAt: Date().addingTimeInterval(expiresIn), user: previous?.user ?? "")
    persist()
    return true
  }

  private func persist() {
    guard let token, let data = try? JSONEncoder().encode(token) else { return }
    TsumiKeychain.set(data, for: Self.keychainAccount)
  }

  /// Refreshes the access token. Simkl keeps the same refresh token (180 days, extended by each use); a refused refresh
  /// token disconnects the account.
  private func refresh() async -> Bool {
    if let refreshTask { return await refreshTask.value }
    guard let current = token else { return false }
    let task = Task { @MainActor [weak self] () -> Bool in
      guard let self else { return false }
      let fields = [("grant_type", "refresh_token"), ("client_id", self.clientId), ("refresh_token", current.refresh)]
      guard let result = try? await self.postForm("/oauth2/token", fields) else { return false }
      // A disconnect (or a new sign-in) while the request ran wins.
      guard self.token?.refresh == current.refresh else { return false }
      let status = result.1.statusCode
      if (200..<300).contains(status), let json = ServiceJSON.object(result.0) {
        return self.saveToken(json, previous: current)
      }
      if status == 400 || status == 401 {
        self.token = nil
        self.userName = ""
        TsumiKeychain.remove(Self.keychainAccount)
        self.lastError = "The Simkl session expired, connect again."
        self.state = .disconnected
      }
      return false
    }
    refreshTask = task
    let result = await task.value
    refreshTask = nil
    return result
  }

  // MARK: - Requests

  /// Authenticated request. Returns the status (0: not possible / network error) and the decoded JSON.
  func request(_ method: String, _ path: String, body: [String: Any]? = nil, retried: Bool = false) async -> (status: Int, json: Any?) {
    guard isAvailable, token != nil, let url = url(path) else { return (0, nil) }
    if let token, Date() > token.expiresAt.addingTimeInterval(-60) { _ = await refresh() }
    guard token != nil else { return (401, nil) }
    if method != "GET" {
      let wait = lastWrite.addingTimeInterval(Self.writeSpacing).timeIntervalSinceNow
      lastWrite = max(Date(), lastWrite.addingTimeInterval(Self.writeSpacing))
      if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }
    let payload = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    guard let result = try? await HTTP.data(url, method: method, headers: headers(auth: true), body: payload, timeout: 30, allowErrorStatus: true) else {
      return (0, nil)
    }
    let response = result.1
    if response.statusCode == 401, !retried, await refresh() {
      return await request(method, path, body: body, retried: true)
    }
    if response.statusCode == 429, !retried {
      let retryAfter = Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
      // A daily quota (hours) is not waited for.
      if retryAfter <= 10 {
        try? await Task.sleep(nanoseconds: UInt64((retryAfter + 0.1) * 1_000_000_000))
        return await request(method, path, body: body, retried: true)
      }
    }
    let json: Any? = result.0.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: result.0))
    return (response.statusCode, json)
  }

  /// HTTP 400 RATE_LIMIT: another write of this user less than 20 s ago.
  nonisolated static func writeLocked(_ result: (status: Int, json: Any?)) -> Bool {
    guard result.status == 400, let json = result.json as? [String: Any] else { return false }
    return ["error", "code", "message"].contains { key in
      guard let text = json.string(key)?.lowercased() else { return false }
      return text.contains("rate_limit") || text.contains("rate limit") || text.contains("ratelimit")
    }
  }

  /// /scrobble/start | pause | stop. Stop at 80% or more marks it watched on Simkl, below it saves the progress.
  /// Returns the status (429 when the write lock or a newer scrobble left it out).
  @discardableResult
  func scrobble(_ action: ScrobbleAction, target: SimklTarget, progress: Double) async -> Int {
    scrobbleSequence += 1
    let turn = scrobbleSequence
    var body = target.body
    body["progress"] = ScrobbleBody.progress(progress)
    let result = await request("POST", "/scrobble/\(action.path)", body: body)
    guard Self.writeLocked(result) else { return result.status }
    // A pause right after the start: sent again once the lock is over, unless a newer scrobble was sent meanwhile.
    try? await Task.sleep(nanoseconds: UInt64(Self.writeLock * 1_000_000_000))
    guard turn == scrobbleSequence else { return 429 }
    let second = await request("POST", "/scrobble/\(action.path)", body: body)
    return Self.writeLocked(second) ? 429 : second.status
  }

  // MARK: - Targets

  /// Target of an episode / movie; nil when it is not scrobbled (anime scrobbling off, a Sora module result).
  func target(for media: Media, episode ref: EpisodeRef) async -> SimklTarget? {
    if media.isSoraResult { return nil }
    if media.source == .tmdb {
      return await TraktTarget.resolve(media, episode: ref, anime: false).map { SimklTarget.standard($0) }
    }
    guard AppSettings.shared.values.simklScrobbleAnime, let anilistId = media.anilistId else { return nil }
    return .anime(anilistId: anilistId, malId: media.malId, number: ref.number)
  }
}
