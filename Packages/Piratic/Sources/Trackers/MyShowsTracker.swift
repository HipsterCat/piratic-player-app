import CoreModels
import Foundation

/// MyShows' watch API (docs/providers/myshows.md): a player's start, pause and stop. No
/// ratings and no dates.
public struct MyShowsTracker: Tracker {
  public static let apiURL = URL(string: "https://myshows.me/scrobble")!

  public let id = ProviderID.myshows
  public let scrobbles = true
  private let connection: TrackerConnection

  public init(connection: TrackerConnection) { self.connection = connection }

  public func rates(_ subject: TrackerSubject) -> Bool { false }

  public func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
                    at moment: WatchedMoment) -> [TrackerJob] {
    // Its call is a player's «stop»: one film or episode, and only now.
    guard moment == .now, !subject.isSeries || subject.episode != nil else { return [] }
    var job = job
    job.plays = plays
    return [job]
  }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    if job.score != nil { return .drop }
    return await scrobble(.stop, item: job.scrobbleItem, progress: 100, ids: ids)
  }

  public func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                       ids: [String: String]) async -> TrackerOutcome {
    guard let body = Self.watchBody(ids: ids, season: item.season, episode: item.episode, progress: progress) else {
      // No id MyShows knows: kept while signed in, our catalogue may learn one.
      return await connection.access() == .signedOut ? .drop : .retry
    }
    return await connection.post(Self.apiURL.appending(path: action.rawValue), body: body,
                                 label: "MyShows \(action.rawValue)", headers: Self.headers)
  }

  public static func headers(token: String) -> [String: String] {
    ["Accept": "application/json", "Content-Type": "application/json",
     "User-Agent": "Piratic", "Authorization": "Bearer \(token)"]
  }

  /// `/start`, `/pause`, `/stop`: the film, or the show and the episode's numbers. MyShows
  /// finds the title by its ids, Kinopoisk's among them; tmdb and tvdb go as strings.
  public static func watchBody(ids: [String: String], season: Int?, episode: Int?, progress: Double) -> [String: Any]? {
    var known: [String: Any] = [:]
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { known["imdb"] = imdb }
    // Our tmdb keys read movie/603 or tv/1399.
    if let number = ids["tmdb"]?.split(separator: "/").last, Int(number) != nil { known["tmdb"] = String(number) }
    if season != nil, let tvdb = ids["tvdb"], Int(tvdb) != nil { known["tvdb"] = tvdb }
    if let kinopoisk = ids["kinopoisk"].flatMap(Int.init) { known["kinopoisk"] = kinopoisk }
    guard !known.isEmpty else { return nil }
    var body: [String: Any] = ["source_app": "piratic", "app_version": AppVersion.current,
                               "progress": (progress * 100).rounded() / 100]
    if let season {
      guard let episode else { return nil }
      body["show"] = ["ids": known]
      body["episode"] = ["season": season, "number": episode]
    } else {
      body["movie"] = ["ids": known]
    }
    return body
  }
}

public extension ProviderID {
  static let myshows: ProviderID = "myshows"
}
