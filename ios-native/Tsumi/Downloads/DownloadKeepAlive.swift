import AVFoundation
import CoreLocation
import Foundation
import Observation
import UIKit

/// Keeps the app awake in the background while downloads are left ("Continue in the Background" setting): the links of
/// the next episodes are found, and installs without the background session of iOS (DownloadCenter.needsAppOpen) go on.
/// Started while the app is still on screen, since iOS refuses most of it later, and stopped once the downloads are over.
@MainActor
@Observable
final class DownloadKeepAlive: NSObject {
  static let shared = DownloadKeepAlive()

  /// Awake in the background, or ready to be.
  private(set) var isActive = false
  /// "Location" is chosen but iOS was told no: the silent sound takes its place.
  private(set) var locationDenied = false

  @ObservationIgnored private var started = false
  @ObservationIgnored private var logic = DownloadKeepAliveLogic()
  @ObservationIgnored private var watchTask: Task<Void, Never>?
  @ObservationIgnored private var retryTask: Task<Void, Never>?
  @ObservationIgnored private var retryBackground: DownloadBackgroundTask?
  @ObservationIgnored private var sound: AVAudioPlayer?
  /// The audio session was set up here, not by the player or the voice chat.
  @ObservationIgnored private var ownsSession = false
  @ObservationIgnored private var locationManager: CLLocationManager?
  @ObservationIgnored private var locationRunning = false
  @ObservationIgnored private var asksForLocation = false

  private override init() { super.init() }

  var mode: DownloadKeepAliveMode { DownloadKeepAliveMode(rawValue: AppSettings.shared.values.downloadKeepAlive) ?? .off }

  func start() {
    guard !started else { return }
    started = true
    let center = NotificationCenter.default
    center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { DownloadKeepAlive.shared.begin() }
    }
    center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { DownloadKeepAlive.shared.end("Tsumi is open again") }
    }
    center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
      let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
      MainActor.assumeIsolated { DownloadKeepAlive.shared.interrupted(type) }
    }
    center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        let keeper = DownloadKeepAlive.shared
        keeper.sound = nil
        keeper.sessionChanged()
      }
    }
    if mode == .location { prepareLocation() }
  }

  /// The setting was changed.
  func modeChanged() {
    AppLog.info(.downloads, "Continue in the background: \(mode.rawValue)")
    guard mode == .location else {
      locationDenied = false
      return
    }
    prepareLocation()
    if locationManager?.authorizationStatus == .notDetermined {
      asksForLocation = true
      locationManager?.requestWhenInUseAuthorization()
    }
  }

  // MARK: - Start and stop

  private func begin() {
    guard !isActive, mode != .off else { return }
    logic = DownloadKeepAliveLogic()
    guard staysAwake() else { return }
    isActive = true
    let byLocation = mode == .location && startLocation()
    if !byLocation { startSound() }
    AppLog.info(.downloads, "Stays awake for the downloads (\(byLocation ? "location" : "silent sound"))")
    watchTask?.cancel()
    watchTask = Task { @MainActor [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        guard let self, !Task.isCancelled, self.isActive else { return }
        if !self.staysAwake() {
          self.end(DownloadCenter.shared.hasWork ? "the downloads wait for the connection" : "the downloads are over")
          return
        }
        if self.sound != nil, self.sound?.isPlaying == false, self.retryTask == nil { self.retrySound() }
      }
    }
  }

  private func end(_ reason: String) {
    guard isActive else { return }
    isActive = false
    watchTask?.cancel()
    watchTask = nil
    cancelRetry()
    AppLog.info(.downloads, "No longer kept awake: \(reason)")
    if locationRunning {
      locationManager?.stopUpdatingLocation()
      locationManager?.allowsBackgroundLocationUpdates = false
      locationRunning = false
    }
    stopSound()
  }

  private func staysAwake() -> Bool {
    let center = DownloadCenter.shared
    return logic.shouldStay(working: center.hasWork, blocked: ShellConnectionMonitor.shared.isOffline || center.waitsForWiFi, now: Date())
  }

  // MARK: - Silent sound

  /// The player (even paused) and the voice chat keep their own audio session: the silence is only added to it.
  private var sessionIsTaken: Bool { W2GVoiceAudio.isActive || PlayerPresentation.shared.controller != nil }

  private func startSound() {
    if !sessionIsTaken { takeSession() }
    playSound()
  }

  /// Mixed with the sound of the other apps: their music goes on, and starting some does not stop the silence.
  private func takeSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
      try session.setActive(true)
      ownsSession = true
    } catch {
      AppLog.failure(.downloads, "Audio session of the background downloads", error, level: .warning)
    }
  }

  @discardableResult
  private func playSound() -> Bool {
    if sound == nil {
      do {
        let player = try AVAudioPlayer(data: DownloadSilence.wav)
        player.numberOfLoops = -1
        sound = player
      } catch {
        AppLog.failure(.downloads, "Silent sound", error, level: .warning)
        return false
      }
    }
    return sound?.isPlaying == true || sound?.play() == true
  }

  private func stopSound() {
    sound?.stop()
    sound = nil
    guard ownsSession else { return }
    ownsSession = false
    if W2GVoiceAudio.isActive { return }
    if PlayerPresentation.shared.controller != nil {
      PlayerAudioSession.activate()
    } else {
      PlayerAudioSession.deactivate()
    }
  }

  /// The player or the voice chat took or released the audio session.
  func sessionChanged() {
    guard isActive, !locationRunning else { return }
    ownsSession = false
    startSound()
  }

  private func interrupted(_ type: AVAudioSession.InterruptionType?) {
    guard isActive, !locationRunning else { return }
    if type == .began { AppLog.info(.downloads, "The silent sound was cut by iOS (call, alarm, another app)") }
    retrySound()
  }

  /// A few attempts in the short time iOS leaves before it suspends the app.
  private func retrySound() {
    cancelRetry()
    let background = DownloadBackgroundTask()
    background.begin("Tsumi silent sound")
    retryBackground = background
    retryTask = Task { @MainActor [weak self] in
      for delay in [1, 3, 5, 8] as [UInt64] {
        try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
        guard let self, !Task.isCancelled, self.isActive else { return }
        // A paused player gives way to the other app: only its session, mixed, can still play here.
        let playing = PlayerPresentation.shared.controller?.continuesInBackground ?? false
        if !W2GVoiceAudio.isActive, !playing { self.takeSession() }
        if self.playSound() { break }
      }
      guard let self, !Task.isCancelled else { return }
      if self.sound?.isPlaying != true { AppLog.warning(.downloads, "The silent sound can't start again: iOS may suspend the downloads") }
      self.retryTask = nil
      self.retryBackground?.end()
      self.retryBackground = nil
    }
  }

  private func cancelRetry() {
    retryTask?.cancel()
    retryTask = nil
    retryBackground?.end()
    retryBackground = nil
  }

  // MARK: - Location

  /// Without this background mode in the installed app, `allowsBackgroundLocationUpdates` would crash.
  private static let hasLocationMode = (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?.contains("location") ?? false

  private func prepareLocation() {
    guard locationManager == nil else {
      locationChanged()
      return
    }
    let manager = CLLocationManager()
    manager.delegate = self
    // Since iOS 16.4 an app that asks for less (kilometers, a distance filter) may be suspended anyway.
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    manager.distanceFilter = kCLDistanceFilterNone
    manager.pausesLocationUpdatesAutomatically = false
    manager.showsBackgroundLocationIndicator = true
    locationManager = manager
    locationChanged()
  }

  private func startLocation() -> Bool {
    prepareLocation()
    guard Self.hasLocationMode, let manager = locationManager else { return false }
    guard manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways else { return false }
    manager.allowsBackgroundLocationUpdates = true
    manager.startUpdatingLocation()
    locationRunning = true
    return true
  }

  private func locationChanged() {
    let status = locationManager?.authorizationStatus ?? .notDetermined
    locationDenied = mode == .location && (status == .denied || status == .restricted)
    if asksForLocation, status != .notDetermined {
      asksForLocation = false
      if locationDenied {
        ServiceMessages.shared.post(.warning, "Location is off for Tsumi", "The silent sound is used instead. To change it: iPhone Settings > Apps > Tsumi > Location.")
      }
    }
    if locationDenied, locationRunning { locationFailed() }
  }

  private func locationFailed() {
    guard locationRunning else { return }
    AppLog.warning(.downloads, "iOS stopped giving the location: the silent sound takes over")
    locationManager?.stopUpdatingLocation()
    locationManager?.allowsBackgroundLocationUpdates = false
    locationRunning = false
    if isActive { startSound() }
  }
}

extension DownloadKeepAlive: CLLocationManagerDelegate {
  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    Task { @MainActor in DownloadKeepAlive.shared.locationChanged() }
  }

  /// Only here to stay awake: the location is not looked at, kept or sent.
  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    // Any other error is temporary: iOS keeps trying.
    guard (error as? CLError)?.code == .denied else { return }
    Task { @MainActor in DownloadKeepAlive.shared.locationFailed() }
  }
}
