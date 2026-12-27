import CoreModels
import Foundation

/// Trakt: what plays as it happens, a dated history and ratings of anything
/// (`/scrobble`, `/sync/history`, `/sync/ratings`).
public struct TraktTracker: Tracker {
  public let id = ProviderID.trakt
  public let scrobbles = true
  private let clientID: String?
  private let connection: TrackerConnection

  public init(clientID: String?, connection: TrackerConnection) {
    self.clientID = clientID
    self.connection = connection
  }

  public func rates(_ subject: TrackerSubject) -> Bool { true }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    let known = WatchHistoryBodies.commonIDs(ids, isSeries: job.isOfSeries)
    if let score = job.score {
      guard let body = WatchHistoryBodies.rating(known, isSeries: job.isOfSeries, season: job.season,
                                                 episode: job.episode, score: score, ratedAt: job.watchedAt)
      else { return .drop }
      return await post(score > 0 ? "sync/ratings" : "sync/ratings/remove", body)
    }
    if let plays = job.plays {
      let when = job.playedAt.map(WatchHistoryBodies.iso) ?? "unknown"
      guard let body = WatchHistoryBodies.plays(known, isSeries: job.isOfSeries, plays: plays,
                                                stamp: ["watched_at": when]) else { return .drop }
      return await post("sync/history", body)
    }
    // An end the scrobble could not deliver.
    guard let body = WatchHistoryBodies.history(known, season: job.season, episode: job.episode,
                                                isSeries: job.isOfSeries, watchedAt: job.watchedAt) else { return .drop }
    return await post("sync/history", body)
  }

  public func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                       ids: [String: String]) async -> TrackerOutcome {
    // No id they know: kept, our catalogue may learn one.
    guard let body = WatchHistoryBodies.scrobble(ids: ids, item: item, progress: progress) else { return .retry }
    return await post("scrobble/\(action.rawValue)", body)
  }

  private func post(_ path: String, _ body: [String: Any]) async -> TrackerOutcome {
    guard let clientID else { return .drop }
    return await connection.post(URL(string: "https://api.trakt.tv")!.appending(path: path), body: body,
                                 label: "Trakt \(path)") { token in
      ["Content-Type": "application/json", "trakt-api-version": "2", "trakt-api-key": clientID,
       "Authorization": "Bearer \(token)"]
    }
  }
}

public extension ProviderID {
  static let trakt: ProviderID = "trakt"
}
