import CoreModels
import Foundation
import OSLog
import PiraticLogging
import PiraticMetadata

/// Shikimori: the viewer's rate for the anime (`/api/v2/user_rates`), found by its
/// MyAnimeList id.
public struct ShikimoriTracker: Tracker {
  public let id = ProviderID.shikimori
  private let seasons: AnimeSeasonIDs
  private let userID: @Sendable () -> Int?
  private let connection: TrackerConnection
  private let api = ShikimoriOAuth.apiBaseURL.appending(path: "v2/user_rates")

  public init(seasons: AnimeSeasonIDs, userID: @escaping @Sendable () -> Int?, connection: TrackerConnection) {
    self.seasons = seasons
    self.userID = userID
    self.connection = connection
  }

  public func rates(_ subject: TrackerSubject) -> Bool { subject.isAnimeEntry }
  public func ratedSeason(of subject: TrackerSubject) -> Int? { subject.animeSeason }

  public func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
                    at moment: WatchedMoment) -> [TrackerJob] {
    AnimeList.marks(job, of: subject, plays: plays)
  }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    let token: String
    switch await connection.access() {
    case .token(let known): token = known
    case .renewing: return .retry
    case .signedOut: return .drop
    }
    guard let userID = userID(), let mal = ids["mal"].flatMap(Int.init) else { return .drop }
    if let score = job.score { return await rate(score, mal: mal, season: job.season, userID: userID, token: token) }
    return await mark(job, mal: mal, userID: userID, token: token)
  }

  private struct Rate: Decodable { let id: Int; let episodes: Int?; let status: String? }

  /// Created as «watching», its episode count raised to this one, never lowered.
  private func mark(_ job: TrackerJob, mal: Int, userID: Int, token: String) async -> TrackerOutcome {
    guard let episode = AnimeList.episode(of: job),
          let target = await AnimeList.entry(mal: mal, season: job.season, in: seasons)?.mal else { return .drop }
    switch await rate(of: target, userID: userID, token: token) {
    case .failure(let outcome): return outcome
    case .success(let existing?):
      guard (existing.episodes ?? 0) < episode else { return .done }
      var fields: [String: Any] = ["episodes": episode]
      if existing.status == "planned" { fields["status"] = "watching" }
      return await write(existing.id, fields, token: token)
    case .success(nil):
      return await write(nil, ["user_id": userID, "target_id": target, "target_type": "Anime",
                               "episodes": episode, "status": "watching"], token: token)
    }
  }

  /// The list entry's score. With no entry yet one is made: a film as completed, a season
  /// as being watched.
  private func rate(_ score: Int, mal: Int, season: Int?, userID: Int, token: String) async -> TrackerOutcome {
    guard let target = await AnimeList.entry(mal: mal, season: season, in: seasons)?.mal else { return .drop }
    switch await rate(of: target, userID: userID, token: token) {
    case .failure(let outcome): return outcome
    case .success(let existing?): return await write(existing.id, ["score": score], token: token)
    case .success(nil):
      guard score > 0 else { return .done }
      return await write(nil, ["user_id": userID, "target_id": target, "target_type": "Anime", "score": score,
                               "status": season == nil ? "completed" : "watching"], token: token)
    }
  }

  private enum Found { case success(Rate?), failure(TrackerOutcome) }

  private func rate(of target: Int, userID: Int, token: String) async -> Found {
    var list = URLComponents(url: api, resolvingAgainstBaseURL: false)!
    list.queryItems = [URLQueryItem(name: "user_id", value: String(userID)),
                       URLQueryItem(name: "target_id", value: String(target)),
                       URLQueryItem(name: "target_type", value: "Anime")]
    guard let (data, status) = try? await call(list.url!, method: "GET", token: token, body: nil) else { return .failure(.retry) }
    guard status == 200 else { return .failure(TrackerConnection.outcome(status: status)) }
    return .success((try? JSONDecoder().decode([Rate].self, from: data))?.first)
  }

  private func write(_ id: Int?, _ fields: [String: Any], token: String) async -> TrackerOutcome {
    let url = id.map { api.appending(path: String($0)) } ?? api
    return TrackerConnection.outcome(status: try? await call(url, method: id == nil ? "POST" : "PATCH", token: token,
                                                             body: ["user_rate": fields]).1)
  }

  private func call(_ url: URL, method: String, token: String, body: [String: Any]?) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    ShikimoriOAuth.headers(accessToken: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
    let (data, status) = try await connection.send(request)
    if !(200..<300).contains(status) { Logger.app.error("Shikimori user_rates \(method, privacy: .public): HTTP \(status)") }
    return (data, status)
  }
}

public extension ProviderID {
  static let shikimori: ProviderID = "shikimori"
}
