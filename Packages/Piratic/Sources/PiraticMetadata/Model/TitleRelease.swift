import Foundation

/// One day a film came out, or will, in one country.
public struct TitleRelease: Sendable, Hashable {
  /// TMDB's release types, in its own order and numbers.
  public enum Kind: Int, Sendable, Hashable, CaseIterable {
    case premiere = 1
    case limited = 2
    case theatrical = 3
    case digital = 4
    case physical = 5
    case tv = 6
  }

  /// ISO 3166-1.
  public let country: String
  public let kind: Kind
  public let date: Date
  /// What TMDB adds in words: a festival, a service, a disc's format.
  public let note: String?

  public init(country: String, kind: Kind, date: Date, note: String? = nil) {
    self.country = country
    self.kind = kind
    self.date = date
    self.note = note
  }
}
