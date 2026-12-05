import Foundation
import Observation

// Port of electron/src/main/mdblist.js (account: the personal API key of the user, checked with GET /user, requests)
// and common/modules/sync/mdblist.js (scrobbling targets, scrobbles). The key is kept in the Keychain.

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
    /// The key is being checked with MDBList.
    case checking
    case connected
  }

  private struct Account: Codable {
    var key: String
    var user: String
  }

  private(set) var state: State = .disconnected
  private(set) var userName = ""
  private(set) var lastError: String?

  @ObservationIgnored private var account: Account?
  @ObservationIgnored private var generation = 0

  private static let api = "https://api.mdblist.com"
  private static let keychainAccount = "mdblist.v1"

  var isConnected: Bool { state == .connected }

  private init() {
    if let data = TsumiKeychain.data(for: Self.keychainAccount), let saved = try? JSONDecoder().decode(Account.self, from: data),
       DeviceAuth.cleanAPIKey(saved.key) != nil {
      account = saved
      userName = saved.user
      state = .connected
    }
  }

  private var appVersion: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1"
  }

  private func url(_ path: String, key: String) -> URL? {
    var components = URLComponents(string: Self.api + path)
    var items = components?.queryItems ?? []
    items.append(URLQueryItem(name: "apikey", value: key))
    components?.queryItems = items
    return components?.url
  }

  private var headers: [String: String] {
    ["Content-Type": "application/json", "User-Agent": "Tsumi/\(appVersion) (iOS)"]
  }

  // MARK: - Account

  /// Checks the key with GET /user and keeps it when MDBList accepts it.
  func connect(_ text: String) async {
    guard let key = DeviceAuth.cleanAPIKey(text) else {
      lastError = "This is not an MDBList API key."
      return
    }
    generation += 1
    let current = generation
    lastError = nil
    state = .checking
    var error: String?
    do {
      guard let url = url("/user", key: key) else { throw ServiceError.invalidResponse }
      let (data, response) = try await HTTP.data(url, headers: headers, timeout: 30, allowErrorStatus: true)
      guard current == generation else { return }
      if (200..<300).contains(response.statusCode) {
        let json = ServiceJSON.object(data)
        let name = String((json?.string("username") ?? json?.string("name") ?? "").prefix(80))
        let saved = Account(key: key, user: name)
        account = saved
        userName = name
        if let encoded = try? JSONEncoder().encode(saved) { TsumiKeychain.set(encoded, for: Self.keychainAccount) }
      } else if response.statusCode == 401 || response.statusCode == 403 {
        error = "MDBList refused this API key."
      } else {
        error = "MDBList could not check the key (\(response.statusCode)), try again."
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
    account = nil
    userName = ""
    lastError = nil
    TsumiKeychain.remove(Self.keychainAccount)
    state = .disconnected
  }

  // MARK: - Requests

  /// Request with the API key. Returns the status (0: not possible / network error) and the decoded JSON.
  func request(_ method: String, _ path: String, body: [String: Any]? = nil, retried: Bool = false) async -> (status: Int, json: Any?) {
    guard let account, let url = url(path, key: account.key) else { return (0, nil) }
    let payload = body.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
    guard let result = try? await HTTP.data(url, method: method, headers: headers, body: payload, timeout: 30, allowErrorStatus: true) else {
      return (0, nil)
    }
    let response = result.1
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
