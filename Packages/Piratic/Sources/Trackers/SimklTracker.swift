import CoreModels
import Foundation

/// Simkl: a history and ratings of films and whole series (`/sync/history`, `/sync/ratings`).
public struct SimklTracker: Tracker {
  public let id = ProviderID.simkl
  private let clientID: String?
  private let connection: TrackerConnection

  public init(clientID: String?, connection: TrackerConnection) {
    self.clientID = clientID
    self.connection = connection
  }

  public func rates(_ subject: TrackerSubject) -> Bool { subject.season == nil }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    let known = Self.knownIDs(ids)
    if let score = job.score {
      guard let body = WatchHistoryBodies.rating(known, isSeries: job.isOfSeries, season: job.season,
                                                 episode: job.episode, score: score, ratedAt: job.watchedAt)
      else { return .drop }
      return await post(score > 0 ? "sync/ratings" : "sync/ratings/remove", body)
    }
    if let plays = job.plays {
      // No «unknown» there: a mark without a date gets the day it arrives.
      let when: [String: Any] = job.playedAt.map { ["watched_at": WatchHistoryBodies.iso($0)] } ?? [:]
      guard let body = WatchHistoryBodies.plays(known, isSeries: job.isOfSeries, plays: plays, stamp: when)
      else { return .drop }
      return await post("sync/history", body)
    }
    guard let body = WatchHistoryBodies.history(known, season: job.season, episode: job.episode,
                                                isSeries: job.isOfSeries, watchedAt: job.watchedAt) else { return .drop }
    return await post("sync/history", body)
  }

  public static func knownIDs(_ ids: [String: String]) -> [String: Any] {
    var known: [String: Any] = [:]
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { known["imdb"] = imdb }
    // Our tmdb keys read movie/603 or tv/1399.
    if let tmdb = ids["tmdb"], let number = tmdb.split(separator: "/").last.flatMap({ Int($0) }) { known["tmdb"] = number }
    if let mal = ids["mal"].flatMap(Int.init) { known["mal"] = mal }
    if let kp = ids["kinopoisk"].flatMap(Int.init) { known["kinopoisk"] = kp }
    return known
  }

  /// Simkl asks every call for the app's id, name and version (api.simkl.org conventions).
  public static func appParameters(clientID: String) -> [URLQueryItem] {
    [URLQueryItem(name: "client_id", value: clientID),
     URLQueryItem(name: "app-name", value: "piratic"),
     URLQueryItem(name: "app-version", value: AppVersion.current)]
  }

  public static func headers(clientID: String) -> [String: String] {
    ["Accept": "application/json", "Content-Type": "application/json",
     "simkl-api-key": clientID, "User-Agent": "Piratic"]
  }

  private func post(_ path: String, _ body: [String: Any]) async -> TrackerOutcome {
    guard let clientID, var components = URLComponents(string: "https://api.simkl.com/\(path)") else { return .drop }
    components.queryItems = Self.appParameters(clientID: clientID)
    return await connection.post(components.url!, body: body, label: "Simkl \(path)") { token in
      Self.headers(clientID: clientID).merging(["Authorization": "Bearer \(token)"]) { $1 }
    }
  }
}

public extension ProviderID {
  static let simkl: ProviderID = "simkl"
}
