//
//  MediaPresentation+KinoPub.swift
//  KinoPubBackend
//
//  A kino.pub title's kind, and the shelves its catalogue is asked for.
//

import Foundation
import PiraticMedia

/// How a title's cast becomes a shelf query.
public struct CastShelfPolicy: Equatable, Sendable {
  /// How many credited names the shelf asks about — **one request each**, so this is
  /// also how many requests it costs. Zero means no cast shelf.
  public let nameLimit: Int
  /// Narrow the query to a single type where the type is the point.
  public let onlyType: MediaType?
  /// Not a filter — an ordering. These float to the front of whatever comes back.
  public let preferredTypes: [MediaType]

  public init(nameLimit: Int, onlyType: MediaType?, preferredTypes: [MediaType]) {
    self.nameLimit = nameLimit
    self.onlyType = onlyType
    self.preferredTypes = preferredTypes
  }
}

public extension MediaPresentationProfile {

  /// Who the cast shelf asks for, and what it accepts back.
  var castShelf: CastShelfPolicy {
    switch kind {
    // The people on stage *are* the title. Ask them for concerts: a singer's
    // filmography is not what someone watching a concert wants next.
    case .concert:
      return CastShelfPolicy(nameLimit: 2, onlyType: .concert, preferredTypes: [])
    // A comic's other work is the interesting answer, and it is usually a film or a
    // series rather than another set — so nothing is filtered out, only ordered.
    case .standup:
      return CastShelfPolicy(nameLimit: 2, onlyType: nil, preferredTypes: [.movie, .serial])
    // The billed lead. Two names is a shelf; a film credits fifteen.
    case .fiction, .documentary, .show:
      return CastShelfPolicy(nameLimit: 1, onlyType: nil, preferredTypes: [])
    case .animation:
      return CastShelfPolicy(nameLimit: 0, onlyType: nil, preferredTypes: [])
    }
  }
}

// MARK: - Reading the kind off an item

public extension MediaPresentationProfile {

  /// Read off our media model, not off kino.pub's strings: the type's shape and implied
  /// genre first (`KinoPubMediaMapping.typeMapping` — a `documovie` is a documentary
  /// whatever its genres say), then the title's genres **in our vocabulary**, where an id
  /// and every spelling of a name are already one genre. What used to be matched here by
  /// genre-title words ("документальн", "стенд-ап", "мультсериал") is the vocabulary's job.
  init(type: String, genres: [TypeClass]) {
    let mapping = KinoPubMediaMapping.typeMapping(type)
    let ids = Set(KinoPubMediaMapping.genres(genres, type: type).map(\.id))
    self.init(kind: Self.kind(implied: mapping.impliedGenre?.id, genres: ids),
              authorRole: Self.authorRole(mapping),
              isAnime: ids.contains("anime"))
  }

  /// The implied genre is the type speaking; after it, stand-up beats animation beats a
  /// documentary genre on a plain film — the order this profile has always had.
  private static func kind(implied: String?, genres: Set<String>) -> MediaPresentationKind {
    switch implied {
    case "documentary": return .documentary
    case "concert": return .concert
    case "tv-show": return .show
    default: break
    }
    if genres.contains("stand-up") { return .standup }
    if !genres.isDisjoint(with: ["animation", "anime"]) { return .animation }
    if genres.contains("documentary") { return .documentary }
    return .fiction
  }

  /// A show (series, docuseries, TV show) and a documentary film credit creators; a film
  /// credits a director. By the type, as before — a plain movie filed under Documentary
  /// still names a director.
  private static func authorRole(_ mapping: KinoPubMediaMapping.TypeMapping) -> MediaAuthorRole {
    mapping.kind == .show || mapping.impliedGenre?.id == "documentary" ? .creator : .director
  }
}

public extension Array where Element == MediaItem {
  /// Preferred types to the front, everything else after, each keeping its incoming
  /// order — an ordering, never a filter, so a shelf can favour films without hiding
  /// the rest. Comparison is on the raw type, lowercased: kino.pub answers `"3d"`
  /// where `MediaType.threeD` is `"3D"`.
  func preferringTypes(_ types: [MediaType]) -> [MediaItem] {
    guard !types.isEmpty else { return self }
    let preferred = Set(types.map { $0.rawValue.lowercased() })
    let (front, back) = reduce(into: ([MediaItem](), [MediaItem]())) { acc, item in
      if preferred.contains(item.type.lowercased()) {
        acc.0.append(item)
      } else {
        acc.1.append(item)
      }
    }
    return front + back
  }
}

public extension MediaItem {
  /// How this title should be presented. Ask this, never `type` directly.
  var presentation: MediaPresentationProfile {
    MediaPresentationProfile(type: type, genres: genres)
  }
}
