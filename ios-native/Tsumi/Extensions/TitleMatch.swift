import Foundation

/// Strict title comparison for the backup extensions, whose result nobody checks: the same title or nothing. Another
/// season, a sequel or a film of the series is refused ("Naruto" is not "Naruto Shippuden").
enum TitleMatch {
  /// Words of the release, not of the title.
  private static let noise: Set<String> = ["vostfr", "vost", "vf", "vo", "sub", "subbed", "dub", "dubbed", "tv", "uncensored", "multi", "hd", "streaming", "french"]

  static func matches(_ result: String, titles: [String]) -> Bool {
    let words = canonical(result)
    guard !words.isEmpty else { return false }
    return titles.contains { canonical($0) == words }
  }

  static func canonical(_ title: String) -> [String] {
    let folded = title.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en")).lowercased()
      .replacingOccurrences(of: "['\u{2019}`]", with: "", options: .regularExpression)
      .replacingOccurrences(of: "&", with: " and ")
      // "2nd season", "saison 2", "S2" → "season 2"
      .replacingOccurrences(of: "\\b(\\d+)(st|nd|rd|th|e|eme) (season|saison)\\b", with: "season $1", options: .regularExpression)
      .replacingOccurrences(of: "\\b(saison|season) ?0*(\\d+)\\b", with: "season $2", options: .regularExpression)
      .replacingOccurrences(of: "\\bs0*(\\d+)\\b", with: "season $1", options: .regularExpression)
      // "(2019)"
      .replacingOccurrences(of: "\\((19|20)\\d{2}\\)", with: " ", options: .regularExpression)
    let words = folded.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    let kept = words.filter { !noise.contains($0) }
    return withoutFirstSeason(kept.isEmpty ? words : kept)
  }

  /// "Title season 1" is "Title".
  private static func withoutFirstSeason(_ words: [String]) -> [String] {
    words.count > 2 && words.suffix(2) == ["season", "1"] ? Array(words.dropLast(2)) : words
  }
}
