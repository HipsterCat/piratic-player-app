import CoreModels
import Foundation

/// An episode as the server numbers it (TMDB's or TheTVDB's aired order).
public struct MediaServerEpisode: Codable, Hashable, Sendable {
  public let season: Int
  public let episode: Int
  /// The last episode of a file that holds several.
  public var lastEpisode: Int?
  public let itemID: String

  public init(season: Int, episode: Int, lastEpisode: Int? = nil, itemID: String) {
    self.season = season
    self.episode = episode
    self.lastEpisode = lastEpisode
    self.itemID = itemID
  }

  public func covers(season: Int, episode: Int) -> Bool {
    self.season == season && (self.episode...max(self.episode, lastEpisode ?? self.episode)).contains(episode)
  }
}

/// A stream a server opened for us, and what its reports and its close name.
public struct MediaServerStream: Sendable {
  public let url: URL
  public let isHLS: Bool
  public let itemID: String
  public let versionID: String
  public let sessionID: String

  public init(url: URL, isHLS: Bool, itemID: String, versionID: String, sessionID: String) {
    self.url = url
    self.isHLS = isHLS
    self.itemID = itemID
    self.versionID = versionID
    self.sessionID = sessionID
  }
}

/// What Plex, Jellyfin and Emby all do for us.
public protocol MediaServerLibrary: Sendable {
  func index(isSeries: Bool) async throws -> MediaServerIndex
  /// The title asked by an id the server looks up itself, without the whole index. Empty when
  /// it can't tell: the index then answers.
  func lookup(_ ids: MediaServerIDs) async throws -> [String]
  func episodes(ofSeries itemID: String) async throws -> [MediaServerEpisode]
  /// The server's own Continue Watching: what was stopped midway and the episodes up next.
  func places() async throws -> [MediaServerPlace]
  /// The item's files that can be played.
  func copies(of itemID: String) async throws -> [MediaServerCopy]
  /// `quality`: a smaller picture than the file's; nil is the original. `subtitles`: the
  /// viewer's subtitle languages, most wanted first.
  func open(_ copy: MediaServerCopy, voice: MediaServerCopy.Voice?, quality: MediaServerQuality?,
            subtitles: [String]) async throws -> MediaServerStream
  /// The file as it lies on the server, for another player; nil when it can't be handed out.
  func fileAddress(of copy: MediaServerCopy) -> URL?
  /// Tells the server where the viewer is: its own apps go on from there, and it marks the
  /// film watched near the end. `stopped` also ends the server's work on the stream; with no
  /// `seconds` (nothing was shown) that alone.
  func report(_ stream: MediaServerStream, state: PlaybackState, seconds: TimeInterval?,
              duration: TimeInterval?) async
  /// The openings, recaps and credits the server found in the item's file.
  func skipMarks(of itemID: String) async throws -> [SkipMark]
  /// Marks the film or episode watched or not, as the server's own apps do.
  func setWatched(_ watched: Bool, itemID: String) async throws
}

extension MediaServerLibrary {
  public func lookup(_ ids: MediaServerIDs) async throws -> [String] { [] }
}

/// `-PIRATICServerReports NO` (DEBUG): a check on a real server leaves nothing there — no
/// place, no watched mark, no track pick.
public enum MediaServerReports {
  public static var isEnabled: Bool {
#if DEBUG
    if UserDefaults.standard.object(forKey: "PIRATICServerReports") != nil {
      return UserDefaults.standard.bool(forKey: "PIRATICServerReports")
    }
#endif
    return true
  }
}
