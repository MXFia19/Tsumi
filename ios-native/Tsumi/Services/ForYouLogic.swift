import Foundation

// Port of common/modules/foryou/logic.js: "For You" rows of Home, suggestions from what the user rated, finished and
// favourited. Pure rules: the titles the user liked are the seeds; TMDB and AniList say what resembles each of them; the
// candidates several seeds lead to, of good repute and in the genres the user rates well, come first. The requests are in
// ForYouService.swift.

/// What the user made of a title: an entry of the library or of the AniList / MyAnimeList list.
struct ForYouOpinion: Hashable {
  /// Library key, or id of the anime on the service of the account.
  var key: String
  var title: String
  var genres: [String] = []
  var status: ListStatus? = nil
  /// 0-10, 0: not rated.
  var score: Double = 0
  var favourite = false
  var progress = 0
  /// Milliseconds, 0 when unknown.
  var updatedAt: Double = 0
}

/// A title the suggestions start from.
struct ForYouSeed: Hashable {
  var key: String
  var title: String
  var weight: Double
}

struct ForYouCandidate: Hashable {
  var key: String
  var genres: [String] = []
  /// 0-10.
  var vote: Double = 0
  var votes: Double = 0
  /// How much the suggestion is worth.
  var match: Double = 1
}

struct ForYouSuggestion: Hashable {
  var key: String
  /// The title that suggested it the most.
  var seed: ForYouSeed
}

enum ForYouLogic {
  private static let day: Double = 24 * 60 * 60 * 1000
  /// Titles the suggestions start from: each one costs a request the first time.
  static let seedLimit = 12
  static let rowLimit = 40
  /// A title liked less than this suggests nothing (it still counts for the genres): 6/10 or less, not started...
  private static let seedMinimum = 0.2

  private static func clamp(_ value: Double, _ minimum: Double, _ maximum: Double) -> Double {
    min(maximum, max(minimum, value))
  }

  /// What the user thinks of a title, from -1 to 1. 0: no idea (Watch Later, not started).
  static func opinion(of item: ForYouOpinion) -> Double {
    var opinion: Double = 0
    if item.score > 0 {
      opinion = clamp((item.score - 5.5) / 4.5, -1, 1)
    } else if item.status == .dropped {
      opinion = -0.6
    } else if item.status == .completed || item.status == .repeating {
      opinion = 0.4
    } else if item.status == .current && item.progress > 0 {
      opinion = 0.3
    }
    return item.favourite ? min(1, max(opinion, 0.5) + 0.3) : opinion
  }

  /// 0-1, always the same for a text: the choice of the seeds changes from one day to the next, not within the day.
  static func chance(_ text: String) -> Double {
    var hash: UInt32 = 2_166_136_261
    for unit in text.utf16 {
      hash = (hash ^ UInt32(unit)) &* 16_777_619
    }
    // The last characters (the day) have to reach every bit.
    hash = (hash ^ (hash >> 15)) &* 2_246_822_507
    hash ^= hash >> 13
    return Double(hash) / 4_294_967_296
  }

  /// The titles to start from: the best liked, the recent ones first. With more of them than the limit, every day draws
  /// slightly different ones, so a long list does not always give the same row. `now`: milliseconds.
  static func seeds(_ items: [ForYouOpinion], now: Double, limit: Int = seedLimit) -> [ForYouSeed] {
    let today = Int(now / day)
    var seeds: [ForYouSeed] = []
    for item in items {
      let opinion = Self.opinion(of: item)
      if opinion < seedMinimum { continue }
      let age: Double = item.updatedAt > 0 ? max(0, now - item.updatedAt) / day : 365
      let recency = 0.55 + 0.45 * exp(-age / 300)
      let draw = 0.85 + 0.3 * chance("\(item.key):\(today)")
      seeds.append(ForYouSeed(key: item.key, title: item.title, weight: opinion * recency * draw))
    }
    let sorted = seeds.sorted { lhs, rhs in
      lhs.weight != rhs.weight ? lhs.weight > rhs.weight : lhs.key < rhs.key
    }
    return Array(sorted.prefix(limit))
  }

  /// TMDB names the genres of shows and movies differently.
  private static let genreNames: [String: [String]] = [
    "Science Fiction": ["Sci-Fi"],
    "Sci-Fi & Fantasy": ["Sci-Fi", "Fantasy"],
    "Action & Adventure": ["Action", "Adventure"],
    "War & Politics": ["War"]
  ]

  private static func genres(_ names: [String]) -> Set<String> {
    Set(names.flatMap { genreNames[$0] ?? [$0] })
  }

  /// How much the user likes each genre, from -1 to 1, the strongest being 1 or -1.
  static func taste(_ items: [ForYouOpinion]) -> [String: Double] {
    var taste: [String: Double] = [:]
    for item in items {
      let opinion = Self.opinion(of: item)
      if opinion == 0 { continue }
      for genre in genres(item.genres) { taste[genre, default: 0] += opinion }
    }
    let strongest = taste.values.map { abs($0) }.max() ?? 0
    return strongest > 0 ? taste.mapValues { $0 / strongest } : [:]
  }

  /// A few votes say little: the average starts from 6.5 and moves with the votes.
  private static func quality(_ candidate: ForYouCandidate) -> Double {
    let average = (candidate.vote * candidate.votes + 6.5 * 100) / (candidate.votes + 100)
    return clamp(0.25 + (average - 5.5) * 0.35, 0.1, 1.4)
  }

  private struct Found {
    var candidate: ForYouCandidate
    var points: Double
    var best: Double
    var seed: ForYouSeed
  }

  /// Ranks what the seeds lead to. A title several seeds suggest adds up, and no seed fills the row on its own: each
  /// title it already gave makes its next ones count less. `excluded`: titles the user already has in a list.
  static func rank(
    _ groups: [(seed: ForYouSeed, candidates: [ForYouCandidate])],
    taste: [String: Double] = [:],
    limit: Int = rowLimit,
    excluded: (String) -> Bool = { _ in false }
  ) -> [ForYouSuggestion] {
    var order: [String] = []
    var found: [String: Found] = [:]
    for (seed, candidates) in groups {
      var seen = Set<String>()
      for candidate in candidates {
        if seen.contains(candidate.key) || candidate.key == seed.key || excluded(candidate.key) { continue }
        let points = seed.weight * candidate.match / (1 + Double(seen.count) / 10)
        seen.insert(candidate.key)
        guard var entry = found[candidate.key] else {
          order.append(candidate.key)
          found[candidate.key] = Found(candidate: candidate, points: points, best: points, seed: seed)
          continue
        }
        entry.points += points
        if points > entry.best {
          entry.best = points
          entry.seed = seed
        }
        found[candidate.key] = entry
      }
    }
    var rest: [(key: String, seed: ForYouSeed, value: Double)] = []
    for key in order {
      guard let entry = found[key] else { continue }
      let names = genres(entry.candidate.genres)
      var affinity: Double = 0
      for name in names { affinity += taste[name] ?? 0 }
      if !names.isEmpty { affinity /= Double(names.count) }
      rest.append((key: key, seed: entry.seed, value: entry.points * quality(entry.candidate) * (1 + 0.5 * affinity)))
    }
    var given: [String: Int] = [:]
    var suggestions: [ForYouSuggestion] = []
    while !rest.isEmpty && suggestions.count < limit {
      var best = 0
      var bestValue: Double = -1
      for (index, item) in rest.enumerated() {
        let left = item.value * pow(0.7, Double(given[item.seed.key] ?? 0))
        if left > bestValue {
          best = index
          bestValue = left
        }
      }
      let chosen = rest.remove(at: best)
      given[chosen.seed.key, default: 0] += 1
      suggestions.append(ForYouSuggestion(key: chosen.key, seed: chosen.seed))
    }
    return suggestions
  }
}
