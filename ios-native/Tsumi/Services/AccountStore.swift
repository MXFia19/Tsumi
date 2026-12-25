import Foundation
import Security

// Token storage of the AniList / MyAnimeList accounts (settings.js alToken / malToken / profiles / sync,
// stored in localStorage by the Svelte app; in the Keychain here). Thread-safe so that API clients can
// read the current token from any thread.

/// One logged-in account (current or "other profile").
struct AccountProfile: Codable, Hashable, Identifiable {
  var id: String { "\(viewer.service.rawValue)-\(viewer.id)" }
  var viewer: Viewer
  var token: String
  var refreshToken: String?
  /// MyAnimeList: when the token must be refreshed (refresh_in).
  var refreshAt: Date?
  /// The session expired (AniList token refused or past its expiry, MyAnimeList refresh failed):
  /// the user must log in again (Services/SessionExpiry.swift).
  var reauth: Bool
  /// AniList custom anime lists (Viewer.mediaListOptions).
  var customLists: [String]
  /// AniList: expiry of the token (its JWT `exp`, settings.js expires_in). Missing in older stored profiles.
  var expiresAt: Date?

  var isAniList: Bool { viewer.service == .anilist }

  init(viewer: Viewer, token: String, refreshToken: String? = nil, refreshAt: Date? = nil, reauth: Bool = false, customLists: [String] = [], expiresAt: Date? = nil) {
    self.viewer = viewer
    self.token = token
    self.refreshToken = refreshToken
    self.refreshAt = refreshAt
    self.reauth = reauth
    self.customLists = customLists
    self.expiresAt = expiresAt
  }

  enum CodingKeys: String, CodingKey {
    case viewer, token, refreshToken, refreshAt, reauth, customLists, expiresAt
  }
}

extension AccountProfile {
  /// Tolerant decoding of the stored accounts: only the viewer and the token are required, so a field added later
  /// never logs everyone out.
  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      viewer: try container.decode(Viewer.self, forKey: .viewer),
      token: try container.decode(String.self, forKey: .token),
      refreshToken: container.svcValue(String.self, .refreshToken),
      refreshAt: container.svcValue(Date.self, .refreshAt),
      reauth: container.svcLossyBool(.reauth) ?? false,
      customLists: container.svcArray(String.self, .customLists),
      expiresAt: container.svcValue(Date.self, .expiresAt)
    )
  }
}

extension AccountStore.Snapshot {
  /// Tolerant decoding: an unreadable profile is dropped, not every account.
  init(from decoder: Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: CodingKeys.self)
    current = container.svcValue(AccountProfile.self, .current)
    others = container.svcArray(AccountProfile.self, .others)
    sync = container.svcArray(Int.self, .sync)
  }
}

/// Minimal Keychain wrapper (generic passwords of the app). An install signed again with another certificate loses its
/// Keychain items but keeps its files: each value also has a copy in a protected file, left out of the backups.
enum TsumiKeychain {
  private static let service = "org.tsumi.app.accounts"

  private static func copyURL(_ account: String) -> URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("TsumiAccounts", isDirectory: true)
      .appendingPathComponent(account + ".dat")
  }

  private static func hasCopy(_ account: String) -> Bool {
    copyURL(account).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
  }

  @discardableResult
  private static func saveCopy(_ data: Data, for account: String) -> Bool {
    guard var url = copyURL(account) else { return false }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
      return true
    } catch {
      AppLog.failure(.accounts, "Saving the copy of \(account)", error, level: .warning)
      return false
    }
  }

  static func data(for account: String) -> Data? {
    if let data = keychainData(for: account) {
      if !hasCopy(account) { saveCopy(data, for: account) }
      return data
    }
    guard let url = copyURL(account), let data = try? Data(contentsOf: url) else { return nil }
    AppLog.warning(.accounts, "\(account) is missing in the Keychain, taken from its copy")
    saveKeychain(data, for: account)
    return data
  }

  private static func keychainData(for account: String) -> Data? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    guard status == errSecSuccess else {
      // -25308: device locked since its restart.
      if status != errSecItemNotFound { AppLog.warning(.accounts, "Keychain: \(account) could not be read (code \(status))") }
      return nil
    }
    return result as? Data
  }

  /// False when the value could be saved nowhere.
  @discardableResult
  static func set(_ data: Data, for account: String) -> Bool {
    let copied = saveCopy(data, for: account)
    if saveKeychain(data, for: account) { return true }
    // An older value left in the Keychain would be read before the copy.
    if copied { removeKeychain(account) }
    return copied
  }

  @discardableResult
  private static func saveKeychain(_ data: Data, for account: String) -> Bool {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]
    let attributes: [String: Any] = [
      kSecValueData as String: data,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
    ]
    let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    if status == errSecSuccess { return true }
    if status == errSecItemNotFound {
      var insert = query
      for (key, value) in attributes { insert[key] = value }
      let added = SecItemAdd(insert as CFDictionary, nil)
      if added != errSecSuccess { AppLog.error(.accounts, "Keychain: \(account) could not be added (code \(added))") }
      return added == errSecSuccess
    }
    AppLog.error(.accounts, "Keychain: \(account) could not be saved (code \(status))")
    return false
  }

  static func remove(_ account: String) {
    if hasCopy(account), let url = copyURL(account) {
      do {
        try FileManager.default.removeItem(at: url)
      } catch {
        AppLog.failure(.accounts, "Removing the copy of \(account)", error)
      }
    }
    removeKeychain(account)
  }

  private static func removeKeychain(_ account: String) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]
    SecItemDelete(query as CFDictionary)
  }
}

final class AccountStore: @unchecked Sendable {
  static let shared = AccountStore()
  /// Posted on the main queue whenever an account changes (login, refresh, switch, logout).
  static let didChange = Notification.Name("tsumi.services.accountsChanged")

  struct Snapshot: Codable, Hashable {
    var current: AccountProfile?
    var others: [AccountProfile] = []
    /// Viewer ids of the other profiles whose lists are kept in sync (settings.js `sync`).
    var sync: [Int] = []

    enum CodingKeys: String, CodingKey {
      case current, others, sync
    }
  }

  private static let keychainAccount = "accounts.v1"
  private let state: ServiceLocked<Snapshot>

  private init() {
    var initial = Snapshot()
    if let data = TsumiKeychain.data(for: Self.keychainAccount) {
      do {
        initial = try JSONDecoder().decode(Snapshot.self, from: data)
      } catch {
        AppLog.failure(.accounts, "The saved accounts are unreadable", error)
      }
    }
    let current = initial.current.map { "signed in to \($0.viewer.service.rawValue)\($0.reauth ? " (session expired)" : "")" } ?? "not signed in"
    AppLog.info(.accounts, "Accounts: \(current), \(initial.others.count) other profile(s)")
    state = ServiceLocked(initial)
  }

  var snapshot: Snapshot { state.get() }
  var current: AccountProfile? { state.get().current }
  var others: [AccountProfile] { state.get().others }
  var syncIds: [Int] { state.get().sync }

  var isAuthorized: Bool { current != nil }
  var isAniList: Bool { current?.viewer.service == .anilist }
  var isMAL: Bool { current?.viewer.service == .myanimelist }

  /// AniList token of the current profile (Authorization header of anilist.js).
  var anilistToken: String? {
    guard let current, current.viewer.service == .anilist else { return nil }
    return current.token
  }

  func mutate(_ body: (inout Snapshot) -> Void) {
    let snapshot: Snapshot = state.update { value in
      body(&value)
      return value
    }
    persist(snapshot)
  }

  /// Updates a profile after a token refresh (current or other).
  func replaceProfile(oldToken: String, with profile: AccountProfile) {
    mutate { value in
      if value.current?.token == oldToken {
        value.current = profile
      } else {
        value.others = value.others.map { $0.token == oldToken ? profile : $0 }
      }
    }
  }

  /// Marks a profile (AniList or MyAnimeList) as needing a new login.
  func markReauth(token: String) {
    AppLog.warning(.accounts, "A session expired, a new login is needed")
    mutate { value in
      if value.current?.token == token {
        value.current?.reauth = true
      } else {
        value.others = value.others.map { profile in
          var copy = profile
          if copy.token == token { copy.reauth = true }
          return copy
        }
      }
    }
  }

  private func persist(_ snapshot: Snapshot) {
    do {
      TsumiKeychain.set(try JSONEncoder().encode(snapshot), for: Self.keychainAccount)
    } catch {
      AppLog.failure(.accounts, "Saving the accounts", error)
    }
    DispatchQueue.main.async {
      NotificationCenter.default.post(name: AccountStore.didChange, object: nil)
    }
  }
}
