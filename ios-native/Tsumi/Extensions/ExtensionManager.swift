import CryptoKit
import Foundation
import Observation
import Security

/// Changed code of an installed module waiting for the user's approval (a module served over plain http changed:
/// anyone on the network path could have changed it). The approved code keeps running meanwhile.
struct ExtensionPendingUpdate {
  var result: ExtensionLoadResult
  var fromVersion: String?
  var toVersion: String?

  /// "1.2 → 1.3", or "new code" when the version did not change.
  var summary: String {
    if let toVersion, toVersion != fromVersion {
      return "\(fromVersion ?? "?") → \(toVersion)"
    }
    return "new code"
  }
}

/// Extension loaded by "Add" and shown before it is installed (previewExtension of extension.js): what it is, the
/// hosts it says it uses, the installed entry it would update in place, and whether its script comes over plain http.
struct ExtensionInstallPreview: Identifiable {
  let id = UUID()
  /// Address typed by the user (kept as typed, like the desktop app; never shown: it can carry a private token).
  var manifestURL: String
  var result: ExtensionLoadResult
  /// Installed entry it updates in place (same address, or for a Sora module the same name).
  var existingKey: String?
  var installedVersion: String?
  /// Stremio: the addon server; Nuvio: the repository host; Sora / Seanime: the hosts of the manifest and the
  /// addresses written in the code.
  var domains: [String]
  /// The module script (or the Seanime code) is downloaded over plain http from a public host.
  var insecureScript: Bool

  var name: String { result.manifest.sourceName.isEmpty ? "Extension" : result.manifest.sourceName }
  var kind: ExtensionKind { result.kind }
  var isStremio: Bool { result.kind == .stremio }
}

/// Installed extensions and their loaded runtimes. Port of `ExtensionManager` / `manager`
/// (common/modules/extension.js): the installed list is persisted (UserDefaults, JSON, with the manifest URLs in the
/// Keychain since they can carry private tokens), every installed extension is (re)loaded at launch
/// (syncFromSettings), and the default / starred extension keys live in
/// `AppSettings.shared.values.defaultExtension / starredExtension`.
///
/// A load brings the installed entry up to date (new version: its manifest is updated in place, the key stays, so
/// the default / starred extension, downloads and resume points keep pointing at it). Changed code is applied at once
/// when it came over https (Settings shows "Updated"), and waits for "Update" in Settings when it came over http.
/// Failed loads run from the offline copy and are retried when the device gets back online.
@MainActor
@Observable
final class ExtensionManager {
  static let shared = ExtensionManager()
  private static let storageKey = "tsumi.extensions.v1"

  /// settings.extensions, in insertion order.
  private(set) var installed: [InstalledExtension] = []
  /// Loaded runtimes by key (`extensions` Map).
  private(set) var loaded: [String: LoadedExtension] = [:]
  /// Keys being loaded (`loading` Map).
  private(set) var loadingKeys: Set<String> = []
  /// Last load error per key (the extension may still run from its offline copy).
  private(set) var loadErrors: [String: String] = [:]
  /// Keys running from their offline copy because their last load failed.
  private(set) var offlineKeys: Set<String> = []
  /// Changed code waiting for the user's approval, by key.
  private(set) var pendingUpdates: [String: ExtensionPendingUpdate] = [:]
  /// What the last load of a key changed ("Updated to 1.3"), shown in the settings until the next launch.
  private(set) var updateNotes: [String: String] = [:]

  @ObservationIgnored private var loadTasks: [String: Task<Void, Never>] = [:]
  /// Keys running from their offline copy while their load goes on (a play request or a search stopped waiting for
  /// it): the load replaces it when it ends.
  @ObservationIgnored private var interimKeys: Set<String> = []
  /// Token of the load currently in charge of each key. A load that was cancelled or replaced (refresh,
  /// removal, import) finishes with a stale token and leaves the newer load's state alone.
  @ObservationIgnored private var loadTokens: [String: UUID] = [:]
  @ObservationIgnored private var wasOnline = true

  private init() {
    let stored = Self.readStored()
    installed = stored.list
    AppLog.info(.extensions, "\(stored.list.count) extensions installed, \(stored.list.filter(\.enabled).count) enabled")
    if stored.needsMigration {
      // Manifest URLs saved in UserDefaults by older versions: moved to the Keychain.
      persist()
    }
    ExtensionPayloadStore.scrubSecrets(installed)
    reload()
    observeNetwork()
    #if DEBUG
    let failures = ExtensionNetworkPolicy.parityFailures()
    if !failures.isEmpty {
      print("[Extensions] Local address rules differ from the desktop app: \(failures.joined(separator: "; "))")
    }
    #endif
  }

  // MARK: Settings keys

  var defaultKey: String? { AppSettings.shared.values.defaultExtension }
  var starredKey: String? { AppSettings.shared.values.starredExtension }

  func installedExtension(_ key: String) -> InstalledExtension? {
    installed.first { $0.key == key }
  }

  func loadedExtension(_ key: String) -> LoadedExtension? { loaded[key] }

  func isEnabled(_ key: String) -> Bool { installedExtension(key)?.enabled ?? false }

  /// Keys of the enabled extensions (loaded or not).
  var enabledKeys: Set<String> { Set(installed.filter(\.enabled).map(\.key)) }

  // MARK: Loading

  /// syncFromSettings: load every installed extension that is not loaded or loading yet.
  func reload() {
    for config in installed where loaded[config.key] == nil && loadTasks[config.key] == nil {
      startLoading(config)
    }
  }

  /// Reloads every extension from its URL (e.g. pull-to-refresh in the settings).
  func refreshAll() {
    cancelAllLoads()
    loaded.removeAll()
    offlineKeys.removeAll()
    interimKeys.removeAll()
    reload()
  }

  /// Loads again the extensions whose last load failed (back online).
  func retryFailed() {
    for config in installed where loadErrors[config.key] != nil && loadTasks[config.key] == nil {
      startLoading(config)
    }
  }

  /// Loads one extension again ("Retry" in the settings).
  func retry(_ key: String) {
    guard let config = installedExtension(key) else { return }
    cancelLoad(key)
    startLoading(config)
  }

  /// Waits for the loads in progress of `keys` (every extension when nil), so a play request or a search right after
  /// launch or a refresh sees them; loads of those keys started while waiting are awaited too. The wait stops after
  /// `timeout` seconds (nil: no limit; 8 s by default): the keys still loading then run from their offline copy
  /// meanwhile, and their load goes on and replaces it when it ends. So one unreachable or slow host (an addon on a
  /// LAN address while on cellular) no longer holds every Play and search back. Returns at once when the calling task
  /// is cancelled.
  func awaitPendingLoads(_ keys: Set<String>? = nil, timeout: TimeInterval? = 8) async {
    let deadline = timeout.map { Date().addingTimeInterval($0) }
    while true {
      let pending = loadingKeys.filter { keys?.contains($0) ?? true }
      if pending.isEmpty || Task.isCancelled { return }
      if let deadline, Date() >= deadline {
        useOfflineCopies(pending)
        return
      }
      // Polled: a load task cannot be awaited with a time limit (awaiting its value ignores cancellation).
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  /// Runs the keys still loading and not loaded yet from their offline copy (when there is one).
  private func useOfflineCopies(_ keys: Set<String>) {
    for key in keys where loaded[key] == nil {
      guard let config = installedExtension(key), let offline = ExtensionPayloadStore.load(key: key, config: config) else { continue }
      loaded[key] = offline
      interimKeys.insert(key)
      AppLog.warning(.extensions, "\(key) is slow to load: its saved copy is used for now")
    }
  }

  /// Retries the failed loads when the network comes back (an offline launch keeps the offline copies until then).
  private func observeNetwork() {
    let online = withObservationTracking {
      ServiceNetworkMonitor.shared.isOnline
    } onChange: {
      Task { @MainActor in
        ExtensionManager.shared.observeNetwork()
      }
    }
    if online && !wasOnline {
      retryFailed()
    }
    wasOnline = online
  }

  private func startLoading(_ config: InstalledExtension) {
    let key = config.key
    var url = config.url
    if url.isEmpty, let stored = ExtensionSecretStore.loadURLs()?[key], !stored.isEmpty,
       let index = installed.firstIndex(where: { $0.key == key }) {
      // The Keychain could not be read at launch (device locked since it started): read it again now.
      installed[index].url = stored
      url = stored
    }
    let token = UUID()
    loadTokens[key] = token
    AppLog.debug(.extensions, "Loading \(key) (\(config.enabled ? "on" : "off"))\(url.isEmpty ? ", without address: the Keychain could not be read" : "")")
    loadingKeys.insert(key)
    loadTasks[key] = Task { [weak self] in
      do {
        let result = try await ExtensionLoader.load(manifestURL: url)
        // The accepted code of a module, read off the main thread (a script can weigh MBs).
        var accepted: String?
        if case .sora = result.backend {
          accepted = await ExtensionPayloadStore.storedScriptInBackground(key: key)
        }
        self?.finishLoading(key: key, token: token, result: result, acceptedScript: accepted)
      } catch {
        self?.failLoading(key: key, token: token, error: error)
      }
    }
  }

  /// Stops the load of one key; its task can no longer touch the state (its token is dropped).
  private func cancelLoad(_ key: String) {
    loadTasks[key]?.cancel()
    loadTasks[key] = nil
    loadTokens[key] = nil
    loadingKeys.remove(key)
  }

  private func cancelAllLoads() {
    for task in loadTasks.values { task.cancel() }
    loadTasks.removeAll()
    loadTokens.removeAll()
    loadingKeys.removeAll()
  }

  /// `acceptedScript`: the stored code of a Sora module before this load (nil for addons or when none is stored).
  private func finishLoading(key: String, token: UUID, result: ExtensionLoadResult, acceptedScript: String?) {
    // A newer load (refresh) or a removal took over: this result is stale.
    guard loadTokens[key] == token else { return }
    loadTokens[key] = nil
    loadTasks[key] = nil
    loadingKeys.remove(key)
    interimKeys.remove(key)
    guard let config = installedExtension(key) else { return }
    loadErrors[key] = nil
    offlineKeys.remove(key)
    if case .sora(let script) = result.backend, !result.isSecure, let acceptedScript, acceptedScript != script {
      // Plain http and the code changed: the approved code keeps running until "Update" in the settings.
      pendingUpdates[key] = ExtensionPendingUpdate(result: result, fromVersion: config.manifest.version, toVersion: result.manifest.version)
      AppLog.info(.extensions, "\(key): new code waits for your approval (http address)")
      if loaded[key] == nil {
        loaded[key] = ExtensionPayloadStore.load(key: key, config: config)
      }
      return
    }
    apply(result, key: key, announce: true, previousScript: acceptedScript)
    AppLog.info(.extensions, "\(key) loaded, version \(result.manifest.version ?? "unknown")")
  }

  private func failLoading(key: String, token: UUID, error: Error) {
    // A cancelled load fails with a wrapped URLError rather than CancellationError: the token tells
    // it apart, so it cannot clear the state of the load that replaced it.
    guard loadTokens[key] == token else { return }
    loadTokens[key] = nil
    loadTasks[key] = nil
    loadingKeys.remove(key)
    let runsOfflineCopy = interimKeys.remove(key) != nil
    guard let config = installedExtension(key) else { return }
    if error is CancellationError { return }
    loadErrors[key] = error.localizedDescription
    AppLog.failure(.extensions, "Failed to sync extension \(key)", error)
    if loaded[key] == nil, let offline = ExtensionPayloadStore.load(key: key, config: config) {
      loaded[key] = offline
      offlineKeys.insert(key)
      AppLog.info(.extensions, "\(key) runs from its saved copy")
    } else if runsOfflineCopy {
      offlineKeys.insert(key)
    }
  }

  /// Runs `result` for `key`: brings the installed entry's manifest up to date (same key), stores the offline copy
  /// and, when `announce`, notes what changed for the settings (`previousScript`: the stored code before it).
  private func apply(_ result: ExtensionLoadResult, key: String, announce: Bool, previousScript: String?) {
    interimKeys.remove(key)
    loaded[key] = LoadedExtension(key: key, manifest: result.manifest, backend: result.backend, allowsLocalNetwork: result.allowsLocalNetwork, isSecure: result.isSecure)
    pendingUpdates[key] = nil
    if let index = installed.firstIndex(where: { $0.key == key }) {
      let previous = installed[index].manifest
      if previous != result.manifest {
        installed[index].manifest = result.manifest
        persist()
      }
      if announce {
        if let version = result.manifest.version, previous.version != version {
          updateNotes[key] = "Updated to \(version)"
        } else if case .sora(let script) = result.backend, let previousScript, previousScript != script {
          updateNotes[key] = "Code updated"
        }
      }
    }
    ExtensionPayloadStore.save(result, key: key)
  }

  // MARK: Manager API

  /// previewExtension(manifestUrl): loads an extension without installing it, for the install dialog (what it is,
  /// the hosts it says it uses, the installed entry it would update in place, plain http script).
  func previewExtension(_ manifestURL: String) async throws -> ExtensionInstallPreview {
    let result = try await ExtensionLoader.load(manifestURL: manifestURL)
    // A Nuvio repository given without its manifest.json is kept with it (loaded.url of the desktop app).
    let manifestURL = result.resolvedManifestURL ?? manifestURL
    let existing = installedExtension(installKey(for: result, url: manifestURL))
    let insecureScript: Bool
    if let scriptURL = result.scriptURL {
      insecureScript = scriptURL.scheme?.lowercased() == "http" && !ExtensionNetworkPolicy.isLocal(scriptURL)
    } else {
      insecureScript = false
    }
    return ExtensionInstallPreview(
      manifestURL: manifestURL,
      result: result,
      existingKey: existing?.key,
      installedVersion: existing.flatMap { ExtensionJSON.nonEmpty($0.manifest.version) },
      domains: ExtensionDomains.list(result, manifestURL: manifestURL),
      insecureScript: insecureScript
    )
  }

  /// addExtension(manifestUrl): previewExtension + installExtension at once (settings import).
  @discardableResult
  func addExtension(_ manifestURL: String) async throws -> String {
    let preview = try await previewExtension(manifestURL)
    return installExtension(preview)
  }

  /// installExtension(preview): stores a previewed extension, enabled. A manifest that is already installed (same
  /// address, or for a Sora module the same name) updates that entry in place (same key) instead of adding a
  /// duplicate; the preview said so ("Update").
  @discardableResult
  func installExtension(_ preview: ExtensionInstallPreview) -> String {
    let result = preview.result
    let manifestURL = preview.manifestURL
    // Computed again: the installed list may have changed while the preview was shown.
    let key = installKey(for: result, url: manifestURL)
    AppLog.info(.extensions, "Installing \(key), version \(result.manifest.version ?? "unknown")")
    // A launch / refresh load of the same key must not overwrite this fresher copy.
    cancelLoad(key)
    loaded[key] = LoadedExtension(key: key, manifest: result.manifest, backend: result.backend, allowsLocalNetwork: result.allowsLocalNetwork, isSecure: result.isSecure)
    loadErrors[key] = nil
    offlineKeys.remove(key)
    interimKeys.remove(key)
    pendingUpdates[key] = nil
    updateNotes[key] = nil
    var config = InstalledExtension(key: key, url: manifestURL, enabled: true, kind: result.kind, manifest: result.manifest)
    if let index = installed.firstIndex(where: { $0.key == key }) {
      // An update in place keeps the user's choices: "Link results to AniList / TMDB" of a Sora module, the providers
      // turned off in a Nuvio repository.
      config.linkResults = installed[index].linkResults
      config.disabledScrapers = installed[index].disabledScrapers
      installed[index] = config
    } else {
      installed.append(config)
    }
    persist()
    ExtensionPayloadStore.save(result, key: key)
    return key
  }

  /// Accepts the pending update of `key` ("Update" in the settings).
  func applyUpdate(_ key: String) {
    guard let pending = pendingUpdates[key], installedExtension(key) != nil else { return }
    AppLog.info(.extensions, "Update of \(key) approved")
    apply(pending.result, key: key, announce: true, previousScript: ExtensionPayloadStore.storedScript(key: key))
  }

  /// Key of a manifest being added: the installed entry it updates (same address, or for a Sora module the same
  /// name), else `name-version` like the desktop app. When another entry already has that key (two configurations
  /// of one Stremio addon share their name and version), a short hash of the addon address is appended, so the new
  /// one does not replace the other. Existing keys never change.
  private func installKey(for result: ExtensionLoadResult, url: String) -> String {
    let address = Self.comparableURL(url)
    if let same = installed.first(where: { Self.comparableURL($0.url) == address }) {
      return same.key
    }
    if result.kind == .sora,
       let same = installed.first(where: { $0.kind == .sora && $0.manifest.sourceName == result.manifest.sourceName }) {
      return same.key
    }
    // An entry whose address was lost: adding the extension again repairs it.
    let lost = installed.filter { $0.url.isEmpty && $0.kind == result.kind && $0.manifest.sourceName == result.manifest.sourceName }
    if lost.count == 1 { return lost[0].key }
    let base = result.key
    guard installed.contains(where: { $0.key == base }) else { return base }
    let hashed = base + "#" + Self.shortHash(StremioAddon.baseURL(forManifest: url))
    var candidate = hashed
    var counter = 2
    while installed.contains(where: { $0.key == candidate }) {
      candidate = "\(hashed)-\(counter)"
      counter += 1
    }
    return candidate
  }

  private static func comparableURL(_ url: String) -> String {
    let normalized = StremioAddon.normalizeManifestURL(url)
    return URL.lenient(normalized)?.absoluteString ?? normalized
  }

  /// First 4 bytes of SHA-256, hex (an address is never shown, even hashed in full).
  private static func shortHash(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
  }

  /// removeExtension(key)
  func removeExtension(_ key: String) {
    AppLog.info(.extensions, "Removing \(key)")
    cancelLoad(key)
    forgetState(key)
    installed.removeAll { $0.key == key }
    persist()
    ExtensionPayloadStore.remove(key: key)
  }

  private func forgetState(_ key: String) {
    loaded[key] = nil
    interimKeys.remove(key)
    loadErrors[key] = nil
    offlineKeys.remove(key)
    pendingUpdates[key] = nil
    updateNotes[key] = nil
  }

  /// Replaces the whole installed list (settings Import), persists it and loads what is missing, like
  /// `settings.set(imported)` → syncFromSettings. Duplicate keys keep the first position and the last
  /// value. Runtimes of keys that stay with the same URL are kept; removed keys are unloaded and their
  /// offline copy deleted. The default / starred keys are left to the caller (they are settings values).
  func replaceInstalled(_ configs: [InstalledExtension]) {
    AppLog.info(.extensions, "Extensions replaced by an imported list of \(configs.count)")
    var list: [InstalledExtension] = []
    var positions: [String: Int] = [:]
    for config in configs {
      if let position = positions[config.key] {
        list[position] = config
      } else {
        positions[config.key] = list.count
        list.append(config)
      }
    }

    let previous = installed
    for old in previous {
      if let position = positions[old.key] {
        // Same key from another URL: load it again from the new one.
        if list[position].url != old.url {
          cancelLoad(old.key)
          forgetState(old.key)
        }
      } else {
        cancelLoad(old.key)
        forgetState(old.key)
        ExtensionPayloadStore.remove(key: old.key)
      }
    }
    // Runtimes added outside the list (none expected) are dropped too.
    for key in Array(loaded.keys) where positions[key] == nil {
      loaded[key] = nil
      interimKeys.remove(key)
    }

    installed = list
    persist()
    reload()
  }

  /// Removes every extension (settings Reset): unloads them, deletes their offline copies, clears the
  /// default and starred extension, persists the empty list.
  func removeAll() {
    AppLog.info(.extensions, "Removing every extension")
    let keys = Set(installed.map(\.key)).union(loaded.keys)
    cancelAllLoads()
    loaded.removeAll()
    interimKeys.removeAll()
    loadErrors.removeAll()
    offlineKeys.removeAll()
    pendingUpdates.removeAll()
    updateNotes.removeAll()
    installed.removeAll()
    persist()
    for key in keys { ExtensionPayloadStore.remove(key: key) }
    unsetDefault()
    unsetStar()
  }

  /// toggleExtension(key, enabled)
  func toggleExtension(_ key: String, enabled: Bool) {
    guard let index = installed.firstIndex(where: { $0.key == key }) else { return }
    installed[index].enabled = enabled
    AppLog.info(.extensions, "\(key) turned \(enabled ? "on" : "off")")
    persist()
  }

  /// "Link results to AniList / TMDB" of a Sora module (Settings > Extensions).
  func setLinkResults(_ key: String, _ value: Bool) {
    guard let index = installed.firstIndex(where: { $0.key == key }), installed[index].linkResults != value else { return }
    installed[index].linkResults = value
    AppLog.info(.extensions, "\(key): results \(value ? "linked" : "not linked") to AniList / TMDB")
    persist()
  }

  /// Results of the module are matched to an AniList / TMDB title when opened (true when the key is unknown).
  func linksResults(_ key: String) -> Bool { installedExtension(key)?.linkResults ?? true }

  /// setScraperEnabled(key, scraperId, enabled): a provider of a Nuvio repository turned on or off for playback.
  func setScraperEnabled(_ key: String, scraperId: String, enabled: Bool) {
    setScrapersEnabled(key, scraperIds: [scraperId], enabled: enabled)
  }

  /// setScrapersEnabled(key, scraperIds, enabled): several providers turned on or off at once (the ones the settings
  /// list shows).
  func setScrapersEnabled(_ key: String, scraperIds: [String], enabled: Bool) {
    guard let config = installedExtension(key) else { return }
    let ids = Set(scraperIds)
    var disabled = config.disabledScrapers.filter { !ids.contains($0) }
    if !enabled { disabled.append(contentsOf: scraperIds) }
    setDisabledScrapers(key, disabled)
  }

  /// Providers of a Nuvio repository turned off (settings import).
  func setDisabledScrapers(_ key: String, _ scrapers: [String]) {
    var unique: [String] = []
    for id in scrapers where !id.isEmpty && !unique.contains(id) { unique.append(id) }
    guard let index = installed.firstIndex(where: { $0.key == key }), installed[index].disabledScrapers != unique else { return }
    installed[index].disabledScrapers = unique
    AppLog.info(.extensions, "\(key): \(unique.count) provider(s) turned off")
    persist()
  }

  func setDefault(_ key: String) { AppSettings.shared.values.defaultExtension = key }
  func unsetDefault() { AppSettings.shared.values.defaultExtension = nil }
  func setStar(_ key: String) { AppSettings.shared.values.starredExtension = key }
  func unsetStar() { AppSettings.shared.values.starredExtension = nil }

  /// getEnabled(): loaded extensions whose config is enabled (installed order).
  func enabledExtensions() -> [LoadedExtension] {
    installed.filter(\.enabled).compactMap { loaded[$0.key] }
  }

  /// Enabled extensions, starred one first (ExtensionResults.svelte sort).
  func enabledExtensionsStarredFirst() -> [LoadedExtension] {
    let starred = starredKey
    let enabled = enabledExtensions()
    return enabled.filter { $0.key == starred } + enabled.filter { $0.key != starred }
  }

  /// Enabled extensions other than the default one, in the order they are tried when it fails: the user's, then the
  /// starred one, then the list's.
  var backups: [InstalledExtension] {
    let order = AppSettings.shared.values.extensionOrder
    let others = installed.filter { $0.enabled && $0.key != defaultKey }
    func rank(_ ext: InstalledExtension) -> Int { order.firstIndex(of: ext.key) ?? (ext.key == starredKey ? order.count : order.count + 1) }
    return others.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
  }

  func moveBackup(_ key: String, by step: Int) {
    var keys = backups.map(\.key)
    guard let index = keys.firstIndex(of: key), keys.indices.contains(index + step) else { return }
    keys.swapAt(index, index + step)
    AppSettings.shared.values.extensionOrder = keys
    AppLog.info(.extensions, "Backup order: \(keys.joined(separator: ", "))")
  }

  /// Loaded extensions: the default one, then its backups.
  func extensionsInOrder() -> [LoadedExtension] {
    ([defaultKey].compactMap { $0 }.filter { isEnabled($0) } + backups.map(\.key)).compactMap { loaded[$0] }
  }

  /// callDefault(functionName, ...args)
  func callDefault(_ functionName: String, _ arguments: [Any]) async throws -> Any? {
    guard let key = defaultKey else { throw ExtensionFailure("No default extension set") }
    guard let ext = loaded[key] else { throw ExtensionFailure("Extension \(key) not loaded") }
    return try await ExtensionCalls.call(ext, functionName, arguments)
  }

  /// callAll(functionName, ...args): sequential, failures skipped.
  func callAll(_ functionName: String, _ arguments: [Any]) async -> [(extensionKey: String, result: Any?)] {
    var results: [(extensionKey: String, result: Any?)] = []
    for ext in enabledExtensions() {
      do {
        let result = try await ExtensionCalls.call(ext, functionName, arguments)
        results.append((ext.key, result))
      } catch {
        AppLog.failure(.extensions, "Error calling \(functionName) on \(ext.key)", error)
      }
    }
    return results
  }

  // MARK: Persistence

  /// The list goes to UserDefaults without its manifest URLs, which go to the Keychain. When the Keychain cannot be
  /// written, the URLs stay in the list rather than being lost.
  private func persist() {
    var urls: [String: String] = [:]
    var missing = false
    for config in installed {
      if config.url.isEmpty {
        missing = true
      } else {
        urls[config.key] = config.url
      }
    }
    var secured = false
    if missing {
      // URLs not read at launch (Keychain locked then): keep the stored ones, and never overwrite them blindly.
      if let stored = ExtensionSecretStore.loadURLs() {
        for config in installed where config.url.isEmpty {
          if let url = stored[config.key] { urls[config.key] = url }
        }
        secured = ExtensionSecretStore.saveURLs(urls)
      }
    } else {
      secured = ExtensionSecretStore.saveURLs(urls)
    }
    let stored: [InstalledExtension]
    if secured {
      stored = installed.map { config in
        var copy = config
        copy.url = ""
        return copy
      }
    } else {
      stored = installed
    }
    do {
      UserDefaults.standard.set(try JSONEncoder().encode(stored), forKey: Self.storageKey)
    } catch {
      AppLog.failure(.extensions, "Saving the list of extensions", error)
    }
  }

  /// The stored list with the URLs of the Keychain; `needsMigration` when URLs were found in UserDefaults.
  private static func readStored() -> (list: [InstalledExtension], needsMigration: Bool) {
    guard let data = UserDefaults.standard.data(forKey: storageKey),
          var list = try? JSONDecoder().decode([InstalledExtension].self, from: data) else { return ([], false) }
    let urls = ExtensionSecretStore.loadURLs() ?? [:]
    var needsMigration = false
    for index in list.indices {
      if list[index].url.isEmpty {
        list[index].url = urls[list[index].key] ?? ""
      } else {
        needsMigration = true
      }
    }
    return (list, needsMigration)
  }
}

/// Manifest URLs of the installed extensions (a configured Stremio addon keeps its private token in the URL), as one
/// Keychain item: `{ key: url }`. An install signed again with another certificate loses its Keychain items but keeps
/// its files: a copy in a protected file, left out of the backups, gives the addresses back then.
enum ExtensionSecretStore {
  private static let service = "org.tsumi.app.extensions"
  private static let account = "manifest-urls"

  private static var copyURL: URL? {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("TsumiExtensionAddresses.json")
  }

  private static func loadCopy() -> [String: String] {
    guard let url = copyURL, FileManager.default.fileExists(atPath: url.path) else { return [:] }
    do {
      return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    } catch {
      AppLog.failure(.extensions, "Reading the copy of the extension addresses", error, level: .warning)
      return [:]
    }
  }

  private static func saveCopy(_ data: Data) {
    guard var url = copyURL else { return }
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
    } catch {
      AppLog.failure(.extensions, "Saving the copy of the extension addresses", error, level: .warning)
    }
  }

  /// nil when the Keychain cannot be read now (locked since the device started, or unreadable); empty when nothing
  /// is stored.
  static func loadURLs() -> [String: String]? {
    let secured = loadKeychain()
    let copy = loadCopy()
    if copy.isEmpty {
      // First launch with the copy: written from the Keychain.
      if let secured, !secured.isEmpty, let data = try? JSONEncoder().encode(secured) { saveCopy(data) }
      return secured
    }
    let lost = copy.filter { secured?[$0.key] == nil }
    if lost.isEmpty { return secured }
    AppLog.warning(.extensions, "\(lost.count) extension address(es) missing in the Keychain, taken from the copy")
    return copy.merging(secured ?? [:]) { _, kept in kept }
  }

  private static func loadKeychain() -> [String: String]? {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var result: AnyObject?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return [:] }
    guard status == errSecSuccess, let data = result as? Data,
          let urls = try? JSONDecoder().decode([String: String].self, from: data) else {
      AppLog.warning(.extensions, "Keychain: the extension addresses could not be read (code \(status))")
      return nil
    }
    return urls
  }

  static func saveURLs(_ urls: [String: String]) -> Bool {
    guard let data = try? JSONEncoder().encode(urls) else { return false }
    saveCopy(data)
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
      insert.merge(attributes) { _, new in new }
      let added = SecItemAdd(insert as CFDictionary, nil)
      if added != errSecSuccess { AppLog.error(.extensions, "Keychain: the extension addresses could not be added (code \(added))") }
      return added == errSecSuccess
    }
    AppLog.error(.extensions, "Keychain: the extension addresses could not be saved (code \(status))")
    return false
  }
}
