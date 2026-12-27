import CoreModels
import Foundation
import PiraticMedia

/// **Filmix as a playback source.** A title is its page there (`TitleQuery.keys`), else the
/// one our worker matches by names and year. A stream is a voice in the best quality this
/// account plays: above it Filmix serves a placeholder.
public struct FilmixProvider: PlaybackProvider {
  public struct Account: Sendable {
    let token: String?
    let deviceID: String
    /// `FilmixClient.guestQuality`, `accountQuality` or `proQuality`.
    let qualityLimit: Int

    public init(token: String?, deviceID: String, qualityLimit: Int) {
      self.token = token
      self.deviceID = deviceID
      self.qualityLimit = qualityLimit
    }
  }

  public enum Failure: Error, Equatable {
    case notFound
    /// Filmix's CDN limits every file tried for this address; seconds until it doesn't.
    case rateLimited(retryAfter: TimeInterval?)
  }

  /// What a stream's key names.
  public struct Video: Hashable, Sendable {
    public struct Episode: Hashable, Sendable {
      public let season: Int
      public let number: Int

      public init(season: Int, number: Int) {
        self.season = season
        self.number = number
      }
    }

    public let page: Int
    /// Nil for a film.
    public let episode: Episode?
    /// `FilmixFile.voiceKey` of a picked voice, which is never swapped for another. Nil: the
    /// remembered one, else the first that plays.
    public let voice: String?

    public init(page: Int, episode: Episode? = nil, voice: String? = nil) {
      self.page = page
      self.episode = episode
      self.voice = voice
    }

    public var key: String {
      "\(page)/" + (episode.map { "\($0.season)x\($0.number)" } ?? "film") + (voice.map { "/\($0)" } ?? "")
    }

    public init?(key: String) {
      let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
      guard (2...3).contains(parts.count), let page = Int(parts[0]) else { return nil }
      var episode: Episode?
      if parts[1] != "film" {
        let numbers = parts[1].split(separator: "x").compactMap { Int($0) }
        guard numbers.count == 2 else { return nil }
        episode = Episode(season: numbers[0], number: numbers[1])
      }
      self.init(page: page, episode: episode, voice: parts.count == 3 ? parts[2] : nil)
    }
  }

  struct Service: Sendable {
    let page: @Sendable (_ title: TitleQuery) async throws -> Int?
    let post: @Sendable (_ page: Int) async throws -> FilmixPost
    let check: @Sendable (_ file: URL) async -> FilmixStreamCheck
  }

  /// How many files are checked before a play gives up.
  static let checkLimit = 4

  public let id: ProviderID = .filmix
  public let displayName = "Filmix"

  private let qualityLimit: Int
  private let voice: String?
  private let service: Service

  /// - Parameters:
  ///   - voice: the remembered one, `FilmixFile.voiceKey`.
  ///   - worker: our worker, which finds a title's page. Without it only a known page is asked.
  public init(account: Account, voice: String? = nil, worker: URL? = nil) {
    self.init(qualityLimit: account.qualityLimit, voice: voice, service: Service(
      page: { title in
        guard let worker else { return nil }
        // Which name is which is only told by the letters.
        let russian = title.names.first { $0.range(of: #"\p{Cyrillic}"#, options: .regularExpression) != nil }
        return try await FilmixClient.lookup(
          base: worker, imdb: title.id(.imdb), kinopoisk: title.id(.kinopoisk).flatMap { Int($0) },
          nameRu: russian, nameOriginal: title.names.first, year: title.year,
          isSeries: title.kind != .movie, runtime: nil)?.id
      },
      post: { try await FilmixClient.post(id: $0, token: account.token, deviceID: account.deviceID) },
      check: { await FilmixClient.check($0) }))
  }

  init(qualityLimit: Int, voice: String?, service: Service) {
    self.qualityLimit = qualityLimit
    self.voice = voice
    self.service = service
  }

  // MARK: What it has

  public func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
    guard let post = try await post(for: title, target: target) else { return [] }
    let files: [FilmixFile]
    if title.kind != .movie, target == .title {
      files = post.episodes.values.flatMap { $0.values.flatMap { $0 } }
    } else {
      files = post.voices(of: Self.episode(target))
    }
    let qualities = files.compactMap { $0.best(upTo: qualityLimit) }
    guard !qualities.isEmpty else { return [] }
    return [Offer(provider: id, key: String(post.id), access: [.inApp], qualities: Set(qualities.compactMap(Self.quality)))]
  }

  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
    guard let post = try await post(for: title, target: target) else { return [] }
    var episode = Self.episode(target)
    if title.kind != .movie, episode == nil {
      guard let first = post.firstEpisode else { return [] }
      episode = first
    }
    return post.voices(of: episode).compactMap { file in
      file.best(upTo: qualityLimit).map { stream(of: file, quality: $0, page: post.id, episode: episode) }
    }
  }

  /// The title's page when the target is a part it can have.
  private func post(for title: TitleQuery, target: PlayTarget) async throws -> FilmixPost? {
    switch target {
    case .title: break
    case .episode: guard title.kind != .movie else { return nil }
    case .version: return nil
    }
    let known = title.keys[id].flatMap { Int($0) }
    guard let page = if let known { known } else { try await service.page(title) } else { return nil }
    return try await service.post(page)
  }

  // MARK: Playing it

  /// The page with links of its own: Filmix issues them per request.
  public func post(page: Int) async throws -> FilmixPost {
    try await service.post(page)
  }

  public func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
    guard stream.provider == id, let video = Video(key: stream.key) else { throw Failure.notFound }
    let post = try await post(page: video.page)
    // The page may have lost the voice since it was listed.
    if let voice = video.voice,
       !post.voices(of: video.episode).contains(where: {
         FilmixFile.voiceKey($0.translation) == voice && $0.best(upTo: qualityLimit) != nil
       }) { throw Failure.notFound }
    return try await playback(of: video, in: post)
  }

  /// The file is checked before the player gets it: Filmix's CDN answers 429 for a file it
  /// limits for this address (per file, not per host: on one host some voices answer 206,
  /// others 429 for up to 10 h), which AVPlayer only shows as a timeout. Without a picked
  /// voice the next one is tried, only on 429: a check that merely failed (no answer, another
  /// status) doesn't veto the file. `lines`: the picture wanted, for a download.
  public func playback(of video: Video, in post: FilmixPost, lines: Int? = nil) async throws -> PlaybackRequest {
    let files = post.voices(of: video.episode)
    guard let first = files.opening(upTo: qualityLimit, voice: video.voice ?? voice)?.file else { throw Failure.notFound }
    let candidates = video.voice != nil ? [first] : [first] + files.filter { $0 != first }
    var isLimited = false
    var retryAfter: TimeInterval?
    var checks = 0
    for file in candidates where checks < Self.checkLimit {
      guard let quality = file.best(upTo: qualityLimit, wanted: lines), let url = file.url(quality: quality) else { continue }
      checks += 1
      guard case .rateLimited(let seconds) = await service.check(url) else {
        return PlaybackRequest(stream: stream(of: file, quality: quality, page: post.id, episode: video.episode), url: url)
      }
      isLimited = true
      if let seconds, seconds > 0, seconds <= 7 * 86_400 { retryAfter = min(retryAfter ?? seconds, seconds) }
    }
    throw isLimited ? Failure.rateLimited(retryAfter: retryAfter) : Failure.notFound
  }

  private func stream(of file: FilmixFile, quality: Int, page: Int, episode: Video.Episode?) -> PlaybackStream {
    let voice = FilmixFile.voiceKey(file.translation)
    return PlaybackStream(
      provider: id, key: Video(page: page, episode: episode, voice: voice).key,
      target: episode.map { .episode(season: $0.season, number: $0.number) } ?? .title,
      quality: Self.quality(quality),
      voice: .init(id: voice, name: file.displayName, language: file.isUkrainian ? "uk" : nil),
      name: file.translation)
  }

  private static func episode(_ target: PlayTarget) -> Video.Episode? {
    if case .episode(let season, let number) = target { .init(season: season, number: number) } else { nil }
  }

  static func quality(_ lines: Int) -> Offer.Quality? {
    switch lines {
    case 2160...: .uhd
    case 1080...: .fullHD
    case 720...: .hd
    case 1...: .sd
    default: nil
    }
  }
}

public extension FilmixPost {
  /// The voices of an episode (TMDB / TVmaze numbering) or, without one, of the film: Russian
  /// first, Filmix lists Ukrainian ones beside them.
  func voices(of episode: FilmixProvider.Video.Episode?) -> [FilmixFile] {
    let files = episode.map { self.files(season: $0.season, episode: $0.number) } ?? movie
    return files.filter { !$0.isUkrainian } + files.filter(\.isUkrainian)
  }

  internal var firstEpisode: FilmixProvider.Video.Episode? {
    guard let season = episodes.filter({ !$0.value.isEmpty }).keys.min(), let number = episodes[season]?.keys.min() else { return nil }
    return .init(season: season, number: number)
  }
}

public extension [FilmixFile] {
  /// The file that opens and its quality: `voice` (`FilmixFile.voiceKey`), else the first,
  /// among those with a quality within `limit`.
  func opening(upTo limit: Int, voice: String?) -> (file: FilmixFile, quality: Int)? {
    let playable = compactMap { file in file.best(upTo: limit).map { (file: file, quality: $0) } }
    return playable.first { FilmixFile.voiceKey($0.file.translation) == voice } ?? playable.first
  }
}
