import Foundation

// Port of common/modules/people/seen.js and of getPeople / getPerson of common/modules/tmdb.js: cast and crew of a title,
// and the page of a person with what the user has already seen (UI/Browse/PersonView.swift). Rules in PeopleLogic.swift.

extension TMDBService {
  /// Directors, creators, cast and writers of a title (an anime too, through its TMDB id), for the "Cast & Crew" list.
  func people(of media: Media) async -> [TitlePerson] {
    var found: (id: Int, type: TMDBType)?
    if media.source == .tmdb {
      if let id = media.tmdbId { found = (id: id, type: media.tmdbType ?? (media.format == .movie ? .movie : .tv)) }
    } else if let anilistId = media.anilistId, let entry = await AnimeMappingsService.shared.tmdbInfo(anilistId: anilistId),
              let id = entry.tmdbId, let type = entry.tmdbType {
      found = (id: id, type: type)
    }
    guard let title = found else { return [] }
    let cacheKey = "tmdb.people.\(title.type.rawValue).\(title.id)"
    if let cached = await DiskCache.shared.get(cacheKey, as: [TitlePerson].self, allowExpired: !ServiceNetworkMonitor.shared.isOnline) { return cached }
    let path = title.type == .movie ? "/movie/\(title.id)/credits" : "/tv/\(title.id)"
    let params: [String: String] = title.type == .movie ? [:] : ["append_to_response": "aggregate_credits"]
    guard let data = try? await get(path, params: params) else {
      return await DiskCache.shared.get(cacheKey, as: [TitlePerson].self, allowExpired: true) ?? []
    }
    let people = PeopleLogic.people(data, type: title.type)
    await DiskCache.shared.set(cacheKey, people, ttl: 7 * 24 * 3600)
    return people
  }

  /// A person with their filmography, nil when TMDB does not answer.
  func person(id: Int) async -> PersonDetails? {
    let cacheKey = "tmdb.person.\(id)"
    if let cached = await DiskCache.shared.get(cacheKey, as: PersonDetails.self, allowExpired: !ServiceNetworkMonitor.shared.isOnline) { return cached }
    guard let data = try? await get("/person/\(id)", params: ["append_to_response": "combined_credits"]), let name = data.string("name") else {
      return await DiskCache.shared.get(cacheKey, as: PersonDetails.self, allowExpired: true)
    }
    var person = PersonDetails(id: id, name: name)
    person.biography = data.string("biography") ?? ""
    person.birthday = data.string("birthday")
    person.deathday = data.string("deathday")
    person.birthplace = data.string("place_of_birth")
    person.department = data.string("known_for_department") ?? ""
    person.image = data.string("profile_path")
    person.credits = PeopleLogic.filmography(data.dict("combined_credits") ?? [:]) { self.normalize($0, index: nil)?.media }
    // New titles get announced.
    await DiskCache.shared.set(cacheKey, person, ttl: TimeInterval(Int.random(in: 3...7) * 24 * 3600))
    return person
  }
}

enum PeopleService {
  /// Already seen: the library says it for movies and series, the AniList or MyAnimeList list for anime.
  @MainActor
  static func isSeen(_ credit: PersonCredit, index: AnimapIndex) -> Bool {
    let status: ListStatus?
    if let anilistId = index.tmdbToAnilist[credit.key] {
      status = ServiceListOverlay.item(anilistId: anilistId, malId: index.byAnilist[String(anilistId)]?.malId)?.status
    } else {
      status = LibraryStore.shared.entries[credit.key]?.status
    }
    return status == .completed || status == .repeating
  }

  /// The medias of titles of a filmography, by credit key. The ones AniList has come from it: the card and the details
  /// show the anime, with its list entry.
  static func medias(_ credits: [PersonCredit], index: AnimapIndex) async -> [String: Media] {
    var animes: [String: Int] = [:]
    for credit in credits {
      if let id = index.tmdbToAnilist[credit.key] { animes[credit.key] = id }
    }
    var byId: [Int: Media] = [:]
    if !animes.isEmpty {
      var variables = AniListVariables()
      variables.sort = nil
      variables.id = Array(Set(animes.values)).sorted()
      for media in (try? await AniListService.shared.searchAllIDs(variables)) ?? [] {
        if let id = media.anilistId { byId[id] = media }
      }
    }
    var found: [String: Media] = [:]
    var others: [PersonCredit] = []
    for credit in credits {
      if let id = animes[credit.key], let anime = byId[id] {
        found[credit.key] = anime
      } else {
        others.append(credit)
      }
    }
    for (credit, media) in zip(others, MediaStore.shared.ingest(others.map { $0.media }, overwrite: false)) {
      found[credit.key] = media
    }
    return found
  }
}
