import Foundation

// Port of common/modules/people/logic.js: cast and crew of a title, and the filmography of a person, from TMDB. Pure
// rules; the requests are in PeopleService.swift.

/// A card of the "Cast & Crew" list.
struct TitlePerson: Codable, Hashable, Identifiable {
  var id: Int
  var name: String
  var role: String
  /// TMDB path of the photo.
  var image: String?
}

enum CreditGroup: String, Codable, Hashable, CaseIterable, Identifiable {
  case cast, directing, writing, production, crew, appearances = "self"

  var id: String { rawValue }

  var label: String {
    switch self {
    case .cast: return "Acting"
    case .directing: return "Directing"
    case .writing: return "Writing"
    case .production: return "Production"
    case .crew: return "Crew"
    case .appearances: return "Appearances"
    }
  }
}

enum CreditSort: String, Hashable, CaseIterable, Identifiable {
  case popular, newest, oldest, rated

  var id: String { rawValue }

  var label: String {
    switch self {
    case .popular: return "Most Popular"
    case .newest: return "Newest"
    case .oldest: return "Oldest"
    case .rated: return "Best Rated"
    }
  }
}

struct CreditGroupCount: Hashable, Identifiable {
  var id: CreditGroup { group }
  var group: CreditGroup
  var count: Int
}

/// A title of a filmography, once per group.
struct PersonCredit: Codable, Hashable, Identifiable {
  var id: String { "\(group.rawValue):\(key)" }
  /// "movie-<tmdb id>" or "tv-<tmdb id>", the key of the library.
  var key: String
  var group: CreditGroup
  var type: TMDBType
  /// Characters, or jobs.
  var roles: [String]
  /// YYYY-MM-DD, "" when unknown.
  var date: String
  var vote: Double
  var votes: Double
  var media: Media
}

/// A person with their filmography.
struct PersonDetails: Codable, Hashable {
  var id: Int
  var name: String
  var biography: String = ""
  var birthday: String?
  var deathday: String?
  var birthplace: String?
  /// TMDB known_for_department.
  var department: String = ""
  var image: String?
  var credits: [PersonCredit] = []
}

enum PeopleLogic {
  private static let castLimit = 30
  private static let writingJobs: Set<String> = ["Screenplay", "Writer", "Story", "Teleplay"]

  private static func matches(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// "Cobb (voice)" → "Cobb".
  static func character(_ text: String?) -> String {
    (text ?? "")
      .replacingOccurrences(of: "\\s*\\((?:voice|uncredited|archive footage|singing voice)[^)]*\\)", with: "", options: [.regularExpression, .caseInsensitive])
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private struct Roles {
    var id: Int
    var name: String
    var roles: [String]
    var image: String?
  }

  /// The people of a title: creators and directors, then the cast, then the writers. Once each, with every role.
  /// `data`: TMDB `/movie/{id}/credits`, or `/tv/{id}` with `aggregate_credits`.
  static func people(_ data: [String: Any], type: TMDBType) -> [TitlePerson] {
    var order: [Int] = []
    var people: [Int: Roles] = [:]
    func add(_ person: [String: Any], _ role: String) {
      guard let id = person.int("id"), let name = person.string("name"), !name.isEmpty else { return }
      guard var known = people[id] else {
        order.append(id)
        people[id] = Roles(id: id, name: name, roles: role.isEmpty ? [] : [role], image: person.string("profile_path"))
        return
      }
      if role.isEmpty || known.roles.contains(role) { return }
      known.roles.append(role)
      people[id] = known
    }
    func inOrder(_ cast: [[String: Any]]) -> [[String: Any]] {
      let sorted = cast.sorted { ($0.int("order") ?? Int.max) < ($1.int("order") ?? Int.max) }
      return Array(sorted.prefix(castLimit))
    }
    if type == .movie {
      let crew = data.array("crew")
      for person in crew.filter({ $0.string("job") == "Director" }).prefix(3) { add(person, "Director") }
      for person in inOrder(data.array("cast")) { add(person, character(person.string("character"))) }
      let writing = crew.filter { writingJobs.contains($0.string("job") ?? "") }
      var writers: [Int] = []
      for person in writing {
        if let id = person.int("id"), !writers.contains(id) { writers.append(id) }
      }
      let first = Set(writers.prefix(4))
      for person in writing where first.contains(person.int("id") ?? 0) { add(person, "Writer") }
    } else {
      let credits = data.dict("aggregate_credits") ?? [:]
      for person in data.array("created_by") { add(person, "Creator") }
      // Nearly every episode has its own director: only the one of the series, or of most of it.
      let episodes = data.int("number_of_episodes") ?? 0
      var directors: [(person: [String: Any], main: Bool, count: Int)] = []
      for person in credits.array("crew") {
        for job in person.array("jobs") {
          let name = job.string("job")
          guard name == "Series Director" || name == "Director" else { continue }
          let main = name == "Series Director"
          let count = job.int("episode_count") ?? 0
          if main || count * 2 > episodes { directors.append((person: person, main: main, count: count)) }
        }
      }
      directors.sort { lhs, rhs in
        lhs.main != rhs.main ? lhs.main : lhs.count > rhs.count
      }
      for director in directors.prefix(2) { add(director.person, "Director") }
      for person in inOrder(credits.array("cast")) { add(person, character(person.array("roles").first?.string("character"))) }
    }
    return order.compactMap { id in
      people[id].map { TitlePerson(id: $0.id, name: $0.name, role: $0.roles.joined(separator: ", "), image: $0.image) }
    }
  }

  private static let departments: [String: CreditGroup] = ["Directing": .directing, "Writing": .writing, "Creator": .writing, "Production": .production]
  /// News, Talk.
  private static let talkGenres: Set<Int> = [10763, 10767]

  /// Where a credit goes. "Directing" also has the assistants on TMDB: they are part of the crew.
  private static func group(_ item: [String: Any], acting: Bool) -> CreditGroup {
    if acting {
      if matches(item.string("character") ?? "", "^(self|himself|herself|themselves)\\b") { return .appearances }
      return ServiceJSON.ints(item, "genre_ids").contains { talkGenres.contains($0) } ? .appearances : .cast
    }
    let department = item.string("department") ?? ""
    if department == "Directing" {
      let job = item.string("job") ?? ""
      if !matches(job, "director") || matches(job, "assistant|second unit") { return .crew }
    }
    return departments[department] ?? .crew
  }

  /// `credits`: TMDB `combined_credits`. `normalize`: the media of a TMDB title.
  static func filmography(_ credits: [String: Any], normalize: ([String: Any]) -> Media?) -> [PersonCredit] {
    var order: [String] = []
    var found: [String: PersonCredit] = [:]
    func add(_ item: [String: Any], acting: Bool) {
      guard let id = item.int("id"), let type = TMDBType(rawValue: item.string("media_type") ?? "") else { return }
      let key = LibraryLogic.key(id, type)
      let group = Self.group(item, acting: acting)
      let role = acting ? character(item.string("character")) : (item.string("job") ?? "")
      let place = "\(group.rawValue):\(key)"
      if var credit = found[place] {
        if role.isEmpty || credit.roles.contains(role) { return }
        credit.roles.append(role)
        found[place] = credit
        return
      }
      guard let media = normalize(item) else { return }
      let dates = [item.string("release_date"), item.string("first_air_date")].compactMap { $0 }.filter { !$0.isEmpty }
      order.append(place)
      found[place] = PersonCredit(
        key: key,
        group: group,
        type: type,
        roles: role.isEmpty ? [] : [role],
        date: dates.first ?? "",
        vote: item.double("vote_average") ?? 0,
        votes: item.double("vote_count") ?? 0,
        media: media
      )
    }
    for item in credits.array("cast") { add(item, acting: true) }
    for item in credits.array("crew") { add(item, acting: false) }
    return order.compactMap { found[$0] }
  }

  /// The groups with titles, the one the person is known for first.
  static func groups(_ credits: [PersonCredit], department: String) -> [CreditGroupCount] {
    let main = department == "Acting" ? CreditGroup.cast : (departments[department] ?? .crew)
    var counts: [CreditGroup: Int] = [:]
    for credit in credits { counts[credit.group, default: 0] += 1 }
    let used = CreditGroup.allCases.filter { (counts[$0] ?? 0) > 0 }
    let ordered = used.filter { $0 == main } + used.filter { $0 != main }
    return ordered.map { CreditGroupCount(group: $0, count: counts[$0] ?? 0) }
  }

  /// Titles without a date are announced ones: the most recent.
  private static func time(_ credit: PersonCredit) -> String {
    credit.date.isEmpty ? "9999" : credit.date
  }

  /// The average of a few votes says little: it starts from 6.
  private static func rating(_ credit: PersonCredit) -> Double {
    (credit.vote * credit.votes + 6 * 200) / (credit.votes + 200)
  }

  static func sorted(_ credits: [PersonCredit], by sort: CreditSort) -> [PersonCredit] {
    credits.sorted { lhs, rhs in
      let left = time(lhs)
      let right = time(rhs)
      switch sort {
      case .popular:
        if lhs.votes != rhs.votes { return lhs.votes > rhs.votes }
        if left != right { return left > right }
      case .newest:
        if left != right { return left > right }
      case .oldest:
        if left != right { return left < right }
      case .rated:
        let leftRating = rating(lhs)
        let rightRating = rating(rhs)
        if leftRating != rightRating { return leftRating > rightRating }
      }
      return lhs.key < rhs.key
    }
  }

  /// The title is out: it can have been seen.
  static func isReleased(_ credit: PersonCredit, today: String) -> Bool {
    !credit.date.isEmpty && credit.date <= today
  }

  /// Whole years between two days (YYYY-MM-DD), nil when one is missing or partial.
  static func yearsBetween(_ from: String?, _ to: String?) -> Int? {
    let day = "^\\d{4}-\\d\\d-\\d\\d$"
    guard let from, let to, matches(from, day), matches(to, day) else { return nil }
    guard let first = Int(from.prefix(4)), let last = Int(to.prefix(4)) else { return nil }
    return String(to.suffix(5)) < String(from.suffix(5)) ? last - first - 1 : last - first
  }

  private static let monthNames = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

  /// "July 30, 1970"; the text itself when it is not a whole day.
  private static func dayText(_ day: String) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3, (1...12).contains(parts[1]) else { return day }
    return "\(monthNames[parts[1] - 1]) \(parts[2]), \(parts[0])"
  }

  /// What is known of the life of a person, a line each.
  static func facts(_ person: PersonDetails, today: String) -> [String] {
    let birthday = person.birthday ?? ""
    let deathday = person.deathday ?? ""
    let age = yearsBetween(birthday, deathday.isEmpty ? today : deathday)
    var facts: [String] = []
    if !birthday.isEmpty && !deathday.isEmpty {
      facts.append("\(dayText(birthday)) - \(dayText(deathday))" + (age.map { " (aged \($0))" } ?? ""))
    } else if !birthday.isEmpty {
      facts.append("Born \(dayText(birthday))" + (age.map { " (\($0) years old)" } ?? ""))
    } else if !deathday.isEmpty {
      facts.append("Died \(dayText(deathday))")
    }
    if let place = person.birthplace, !place.isEmpty { facts.append(place) }
    return facts
  }
}
