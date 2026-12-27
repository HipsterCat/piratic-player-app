import Foundation

/// A picture smaller than the file's own, which the server re-encodes for a slow connection.
/// No quality at all (nil) is the original.
public struct MediaServerQuality: Hashable, Sendable {
  /// The picture's class: 1080, 720, 480.
  public let lines: Int
  /// Bits a second, sound included.
  public let bitrate: Int

  public init(lines: Int, bitrate: Int) {
    self.lines = lines
    self.bitrate = bitrate
  }

  /// The id the original is listed and remembered by.
  public static let originalID = "original"

  public static let ladder = [
    MediaServerQuality(lines: 1080, bitrate: 20_000_000),
    MediaServerQuality(lines: 1080, bitrate: 10_000_000),
    MediaServerQuality(lines: 720, bitrate: 4_000_000),
    MediaServerQuality(lines: 480, bitrate: 1_500_000),
  ]

  public var id: String { "\(lines)-\(bitrate / 1000)" }

  public var width: Int {
    switch lines { case 1080: 1920; case 720: 1280; default: 854 }
  }

  /// The steps that save something on this file: no bigger a picture, clearly fewer bits.
  public static func steps(for copy: MediaServerCopy) -> [MediaServerQuality] {
    ladder.filter { step in
      if let lines = copy.lines, step.lines > lines { return false }
      guard let bitrate = copy.bitrate, bitrate > 0 else { return true }
      return Double(step.bitrate) <= Double(bitrate) * 0.8
    }
  }

  /// The best step within the picture size set in Settings; nil when the file fits as it is.
  public static func fitting(_ copy: MediaServerCopy, maxLines: Int?) -> MediaServerQuality? {
    guard let maxLines, let lines = copy.lines, lines > maxLines else { return nil }
    return steps(for: copy).first { $0.lines <= maxLines }
  }
}
