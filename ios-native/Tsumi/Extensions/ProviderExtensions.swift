import Foundation

// Seanime online streaming providers and Nuvio provider repositories. Port of common/modules/providers (seanime.js,
// nuvio.js, providerutils.js, providerscript.js): the provider code runs in the module runtime (SoraRuntime), after
// the provider runtime shared with the desktop app (common/modules/providers/runtime, bundled in "runtime/" by
// project.yml), and the script text is the same on both platforms.

// MARK: - Runtime

enum ProviderRuntime {
  private static func source(_ name: String) -> String? {
    guard let url = Bundle.main.url(forResource: name, withExtension: "js", subdirectory: "runtime") else { return nil }
    return try? String(contentsOf: url, encoding: .utf8)
  }

  private static let cryptojs = source("cryptojs")
  private static let providers = source("providers")
  private static let sucrase = source("sucrase")
  private static let striptypes = source("striptypes")

  private static func missing() -> ExtensionFailure {
    ExtensionFailure("The extension runtime is missing from this build of the app")
  }

  /// providerScript (providerscript.js): runtime/cryptojs.js, runtime/providers.js, then the provider code in its own
  /// function, run by the entry function (__tsumiSeanimeCall / __tsumiNuvioCall).
  static func providerScript(_ code: String) throws -> String {
    guard let crypto = cryptojs, let shared = providers else { throw missing() }
    return crypto + "\n" + shared + "\n" +
      "function __tsumiProviderCode () {\n" + code + "\n" +
      ";return { Provider: typeof Provider === 'undefined' ? undefined : Provider, getStreams: typeof getStreams === 'undefined' ? undefined : getStreams };\n}\n"
  }

  /// stripTypesScript: sucrase + __tsumiStripTypes (TypeScript -> JavaScript, answers { code }).
  static func stripTypesScript() throws -> String {
    guard let compiler = sucrase, let strip = striptypes else { throw missing() }
    return compiler + "\n" + strip + "\n"
  }

  /// `userConfig.fields` of a Seanime manifest.
  static func userConfigFields(_ userConfig: Any?) -> [[String: Any]] {
    (ExtensionJSON.dict(userConfig)?["fields"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
  }

  /// JavaScript String(value) of a JSON value; nil for null / undefined and objects.
  static func jsString(_ value: Any?) -> String? {
    if ExtensionJSON.isNullish(value) { return nil }
    if let number = value as? NSNumber, ExtensionJSON.isBoolean(number) { return number.boolValue ? "true" : "false" }
    return ExtensionJSON.string(value)
  }

  private static func isFieldName(_ name: String) -> Bool {
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    return !name.isEmpty && name.unicodeScalars.allSatisfy { allowed.contains($0) }
  }

  /// applyUserConfig (providerscript.js) with the defaults of the fields (Tsumi has no form for their values yet):
  /// {{field}} -> its default; a field without one keeps its placeholder, as Seanime does.
  static func applyUserConfig(_ code: String, fields: [[String: Any]]) -> String {
    var out = code
    for field in fields {
      guard let name = ExtensionJSON.string(field["name"]), isFieldName(name), let value = jsString(field["default"]) else { continue }
      out = out.replacingOccurrences(of: "{{\(name)}}", with: value)
    }
    return out
  }

  /// userPreferences (providerscript.js): what $getUserPreference reads, the non-empty defaults.
  static func userPreferences(fields: [[String: Any]]) -> [String: String] {
    var out: [String: String] = [:]
    for field in fields {
      guard let name = ExtensionJSON.truthyString(field["name"]), let value = jsString(field["default"]), !value.isEmpty else { continue }
      out[name] = value
    }
    return out
  }
}

// MARK: - References

/// The "href" of a Seanime / Nuvio result or episode: `kind:` + JSON (encodeProviderRef).
enum ProviderRef {
  static func encode(_ kind: String, _ object: [String: Any]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    return kind + ":" + String(decoding: data, as: UTF8.self)
  }

  static func decode(_ kind: String, _ href: String) throws -> [String: Any] {
    guard href.hasPrefix(kind + ":"), let object = ExtensionJSON.parse(String(href.dropFirst(kind.count + 1))) as? [String: Any] else {
      throw ExtensionFailure("Not a \(kind) reference")
    }
    return object
  }
}

// MARK: - Subtitles

/// pickStremioSubtitle (extensionUtils.js): the subtitle in the Preferred Subtitle Language, else none.
enum ProviderSubtitles {
  private static let iso6392: [String: String] = {
    let pairs = "eng:en jpn:ja chi:zh zho:zh por:pt pob:pt spa:es spl:es lat:es ger:de deu:de pol:pl cze:cs ces:cs dan:da gre:el " +
      "ell:el fin:fi fre:fr fra:fr hun:hu ita:it kor:ko dut:nl nld:nl nor:no nob:no nno:no rum:ro ron:ro rus:ru slo:sk " +
      "slk:sk swe:sv ara:ar ind:id idn:id heb:he tur:tr vie:vi tha:th hin:hi ukr:uk bul:bg hrv:hr srp:sr slv:sl est:et " +
      "lav:lv lit:lt may:ms msa:ms per:fa fas:fa cat:ca baq:eu eus:eu glg:gl fil:tl tgl:tl"
    var table: [String: String] = [:]
    for pair in pairs.split(separator: " ") {
      let parts = pair.split(separator: ":")
      if parts.count == 2 { table[String(parts[0])] = String(parts[1]) }
    }
    return table
  }()

  /// subtitleLanguageCode: ISO 639-1 code of a subtitle language tag ("fre", "fr-FR", "eng"); "" when unknown.
  static func languageCode(_ tag: String) -> String {
    let lower = tag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let primary = lower.split(whereSeparator: { $0 == "-" || $0 == "_" || $0 == " " }).first.map(String.init) ?? ""
    if let code = iso6392[primary] { return code }
    guard primary.count == 2, primary.allSatisfy({ $0 >= "a" && $0 <= "z" }) else { return "" }
    return OnlineSubtitlesService.normalizeLanguage(primary) ?? ""
  }

  /// `list`: { url, lang, label } entries.
  static func preferred(_ list: [[String: String]], setting: String = AppSettings.shared.values.subtitleLanguage) -> String? {
    guard !setting.isEmpty else { return nil }
    let wanted = OnlineSubtitlesService.preferredLanguage(setting)
    let name = OnlineSubtitlesService.languageName(wanted).lowercased()
    func named(_ text: String?) -> Bool { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix(name) }
    let match = list.first { sub in
      guard let url = sub["url"], !url.isEmpty else { return false }
      return languageCode(sub["lang"] ?? "") == wanted || named(sub["lang"]) || named(sub["label"])
    }
    return match?["url"]
  }

  static func isWebURL(_ value: Any?) -> Bool {
    guard let text = value as? String else { return false }
    return text.range(of: "^https?:", options: [.regularExpression, .caseInsensitive]) != nil
  }
}

// MARK: - Seanime helpers (providerutils.js)

enum SeanimeSupport {
  /// isSeanimeManifest
  static func isManifest(_ json: [String: Any]) -> Bool {
    json["id"] is String && json["type"] is String && json["language"] is String && (json["payload"] is String || json["payloadURI"] is String)
  }

  /// seanimeProblem: why Tsumi cannot run this extension, or nil.
  static func problem(_ json: [String: Any]) -> String? {
    let type = json["type"] as? String ?? ""
    if type != "onlinestream-provider" {
      return "Tsumi plays Seanime online streaming providers only (this extension is a \(type))"
    }
    let language = (json["language"] as? String ?? "").lowercased()
    if language != "javascript" && language != "typescript" {
      return "Seanime extensions written in \(json["language"] as? String ?? "") cannot run in Tsumi (JavaScript and TypeScript only)"
    }
    if ExtensionJSON.truthyString(json["payload"]) == nil && ExtensionJSON.truthyString(json["payloadURI"]) == nil {
      return "This Seanime extension has no code"
    }
    return nil
  }

  /// seasonSynonyms: synonyms that name a season ("Season 2", "2nd Season").
  static func seasonSynonyms(_ synonyms: [String]) -> [String] {
    synonyms.filter { value in
      let text = value.lowercased()
      if text.isEmpty || text.contains("第") { return false }
      return text.contains("season") || text.range(of: "\\d(st|nd|rd|th) s", options: .regularExpression) != nil
    }
  }

  private static func isAnilist(_ media: Media?) -> Bool {
    guard let media, media.source == .anilist, let id = media.anilistId else { return false }
    return id > 0
  }

  /// seanimeMedia: the Media a provider receives in search().
  static func media(_ media: Media?, title: String) -> [String: Any] {
    guard let media, isAnilist(media), let id = media.anilistId else {
      return ["id": 0, "episodeCount": -1, "synonyms": [String](), "isAdult": false, "englishTitle": title, "romajiTitle": title]
    }
    var out: [String: Any] = [
      "id": id,
      "episodeCount": (media.episodes ?? 0) > 0 ? media.episodes! : -1,
      "synonyms": seasonSynonyms(media.synonyms),
      "isAdult": media.isAdult
    ]
    if let mal = media.malId, mal > 0 { out["idMal"] = mal }
    if media.status != .unknown { out["status"] = media.status.rawValue }
    if media.format != .unknown { out["format"] = media.format.rawValue }
    if let english = ExtensionJSON.nonEmpty(media.title.english) { out["englishTitle"] = english }
    if let romaji = ExtensionJSON.nonEmpty(media.title.romaji) { out["romajiTitle"] = romaji }
    if let start = media.startDate {
      let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: start)
      if let year = parts.year {
        var date: [String: Any] = ["year": year]
        if let month = parts.month { date["month"] = month }
        if let day = parts.day { date["day"] = day }
        out["startDate"] = date
      }
    }
    return out
  }

  /// seanimeQueries: the romaji title, then the English one, then the title Tsumi shows; each once.
  static func queries(_ media: Media?, title: String) -> [String] {
    var candidates: [String?] = isAnilist(media) ? [media?.title.romaji, media?.title.english] : []
    candidates.append(title)
    var seen = Set<String>()
    var out: [String] = []
    for candidate in candidates {
      let query = (candidate ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if query.isEmpty || seen.contains(query.lowercased()) { continue }
      seen.insert(query.lowercased())
      out.append(query)
    }
    return out
  }

  static func year(_ media: Media?) -> Int {
    if let year = media?.seasonYear, year > 0 { return year }
    if let start = media?.startDate { return Calendar(identifier: .gregorian).component(.year, from: start) }
    return 0
  }

  /// seanimeResults: the search lists (one per query) without duplicates.
  static func results(_ lists: [[Any]], image: String) -> [ExtensionSearchItem] {
    var seen = Set<String>()
    var out: [ExtensionSearchItem] = []
    for list in lists {
      for entry in list {
        guard let result = entry as? [String: Any], let id = ProviderRuntime.jsString(result["id"]), !id.isEmpty, !seen.contains(id) else { continue }
        seen.insert(id)
        let dub = (result["subOrDub"] as? String) == "dub"
        let title = (ExtensionJSON.nonEmpty(ProviderRuntime.jsString(result["title"])) ?? id) + (dub ? " (Dub)" : "")
        out.append(ExtensionSearchItem(title: title, image: image, href: ProviderRef.encode("seanime", ["id": id, "dub": dub])))
      }
    }
    return out
  }

  /// seanimeEpisodes: whole numbers only, one per number, in order.
  static func episodes(_ raw: Any?, providerId: String) -> [ExtensionEpisode] {
    var byNumber: [Int: ExtensionEpisode] = [:]
    for entry in raw as? [Any] ?? [] {
      guard var episode = entry as? [String: Any] else { continue }
      let number = ExtensionJSON.number(episode["number"])
      guard number.isFinite, number >= 0, number == number.rounded(), number < 1_000_000_000 else { continue }
      let key = Int(number)
      if byNumber[key] != nil { continue }
      episode["provider"] = providerId
      byNumber[key] = ExtensionEpisode(
        number: number,
        season: nil,
        title: ExtensionJSON.truthyString(episode["title"]) ?? "",
        href: ProviderRef.encode("seanime", ["episode": episode])
      )
    }
    return byNumber.keys.sorted().compactMap { byNumber[$0] }
  }

  /// qualityRank: adaptive playlists first, then by resolution.
  static func qualityRank(_ quality: String?) -> Int {
    let text = (quality ?? "").lowercased()
    if text.range(of: "auto|default|adaptive|master|multi", options: .regularExpression) != nil { return 100_000 }
    if text.range(of: "4k|uhd", options: .regularExpression) != nil { return 2160 }
    guard let range = text.range(of: "\\d{3,4}", options: .regularExpression) else { return 0 }
    return Int(text[range]) ?? 0
  }

  /// pickProviderSubtitle: the preferred language, else the provider's default subtitle, else the first one.
  static func pickSubtitle(_ subtitles: Any?, preferred: ([[String: String]]) -> String?) -> String? {
    let list = (subtitles as? [Any] ?? []).compactMap { $0 as? [String: Any] }.filter { ProviderSubtitles.isWebURL($0["url"]) }
    guard !list.isEmpty else { return nil }
    let entries = list.map { sub -> [String: String] in
      let language = ExtensionJSON.truthyString(sub["language"]) ?? ExtensionJSON.truthyString(sub["lang"]) ?? ""
      let label = ExtensionJSON.truthyString(sub["name"]) ?? ExtensionJSON.truthyString(sub["label"]) ?? ExtensionJSON.truthyString(sub["language"]) ?? ""
      return ["url": sub["url"] as? String ?? "", "lang": language, "label": label]
    }
    if let chosen = preferred(entries) { return chosen }
    let fallback = list.first { sub in
      if let flag = sub["isDefault"] as? NSNumber { return flag.boolValue }
      return false
    } ?? list[0]
    return fallback["url"] as? String
  }

  /// seanimeStreams: the servers in the extension's order, the best quality first in each one.
  static func streams(_ answers: [(name: String, server: [String: Any]?)], preferred: ([[String: String]]) -> String?) -> (streams: [[String: Any]], subtitles: String?, all: [Any]) {
    var streams: [[String: Any]] = []
    var urls = Set<String>()
    var subtitleSource: [String: Any]?
    for answer in answers {
      guard let server = answer.server, let sources = server["videoSources"] as? [Any] else { continue }
      let label = ExtensionJSON.truthyString(server["server"]) ?? ExtensionJSON.nonEmpty(answer.name) ?? "Server"
      let headers = ExtensionJSON.headers(server["headers"])
      let ordered = sources.compactMap { $0 as? [String: Any] }
        .filter { ProviderSubtitles.isWebURL($0["url"]) }
        .enumerated()
        .sorted { lhs, rhs in
          let left = qualityRank(ProviderRuntime.jsString(lhs.element["quality"]))
          let right = qualityRank(ProviderRuntime.jsString(rhs.element["quality"]))
          return left != right ? left > right : lhs.offset < rhs.offset
        }
        .map { $0.element }
      for source in ordered {
        let url = source["url"] as? String ?? ""
        if urls.contains(url) { continue }
        urls.insert(url)
        if subtitleSource == nil, let subtitles = source["subtitles"] as? [Any], !subtitles.isEmpty { subtitleSource = source }
        let quality = ProviderRuntime.jsString(source["quality"]) ?? ""
        streams.append(["title": quality.isEmpty ? label : "\(label) · \(quality)", "streamUrl": url, "headers": headers])
      }
    }
    return (streams, subtitleSource.flatMap { pickSubtitle($0["subtitles"], preferred: preferred) }, subtitleSource?["subtitles"] as? [Any] ?? [])
  }

  /// applyStoreChanges: the $store changes of a call ({ set, removed, cleared }) applied to the kept store.
  static func applyStoreChanges(_ store: inout [String: Any], _ changes: Any?) {
    guard let changes = changes as? [String: Any] else { return }
    if (changes["cleared"] as? Bool) == true { store.removeAll() }
    for key in changes["removed"] as? [Any] ?? [] {
      if let key = key as? String { store[key] = nil }
    }
    for (key, value) in changes["set"] as? [String: Any] ?? [:] { store[key] = value }
  }
}

// MARK: - Nuvio helpers (providerutils.js)

/// A provider of a Nuvio repository (manifest.nuvioScrapers entry).
struct NuvioScraper: Codable, Hashable {
  var id: String
  var name: String
  var version: String
  var description: String
  var filename: String
  var supportedTypes: [String]
  var logo: String?
  var contentLanguage: [String]?
}

enum NuvioSupport {
  /// Platform tags of this app in the repositories (supportedPlatforms / disabledPlatforms).
  static let platforms = ["ios"]

  static func isManifest(_ json: [String: Any]) -> Bool { json["scrapers"] is [Any] }

  /// nuvioManifestUrl: the address with manifest.json added (nil when it already names a .json file).
  static func manifestURL(_ url: String) -> String? {
    let parts = url.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    let path = String(parts.first ?? "")
    if path.lowercased().hasSuffix(".json") { return nil }
    var base = path
    while base.hasSuffix("/") { base.removeLast() }
    return base + "/manifest.json" + (parts.count > 1 ? "?" + parts[1] : "")
  }

  /// nuvioCodeUrl: absolute, else next to the manifest (Nuvio's rule).
  static func codeURL(_ filename: String, manifestURL: String) -> String {
    if filename.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil { return filename }
    let path = String(manifestURL.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
    let base: String
    if path.lowercased().hasSuffix("/manifest.json") {
      base = String(path.dropLast("/manifest.json".count))
    } else if let slash = path.lastIndex(of: "/") {
      base = String(path[..<slash])
    } else {
      base = path
    }
    var file = Substring(filename)
    while file.hasPrefix("/") { file = file.dropFirst() }
    return base + "/" + file
  }

  static func normalizeType(_ type: String) -> String {
    let value = type.lowercased()
    return value == "series" || value == "show" || value == "other" ? "tv" : value
  }

  /// nuvioScrapers: the providers this app can run (enabled by the repository, not excluded on this platform).
  static func scrapers(_ json: [String: Any], platforms: [String] = NuvioSupport.platforms) -> [NuvioScraper] {
    let tags = platforms.map { $0.lowercased() }
    func lower(_ value: Any?) -> [String] { (value as? [Any] ?? []).compactMap { ExtensionJSON.string($0)?.lowercased() } }
    var seen = Set<String>()
    var out: [NuvioScraper] = []
    for entry in json["scrapers"] as? [Any] ?? [] {
      guard let scraper = entry as? [String: Any], let id = scraper["id"] as? String, !id.isEmpty,
            let filename = scraper["filename"] as? String, !filename.isEmpty, !seen.contains(id) else { continue }
      seen.insert(id)
      if (scraper["enabled"] as? Bool) == false { continue }
      let supported = lower(scraper["supportedPlatforms"])
      if !supported.isEmpty && !tags.contains(where: { supported.contains($0) }) { continue }
      if lower(scraper["disabledPlatforms"]).contains(where: { tags.contains($0) }) { continue }
      let types = (scraper["supportedTypes"] as? [Any] ?? []).compactMap { ExtensionJSON.string($0) }
      out.append(NuvioScraper(
        id: id,
        name: ExtensionJSON.truthyString(scraper["name"]) ?? id,
        version: ProviderRuntime.jsString(scraper["version"]) ?? "",
        description: ProviderRuntime.jsString(scraper["description"]) ?? "",
        filename: filename,
        supportedTypes: types.isEmpty ? ["movie", "tv"] : types,
        logo: ExtensionJSON.truthyString(scraper["logo"]),
        contentLanguage: (scraper["contentLanguage"] as? [Any]).map { list in list.compactMap { ExtensionJSON.string($0) } }
      ))
    }
    return out
  }

  /// Orders of the providers list in the settings (`sort` of shownNuvioScrapers).
  enum ListSort: String, CaseIterable, Identifiable {
    case repository, name, on

    var id: String { rawValue }

    var label: String {
      switch self {
      case .repository: return "Repository order"
      case .name: return "Name (A to Z)"
      case .on: return "Turned on first"
      }
    }
  }

  /// Words of what a provider plays that a search of the settings list matches whole.
  static let typeWords: [String: [String]] = ["movie": ["movie", "movies", "film", "films"], "tv": ["show", "shows", "tv", "series"]]

  /// shownNuvioScrapers: the providers shown in the settings list. Every word of the search in the name or id, or
  /// naming a language or what it plays whole ("fr", "hin", "movies", "shows"); sorted by name, turned on first (else
  /// the repository's order), or in the repository's order.
  static func shownScrapers(_ scrapers: [NuvioScraper], query: String, sort: ListSort, disabled: Set<String>) -> [NuvioScraper] {
    let words = query.lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init)
    let shown = scrapers.filter { scraper in
      let name = (scraper.name + " " + scraper.id).lowercased()
      let languages = (scraper.contentLanguage ?? []).map { $0.lowercased() }
      let types = scraper.supportedTypes.flatMap { typeWords[normalizeType($0)] ?? [] }
      return words.allSatisfy { word in name.contains(word) || languages.contains(word) || types.contains(word) }
    }
    switch sort {
    case .repository:
      return shown
    case .name:
      return shown.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    case .on:
      return shown.filter { !disabled.contains($0.id) } + shown.filter { disabled.contains($0.id) }
    }
  }

  /// nuvioScrapersFor: providers asked for a movie / tv title, minus the ones turned off.
  static func scrapers(for type: String, in scrapers: [NuvioScraper], disabled: [String]) -> [NuvioScraper] {
    let wanted = normalizeType(type)
    let off = Set(disabled)
    return scrapers.filter { scraper in !off.contains(scraper.id) && scraper.supportedTypes.contains { normalizeType($0) == wanted } }
  }

  /// nuvioMediaType: "series" when the provider declares that type (Nuvio's own rule), else movie / tv.
  static func mediaType(_ scraper: NuvioScraper, type: String, season: Int?, episode: Int?) -> String {
    if type == "tv", season != nil, episode != nil, scraper.supportedTypes.contains(where: { $0.lowercased() == "series" }) { return "series" }
    return type == "movie" ? "movie" : "tv"
  }

  private static func firstLine(_ value: Any?) -> String {
    (ProviderRuntime.jsString(value) ?? "").components(separatedBy: "\n")
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .first { !$0.isEmpty } ?? ""
  }

  /// nuvioStreamTitle: provider · name · title · quality · size, without repeating a part already said.
  /// aniZipMediaIds: TMDB id of an AniList entry from ani.zip; season and offset from the TVDB numbering of its first
  /// episode, kept only when its last episode is in that season too (long series list every episode).
  static func aniZipIds(_ media: Media, _ aniZip: AniZipMappings?) -> StremioMediaIds? {
    guard let aniZip, let tmdbId = aniZip.mappings?.tmdbId, tmdbId > 0 else { return nil }
    if media.format == .movie || aniZip.mappings?.type?.uppercased() == "MOVIE" {
      return StremioMediaIds(tmdbId: tmdbId, tmdbType: .movie, season: nil, offset: 0, imdbHint: nil)
    }
    let allSeasons = StremioMediaIds(tmdbId: tmdbId, tmdbType: .tv, season: nil, offset: 0, imdbHint: nil)
    guard let first = aniZip.episodes["1"], let season = first.seasonNumber, season > 0 else { return allSeasons }
    let count = (media.episodes ?? 0) > 0 ? media.episodes ?? 0 : aniZip.episodeCount ?? 0
    if count > 1, let last = aniZip.episodes[String(count)], last.seasonNumber != season { return allSeasons }
    return StremioMediaIds(tmdbId: tmdbId, tmdbType: .tv, season: season, offset: max(0, (first.episodeNumber ?? 1) - 1), imdbHint: nil)
  }

  static func streamTitle(_ scraperName: String, _ stream: [String: Any]) -> String {
    var parts = [scraperName]
    for part in [firstLine(stream["name"]), firstLine(stream["title"]), ProviderRuntime.jsString(stream["quality"]) ?? "", ProviderRuntime.jsString(stream["size"]) ?? ""] {
      let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
      let lower = text.lowercased()
      let said = parts.contains { previous in
        previous.lowercased() == lower || (text.count >= 4 && previous.lowercased().contains(lower))
      }
      if !text.isEmpty && !said { parts.append(text) }
    }
    return parts.joined(separator: " · ")
  }

  /// nuvioStreams: http(s) links only, each one once, in the repository's order.
  static func streams(_ answers: [(scraper: NuvioScraper, streams: [Any])], preferred: ([[String: String]]) -> String?) -> (streams: [[String: Any]], subtitles: String?, all: [Any]) {
    var out: [[String: Any]] = []
    var seen = Set<String>()
    var subtitles: [Any]?
    for answer in answers {
      for entry in answer.streams {
        guard let stream = entry as? [String: Any], let raw = stream["url"] as? String else { continue }
        let url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard url.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil, !seen.contains(url) else { continue }
        seen.insert(url)
        let hints = stream["behaviorHints"] as? [String: Any]
        let proxy = hints?["proxyHeaders"] as? [String: Any]
        let headers = stream["headers"] is [String: Any] ? ExtensionJSON.headers(stream["headers"]) : ExtensionJSON.headers(proxy?["request"])
        if subtitles == nil, let list = stream["subtitles"] as? [Any], !list.isEmpty { subtitles = list }
        out.append(["title": streamTitle(answer.scraper.name, stream), "streamUrl": url, "headers": headers])
      }
    }
    // Nuvio subtitles have no "default" flag: only one in the preferred language is loaded.
    let entries = (subtitles ?? []).compactMap { $0 as? [String: Any] }.compactMap { sub -> [String: String]? in
      guard let url = sub["url"] as? String else { return nil }
      let language = ExtensionJSON.truthyString(sub["language"]) ?? ExtensionJSON.truthyString(sub["lang"]) ?? ""
      return ["url": url, "lang": language, "label": ExtensionJSON.truthyString(sub["name"]) ?? ExtensionJSON.truthyString(sub["label"]) ?? ""]
    }
    return (out, entries.isEmpty ? nil : preferred(entries), subtitles ?? [])
  }
}

// MARK: - Seanime extension

/// A loaded Seanime online streaming provider (seanime.js): its JavaScript (TypeScript already stripped), its episode
/// servers, and its $store, kept here between calls for the session (Seanime keeps it in memory too).
final class SeanimeExtension: @unchecked Sendable {
  let id: String
  let code: String
  /// The manifest's userConfig, as JSON (offline copy).
  let userConfig: Data?
  let episodeServers: [String]
  let supportsDub: Bool
  private let lock = NSLock()
  private var store: [String: Any] = [:]

  init(id: String, code: String, userConfig: Data?, episodeServers: [String], supportsDub: Bool) {
    self.id = id
    self.code = code
    self.userConfig = userConfig
    self.episodeServers = episodeServers
    self.supportsDub = supportsDub
  }

  private var fields: [[String: Any]] {
    ProviderRuntime.userConfigFields(userConfig.flatMap { ExtensionJSON.parse($0) })
  }

  /// One call of the provider (settings, search, episodes or server); its $store changes are kept.
  func call(_ method: String, _ input: [String: Any], allowsLocalNetwork: Bool) async throws -> Any? {
    let fields = self.fields
    let script = try ProviderRuntime.providerScript(ProviderRuntime.applyUserConfig(code, fields: fields))
    let snapshot = lock.withLock { store }
    let context: [String: Any] = ["preferences": ProviderRuntime.userPreferences(fields: fields), "store": snapshot]
    let raw = try await SoraRuntime.call(script: script, functionName: "__tsumiSeanimeCall", arguments: [method, input, context], allowsLocalNetwork: allowsLocalNetwork)
    let answer = raw as? [String: Any]
    lock.withLock { SeanimeSupport.applyStoreChanges(&store, answer?["store"]) }
    let value = answer?["value"]
    return value is NSNull ? nil : value
  }

  /// loadSeanimeExtension: code (inline or from payloadURI), TypeScript stripped, getSettings.
  static func load(json: [String: Any], manifestURL: URL, manifestIsSecure: Bool) async throws -> ExtensionLoadResult {
    if let problem = SeanimeSupport.problem(json) { throw ExtensionFailure(problem) }
    let manifestIsLocal = ExtensionNetworkPolicy.isLocal(manifestURL)
    var code: String
    // Address the code was downloaded from (nil when the manifest carries it, like loaded.scriptUrl on PC).
    var scriptURL: URL?
    if let inline = ExtensionJSON.truthyString(json["payload"]) {
      code = inline
    } else {
      let path = ExtensionJSON.truthyString(json["payloadURI"]) ?? ""
      guard let url = URL(string: path, relativeTo: manifestURL)?.absoluteURL ?? URL.lenient(path),
            let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
        throw ExtensionFailure("Failed to load the code: its address must start with https:// (or http://)")
      }
      let candidates = ExtensionLoader.scriptCandidates(url)
      var loaded: String?
      var lastError: Error?
      for candidate in candidates {
        do {
          let data = try await ExtensionLoader.fetch(candidate)
          loaded = String(decoding: data, as: UTF8.self)
          scriptURL = candidate
          break
        } catch {
          if error is CancellationError || Task.isCancelled { throw CancellationError() }
          lastError = error
        }
      }
      guard let loaded else {
        throw ExtensionFailure("Failed to load the code from \(ExtensionURLMask.host(candidates.last ?? url)): \(lastError?.localizedDescription ?? "error")")
      }
      code = loaded
    }
    let allowsLocal = manifestIsLocal || scriptURL.map { ExtensionNetworkPolicy.isLocal($0) } ?? false
    let secure = manifestIsSecure && (scriptURL.map { $0.scheme?.lowercased() == "https" } ?? true)

    if (json["language"] as? String ?? "").lowercased() == "typescript" {
      do {
        let stripped = try await SoraRuntime.call(script: ProviderRuntime.stripTypesScript(), functionName: "__tsumiStripTypes", arguments: [code], allowsLocalNetwork: allowsLocal)
        guard let javascript = (stripped as? [String: Any])?["code"] as? String else { throw ExtensionFailure("no code") }
        code = javascript
      } catch {
        if error is CancellationError { throw error }
        throw ExtensionFailure("The TypeScript of this extension could not be read: \(error.localizedDescription)")
      }
    }

    let id = json["id"] as? String ?? ""
    let userConfig = json["userConfig"].flatMap { value -> Data? in
      guard JSONSerialization.isValidJSONObject(value) else { return nil }
      return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
    let probe = SeanimeExtension(id: id, code: code, userConfig: userConfig, episodeServers: [], supportsDub: false)
    let settings: [String: Any]
    do {
      settings = try await probe.call("settings", [:], allowsLocalNetwork: allowsLocal) as? [String: Any] ?? [:]
    } catch {
      if error is CancellationError { throw error }
      throw ExtensionFailure("The extension failed to start: \(error.localizedDescription)")
    }
    let servers = (settings["episodeServers"] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
    let dub = (settings["supportsDub"] as? NSNumber)?.boolValue ?? false
    let ext = SeanimeExtension(id: id, code: code, userConfig: userConfig, episodeServers: servers, supportsDub: dub)
    return ExtensionLoadResult(
      manifest: ExtensionManifest(seanime: json),
      backend: .seanime(ext),
      stremioManifestData: nil,
      allowsLocalNetwork: allowsLocal,
      isSecure: secure,
      scriptURL: scriptURL
    )
  }

  // MARK: Calls

  func searchResults(title: String, media: Media?, allowsLocalNetwork: Bool) async throws -> [ExtensionSearchItem] {
    let queries = SeanimeSupport.queries(media, title: title)
    guard !queries.isEmpty else { return [] }
    let base: [String: Any] = [
      "media": SeanimeSupport.media(media, title: title),
      "dub": AppSettings.shared.values.preferDubs && supportsDub,
      "year": SeanimeSupport.year(media)
    ]
    // One search per query at once (Promise.allSettled on PC), in the order of the queries.
    let answers = await withTaskGroup(of: (Int, Result<ProviderJSON, Error>).self) { group -> [Result<ProviderJSON, Error>] in
      for (index, query) in queries.enumerated() {
        let input = ProviderJSON(base.merging(["query": query]) { _, new in new })
        group.addTask {
          do {
            let value = try await self.call("search", input.object, allowsLocalNetwork: allowsLocalNetwork)
            return (index, .success(ProviderJSON(value)))
          } catch {
            AppLog.failure(.extensions, "\"\(query)\" not searched by a Seanime extension", error, level: .warning)
            return (index, .failure(error))
          }
        }
      }
      var ordered = [Result<ProviderJSON, Error>?](repeating: nil, count: queries.count)
      for await (index, result) in group { ordered[index] = result }
      return ordered.compactMap { $0 }
    }
    try Task.checkCancellation()
    let lists = answers.compactMap { try? $0.get() }.map { $0.value as? [Any] ?? [] }
    if lists.isEmpty, let first = answers.first, case .failure(let error) = first { throw error }
    let image = (media?.images.coverLarge ?? media?.images.cover)?.absoluteString ?? ""
    return SeanimeSupport.results(lists, image: image)
  }

  func extractEpisodes(href: String, allowsLocalNetwork: Bool) async throws -> [ExtensionEpisode] {
    let ref = try ProviderRef.decode("seanime", href)
    let id = ProviderRuntime.jsString(ref["id"]) ?? ""
    return SeanimeSupport.episodes(try await call("episodes", ["id": id], allowsLocalNetwork: allowsLocalNetwork), providerId: self.id)
  }

  func extractStream(href: String, allowsLocalNetwork: Bool) async throws -> [String: Any] {
    let ref = try ProviderRef.decode("seanime", href)
    let episode = ProviderJSON(ref["episode"] as? [String: Any] ?? [:])
    let servers = episodeServers.isEmpty ? ["default"] : episodeServers
    // Every server at once: the streams keep the order of the extension's servers.
    let answers = await withTaskGroup(of: (Int, ProviderJSON, String?).self) { group -> [(name: String, server: [String: Any]?, error: String?)] in
      for (index, name) in servers.enumerated() {
        group.addTask {
          do {
            let server = try await self.call("server", ["episode": episode.object, "server": name], allowsLocalNetwork: allowsLocalNetwork)
            return (index, ProviderJSON(server), nil)
          } catch {
            AppLog.failure(.extensions, "Server \(name) of a Seanime extension", error, level: .warning)
            return (index, ProviderJSON(nil), error.localizedDescription)
          }
        }
      }
      var ordered = servers.map { (name: $0, server: [String: Any]?.none, error: String?.none) }
      for await (index, server, error) in group {
        ordered[index].server = server.value as? [String: Any]
        ordered[index].error = error
      }
      return ordered
    }
    try Task.checkCancellation()
    let result = SeanimeSupport.streams(answers.map { (name: $0.name, server: $0.server) }) { ProviderSubtitles.preferred($0) }
    guard !result.streams.isEmpty else {
      if let failed = answers.first(where: { $0.error != nil }) {
        throw ExtensionFailure("No streams found (\(failed.name): \(failed.error ?? ""))")
      }
      throw ExtensionFailure("No streams found for this episode")
    }
    return ["streams": result.streams, "subtitles": result.subtitles.map { $0 as Any } ?? NSNull(), "allSubtitles": result.all]
  }
}

// MARK: - Nuvio repository

/// A loaded Nuvio repository (nuvio.js): its providers (from the manifest) and their code, downloaded the first time
/// each one is needed and kept for the session.
final class NuvioRepository: @unchecked Sendable {
  static let parallelProviders = 6
  static let providerTimeout: TimeInterval = 60
  /// Once some streams are there, slower providers are not waited for after this long; nothing at all stops at the end.
  static let softDeadline: TimeInterval = 20
  static let hardDeadline: TimeInterval = 90

  let manifestURL: String
  let scrapers: [NuvioScraper]
  private let lock = NSLock()
  private var code: [String: String] = [:]

  init(manifestURL: String, scrapers: [NuvioScraper]) {
    self.manifestURL = manifestURL
    self.scrapers = scrapers
  }

  /// loadNuvioRepository
  static func load(json: [String: Any], manifestURL: URL, manifestIsSecure: Bool) throws -> ExtensionLoadResult {
    let manifest = ExtensionManifest(nuvio: json)
    let scrapers = manifest.nuvioScrapers ?? []
    if scrapers.isEmpty {
      throw ExtensionFailure((json["scrapers"] as? [Any] ?? []).isEmpty ? "This Nuvio repository lists no providers" : "None of the providers of this Nuvio repository runs on iPhone")
    }
    return ExtensionLoadResult(
      manifest: manifest,
      backend: .nuvio(NuvioRepository(manifestURL: manifestURL.absoluteString, scrapers: scrapers)),
      stremioManifestData: nil,
      allowsLocalNetwork: ExtensionNetworkPolicy.isLocal(manifestURL),
      isSecure: manifestIsSecure
    )
  }

  /// Code of one provider, downloaded once per session (a failed download is tried again next time). Downloaded in
  /// the calling task, so the deadline of extractStream stops a slow download too.
  private func scraperCode(_ scraper: NuvioScraper) async throws -> String {
    if let cached = lock.withLock({ code[scraper.id] }) { return cached }
    let downloaded = try await Self.download(scraper, manifestURL: manifestURL)
    lock.withLock { code[scraper.id] = downloaded }
    return downloaded
  }

  private static func download(_ scraper: NuvioScraper, manifestURL: String) async throws -> String {
    let address = NuvioSupport.codeURL(scraper.filename, manifestURL: manifestURL)
    guard let url = URL.lenient(address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
      throw ExtensionFailure("its code address is not valid")
    }
    var lastError: Error?
    for candidate in ExtensionLoader.scriptCandidates(url) {
      do {
        let data = try await ExtensionLoader.fetch(candidate)
        return String(decoding: data, as: UTF8.self)
      } catch {
        if error is CancellationError || Task.isCancelled { throw CancellationError() }
        lastError = error
      }
    }
    throw ExtensionFailure("its code could not be downloaded (\(lastError?.localizedDescription ?? "error"))")
  }

  // MARK: Calls

  func searchResults(title: String, media: Media?) async -> [ExtensionSearchItem] {
    // Providers look titles up by TMDB id only: a title Tsumi cannot map to TMDB has no result here. The mapping of
    // Stremio addons (animap) first, then ani.zip when that one has none (or is down).
    var mapped = await StremioAddon.resolveMediaIds(media)
    if mapped == nil, let media, media.source == .anilist, let anilistId = media.anilistId {
      let aniZip = await AnimeMappingsService.shared.aniZip(anilistId: anilistId)
      mapped = NuvioSupport.aniZipIds(media, aniZip)
    }
    guard let ids = mapped else { return [] }
    let shown = ExtensionJSON.nonEmpty(title) ?? ExtensionJSON.nonEmpty(media?.title.userPreferred) ?? String(ids.tmdbId)
    let image = (media?.images.coverLarge ?? media?.images.cover)?.absoluteString ?? ""
    var ref: [String: Any] = ["tmdbId": ids.tmdbId, "type": ids.tmdbType == .movie ? "movie" : "tv", "offset": ids.offset]
    if let season = ids.season { ref["season"] = season }
    return [ExtensionSearchItem(title: shown, image: image, href: ProviderRef.encode("nuvio", ref))]
  }

  private static func int(_ value: Any?) -> Int? {
    let number = ExtensionJSON.number(value)
    guard !ExtensionJSON.isNullish(value), number.isFinite, abs(number) < 1_000_000_000 else { return nil }
    return Int(number)
  }

  func extractEpisodes(href: String) async throws -> [ExtensionEpisode] {
    let ref = try ProviderRef.decode("nuvio", href)
    guard let tmdbId = Self.int(ref["tmdbId"]) else { throw ExtensionFailure("Not a nuvio reference") }
    if (ref["type"] as? String) == "movie" {
      return [ExtensionEpisode(number: 1, season: nil, title: "Movie", href: ProviderRef.encode("nuvio", ["tmdbId": tmdbId, "type": "movie"]))]
    }
    let seasons = await ExtensionContext.shared.tmdbSeasons(tmdbId).filter { $0.seasonNumber > 0 }
    guard !seasons.isEmpty else { throw ExtensionFailure("TMDB has no episode list for this title") }
    var episodes: [ExtensionEpisode] = []
    for season in seasons where season.episodeCount > 0 {
      for number in 1...season.episodeCount {
        let episodeRef: [String: Any] = ["tmdbId": tmdbId, "type": "tv", "season": season.seasonNumber, "episode": number]
        episodes.append(ExtensionEpisode(number: Double(number), season: Double(season.seasonNumber), title: "", href: ProviderRef.encode("nuvio", episodeRef)))
      }
    }
    // AniList entries are one season each: that season, numbered the way AniList does (after the mapping's offset).
    if let season = Self.int(ref["season"]), season > 0 {
      let offset = Double(Self.int(ref["offset"]) ?? 0)
      let inSeason = episodes.filter { $0.season == Double(season) && $0.number > offset }
      if !inSeason.isEmpty {
        episodes = inSeason.map { episode in
          var copy = episode
          copy.season = nil
          copy.number = episode.number - offset
          return copy
        }
      }
    }
    return episodes
  }

  /// Every provider turned on for the title, `parallelProviders` at a time (soft / hard deadlines above).
  func extractStream(href: String, disabled: [String], allowsLocalNetwork: Bool) async throws -> [String: Any] {
    let ref = try ProviderRef.decode("nuvio", href)
    guard let tmdbId = Self.int(ref["tmdbId"]) else { throw ExtensionFailure("Not a nuvio reference") }
    let type = (ref["type"] as? String) == "movie" ? "movie" : "tv"
    let chosen = NuvioSupport.scrapers(for: type, in: scrapers, disabled: disabled)
    guard !chosen.isEmpty else {
      throw ExtensionFailure("No provider of this repository is turned on for \(type == "movie" ? "movies" : "shows")")
    }
    let season = type == "movie" ? nil : Self.int(ref["season"])
    let episode = type == "movie" ? nil : Self.int(ref["episode"])
    let collector = NuvioCollector()
    let queue = NuvioQueue(count: chosen.count)
    let started = Date()

    enum Finished { case worker, deadline }
    let workers = min(Self.parallelProviders, chosen.count)
    await withTaskGroup(of: Finished.self) { group in
      for _ in 0..<workers {
        group.addTask {
          while !Task.isCancelled, let index = await queue.take() {
            await self.run(chosen[index], index: index, tmdbId: tmdbId, type: type, season: season, episode: episode,
                           allowsLocalNetwork: allowsLocalNetwork, collector: collector)
          }
          return .worker
        }
      }
      group.addTask {
        while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 500_000_000)
          let elapsed = Date().timeIntervalSince(started)
          if elapsed > Self.hardDeadline { break }
          if elapsed > Self.softDeadline, await collector.found > 0 { break }
        }
        return .deadline
      }
      var running = workers
      while let finished = await group.next() {
        switch finished {
        case .deadline:
          // Providers still running are stopped.
          group.cancelAll()
        case .worker:
          running -= 1
          if running == 0 { group.cancelAll() }
        }
      }
    }
    try Task.checkCancellation()

    let answers = await collector.ordered().map { (scraper: $0.scraper, streams: $0.streams.value as? [Any] ?? []) }
    let errors = await collector.errors
    let result = NuvioSupport.streams(answers) { ProviderSubtitles.preferred($0) }
    guard !result.streams.isEmpty else {
      throw ExtensionFailure(errors.first.map { "No streams found (\($0))" } ?? "No streams found for this title")
    }
    return ["streams": result.streams, "subtitles": result.subtitles.map { $0 as Any } ?? NSNull(), "allSubtitles": result.all]
  }

  private func run(
    _ scraper: NuvioScraper,
    index: Int,
    tmdbId: Int,
    type: String,
    season: Int?,
    episode: Int?,
    allowsLocalNetwork: Bool,
    collector: NuvioCollector
  ) async {
    do {
      let code = try await scraperCode(scraper)
      if Task.isCancelled { return }
      let input: [String: Any] = [
        "tmdbId": tmdbId,
        "mediaType": NuvioSupport.mediaType(scraper, type: type, season: season, episode: episode),
        "season": season.map { $0 as Any } ?? NSNull(),
        "episode": episode.map { $0 as Any } ?? NSNull()
      ]
      let context: [String: Any] = ["scraperId": scraper.id, "settings": [String: Any]()]
      let raw = try await SoraRuntime.call(
        script: ProviderRuntime.providerScript(code),
        functionName: "__tsumiNuvioCall",
        arguments: [input, context],
        allowsLocalNetwork: allowsLocalNetwork,
        timeout: Self.providerTimeout
      )
      let answer = raw as? [String: Any]
      if let error = answer?["error"] as? String { await collector.fail("\(scraper.name): \(error)") }
      let streams = answer?["streams"] as? [Any] ?? []
      let playable = NuvioSupport.streams([(scraper: scraper, streams: streams)]) { _ in nil }.streams.count
      AppLog.info(.extensions, "Provider \(scraper.name): \(streams.count) links, \(playable) playable\((answer?["error"] as? String).map { ", error: \($0)" } ?? "")")
      await collector.add(index: index, scraper: scraper, streams: ProviderJSON(streams), playable: playable)
    } catch {
      AppLog.failure(.extensions, "Provider \(scraper.name)", error, level: .warning)
      if !Task.isCancelled { await collector.fail("\(scraper.name): \(error.localizedDescription)") }
    }
  }
}

/// Next provider to ask (NuvioRepository.extractStream workers).
private actor NuvioQueue {
  private var next = 0
  private let count: Int

  init(count: Int) { self.count = count }

  func take() -> Int? {
    guard next < count else { return nil }
    defer { next += 1 }
    return next
  }
}

/// Answers of the providers of one extractStream.
private actor NuvioCollector {
  private var answers: [Int: (scraper: NuvioScraper, streams: ProviderJSON)] = [:]
  private(set) var errors: [String] = []
  private(set) var found = 0

  func add(index: Int, scraper: NuvioScraper, streams: ProviderJSON, playable: Int) {
    answers[index] = (scraper, streams)
    found += playable
  }

  func fail(_ message: String) { errors.append(message) }

  /// In the repository's order.
  func ordered() -> [(scraper: NuvioScraper, streams: ProviderJSON)] {
    answers.keys.sorted().compactMap { key in answers[key] }
  }
}

/// A JSON value (from or for the provider runtime) boxed so it can cross tasks and actors: it is never changed once
/// made.
struct ProviderJSON: @unchecked Sendable {
  let value: Any?

  init(_ value: Any?) { self.value = value }

  var object: [String: Any] { value as? [String: Any] ?? [:] }
}
