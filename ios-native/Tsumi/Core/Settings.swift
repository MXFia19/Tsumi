import Foundation
import Observation

/// Persisted user settings, same keys and defaults as the Svelte app (common/modules/util.js `defaults`),
/// minus desktop-only ones (close action, external player path, DoH, miniplayer, angle).
/// Decoding is tolerant like settings.js `{ ...defaults, ...storedSettings }`: a missing or unreadable key
/// keeps its default, unknown keys are ignored and the Svelte array shapes of the sections are accepted
/// (see the `init(from:)` extensions below).
struct SettingsValues: Codable, Equatable {
  // Player
  var volume: Double = 1
  var playerAutoplay = true          // play the next episode when one ends
  var playerPause = true             // pause when the app goes to background
  var playerAutocomplete = true      // update list progress automatically (Settings > Trackers)
  var playerAutocompleteThreshold = 85 // % watched before progress is updated
  var playerSeek = 2.0               // seconds per seek step... (Svelte: 2)
  var playerSkip = false             // skip openings/endings automatically
  var subtitleLanguage = "eng"
  var audioLanguage = "jpn"
  var preferDubs = false
  var onlineSubtitlesAuto = false    // add online subtitles (subs.wing.st) when the source has none
  var playerHoldSpeedUp = true       // hold the video (or Space) to play faster (PlayerHoldSpeed.swift)
  var playerHoldSpeed = 2.0          // rate while held: 1.5 | 2 | 3

  // Watch Together
  var w2gAutoSync = true             // follow the host when drifting more than 2 s (PROTOCOL.md "Auto-sync")
  var w2gDisplayName = ""            // name shown to the lobby when not logged in
  var w2gWatchOnMyOwn = false        // "Watch on my own" (PROTOCOL.md v2.2), remembered for the next lobby
  var w2gVoiceDucking = true         // voice chat: lower the video while someone speaks (PROTOCOL.md v2.4)
  var w2gPushToTalk = false          // voice chat: the microphone sends only while the talk button is held
  var w2gTurnUrl = ""                // optional TURN relay (turn: / turns: URL) when links can't connect directly (PROTOCOL.md v2.5)
  var w2gTurnUsername = ""
  var w2gTurnCredential = ""         // stored in the Keychain, not in the settings blob (W2GTurnCredentialStore)
  var w2gRelay = true                // give website members the link of the episode we play (PROTOCOL.md v2.8)

  // Interface
  var titleLang: TitleLanguage = .english
  var bannerProvider = "mix"         // mix | anime | western
  var hideMyAnime = false
  var cardPreview = true
  var cardAudio = false              // audio icons / dub info on the cards and episode lists
  var toggleList: Bool = false       // Expandable Lists: relations / recommendations open as dropdowns
  var uiScale: Double = 1            // themes.js setScale, applied as a Dynamic Type size (1 = system)
  var accentColor = ""               // "#RRGGBB" tint (CSS Variables subset), empty = app default
  var adult = "none"                 // none | adult | hentai
  var hentaiBanner = false
  var toasts = "All"                 // All | Warnings / Successes | Errors | None
  /// Home sections: [title, sort, formats] like settings.homeSections in the Svelte app.
  var homeSections: [HomeSectionSetting] = HomeSectionSetting.defaults
  var customSections: [CustomAnimeSection] = CustomAnimeSection.defaults
  var westernSections: [WesternSection] = WesternSection.defaults
  /// Spoiler protection (Core/SpoilerProtection.swift): off | minimal | moderate | strict | hermit, and the list
  /// statuses it applies to (ListStatus raw values or "NOTONLIST", like the Svelte settings.spoilerStatus).
  var spoilers = "off"
  var spoilerStatus: [String] = SpoilerProtection.defaultStatuses

  // Notifications
  var systemNotify = true
  var aniNotify = "all"              // all | limited | none
  var releasesNotify: [ListStatus] = []
  /// The 'NOTONLIST' entry of the Svelte releasesNotify array (ListStatus has no such case).
  var releasesNotifyNotOnList = false
  var subAnnounce = "none"
  var dubAnnounce = "none"
  var hentaiAnnounce = "none"        // all | following | none

  // Discord (Settings > Social, DiscordPresence)
  var enableRPC = "full"             // full | limited (no title / episode) | disabled
  var rpcSecondButton = "mal"        // mal | download: second presence button outside Watch Together
  var rpcHideAdult = "title"         // title (generic "Watching something") | hidden (no presence) | off: adult content

  // Sync (Settings > Trackers: PlaybackSyncService, TraktService, SimklService, MDBListService)
  var syncPlaybackPosition = true    // playback position in the note of the AniList / MyAnimeList entry
  var traktScrobble = true           // scrobble shows and movies to Trakt when connected
  var traktScrobbleAnime = false     // also anime, through the ani.zip TVDB / TMDB mappings
  var simklScrobble = true           // scrobble shows and movies to Simkl when connected
  var simklScrobbleAnime = true      // also anime, by their AniList / MyAnimeList ids
  var mdblistScrobble = true         // scrobble shows and movies to MDBList when connected
  var mdblistScrobbleAnime = false   // also anime, through the ani.zip TVDB / TMDB mappings

  // My Lists, the movies & series library (LibraryStore / LibrarySync)
  var traktLibrary = true            // keep the library and the Trakt account together when connected
  var simklLibrary = true
  var mdblistLibrary = true
  var libraryNotify = true           // new episodes of the series being watched, or completed
  /// The home layout has (or had) the rows of the library: a layout saved before gets them once (AppSettings).
  var homeLibraryRows = true
  /// Same for the "For You" rows.
  var homeForYouRows = true

  // App
  var queryComplexity = "Complex"    // Complex | Simple (anilist.js queryComplexObjects)

  // Downloads (Settings > App > Downloads; the desktop app also has a download folder)
  var downloadQuality = "highest"    // highest | 1080 | 720 | 480 | 360 | lowest (HLS variant)
  var downloadMaxConcurrent = 2      // simultaneous downloads (1-5)
  var downloadAsk = true             // download sheet: source, quality, audio
  var downloadWifiOnly = true        // no transfer on mobile data or a personal hotspot
  var downloadKeepAlive = "off"      // off | sound | location: keeps the app awake in the background while it downloads
  var downloadCleanup = "never"      // never | watched | keep3: downloaded episodes deleted once watched

  // Subtitle appearance and streaming quality (iOS only: PlayerSubtitleStyle, PlayerQualityLimit)
  var subtitleSize = "100"           // percent
  var subtitleColor = "white"        // white | yellow | cyan | green
  var subtitleBackground = "none"    // none | half | solid
  var subtitleHeight = "0"           // raise of the bottom lines, percent of the video height
  var subtitleOverrideStyled = false // also the dialogue of styled (ASS) subtitles
  var streamQuality = "auto"         // auto | 1080 | 720 | 480 | 360: highest HLS variant
  var playerSwipeLevels = true       // swipe up / down on the video: brightness, volume (PlayerLevels)
  var streamQualityMobile = "same"   // same | 1080 | 720 | 480 | 360: on mobile data

  // Extensions (managed by the extension manager)
  var defaultExtension: String?
  var starredExtension: String?
  var extensionFallback = true       // the next extension is tried when one fails
  var extensionOrder: [String] = []  // order of those tries (keys), the others after

  enum CodingKeys: String, CodingKey {
    case volume, playerAutoplay, playerPause, playerAutocomplete, playerAutocompleteThreshold, playerSeek, playerSkip
    case subtitleLanguage, audioLanguage, preferDubs
    case onlineSubtitlesAuto
    case playerHoldSpeedUp, playerHoldSpeed
    case w2gAutoSync, w2gDisplayName, w2gWatchOnMyOwn, w2gVoiceDucking, w2gPushToTalk
    case w2gTurnUrl, w2gTurnUsername, w2gTurnCredential, w2gRelay
    case titleLang, bannerProvider, hideMyAnime, cardPreview, cardAudio, toggleList, uiScale, accentColor
    case adult, hentaiBanner, toasts, homeSections, customSections, westernSections
    case spoilers, spoilerStatus
    case systemNotify, aniNotify, releasesNotify, releasesNotifyNotOnList, subAnnounce, dubAnnounce, hentaiAnnounce
    case enableRPC, rpcSecondButton, rpcHideAdult
    case syncPlaybackPosition, traktScrobble, traktScrobbleAnime
    case simklScrobble, simklScrobbleAnime, mdblistScrobble, mdblistScrobbleAnime
    case traktLibrary, simklLibrary, mdblistLibrary, libraryNotify, homeLibraryRows, homeForYouRows
    case queryComplexity, defaultExtension, starredExtension
    case downloadQuality, downloadMaxConcurrent, downloadAsk, downloadWifiOnly, downloadKeepAlive, downloadCleanup
    case extensionFallback, extensionOrder
    case subtitleSize, subtitleColor, subtitleBackground, subtitleHeight, subtitleOverrideStyled
    case streamQuality, streamQualityMobile, playerSwipeLevels
  }

  /// releasesNotify value of the Svelte app for "Not on List".
  static let notOnListValue = "NOTONLIST"

  /// Every key the settings blob can hold (used to recognize a settings export).
  static var allKeys: [String] {
    let keys: [CodingKeys] = [
      .volume, .playerAutoplay, .playerPause, .playerAutocomplete, .playerAutocompleteThreshold, .playerSeek, .playerSkip,
      .subtitleLanguage, .audioLanguage, .preferDubs,
      .onlineSubtitlesAuto,
      .playerHoldSpeedUp, .playerHoldSpeed,
      .w2gAutoSync, .w2gDisplayName, .w2gWatchOnMyOwn, .w2gVoiceDucking, .w2gPushToTalk,
      .w2gTurnUrl, .w2gTurnUsername, .w2gTurnCredential, .w2gRelay,
      .titleLang, .bannerProvider, .hideMyAnime, .cardPreview, .cardAudio, .toggleList, .uiScale, .accentColor,
      .adult, .hentaiBanner, .toasts, .homeSections, .customSections, .westernSections,
      .spoilers, .spoilerStatus,
      .systemNotify, .aniNotify, .releasesNotify, .releasesNotifyNotOnList, .subAnnounce, .dubAnnounce, .hentaiAnnounce,
      .enableRPC, .rpcSecondButton, .rpcHideAdult,
      .syncPlaybackPosition, .traktScrobble, .traktScrobbleAnime,
      .simklScrobble, .simklScrobbleAnime, .mdblistScrobble, .mdblistScrobbleAnime,
      .traktLibrary, .simklLibrary, .mdblistLibrary, .libraryNotify, .homeLibraryRows, .homeForYouRows,
      .queryComplexity, .defaultExtension, .starredExtension,
      .downloadQuality, .downloadMaxConcurrent, .downloadAsk, .downloadWifiOnly, .downloadKeepAlive, .downloadCleanup,
      .extensionFallback, .extensionOrder,
      .subtitleSize, .subtitleColor, .subtitleBackground, .subtitleHeight, .subtitleOverrideStyled,
      .streamQuality, .streamQualityMobile, .playerSwipeLevels
    ]
    return keys.map { $0.stringValue }
  }
}

extension SettingsValues {
  /// `{ ...defaults, ...stored }`: every key is optional and falls back to its default.
  init(from decoder: Decoder) throws {
    self.init()
    let container = try decoder.container(keyedBy: CodingKeys.self)
    volume = container.svcLossyDouble(.volume) ?? volume
    playerAutoplay = container.svcLossyBool(.playerAutoplay) ?? playerAutoplay
    playerPause = container.svcLossyBool(.playerPause) ?? playerPause
    playerAutocomplete = container.svcLossyBool(.playerAutocomplete) ?? playerAutocomplete
    if let threshold = container.svcLossyInt(.playerAutocompleteThreshold) { playerAutocompleteThreshold = min(max(threshold, 1), 100) }
    playerSeek = container.svcLossyDouble(.playerSeek) ?? playerSeek
    playerSkip = container.svcLossyBool(.playerSkip) ?? playerSkip
    subtitleLanguage = container.settingsValue(String.self, .subtitleLanguage) ?? subtitleLanguage
    audioLanguage = container.settingsValue(String.self, .audioLanguage) ?? audioLanguage
    preferDubs = container.svcLossyBool(.preferDubs) ?? preferDubs
    onlineSubtitlesAuto = container.svcLossyBool(.onlineSubtitlesAuto) ?? onlineSubtitlesAuto
    playerHoldSpeedUp = container.svcLossyBool(.playerHoldSpeedUp) ?? playerHoldSpeedUp
    playerSwipeLevels = container.svcLossyBool(.playerSwipeLevels) ?? playerSwipeLevels
    if let speed = container.svcLossyDouble(.playerHoldSpeed), PlayerHoldSpeed.speeds.contains(speed) { playerHoldSpeed = speed }
    w2gAutoSync = container.svcLossyBool(.w2gAutoSync) ?? w2gAutoSync
    w2gDisplayName = container.settingsValue(String.self, .w2gDisplayName) ?? w2gDisplayName
    w2gWatchOnMyOwn = container.svcLossyBool(.w2gWatchOnMyOwn) ?? w2gWatchOnMyOwn
    w2gVoiceDucking = container.svcLossyBool(.w2gVoiceDucking) ?? w2gVoiceDucking
    w2gPushToTalk = container.svcLossyBool(.w2gPushToTalk) ?? w2gPushToTalk
    w2gTurnUrl = container.settingsValue(String.self, .w2gTurnUrl) ?? w2gTurnUrl
    w2gTurnUsername = container.settingsValue(String.self, .w2gTurnUsername) ?? w2gTurnUsername
    // Left out of the settings exports: importing one keeps the credential of this device.
    w2gTurnCredential = container.settingsValue(String.self, .w2gTurnCredential) ?? W2GTurnCredentialStore.load() ?? w2gTurnCredential
    w2gRelay = container.svcLossyBool(.w2gRelay) ?? w2gRelay

    titleLang = container.settingsValue(TitleLanguage.self, .titleLang) ?? titleLang
    bannerProvider = container.settingsValue(String.self, .bannerProvider) ?? bannerProvider
    hideMyAnime = container.svcLossyBool(.hideMyAnime) ?? hideMyAnime
    cardPreview = container.svcLossyBool(.cardPreview) ?? cardPreview
    cardAudio = container.svcLossyBool(.cardAudio) ?? cardAudio
    toggleList = container.svcLossyBool(.toggleList) ?? toggleList
    uiScale = container.svcLossyDouble(.uiScale) ?? uiScale
    accentColor = container.settingsValue(String.self, .accentColor) ?? accentColor
    adult = container.settingsValue(String.self, .adult) ?? adult
    hentaiBanner = container.svcLossyBool(.hentaiBanner) ?? hentaiBanner
    toasts = container.settingsValue(String.self, .toasts) ?? toasts
    homeSections = container.settingsArray(HomeSectionSetting.self, .homeSections) ?? homeSections
    customSections = container.settingsArray(CustomAnimeSection.self, .customSections) ?? customSections
    westernSections = container.settingsArray(WesternSection.self, .westernSections) ?? westernSections
    if let level = container.settingsValue(String.self, .spoilers), SpoilerLevel(rawValue: level) != nil { spoilers = level }
    if let statuses = container.settingsValue([SettingsJSONValue].self, .spoilerStatus) {
      spoilerStatus = statuses.compactMap { $0.stringValue }.filter { !$0.isEmpty }
    }

    systemNotify = container.svcLossyBool(.systemNotify) ?? systemNotify
    aniNotify = container.settingsValue(String.self, .aniNotify) ?? aniNotify
    var notOnList = container.svcLossyBool(.releasesNotifyNotOnList) ?? false
    if let raw = container.settingsValue([SettingsJSONValue].self, .releasesNotify) {
      let names = raw.compactMap { $0.stringValue }
      var statuses: [ListStatus] = []
      for name in names {
        if let status = ListStatus(rawValue: name), !statuses.contains(status) { statuses.append(status) }
      }
      releasesNotify = statuses
      if names.contains(Self.notOnListValue) { notOnList = true }
    }
    releasesNotifyNotOnList = notOnList
    subAnnounce = container.settingsValue(String.self, .subAnnounce) ?? subAnnounce
    dubAnnounce = container.settingsValue(String.self, .dubAnnounce) ?? dubAnnounce
    hentaiAnnounce = container.settingsValue(String.self, .hentaiAnnounce) ?? hentaiAnnounce

    if let mode = container.settingsValue(String.self, .enableRPC), ["full", "limited", "disabled"].contains(mode) {
      enableRPC = mode
    }
    if let button = container.settingsValue(String.self, .rpcSecondButton), ["mal", "download"].contains(button) {
      rpcSecondButton = button
    }
    if let mode = container.settingsValue(String.self, .rpcHideAdult), ["title", "hidden", "off"].contains(mode) {
      rpcHideAdult = mode
    }

    syncPlaybackPosition = container.svcLossyBool(.syncPlaybackPosition) ?? syncPlaybackPosition
    traktScrobble = container.svcLossyBool(.traktScrobble) ?? traktScrobble
    traktScrobbleAnime = container.svcLossyBool(.traktScrobbleAnime) ?? traktScrobbleAnime
    simklScrobble = container.svcLossyBool(.simklScrobble) ?? simklScrobble
    simklScrobbleAnime = container.svcLossyBool(.simklScrobbleAnime) ?? simklScrobbleAnime
    mdblistScrobble = container.svcLossyBool(.mdblistScrobble) ?? mdblistScrobble
    mdblistScrobbleAnime = container.svcLossyBool(.mdblistScrobbleAnime) ?? mdblistScrobbleAnime
    traktLibrary = container.svcLossyBool(.traktLibrary) ?? traktLibrary
    simklLibrary = container.svcLossyBool(.simklLibrary) ?? simklLibrary
    mdblistLibrary = container.svcLossyBool(.mdblistLibrary) ?? mdblistLibrary
    libraryNotify = container.svcLossyBool(.libraryNotify) ?? libraryNotify
    homeLibraryRows = container.svcLossyBool(.homeLibraryRows) ?? homeLibraryRows
    homeForYouRows = container.svcLossyBool(.homeForYouRows) ?? homeForYouRows

    queryComplexity = container.settingsValue(String.self, .queryComplexity) ?? queryComplexity
    if let quality = container.settingsValue(String.self, .downloadQuality), ["highest", "1080", "720", "480", "360", "lowest"].contains(quality) {
      downloadQuality = quality
    }
    if let concurrent = container.svcLossyInt(.downloadMaxConcurrent) { downloadMaxConcurrent = min(max(concurrent, 1), 5) }
    downloadAsk = container.svcLossyBool(.downloadAsk) ?? downloadAsk
    downloadWifiOnly = container.svcLossyBool(.downloadWifiOnly) ?? downloadWifiOnly
    if let mode = container.settingsValue(String.self, .downloadKeepAlive), DownloadKeepAliveMode(rawValue: mode) != nil { downloadKeepAlive = mode }
    if let cleanup = container.settingsValue(String.self, .downloadCleanup), ["never", "watched", "keep3"].contains(cleanup) { downloadCleanup = cleanup }

    defaultExtension = container.settingsValue(String.self, .defaultExtension)
    starredExtension = container.settingsValue(String.self, .starredExtension)
    extensionFallback = container.svcLossyBool(.extensionFallback) ?? extensionFallback
    extensionOrder = container.settingsValue([String].self, .extensionOrder) ?? []

    if let size = container.settingsValue(String.self, .subtitleSize), ["75", "100", "125", "150", "200"].contains(size) { subtitleSize = size }
    if let color = container.settingsValue(String.self, .subtitleColor), ["white", "yellow", "cyan", "green"].contains(color) { subtitleColor = color }
    if let box = container.settingsValue(String.self, .subtitleBackground), ["none", "half", "solid"].contains(box) { subtitleBackground = box }
    if let height = container.settingsValue(String.self, .subtitleHeight), ["0", "5", "10", "20"].contains(height) { subtitleHeight = height }
    subtitleOverrideStyled = container.svcLossyBool(.subtitleOverrideStyled) ?? subtitleOverrideStyled
    if let quality = container.settingsValue(String.self, .streamQuality), ["auto", "1080", "720", "480", "360"].contains(quality) { streamQuality = quality }
    if let quality = container.settingsValue(String.self, .streamQualityMobile), ["same", "1080", "720", "480", "360"].contains(quality) { streamQualityMobile = quality }
  }
}

struct HomeSectionSetting: Codable, Hashable, Identifiable {
  var id: String { title }
  var title: String
  var sort: String
  var formats: [String]

  enum CodingKeys: String, CodingKey {
    case title, sort, formats
  }

  static let defaults: [HomeSectionSetting] = [
    .init(title: "Continue Watching", sort: "UPDATED_TIME_DESC", formats: []),
    .init(title: "Continue Watching - Movies & Series", sort: "UPDATED_TIME_DESC", formats: []),
    .init(title: "Watch Later - Movies & Series", sort: "UPDATED_TIME_DESC", formats: []),
    .init(title: "Upcoming Episodes - Movies & Series", sort: "N/A", formats: []),
    .init(title: "For You - Movies & Series", sort: "N/A", formats: []),
    .init(title: "For You - Anime", sort: "N/A", formats: []),
    .init(title: "Anime - Trending now", sort: "N/A", formats: ["TV", "MOVIE"]),
    .init(title: "Western - Trending Now", sort: "N/A", formats: ["TV", "MOVIE"]),
    .init(title: "Anime - Recent Subs", sort: "N/A", formats: ["TV", "MOVIE", "OVA", "ONA"]),
    .init(title: "Western - Recent TV Episodes", sort: "N/A", formats: ["TV"]),
    .init(title: "Anime - Romance", sort: "TRENDING_DESC", formats: ["TV", "MOVIE"]),
    .init(title: "Western - Crime Dramas", sort: "N/A", formats: ["TV", "MOVIE"]),
    .init(title: "Anime - Recent Dubs", sort: "N/A", formats: ["TV", "MOVIE", "OVA", "ONA"])
  ]
}

extension HomeSectionSetting {
  /// Rows of My Lists (homesections.js LIBRARY_ROWS), each hidden while it is empty.
  static let libraryRows: [HomeSectionSetting] = defaults.filter { $0.title.hasSuffix(" - Movies & Series") && !$0.title.hasPrefix("For You - ") }

  /// A home layout saved before My Lists existed, with its rows after "Continue Watching" (first when it was removed).
  static func withLibraryRows(_ layout: [HomeSectionSetting]) -> [HomeSectionSetting] {
    let missing = libraryRows.filter { row in !layout.contains { $0.title == row.title } }
    let index = layout.firstIndex { $0.title == "Continue Watching" }.map { $0 + 1 } ?? 0
    return Array(layout[..<index]) + missing + Array(layout[index...])
  }

  /// Rows of suggestions (homesections.js FOR_YOU_ROWS), each hidden while there is nothing to suggest.
  static let forYouRows: [HomeSectionSetting] = defaults.filter { $0.title.hasPrefix("For You - ") }

  /// A home layout saved before the suggestions existed, with their rows after the ones of what is being watched.
  static func withForYouRows(_ layout: [HomeSectionSetting]) -> [HomeSectionSetting] {
    let missing = forYouRows.filter { row in !layout.contains { $0.title == row.title } }
    let watched = ["Continue Watching"] + libraryRows.map { $0.title }
    let index = layout.lastIndex { watched.contains($0.title) }.map { $0 + 1 } ?? 0
    return Array(layout[..<index]) + missing + Array(layout[index...])
  }
}

extension HomeSectionSetting {
  /// Object of the iOS app, or the Svelte `[title, sort, formats]` array.
  init(from decoder: Decoder) throws {
    if let array = try? decoder.singleValueContainer().decode([SettingsJSONValue].self) {
      let title = try SettingsJSONValue.title(array, decoder)
      self.init(
        title: title,
        sort: array.count > 1 ? (array[1].stringValue ?? "N/A") : "N/A",
        formats: array.count > 2 ? array[2].stringValues : []
      )
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      title: try container.decode(String.self, forKey: .title),
      sort: container.settingsValue(String.self, .sort) ?? "N/A",
      formats: container.settingsValue([String].self, .formats) ?? []
    )
  }
}

/// "Anime Sections" setting: [title, genres, tags, excluded genres, excluded tags].
struct CustomAnimeSection: Codable, Hashable, Identifiable {
  var id: String { title }
  var title: String
  var genres: [String] = []
  var tags: [String] = []
  var excludedGenres: [String] = []
  var excludedTags: [String] = []

  enum CodingKeys: String, CodingKey {
    case title, genres, tags, excludedGenres, excludedTags
  }

  static let defaults: [CustomAnimeSection] = [
    .init(title: "Anime - Romance", genres: ["Romance"]),
    .init(title: "Anime - Isekai Comedy", genres: ["Comedy"], tags: ["Isekai"])
  ]
}

extension CustomAnimeSection {
  /// Object of the iOS app, or the Svelte `[title, genres, tags, excludedGenres, excludedTags]` array.
  init(from decoder: Decoder) throws {
    if let array = try? decoder.singleValueContainer().decode([SettingsJSONValue].self) {
      let title = try SettingsJSONValue.title(array, decoder)
      self.init(
        title: title,
        genres: array.count > 1 ? array[1].stringValues : [],
        tags: array.count > 2 ? array[2].stringValues : [],
        excludedGenres: array.count > 3 ? array[3].stringValues : [],
        excludedTags: array.count > 4 ? array[4].stringValues : []
      )
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      title: try container.decode(String.self, forKey: .title),
      genres: container.settingsValue([String].self, .genres) ?? [],
      tags: container.settingsValue([String].self, .tags) ?? [],
      excludedGenres: container.settingsValue([String].self, .excludedGenres) ?? [],
      excludedTags: container.settingsValue([String].self, .excludedTags) ?? []
    )
  }
}

/// "Western Sections" setting: [title, TMDB genres, media type (Both | TV Shows | Movies)].
struct WesternSection: Codable, Hashable, Identifiable {
  var id: String { title }
  var title: String
  var genres: [String] = []
  var mediaType: String = "Both"

  enum CodingKeys: String, CodingKey {
    case title, genres, mediaType
  }

  static let defaults: [WesternSection] = [
    .init(title: "Western - Trending Now"),
    .init(title: "Western - Crime Dramas", genres: ["Crime", "Drama"], mediaType: "TV Shows"),
    .init(title: "Western - Sci-Fi & Fantasy", genres: ["Sci-Fi & Fantasy"])
  ]
}

extension WesternSection {
  /// Object of the iOS app, or the Svelte `[title, genres, mediaType]` array.
  init(from decoder: Decoder) throws {
    if let array = try? decoder.singleValueContainer().decode([SettingsJSONValue].self) {
      let title = try SettingsJSONValue.title(array, decoder)
      self.init(
        title: title,
        genres: array.count > 1 ? array[1].stringValues : [],
        mediaType: array.count > 2 ? (array[2].stringValue ?? "Both") : "Both"
      )
      return
    }
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      title: try container.decode(String.self, forKey: .title),
      genres: container.settingsValue([String].self, .genres) ?? [],
      mediaType: container.settingsValue(String.self, .mediaType) ?? "Both"
    )
  }
}

// MARK: - Tolerant decoding helpers

/// Any JSON value (the Svelte settings store section entries as heterogeneous arrays).
enum SettingsJSONValue: Decodable, Equatable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case array([SettingsJSONValue])
  case object([String: SettingsJSONValue])
  case null

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if container.decodeNil() {
      self = .null
    } else if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Double.self) {
      self = .number(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([SettingsJSONValue].self) {
      self = .array(value)
    } else if let value = try? container.decode([String: SettingsJSONValue].self) {
      self = .object(value)
    } else {
      throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
    }
  }

  var stringValue: String? {
    if case .string(let value) = self { return value }
    return nil
  }

  /// The strings of an array value (other elements are skipped).
  var stringValues: [String] {
    if case .array(let values) = self { return values.compactMap { $0.stringValue } }
    return []
  }

  /// First element of a Svelte section array: its non-empty title.
  static func title(_ array: [SettingsJSONValue], _ decoder: Decoder) throws -> String {
    guard let title = array.first?.stringValue, !title.isEmpty else {
      throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Section without a title"))
    }
    return title
  }
}

/// Array element that decodes to nil instead of failing the whole array.
struct SettingsLossyItem<Wrapped: Decodable>: Decodable {
  let value: Wrapped?

  init(from decoder: Decoder) throws {
    value = try? Wrapped(from: decoder)
  }
}

private extension KeyedDecodingContainer {
  /// decodeIfPresent that also gives nil for a value of another type.
  func settingsValue<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
    guard let value = try? decodeIfPresent(type, forKey: key) else { return nil }
    return value
  }

  /// Array whose unreadable elements are dropped; nil when the key is missing or not an array.
  func settingsArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T]? {
    guard let items = try? decodeIfPresent([SettingsLossyItem<T>].self, forKey: key) else { return nil }
    return items.compactMap { $0.value }
  }
}

@Observable
final class AppSettings: @unchecked Sendable {
  static let shared = AppSettings()
  private static let storageKey = "tsumi.settings.v1"

  /// The settings are read by background services and written by the UI: the value lives behind a lock, and
  /// `values` reports its reads and writes to Observation itself (SwiftUI and withObservationTracking still see them).
  @ObservationIgnored private let lock = NSLock()
  @ObservationIgnored private var stored: SettingsValues
  /// The TURN credential is in the Keychain. False when it could not be written there: it then stays in the blob
  /// rather than being lost.
  @ObservationIgnored private var credentialInKeychain = true

  var values: SettingsValues {
    get {
      access(keyPath: \.values)
      return lock.withLock { stored }
    }
    set {
      withMutation(keyPath: \.values) {
        lock.withLock {
          // Written only when it changed: a Keychain that could not be read at launch (locked device) is never
          // overwritten by another setting's change.
          if newValue.w2gTurnCredential != stored.w2gTurnCredential {
            credentialInKeychain = W2GTurnCredentialStore.save(newValue.w2gTurnCredential)
          }
          Self.logChanges(from: stored, to: newValue)
          stored = newValue
          Self.save(newValue, credentialInKeychain: credentialInKeychain)
        }
      }
    }
  }

  private init() {
    var initial = SettingsValues()
    var storedKeys = Set<String>()
    if let data = UserDefaults.standard.data(forKey: Self.storageKey) {
      do {
        initial = try JSONDecoder().decode(SettingsValues.self, from: data)
      } catch {
        AppLog.failure(.settings, "The saved settings are unreadable, the default ones are used", error)
      }
      if let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        storedKeys = Set(object.keys)
      }
    }
    var migrated = Self.migrateLegacyExtras(&initial, storedKeys: storedKeys)
    var inKeychain = true
    if !initial.w2gTurnCredential.isEmpty && storedKeys.contains(SettingsValues.CodingKeys.w2gTurnCredential.stringValue) {
      // Credential of an older version, kept in the blob: moved to the Keychain.
      inKeychain = W2GTurnCredentialStore.save(initial.w2gTurnCredential)
      migrated = migrated || inKeychain
    } else if initial.w2gTurnCredential.isEmpty, let saved = W2GTurnCredentialStore.load() {
      initial.w2gTurnCredential = saved
    }
    credentialInKeychain = inKeychain
    stored = initial
    if migrated { Self.save(initial, credentialInKeychain: inKeychain) }
  }

  func reset() { values = SettingsValues() }

  /// cardAudio, hentaiAnnounce and the 'NOTONLIST' flag used to live in separate UserDefaults keys
  /// (ServiceSettingsExtras); they are taken over once when the settings blob has no value for them.
  private static func migrateLegacyExtras(_ values: inout SettingsValues, storedKeys: Set<String>) -> Bool {
    let defaults = UserDefaults.standard
    var changed = false
    if !storedKeys.contains(SettingsValues.CodingKeys.cardAudio.stringValue),
       let legacy = defaults.object(forKey: "tsumi.services.cardAudio") as? Bool {
      values.cardAudio = legacy
      changed = true
    }
    if !storedKeys.contains(SettingsValues.CodingKeys.hentaiAnnounce.stringValue),
       let legacy = defaults.string(forKey: "tsumi.services.hentaiAnnounce") {
      values.hentaiAnnounce = legacy
      changed = true
    }
    if !storedKeys.contains(SettingsValues.CodingKeys.releasesNotifyNotOnList.stringValue),
       let legacy = defaults.object(forKey: "tsumi.services.releasesNotify.notOnList") as? Bool {
      values.releasesNotifyNotOnList = legacy
      changed = true
    }
    // Layout of a version without My Lists: its rows are added once, they can then be removed.
    if storedKeys.contains(SettingsValues.CodingKeys.homeSections.stringValue),
       !storedKeys.contains(SettingsValues.CodingKeys.homeLibraryRows.stringValue) {
      values.homeSections = HomeSectionSetting.withLibraryRows(values.homeSections)
      changed = true
    }
    // Same for the suggestions.
    if storedKeys.contains(SettingsValues.CodingKeys.homeSections.stringValue),
       !storedKeys.contains(SettingsValues.CodingKeys.homeForYouRows.stringValue) {
      values.homeSections = HomeSectionSetting.withForYouRows(values.homeSections)
      changed = true
    }
    return changed
  }

  /// Writes the blob, without the TURN credential once it is in the Keychain.
  /// "playerSkip: false → true". The name and the relay login of Watch Together stay out of the log, lists are only
  /// named, and the volume changes all the time.
  private static func logChanges(from old: SettingsValues, to new: SettingsValues) {
    var before = old
    before.volume = new.volume
    guard before != new else { return }
    let changes = zip(Mirror(reflecting: before).children, Mirror(reflecting: new).children).compactMap { left, right -> String? in
      guard let name = right.label else { return nil }
      let from = String(describing: left.value)
      let to = String(describing: right.value)
      if from == to { return nil }
      if name.hasPrefix("w2gTurn") || name == "w2gDisplayName" || max(from.count, to.count) > 80 { return name }
      return "\(name): \(from) → \(to)"
    }
    if !changes.isEmpty { AppLog.info(.settings, "Changed: \(changes.joined(separator: ", "))") }
  }

  private static func save(_ values: SettingsValues, credentialInKeychain: Bool) {
    var persisted = values
    if credentialInKeychain { persisted.w2gTurnCredential = "" }
    do {
      UserDefaults.standard.set(try JSONEncoder().encode(persisted), forKey: Self.storageKey)
    } catch {
      AppLog.failure(.settings, "Saving the settings", error)
    }
  }
}

/// The Watch Together TURN credential (`w2gTurnCredential`) lives in the Keychain instead of the settings blob of
/// UserDefaults (a plain file of the app container, also copied by the settings exports).
enum W2GTurnCredentialStore {
  private static let account = "settings.w2gTurnCredential"

  /// nil when none is stored (or the Keychain cannot be read yet: device locked since its restart).
  static func load() -> String? {
    guard let data = TsumiKeychain.data(for: account), let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
    return value
  }

  /// Stores `value` (an empty one removes it). False when the Keychain refused it.
  @discardableResult
  static func save(_ value: String) -> Bool {
    if value.isEmpty {
      TsumiKeychain.remove(account)
      return true
    }
    return TsumiKeychain.set(Data(value.utf8), for: account)
  }
}
