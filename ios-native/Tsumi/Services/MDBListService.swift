import Foundation
import Observation
import UIKit

// Port of electron/src/main/mdblist.js (account: sign-in with a code typed on mdblist.com, the OAuth device flow with
// tokens refreshed, or the personal API key of the user checked with GET /user; requests) and
// common/modules/sync/mdblist.js (scrobbling targets, scrobbles). The account is kept in the Keychain.
// The Client ID of the sign-in with a code comes from the build: Info.plist MDBListClientID = $(MDBLIST_CLIENT_ID), set by
// the CI from the repository secret (a "Device Code App" of mdblist.com/developer). Empty: only the API key. There is no
// client secret.

extension TraktTarget {
  /// MDBList scrobble body (without the progress): the season and the episode go inside `show`.
  var mdblistBody: [String: Any] {
    if isMovie { return ["movie": ["ids": Self.jsonIds(movieIds)]] }
    return ["show": ["ids": Self.jsonIds(showIds), "season": season ?? 0, "episode": number ?? 0]]
  }
}

@Observable
@MainActor
final class MDBListService {
  static let shared = MDBListService()

  enum State: Equatable {
    case disconnected
    /// Waiting for the user to type the code on MDBList.
    case linking
    /// The key is being checked with MDBList.
    case checking
    case connected
  }

  /// Saved account: the API key of the user, or the tokens of a sign-in with a code. The first versions saved
  /// { key, user } only: an account without `kind` is an API key.
  private struct Account: Codable {
    enum Kind: String, Codable {
      case key
      case oauth
    }

    enum CodingKeys: String, CodingKey {
      case kind
      case key
      case access
      case refresh
      case expiresAt
      case user
    }

    var kind: Kind
    var key: String?
    var access: String?
    var refresh: String?
    var expiresAt: Date?
    var user: String

    init(key: String, user: String) {
      kind = .key
      self.key = key
      self.user = user
    }

    init(access: String, refresh: String, expiresAt: Date, user: String) {
      kind = .oauth
      self.access = access
      self.refresh = refresh
      self.expiresAt = expiresAt
      self.user = user
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .key
      key = try container.decodeIfPresent(String.self, forKey: .key)
      access = try container.decodeIfPresent(String.self, forKey: .access)
      refresh = try container.decodeIfPresent(String.self, forKey: .refresh)
      expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
      user = try container.decodeIfPresent(String.self, forKey: .user) ?? ""
    }

    var isValid: Bool {
      switch kind {
      case .key: return key.flatMap { DeviceAuth.cleanAPIKey($0) } != nil
      case .oauth: return !(access ?? "").isEmpty && !(refresh ?? "").isEmpty
      }
    }
  }

  private(set) var state: State = .disconnected
  private(set) var userName = ""
  private(set) var lastError: String?
  /// Code to type on MDBList during the sign-in (nil before MDBList gave it).
  private(set) var userCode: String?
  @ObservationIgnored private var signInURL: URL?

  private let clientId: String
  @ObservationIgnored private var account: Account?
  /// Incremented by link / connect / cancel / unlink, so a running request doesn't apply its result.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var linkTask: Task<Void, Never>?
  @ObservationIgnored private var refreshTask: Task<Bool, Never>?

  private static let api = "https://api.mdblist.com"
  private static let keychainAccount = "mdblist.v1"

  /// The build has a Client ID: sign-in with a code, else only the API key.
  var isCodeSignInAvailable: Bool { !clientId.isEmpty }
  var isConnected: Bool { state == .connected }

  private init() {
    clientId = Self.credential("MDBListClientID")
    if let data = TsumiKeychain.data(for: Self.keychainAccount), let saved = try? JSONDecoder().decode(Account.self, from: data),
       saved.isValid {
      account = saved
      userName = saved.user
      state = .connected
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

  /// API key accounts add ?apikey=.
  private func url(_ path: String, account: Account?) -> URL? {
    var components = URLComponents(string: Self.api + path)
    if let account, account.kind == .key, let key = account.key {
      var items = components?.queryItems ?? []
      items.append(URLQueryItem(name: "apikey", value: key))
      components?.queryItems = items
    }
    return components?.url
  }

  /// Accounts of a sign-in with a code send their token.
  private func headers(_ account: Account?) -> [String: String] {
    var headers = ["Content-Type": "application/json", "User-Agent": "Tsumi/\(appVersion) (iOS)"]
    if let account, account.kind == .oauth, let access = account.access { headers["Authorization"] = "Bearer " + access }
    return headers
  }

  /// OAuth request (device, token, refresh, revoke): form-encoded, with the Client ID only. The OAuth paths need their
  /// trailing slash.
  private func postForm(_ path: String, _ fields: [(String, String)]) async throws -> (Data, HTTPURLResponse) {
    guard let url = URL(string: Self.api + path) else { throw ServiceError.invalidResponse }
    let headers = ["Content-Type": "application/x-www-form-urlencoded", "User-Agent": "Tsumi/\(appVersion) (iOS)"]
    return try await HTTP.data(url, method: "POST", headers: headers, body: DeviceAuth.formBody(fields), timeout: 30, allowErrorStatus: true)
  }

  /// Name shown in Settings ("Connected as …").
  private func fetchUser(_ account: Account) async throws -> (status: Int, user: String) {
    guard let url = url("/user", account: account) else { throw ServiceError.invalidResponse }
    let (data, response) = try await HTTP.data(url, headers: headers(account), timeout: 30, allowErrorStatus: true)
    let json = ServiceJSON.object(data)
    return (response.statusCode, String((json?.string("username") ?? json?.string("name") ?? "").prefix(80)))
  }

  private func save(_ saved: Account) {
    account = saved
    userName = saved.user
    if let encoded = try? JSONEncoder().encode(saved) { TsumiKeychain.set(encoded, for: Self.keychainAccount) }
  }

  // MARK: - Sign-in with a code

  /// Sign-in with the device flow: MDBList gives a code, its page opens in Safari, and the app asks for the token every
  /// few seconds until the user allowed it there.
  func link() {
    guard isCodeSignInAvailable, linkTask == nil, state != .linking else { return }
    generation += 1
    let current = generation
    lastError = nil
    linkTask = Task { @MainActor [weak self] in
      await self?.runLink(current)
      if self?.generation == current { self?.linkTask = nil }
    }
  }

  private func runLink(_ current: Int) async {
    state = .linking
    do {
      let (data, response) = try await postForm("/oauth/device-authorization/", [("client_id", clientId), ("scope", "write")])
      guard current == generation, !Task.isCancelled else { return }
      let json = ServiceJSON.object(data)
      guard (200..<300).contains(response.statusCode), let start = DeviceAuth.start(json) else {
        let word = DeviceAuth.errorWord(json)
        throw ServiceError.api("MDBList refused the sign-in (\(word.isEmpty ? String(response.statusCode) : word)), try again.")
      }
      userCode = start.userCode
      signInURL = start.url
      openSignIn()
      let deadline = Date().addingTimeInterval(start.expiresIn)
      var interval = start.interval
      while true {
        try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        if Date() >= deadline { throw ServiceError.api("The MDBList code expired, try again.") }
        let result = try? await postForm("/oauth/token/", [("grant_type", DeviceAuth.grant), ("device_code", start.deviceCode), ("client_id", clientId)])
        guard current == generation, !Task.isCancelled else { return }
        let answer = result.flatMap { ServiceJSON.object($0.0) }
        switch DeviceAuth.outcome(status: result?.1.statusCode ?? 0, json: answer) {
        case .pending:
          continue
        case .slow:
          interval += 5
          continue
        case .expired:
          throw ServiceError.api("The MDBList code expired, try again.")
        case .denied:
          throw ServiceError.api("Access was denied on MDBList.")
        case .error:
          let word = DeviceAuth.errorWord(answer)
          throw ServiceError.api("MDBList refused the sign-in (\(word.isEmpty ? String(result?.1.statusCode ?? 0) : word)), try again.")
        case .done:
          guard let answer, var signedIn = Self.oauthAccount(answer, previous: nil) else {
            throw ServiceError.api("MDBList sent an unreadable answer, try again.")
          }
          userCode = nil
          signInURL = nil
          if let found = try? await fetchUser(signedIn) { signedIn.user = found.user }
          guard current == generation, !Task.isCancelled else { return }
          save(signedIn)
          lastError = nil
          state = .connected
          return
        }
      }
    } catch {
      guard current == generation, !Task.isCancelled, !(error is CancellationError) else { return }
      lastError = error.localizedDescription
      userCode = nil
      signInURL = nil
      state = account != nil ? .connected : .disconnected
    }
  }

  /// Account of an answer of the token endpoint; a refresh keeps the refresh token (when none is sent back) and the name.
  private static func oauthAccount(_ json: [String: Any], previous: Account?) -> Account? {
    guard let access = json.string("access_token"), !access.isEmpty,
          let refresh = json.string("refresh_token").flatMap({ $0.isEmpty ? nil : $0 }) ?? previous?.refresh, !refresh.isEmpty else { return nil }
    // MDBList access tokens last 30 days.
    let expiresIn = json.double("expires_in").flatMap { $0 > 0 ? $0 : nil } ?? 30 * 86_400
    return Account(access: access, refresh: refresh, expiresAt: Date().addingTimeInterval(expiresIn), user: previous?.user ?? "")
  }

  /// Opens the MDBList page of the running sign-in (again).
  func openSignIn() {
    guard let signInURL else { return }
    UIApplication.shared.open(signInURL)
  }

  func cancelLink() {
    guard state == .linking else { return }
    generation += 1
    stopLink()
    lastError = nil
    state = account != nil ? .connected : .disconnected
  }

  private func stopLink() {
    linkTask?.cancel()
    linkTask = nil
    userCode = nil
    signInURL = nil
  }

  // MARK: - API key

  /// Checks the key with GET /user and keeps it when MDBList accepts it.
  func connect(_ text: String) async {
    guard let key = DeviceAuth.cleanAPIKey(text) else {
      lastError = "This is not an MDBList API key."
      return
    }
    generation += 1
    let current = generation
    stopLink()
    lastError = nil
    state = .checking
    var error: String?
    do {
      var checked = Account(key: key, user: "")
      let answer = try await fetchUser(checked)
      guard current == generation else { return }
      if (200..<300).contains(answer.status) {
        checked.user = answer.user
        save(checked)
      } else if answer.status == 401 || answer.status == 403 {
        error = "MDBList refused this API key."
      } else {
        error = "MDBList could not check the key (\(answer.status)), try again."
      }
    } catch let failure {
      guard current == generation else { return }
      error = "Could not reach MDBList: \(failure.localizedDescription)"
    }
    lastError = error
    state = account != nil ? .connected : .disconnected
  }

  func unlink() {
    generation += 1
    stopLink()
    let old = account
    account = nil
    userName = ""
    lastError = nil
    TsumiKeychain.remove(Self.keychainAccount)
    state = .disconnected
    if let old, old.kind == .oauth, let refresh = old.refresh, isCodeSignInAvailable {
      let fields = [("token", refresh), ("client_id", clientId)]
      Task { _ = try? await self.postForm("/oauth/revoke_token/", fields) }
    }
  }

  /// Refreshes the access token of a sign-in with a code; a refused refresh token disconnects the account.
  private func refresh() async -> Bool {
    if let refreshTask { return await refreshTask.value }
    guard let current = account, current.kind == .oauth, let refreshToken = current.refresh, isCodeSignInAvailable else { return false }
    let task = Task { @MainActor [weak self] () -> Bool in
      guard let self else { return false }
      let fields = [("grant_type", "refresh_token"), ("refresh_token", refreshToken), ("client_id", self.clientId)]
      guard let result = try? await self.postForm("/oauth/token/", fields) else { return false }
      // A disconnect (or a new sign-in) while the request ran wins: its answer must not bring the old account back.
      guard self.account?.refresh == refreshToken else { return false }
      let status = result.1.statusCode
      if (200..<300).contains(status), let json = ServiceJSON.object(result.0), let next = Self.oauthAccount(json, previous: current) {
        self.save(next)
        return true
      }
      if status == 400 || status == 401 {
        self.account = nil
        self.userName = ""
        TsumiKeychain.remove(Self.keychainAccount)
        self.lastError = "The MDBList session expired, connect again."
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

  /// Request with the account (API key or token). Returns the status (0: not possible / network error) and the decoded
  /// JSON.
  func request(_ method: String, _ path: String, body: [String: Any]? = nil, retried: Bool = false) async -> (status: Int, json: Any?) {
    guard let current = account else { return (0, nil) }
    if current.kind == .oauth, Date() > (current.expiresAt ?? .distantPast).addingTimeInterval(-60) { _ = await refresh() }
    guard let account else { return (401, nil) }
    guard let url = url(path, account: account) else { return (0, nil) }
    let payload = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    guard let result = try? await HTTP.data(url, method: method, headers: headers(account), body: payload, timeout: 30, allowErrorStatus: true) else {
      return (0, nil)
    }
    let response = result.1
    if response.statusCode == 401, account.kind == .oauth, !retried, await refresh() {
      return await request(method, path, body: body, retried: true)
    }
    if response.statusCode == 429, !retried {
      let retryAfter = Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
      if retryAfter <= 10 {
        try? await Task.sleep(nanoseconds: UInt64((retryAfter + 0.1) * 1_000_000_000))
        return await request(method, path, body: body, retried: true)
      }
    }
    let json: Any? = result.0.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: result.0))
    return (response.statusCode, json)
  }

  /// /scrobble/start | pause | stop. Pause or stop at 80% or more marks it watched on MDBList, below it saves the
  /// progress.
  func scrobble(_ action: ScrobbleAction, target: TraktTarget, progress: Double) async {
    var body = target.mdblistBody
    body["progress"] = ScrobbleBody.progress(progress)
    body["app_name"] = "Tsumi"
    body["app_version"] = appVersion
    _ = await request("POST", "/scrobble/\(action.path)", body: body)
  }

  // MARK: - Targets

  /// Target of an episode / movie (TMDB / TVDB / IMDb ids, like Trakt); nil when it is not scrobbled.
  func target(for media: Media, episode ref: EpisodeRef) async -> TraktTarget? {
    await TraktTarget.resolve(media, episode: ref, anime: AppSettings.shared.values.mdblistScrobbleAnime)
  }
}
