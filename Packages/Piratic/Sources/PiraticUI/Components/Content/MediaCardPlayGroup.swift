//
//  MediaCardPlayGroup.swift
//

import PiraticMedia

/// Several episodes of a series in a row in History as one card (`MediaCard.playGroup`).
public struct MediaCardPlayGroup: Hashable, Sendable {
  /// Of the episodes folded into the card, not of the whole series (Sasha, 2027-01-01).
  public let seasons: Int
  public let episodes: Int

  public let noun: EpisodeNoun

  public init(seasons: Int, episodes: Int, noun: EpisodeNoun = .episode) {
    self.seasons = seasons
    self.episodes = episodes
    self.noun = noun
  }

  /// «1 сезон, 12 серий»; the episodes alone when their seasons are not known.
  public var caption: String {
    [SeasonCountText(seasons)?.formatted(), UnwatchedEpisodesCountText(episodes, noun: noun).formatted()]
      .compactMap { $0 }.joined(separator: ", ")
  }
}
