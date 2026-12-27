import CoreModels
import Foundation
import PiraticMetadata

/// AniList: the viewer's list entry for the anime, over GraphQL.
public struct AniListTracker: Tracker {
  public static let graphQLURL = URL(string: "https://graphql.anilist.co")!

  public let id = ProviderID.anilist
  private let seasons: AnimeSeasonIDs
  private let connection: TrackerConnection

  public init(seasons: AnimeSeasonIDs, connection: TrackerConnection) {
    self.seasons = seasons
    self.connection = connection
  }

  public func rates(_ subject: TrackerSubject) -> Bool { subject.isAnimeEntry }
  public func ratedSeason(of subject: TrackerSubject) -> Int? { subject.animeSeason }

  public func marks(_ job: TrackerJob, of subject: TrackerSubject, plays: [EpisodeNumber],
                    at moment: WatchedMoment) -> [TrackerJob] {
    AnimeList.marks(job, of: subject, plays: plays)
  }

  public func send(_ job: TrackerJob, ids: [String: String]) async -> TrackerOutcome {
    // Its token lives a year and is not renewed: without one there is nothing to wait for.
    guard case .token(let token) = await connection.access(), let mal = ids["mal"].flatMap(Int.init) else { return .drop }
    if let score = job.score { return await rate(score, mal: mal, season: job.season, token: token) }
    return await mark(job, mal: mal, token: token)
  }

  private struct Answer: Decodable {
    struct DataBlock: Decodable {
      struct Media: Decodable {
        struct Entry: Decodable { let progress: Int?; let status: String? }
        let id: Int
        let episodes: Int?
        let mediaListEntry: Entry?
      }
      let Media: Media?
    }
    let data: DataBlock?
  }

  /// Progress raised to this episode, never lowered; CURRENT, or COMPLETED at the last episode.
  private func mark(_ job: TrackerJob, mal: Int, token: String) async -> TrackerOutcome {
    guard let episode = AnimeList.episode(of: job),
          let entry = await AnimeList.entry(mal: mal, season: job.season, in: seasons) else { return .drop }
    let query = entry.anilist == nil
      ? "query($mal:Int){Media(idMal:$mal,type:ANIME){id episodes mediaListEntry{progress status}}}"
      : "query($id:Int){Media(id:$id,type:ANIME){id episodes mediaListEntry{progress status}}}"
    let variables: [String: any Sendable] = entry.anilist.map { ["id": $0] } ?? ["mal": entry.mal]
    guard let (data, status) = try? await graphQL(query, variables, token: token) else { return .retry }
    guard status == 200 else { return TrackerConnection.outcome(status: status) }
    guard let media = (try? JSONDecoder().decode(Answer.self, from: data))?.data?.Media else { return .drop }
    if let entry = media.mediaListEntry, (entry.progress ?? 0) >= episode, entry.status != "PLANNING" { return .done }
    let completes = media.episodes.map { episode >= $0 } ?? false
    let mutation = "mutation($id:Int,$progress:Int,$status:MediaListStatus){SaveMediaListEntry(mediaId:$id,progress:$progress,status:$status){id}}"
    let current = media.mediaListEntry?.status == "REPEATING" ? "REPEATING" : "CURRENT"
    let saved = try? await graphQL(mutation, ["id": media.id, "progress": episode,
                                              "status": completes ? "COMPLETED" : current], token: token)
    return TrackerConnection.outcome(status: saved?.1)
  }

  private func rate(_ score: Int, mal: Int, season: Int?, token: String) async -> TrackerOutcome {
    guard let entry = await AnimeList.entry(mal: mal, season: season, in: seasons) else { return .drop }
    let query = entry.anilist == nil
      ? "query($id:Int){Media(idMal:$id,type:ANIME){id mediaListEntry{status}}}"
      : "query($id:Int){Media(id:$id,type:ANIME){id mediaListEntry{status}}}"
    guard let (data, status) = try? await graphQL(query, ["id": entry.anilist ?? entry.mal], token: token)
    else { return .retry }
    guard status == 200 else { return TrackerConnection.outcome(status: status) }
    guard let media = (try? JSONDecoder().decode(Answer.self, from: data))?.data?.Media else { return .drop }
    if media.mediaListEntry == nil, score == 0 { return .done }
    let mutation = "mutation($id:Int,$score:Int,$status:MediaListStatus){SaveMediaListEntry(mediaId:$id,scoreRaw:$score,status:$status){id}}"
    guard let (saved, savedStatus) = try? await graphQL(mutation, [
      "id": media.id, "score": score * 10,
      "status": media.mediaListEntry?.status ?? (season == nil ? "COMPLETED" : "CURRENT"),
    ], token: token) else { return .retry }
    return Self.outcome(saved, status: savedStatus)
  }

  /// GraphQL can refuse inside a 200: its own `errors`, each with a status or none.
  public static func outcome(_ data: Data, status: Int) -> TrackerOutcome {
    struct Answer: Decodable {
      struct Failure: Decodable { let status: Int? }
      let errors: [Failure]?
    }
    guard (200..<300).contains(status), let errors = (try? JSONDecoder().decode(Answer.self, from: data))?.errors,
          !errors.isEmpty else { return TrackerConnection.outcome(status: status) }
    return errors.allSatisfy { TrackerConnection.outcome(status: $0.status) == .drop } ? .drop : .retry
  }

  public static func request(_ query: String, variables: [String: any Sendable], token: String) throws -> URLRequest {
    var request = URLRequest(url: graphQLURL)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
    return request
  }

  private func graphQL(_ query: String, _ variables: [String: any Sendable], token: String) async throws -> (Data, Int) {
    try await connection.send(Self.request(query, variables: variables, token: token))
  }
}

public extension ProviderID {
  static let anilist: ProviderID = "anilist"
}
