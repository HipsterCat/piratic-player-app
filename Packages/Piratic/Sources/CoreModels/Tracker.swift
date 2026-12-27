import Foundation

/// **A tracker** of what the viewer watched: Trakt, MyShows, Simkl, Shikimori. One file in
/// `Trackers` per service: what it takes and how it is told. The app keeps the queue, the
/// switches in Settings and the accounts, and knows no service by name; a new one is a new
/// conformance and a line in the app's list (`TrackerSync.trackers`).
public protocol Tracker: Sendable {
  var id: ProviderID { get }
  /// Told what plays as it happens (start, pause, stop), and learns of a finished film or
  /// episode from the last stop. The others get finished ones as jobs alone.
  var scrobbles: Bool { get }

  /// Whether the service has a rating for this at all.
  func rates(_ subject: TrackerSubject) -> Bool
  /// The season a rating of this goes to: its own, unless the service files a series by season.
  func ratedSeason(of subject: TrackerSubject) -> Int?
  /// The jobs a mark the viewer dated turns into: the service's way to cover its episodes
  /// (`plays`), none when it can't be told. `job` is filled but for `plays`.
  func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
             at moment: WatchedMoment) -> [TrackerJob]

  /// Sends one job. `ids` are the title's, by our worker's names (`imdb`, `tmdb`, `mal`…).
  func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome
  /// Tells what plays; only asked of a tracker that `scrobbles`. Progress is 0–100.
  func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                ids: [String: String]) async -> TrackerOutcome
}

public extension Tracker {
  var scrobbles: Bool { false }
  func ratedSeason(of subject: TrackerSubject) -> Int? { subject.season }
  func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                ids: [String: String]) async -> TrackerOutcome { .drop }
  func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
             at moment: WatchedMoment) -> [TrackerJob] {
    var job = job
    job.plays = plays
    return [job]
  }
}

/// How a tracker's answer reads: there, worth another try, or refused for good.
public enum TrackerOutcome: Sendable, Equatable { case done, retry, drop }

public enum ScrobbleAction: String, Sendable { case start, pause, stop }

/// What plays, by the app's id of the title.
public struct ScrobbleItem: Equatable, Sendable {
  public let kinopubID: Int
  public let season: Int?
  public let episode: Int?
  /// Seconds, for a tracker that is told the place and not the per cent. Nil: not known.
  public let duration: TimeInterval?
  public var isSeries: Bool { season != nil }

  /// The same film or episode: a stream's length settles as it loads.
  public func isSame(as other: ScrobbleItem) -> Bool {
    (kinopubID, season, episode) == (other.kinopubID, other.season, other.episode)
  }

  public init(kinopubID: Int, season: Int?, episode: Int?, duration: TimeInterval? = nil) {
    self.kinopubID = kinopubID
    self.season = season
    self.episode = episode
    self.duration = duration
  }
}

/// When the viewer says they watched what they rate.
public enum WatchedMoment: Equatable, Sendable {
  case now
  case date(Date)
  /// Watched, the day forgotten.
  case unknown
}

/// An episode in TMDB's numbering, as the services count them.
public struct EpisodeNumber: Codable, Hashable, Sendable {
  public var season: Int
  public var episode: Int

  public init(season: Int, episode: Int) {
    self.season = season
    self.episode = episode
  }
}

/// What is rated or marked, in TMDB's numbering. `season` and `episode` nil: the title.
public struct TrackerSubject: Equatable, Sendable {
  public var itemID: Int
  public var isSeries: Bool
  public var season: Int?
  public var episode: Int?
  /// The series has one season: its rating is the season's on the anime services.
  public var isSingleSeason: Bool

  public init(itemID: Int, isSeries: Bool, season: Int? = nil, episode: Int? = nil, isSingleSeason: Bool = false) {
    self.itemID = itemID
    self.isSeries = isSeries
    self.season = season
    self.episode = episode
    self.isSingleSeason = isSingleSeason
  }

  public var animeSeason: Int? { season ?? (isSingleSeason ? 1 : nil) }
}

/// One thing to tell one tracker, as the queue keeps it on disk. The names of the fields are
/// the file's: a queue written by an earlier version has to read.
public struct TrackerJob: Codable, Identifiable, Equatable, Sendable {
  public var id = UUID()
  public var service: ProviderID
  public var kinopubID: Int
  public var season: Int?
  public var episode: Int?
  public var watchedAt: Date
  public var attempts = 0
  public var notBefore = Date.distantPast
  // Optional, so a queue kept by an earlier version still reads.
  /// A rating, not a watched mark: 1–10, or 0 for one taken back.
  public var score: Int?
  /// Set with `score` or `plays`: a whole series has no `season` to tell it from a film.
  public var isSeries: Bool?
  /// A mark the viewer dated: the episodes it covers, none for a film.
  public var plays: [EpisodeNumber]?
  /// When it was watched; nil with `plays` when the viewer doesn't remember.
  public var playedAt: Date?

  public init(service: ProviderID, kinopubID: Int, season: Int? = nil, episode: Int? = nil, watchedAt: Date) {
    self.service = service
    self.kinopubID = kinopubID
    self.season = season
    self.episode = episode
    self.watchedAt = watchedAt
  }

  /// The same thing told to the same service, so `other` can stand in for this. A dated
  /// mark only when `other` covers all its episodes: a season's next mark has just the new ones.
  public func repeats(_ other: TrackerJob) -> Bool {
    guard service == other.service, kinopubID == other.kinopubID, season == other.season, episode == other.episode,
          (score == nil) == (other.score == nil), (plays == nil) == (other.plays == nil) else { return false }
    return Set(plays ?? []).isSubset(of: other.plays ?? [])
  }
}
