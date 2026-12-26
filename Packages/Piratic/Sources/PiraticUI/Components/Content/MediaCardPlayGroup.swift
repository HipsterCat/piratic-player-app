//
//  MediaCardPlayGroup.swift
//

import PiraticMedia

/// A series in History as one card (`MediaCard.playGroup`).
public struct MediaCardPlayGroup: Hashable, Sendable {
  /// In the whole series, not how many were watched. Nil until known.
  public let seasons: Int?
  public let episodes: Int?
  public let isExpanded: Bool

  public init(seasons: Int? = nil, episodes: Int? = nil, isExpanded: Bool = false) {
    self.seasons = seasons
    self.episodes = episodes
    self.isExpanded = isExpanded
  }

  /// «5 сезонов, 42 серии»; nil while neither is known.
  public var caption: String? {
    let parts = [SeasonCountText(seasons)?.formatted(),
                 episodes.flatMap { $0 > 0 ? UnwatchedEpisodesCountText($0).formatted() : nil }].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
}
