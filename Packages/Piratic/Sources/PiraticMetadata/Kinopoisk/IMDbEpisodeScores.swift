import Foundation

/// IMDb's score of each episode, from the worker's daily copy of IMDb's datasets
/// (`GET /v1/imdb/{tt}/episodes`, D1 `imdb_title`, refreshed by its cron every day).
///
/// The title card (`/v2/title`) carries the same numbers, but the title page reads TMDB by
/// default, so the episode Info sheet showed MyShows alone (Sasha 2026-12-07, Breaking Bad
/// 1x03: IMDb 8.7 from 63k votes was in D1 all along). `MetadataService.schedule` lays them
/// over whichever source answered, so the rail, the hero and the sheet all have them.
public enum IMDbEpisodeScores {
  public struct Score: Sendable, Hashable {
    public let rating: Double
    public let votes: Int
    /// The episode's own «tt…».
    public var id: String? = nil
  }

  /// `season × episode` in IMDb's numbering.
  public struct Key: Sendable, Hashable {
    public let season: Int
    public let episode: Int

    public init(season: Int, episode: Int) {
      self.season = season
      self.episode = episode
    }
  }

  struct DTO: Decodable, Sendable {
    struct Row: Decodable, Sendable {
      let id: String?
      let season: Int?
      let episode: Int?
      let rating: Double?
      let votes: Int?
      /// IMDb's plot of the episode (English), on rows the worker read live (2026-12-15).
      let plot: String?
    }
    let episodes: [Row]
  }

  /// IMDb's plots by episode, for the very last synopsis rung (Sasha 2026-12-15, «Dexter:
  /// Resurrection» 2x09: imdb.com had one, every other source none). The still rides the
  /// worker's thumbnail route, which tries IMDb last too.
  static func plots(from dto: DTO) -> [Key: String] {
    var out: [Key: String] = [:]
    for row in dto.episodes {
      guard let season = row.season, let episode = row.episode,
            let plot = row.plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty else { continue }
      out[Key(season: season, episode: episode)] = plot
    }
    return out
  }

  static func scores(from dto: DTO) -> [Key: Score] {
    var out: [Key: Score] = [:]
    for row in dto.episodes {
      guard let season = row.season, let episode = row.episode,
            let rating = row.rating, rating > 0, rating <= 10,
            let votes = row.votes, votes > 0 else { continue }
      out[Key(season: season, episode: episode)] = Score(rating: rating, votes: votes,
                                                         id: row.id.flatMap { $0.hasPrefix("tt") ? $0 : nil })
    }
    return out
  }

  /// The scores on the episodes whose numbers IMDb shares. A season IMDb numbers another
  /// way (merged seasons, specials counted in) is left alone: IMDb's rated episodes may not
  /// outnumber the list's by more than two (or a fifth), or 1x03 would read another's score.
  public static func overlay(_ episodes: [EpisodeSchedule], with scores: [Key: Score],
                             plots: [Key: String] = [:]) -> [EpisodeSchedule] {
    guard !scores.isEmpty || !plots.isEmpty, !episodes.isEmpty else { return episodes }
    var imdbCounts: [Int: Int] = [:]
    for key in Set(scores.keys).union(plots.keys) { imdbCounts[key.season, default: 0] += 1 }
    // The list may hold a row per language for one episode: count distinct numbers.
    let listCounts = Dictionary(grouping: episodes, by: \.seasonNumber)
      .mapValues { Set($0.map(\.episodeNumber)).count }
    func agrees(_ season: Int) -> Bool {
      guard let imdb = imdbCounts[season], let list = listCounts[season] else { return false }
      // Only rated episodes are counted, so fewer is a season still airing; far more is a
      // season IMDb numbers another way (TMDB's split or absolute numbering).
      return imdb - list <= max(2, list / 5)
    }
    return episodes.map { episode in
      guard agrees(episode.seasonNumber) else { return episode }
      let key = Key(season: episode.seasonNumber, episode: episode.episodeNumber)
      var out = episode
      if out.imdbID == nil { out.imdbID = scores[key]?.id }
      if out.imdbRating == nil, let score = scores[key] {
        out.imdbRating = score.rating
        out.imdbVotes = score.votes
      }
      // Only where no source had a synopsis: IMDb's is the last rung.
      if out.overview?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false, let plot = plots[key] {
        out.overview = plot
        out.overviewSource = "IMDb"
      }
      return out
    }
  }
}

extension KinopoiskLiveRatingsSource {
  private static let episodeScoresTTL: TimeInterval = 6 * 60 * 60
  /// The worker's «none» is asked again sooner: a series kino.pub added today gets its scores
  /// within minutes now (the worker reads IMDb live), so a 404 must not hide them for 6 h
  /// (Sasha 2026-12-15, «Blue Murder Motel» 1x04).
  private static let episodeScoresMissTTL: TimeInterval = 30 * 60

  /// IMDb's episode scores of a series, by its IMDb id. Empty when the worker has none
  /// (a series the catalogue does not know yet) or cannot be reached.
  public func imdbEpisodeScores(series imdb: String) async -> [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score] {
    await imdbEpisodeData(series: imdb).scores
  }

  /// IMDb's episode scores and plots of a series from one worker answer.
  public func imdbEpisodeData(series imdb: String) async -> (scores: [IMDbEpisodeScores.Key: IMDbEpisodeScores.Score],
                                                            plots: [IMDbEpisodeScores.Key: String]) {
    guard imdb.hasPrefix("tt"), imdb.count > 2, let base = workerBaseURL else { return ([:], [:]) }
    let url = base.appending(path: "v1/imdb/\(imdb)/episodes")
    let key = "imdbEpisodes/\(imdb)"
    if let held = await workerCache.entry(for: key, ttl: .infinity), held.isNegative,
       Date().timeIntervalSince(held.storedAt) >= Self.episodeScoresMissTTL {
      await workerCache.remove(key: key)
    }
    let entry = await workerCache.deduped(key: key, ttl: Self.episodeScoresTTL,
                                          serveStale: true) { [workerClient] in
      do {
        return MetadataCache.Entry(payload: try await workerClient.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    guard let entry, !entry.isNegative,
          let dto = try? workerClient.decode(IMDbEpisodeScores.DTO.self, from: entry.payload) else { return ([:], [:]) }
    return (IMDbEpisodeScores.scores(from: dto), IMDbEpisodeScores.plots(from: dto))
  }
}

/// One episode's scores on Rotten Tomatoes (critics' Tomatometer) and Metacritic (its users),
/// from the worker's `GET /v1/ratings/episode` (Sasha 2026-12-07). Older shows usually have no
/// episode Tomatometer; Metacritic users vote on most episodes, if only a few dozen.
public struct EpisodeSiteRatings: Sendable, Hashable {
  public var rottenTomatoes: Double?
  public var rottenTomatoesVotes: Int?
  public var metacriticUser: Double?
  public var metacriticUserVotes: Int?

  public var isEmpty: Bool { rottenTomatoes == nil && metacriticUser == nil }

  struct DTO: Decodable, Sendable {
    struct Score: Decodable, Sendable {
      let score: Double?
      let votes: Int?
    }
    struct Rotten: Decodable, Sendable {
      let critics: Score?
    }
    let rottenTomatoes: Rotten?
    let metacriticUser: Score?

    enum CodingKeys: String, CodingKey {
      case rottenTomatoes = "rotten_tomatoes"
      case metacriticUser = "metacritic_user"
    }

    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      // Read apart: an odd shape on one site drops only that site.
      rottenTomatoes = try? c.decodeIfPresent(Rotten.self, forKey: .rottenTomatoes)
      metacriticUser = try? c.decodeIfPresent(Score.self, forKey: .metacriticUser)
    }
  }

  init(_ dto: DTO) {
    if let rt = dto.rottenTomatoes?.critics, let score = rt.score, score >= 0, score <= 100,
       let votes = rt.votes, votes > 0 {
      rottenTomatoes = score
      rottenTomatoesVotes = votes
    }
    if let mc = dto.metacriticUser, let score = mc.score, score > 0, score <= 10,
       let votes = mc.votes, votes > 0 {
      metacriticUser = score
      metacriticUserVotes = votes
    }
  }
}

extension KinopoiskLiveRatingsSource {
  private static let episodeSitesTTL: TimeInterval = 12 * 60 * 60

  /// Rotten Tomatoes' and Metacritic's scores of one episode, by the series' IMDb id.
  public func episodeSiteRatings(series imdb: String, season: Int, episode: Int,
                                 kinopub: Int?) async -> EpisodeSiteRatings? {
    guard imdb.hasPrefix("tt"), imdb.count > 2, let base = workerBaseURL else { return nil }
    var components = URLComponents(url: base.appending(path: "v1/ratings/episode"), resolvingAgainstBaseURL: false)
    var query = [URLQueryItem(name: "imdb", value: imdb),
                 URLQueryItem(name: "season", value: String(season)),
                 URLQueryItem(name: "episode", value: String(episode))]
    if let kinopub, kinopub > 0 { query.append(URLQueryItem(name: "kinopub", value: String(kinopub))) }
    components?.queryItems = query
    guard let url = components?.url else { return nil }
    let entry = await workerCache.deduped(key: "episodeSites/\(imdb)/\(season)/\(episode)", ttl: Self.episodeSitesTTL,
                                          serveStale: true) { [workerClient] in
      do {
        return MetadataCache.Entry(payload: try await workerClient.getData(url: url))
      } catch {
        return nil
      }
    }
    guard let entry, !entry.isNegative,
          let dto = try? JSONDecoder().decode(EpisodeSiteRatings.DTO.self, from: entry.payload) else { return nil }
    let ratings = EpisodeSiteRatings(dto)
    return ratings.isEmpty ? nil : ratings
  }
}
