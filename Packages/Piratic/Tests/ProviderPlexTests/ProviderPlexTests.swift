import CoreMediaServers
@testable import ProviderPlex
import XCTest

/// Plex's answers read, its nearest address, and what it is asked to stream.
final class ProviderPlexTests: XCTestCase {
  private let plex = PlexServerClient(baseURL: URL(string: "https://plex.example:32400")!, token: "secret")

  private func copy(_ version: String, width: Int, container: String = "mkv", codec: String = "h264",
                    tag: String? = nil, depth: Int? = nil, audio: String = "aac") -> MediaServerCopy {
    var copy = MediaServerCopy(itemID: "1", versionID: version)
    copy.width = width
    copy.container = container
    copy.videoCodec = codec
    copy.videoTag = tag
    copy.videoBitDepth = depth
    copy.voices = [.init(id: "a", language: "ru", codec: audio, isDefault: true)]
    return copy
  }

  private func server(_ connections: [(String, ServerReach)]) -> PlexServerClient.Server {
    .init(id: "s", name: "s", token: "t",
          connections: connections.map { .init(url: URL(string: $0.0)!, place: $0.1) }, owned: true)
  }

  func testPlexNamesCataloguesInBothAgentsShapes() {
    XCTAssertEqual(PlexServerClient.catalogueKeys([
      "guid": "plex://movie/5d776825880197001ec967c6",
      "Guid": [["id": "imdb://tt0137523"], ["id": "tmdb://550"], ["id": "tvdb://237"]],
    ]), ["imdb:tt0137523", "tmdb:550", "tvdb:237"])
    XCTAssertEqual(PlexServerClient.catalogueKeys(["guid": "com.plexapp.agents.thetvdb://81189?lang=en"]), ["tvdb:81189"])
  }

  func testPlexIsAskedForTheSmallerPicture() {
    var mp4 = copy("0", width: 1920, container: "mp4")
    mp4.partPath = "/library/parts/7/1/file.mp4"
    let step = MediaServerQuality(lines: 720, bitrate: 4_000_000)
    XCTAssertTrue(plex.opensAsItIs(mp4, voice: mp4.voices.first, quality: nil))
    XCTAssertFalse(plex.opensAsItIs(mp4, voice: mp4.voices.first, quality: step), "a file AVPlayer opens itself is converted too")
    let query = plex.streamQuery(mp4, quality: step, withSubtitles: false, session: "s")
    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    XCTAssertEqual(value("videoResolution"), "1280x720")
    XCTAssertEqual(value("maxVideoBitrate"), "4000")
    XCTAssertEqual(value("videoQuality"), "100")
  }

  func testPlexFilesOfAnItem() throws {
    let copies = plex.copies(in: [
      "viewOffset": 90_000,
      "Media": [
        ["width": 3840, "height": 1600, "container": "mkv", "duration": 7_200_000, "bitrate": 40_473, "Part": [[
          "id": 7, "size": 45_000_000_000, "key": "/library/parts/7/1/file.mkv", "container": "mkv",
          "Stream": [
            ["id": 1, "streamType": 1, "codec": "hevc", "bitDepth": 10, "colorTrc": "smpte2084"],
            ["id": 2, "streamType": 2, "codec": "ac3", "languageTag": "ru", "title": "LostFilm", "default": true],
            ["id": 3, "streamType": 2, "codec": "eac3", "languageTag": "en", "selected": true],
            ["id": 4, "streamType": 3, "codec": "srt", "languageTag": "en", "key": "/library/streams/4"],
            ["id": 5, "streamType": 3, "codec": "srt", "languageTag": "ru", "forced": true],
            ["id": 6, "streamType": 3, "codec": "srt", "languageTag": "ru"],
            ["id": 8, "streamType": 3, "codec": "pgs", "languageTag": "de"],
          ],
        ]]],
        // A film in two files would end halfway.
        ["width": 720, "Part": [["id": 8, "key": "/a"], ["id": 9, "key": "/b"]]],
      ],
    ], itemID: "42")
    let copy = try XCTUnwrap(copies.first)
    XCTAssertEqual(copies.count, 1)
    XCTAssertEqual(copy.qualityMark, "4K")
    XCTAssertEqual(copy.title, "4K · HDR10")
    XCTAssertEqual(copy.bitrate, 40_473_000)
    XCTAssertEqual(copy.size, 45_000_000_000)
    XCTAssertEqual(copy.resumeAt, 90)
    XCTAssertEqual(copy.duration, 7200)
    XCTAssertEqual(copy.voices.map(\.isDefault), [false, true], "the viewer's choice on the server, over the file's")
    XCTAssertEqual(copy.subtitles.map(\.language), ["en"])
    XCTAssertEqual(copy.embeddedSubtitle(languages: ["ru", "en"])?.id, "6")
    XCTAssertNil(copy.embeddedSubtitle(languages: ["en"]), "a file beside the video already covers it")
  }

  func testPlexPlaysAnMP4AsItIs() async throws {
    var copy = copy("0", width: 1920, container: "mp4")
    copy.partPath = "/library/parts/7/1/file.mp4"
    let stream = try await plex.open(copy, voice: copy.voices.first, quality: nil, subtitles: [])
    XCTAssertFalse(stream.isHLS)
    XCTAssertEqual(stream.url.path, "/library/parts/7/1/file.mp4")
  }

  /// Plex answers the pick of a voice with 200 and no body: it used to be read as JSON, and
  /// every title with another voice or subtitles than the server's pick failed (2026-12-25).
  func testPlexPlaysWithAnotherVoiceThanItsOwnPick() async throws {
    StubProtocol.reset(answer: Data())
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    var plex = plex
    plex.session = URLSession(configuration: configuration)
    var file = MediaServerCopy(itemID: "48", versionID: "0")
    file.partID = "80"
    file.partPath = "/library/parts/80/1/file.mkv"
    file.container = "mkv"
    file.videoCodec = "h264"
    file.voices = [.init(id: "370", name: nil, language: "ru", codec: "ac3", isDefault: true),
                   .init(id: "371", name: nil, language: "ru", codec: "ac3", isDefault: false)]
    let stream = try await plex.open(file, voice: file.voices[1], quality: nil, subtitles: [])
    XCTAssertTrue(stream.isHLS)
    XCTAssertEqual(StubProtocol.requests.compactMap { URL(string: $0)?.path() },
                   ["/library/parts/80", "/video/:/transcode/universal/decision"])
    XCTAssertEqual(plex.fileAddress(of: file)?.path(), "/library/parts/80/1/file.mkv")
  }

  func testPlexRepacksTheRest() {
    let copy = copy("1", width: 1920)
    XCTAssertFalse(plex.opensAsItIs(copy, voice: copy.voices.first, quality: nil))
    let query = PlexServerClient.transcodeQuery(copy, withSubtitles: true, session: "s")
    func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
    XCTAssertEqual(value("mediaIndex"), "1")
    XCTAssertEqual(value("subtitles"), "segmented")
    XCTAssertEqual(value("X-Plex-Platform"), "Generic")
  }

  func testTheNearestAddressIsTriedFirst() {
    let server = server([("https://relay", .relay), ("http://home", .home), ("https://away", .remote), ("https://home", .home)])
    XCTAssertEqual(server.candidates(allowsInsecure: false).map(\.url.absoluteString), ["https://home", "https://away", "https://relay"])
    XCTAssertEqual(server.candidates(allowsInsecure: true).map(\.url.absoluteString),
                   ["https://home", "http://home", "https://away", "https://relay"])
  }

  func testAServerInUseIsOnlyLookedForNearer() {
    let server = server([("https://relay", .relay), ("https://away", .remote), ("https://home", .home)])
    func nearer(than url: String) -> [String] {
      server.candidates(nearerThan: URL(string: url)!, allowsInsecure: false).map(\.url.absoluteString)
    }
    XCTAssertEqual(nearer(than: "https://relay"), ["https://home", "https://away"])
    XCTAssertEqual(nearer(than: "https://home"), [])
    XCTAssertEqual(nearer(than: "https://old"), ["https://home", "https://away"], "an address that still answers never gives way to the relay")
  }

  func testAFasterFartherAddressWaitsForTheNearer() async {
    let all = server([("https://home", .home), ("https://away", .remote), ("https://relay", .relay)]).candidates(allowsInsecure: false)
    let home = await PlexServerClient.nearest(all) { address in
      if address.place == .home { try? await Task.sleep(for: .milliseconds(50)) }
      return true
    }
    XCTAssertEqual(home?.place, .home)
    let away = await PlexServerClient.nearest(all) { $0.place != .home }
    XCTAssertEqual(away?.place, .remote)
    let none = await PlexServerClient.nearest(all) { _ in false }
    XCTAssertNil(none)
  }

  func testTheRelayGetsAStreamThatFitsIt() {
    let relay = PlexServerClient(baseURL: plex.baseURL, token: "secret", isRelay: true)
    var film = copy("0", width: 1920, container: "mp4")
    film.partPath = "/library/parts/7/1/file.mp4"
    film.bitrate = 12_000_000
    XCTAssertFalse(relay.opensAsItIs(film, voice: film.voices.first, quality: nil), "never the file itself")
    func limit() -> String? {
      relay.streamQuery(film, quality: MediaServerQuality.ladder.first, withSubtitles: false, session: "s")
        .first { $0.name == "maxVideoBitrate" }?.value
    }
    XCTAssertEqual(limit(), "1500", "whatever the viewer picked")
    film.bitrate = 900_000
    XCTAssertNil(limit())
  }

  func testAnAnswerThatIgnoredTheFilterFindsNothingElse() {
    let answer: [String: Any] = ["Metadata": [
      ["ratingKey": "5", "guid": "plex://movie/5d776825880197001ec967c6"],
      ["ratingKey": "6", "guid": "plex://movie/5d776825880197001ec967c7"],
      ["ratingKey": "7", "guid": "local://7"],
    ]]
    XCTAssertEqual(PlexServerClient.items(in: answer, withPlexID: "5d776825880197001ec967c6"), ["5"])
  }

  private func json(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  func testPlexPlacesTakeTheSeriesIDs() throws {
    let hub = try json(#"""
    {"Metadata":[
      {"ratingKey":"11","grandparentRatingKey":"3","type":"episode","title":"Cat's in the Bag","grandparentTitle":"Breaking Bad",
       "index":2,"parentIndex":1,"lastViewedAt":1798032959,"year":2008,"duration":1200000,"Guid":[{"id":"tmdb://62086"}]},
      {"ratingKey":"9","type":"movie","title":"Fight Club","viewOffset":300000,"lastViewedAt":1798032960,"year":1999,"duration":1200000},
      {"ratingKey":"20","type":"clip","title":"Home video","viewOffset":300000,"lastViewedAt":1798032961}]}
    """#)
    let titles = try json(#"""
    {"Metadata":[{"ratingKey":"3","type":"show","year":2008,"Guid":[{"id":"imdb://tt0903747"},{"id":"tmdb://1396"},{"id":"tvdb://81189"}]},
                 {"ratingKey":"9","type":"movie","year":1999,"Guid":[{"id":"tmdb://550"}]}]}
    """#)
    let places = PlexServerClient.adding(titles: titles, to: PlexServerClient.places(in: hub))
    XCTAssertEqual(places.map(\.itemID), ["9", "11"])
    XCTAssertEqual(places[0].progress, 0.25)
    XCTAssertEqual(places[0].keys, ["tmdb:550"])
    XCTAssertFalse(places[0].isSeries)
    XCTAssertEqual(places[1].keys, ["imdb:tt0903747", "tmdb:1396", "tvdb:81189"])
    XCTAssertEqual([places[1].season, places[1].episode], [1, 2])
    XCTAssertNil(places[1].progress, "an episode not begun")
    XCTAssertEqual(places[1].title, "Breaking Bad")
  }

  func testDiscoverWatchlistRejectsARepeatedPage() async throws {
    let body = #"""
    {"MediaContainer":{"size":1,"totalSize":2,"Metadata":[
      {"ratingKey":"1","title":"Film","type":"movie","Guid":[{"id":"tmdb://550"}]}
    ]}}
    """#
    StubProtocol.reset(answer: Data(body.utf8))
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    var client = plex
    client.session = URLSession(configuration: configuration)

    do {
      _ = try await client.discoverWatchlist()
      XCTFail("A repeated page must not replace a complete cached list.")
    } catch let error as URLError {
      XCTAssertEqual(error.code, .cannotParseResponse)
    }
    let queries = StubProtocol.requests.compactMap { URLComponents(string: $0)?.queryItems }
    XCTAssertEqual(queries.compactMap { $0.first { $0.name == "X-Plex-Container-Start" }?.value }, ["0", "1"])
    XCTAssertTrue(queries.allSatisfy { $0.contains(URLQueryItem(name: "includeGuids", value: "1")) })
  }

  func testWatchlistStateAndChanges() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    var list = PlexServerClient.Watchlist(accountToken: "secret")
    list.discover.session = URLSession(configuration: configuration)
    list.metadata.session = list.discover.session

    StubProtocol.reset(answer: Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"5d77","type":"movie"}]}}"#.utf8))
    let key = try await list.key(tmdbID: 603, isSeries: false)
    XCTAssertEqual(key, "5d77")
    XCTAssertTrue(StubProtocol.requests[0].contains("type=1"))

    StubProtocol.reset(answer: Data(#"{"MediaContainer":{"size":0}}"#.utf8))
    let missing = try await list.key(tmdbID: 1, isSeries: true)
    XCTAssertNil(missing)

    StubProtocol.reset(answer: Data(#"{"MediaContainer":{"UserState":{"ratingKey":"5d77","watchlistedAt":1700000000}}}"#.utf8))
    var isListed = try await list.contains("5d77")
    XCTAssertTrue(isListed)
    StubProtocol.reset(answer: Data(#"{"MediaContainer":{"UserState":[{"ratingKey":"5d77"}]}}"#.utf8))
    isListed = try await list.contains("5d77")
    XCTAssertFalse(isListed)
    // No state in the answer: the list is read.
    StubProtocol.reset(answer: Data(#"{"MediaContainer":{"totalSize":1,"Metadata":[{"ratingKey":"5d77","title":"Film","type":"movie"}]}}"#.utf8))
    isListed = try await list.contains("5d77")
    XCTAssertTrue(isListed)

    StubProtocol.reset(answer: Data())
    try await list.set("5d77", true)
    try await list.set("5d77", false)
    XCTAssertEqual(StubProtocol.requests, [
      "https://discover.provider.plex.tv/actions/addToWatchlist?ratingKey=5d77",
      "https://discover.provider.plex.tv/actions/removeFromWatchlist?ratingKey=5d77",
    ])
  }

  func testPlexMarks() {
    let marks = PlexServerClient.skipMarks(in: ["Marker": [
      ["type": "intro", "startTimeOffset": 1000, "endTimeOffset": 61_000],
      ["type": "commercial", "startTimeOffset": 70_000, "endTimeOffset": 80_000],
      ["type": "credits", "startTimeOffset": 7_000_000, "endTimeOffset": 7_100_000],
    ]])
    XCTAssertEqual(marks, [.init(kind: .intro, start: 1, end: 61), .init(kind: .credits, start: 7000, end: 7100)])
  }

  /// The first connections hang: the file is asked about again, a write never is.
  func testASilentServerIsAskedAboutTheFileAgain() async throws {
    StubProtocol.reset(answer: Data(#"{"MediaContainer":{"Metadata":[{"Media":[{"width":1920,"Part":[{"id":1,"key":"/a.mp4"}]}]}]}}"#.utf8), silent: 2)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    var plex = plex
    plex.session = URLSession(configuration: configuration)
    let copies = try await plex.copies(of: "48")
    XCTAssertEqual(copies.map(\.width), [1920])
    XCTAssertEqual(StubProtocol.requests.count, 3)
    XCTAssertEqual(PlexServerClient.fileWaits.reduce(0, +), 20)

    StubProtocol.reset(answer: Data(), silent: 1)
    do {
      try await plex.send("library/parts/1", method: "PUT")
      XCTFail("answered")
    } catch { XCTAssertEqual((error as? URLError)?.code, .timedOut) }
    XCTAssertEqual(StubProtocol.requests.count, 1)
  }

  // MARK: The plugin

  func testTheRelayIsKnownToTheClient() throws {
    let plugin = PlexPlugin(accountToken: { nil })
    func client(_ reach: ServerReach?, token: String? = "t") -> PlexServerClient? {
      plugin.library(at: MediaServerConnection(url: plex.baseURL, token: token, reach: reach)) as? PlexServerClient
    }
    XCTAssertEqual(client(.relay)?.isRelay, true)
    XCTAssertEqual(client(.home)?.isRelay, false)
    XCTAssertEqual(client(nil)?.isRelay, false)
    XCTAssertNil(client(.home, token: nil), "signed out")
    XCTAssertFalse(plugin.findsAddresses)
    XCTAssertTrue(PlexPlugin(accountToken: { "account" }).findsAddresses)
  }

  func testItsErrorsAreNamedForTheApp() {
    func fault(_ error: PlexServerClient.ClientError) -> MediaServerFault { error.fault }
    XCTAssertEqual([fault(.http(401)), fault(.noStream), fault(.noServer)], [.http(401), .noStream, .other])
  }
}

/// Answers every request with the same bytes and remembers its address.
private final class StubProtocol: URLProtocol {
  nonisolated(unsafe) static var answer: Data?
  nonisolated(unsafe) static var requests: [String] = []
  nonisolated(unsafe) private static var silent = 0
  private static let lock = NSLock()

  /// `silent`: how many of the first requests time out.
  static func reset(answer: Data?, silent: Int = 0) {
    lock.withLock {
      self.answer = answer
      self.silent = silent
      requests = []
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let (answer, isSilent) = Self.lock.withLock { () -> (Data?, Bool) in
      Self.requests.append(request.url?.absoluteString ?? "")
      return (Self.answer, Self.requests.count <= Self.silent)
    }
    if isSilent {
      client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
      return
    }
    guard let answer, let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
      return
    }
    client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                        cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: answer)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
