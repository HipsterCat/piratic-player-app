import Foundation

/// **Who** offers a title: one source of playback (Кинопаб, soap4.me, Filmix, Lampac…), one
/// store or subscription service from «Где смотреть» (Netflix, Кинопоиск, TVOE…), or a
/// tracker (Trakt, MyShows). An open set: a new provider is a new value, never a new case
/// a feature has to switch over.
///
/// The raw value is the id the worker and Settings already use: `kinopub`, `soap4me`,
/// TMDB's provider number as text (`8` Netflix), or ours (`tvoe`, `kp:START`).
public struct ProviderID: RawRepresentable, Hashable, Codable, Sendable, Comparable,
                          ExpressibleByStringLiteral, CustomStringConvertible {
  public let rawValue: String

  public init(rawValue: String) { self.rawValue = rawValue }
  public init(_ rawValue: String) { self.rawValue = rawValue }
  public init(stringLiteral value: String) { self.rawValue = value }

  public init(from decoder: Decoder) throws {
    rawValue = try decoder.singleValueContainer().decode(String.self)
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }

  public var description: String { rawValue }

  public static func < (lhs: ProviderID, rhs: ProviderID) -> Bool { lhs.rawValue < rhs.rawValue }
}

public extension ProviderID {
  /// The providers the app plays from today. Named here only so tests and settings can say
  /// them without a typo; nothing switches over them.
  static let kinopub: ProviderID = "kinopub"
  static let soap4me: ProviderID = "soap4me"
  static let filmix: ProviderID = "filmix"
  static let lampac: ProviderID = "lampac"
}
