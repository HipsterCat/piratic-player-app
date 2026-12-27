import CoreModels
import Foundation

/// WeTrakr: Trakt's bodies with its own dates (`tracked_at`), docs/providers/wetrakr.md.
public struct WetrakrTracker: Tracker {
  public static let apiURL = URL(string: "https://api.wetrakr.com")!

  public let id = ProviderID.wetrakr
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
                                                 episode: job.episode, score: score, ratedAt: nil)
      else { return .drop }
      return await post(score > 0 ? "sync/ratings" : "sync/ratings/remove", body)
    }
    if let plays = job.plays {
      let when: [String: Any] = job.playedAt.map { ["tracked_at": WatchHistoryBodies.iso($0)] } ?? ["tracked_at_unknown": true]
      guard let body = WatchHistoryBodies.plays(known, isSeries: job.isOfSeries, plays: plays,
                                                stamp: when.merging(["status": "watched"]) { $1 }) else { return .drop }
      return await post("sync/tracking", body)
    }
    guard let body = WatchHistoryBodies.scrobble(ids: ids, item: job.scrobbleItem, progress: 100) else { return .drop }
    return await post("scrobble/stop", body)
  }

  public func scrobble(_ action: ScrobbleAction, item: ScrobbleItem, progress: Double,
                       ids: [String: String]) async -> TrackerOutcome {
    guard let body = WatchHistoryBodies.scrobble(ids: ids, item: item, progress: progress) else { return .retry }
    return await post("scrobble/\(action.rawValue)", body)
  }

  public static func headers(clientID: String, token: String? = nil) -> [String: String] {
    var headers = ["Accept": "application/json", "Content-Type": "application/json",
                   "wetrakr-api-key": clientID, "wetrakr-api-version": "1", "User-Agent": "Piratic"]
    if let token { headers["Authorization"] = "Bearer \(token)" }
    return headers
  }

  private func post(_ path: String, _ body: [String: Any]) async -> TrackerOutcome {
    guard let clientID else { return .drop }
    return await connection.post(Self.apiURL.appending(path: path), body: body, label: "WeTrakr \(path)") { token in
      Self.headers(clientID: clientID, token: token)
    }
  }
}

public extension ProviderID {
  static let wetrakr: ProviderID = "wetrakr"
}
