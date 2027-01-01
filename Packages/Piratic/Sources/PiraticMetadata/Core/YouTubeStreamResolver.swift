import Foundation
import PiraticLogging
import OSLog

/// A YouTube video as AVPlayer can open it: an HLS master on `manifest.googlevideo.com`,
/// or a muxed progressive file when no client returned HLS, and the User-Agent its
/// segments expect.
public struct YouTubeStream: Sendable, Hashable {
  public let videoID: String
  public let masterURL: URL
  /// The client identity the master was issued to. AVPlayer sends it with every playlist
  /// and segment request (`AVURLAssetHTTPUserAgentKey`).
  public let userAgent: String
  /// Which InnerTube client answered — for the log.
  public let client: String
  /// googlevideo URLs are signed for a few hours and for the address that asked.
  public let expiresAt: Date
  /// False for a muxed progressive file (itag 18 / 22): the player opens it as is.
  public let isHLS: Bool

  /// AVPlayer hangs on a URL that dies in the next two minutes instead of failing the
  /// item (Unwatched `bd3d39a6`). Re-resolve before handing it over.
  public static let freshnessMargin: TimeInterval = 120

  public var isFresh: Bool { expiresAt.timeIntervalSinceNow > Self.freshnessMargin }

  /// `/expire/<ts>/` in an HLS path, `expire=` in a progressive URL's query.
  public static func expiry(in url: URL) -> Date? {
    let path = url.pathComponents
    if let index = path.firstIndex(of: "expire"), path.indices.contains(index + 1),
       let stamp = TimeInterval(path[index + 1]) {
      return Date(timeIntervalSince1970: stamp)
    }
    let stamp = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.first(where: { $0.name == "expire" })?.value
    return stamp.flatMap(TimeInterval.init).map(Date.init(timeIntervalSince1970:))
  }

  /// True when the URL is already past, or dies within `freshnessMargin`.
  public static func needsRefresh(_ url: URL) -> Bool {
    guard let expiry = expiry(in: url) else { return false }
    return expiry.timeIntervalSinceNow < freshnessMargin
  }
}

public enum YouTubeStreamError: Error, Sendable, Equatable {
  /// The video itself will not play here (removed, private, age gate, region).
  case unplayable(String)
  /// Every client answered, none with an HLS master.
  case noStream
  /// YouTube wants the viewer signed in: its bot check, or an age gate. Its embedded player
  /// refuses the same video (error 150), so only YouTube itself can play it.
  case signInRequired
}

/// Resolves a YouTube video id to an HLS master AVPlayer plays natively, on the device,
/// with nothing but `URLSession`: no WebView, no JavaScript, no proof-of-origin token.
///
/// **How** (ported from SmartTubeIOS `InnerTubeAPI+Player.fetchPlayerInfoVisionOS` /
/// `seedVisionOSSession`, which mirror yt-dlp's `visionos` client; Unwatched ships the
/// same layer): the iOS client is asked at once (no watch-page session), the watch page
/// is loaded in parallel for an anonymous session (`visitorData` + cookies), then
/// `youtubei/v1/player` as YouTube's visionOS app and the Safari WEB client race. Those
/// clients get `streamingData.hlsManifestUrl` with H.264 variants up to 1080p and
/// separate audio renditions — the one combination tvOS can play without composing
/// streams. A muxed progressive file is the fallback when every client withholds HLS.
///
/// **Limits:** client names and versions are YouTube's private API and move; when this
/// starts answering `noStream`, compare `InnerTubeClients.swift` in SmartTubeIOS or
/// yt-dlp's `_base.py`. The master is bound to the address that resolved it, so the
/// resolve and the playback must leave through the same network (see
/// docs/engineering/youtube-playback.md › Russia).
public actor YouTubeStreamResolver {

  public static let shared = YouTubeStreamResolver()

  private let session: URLSession
  private var visitorData: String?
  /// When `visitorData` was seeded. tvOS apps live for days; the anonymous session is
  /// re-seeded after `sessionLifetime` and whenever a client answers LOGIN_REQUIRED.
  private var seededAt: Date?
  private var cache: [String: YouTubeStream] = [:]
  private var inFlight: [String: Task<YouTubeStream, Error>] = [:]
  /// Videos whose last resolve met YouTube's sign-in request, known before the resolve ends.
  private var signInAsked: Set<String> = []

  public init(configuration: URLSessionConfiguration = YouTubeStreamResolver.defaultConfiguration) {
    session = URLSession(configuration: configuration)
  }

  public static var defaultConfiguration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 8
    configuration.timeoutIntervalForResource = 15
    #if !os(Linux) // its initializer is private there
    configuration.httpCookieStorage = HTTPCookieStorage()
    #endif
    return configuration
  }

  /// A fresh stream from memory, or a new resolve. Concurrent asks for one video share
  /// the request — a hover prefetch and the press that follows it.
  public func stream(for videoID: String) async throws -> YouTubeStream {
    if let cached = cache[videoID], cached.isFresh { return cached }
    if let running = inFlight[videoID] { return try await running.value }
    let task = Task { try await resolve(videoID) }
    inFlight[videoID] = task
    defer { inFlight[videoID] = nil }
    let stream = try await task.value
    cache[videoID] = stream
    return stream
  }

  /// What a press gets to act on.
  public enum Answer: Sendable, Equatable {
    case stream(YouTubeStream)
    /// YouTube asks for a sign-in: open YouTube itself (`YouTubeStreamError.signInRequired`).
    case signIn
    case nothing
  }

  /// The stream for a press, or the reason there is none, no later than `deadline`.
  ///
  /// Not a task group: a group returns only when its children have, and the child waiting for
  /// the shared resolve does not hear a cancel, so «10 s» was however long the resolve took
  /// (15.7 s on Sasha's Mac, 2027-01-01). The resolve itself goes on and fills the cache.
  public nonisolated func answer(for videoID: String, within deadline: Swift.Duration) async -> Answer {
    let (answers, sink) = AsyncStream.makeStream(of: Answer.self)
    let asking = Task {
      do {
        sink.yield(.stream(try await stream(for: videoID)))
      } catch {
        sink.yield(error as? YouTubeStreamError == .signInRequired ? .signIn : .nothing)
      }
    }
    let timer = Task {
      try? await Task.sleep(for: deadline)
      sink.yield(await wantsSignIn(videoID) ? .signIn : .nothing)
    }
    defer {
      asking.cancel()
      timer.cancel()
    }
    for await first in answers { return first }
    return .nothing
  }

  private func wantsSignIn(_ videoID: String) -> Bool { signInAsked.contains(videoID) }

  /// Forgets a resolved stream — the player calls this when the master failed (an address
  /// change, an expired signature), before asking `stream(for:)` again.
  public func invalidate(_ videoID: String) {
    cache[videoID] = nil
  }

  /// Warms the cache without waiting or failing — hover / focus.
  public nonisolated func prefetch(_ videoID: String) {
    Task { _ = try? await stream(for: videoID) }
  }

  // MARK: - Resolve

  /// Each client's own budget. The press waits 10 s in all (`SeasonsRailView.resolveDeadline`);
  /// five clients one after another on the URLSession's 8 s each let one slow client spend
  /// it all, so the one that would have answered was never asked (scout finding #82).
  static let clientBudget: TimeInterval = 4
  static let sessionLifetime: TimeInterval = 6 * 3600
  /// A session younger than this is not what LOGIN_REQUIRED is about.
  static let newSession: TimeInterval = 600

  enum Outcome: Sendable {
    case stream(YouTubeStream)
    case unplayable(YouTubeStreamError)
    case loginRequired(String)
    case failed(String)
  }

  private func resolve(_ videoID: String) async throws -> YouTubeStream {
    let started = Date()
    signInAsked.remove(videoID)
    if let seededAt, Date().timeIntervalSince(seededAt) > Self.sessionLifetime {
      visitorData = nil
      self.seededAt = nil
    }
    var firstUnplayable: YouTubeStreamError?
    func note(_ outcome: Outcome, _ client: Client) -> YouTubeStream? {
      switch outcome {
      case .stream(let stream):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) \(stream.isHLS ? "HLS" : "muxed") in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        return stream
      case .unplayable(let error):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) → \(String(describing: error), privacy: .public)")
        if firstUnplayable == nil { firstUnplayable = error }
      case .loginRequired(let reason):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) → \(reason, privacy: .public)")
      case .failed(let reason):
        Logger.app.info("YouTube \(videoID, privacy: .public): \(client.name, privacy: .public) failed: \(reason, privacy: .public)")
      }
      return nil
    }
    /// Notes every answer; an HLS master over a muxed file.
    func best(of answers: [(Client, Outcome)]) -> YouTubeStream? {
      let streams = answers.compactMap { note($1, $0) }
      return streams.first(where: \.isHLS) ?? streams.first
    }

    // iOS needs no watch-page session: start it at once so a slow or failed seed cannot
    // spend the card's 10 s (`TrailersRailView.resolveDeadline`) before a client that
    // would have answered is asked. VISIONOS / WEB_SAFARI still race after the seed.
    let (first, hadSession) = await withTaskGroup(of: (Client, Outcome).self) { group in
      for client in Client.immediate {
        group.addTask { (client, await self.attempt(videoID, client: client)) }
      }
      if Client.sessionLeaders.contains(where: \.needsSession), visitorData == nil {
        await seedSession(videoID: videoID)
      }
      let hadSession = visitorData != nil
      for client in Client.sessionLeaders {
        group.addTask { (client, await self.attempt(videoID, client: client)) }
      }
      return (await untilHLS(&group), hadSession)
    }
    if let stream = best(of: first) { return stream }

    // LOGIN_REQUIRED without YouTube's sign-in request behind it (`attempt`): the clients
    // were asked without a session or with one kept for a while. Once more with a new one.
    var second = Client.remainder
    if Self.leadersWantSignIn(first), !signInAsked.contains(videoID) {
      second = Client.sessionLeaders + second
      if hadSession { visitorData = nil }
    }
    if visitorData == nil { await seedSession(videoID: videoID) }
    let later = await withTaskGroup(of: (Client, Outcome).self) { group -> [(Client, Outcome)] in
      for client in second {
        group.addTask { (client, await self.attempt(videoID, client: client)) }
      }
      return await untilHLS(&group)
    }
    if let stream = best(of: later) {
      signInAsked.remove(videoID)
      return stream
    }
    Logger.app.info("YouTube \(videoID, privacy: .public): no client in \(Int(Date().timeIntervalSince(started) * 1000)) ms, session \(self.visitorData == nil ? "missing" : "ok", privacy: .public)")
    if signInAsked.contains(videoID) { throw YouTubeStreamError.signInRequired }
    throw firstUnplayable ?? YouTubeStreamError.noStream
  }

  /// The answers as they come, up to the first HLS master: that is the one tvOS plays well,
  /// and a muxed 360p must not cancel a client that still might return a master.
  private func untilHLS(_ group: inout TaskGroup<(Client, Outcome)>) async -> [(Client, Outcome)] {
    var arrived: [(Client, Outcome)] = []
    while let result = await group.next() {
      arrived.append(result)
      if case .stream(let stream) = result.1, stream.isHLS {
        group.cancelAll()
        break
      }
    }
    return arrived
  }

  private static func leadersWantSignIn(_ answers: [(Client, Outcome)]) -> Bool {
    answers.contains { client, outcome in
      guard case .loginRequired = outcome else { return false }
      return Client.sessionLeaders.contains { $0.name == client.name }
    }
  }

  /// One client's answer. LOGIN_REQUIRED to a client asked with a new session is YouTube's own
  /// request («sign in to confirm you're not a bot», or an age gate), which asking again only
  /// repeats: noted at once, so a press whose deadline comes before the resolve ends knows.
  private func attempt(_ videoID: String, client: Client) async -> Outcome {
    let hasNewSession = client.needsSession && visitorData != nil
      && seededAt.map { Date().timeIntervalSince($0) < Self.newSession } == true
    do {
      let json = try await player(videoID: videoID, client: client)
      if visitorData == nil, let seeded = Self.visitorData(fromPlayer: json) {
        visitorData = seeded
        seededAt = Date()
      }
      switch Self.parse(json, videoID: videoID, client: client) {
      case .success(let stream): return .stream(stream)
      case .failure(let error):
        if case .unplayable(let reason) = error, reason.hasPrefix("LOGIN_REQUIRED") {
          if hasNewSession { signInAsked.insert(videoID) }
          return .loginRequired(reason)
        }
        return .unplayable(error)
      }
    } catch {
      return .failed(error.localizedDescription)
    }
  }

  /// The anonymous web session the visionOS client needs: without `visitorData` YouTube
  /// answers LOGIN_REQUIRED ("confirm you're not a bot") for public videos.
  private func seedSession(videoID: String) async {
    var components = URLComponents(string: "https://www.youtube.com/watch")!
    components.queryItems = [URLQueryItem(name: "v", value: videoID),
                             URLQueryItem(name: "bpctr", value: "9999999999"),
                             URLQueryItem(name: "has_verified", value: "1")]
    guard let url = components.url else { return }
    if let consent = HTTPCookie(properties: [.domain: ".youtube.com", .path: "/", .name: "SOCS",
                                             .value: "CAI", .secure: true,
                                             .expires: Date(timeIntervalSinceNow: 365 * 86_400)]) {
      session.configuration.httpCookieStorage?.setCookie(consent)
    }
    var request = URLRequest(url: url, timeoutInterval: Self.clientBudget)
    request.setValue(Client.webSafariUserAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
    // Plain: the stream's own requests ask about the name, and none may wait for this one's check.
    guard let (data, response) = try? await session.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let html = String(data: data, encoding: .utf8) else { return }
    visitorData = Self.visitorData(in: html)
    seededAt = visitorData == nil ? nil : Date()
    Logger.app.info("YouTube session seeded: visitorData \(self.visitorData == nil ? "missing" : "ok", privacy: .public)")
  }

  static func visitorData(in html: String) -> String? {
    quotedValue("VISITOR_DATA", in: html) ?? quotedValue("visitorData", in: html)
  }

  /// `responseContext.visitorData` on a player answer — enough to retry VISIONOS when
  /// the watch page did not yield `VISITOR_DATA` (SmartTubeIOS `InnerTubeAPI+Player`).
  static func visitorData(fromPlayer json: [String: Any]) -> String? {
    let context = json["responseContext"] as? [String: Any]
    let value = context?["visitorData"] as? String
    guard let value, !value.isEmpty else { return nil }
    return value
  }

  static func quotedValue(_ key: String, in text: String) -> String? {
    guard let range = text.range(of: "\"\(key)\":\"([^\"]+)\"", options: .regularExpression) else {
      return nil
    }
    return text[range].split(separator: "\"").dropFirst(2).first.map(String.init)
  }

  private func player(videoID: String, client: Client) async throws -> [String: Any] {
    var components = URLComponents(string: client.endpoint)!
    components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")]
    var request = URLRequest(url: components.url!, timeoutInterval: Self.clientBudget)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(client.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue(client.nameID, forHTTPHeaderField: "X-YouTube-Client-Name")
    request.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
    if client.needsSession {
      request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
      if let visitorData { request.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id") }
    }
    var context = client.context
    if client.needsSession, let visitorData { context["visitorData"] = visitorData }
    var playback: [String: Any] = ["html5Preference": "HTML5_PREF_WANTS"]
    var body: [String: Any] = [
      "context": ["client": context],
      "videoId": videoID,
      "racyCheckOk": true,
      "contentCheckOk": true
    ]
    if client.isEmbedded {
      // WEB_EMBEDDED_PLAYER answers "no longer supported" without a third-party embedder,
      // and UNPLAYABLE when that embedder is youtube.com itself (yt-dlp, SmartTubeIOS).
      body["context"] = ["client": context, "thirdParty": ["embedUrl": "https://www.reddit.com/"]]
      playback["referer"] = "https://www.youtube.com/watch?v=\(videoID)"
    }
    body["playbackContext"] = ["contentPlaybackContext": playback]
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await session.resolvedData(for: request)
    guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
      throw URLError(.badServerResponse)
    }
    guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw URLError(.cannotParseResponse)
    }
    return json
  }

  static func parse(_ json: [String: Any], videoID: String,
                    client: Client) -> Result<YouTubeStream, YouTubeStreamError> {
    let playability = json["playabilityStatus"] as? [String: Any]
    let status = playability?["status"] as? String ?? "UNKNOWN"
    guard status == "OK" else {
      return .failure(.unplayable("\(status): \(playability?["reason"] as? String ?? "-")"))
    }
    let streaming = json["streamingData"] as? [String: Any]
    let hls = (streaming?["hlsManifestUrl"] as? String).flatMap(URL.init(string:))
    let muxed = streaming.flatMap(muxedURL(in:))
    guard let url = hls ?? muxed else {
      return .failure(.noStream)
    }
    let stated = (streaming?["expiresInSeconds"] as? String).flatMap(TimeInterval.init) ?? 6 * 3600
    let fromURL = expiryLifetime(of: url) ?? stated
    let lifetime = min(stated, max(0, fromURL))
    return .success(YouTubeStream(videoID: videoID, masterURL: url, userAgent: client.userAgent,
                                  client: client.name, expiresAt: Date(timeIntervalSinceNow: lifetime),
                                  isHLS: hls != nil))
  }

  /// A combined progressive file (itag 18 / 22, or any `formats[]` row with a plain URL).
  /// HLS is preferred when both exist; this is what still plays when every client withholds
  /// `hlsManifestUrl`.
  static func muxedURL(in streaming: [String: Any]) -> URL? {
    let formats = streaming["formats"] as? [[String: Any]] ?? []
    let playable: [(height: Int, url: URL)] = formats.compactMap { format in
      guard let url = (format["url"] as? String).flatMap(URL.init(string:)) else { return nil }
      return (format["height"] as? Int ?? 0, url)
    }
    return playable.max(by: { $0.height < $1.height })?.url
  }

  static func expiryLifetime(of url: URL) -> TimeInterval? {
    YouTubeStream.expiry(in: url)?.timeIntervalSinceNow
  }

  // MARK: - Clients

  /// InnerTube identities, from SmartTubeIOS `InnerTubeClients.swift` (yt-dlp, 2026-07).
  struct Client: Sendable {
    let name: String
    let nameID: String
    let version: String
    let userAgent: String
    let endpoint: String
    let needsSession: Bool
    var isEmbedded = false
    let context: [String: any Sendable]

    static let webSafariUserAgent =
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15,gzip(gfe)"

    static let visionOS: Client = {
      let ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
      return Client(name: "VISIONOS", nameID: "101", version: "1.02", userAgent: ua,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: true,
                    context: ["clientName": "VISIONOS", "clientVersion": "1.02",
                              "deviceMake": "Apple", "deviceModel": "RealityDevice17,1",
                              "userAgent": ua, "osName": "visionOS", "osVersion": "26.5.23O471",
                              "hl": "ru", "gl": "US"])
    }()

    static let iOS: Client = {
      let ua = "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
      return Client(name: "IOS", nameID: "5", version: "21.26.4", userAgent: ua,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: false,
                    context: ["clientName": "IOS", "clientVersion": "21.26.4",
                              "deviceMake": "Apple", "deviceModel": "iPhone16,2",
                              "userAgent": ua, "osName": "iPhone", "osVersion": "18.3.2.22D82",
                              "hl": "ru", "gl": "US"])
    }()

    /// yt-dlp `web_safari`: the WEB client with a Safari UA gets `hlsManifestUrl` where
    /// the Chrome UA gets SABR only; HLS from manifest.googlevideo.com needs no `pot=`.
    /// Answers for uploads the visionOS client calls «Видео недоступно» (PhgY8cOJiQA,
    /// Sasha 2026-11-29).
    static let webSafari: Client = {
      let version = "2.20260708.00.00"
      return Client(name: "WEB_SAFARI", nameID: "1", version: version, userAgent: webSafariUserAgent,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: true,
                    context: ["clientName": "WEB", "clientVersion": version,
                              "userAgent": webSafariUserAgent, "hl": "ru", "gl": "US"])
    }()

    /// The iframe player's client; HLS for most embeddable videos without a token.
    static let webEmbedded: Client = {
      let version = "2.20260708.00.00"
      var client = Client(name: "WEB_EMBEDDED_PLAYER", nameID: "56", version: version,
                          userAgent: webSafariUserAgent,
                          endpoint: "https://www.youtube.com/youtubei/v1/player",
                          needsSession: true,
                          context: ["clientName": "WEB_EMBEDDED_PLAYER", "clientVersion": version,
                                    "clientScreen": "EMBED", "hl": "ru", "gl": "US"])
      client.isEmbedded = true
      return client
    }()

    /// m.youtube.com on an iPad; per yt-dlp no PO token for HLS.
    static let mobileWeb: Client = {
      let ua = "Mozilla/5.0 (iPad; CPU OS 16_7_10 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.6 Mobile/15E148 Safari/604.1,gzip(gfe)"
      let version = "2.20260708.05.00"
      return Client(name: "MWEB", nameID: "2", version: version, userAgent: ua,
                    endpoint: "https://www.youtube.com/youtubei/v1/player",
                    needsSession: true,
                    context: ["clientName": "MWEB", "clientVersion": version,
                              "userAgent": ua, "hl": "ru", "gl": "US"])
    }()

    /// No watch-page cookie; asked in parallel with the seed so a stalled session cannot
    /// spend the card's deadline.
    static let immediate: [Client] = [.iOS]
    /// Need `visitorData`; raced once the watch page (or a player `responseContext`) has it.
    static let sessionLeaders: [Client] = [.visionOS, .webSafari]
    static let remainder: [Client] = [.webEmbedded, .mobileWeb]
    static let order: [Client] = immediate + sessionLeaders + remainder
  }
}

/// YouTube's HLS master, made safe for AVFoundation.
///
/// The visionOS master mixes H.264 with VP9 (and AV1) variants; tvOS can pick a VP9 one
/// it then fails to decode even with resolution hints set (SmartTubeIOS
/// `filterHLSMasterManifest`). Filtering the master — not loading one variant — keeps
/// ABR and the `EXT-X-MEDIA` audio renditions. Relative URIs are made absolute, because the
/// filtered master is served from a custom scheme.
public enum YouTubeHLSMaster {

  /// H.264 up to 1080p when that ladder exists; otherwise any H.264 variant, so a
  /// 1440p-only master still plays on tvOS instead of the VP9 original.
  public static func playable(_ manifest: String, baseURL: URL) -> String {
    let hd = filtered(manifest, baseURL: baseURL)
    if hasVariants(hd) { return hd }
    let avc = filtered(manifest, baseURL: baseURL, maximumHeight: .max)
    return hasVariants(avc) ? avc : manifest
  }

  public static func filtered(_ manifest: String, baseURL: URL,
                              maximumHeight: Int = 1080, codec: String = "avc1") -> String {
    var output: [String] = []
    var dropNextURI = false
    for line in manifest.components(separatedBy: .newlines) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.isEmpty { continue }
      if trimmed.hasPrefix("#EXT-X-STREAM-INF:") {
        let keeps = trimmed.localizedCaseInsensitiveContains(codec)
          && (height(in: trimmed).map { $0 <= maximumHeight } ?? false)
        dropNextURI = !keeps
        if keeps { output.append(line) }
        continue
      }
      if trimmed.hasPrefix("#") {
        output.append(absolutized(tag: line, baseURL: baseURL))
        continue
      }
      // A URI line: the variant the last STREAM-INF described.
      if dropNextURI {
        dropNextURI = false
        continue
      }
      output.append(URL(string: trimmed, relativeTo: baseURL)?.absoluteString ?? trimmed)
    }
    return output.joined(separator: "\n") + "\n"
  }

  /// True when at least one variant survives — otherwise play the master as it came.
  public static func hasVariants(_ manifest: String) -> Bool {
    manifest.contains("#EXT-X-STREAM-INF:")
  }

  static func height(in streamInf: String) -> Int? {
    guard let range = streamInf.range(of: #"RESOLUTION=\d+x\d+"#, options: .regularExpression) else {
      return nil
    }
    return streamInf[range].split(separator: "x").last.flatMap { Int($0) }
  }

  /// `URI="…"` in an `EXT-X-MEDIA` (audio rendition) tag, made absolute.
  static func absolutized(tag: String, baseURL: URL) -> String {
    guard let start = tag.range(of: "URI=\"") else { return tag }
    guard let end = tag[start.upperBound...].firstIndex(of: "\"") else { return tag }
    let uri = String(tag[start.upperBound..<end])
    guard let absolute = URL(string: uri, relativeTo: baseURL)?.absoluteString, absolute != uri else {
      return tag
    }
    return tag.replacingCharacters(in: start.upperBound..<end, with: absolute)
  }
}
