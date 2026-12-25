import Foundation
import Network
import Observation

// Shared helpers of the data/services layer (rate limiting, locks, dates, fuzzy text matching,
// network status, toasts). Mirrors small utilities of common/modules/util.js and networking.js.

// MARK: - Errors

enum ServiceError: LocalizedError {
  case offline
  case notAuthorized
  case api(String)
  case rateLimited
  case invalidResponse
  case cancelled

  var errorDescription: String? {
    switch self {
    case .offline: return "The network is offline."
    case .notAuthorized: return "You need to be logged in to do this."
    case .api(let message): return message
    case .rateLimited: return "Too many requests, try again in a minute."
    case .invalidResponse: return "Invalid server response."
    case .cancelled: return "The operation was cancelled."
    }
  }
}

// MARK: - Lock

/// Small thread-safe box (NSLock.withLock is usable from async code).
final class ServiceLocked<Value>: @unchecked Sendable {
  private var value: Value
  private let lock = NSLock()

  init(_ value: Value) {
    self.value = value
  }

  func get() -> Value {
    lock.withLock { value }
  }

  func set(_ newValue: Value) {
    lock.withLock { value = newValue }
  }

  @discardableResult
  func update<Result>(_ body: (inout Value) -> Result) -> Result {
    lock.withLock { body(&value) }
  }
}

// MARK: - Rate limiter (Bottleneck equivalent: reservoir per interval + minimum spacing)

actor ServiceRateLimiter {
  private var capacity: Int
  private let interval: TimeInterval
  private let minSpacing: TimeInterval
  /// Requests of each window left to the urgent ones (a third of the window at most): background requests (home
  /// sections, schedule, details) stop before them, so a list change never waits for the next window.
  private let urgentReserve: Int
  private var tokens: Int
  private var windowStart: Date = Date()
  private var nextSlot: Date = .distantPast
  private var pausedUntil: Date = .distantPast
  /// Urgent requests waiting for a slot: they get it before the background ones.
  private var urgentWaiting = 0

  init(capacity: Int, interval: TimeInterval, minSpacing: TimeInterval, urgentReserve: Int = 0) {
    self.capacity = capacity
    self.interval = interval
    self.minSpacing = minSpacing
    self.urgentReserve = urgentReserve
    self.tokens = capacity
  }

  /// Waits until a request may be sent. `urgent`: a request the user waits for (a list change): it goes before the
  /// waiting background requests and may use the reserve. Throws when the task is cancelled: a request nobody waits for
  /// any more must neither spin until the pause ends nor use up a slot.
  ///
  /// About `urgent`: A status change used to wait in line behind dozens of
  /// queries, a minute or more once AniList's quota (30 a minute when degraded) was used up.
  func acquire(urgent: Bool = false) async throws {
    if urgent { urgentWaiting += 1 }
    defer { if urgent { urgentWaiting -= 1 } }
    while true {
      try Task.checkCancellation()
      let now = Date()
      if now.timeIntervalSince(windowStart) >= interval {
        tokens = capacity
        windowStart = now
      }
      let reserve = urgent ? 0 : min(urgentReserve, capacity / 3)
      var wait: TimeInterval = 0
      if pausedUntil > now {
        wait = pausedUntil.timeIntervalSince(now)
      } else if tokens <= reserve {
        wait = interval - now.timeIntervalSince(windowStart)
      } else if !urgent && urgentWaiting > 0 {
        // The next slot is an urgent request's.
        wait = max(minSpacing, 0.05)
      } else if nextSlot > now {
        wait = nextSlot.timeIntervalSince(now)
      }
      if wait <= 0 {
        tokens -= 1
        nextSlot = now.addingTimeInterval(minSpacing)
        return
      }
      let nanos = UInt64(max(wait, 0.01) * 1_000_000_000)
      try await Task.sleep(nanoseconds: nanos)
    }
  }

  /// Blocks every request for `seconds` (429 Retry-After handling).
  func pause(for seconds: TimeInterval) {
    let until = Date().addingTimeInterval(seconds)
    if until > pausedUntil { pausedUntil = until }
  }

  /// Quota reported by the server (X-RateLimit-Limit / X-RateLimit-Remaining / X-RateLimit-Reset): the reservoir
  /// follows the real limit (AniList lowers it from 90 to 30 a minute when degraded), never spends more than the
  /// server says is left (other requests of the same IP count too), and waits for the reset once it is used up.
  func observe(limit: Int?, remaining: Int?, resetAt: Date?) {
    if let limit, limit > 0, limit != capacity {
      capacity = limit
      tokens = min(tokens, limit)
    }
    guard let remaining else { return }
    if remaining <= 0 {
      let now = Date()
      var until = resetAt ?? now.addingTimeInterval(interval)
      // A reset in the past (clock skew) or absurdly far: one window.
      if until <= now || until.timeIntervalSince(now) > interval * 2 { until = now.addingTimeInterval(interval) }
      if until > pausedUntil { pausedUntil = until }
    } else if remaining < tokens {
      tokens = remaining
    }
  }
}

// MARK: - In-flight request de-duplication (cache.js #pending / concurrentRequests maps)

/// Type-erased result box (Task results must be Sendable).
final class ServiceAnyBox: @unchecked Sendable {
  let value: Any

  init(_ value: Any) {
    self.value = value
  }
}

actor ServiceInflight {
  private var tasks: [String: Task<ServiceAnyBox, Error>] = [:]

  func run<T>(_ key: String, _ work: @escaping () async throws -> T) async throws -> T {
    if let existing = tasks[key] {
      let box = try await existing.value
      if let typed = box.value as? T { return typed }
    }
    let task = Task<ServiceAnyBox, Error> {
      let result: T = try await work()
      return ServiceAnyBox(result)
    }
    tasks[key] = task
    defer { tasks[key] = nil }
    let box = try await task.value
    guard let typed = box.value as? T else { throw ServiceError.invalidResponse }
    return typed
  }
}

// MARK: - Fuzzy dates (AniList FuzzyDate)

struct FuzzyDate: Codable, Hashable {
  var year: Int?
  var month: Int?
  var day: Int?

  var isComplete: Bool { year != nil && month != nil && day != nil }
  var isEmpty: Bool { year == nil && month == nil && day == nil }
  var sortValue: Int { (year ?? 0) * 10000 + (month ?? 0) * 100 + (day ?? 0) }

  var date: Date? {
    guard let year else { return nil }
    var components = DateComponents()
    components.year = year
    components.month = month ?? 1
    components.day = day ?? 1
    return Calendar(identifier: .gregorian).date(from: components)
  }

  /// "YYYY-MM-DD" when complete (MyAnimeList start_date / finish_date format).
  var isoDay: String? {
    guard let year, let month, let day else { return nil }
    return String(format: "%04d-%02d-%02d", year, month, day)
  }

  /// FuzzyDateInput for GraphQL mutations.
  var graphQL: [String: Any] {
    var result: [String: Any] = [:]
    if let year { result["year"] = year }
    if let month { result["month"] = month }
    if let day { result["day"] = day }
    return result
  }

  static func from(_ date: Date) -> FuzzyDate {
    let components = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return FuzzyDate(year: components.year, month: components.month, day: components.day)
  }

  static func parse(_ dict: [String: Any]?) -> FuzzyDate? {
    guard let dict else { return nil }
    let value = FuzzyDate(year: dict.int("year"), month: dict.int("month"), day: dict.int("day"))
    return value.isEmpty ? nil : value
  }

  /// Parses "YYYY-MM-DD" (or a longer ISO string).
  static func parse(isoDay: String?) -> FuzzyDate? {
    guard let isoDay, isoDay.count >= 4 else { return nil }
    let parts = isoDay.prefix(10).split(separator: "-").map { Int($0) }
    let year = parts.count > 0 ? parts[0] : nil
    let month = parts.count > 1 ? parts[1] : nil
    let day = parts.count > 2 ? parts[2] : nil
    let value = FuzzyDate(year: year, month: month, day: day)
    return value.isEmpty ? nil : value
  }
}

// MARK: - Dates

enum ServiceDates {
  /// Gregorian calendar in the device time zone. API years and months (AniList seasonYear, TMDB dates, fuzzy dates)
  /// are Gregorian: `Calendar.current` can be Buddhist (year 2569) or Japanese (year 8) on some devices.
  static var gregorian: Calendar {
    Calendar(identifier: .gregorian)
  }

  private static let isoPlain: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter
  }()

  private static let isoFractional: ISO8601DateFormatter = {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter
  }()

  private static let dayFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }()

  private static let localDateTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return formatter
  }()

  private static let longFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US")
    formatter.dateFormat = "EEEE, MMM dd, yyyy, hh:mm a"
    return formatter
  }()

  /// Epoch seconds (or milliseconds when the value is huge).
  static func epoch(_ value: Double) -> Date {
    value > 10_000_000_000 ? Date(timeIntervalSince1970: value / 1000) : Date(timeIntervalSince1970: value)
  }

  /// Parses epoch numbers, ISO 8601 strings, "YYYY-MM-DD" (local midnight) and local date-times.
  static func parse(_ value: Any?) -> Date? {
    if let number = value as? Int { return epoch(Double(number)) }
    if let number = value as? Double { return epoch(number) }
    guard let string = value as? String, !string.isEmpty else { return nil }
    if let date = isoPlain.date(from: string) { return date }
    if let date = isoFractional.date(from: string) { return date }
    if string.count == 10, let date = dayFormatter.date(from: string) { return date }
    if let date = localDateTimeFormatter.date(from: String(string.prefix(19))) { return date }
    return nil
  }

  /// `new Date(`${day}T23:59:59`)` of tmdb.js (local end of day).
  static func endOfDay(_ isoDay: String) -> Date? {
    if isoDay.contains("T") { return parse(isoDay) }
    return localDateTimeFormatter.date(from: String(isoDay.prefix(10)) + "T23:59:59")
  }

  static func dayString(_ date: Date) -> String {
    dayFormatter.string(from: date)
  }

  /// toLocaleString('en-US', { weekday: 'long', year, month: 'short', day: '2-digit', hour, minute, hour12 })
  static func longString(_ date: Date) -> String {
    longFormatter.string(from: date)
  }
}

// MARK: - Seasons (anilist.js currentSeason / currentYear)

enum AnimeSeasonClock {
  static let ordered: [MediaSeason] = [.winter, .spring, .summer, .fall]

  static var currentSeason: MediaSeason {
    let month = ServiceDates.gregorian.component(.month, from: Date()) - 1
    let index = Int((Double(month) / 12.0 * 4.0).rounded(.down)) % 4
    return ordered[index]
  }

  static var currentYear: Int {
    ServiceDates.gregorian.component(.year, from: Date())
  }

  /// Season after the current one (Anime - Upcoming Next Season).
  static var nextSeason: (season: MediaSeason, year: Int) {
    let current = currentSeason
    let index = ordered.firstIndex(of: current) ?? 0
    let next = ordered[(index + 1) % ordered.count]
    return (next, currentYear + (current == .fall ? 1 : 0))
  }
}

// MARK: - JSON helpers (namespaced to avoid clashing with other extensions)

enum ServiceJSON {
  static func strings(_ dict: [String: Any]?, _ key: String) -> [String] {
    guard let raw = dict?[key] as? [Any] else { return [] }
    return raw.compactMap { $0 as? String }
  }

  static func ints(_ dict: [String: Any]?, _ key: String) -> [Int] {
    guard let raw = dict?[key] as? [Any] else { return [] }
    return raw.compactMap { value -> Int? in
      if let int = value as? Int { return int }
      if let double = value as? Double { return Int(double) }
      if let string = value as? String { return Int(string) }
      return nil
    }
  }

  static func object(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  /// First GraphQL / REST error message of a response, if any.
  static func errorMessage(_ json: [String: Any]?) -> String? {
    guard let json else { return nil }
    if let errors = json["errors"] as? [[String: Any]], let first = errors.first {
      return first.string("message") ?? first.string("title") ?? "Request failed"
    }
    if let error = json["error"] as? String { return error }
    return nil
  }

  /// application/x-www-form-urlencoded body.
  static func formBody(_ values: [String: String]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    let pairs = values.keys.sorted().map { key -> String in
      let name = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
      let value = (values[key] ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
      return name + "=" + value
    }
    return Data(pairs.joined(separator: "&").utf8)
  }

  /// Stable cache key for any Encodable value.
  static func cacheKey<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(value), let string = String(data: data, encoding: .utf8) else { return UUID().uuidString }
    return string
  }
}

/// Lossy decoding helpers for loosely typed third party JSON (ani.zip, kitsu, feeds).
extension KeyedDecodingContainer {
  func svcLossyInt(_ key: Key) -> Int? {
    if let value = try? decodeIfPresent(Int.self, forKey: key) { return value }
    if let value = try? decodeIfPresent(Double.self, forKey: key) { return Int(exactly: value.rounded(.towardZero)) }
    if let value = try? decodeIfPresent(String.self, forKey: key) { return Int(value) ?? Double(value).flatMap { Int(exactly: $0.rounded(.towardZero)) } }
    return nil
  }

  func svcLossyDouble(_ key: Key) -> Double? {
    if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
    if let value = try? decodeIfPresent(String.self, forKey: key) { return Double(value).flatMap { $0.isFinite ? $0 : nil } }
    return nil
  }

  func svcLossyString(_ key: Key) -> String? {
    if let value = try? decodeIfPresent(String.self, forKey: key) { return value }
    if let value = try? decodeIfPresent(Int.self, forKey: key) { return String(value) }
    if let value = try? decodeIfPresent(Double.self, forKey: key) { return String(value) }
    return nil
  }

  func svcLossyBool(_ key: Key) -> Bool? {
    if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
    if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
    return nil
  }

  /// Tolerant decoding of the stored models (media store, lists, accounts): nil when the key is missing or its value
  /// unreadable, so a field added or changed by another version never fails the whole object.
  func svcValue<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
    guard let value = try? decodeIfPresent(type, forKey: key) else { return nil }
    return value
  }

  /// Array whose unreadable elements are dropped; empty when the key is missing or not an array.
  func svcArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
    guard let items = try? decodeIfPresent([SettingsLossyItem<T>].self, forKey: key) else { return [] }
    return items.compactMap { $0.value }
  }
}

// MARK: - Text (util.js matchKeys / matchPhrase / countdown / since, js-levenshtein)

enum ServiceText {
  static func levenshtein(_ lhs: String, _ rhs: String) -> Int {
    let source = Array(lhs)
    let target = Array(rhs)
    if source.isEmpty { return target.count }
    if target.isEmpty { return source.count }
    var previous = Array(0...target.count)
    var current = [Int](repeating: 0, count: target.count + 1)
    for i in 1...source.count {
      current[0] = i
      for j in 1...target.count {
        let cost = source[i - 1] == target[j - 1] ? 0 : 1
        current[j] = Swift.min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
      }
      swap(&previous, &current)
    }
    return previous[target.count]
  }

  private static let numberWords: [Int: String] = [
    1: "One", 2: "Two", 3: "Three", 4: "Four", 5: "Five", 6: "Six", 7: "Seven", 8: "Eight", 9: "Nine", 10: "Ten",
    11: "Eleven", 12: "Twelve", 13: "Thirteen", 14: "Fourteen", 15: "Fifteen", 16: "Sixteen", 17: "Seventeen",
    18: "Eighteen", 19: "Nineteen", 20: "Twenty"
  ]

  private static let hyphenRegex = try? NSRegularExpression(pattern: "(\\w)-(\\w)")
  private static let symbolRegex = try? NSRegularExpression(pattern: "[^\\p{L}\\p{N}\\p{Zs}\\p{Pd}]")
  private static let seasonRegex = try? NSRegularExpression(pattern: "Season (\\d{1,2})", options: [.caseInsensitive])

  private static func replace(_ regex: NSRegularExpression?, in text: String, with template: String) -> String {
    guard let regex else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
  }

  /// cleanText of util.js, lowercased.
  static func clean(_ text: String) -> String {
    var value = replace(hyphenRegex, in: text, with: "$1 $2")
    value = replace(symbolRegex, in: value, with: "")
    if let regex = seasonRegex {
      let nsValue = value as NSString
      let matches = regex.matches(in: value, range: NSRange(location: 0, length: nsValue.length))
      var result = value
      for match in matches.reversed() {
        let number = Int(nsValue.substring(with: match.range(at: 1))) ?? 0
        if let word = numberWords[number], let range = Range(match.range, in: result) {
          result.replaceSubrange(range, with: "Season \(word)")
        }
      }
      value = result
    }
    return value.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Approximate Fuse.js matching: substring, or best window Levenshtein ratio under `threshold`.
  static func fuzzyContains(_ haystack: String, _ needle: String, threshold: Double) -> Bool {
    if needle.isEmpty { return true }
    if haystack.isEmpty { return false }
    if haystack.contains(needle) { return true }
    let hay = Array(haystack)
    let pattern = Array(needle)
    let allowed = Int((Double(pattern.count) * threshold).rounded(.down))
    if allowed <= 0 { return false }
    if hay.count <= pattern.count {
      return levenshtein(haystack, needle) <= allowed
    }
    var best = Int.max
    let lengths = [pattern.count, pattern.count - 1, pattern.count + 1].filter { $0 > 0 && $0 <= hay.count }
    for length in lengths {
      var start = 0
      while start + length <= hay.count {
        let window = String(hay[start..<(start + length)])
        best = Swift.min(best, levenshtein(window, needle))
        if best == 0 { return true }
        start += 1
      }
    }
    return best <= allowed
  }

  /// matchKeys: true when `phrase` is empty or loosely matches one of the candidate strings.
  static func matchKeys(_ candidates: [String], phrase: String?, threshold: Double = 0.4) -> Bool {
    guard let phrase, !phrase.isEmpty else { return true }
    let cleanedPhrase = clean(phrase)
    if cleanedPhrase.isEmpty { return true }
    for candidate in candidates {
      let cleaned = clean(candidate)
      if cleaned.isEmpty { continue }
      if fuzzyContains(cleaned, cleanedPhrase, threshold: threshold) { return true }
      if fuzzyContains(cleanedPhrase, cleaned, threshold: threshold) { return true }
    }
    return false
  }

  /// matchPhrase (non strict): inclusion, or one word within `threshold` edits.
  static func matchPhrase(_ search: String?, _ phrases: [String], threshold: Int) -> Bool {
    guard let search, !search.isEmpty else { return false }
    let normalized = clean(search)
    for phrase in phrases where !phrase.isEmpty {
      let target = clean(phrase)
      if target.isEmpty { continue }
      if normalized.contains(target) { return true }
      for word in normalized.split(whereSeparator: { $0 == " " }) where levenshtein(String(word), target) <= threshold {
        return true
      }
    }
    return false
  }

  /// countdown(seconds) of util.js: "1d 2h 3m".
  static func countdown(_ seconds: TimeInterval) -> String {
    var remaining = Int(abs(seconds).rounded(.down))
    let days = remaining / 86400
    remaining -= days * 86400
    let hours = remaining / 3600
    remaining -= hours * 3600
    let minutes = remaining / 60
    var parts: [String] = []
    if days > 0 { parts.append("\(days)d") }
    if days > 0 || hours > 0 { parts.append("\(hours)h") }
    if days > 0 || hours > 0 || minutes > 0 { parts.append("\(minutes)m") }
    if parts.isEmpty { parts.append("1m") }
    return parts.joined(separator: " ")
  }

  /// since(date) of util.js: "in 3 days" / "2 hours ago".
  static func since(_ date: Date) -> String {
    let elapsed = date.timeIntervalSinceNow
    let ranges: [(Calendar.Component, Double)] = [
      (.year, 3600 * 24 * 365), (.month, 3600 * 24 * 30), (.weekOfMonth, 3600 * 24 * 7),
      (.day, 3600 * 24), (.hour, 3600), (.minute, 60), (.second, 1)
    ]
    let formatter = RelativeDateTimeFormatter()
    formatter.locale = Locale(identifier: "en_US")
    for (unit, seconds) in ranges where seconds < abs(elapsed) {
      let delta = Int((elapsed / seconds).rounded())
      var components = DateComponents()
      switch unit {
      case .year: components.year = delta
      case .month: components.month = delta
      case .weekOfMonth: components.weekOfMonth = delta
      case .day: components.day = delta
      case .hour: components.hour = delta
      case .minute: components.minute = delta
      default: components.second = delta
      }
      return formatter.localizedString(from: components)
    }
    return formatter.localizedString(fromTimeInterval: 0)
  }

  /// monthDay(date, year) of util.js.
  static func monthDay(_ date: Date, year: Bool) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US")
    if year {
      formatter.dateFormat = "MMMM yyyy"
      return formatter.string(from: date)
    }
    formatter.dateFormat = "MMMM"
    let day = ServiceDates.gregorian.component(.day, from: date)
    let suffix: String
    switch day {
    case 1, 21, 31: suffix = "st"
    case 2, 22: suffix = "nd"
    case 3, 23: suffix = "rd"
    default: suffix = "th"
    }
    return formatter.string(from: date) + " \(day)\(suffix)"
  }

  /// generateRandomString of util.js (PKCE state / challenge).
  static func randomString(_ length: Int) -> String {
    let possible = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    var result = ""
    for _ in 0..<length {
      if let character = possible.randomElement() { result.append(character) }
    }
    return result
  }

  static func base64(_ encoded: String) -> String {
    guard let data = Data(base64Encoded: encoded), let string = String(data: data, encoding: .utf8) else { return "" }
    return string
  }
}

// MARK: - Network status (networking.js `status`)

/// Network path and AniList outage status (networking.js `status`: online / offline / offline_anilist).
/// The values are thread-safe; SwiftUI views reading them are refreshed on the main thread when they change.
@Observable
final class ServiceNetworkMonitor: @unchecked Sendable {
  static let shared = ServiceNetworkMonitor()

  @ObservationIgnored private let monitor = NWPathMonitor()
  @ObservationIgnored private let online = ServiceLocked<Bool>(true)
  @ObservationIgnored private let anilistDown = ServiceLocked<Bool>(false)
  @ObservationIgnored private let connectionLabel = ServiceLocked<String>("not known yet")
  @ObservationIgnored private let metered = ServiceLocked<Bool>(false)

  /// "Wi-Fi", "cellular, limited data"... for the log.
  var connection: String { connectionLabel.get() }

  var isOnline: Bool {
    access(keyPath: \.isOnline)
    return online.get()
  }

  /// Mobile data or a personal hotspot (the last known value while offline).
  var isMetered: Bool {
    access(keyPath: \.isMetered)
    return metered.get()
  }

  /// AniList answers "temporarily disabled" (networking.js isAnilistDown / 'offline_anilist').
  var isAniListDown: Bool {
    access(keyPath: \.isAniListDown)
    return anilistDown.get()
  }

  private init() {
    monitor.pathUpdateHandler = { [weak self] path in
      self?.noteConnection(path)
      self?.setOnline(path.status == .satisfied)
    }
    monitor.start(queue: DispatchQueue(label: "org.tsumi.services.network"))
  }

  private func noteConnection(_ path: NWPath) {
    var label = "none"
    if path.status == .satisfied {
      if path.usesInterfaceType(.wifi) {
        label = "Wi-Fi"
      } else if path.usesInterfaceType(.cellular) {
        label = "cellular"
      } else if path.usesInterfaceType(.wiredEthernet) {
        label = "Ethernet"
      } else {
        label = "other"
      }
      // iOS lists a VPN next to the interface it runs on.
      if path.availableInterfaces.contains(where: { $0.name.hasPrefix("utun") || $0.name.hasPrefix("ipsec") }) { label += ", VPN" }
      if path.isExpensive { label += ", metered" }
      if path.isConstrained { label += ", Low Data Mode" }
    }
    let changed = connectionLabel.update { current -> Bool in
      guard current != label else { return false }
      current = label
      return true
    }
    if changed { AppLog.info(.network, "Connection: \(label)") }
    if path.status == .satisfied, Self.change(metered, to: path.isExpensive) { notifyChange(\.isMetered) }
  }

  private func setOnline(_ value: Bool) {
    if Self.change(online, to: value) { notifyChange(\.isOnline) }
  }

  /// Sets the AniList outage state; returns true when it changed.
  @discardableResult
  func setAniListDown(_ value: Bool) -> Bool {
    let changed = Self.change(anilistDown, to: value)
    if changed {
      AppLog.warning(.network, value ? "AniList is down" : "AniList works again")
      notifyChange(\.isAniListDown)
    }
    return changed
  }

  private static func change(_ box: ServiceLocked<Bool>, to value: Bool) -> Bool {
    box.update { current -> Bool in
      guard current != value else { return false }
      current = value
      return true
    }
  }

  /// Observers (SwiftUI) are told on the main thread; the stored value is already readable everywhere.
  private func notifyChange(_ keyPath: KeyPath<ServiceNetworkMonitor, Bool>) {
    DispatchQueue.main.async {
      self.withMutation(keyPath: keyPath) {}
    }
  }
}

// MARK: - Extra settings not present in Core SettingsValues

/// Settings used by the Svelte modules. They now live in Core `SettingsValues` (so they are exported,
/// imported and reset with the other settings); these accessors are kept for their readers.
enum ServiceSettingsExtras {
  /// releasesNotify 'NOTONLIST' option (notify for media that are not on the user's list).
  static var releasesNotifyNotOnList: Bool {
    get { AppSettings.shared.values.releasesNotifyNotOnList }
    set { AppSettings.shared.values.releasesNotifyNotOnList = newValue }
  }

  /// hentaiAnnounce: all | following | none.
  static var hentaiAnnounce: String {
    get { AppSettings.shared.values.hentaiAnnounce }
    set { AppSettings.shared.values.hentaiAnnounce = newValue }
  }

  /// cardAudio: shows dub airing info in episode lists.
  static var cardAudio: Bool {
    get { AppSettings.shared.values.cardAudio }
    set { AppSettings.shared.values.cardAudio = newValue }
  }
}

// MARK: - Toasts (svelte-sonner toasts / printError)

@Observable
@MainActor
final class ServiceMessages {
  static let shared = ServiceMessages()

  enum Kind: String, Hashable {
    case success
    case warning
    case error
    case info
  }

  struct Message: Identifiable, Hashable {
    let id: UUID
    var kind: Kind
    var title: String
    var detail: String
    var date: Date
    /// Label of the toast's action button (sonner `action`), nil without one.
    var actionLabel: String? = nil
    /// What the toast is about: a newer one with the same topic replaces it ("Undo" of the same title).
    var topic: String? = nil
  }

  private(set) var messages: [Message] = []
  /// Handlers of the action buttons by toast id, kept out of the messages (which are compared for the animations).
  @ObservationIgnored private var actions: [UUID: @MainActor () -> Void] = [:]

  var latest: Message? { messages.last }

  private init() {}

  /// Posts a toast if the `toasts` setting allows it, with the same rules as the Svelte app:
  /// All | "Warnings / Successes" | Errors | None (e.g. Scoring.svelte, helper.js, networking.js).
  func post(_ kind: Kind, _ title: String, _ detail: String = "") {
    append(kind, title, detail, actionLabel: nil)
  }

  /// Toast with an action button (sonner `action: { label, onClick }`): the button runs `action` and closes it.
  func post(_ kind: Kind, _ title: String, _ detail: String = "", actionLabel: String, topic: String? = nil, action: @escaping @MainActor () -> Void) {
    if let topic { dismiss(topic: topic) }
    guard let id = append(kind, title, detail, actionLabel: actionLabel, topic: topic) else { return }
    actions[id] = action
  }

  /// The action button of a toast: closes it, then runs its handler.
  func performAction(_ id: UUID) {
    let action = actions[id]
    dismiss(id)
    action?()
  }

  /// Id of the toast added, nil when the setting hides it.
  @discardableResult
  private func append(_ kind: Kind, _ title: String, _ detail: String, actionLabel: String?, topic: String? = nil) -> UUID? {
    let level: AppLog.Level = kind == .error ? .error : kind == .warning ? .warning : .info
    AppLog.store.add(level, .message, detail.isEmpty ? title : "\(title): \(detail)")
    let setting = AppSettings.shared.values.toasts
    let allowed: Bool
    switch kind {
    case .error: allowed = setting.contains("All") || setting.contains("Errors")
    case .success: allowed = setting.contains("All") || setting.contains("Successes")
    case .warning: allowed = setting.contains("All") || setting.contains("Warnings")
    case .info: allowed = !setting.contains("None")
    }
    if !allowed { return nil }
    let id = UUID()
    messages.append(Message(id: id, kind: kind, title: title, detail: detail, date: Date(), actionLabel: actionLabel, topic: topic))
    if messages.count > 20 {
      messages.removeFirst(messages.count - 20)
      let kept = Set(messages.map(\.id))
      actions = actions.filter { kept.contains($0.key) }
    }
    return id
  }

  func dismiss(_ id: UUID) {
    messages.removeAll { $0.id == id }
    actions[id] = nil
  }

  /// Closes the toasts of a topic: their button no longer matches the current state.
  func dismiss(topic: String) {
    for message in messages where message.topic == topic { dismiss(message.id) }
  }

  func clear() {
    messages.removeAll()
    actions.removeAll()
  }

  /// Posts from any thread.
  nonisolated static func send(_ kind: Kind, _ title: String, _ detail: String = "") {
    Task { @MainActor in
      ServiceMessages.shared.post(kind, title, detail)
    }
  }
}
