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

public extension TitleMetadata {
  /// A film's release day for a viewer in `country`: the first one there, else the first
  /// anywhere (`releaseDate`). A festival's premiere is no release, and a film's return to
  /// cinemas is not its release.
  func releaseDate(in country: String) -> Date? {
    releases.filter { $0.country == country && $0.kind != .premiere && !$0.isRerelease }.map(\.date).min()
      ?? releaseDate
  }

  /// Shown at festivals, in no cinema or service yet. TMDB calls such a film «Released» from
  /// its first showing. One whose last premiere is over a year old with no date ahead came out
  /// somewhere TMDB was not told of.
  func isFestivalOnly(now: Date = Date()) -> Bool {
    guard let shown = releases.filter({ $0.kind == .premiere && $0.date <= now }).map(\.date).max() else { return false }
    let others = releases.filter { $0.kind != .premiere }
    guard others.allSatisfy({ $0.date > now }) else { return false }
    return !others.isEmpty || now.timeIntervalSince(shown) < 365 * 86_400
  }
}

private extension TitleRelease {
  /// TMDB tells a return to cinemas only by its note: «Re-release», «70mm IMAX re-release».
  var isRerelease: Bool {
    guard let note = note?.lowercased() else { return false }
    return note.contains("re-release") || note.contains("rerelease")
  }
}
