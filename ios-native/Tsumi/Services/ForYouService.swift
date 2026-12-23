import Foundation
import Observation

// Port of common/modules/foryou/sections.js: the "For You" rows of Home, each hidden while there is nothing to suggest.
// Movies and series come from the library, anime from the AniList or MyAnimeList list. Rules in ForYouLogic.swift, views
// in UI/Browse/ForYouHomeRow.swift.

enum ForYouRow: String, Hashable, CaseIterable {
  case western = "For You - Movies & Series"
  case anime = "For You - Anime"

  var title: String { rawValue }
}

struct ForYouCard: Identifiable, Hashable {
  var id: String { media.id }
  var media: Media
  /// "Similar to Inception".
  var label: String
}

/// A title TMDB suggests for another one.
struct TMDBSuggestion: Codable, Hashable {
  var media: Media
  var type: TMDBType
  var vote: Double
  var votes: Double
  /// YYYY-MM-DD, "" when unknown.
  var released: String
  var language: String
  /// What TMDB calls similar only shares keywords: worth less than what its users recommend.
  var match: Double
}

@MainActor
enum ForYouService {
  // MARK: What the rows start from

  private static func libraryOpinions(_ entries: [String: LibraryEntry]) -> [ForYouOpinion] {
    entries.values.map { entry in
      ForYouOpinion(
        key: entry.key,
        title: LibraryLogic.titleOf(entry),
        genres: entry.media.genres ?? [],
        status: entry.status,
        score: entry.score,
        favourite: entry.favourite,
        progress: entry.progress,
        updatedAt: entry.updatedAt
      )
    }
  }

  /// A title already watched, planned, rated or a favourite is not a suggestion.
  private static func isListed(_ entry: LibraryEntry?) -> Bool {
    guard let entry else { return false }
    return entry.status != nil || entry.score > 0 || entry.favourite
  }

  /// The anime list of the account, by AniList or MyAnimeList id.
  private static func animeOpinions(_ lists: UserLists?) -> [ForYouOpinion] {
    guard let lists else { return [] }
    let isAniList = lists.service == .anilist
    return lists.items.compactMap { item -> ForYouOpinion? in
      guard let id = isAniList ? item.anilistId : item.malId else { return nil }
      // The MyAnimeList list has no genres: the ones of the anime already seen in the app.
      let media = item.media ?? (isAniList ? MediaStore.shared.anilist(id) : MediaStore.shared.anilist(malId: id))
      return ForYouOpinion(
        key: String(id),
        title: media.map { BrowseMediaInfo.title($0) } ?? item.title ?? "",
        genres: media?.genres ?? [],
        status: item.status,
        score: item.score,
        favourite: isAniList && AniListService.shared.isFavourite(id: id),
        progress: item.progress,
        updatedAt: (item.updatedAt?.timeIntervalSince1970 ?? 0) * 1000
      )
    }
  }

  /// What the row depends on, as text: it loads again when this changes. "": nothing to start from. Observed by the
  /// calling view.
  static func state(_ row: ForYouRow) -> String {
    let items: [ForYouOpinion]
    let listed: Int
    switch row {
    case .western:
      let entries = LibraryStore.shared.entries
      items = libraryOpinions(entries)
      listed = entries.values.filter { isListed($0) }.count
    case .anime:
      items = animeOpinions(MediaListService.shared.lists)
      listed = items.count
    }
    let seeds = ForYouLogic.seeds(items, now: LibraryLogic.now())
    if seeds.isEmpty { return "" }
    return seeds.map { $0.key }.joined(separator: ",") + "|\(listed)|" + formats(row).joined(separator: ",")
  }

  /// Formats chosen for the row in Settings > Home sections, all of them when empty.
  private static func formats(_ row: ForYouRow) -> [String] {
    AppSettings.shared.values.homeSections.first { $0.title == row.title }?.formats ?? []
  }

  // MARK: Suggestions

  static func load(_ row: ForYouRow) async throws -> [ForYouCard] {
    switch row {
    case .western: return try await suggestWestern()
    case .anime: return try await suggestAnime()
    }
  }

  private static func card(_ media: Media, _ suggestion: ForYouSuggestion) -> ForYouCard {
    ForYouCard(media: media, label: "Similar to \(suggestion.seed.title)")
  }

  private static func suggestWestern() async throws -> [ForYouCard] {
    let items = libraryOpinions(LibraryStore.shared.entries)
    let seeds = ForYouLogic.seeds(items, now: LibraryLogic.now())
    if seeds.isEmpty { return [] }
    let index = await AnimeMappingsService.shared.animapIndex()
    let answers: [String: [TMDBSuggestion]] = await withTaskGroup(of: (String, [TMDBSuggestion]?).self) { group in
      for seed in seeds {
        guard let title = LibraryLogic.parseKey(seed.key) else { continue }
        group.addTask {
          (seed.key, await TMDBService.shared.suggestions(id: title.id, type: title.type))
        }
      }
      var found: [String: [TMDBSuggestion]] = [:]
      for await (key, list) in group { found[key] = list }
      return found
    }
    if answers.isEmpty { throw ServiceError.api("TMDB did not answer") }
    let today = LibraryLogic.today()
    let wanted = formats(.western)
    let oneFormat = wanted.contains("MOVIE") != wanted.contains("TV")
    var medias: [String: Media] = [:]
    let groups = seeds.map { seed -> (seed: ForYouSeed, candidates: [ForYouCandidate]) in
      var candidates: [ForYouCandidate] = []
      for suggestion in answers[seed.key] ?? [] {
        guard let id = suggestion.media.tmdbId else { continue }
        let key = LibraryLogic.key(id, suggestion.type)
        // Anime have their own row, from AniList.
        if index.tmdbToAnilist[key] != nil || (suggestion.language == "ja" && suggestion.media.genres.contains("Animation")) { continue }
        if suggestion.media.images.cover == nil || suggestion.released.isEmpty || suggestion.released > today || suggestion.votes < 10 { continue }
        if !BrowseMediaInfo.passesAdultFilter(suggestion.media) { continue }
        if oneFormat && !wanted.contains(suggestion.type == .movie ? "MOVIE" : "TV") { continue }
        if medias[key] == nil { medias[key] = suggestion.media }
        candidates.append(ForYouCandidate(key: key, genres: suggestion.media.genres, vote: suggestion.vote, votes: suggestion.votes, match: suggestion.match))
      }
      return (seed: seed, candidates: candidates)
    }
    let entries = LibraryStore.shared.entries
    let suggestions = ForYouLogic.rank(groups, taste: ForYouLogic.taste(items)) { isListed(entries[$0]) }
    let cards = suggestions.compactMap { suggestion in medias[suggestion.key].map { card($0, suggestion) } }
    // They join the media store, which the cards and the details follow.
    MediaStore.shared.ingest(cards.map { $0.media }, overwrite: false)
    return cards
  }

  private static func suggestAnime() async throws -> [ForYouCard] {
    guard let lists = MediaListService.shared.lists else { return [] }
    let isAniList = lists.service == .anilist
    let items = animeOpinions(lists)
    let seeds = ForYouLogic.seeds(items, now: LibraryLogic.now())
    if seeds.isEmpty { return [] }
    // Sorted: the same seeds in another order are the same question.
    let ids = seeds.compactMap { Int($0.key) }.sorted()
    let answers = try await AniListService.shared.recommendedBy(ids: ids, isMAL: !isAniList)
    var byKey: [String: [AniListSuggestion]] = [:]
    for answer in answers {
      guard let id = isAniList ? answer.id : answer.malId else { continue }
      byKey[String(id)] = answer.recommended
    }
    let showsAdult = AppSettings.shared.values.adult != "none"
    var malIds: [String: Int] = [:]
    let groups = seeds.map { seed -> (seed: ForYouSeed, candidates: [ForYouCandidate]) in
      let recommended = (byKey[seed.key] ?? []).filter { showsAdult || !$0.isAdult }
      let candidates = recommended.map { anime -> ForYouCandidate in
        // Its own namespace: with MyAnimeList, the seeds are MyAnimeList ids.
        let key = isAniList ? String(anime.id) : "al-\(anime.id)"
        malIds[key] = anime.malId
        return ForYouCandidate(key: key, genres: anime.genres, vote: Double(anime.averageScore) / 10, votes: anime.averageScore > 0 ? Double(anime.popularity) : 0)
      }
      return (seed: seed, candidates: candidates)
    }
    let listed = Set(items.map { $0.key })
    let suggestions = ForYouLogic.rank(groups, taste: ForYouLogic.taste(items)) { key in
      if isAniList { return listed.contains(key) }
      return malIds[key].map { listed.contains(String($0)) } ?? false
    }
    if suggestions.isEmpty { return [] }
    func anilistId(_ key: String) -> Int? {
      Int(key.replacingOccurrences(of: "al-", with: ""))
    }
    var variables = AniListVariables()
    variables.sort = nil
    variables.id = suggestions.compactMap { anilistId($0.key) }
    let found = await TMDBService.shared.injectImages(try await AniListService.shared.searchAllIDs(variables))
    var medias: [Int: Media] = [:]
    for media in found {
      if let id = media.anilistId { medias[id] = media }
    }
    let wanted = formats(.anime)
    return suggestions.compactMap { suggestion -> ForYouCard? in
      guard let id = anilistId(suggestion.key), let media = medias[id] else { return nil }
      if BrowseMediaInfo.entry(media) != nil || media.status == .notYetReleased { return nil }
      if !BrowseMediaInfo.passesAdultFilter(media) { return nil }
      if !wanted.isEmpty && !wanted.contains(media.format.rawValue) { return nil }
      return card(media, suggestion)
    }
  }
}

extension TMDBService {
  /// What TMDB suggests for a title, its users' recommendations first; nil when it does not answer.
  func suggestions(id: Int, type: TMDBType) async -> [TMDBSuggestion]? {
    let cacheKey = "tmdb.suggestions.\(type.rawValue).\(id)"
    if let cached = await DiskCache.shared.get(cacheKey, as: [TMDBSuggestion].self, allowExpired: !ServiceNetworkMonitor.shared.isOnline) { return cached }
    guard let data = try? await get("/\(type.rawValue)/\(id)", params: ["append_to_response": "recommendations,similar"]) else {
      return await DiskCache.shared.get(cacheKey, as: [TMDBSuggestion].self, allowExpired: true)
    }
    var suggestions: [TMDBSuggestion] = []
    let lists: [(name: String, match: Double)] = [("recommendations", 1), ("similar", 0.4)]
    for list in lists {
      for item in data.dict(list.name)?.array("results") ?? [] {
        guard let media = normalize(item, index: nil)?.media else { continue }
        let dates = [item.string("release_date"), item.string("first_air_date")].compactMap { $0 }.filter { !$0.isEmpty }
        suggestions.append(TMDBSuggestion(
          media: media,
          type: media.tmdbType ?? type,
          vote: item.double("vote_average") ?? 0,
          votes: item.double("vote_count") ?? 0,
          released: dates.first ?? "",
          language: item.string("original_language") ?? "",
          match: list.match
        ))
      }
    }
    await DiskCache.shared.set(cacheKey, suggestions, ttl: 3 * 24 * 3600)
    return suggestions
  }
}
