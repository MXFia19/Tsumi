import Foundation

/// "Continue in the Background" setting (`downloadKeepAlive`).
enum DownloadKeepAliveMode: String, CaseIterable {
  case off
  /// Plays a silent sound.
  case sound
  /// Asks for the location, which is never read.
  case location
}

/// Whether the app still has to stay awake for its downloads.
struct DownloadKeepAliveLogic {
  /// Downloads that can't go on (no connection, waiting for Wi-Fi) keep the app awake this long, no more.
  static let patience: TimeInterval = 10 * 60

  private var blockedSince: Date?

  /// `working`: a download runs or waits its turn. `blocked`: nothing can be transferred now.
  mutating func shouldStay(working: Bool, blocked: Bool, now: Date) -> Bool {
    guard working else {
      blockedSince = nil
      return false
    }
    guard blocked else {
      blockedSince = nil
      return true
    }
    let since = blockedSince ?? now
    blockedSince = since
    return now.timeIntervalSince(since) < Self.patience
  }
}

/// One second of silence (WAV, 8 kHz, 16 bits, mono), played in a loop.
enum DownloadSilence {
  static let wav: Data = {
    let rate: UInt32 = 8000
    let size = rate * 2
    var data = Data()
    func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8))
    add(36 + size)
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(rate)
    add(size)
    add(UInt16(2))
    add(UInt16(16))
    data.append(contentsOf: Array("data".utf8))
    add(size)
    data.append(Data(count: Int(size)))
    return data
  }()
}
