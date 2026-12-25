import AuthenticationServices
import Foundation
import Observation

// Port of electron/src/main/mdblist.js (account: sign-in with MDBList, the authorization code flow with PKCE and tokens
// refreshed, or the personal API key of the user checked with GET /user; requests) and common/modules/sync/mdblist.js
// (scrobbling targets, scrobbles). The account is kept in the Keychain.
// The Client ID of the sign-in comes from the build: Info.plist MDBListClientID = $(MDBLIST_CLIENT_ID), set by the CI
// from the repository secret (a "Public PKCE App" of mdblist.com/developer, redirect URI
// https://mxfia19.github.io/Tsumi/mdblist/). Empty: only the API key. There is no client secret.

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
    /// Sign-in page open (ASWebAuthenticationSession), then token exchange.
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

  private(set) var state: State = .disconnected {
    didSet {
      // The case only: some carry a code or a name.
      let name = String(describing: state).prefix(while: \.isLetter)
      if name != String(describing: oldValue).prefix(while: \.isLetter) { AppLog.info(.accounts, "MDBList: \(name)") }
    }
  }
  private(set) var userName = ""
  private(set) var lastError: String?

  private let clientId: String
  @ObservationIgnored private var account: Account?
  /// Incremented by link / connect / cancel / unlink, so a running request doesn't apply its result.
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var linkTask: Task<Void, Never>?
  @ObservationIgnored private var authenticator: TraktWebAuthenticator?
  @ObservationIgnored private var refreshTask: Task<Bool, Never>?

  private static let api = "https://api.mdblist.com"
  private static let keychainAccount = "mdblist.v1"
  /// Redirect URI registered in the MDBList app (electron/src/main/deviceAuth.js MDBLIST_REDIRECT_URI): MDBList only
  /// accepts https or loopback redirects, so a GitHub Pages page (docs/mdblist/index.html) that opens
  /// tsumi://mdblist/callback. Identical in the authorize request and the token exchange.
  static let redirectURI = "https://mxfia19.github.io/Tsumi/mdblist/"
  static let callbackHost = "mdblist"

  /// The build has a Client ID: sign-in with MDBList, else only the API key.
  var isSignInAvailable: Bool { !clientId.isEmpty }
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

  /// OAuth request (token, refresh, revoke): form-encoded, with the Client ID only. The OAuth paths need their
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

  // MARK: - Sign-in with MDBList

  /// Authorize page of MDBList: authorization code flow with PKCE (S256), the only scope is write.
  private func authorizeURL(state: String, challenge: String) -> URL? {
    var components = URLComponents(string: "https://mdblist.com/oauth/authorize/")
    components?.queryItems = [
      URLQueryItem(name: "response_type", value: "code"),
      URLQueryItem(name: "client_id", value: clientId),
      URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
      URLQueryItem(name: "scope", value: "write"),
      URLQueryItem(name: "state", value: state),
      URLQueryItem(name: "code_challenge", value: challenge),
      URLQueryItem(name: "code_challenge_method", value: "S256")
    ]
    return components?.url
  }

  /// Sign-in with the authorization code flow and PKCE: MDBList's authorize page in an ASWebAuthenticationSession, then
  /// the code (from tsumi://mdblist/callback) is exchanged with the code_verifier of this attempt.
  func link() {
    guard isSignInAvailable, linkTask == nil, state != .linking else { return }
    generation += 1
    let current = generation
    lastError = nil
    linkTask = Task { @MainActor [weak self] in
      await self?.runLink(current)
      if self?.generation == current { self?.linkTask = nil }
    }
  }

  private func runLink(_ current: Int) async {
    let verifier = TraktPKCE.random(bytes: 32)
    let expectedState = TraktPKCE.random(bytes: 24)
    guard let url = authorizeURL(state: expectedState, challenge: TraktPKCE.challenge(for: verifier)) else { return }
    state = .linking
    let authenticator = TraktWebAuthenticator(serviceName: "MDBList")
    self.authenticator = authenticator
    defer { if self.authenticator === authenticator { self.authenticator = nil } }
    do {
      let callbackURL = try await authenticator.authenticate(url: url)
      guard current == generation, !Task.isCancelled else { return }
      // Only the answer to this attempt is accepted (an old or forged link carries another state).
      guard let result = TraktPKCE.callback(callbackURL, host: Self.callbackHost), result.state == expectedState else {
        throw ServiceError.api("MDBList sent back an invalid answer, try again.")
      }
      if !result.error.isEmpty || result.code.isEmpty {
        if result.error == "access_denied" { throw ServiceError.api("Access was denied on MDBList.") }
        let word = TraktPKCE.errorCode(result.error)
        throw ServiceError.api("MDBList could not sign you in (\(word.isEmpty ? "unknown error" : word)), try again.")
      }
      let (data, response) = try await postForm("/oauth/token/", [
        ("grant_type", "authorization_code"),
        ("code", result.code),
        ("redirect_uri", Self.redirectURI),
        ("client_id", clientId),
        ("code_verifier", verifier)
      ])
      guard current == generation, !Task.isCancelled else { return }
      let json = ServiceJSON.object(data)
      guard (200..<300).contains(response.statusCode) else {
        let word = DeviceAuth.errorWord(json)
        throw ServiceError.api("MDBList refused the sign-in (\(word.isEmpty ? String(response.statusCode) : word)), try again.")
      }
      guard let tokens = json, var signedIn = Self.oauthAccount(tokens, previous: nil) else {
        throw ServiceError.api("MDBList sent an unreadable answer, try again.")
      }
      if let found = try? await fetchUser(signedIn) { signedIn.user = found.user }
      guard current == generation, !Task.isCancelled else { return }
      save(signedIn)
      lastError = nil
      state = .connected
    } catch {
      guard current == generation, !Task.isCancelled, !(error is CancellationError) else { return }
      // Closing the sign-in sheet is not an error.
      if let authError = error as? ASWebAuthenticationSessionError, authError.code == .canceledLogin {
        state = account != nil ? .connected : .disconnected
        return
      }
      AppLog.failure(.accounts, "MDBList sign-in", error)
      lastError = error.localizedDescription
      state = account != nil ? .connected : .disconnected
    }
  }

  /// tsumi://mdblist/... that reached the app through onOpenURL (the sign-in session normally catches it): completes the
  /// running sign-in, which checks its state; ignored when none is running.
  func handleCallback(_ url: URL) {
    _ = authenticator?.deliver(url)
  }

  /// Account of an answer of the token endpoint; a refresh keeps the refresh token (when none is sent back) and the name.
  private static func oauthAccount(_ json: [String: Any], previous: Account?) -> Account? {
    guard let access = json.string("access_token"), !access.isEmpty,
          let refresh = json.string("refresh_token").flatMap({ $0.isEmpty ? nil : $0 }) ?? previous?.refresh, !refresh.isEmpty else { return nil }
    // MDBList access tokens last 30 days.
    let expiresIn = json.double("expires_in").flatMap { $0 > 0 ? $0 : nil } ?? 30 * 86_400
    return Account(access: access, refresh: refresh, expiresAt: Date().addingTimeInterval(expiresIn), user: previous?.user ?? "")
  }

  func cancelLink() {
    guard state == .linking else { return }
    generation += 1
    stopLink()
    lastError = nil
    state = account != nil ? .connected : .disconnected
  }

  /// Cancelling the task closes the sign-in sheet (TraktWebAuthenticator).
  private func stopLink() {
    linkTask?.cancel()
    linkTask = nil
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
    LibrarySync.shared.forget(.mdblist)
    state = .disconnected
    if let old, old.kind == .oauth, let refresh = old.refresh, isSignInAvailable {
      let fields = [("token", refresh), ("client_id", clientId)]
      Task { _ = try? await self.postForm("/oauth/revoke_token/", fields) }
    }
  }

  /// Refreshes the access token of a sign-in with MDBList; a refused refresh token disconnects the account.
  private func refresh() async -> Bool {
    if let refreshTask { return await refreshTask.value }
    guard let current = account, current.kind == .oauth, let refreshToken = current.refresh, isSignInAvailable else { return false }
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
  @discardableResult
  func scrobble(_ action: ScrobbleAction, target: TraktTarget, progress: Double) async -> Int {
    var body = target.mdblistBody
    body["progress"] = ScrobbleBody.progress(progress)
    body["app_name"] = "Tsumi"
    body["app_version"] = appVersion
    return await request("POST", "/scrobble/\(action.path)", body: body).status
  }

  // MARK: - Targets

  /// Target of an episode / movie (TMDB / TVDB / IMDb ids, like Trakt); nil when it is not scrobbled.
  func target(for media: Media, episode ref: EpisodeRef) async -> TraktTarget? {
    await TraktTarget.resolve(media, episode: ref, anime: AppSettings.shared.values.mdblistScrobbleAnime)
  }
}
