import CoreModels
import Foundation

/// VK Видео and Rutube episodes of a series, as our worker found them in the series'
/// playlists (`GET /v1/online/episodes`, Sasha 2026-12-14: «это вопрос правильного
/// плейлиста»). The worker gives ids only: a stream link is bound to the address that asked
/// for it, so the device asks for its own here — Rutube's play options, VK's `video.get`
/// with an anonymous token of vkvideo.ru's web client (its keys from the worker, to builds
/// with the app key). Both answer Russian addresses; abroad they usually don't.
public struct OnlineEpisodes: Sendable, Equatable, Decodable {
  public struct VK: Sendable, Equatable, Decodable {
    public let season: Int
    public let episode: Int
    public let owner: Int
    public let id: Int
    public let duration: Int?
  }
  public struct Rutube: Sendable, Equatable, Decodable {
    public let season: Int
    public let episode: Int
    public let id: String
    public let duration: Int?
  }
  public let vk: [VK]
  public let rutube: [Rutube]

  public init(vk: [VK] = [], rutube: [Rutube] = []) {
    self.vk = vk
    self.rutube = rutube
  }

  enum CodingKeys: String, CodingKey { case vk, rutube }
  enum ListKeys: String, CodingKey { case episodes }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    vk = ((try? c.nestedContainer(keyedBy: ListKeys.self, forKey: .vk))
      .flatMap { try? $0.decode([Lenient<VK>].self, forKey: .episodes) } ?? []).compactMap(\.value)
    rutube = ((try? c.nestedContainer(keyedBy: ListKeys.self, forKey: .rutube))
      .flatMap { try? $0.decode([Lenient<Rutube>].self, forKey: .episodes) } ?? []).compactMap(\.value)
  }

  public func vk(season: Int, episode: Int) -> VK? { vk.first { $0.season == season && $0.episode == episode } }
  public func rutube(season: Int, episode: Int) -> Rutube? { rutube.first { $0.season == season && $0.episode == episode } }
}

private struct Lenient<T: Decodable>: Decodable {
  let value: T?
  init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// A stream the device got for itself.
public struct OnlineStream: Sendable, Equatable {
  public let url: URL
  public let isHLS: Bool
  /// Lines of the best file VK listed (1080, 720…); nil when unknown.
  public let lines: Int?
  /// Headers every request of the stream needs (VK's files answer 400 without its Referer).
  public let headers: [String: String]
  /// VK's MP4s, the best first, for a download: the system fetches a stream in the background
  /// without the headers above.
  public var files: [File] = []
  /// VK's other server for the same links: its own player puts this host in place of the
  /// link's when the first one fails.
  var spareHost: String?
  /// VK's subtitle files beside the stream.
  public var subtitles: [PlaybackRequest.Subtitle] = []
  /// The video's length in seconds, when the service says.
  public var duration: TimeInterval?

  public struct File: Sendable, Equatable {
    public let lines: Int
    public let url: URL
  }

  /// The same video on the service's spare server; nil when it names none.
  public var onSpareHost: OnlineStream? {
    guard let spareHost, let url = Self.link(url, on: spareHost), url != self.url else { return nil }
    var spare = OnlineStream(url: url, isHLS: isHLS, lines: lines, headers: headers)
    spare.files = files.compactMap { file in
      Self.link(file.url, on: spareHost).map { File(lines: file.lines, url: $0) }
    }
    spare.subtitles = subtitles
    spare.duration = duration
    return spare
  }

  private static func link(_ url: URL, on host: String) -> URL? {
    guard let place = URLComponents(string: "https://\(host)"), let name = place.host, !name.isEmpty,
          place.path.isEmpty, place.query == nil,
          var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    parts.host = name
    if let port = place.port { parts.port = port }
    return parts.url
  }

  /// The best file not above `lines`; with none so small, the smallest.
  public func file(upTo lines: Int?) -> File? {
    guard let lines else { return files.first }
    return files.first { $0.lines <= lines } ?? files.last
  }
}

/// A film uploaded whole to VK Видео and Rutube, as the worker found it (`GET /v1/online/film`,
/// Sasha 2026-12-20: «показывать как мы ищем по ним в прямом эфире»). `asked` says which
/// service answered at all: a nil video there is «not found», elsewhere «not asked».
public struct OnlineFilm: Sendable, Equatable, Decodable {
  public struct VK: Sendable, Equatable, Decodable {
    public let owner: Int
    public let id: Int
    public let duration: Int?
  }
  public struct Rutube: Sendable, Equatable, Decodable {
    public let id: String
    public let duration: Int?
  }
  public struct Asked: Sendable, Equatable, Decodable {
    public let vk: Bool
    public let rutube: Bool
  }
  public let vk: VK?
  public let rutube: Rutube?
  public let asked: Asked

  public init(vk: VK? = nil, rutube: Rutube? = nil, asked: Asked) {
    self.vk = vk
    self.rutube = rutube
    self.asked = asked
  }

  enum CodingKeys: String, CodingKey { case vk, rutube, asked }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    vk = try? c.decodeIfPresent(VK.self, forKey: .vk)
    rutube = try? c.decodeIfPresent(Rutube.self, forKey: .rutube)
    asked = (try? c.decode(Asked.self, forKey: .asked)) ?? Asked(vk: vk != nil, rutube: rutube != nil)
  }
}

/// One video on VK Видео or Rutube, as its page names it.
public enum OnlineVideo: Sendable, Equatable {
  case vk(owner: Int, id: Int)
  case rutube(id: String)

  /// `https://vkvideo.ru/video-1_2` (vk.com too), `https://rutube.ru/video/<id>/`; nil for a
  /// playlist, a search or another site.
  public init?(page: URL) {
    guard let host = page.host()?.lowercased() else { return nil }
    let parts = page.path().split(separator: "/").map(String.init)
    func isHost(_ name: String) -> Bool { host == name || host.hasSuffix("." + name) }
    if isHost("vkvideo.ru") || isHost("vk.com") {
      guard let last = parts.last, last.hasPrefix("video") else { return nil }
      let numbers = last.dropFirst(5).split(separator: "_").compactMap { Int($0) }
      guard numbers.count == 2 else { return nil }
      self = .vk(owner: numbers[0], id: numbers[1])
    } else if isHost("rutube.ru") {
      guard parts.count == 2, parts[0] == "video", parts[1].count == 32,
            parts[1].allSatisfy(\.isHexDigit) else { return nil }
      self = .rutube(id: parts[1])
    } else {
      return nil
    }
  }

  public var page: URL? {
    switch self {
    case .vk(let owner, let id): URL(string: "https://vkvideo.ru/video\(owner)_\(id)")
    case .rutube(let id): URL(string: "https://rutube.ru/video/\(id)/")
    }
  }
}

public enum OnlineVideoClient {
  static let vkAPI = URL(string: "https://api.vkvideo.ru/method")!
  static let vkVersion = "5.264"
  public static let vkHeaders = ["Origin": "https://vkvideo.ru", "Referer": "https://vkvideo.ru/"]

  /// The series' episodes on VK Видео and Rutube; nil when the worker didn't answer.
  public static func episodes(base: URL, title: String, original: String?, year: Int?,
                              session: URLSession = .shared) async -> OnlineEpisodes? {
    var components = URLComponents(url: base.appending(path: "v1/online/episodes"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "title", value: title)]
      + (original.map { [URLQueryItem(name: "original", value: $0)] } ?? [])
      + (year.map { [URLQueryItem(name: "year", value: String($0))] } ?? [])
    guard let url = components?.url else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONDecoder().decode(OnlineEpisodes.self, from: data)
  }

  /// A film's whole upload on VK Видео and Rutube; nil when the worker didn't answer.
  public static func film(base: URL, title: String, original: String?, year: Int?, runtime: Int?,
                          session: URLSession = .shared) async -> OnlineFilm? {
    var components = URLComponents(url: base.appending(path: "v1/online/film"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "title", value: title)]
      + (original.map { [URLQueryItem(name: "original", value: $0)] } ?? [])
      + (year.map { [URLQueryItem(name: "year", value: String($0))] } ?? [])
      + (runtime.map { [URLQueryItem(name: "runtime", value: String($0))] } ?? [])
    guard let url = components?.url else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONDecoder().decode(OnlineFilm.self, from: data)
  }

  /// Whether the service's file server gives the stream to this device: a link can be handed
  /// out and its playlist still refused by address.
  public static func answers(_ stream: OnlineStream, session: URLSession = .shared) async -> Bool {
    var request = URLRequest(url: stream.url)
    request.timeoutInterval = 8
    stream.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    if !stream.isHLS { request.setValue("bytes=0-1", forHTTPHeaderField: "Range") }
    guard let (_, response) = try? await session.data(for: request),
          let status = (response as? HTTPURLResponse)?.statusCode else { return false }
    return (200..<300).contains(status)
  }

  // MARK: Rutube

  /// Rutube's HLS for a video (`/api/play/options/{id}/`), nil when it refuses (abroad: a geo stub).
  public static func rutubeStream(id: String, session: URLSession = .shared) async -> OnlineStream? {
    guard id.allSatisfy({ $0.isLetter || $0.isNumber }),
          let url = URL(string: "https://rutube.ru/api/play/options/\(id)/?no_404=true") else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let balancer = object["video_balancer"] as? [String: Any],
          let link = (balancer["m3u8"] as? String).flatMap(URL.init(string:)) else { return nil }
    return OnlineStream(url: link, isHLS: true, lines: nil, headers: [:])
  }

  // MARK: VK Видео

  /// The anonymous token, kept for the run a few hours short of its day.
  private actor TokenStore {
    var token: (value: String, until: Date)?
    func valid() -> String? { token.flatMap { $0.until > Date() ? $0.value : nil } }
    func keep(_ value: String, until: Date) { token = (value, until) }
  }
  private static let tokens = TokenStore()

  struct VKClientKeys: Decodable { let client_id: Int; let app_id: Int; let client_secret: String }

  static func vkToken(base: URL, appKey: String, session: URLSession) async -> String? {
    if let token = await tokens.valid() { return token }
    var keysRequest = URLRequest(url: base.appending(path: "v1/online/vk/client"))
    keysRequest.timeoutInterval = 15
    keysRequest.setValue(appKey, forHTTPHeaderField: "X-Piratic-App-Key")
    guard let (keysData, keysResponse) = try? await session.data(for: keysRequest),
          (keysResponse as? HTTPURLResponse)?.statusCode == 200,
          let keys = try? JSONDecoder().decode(VKClientKeys.self, from: keysData),
          let url = URL(string: "https://login.vk.com/?act=get_anonym_token") else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 15
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    vkHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    request.httpBody = form([
      "client_secret": keys.client_secret, "client_id": String(keys.client_id),
      "scopes": "audio_anonymous,video_anonymous,photos_anonymous,profile_anonymous",
      "isApiOauthAnonymEnabled": "false", "version": "1", "app_id": String(keys.app_id),
    ])
    guard let (data, _) = try? await session.data(for: request),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let answer = object["data"] as? [String: Any],
          let token = answer["access_token"] as? String else { return nil }
    let expires = (answer["expires"] as? Double) ?? (answer["expired_at"] as? Double) ?? 0
    let until = expires > 1e9 ? Date(timeIntervalSince1970: expires) : Date().addingTimeInterval(20 * 3600)
    await tokens.keep(token, until: until.addingTimeInterval(-4 * 3600))
    return token
  }

  /// The device's own stream of a VK video: its HLS, else its best MP4.
  public static func vkStream(owner: Int, id: Int, base: URL, appKey: String,
                              session: URLSession = .shared) async -> OnlineStream? {
    guard let token = await vkToken(base: base, appKey: appKey, session: session) else { return nil }
    var components = URLComponents(url: vkAPI.appending(path: "video.get"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "v", value: vkVersion)]
    guard let url = components?.url else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.timeoutInterval = 15
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    vkHeaders.forEach { request.setValue($1, forHTTPHeaderField: $0) }
    request.httpBody = form(["videos": "\(owner)_\(id)", "access_token": token])
    guard let (data, _) = try? await session.data(for: request),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let response = object["response"] as? [String: Any],
          let item = (response["items"] as? [[String: Any]])?.first else { return nil }
    return vkStream(item: item)
  }

  /// A video as `video.get` lists it: the stream with its spare server and subtitles.
  static func vkStream(item: [String: Any]) -> OnlineStream? {
    guard let files = item["files"] as? [String: Any], var stream = vkStream(files: files) else { return nil }
    stream.duration = (item["duration"] as? NSNumber)?.doubleValue
    stream.subtitles = (item["subtitles"] as? [[String: Any]] ?? []).compactMap { file in
      guard let language = file["lang"] as? String, !language.isEmpty,
            let url = (file["url"] as? String).flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
      return .init(url: url, language: language, label: file["title"] as? String,
                   isAutomatic: (file["is_auto"] as? NSNumber)?.boolValue ?? false)
    }
    return stream
  }

  /// HLS when VK lists it, else the largest MP4. Exported for tests.
  static func vkStream(files: [String: Any]) -> OnlineStream? {
    let mp4 = files.compactMap { key, value -> OnlineStream.File? in
      guard key.hasPrefix("mp4_"), let lines = Int(key.dropFirst(4)),
            let url = (value as? String).flatMap(URL.init(string:)) else { return nil }
      return .init(lines: lines, url: url)
    }.sorted { $0.lines > $1.lines }
    let spare = (files["failover_host"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    if let hls = (files["hls"] as? String).flatMap(URL.init(string:)) {
      return OnlineStream(url: hls, isHLS: true, lines: mp4.first?.lines, headers: vkHeaders, files: mp4, spareHost: spare)
    }
    guard let best = mp4.first else { return nil }
    return OnlineStream(url: best.url, isHLS: false, lines: best.lines, headers: vkHeaders, files: mp4, spareHost: spare)
  }

  private static func form(_ fields: [String: String]) -> Data {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return fields.map { key, value in
      "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
    }.joined(separator: "&").data(using: .utf8) ?? Data()
  }
}
