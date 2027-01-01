import Foundation

/// A cut of a film or an episode made by a viewer of Lampa: a plain MP4, open without an account.
public struct CubShot: Decodable, Equatable, Identifiable, Sendable {
  public let id: Int
  public let videoURL: URL
  public let stillURL: URL?
  /// Nil for a film, which CUB gives as season 0.
  public let season: Int?
  public let episode: Int?
  /// Where in the film or episode it was cut from.
  public let start: Double
  public let end: Double
  /// By the cut's own points: CUB gives no length, and the file is within a second of it.
  public var seconds: Double { end - start }

  enum CodingKeys: String, CodingKey {
    case id, season, episode, status
    case videoURL = "file", stillURL = "screen", start = "start_point", end = "end_point"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    guard try values.decode(String.self, forKey: .status) == "ready" else {
      throw DecodingError.dataCorruptedError(forKey: .status, in: values, debugDescription: "Not ready")
    }
    id = try values.decode(Int.self, forKey: .id)
    videoURL = try values.decode(URL.self, forKey: .videoURL)
    stillURL = try? values.decodeIfPresent(URL.self, forKey: .stillURL)
    season = (try? values.decode(Int.self, forKey: .season)).flatMap { $0 > 0 ? $0 : nil }
    episode = (try? values.decode(Int.self, forKey: .episode)).flatMap { $0 > 0 ? $0 : nil }
    start = try values.decode(Double.self, forKey: .start)
    end = try values.decode(Double.self, forKey: .end)
  }
}

public enum CubShots {
  /// The one to play unasked, over a poster: the earliest that gives nothing away. Viewers cut
  /// finales too, so a film's is from its first hour, a series' from its first three episodes;
  /// nil when every cut is from later on.
  public static func opening(of shots: [CubShot]) -> CubShot? {
    shots.filter { shot in
      guard shot.season != nil || shot.episode != nil else { return shot.start < 3600 }
      return (shot.season ?? 1) == 1 && (shot.episode ?? 1) <= 3
    }
    .min { ($0.episode ?? 0, $0.start) < ($1.episode ?? 0, $1.start) }
  }

  private struct Answer: Decodable {
    /// One that does not read leaves the others.
    struct One: Decodable {
      let shot: CubShot?
      init(from decoder: any Decoder) throws { shot = try? CubShot(from: decoder) }
    }

    let results: [One]
  }

  /// A title's shorts, in episode order. Empty when it has none; nil when CUB gave no answer,
  /// which is worth asking again. No sign-in needed.
  public static func shots(
    tmdbID: Int, isSeries: Bool,
    send: @Sendable (URLRequest) async throws -> (Data, Int) = { request in
      let (data, response) = try await URLSession.shared.data(for: request)
      return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
  ) async -> [CubShot]? {
    var request = URLRequest(url: CubSession.apiURL.appending(path: "shots/card/\(tmdbID)/\(isSeries ? "tv" : "movie")"))
    CubTracker.headers().forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    guard let (data, status) = try? await send(request), status == 200,
          let answer = try? JSONDecoder().decode(Answer.self, from: data) else { return nil }
    return answer.results.compactMap(\.shot)
  }
}
