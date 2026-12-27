import Foundation

/// One title of a server's own Continue Watching.
public struct MediaServerPlace: Codable, Hashable, Sendable {
  /// The film or the episode.
  public let itemID: String
  /// The series the episode is of.
  public var seriesID: String?
  /// The episode, as the server numbers it.
  public var season: Int?
  public var episode: Int?
  public var episodeTitle: String?
  /// The film's or the series' ids (`MediaServerIDs.key`), never the episode's own.
  public var keys: [String] = []
  /// The film or the series, as the server names it.
  public var title: String
  public var year: Int?
  /// Where the viewer stopped; 0 for an episode not begun.
  public var position: TimeInterval = 0
  public var duration: TimeInterval?
  /// The title's last play there: for an episode not begun, the one before it.
  public var playedAt: Date

  public init(itemID: String, seriesID: String? = nil, season: Int? = nil, episode: Int? = nil,
              episodeTitle: String? = nil, keys: [String] = [], title: String, year: Int? = nil,
              position: TimeInterval = 0, duration: TimeInterval? = nil, playedAt: Date) {
    self.itemID = itemID
    self.seriesID = seriesID
    self.season = season
    self.episode = episode
    self.episodeTitle = episodeTitle
    self.keys = keys
    self.title = title
    self.year = year
    self.position = position
    self.duration = duration
    self.playedAt = playedAt
  }

  public var isSeries: Bool { seriesID != nil }

  /// How far into the film or the episode; nil when it is not begun.
  public var progress: Double? {
    guard position > 0, let duration, duration > 0 else { return nil }
    return min(position / duration, 1)
  }

  /// One place a title: the last one played, and of two played together the one begun.
  public static func onePerTitle(_ places: [MediaServerPlace]) -> [MediaServerPlace] {
    var kept: [String: MediaServerPlace] = [:]
    for place in places {
      let title = place.seriesID ?? place.itemID
      if let other = kept[title], (other.playedAt, other.position) >= (place.playedAt, place.position) { continue }
      kept[title] = place
    }
    return kept.values.sorted { ($0.playedAt, $0.itemID) > ($1.playedAt, $1.itemID) }
  }

  /// A server's list is as long as its library is old; the row shows a dozen.
  public static let limit = 50
}
