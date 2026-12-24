import Foundation
import MetricKit
import UIKit
import os

/// Start, end and crashes of the app in the log. A crash leaves no time to write anything: the next launch reports that
/// the app closed while it was on screen, and iOS gives its crash report (MetricKit), usually at that launch too.
@MainActor
enum AppLogSession {
  private static let onScreenKey = "tsumi.log.onScreen"
  private static let reports = AppLogCrashReports()
  private static var started = false

  static func start() {
    guard !started else { return }
    started = true
    AppLog.info(.app, "Tsumi started: \(ShellAppInfo.versionLine), \(model)")
    AppLog.info(.app, "Device: \(deviceState)")
    if UserDefaults.standard.bool(forKey: onScreenKey) {
      UserDefaults.standard.set(false, forKey: onScreenKey)
      AppLog.warning(.crash, "The app closed while it was on screen last time: a crash, a lack of memory, or closed by the user or the system")
    }
    MXMetricManager.shared.add(reports)
    NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
      AppLog.warning(.app, "iOS reports low memory, \(AppLog.bytes(Int(os_proc_available_memory()))) left for the app")
    }
    NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
      AppLog.info(.app, "Device temperature: \(AppLogSession.thermalState)")
    }
    NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
      AppLog.info(.app, "Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")")
    }
    NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
      UserDefaults.standard.set(false, forKey: "tsumi.log.onScreen")
      AppLog.info(.app, "App closed")
    }
  }

  static func onScreen(_ value: Bool) {
    guard UserDefaults.standard.bool(forKey: onScreenKey) != value else { return }
    UserDefaults.standard.set(value, forKey: onScreenKey)
    AppLog.info(.app, value ? "App on screen" : "App in the background")
  }

  /// What often explains a failure: storage, memory, connection, temperature, power.
  static var deviceState: String {
    let home = URL(fileURLWithPath: NSHomeDirectory())
    let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    let storage = free.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "unknown"
    return [
      "\(storage) of storage free",
      "\(AppLog.bytes(Int(os_proc_available_memory()))) of memory left for the app",
      "connection \(ServiceNetworkMonitor.shared.connection)",
      "temperature \(thermalState)",
      "Low Power Mode \(ProcessInfo.processInfo.isLowPowerModeEnabled ? "on" : "off")",
      "language \(Locale.current.identifier)"
    ].joined(separator: ", ")
  }

  nonisolated static var thermalState: String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "normal"
    case .fair: return "warm"
    case .serious: return "hot"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
  }

  /// "iPhone12,1"
  static var model: String {
    var info = utsname()
    uname(&info)
    return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
  }
}

private final class AppLogCrashReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
  func didReceive(_ payloads: [MXDiagnosticPayload]) {
    for payload in payloads {
      for crash in payload.crashDiagnostics ?? [] {
        var text = "Crash report of iOS (version \(crash.applicationVersion))"
        if let type = crash.exceptionType { text += ", exception \(type)" }
        if let code = crash.exceptionCode { text += ", code \(code)" }
        if let signal = crash.signal { text += ", signal \(signal)" }
        if let reason = crash.terminationReason { text += ", \(reason)" }
        AppLog.error(.crash, text)
        AppLog.error(.crash, "Crash stack: " + Self.stack(crash.callStackTree))
      }
      for hang in payload.hangDiagnostics ?? [] {
        AppLog.warning(.crash, "The app froze for \(hang.hangDuration.formatted()). Stack: " + Self.stack(hang.callStackTree))
      }
    }
  }

  /// "Tsumi+1234 < Tsumi+987 < UIKitCore+55": first frames of the thread that crashed, to symbolicate.
  private static func stack(_ tree: MXCallStackTree) -> String {
    guard let root = (try? JSONSerialization.jsonObject(with: tree.jsonRepresentation())) as? [String: Any],
          let threads = root["callStacks"] as? [[String: Any]],
          let thread = threads.first(where: { ($0["threadAttributed"] as? Bool) == true }) ?? threads.first else { return "unknown" }
    var frames: [String] = []
    var frame = (thread["callStackRootFrames"] as? [[String: Any]])?.first
    while let current = frame, frames.count < 40 {
      let offset = (current["offsetIntoBinaryTextSegment"] as? NSNumber)?.int64Value ?? 0
      frames.append("\(current["binaryName"] as? String ?? "?")+\(offset)")
      frame = (current["subFrames"] as? [[String: Any]])?.first
    }
    return frames.joined(separator: " < ")
  }
}
