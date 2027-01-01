import XCTest
@testable import PiraticMetadata

/// The YouTube resolver's pure parts: the player answer and the master filter.
final class YouTubeStreamResolverTests: XCTestCase {

  private let base = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/index.m3u8")!

  private let master = """
  #EXTM3U
  #EXT-X-INDEPENDENT-SEGMENTS
  #EXT-X-MEDIA:URI="audio/234/index.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES,AUTOSELECT=YES
  #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",DEFAULT=YES,AUTOSELECT=YES,LANGUAGE="en",URI="subs/en.m3u8"
  #EXT-X-STREAM-INF:BANDWIDTH=4500000,CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,AUDIO="234",SUBTITLES="subs"
  https://manifest.googlevideo.com/v/137/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=9000000,CODECS="vp09.00.51.08,mp4a.40.2",RESOLUTION=3840x2160,AUDIO="234",SUBTITLES="subs"
  https://manifest.googlevideo.com/v/313/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=12000000,CODECS="avc1.640033,mp4a.40.2",RESOLUTION=2560x1440,AUDIO="234",SUBTITLES="subs"
  https://manifest.googlevideo.com/v/400/index.m3u8
  #EXT-X-STREAM-INF:BANDWIDTH=1200000,CODECS="avc1.4d401f,mp4a.40.2",RESOLUTION=854x480,AUDIO="234",SUBTITLES="subs"
  v/135/index.m3u8
  """

  func testKeepsH264UpTo1080pAndAudio() {
    let out = YouTubeHLSMaster.filtered(master, baseURL: base)
    XCTAssertTrue(out.contains("/v/137/"))
    XCTAssertFalse(out.contains("/v/313/"), "VP9 dropped")
    XCTAssertFalse(out.contains("/v/400/"), "over 1080p dropped")
    XCTAssertTrue(out.contains("https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/v/135/index.m3u8"),
                  "relative variant made absolute")
    XCTAssertTrue(out.contains("URI=\"https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/audio/234/index.m3u8\""),
                  "audio rendition kept and made absolute")
    XCTAssertTrue(out.contains("TYPE=SUBTITLES"), "caption renditions stay in the master")
    XCTAssertTrue(out.contains("URI=\"https://manifest.googlevideo.com/api/manifest/hls_variant/id/x/file/subs/en.m3u8\""))
    XCTAssertEqual(out.components(separatedBy: "#EXT-X-STREAM-INF:").count - 1, 2)
  }

  func testNoH264LeavesNoVariants() {
    let vp9Only = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="vp09.00.40.08",RESOLUTION=1920x1080
    a.m3u8
    """
    XCTAssertFalse(YouTubeHLSMaster.hasVariants(YouTubeHLSMaster.filtered(vp9Only, baseURL: base)))
  }

  /// A master with H.264 only above 1080p still plays: `playable` drops the height cap
  /// rather than handing AVPlayer the VP9 original.
  func testPlayableFallsBackToUncappedH264() {
    let tall = """
    #EXTM3U
    #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="vp09.00.40.08",RESOLUTION=1920x1080
    vp9.m3u8
    #EXT-X-STREAM-INF:BANDWIDTH=2,CODECS="avc1.640033",RESOLUTION=2560x1440
    avc.m3u8
    """
    let out = YouTubeHLSMaster.playable(tall, baseURL: base)
    XCTAssertTrue(out.contains("avc.m3u8"))
    XCTAssertFalse(out.contains("vp9.m3u8"))
  }

  func testParsesHLSAndExpiry() throws {
    let json: [String: Any] = [
      "playabilityStatus": ["status": "OK"],
      "streamingData": ["hlsManifestUrl": "https://manifest.googlevideo.com/m.m3u8",
                        "expiresInSeconds": "21540"]
    ]
    let stream = try YouTubeStreamResolver.parse(json, videoID: "abc", client: .visionOS).get()
    XCTAssertEqual(stream.masterURL.host, "manifest.googlevideo.com")
    XCTAssertEqual(stream.client, "VISIONOS")
    XCTAssertTrue(stream.isHLS)
    XCTAssertGreaterThan(stream.expiresAt.timeIntervalSinceNow, 21_000)
  }

  func testParsesMuxedWhenHLSIsMissing() throws {
    let json: [String: Any] = [
      "playabilityStatus": ["status": "OK"],
      "streamingData": [
        "expiresInSeconds": "21540",
        "formats": [
          ["itag": 18, "height": 360, "url": "https://redirector.googlevideo.com/videoplayback?expire=9999999999&id=18"],
          ["itag": 22, "height": 720, "url": "https://redirector.googlevideo.com/videoplayback?expire=9999999999&id=22"]
        ]
      ]
    ]
    let stream = try YouTubeStreamResolver.parse(json, videoID: "abc", client: .iOS).get()
    XCTAssertFalse(stream.isHLS)
    XCTAssertEqual(stream.masterURL.lastPathComponent, "videoplayback")
    XCTAssertTrue(stream.masterURL.absoluteString.contains("id=22"), "taller muxed row wins")
  }

  func testPrefersHLSWhenMuxedIsAlsoPresent() throws {
    let json: [String: Any] = [
      "playabilityStatus": ["status": "OK"],
      "streamingData": [
        "hlsManifestUrl": "https://manifest.googlevideo.com/m.m3u8",
        "formats": [["itag": 18, "height": 360, "url": "https://redirector.googlevideo.com/videoplayback"]]
      ]
    ]
    let stream = try YouTubeStreamResolver.parse(json, videoID: "abc", client: .iOS).get()
    XCTAssertTrue(stream.isHLS)
    XCTAssertEqual(stream.masterURL.host, "manifest.googlevideo.com")
  }

  func testExpiryFromPathAndQuery() {
    let path = URL(string: "https://manifest.googlevideo.com/api/manifest/hls_variant/expire/2000000000/id/x/index.m3u8")!
    XCTAssertEqual(YouTubeStream.expiry(in: path)?.timeIntervalSince1970, 2_000_000_000)
    let query = URL(string: "https://redirector.googlevideo.com/videoplayback?expire=2000000000&id=18")!
    XCTAssertEqual(YouTubeStream.expiry(in: query)?.timeIntervalSince1970, 2_000_000_000)
    let soon = URL(string: "https://manifest.googlevideo.com/expire/\(Int(Date().timeIntervalSince1970) + 30)/index.m3u8")!
    XCTAssertTrue(YouTubeStream.needsRefresh(soon))
    let later = URL(string: "https://manifest.googlevideo.com/expire/\(Int(Date().timeIntervalSince1970) + 3_600)/index.m3u8")!
    XCTAssertFalse(YouTubeStream.needsRefresh(later))
  }

  func testParseHonoursSoonerURLExpiry() throws {
    let soon = Int(Date().timeIntervalSince1970) + 90
    let json: [String: Any] = [
      "playabilityStatus": ["status": "OK"],
      "streamingData": [
        "hlsManifestUrl": "https://manifest.googlevideo.com/api/manifest/hls_variant/expire/\(soon)/index.m3u8",
        "expiresInSeconds": "21540"
      ]
    ]
    let stream = try YouTubeStreamResolver.parse(json, videoID: "abc", client: .visionOS).get()
    XCTAssertLessThan(stream.expiresAt.timeIntervalSinceNow, 120)
    XCTAssertFalse(stream.isFresh)
  }

  func testUnplayableCarriesReason() {
    let json: [String: Any] = ["playabilityStatus": ["status": "LOGIN_REQUIRED", "reason": "Sign in"]]
    guard case .failure(.unplayable(let reason)) = YouTubeStreamResolver.parse(json, videoID: "a", client: .iOS) else {
      return XCTFail("expected unplayable")
    }
    XCTAssertEqual(reason, "LOGIN_REQUIRED: Sign in")
  }

  func testOKWithoutHLSIsNoStream() {
    let json: [String: Any] = ["playabilityStatus": ["status": "OK"], "streamingData": ["formats": []]]
    guard case .failure(.noStream) = YouTubeStreamResolver.parse(json, videoID: "a", client: .iOS) else {
      return XCTFail("expected noStream")
    }
  }

  func testVisitorDataFromWatchPage() {
    let html = #"…ytcfg.set({"INNERTUBE_API_KEY":"k","VISITOR_DATA":"Cgt4eXo%3D","X":1})…"#
    XCTAssertEqual(YouTubeStreamResolver.visitorData(in: html), "Cgt4eXo%3D")
  }

  func testVisitorDataFromClientContext() {
    let html = #"ytcfg.set({"INNERTUBE_CONTEXT":{"client":{"visitorData":"CgtFromClient"}}})"#
    XCTAssertEqual(YouTubeStreamResolver.visitorData(in: html), "CgtFromClient")
  }

  func testVisitorDataFromPlayerResponse() {
    let json: [String: Any] = ["responseContext": ["visitorData": "CgtFromPlayer"]]
    XCTAssertEqual(YouTubeStreamResolver.visitorData(fromPlayer: json), "CgtFromPlayer")
  }

  // Not on Linux: the losing requests are cancelled on their way, and `URLSession` there
  // sometimes never comes back from that.
  #if !os(Linux)
  /// Session clients race: one answering UNPLAYABLE does not stop the other's HLS.
  func testRacedClientsTakeTheOneWithHLS() async throws {
    let configuration = YouTubeStreamResolver.defaultConfiguration
    configuration.protocolClasses = [InnerTubeStub.self]
    let resolver = YouTubeStreamResolver(configuration: configuration)
    let stream = try await resolver.stream(for: "race")
    XCTAssertEqual(stream.client, "WEB_SAFARI")
    await resolver.invalidate("race")
    let again = try await resolver.stream(for: "race")
    XCTAssertEqual(again.masterURL, stream.masterURL)
  }

  /// iOS needs no watch-page session: it still answers when VISIONOS / WEB are unplayable.
  func testSessionlessIOSStillWins() async throws {
    let configuration = YouTubeStreamResolver.defaultConfiguration
    configuration.protocolClasses = [InnerTubeIOSStub.self]
    let resolver = YouTubeStreamResolver(configuration: configuration)
    let stream = try await resolver.stream(for: "ios-only")
    XCTAssertEqual(stream.client, "IOS")
    XCTAssertTrue(stream.isHLS)
  }
  #endif

  /// YouTube's bot check with a session made a moment ago: every client is asked once, none
  /// twice, and the press hears that YouTube wants a sign-in.
  func testSignInRequestIsToldAndNotRepeated() async {
    let configuration = YouTubeStreamResolver.defaultConfiguration
    configuration.protocolClasses = [InnerTubeSignInStub.self]
    InnerTubeSignInStub.playerRequests.reset()
    let resolver = YouTubeStreamResolver(configuration: configuration)
    let answer = await resolver.answer(for: "sign-in", within: .seconds(10))
    XCTAssertEqual(answer, .signIn)
    XCTAssertEqual(InnerTubeSignInStub.playerRequests.value, YouTubeStreamResolver.Client.order.count)
  }

  /// The deadline holds though the resolve behind it is still waiting for YouTube.
  func testDeadlineDoesNotWaitForTheResolve() async {
    let configuration = YouTubeStreamResolver.defaultConfiguration
    configuration.protocolClasses = [InnerTubeSilentStub.self]
    let resolver = YouTubeStreamResolver(configuration: configuration)
    let started = Date()
    let answer = await resolver.answer(for: "silent", within: .milliseconds(200))
    XCTAssertEqual(answer, .nothing)
    XCTAssertLessThan(Date().timeIntervalSince(started), 2)
  }
}

private final class RequestCount: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func add() { lock.withLock { count += 1 } }
  func reset() { lock.withLock { count = 0 } }
}

/// A session is given, and every client wants a sign-in.
private final class InnerTubeSignInStub: URLProtocol {
  static let playerRequests = RequestCount()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    let body: Data
    if url.path == "/watch" {
      body = Data(#"<script>ytcfg.set({"VISITOR_DATA":"Cgt4eXo%3D"})</script>"#.utf8)
    } else {
      Self.playerRequests.add()
      body = Data(#"{"playabilityStatus":{"status":"LOGIN_REQUIRED","reason":"Sign in to confirm you’re not a bot"}}"#.utf8)
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

/// Never answers.
private final class InnerTubeSilentStub: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {}
  override func stopLoading() {}
}

/// Watch page with a visitorData; VISIONOS unplayable, WEB with an HLS master.
private final class InnerTubeStub: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    var body = Data()
    if url.path == "/watch" {
      body = Data(#"<script>ytcfg.set({"VISITOR_DATA":"Cgt4eXo%3D"})</script>"#.utf8)
    } else {
      let sent = request.httpBodyStream.map { stream -> Data in
        stream.open(); defer { stream.close() }
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
        return data
      } ?? request.httpBody ?? Data()
      let text = String(decoding: sent, as: UTF8.self)
      if text.contains("\"clientName\":\"WEB\"") {
        body = Data(#"{"playabilityStatus":{"status":"OK"},"streamingData":{"hlsManifestUrl":"https://manifest.googlevideo.com/web.m3u8"}}"#.utf8)
      } else {
        body = Data(#"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"x"}}"#.utf8)
      }
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

/// Only the iOS client returns HLS — the session clients stay UNPLAYABLE.
private final class InnerTubeIOSStub: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    var body = Data()
    if url.path == "/watch" {
      body = Data(#"<script>ytcfg.set({"VISITOR_DATA":"Cgt4eXo%3D"})</script>"#.utf8)
    } else {
      let sent = request.httpBodyStream.map { stream -> Data in
        stream.open(); defer { stream.close() }
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; data.append(buffer, count: n) }
        return data
      } ?? request.httpBody ?? Data()
      let text = String(decoding: sent, as: UTF8.self)
      if text.contains("\"clientName\":\"IOS\"") {
        body = Data(#"{"playabilityStatus":{"status":"OK"},"streamingData":{"hlsManifestUrl":"https://manifest.googlevideo.com/ios.m3u8"}}"#.utf8)
      } else {
        body = Data(#"{"playabilityStatus":{"status":"UNPLAYABLE","reason":"x"}}"#.utf8)
      }
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
