import Foundation

/// Result of loading a manifest URL (loadExtension in extension.js).
struct ExtensionLoadResult {
  var manifest: ExtensionManifest
  var backend: LoadedExtension.Backend
  /// Raw Stremio manifest JSON, kept for offline reloads.
  var stremioManifestData: Data?
  /// Installed from this device or the local network: the module may fetch local addresses too.
  var allowsLocalNetwork = false
  /// Manifest and script came over https (a script fetched over plain http could have been changed on the way).
  var isSecure = true
  /// Address the Sora module script (or the Seanime extension code) was downloaded from (nil for Stremio addons).
  var scriptURL: URL?
  /// Address the manifest was found at when it is not the one given (a Nuvio repository given without its
  /// manifest.json): the one to keep.
  var resolvedManifestURL: String?

  var kind: ExtensionKind { backend.kind }

  /// Default settings key (`name-version`, like the desktop app); ExtensionManager may add a suffix.
  var key: String { manifest.storageKey }
}

/// Loads Sora modules (manifest + script), Stremio addons (manifest only), Seanime extensions (manifest + code) and
/// Nuvio repositories (manifest; each provider's code when it is first needed) from a manifest URL. Error messages
/// only name the host: manifest URLs can carry private tokens.
enum ExtensionLoader {
  /// Idle timeout of the https attempt of a script published over http (a host that does not serve https at all
  /// often lets the connection hang): the http address is tried next.
  private static let upgradedScriptTimeout: TimeInterval = 15

  /// loadExtension(manifestUrl)
  static func load(manifestURL: String) async throws -> ExtensionLoadResult {
    let normalized = StremioAddon.normalizeManifestURL(manifestURL)
    if normalized.isEmpty {
      // The Keychain lost the address (app signed again, restored from a backup without it): only adding it again helps
      // (installKey repairs the entry in place).
      throw ExtensionFailure("The address of this extension was lost: tap Add Extension and paste it again. Until then it can't be updated")
    }
    guard let requested = URL.lenient(normalized), let requestedScheme = requested.scheme?.lowercased(),
          requestedScheme == "http" || requestedScheme == "https" else {
      throw ExtensionFailure("Failed to load manifest from \(ExtensionURLMask.host(normalized)): Invalid URL")
    }
    let (json, url) = try await fetchManifest(requested)
    var result = try await load(json: json, url: url)
    if url != requested { result.resolvedManifestURL = url.absoluteString }
    return result
  }

  /// fetchManifest (extension.js): the manifest and the address it came from. A Nuvio repository is often given
  /// without its manifest.json: when the address itself gives no JSON, the one with manifest.json is tried.
  private static func fetchManifest(_ url: URL) async throws -> (json: Any, url: URL) {
    do {
      let data = try await fetch(url)
      guard let parsed = ExtensionJSON.parse(data) else {
        throw ExtensionFailure("The manifest is not valid JSON")
      }
      return (parsed, url)
    } catch {
      if error is CancellationError || Task.isCancelled { throw CancellationError() }
      if let withManifest = NuvioSupport.manifestURL(url.absoluteString).flatMap({ URL.lenient($0) }),
         let data = try? await fetch(withManifest),
         let object = ExtensionJSON.parse(data) as? [String: Any], NuvioSupport.isManifest(object) {
        return (object, withManifest)
      }
      if Task.isCancelled { throw CancellationError() }
      throw ExtensionFailure("Failed to load manifest from \(ExtensionURLMask.host(url)): \(error.localizedDescription)")
    }
  }

  /// loadExtension once the manifest is there: Seanime, Nuvio, Stremio, then Sora (the order of the desktop app).
  private static func load(json: Any, url: URL) async throws -> ExtensionLoadResult {
    let scheme = url.scheme?.lowercased() ?? ""
    let resolved = url.absoluteString
    let manifestIsLocal = ExtensionNetworkPolicy.isLocal(url)

    // Seanime extensions carry their code (or its address) in the manifest; Nuvio repositories list providers.
    if let object = json as? [String: Any], SeanimeSupport.isManifest(object) {
      return try await SeanimeExtension.load(json: object, manifestURL: url, manifestIsSecure: scheme == "https")
    }
    if let object = json as? [String: Any], NuvioSupport.isManifest(object) {
      return try NuvioRepository.load(json: object, manifestURL: url, manifestIsSecure: scheme == "https")
    }

    // Stremio addons have no script: they are queried over HTTP instead.
    if let object = json as? [String: Any], StremioAddon.isStremioManifest(object), let manifest = StremioManifest(json: object) {
      let addon = StremioAddon(base: StremioAddon.baseURL(forManifest: resolved), manifest: manifest)
      // Sorted keys: the same manifest gives the same bytes, so an unchanged offline copy is not written again.
      let raw = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
      return ExtensionLoadResult(
        manifest: ExtensionManifest(stremio: manifest),
        backend: .stremio(addon),
        stremioManifestData: raw,
        allowsLocalNetwork: manifestIsLocal,
        isSecure: scheme == "https"
      )
    }

    guard let object = json as? [String: Any], let manifest = ExtensionManifest(soraJSON: object), let scriptPath = manifest.scriptUrl else {
      throw ExtensionFailure("Invalid manifest: expected a Sora module (sourceName + scriptUrl), a Stremio addon, a Seanime extension or a Nuvio repository")
    }
    guard let scriptURL = URL(string: scriptPath, relativeTo: url)?.absoluteURL ?? URL.lenient(scriptPath) else {
      throw ExtensionFailure("Failed to load script: Invalid URL")
    }
    // Web addresses only: a file: or data: URL would read files of the app or bypass the network rules.
    guard let scriptScheme = scriptURL.scheme?.lowercased(), scriptScheme == "http" || scriptScheme == "https" else {
      throw ExtensionFailure("Failed to load script: its address must start with https:// (or http://)")
    }
    // A plain http script on a public host is tried over https first (scriptUrlCandidates of the desktop app), so a
    // module whose host serves both is downloaded securely and its code updates apply without asking.
    let candidates = scriptCandidates(scriptURL)
    var lastError: Error?
    for (index, candidate) in candidates.enumerated() {
      do {
        let upgraded = index < candidates.count - 1
        let data = try await fetch(candidate, timeout: upgraded ? upgradedScriptTimeout : 30)
        let script = String(decoding: data, as: UTF8.self)
        return ExtensionLoadResult(
          manifest: manifest,
          backend: .sora(script: script),
          stremioManifestData: nil,
          allowsLocalNetwork: manifestIsLocal || ExtensionNetworkPolicy.isLocal(candidate),
          isSecure: scheme == "https" && candidate.scheme?.lowercased() == "https",
          scriptURL: candidate
        )
      } catch {
        if error is CancellationError || Task.isCancelled { throw CancellationError() }
        AppLog.failure(.extensions, "Script \(candidate.absoluteString) (address \(index + 1) of \(candidates.count))", error, level: .warning)
        lastError = error
      }
    }
    let message = lastError?.localizedDescription ?? "Invalid URL"
    throw ExtensionFailure("Failed to load script from \(ExtensionURLMask.host(candidates.last ?? scriptURL)): \(message)")
  }

  /// scriptUrlCandidates (common/modules/sandbox/network.js): https scripts as they are; a plain http script on a
  /// public host over https first, then over http; local hosts as they are.
  static func scriptCandidates(_ scriptURL: URL) -> [URL] {
    guard scriptURL.scheme?.lowercased() == "http", !ExtensionNetworkPolicy.isLocal(scriptURL),
          var components = URLComponents(url: scriptURL, resolvingAgainstBaseURL: false) else {
      return [scriptURL]
    }
    components.scheme = "https"
    // The http default port is not the https one (the browser drops ":80" before switching the scheme).
    if components.port == 80 { components.port = nil }
    guard let secure = components.url else { return [scriptURL] }
    return [secure, scriptURL]
  }

  /// getExtension: GET (20 MB at most), error on non-2xx ("HTTP 404").
  static func fetch(_ url: URL, timeout: TimeInterval = 30) async throws -> Data {
    let (data, response) = try await ExtensionHTTP.data(url, timeout: timeout)
    guard (200..<300).contains(response.statusCode) else {
      throw ExtensionFailure("HTTP \(response.statusCode)")
    }
    return data
  }
}

/// callExtensionFunction for both kinds of extensions, with the typed parsing the Svelte
/// components do on the results (`typeof raw === 'string' ? JSON.parse(raw) : raw`).
enum ExtensionCalls {
  /// Generic call; Stremio addons, Seanime extensions and Nuvio repositories only support searchResults /
  /// extractEpisodes / extractStreamUrl.
  static func call(_ ext: LoadedExtension, _ functionName: String, _ arguments: [Any]) async throws -> Any? {
    switch ext.backend {
    case .stremio(let addon):
      return try await addon.call(functionName, arguments: arguments)
    case .sora(let script):
      return try await SoraRuntime.call(script: script, functionName: functionName, arguments: arguments, allowsLocalNetwork: ext.allowsLocalNetwork)
    case .seanime, .nuvio:
      // callSeanimeFunction / callNuvioFunction, with the JSON-like results of callStremioFunction.
      switch functionName {
      case "searchResults":
        let title = arguments.first as? String ?? ""
        let media = arguments.count > 1 ? arguments[1] as? Media : nil
        return try await searchResults(ext, title: title, media: media).map { ["title": $0.title, "image": $0.image, "href": $0.href] }
      case "extractEpisodes":
        return try await extractEpisodes(ext, href: arguments.first as? String ?? "").map { episode -> [String: Any] in
          var object: [String: Any] = ["number": episode.number, "title": episode.title ?? "", "href": episode.href]
          object["season"] = episode.season.map { $0 as Any } ?? NSNull()
          return object
        }
      case "extractStreamUrl":
        return try await extractStream(ext, href: arguments.first as? String ?? "")
      default:
        let kind = ext.kind == .seanime ? "Seanime extensions" : "Nuvio repositories"
        throw ExtensionFailure("\(kind) do not support \(functionName)")
      }
    }
  }

  /// searchResults(title) — Stremio addons, Seanime extensions and Nuvio repositories also get the media (searchArgs).
  static func searchResults(_ ext: LoadedExtension, title: String, media: Media?) async throws -> [ExtensionSearchItem] {
    let started = Date()
    do {
      let items = try await runSearchResults(ext, title: title, media: media)
      let message = "\(ext.key): \(items.count) results for \"\(title)\" in \(AppLog.elapsed(since: started))"
      if items.isEmpty { AppLog.warning(.extensions, message) } else { AppLog.info(.extensions, message) }
      return items
    } catch {
      AppLog.failure(.extensions, "\(ext.key): search of \"\(title)\" stopped after \(AppLog.elapsed(since: started))", error, level: .warning)
      throw error
    }
  }

  private static func runSearchResults(_ ext: LoadedExtension, title: String, media: Media?) async throws -> [ExtensionSearchItem] {
    switch ext.backend {
    case .stremio(let addon):
      return try await addon.searchResults(title: title, media: media)
    case .seanime(let seanime):
      return try await seanime.searchResults(title: title, media: media, allowsLocalNetwork: ext.allowsLocalNetwork)
    case .nuvio(let repository):
      return await repository.searchResults(title: title, media: media)
    case .sora(let script):
      let raw = try await SoraRuntime.call(script: script, functionName: "searchResults", arguments: [title], allowsLocalNetwork: ext.allowsLocalNetwork)
      return try parseSearchItems(raw)
    }
  }

  /// extractEpisodes(href)
  static func extractEpisodes(_ ext: LoadedExtension, href: String) async throws -> [ExtensionEpisode] {
    let started = Date()
    do {
      let episodes = try await runExtractEpisodes(ext, href: href)
      let message = "\(ext.key): \(episodes.count) episodes listed in \(AppLog.elapsed(since: started))"
      if episodes.isEmpty { AppLog.warning(.extensions, message) } else { AppLog.info(.extensions, message) }
      return episodes
    } catch {
      AppLog.failure(.extensions, "\(ext.key): episode list stopped after \(AppLog.elapsed(since: started))", error, level: .warning)
      throw error
    }
  }

  private static func runExtractEpisodes(_ ext: LoadedExtension, href: String) async throws -> [ExtensionEpisode] {
    switch ext.backend {
    case .stremio(let addon):
      return try await addon.extractEpisodes(href: href)
    case .seanime(let seanime):
      return try await seanime.extractEpisodes(href: href, allowsLocalNetwork: ext.allowsLocalNetwork)
    case .nuvio(let repository):
      return try await repository.extractEpisodes(href: href)
    case .sora(let script):
      let raw = try await SoraRuntime.call(script: script, functionName: "extractEpisodes", arguments: [href], allowsLocalNetwork: ext.allowsLocalNetwork)
      return try parseEpisodes(raw)
    }
  }

  /// extractStreamUrl(href): the raw answer, to be read by ExtensionStreamParser.
  static func extractStream(_ ext: LoadedExtension, href: String) async throws -> Any? {
    let started = Date()
    do {
      let raw = try await runExtractStream(ext, href: href)
      AppLog.info(.extensions, "\(ext.key): link of the episode answered in \(AppLog.elapsed(since: started))")
      return raw
    } catch {
      AppLog.failure(.extensions, "\(ext.key): link of the episode stopped after \(AppLog.elapsed(since: started))", error, level: .warning)
      throw error
    }
  }

  private static func runExtractStream(_ ext: LoadedExtension, href: String) async throws -> Any? {
    switch ext.backend {
    case .stremio(let addon):
      return try await addon.extractStreamUrl(href: href)
    case .seanime(let seanime):
      return try await seanime.extractStream(href: href, allowsLocalNetwork: ext.allowsLocalNetwork)
    case .nuvio(let repository):
      // Providers turned off in the settings are not asked.
      let key = ext.key
      let disabled = await MainActor.run { ExtensionManager.shared.installed.first { $0.key == key }?.disabledScrapers ?? [] }
      return try await repository.extractStream(href: href, disabled: disabled, allowsLocalNetwork: ext.allowsLocalNetwork)
    case .sora(let script):
      return try await SoraRuntime.call(script: script, functionName: "extractStreamUrl", arguments: [href], allowsLocalNetwork: ext.allowsLocalNetwork)
    }
  }

  /// extractDetails(href) — part of the Sora module format; not used by the Svelte UI.
  static func extractDetails(_ ext: LoadedExtension, href: String) async throws -> Any? {
    try await call(ext, "extractDetails", [href])
  }

  static func parseSearchItems(_ raw: Any?) throws -> [ExtensionSearchItem] {
    if raw is String { throw ExtensionFailure("The extension returned invalid search results") }
    guard let list = raw as? [Any] else { return [] }
    return list.compactMap { entry in
      guard let object = entry as? [String: Any] else { return nil }
      return ExtensionSearchItem(
        title: ExtensionJSON.string(object["title"]) ?? "",
        image: ExtensionJSON.string(object["image"]) ?? "",
        href: ExtensionJSON.string(object["href"]) ?? ""
      )
    }
  }

  static func parseEpisodes(_ raw: Any?) throws -> [ExtensionEpisode] {
    if raw is String { throw ExtensionFailure("The extension returned an invalid episode list") }
    guard let list = raw as? [Any] else { return [] }
    return list.compactMap { entry in
      guard let object = entry as? [String: Any] else { return nil }
      return ExtensionEpisode(
        number: ExtensionJSON.number(object["number"]),
        season: ExtensionJSON.isNullish(object["season"]) ? nil : ExtensionJSON.number(object["season"]),
        title: ExtensionJSON.string(object["title"]),
        href: ExtensionJSON.string(object["href"]) ?? "",
        seasonTitle: (object["seasonTitle"] as? String) ?? (object["seasonName"] as? String)
      )
    }
  }
}

/// Last successfully downloaded script / Stremio manifest of each extension, so installed
/// extensions keep working when the app starts offline (the Svelte app relied on the browser cache).
/// The Stremio base URL is not stored here (it carries the addon's private configuration): it is rebuilt from the
/// manifest URL, which lives in the Keychain (ExtensionSecretStore).
struct StoredExtensionPayload: Codable, Equatable {
  var script: String?
  var stremioManifest: Data?
  /// Seanime extensions: their code (TypeScript already stripped) and what getSettings answered.
  var seanime: StoredSeanime?
  /// Nuvio repositories: the providers are in the installed manifest; their code is downloaded when needed.
  var nuvio: Bool?
  /// Written by older versions only; removed by `scrubSecrets`.
  var stremioBase: String?
  var allowsLocalNetwork: Bool?
  var isSecure: Bool?
}

/// Offline copy of a Seanime extension.
struct StoredSeanime: Codable, Equatable {
  var id: String
  var code: String
  var userConfig: Data?
  var episodeServers: [String]
  var supportsDub: Bool
}

/// Payload files. Every read and write runs on one serial queue, in order: writes (scripts can weigh MBs) and the
/// launch-time cleanup no longer run on the main thread, and an unchanged payload is not written again at each launch.
enum ExtensionPayloadStore {
  private static let queue = DispatchQueue(label: "org.tsumi.extensions.payloads", qos: .utility)

  private static var directory: URL {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    return base.appendingPathComponent("TsumiExtensions", isDirectory: true)
  }

  private static func fileURL(_ key: String) -> URL {
    let safe = Data(key.utf8).base64EncodedString()
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "+", with: "-")
    return directory.appendingPathComponent(String(safe.prefix(180)) + ".json")
  }

  /// On `queue` only.
  private static func read(_ key: String) -> StoredExtensionPayload? {
    guard let data = try? Data(contentsOf: fileURL(key)) else { return nil }
    return try? JSONDecoder().decode(StoredExtensionPayload.self, from: data)
  }

  /// On `queue` only.
  private static func write(_ payload: StoredExtensionPayload, key: String) {
    guard let data = try? JSONEncoder().encode(payload) else { return }
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? data.write(to: fileURL(key), options: .atomic)
  }

  /// Stores the offline copy of `result` in the background; nothing is written when the stored copy is the same.
  static func save(_ result: ExtensionLoadResult, key: String) {
    var payload = StoredExtensionPayload()
    switch result.backend {
    case .sora(let script):
      payload.script = script
    case .stremio:
      payload.stremioManifest = result.stremioManifestData
    case .seanime(let seanime):
      payload.seanime = StoredSeanime(
        id: seanime.id,
        code: seanime.code,
        userConfig: seanime.userConfig,
        episodeServers: seanime.episodeServers,
        supportsDub: seanime.supportsDub
      )
    case .nuvio:
      payload.nuvio = true
    }
    payload.allowsLocalNetwork = result.allowsLocalNetwork
    payload.isSecure = result.isSecure
    queue.async {
      if ExtensionPayloadStore.read(key) == payload { return }
      ExtensionPayloadStore.write(payload, key: key)
    }
  }

  /// Script last accepted for a Sora module (nil for addons and unknown keys).
  static func storedScript(key: String) -> String? {
    queue.sync { ExtensionPayloadStore.read(key)?.script }
  }

  /// `storedScript` without blocking the caller's thread.
  static func storedScriptInBackground(key: String) async -> String? {
    await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
      queue.async {
        continuation.resume(returning: ExtensionPayloadStore.read(key)?.script)
      }
    }
  }

  static func load(key: String, config: InstalledExtension) -> LoadedExtension? {
    guard let payload = queue.sync(execute: { ExtensionPayloadStore.read(key) }) else { return nil }
    let manifestURL = URL.lenient(StremioAddon.normalizeManifestURL(config.url))
    let local = payload.allowsLocalNetwork ?? manifestURL.map { ExtensionNetworkPolicy.isLocal($0) } ?? false
    let secure = payload.isSecure ?? (manifestURL?.scheme?.lowercased() == "https")
    if let script = payload.script {
      return LoadedExtension(key: key, manifest: config.manifest, backend: .sora(script: script), allowsLocalNetwork: local, isSecure: secure)
    }
    if let stored = payload.seanime {
      let seanime = SeanimeExtension(
        id: stored.id,
        code: stored.code,
        userConfig: stored.userConfig,
        episodeServers: stored.episodeServers,
        supportsDub: stored.supportsDub
      )
      return LoadedExtension(key: key, manifest: config.manifest, backend: .seanime(seanime), allowsLocalNetwork: local, isSecure: secure)
    }
    if payload.nuvio == true, let scrapers = config.manifest.nuvioScrapers, !config.url.isEmpty {
      let repository = NuvioRepository(manifestURL: StremioAddon.normalizeManifestURL(config.url), scrapers: scrapers)
      return LoadedExtension(key: key, manifest: config.manifest, backend: .nuvio(repository), allowsLocalNetwork: local, isSecure: secure)
    }
    let base = config.url.isEmpty ? payload.stremioBase : StremioAddon.baseURL(forManifest: config.url)
    if let raw = payload.stremioManifest, let base, !base.isEmpty,
       let object = ExtensionJSON.parse(raw) as? [String: Any], let manifest = StremioManifest(json: object) {
      return LoadedExtension(key: key, manifest: config.manifest, backend: .stremio(StremioAddon(base: base, manifest: manifest)), allowsLocalNetwork: local, isSecure: secure)
    }
    return nil
  }

  /// Drops the Stremio base URLs older versions stored next to the manifests (their manifest URL is known), in the
  /// background.
  static func scrubSecrets(_ configs: [InstalledExtension]) {
    let keys = configs.filter { !$0.url.isEmpty }.map(\.key)
    guard !keys.isEmpty else { return }
    queue.async {
      for key in keys {
        guard var payload = ExtensionPayloadStore.read(key), payload.stremioBase != nil else { continue }
        payload.stremioBase = nil
        ExtensionPayloadStore.write(payload, key: key)
      }
    }
  }

  static func remove(key: String) {
    queue.async {
      try? FileManager.default.removeItem(at: ExtensionPayloadStore.fileURL(key))
    }
  }
}
