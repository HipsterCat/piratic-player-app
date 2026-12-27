import CoreModels
import Foundation
import PiraticMedia
import PiraticMetadata

/// **soap4.me as a playback source.** A series is asked by soap4.me's own id
/// (`TitleQuery.keys`), a film by its soap4.me id or, through the worker, by IMDb and
/// Kinopoisk. Episodes are numbered as TMDB / TVmaze number them.
public struct Soap4meProvider: PlaybackProvider {
  /// Whose subscription plays.
  public enum Account: Sendable {
    /// The viewer's own, straight from the device.
    case viewer(Soap4meAccountClient)
    /// The worker's, on the owner's devices.
    case worker(Worker)
  }

  public struct Worker: Sendable {
    let episode: @Sendable (_ sid: Int, _ season: Int, _ episode: Int, _ eid: Int?) async -> Soap4mePlayback?
    let film: @Sendable (_ imdb: String?, _ kp: Int?) async -> Soap4meMoviePlayback?

    public init(episode: @escaping @Sendable (_ sid: Int, _ season: Int, _ episode: Int, _ eid: Int?) async -> Soap4mePlayback?,
                film: @escaping @Sendable (_ imdb: String?, _ kp: Int?) async -> Soap4meMoviePlayback?) {
      self.episode = episode
      self.film = film
    }
  }

  /// The voice (`Soap4mePlayback.File.translate`) and quality to open when no file is picked.
  public struct Preference: Sendable {
    public var voice: Int?
    public var quality: Int?

    public init(voice: Int? = nil, quality: Int? = nil) {
      self.voice = voice
      self.quality = quality
    }
  }

  public let id: ProviderID = .soap4me
  public let displayName = "soap4.me"

  public let account: Account
  private let preference: Preference
  private let files: @Sendable (_ sid: Int) async -> [String: [Soap4mePlayback.File]]

  /// - Parameter files: a series' files by `Soap4meSource.episodeKey`.
  public init(account: Account, preference: Preference = Preference(),
              files: @escaping @Sendable (_ sid: Int) async -> [String: [Soap4mePlayback.File]]) {
    self.account = account
    self.preference = preference
    self.files = files
  }

  // MARK: What it has

  public func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
    guard Self.has(target, in: title.kind) else { return [] }
    guard title.kind != .movie else {
      return try await film(title).map { [Offer(provider: id, key: $0.key, access: [.inApp])] } ?? []
    }
    guard let sid = title.keys[id].flatMap({ Int($0) }) else { return [] }
    let all = await files(sid)
    let found: [Soap4mePlayback.File]
    if case .episode(let season, let number) = target {
      found = all[Soap4meSource.episodeKey(season: season, episode: number)] ?? []
    } else {
      found = all.values.flatMap { $0 }
    }
    guard !found.isEmpty else { return [] }
    return [Offer(provider: id, key: String(sid), access: [.inApp],
                  qualities: Set(found.compactMap { Self.quality($0.quality) }))]
  }

  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
    guard Self.has(target, in: title.kind) else { return [] }
    guard title.kind != .movie else {
      return try await film(title).map { [PlaybackStream(provider: id, key: $0.key, target: .title)] } ?? []
    }
    guard let sid = title.keys[id].flatMap({ Int($0) }) else { return [] }
    let all = await files(sid)
    guard let (season, number) = Self.numbers(target, in: all) else { return [] }
    return (all[Soap4meSource.episodeKey(season: season, episode: number)] ?? []).map { file in
      PlaybackStream(provider: id, key: Video.episode(sid: sid, season: season, episode: number, eid: file.eid).key,
                     target: .episode(season: season, number: number), quality: Self.quality(file.quality),
                     voice: .init(id: String(file.translate)), name: file.qualityName)
    }
  }

  /// A film has no episodes, and nothing here has versions.
  private static func has(_ target: PlayTarget, in kind: MediaKind) -> Bool {
    switch target {
    case .title: true
    case .episode: kind != .movie
    case .version: false
    }
  }

  /// A film has one file. Nil when the account can't be asked for it or has none.
  private func film(_ title: TitleQuery) async throws -> Video? {
    switch account {
    case .viewer: return title.keys[id].flatMap { Int($0) }.map { .film(id: $0) }
    case .worker(let worker):
      let imdb = title.id(.imdb), kp = title.id(.kinopoisk).flatMap { Int($0) }
      guard imdb != nil || kp != nil, await worker.film(imdb, kp) != nil else { return nil }
      return .filmByIDs(imdb: imdb, kinopoisk: kp)
    }
  }

  /// `.title` is the first episode there is, a special only when there is nothing else.
  private static func numbers(_ target: PlayTarget, in files: [String: [Soap4mePlayback.File]]) -> (Int, Int)? {
    switch target {
    case .episode(let season, let number): return (season, number)
    case .version: return nil
    case .title:
      let all = files.filter { !$0.value.isEmpty }.keys.compactMap(Soap4meSource.numbers(ofKey:)).sorted { $0 < $1 }
      return (all.first { $0.season > 0 } ?? all.first).map { ($0.season, $0.episode) }
    }
  }

  static func quality(_ number: Int) -> Offer.Quality? {
    [1: .sd, 2: .hd, 3: .fullHD, 4: .uhd][number]
  }

  // MARK: Playing it

  /// The stream of a video, `Video.episode` without a file being the preferred one.
  public func stream(of video: Video) -> PlaybackStream {
    let target: PlayTarget = if case .episode(_, let season, let episode, _) = video {
      .episode(season: season, number: episode)
    } else {
      .title
    }
    return PlaybackStream(provider: id, key: video.key, target: target)
  }

  public func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
    guard stream.provider == id, let video = Video(key: stream.key) else { throw Soap4meAccountClient.Failure.notFound }
    switch (video, account) {
    case (.episode(let sid, let season, let episode, let eid), .viewer(let client)):
      return request(try await client.playback(sid: sid, season: season, episode: episode, eid: eid,
                                               translate: preference.voice, quality: preference.quality))
    case (.episode(let sid, let season, let episode, let eid), .worker(let worker)):
      var chosen = eid
      if chosen == nil {
        let known = await files(sid)[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
        chosen = Soap4meSource.pick(known, translate: preference.voice, quality: preference.quality)?.eid
      }
      guard let found = await worker.episode(sid, season, episode, chosen) else { throw Soap4meAccountClient.Failure.notFound }
      return request(found)
    case (.film(let id), .viewer(let client)):
      return request(try await client.moviePlayback(id: id))
    case (.filmByIDs(let imdb, let kp), .worker(let worker)):
      guard let found = await worker.film(imdb, kp) else { throw Soap4meAccountClient.Failure.notFound }
      return request(found)
    case (.film, .worker), (.filmByIDs, .viewer):
      throw Soap4meAccountClient.Failure.notFound
    }
  }

  private func request(_ found: Soap4mePlayback) -> PlaybackRequest {
    PlaybackRequest(stream: stream(of: .episode(sid: found.sid, season: found.season, episode: found.episode, eid: found.eid)),
                    url: found.streamURL, subtitles: Self.subtitles(found.subtitles),
                    resumeAt: found.startFrom > 0 ? TimeInterval(found.startFrom) : nil, title: found.title)
  }

  private func request(_ found: Soap4meMoviePlayback) -> PlaybackRequest {
    PlaybackRequest(stream: stream(of: .film(id: found.id)), url: found.streamURL,
                    subtitles: Self.subtitles(found.subtitles),
                    resumeAt: found.startFrom > 0 ? found.startFrom : nil, title: found.title)
  }

  private static func subtitles(_ files: [Soap4meSubtitle]) -> [PlaybackRequest.Subtitle] {
    files.map { .init(url: $0.url, language: $0.language) }
  }
}

extension Soap4meProvider {
  /// What a stream's key names.
  public enum Video: Hashable, Sendable {
    /// Without `eid`, the file `Preference` picks.
    case episode(sid: Int, season: Int, episode: Int, eid: Int?)
    case film(id: Int)
    /// The worker finds the film by these.
    case filmByIDs(imdb: String?, kinopoisk: Int?)

    public var key: String {
      switch self {
      case .episode(let sid, let season, let episode, let eid):
        "episode/\(sid)/\(season)/\(episode)/\(eid.map(String.init) ?? "")"
      case .film(let id): "film/\(id)"
      case .filmByIDs(let imdb, let kp): "film-by-ids/\(imdb ?? "")/\(kp.map(String.init) ?? "")"
      }
    }

    public init?(key: String) {
      let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      switch (parts.first, parts.count) {
      case ("episode", 5):
        guard let sid = Int(parts[1]), let season = Int(parts[2]), let episode = Int(parts[3]) else { return nil }
        self = .episode(sid: sid, season: season, episode: episode, eid: Int(parts[4]))
      case ("film", 2):
        guard let id = Int(parts[1]) else { return nil }
        self = .film(id: id)
      case ("film-by-ids", 3):
        self = .filmByIDs(imdb: parts[1].isEmpty ? nil : parts[1], kinopoisk: Int(parts[2]))
      default: return nil
      }
    }
  }
}
