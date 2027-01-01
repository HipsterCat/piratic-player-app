import CoreModels
import Foundation
import PiraticMedia

/// **VK Видео or Rutube as a playback source.** Our worker finds the episodes and the films
/// uploaded whole; the stream is asked for by this device, since a link is bound to the
/// address that asked.
public struct OnlineVideoProvider: PlaybackProvider {
  public enum Service: String, CaseIterable, Sendable {
    case vk = "vkvideo"
    case rutube
  }

  public enum Failure: Error, Equatable {
    case noAnswer
    case notFound
    /// The service doesn't give this video here (both answer Russian addresses).
    case refused
  }

  struct Client: Sendable {
    let episodes: @Sendable (_ title: TitleQuery) async -> OnlineEpisodes?
    let film: @Sendable (_ title: TitleQuery) async -> OnlineFilm?
    let stream: @Sendable (_ video: OnlineVideo) async -> OnlineStream?
    let answers: @Sendable (_ stream: OnlineStream) async -> Bool
  }

  public let service: Service
  public var id: ProviderID { ProviderID(service.rawValue) }
  public var displayName: String {
    switch service {
    case .vk: "VK Видео"
    case .rutube: "Rutube"
    }
  }

  private let checksStream: Bool
  private let client: Client

  /// - Parameters:
  ///   - appKey: the build's, which the worker wants for VK's web client keys. VK can't be
  ///     played without it.
  ///   - checksStream: refuse a stream whose file server doesn't answer this device.
  public init(_ service: Service, worker: URL?, appKey: String?, checksStream: Bool = false) {
    self.init(service, checksStream: checksStream, client: Client(
      episodes: { title in
        guard let worker, let names = Self.names(title) else { return nil }
        return await OnlineVideoClient.episodes(base: worker, title: names.title, original: names.original, year: title.year)
      },
      film: { title in
        guard let worker, let names = Self.names(title) else { return nil }
        return await OnlineVideoClient.film(base: worker, title: names.title, original: names.original,
                                            year: title.year, runtime: nil)
      },
      stream: { video in
        switch video {
        case .vk(let owner, let id):
          guard let worker, let appKey else { return nil }
          return await OnlineVideoClient.vkStream(owner: owner, id: id, base: worker, appKey: appKey)
        case .rutube(let id):
          return await OnlineVideoClient.rutubeStream(id: id)
        }
      },
      answers: { await OnlineVideoClient.answers($0) }))
  }

  init(_ service: Service, checksStream: Bool, client: Client) {
    self.service = service
    self.checksStream = checksStream
    self.client = client
  }

  // MARK: What it has

  public func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
    try await videos(of: title, target: target).first
      .map { [Offer(provider: id, key: $0.video.key, access: [.inApp])] } ?? []
  }

  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
    try await videos(of: title, target: target).first.map { [stream(of: $0.video, target: $0.target)] } ?? []
  }

  /// In the order they are watched; only the first for the title itself.
  private func videos(of title: TitleQuery, target: PlayTarget) async throws -> [(video: OnlineVideo, target: PlayTarget)] {
    switch (target, title.kind) {
    case (.version, _), (.episode, .movie):
      return []
    case (.title, .movie):
      if let known = title.keys[id].flatMap({ OnlineVideo(key: $0) }) { return known.service == service ? [(known, .title)] : [] }
      guard let film = await client.film(title) else { throw Failure.noAnswer }
      guard let video = film.video(on: service) else {
        // «Not asked» is no «not found».
        if film.wasAsked(service) { return [] }
        throw Failure.noAnswer
      }
      return [(video, .title)]
    default:
      guard let episodes = await client.episodes(title) else { throw Failure.noAnswer }
      if case .episode(let season, let number) = target {
        return episodes.video(on: service, season: season, episode: number).map { [($0, target)] } ?? []
      }
      let all = episodes.videos(on: service).sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
      return (all.first { $0.season > 0 } ?? all.first)
        .map { [($0.video, .episode(season: $0.season, number: $0.episode))] } ?? []
    }
  }

  // MARK: Playing it

  public func stream(of video: OnlineVideo, target: PlayTarget) -> PlaybackStream {
    PlaybackStream(provider: id, key: video.key, target: target)
  }

  public func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
    guard stream.provider == id, let video = OnlineVideo(key: stream.key) else { throw Failure.notFound }
    let found = try await open(video)
    var played = stream
    played.quality = found.lines.flatMap(Self.quality)
    return PlaybackRequest(stream: played, url: found.url, alternates: [found.onSpareHost?.url].compactMap { $0 },
                           isHLS: found.isHLS, headers: found.headers, subtitles: found.subtitles)
  }

  /// The device's own stream, with VK's files for a download.
  public func open(_ video: OnlineVideo) async throws -> OnlineStream {
    guard video.service == service, let stream = await client.stream(video) else { throw Failure.refused }
    guard checksStream, await !client.answers(stream) else { return stream }
    // The same video on the service's other server.
    guard let spare = stream.onSpareHost, await client.answers(spare) else { throw Failure.refused }
    return spare
  }

  /// The file to download in a quality, from the spare server when only that one answers.
  public func file(of stream: OnlineStream, upTo lines: Int?) async -> OnlineStream.File? {
    guard let file = stream.file(upTo: lines) else { return nil }
    guard let spare = stream.onSpareHost?.file(upTo: lines) else { return file }
    func answers(_ file: OnlineStream.File) async -> Bool {
      await client.answers(OnlineStream(url: file.url, isHLS: false, lines: file.lines, headers: stream.headers))
    }
    if await answers(file) { return file }
    return await answers(spare) ? spare : file
  }

  private static func names(_ title: TitleQuery) -> (title: String, original: String?)? {
    // The worker looks by the Russian name first; which one it is, only the letters tell.
    let russian = title.names.first { $0.range(of: #"\p{Cyrillic}"#, options: .regularExpression) != nil }
    guard let name = russian ?? title.names.first else { return nil }
    return (name, title.names.first { $0 != name })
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

public extension OnlineVideo {
  var service: OnlineVideoProvider.Service {
    switch self {
    case .vk: .vk
    case .rutube: .rutube
    }
  }
}

extension OnlineVideo {
  /// «vk/-1_2», «rutube/<id>».
  var key: String {
    switch self {
    case .vk(let owner, let id): "vk/\(owner)_\(id)"
    case .rutube(let id): "rutube/\(id)"
    }
  }

  init?(key: String) {
    let parts = key.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 2, !parts[1].isEmpty else { return nil }
    switch parts[0] {
    case "vk":
      let numbers = parts[1].split(separator: "_").compactMap { Int($0) }
      guard numbers.count == 2 else { return nil }
      self = .vk(owner: numbers[0], id: numbers[1])
    case "rutube": self = .rutube(id: parts[1])
    default: return nil
    }
  }
}

public extension OnlineEpisodes {
  func videos(on service: OnlineVideoProvider.Service) -> [(season: Int, episode: Int, video: OnlineVideo)] {
    switch service {
    case .vk: vk.map { ($0.season, $0.episode, .vk(owner: $0.owner, id: $0.id)) }
    case .rutube: rutube.map { ($0.season, $0.episode, .rutube(id: $0.id)) }
    }
  }

  func video(on service: OnlineVideoProvider.Service, season: Int, episode: Int) -> OnlineVideo? {
    videos(on: service).first { $0.season == season && $0.episode == episode }?.video
  }
}

public extension OnlineFilm {
  /// Whether the worker could ask the service at all.
  func wasAsked(_ service: OnlineVideoProvider.Service) -> Bool {
    switch service {
    case .vk: asked.vk
    case .rutube: asked.rutube
    }
  }

  /// In seconds.
  func duration(on service: OnlineVideoProvider.Service) -> Int? {
    switch service {
    case .vk: vk?.duration
    case .rutube: rutube?.duration
    }
  }

  func video(on service: OnlineVideoProvider.Service) -> OnlineVideo? {
    switch service {
    case .vk: vk.map { .vk(owner: $0.owner, id: $0.id) }
    case .rutube: rutube.map { .rutube(id: $0.id) }
    }
  }
}
