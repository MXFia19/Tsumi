import AVFoundation
import SwiftUI

/// Look of the subtitles chosen in Settings > Player > Subtitle Appearance (also in the player's subtitle menu for the
/// size). The defaults draw what the app always drew: white, black outline, no background.
struct PlayerSubtitleStyle: Equatable {
  /// 1: the normal size.
  var scale: Double = 1
  var color: Color3 = .white
  /// Opacity of the black box behind the text, 0: none.
  var background: Double = 0
  /// How much higher the bottom lines are, as a share of the height of the video.
  var raise: Double = 0
  /// The dialogue lines of styled (ASS) subtitles are drawn like this too. Signs and songs placed on the picture keep
  /// their own look.
  var overridesStyled = false

  struct Color3: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    static let white = Color3(red: 1, green: 1, blue: 1)

    var swiftUI: Color { Color(red: red, green: green, blue: blue) }
    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: 1) }
  }

  static let sizes = [("75", "Small"), ("100", "Normal"), ("125", "Large"), ("150", "Very Large"), ("200", "Huge")]
  static let colors = [("white", "White"), ("yellow", "Yellow"), ("cyan", "Cyan"), ("green", "Green")]
  static let backgrounds = [("none", "None"), ("half", "Half Transparent"), ("solid", "Black")]
  static let heights = [("0", "Normal"), ("5", "A Little Higher"), ("10", "Higher"), ("20", "Much Higher")]

  init() {}

  init(_ values: SettingsValues) {
    scale = min(max((Double(values.subtitleSize) ?? 100) / 100, 0.5), 3)
    switch values.subtitleColor {
    case "yellow": color = Color3(red: 1, green: 0.92, blue: 0.23)
    case "cyan": color = Color3(red: 0.45, green: 0.93, blue: 1)
    case "green": color = Color3(red: 0.55, green: 1, blue: 0.5)
    default: color = .white
    }
    switch values.subtitleBackground {
    case "half": background = 0.55
    case "solid": background = 1
    default: background = 0
    }
    raise = min(max((Double(values.subtitleHeight) ?? 0) / 100, 0), 0.4)
    overridesStyled = values.subtitleOverrideStyled
  }

  @MainActor static var current: PlayerSubtitleStyle { PlayerSubtitleStyle(AppSettings.shared.values) }

  /// Whether a cue is drawn by the plain overlay.
  func isPlain(_ cue: PlayerSubtitleCue) -> Bool {
    guard let layout = cue.ass else { return true }
    return overridesStyled && layout.position == nil && !layout.isMiddle && !cue.text.isEmpty
  }

  /// Same look for the subtitles of the stream itself, drawn by iOS. Only what differs from the normal look is set, so
  /// that the caption style of the iPhone (Settings > Accessibility) still applies otherwise.
  var textStyleRules: [AVTextStyleRule]? {
    var attributes: [String: Any] = [:]
    if scale != 1 { attributes[kCMTextMarkupAttribute_RelativeFontSize as String] = Int((scale * 100).rounded()) }
    if color != .white { attributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] = [1, color.red, color.green, color.blue] }
    if background > 0 { attributes[kCMTextMarkupAttribute_BackgroundColorARGB as String] = [background, 0, 0, 0] }
    if raise > 0 {
      attributes[kCMTextMarkupAttribute_OrthogonalLinePositionPercentageRelativeToWritingDirection as String] = Int((90 - raise * 100).rounded())
    }
    guard !attributes.isEmpty, let rule = AVTextStyleRule(textMarkupAttributes: attributes) else { return nil }
    return [rule]
  }
}

/// Highest quality asked from a stream that offers several (Settings > Player > Streaming Quality). iOS still goes
/// lower by itself when the connection is slow.
enum PlayerQualityLimit {
  static let options = [("auto", "Automatic"), ("1080", "Up to 1080p"), ("720", "Up to 720p"), ("480", "Up to 480p"), ("360", "Up to 360p")]
  static let mobileOptions = [("same", "Same as Wi-Fi")] + options.dropFirst()

  /// `.zero`: no limit.
  static func size(_ value: String) -> CGSize {
    guard let height = Double(value) else { return .zero }
    // A little wider than 16:9 so that the exact variant (854x480...) always fits.
    return CGSize(width: (height * 16 / 9).rounded(.up) + 2, height: height)
  }

  static func apply(_ values: SettingsValues, to item: AVPlayerItem) {
    item.preferredMaximumResolution = size(values.streamQuality)
    item.preferredMaximumResolutionForExpensiveNetworks = size(values.streamQualityMobile == "same" ? values.streamQuality : values.streamQualityMobile)
  }
}
