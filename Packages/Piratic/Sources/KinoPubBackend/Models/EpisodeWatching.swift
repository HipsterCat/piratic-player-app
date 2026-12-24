import Foundation

public struct EpisodeWatching: Codable, Hashable, Sendable {
  public let status: Int
  public let time: Int

  public init(status: Int, time: Int) {
    self.status = status
    self.time = time
  }
}

extension EpisodeWatching {
  /// Not started, as kino.pub says it.
  static let none = EpisodeWatching(status: -1, time: 0)
}
