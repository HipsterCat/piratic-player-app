import CoreModels
import Foundation
import PiraticMedia
import Synchronization
import XCTest
@testable import ProviderAddon

/// A plugin added by its link, on answers kept from Stremio's own example (`example…`) and on
/// ones written after the protocol's pages.
final class ProviderAddonTests: XCTestCase {
  // MARK: A server that answers what it is told to

  private final class Server: Sendable {
    private let state: Mutex<(answers: [String: (String, Int)], asked: [String])>
    init(_ answers: [String: (String, Int)]) { state = Mutex((answers, [])) }

    /// What came after the host, in order.
    var asked: [String] { state.withLock { $0.asked } }

    var send: Addon.Send {
      { request in
        let url = request.url!.absoluteString
        let path = String(url.drop { $0 != ":" }.dropFirst(3).drop { $0 != "/" })
        let answer = self.state.withLock { state in
          state.asked.append(path)
          return state.answers[path] ?? state.answers["*"] ?? ("404: Not Found", 404)
        }
        if answer.1 == 0 { throw URLError(.timedOut) }
        return (Data(answer.0.utf8), answer.1)
      }
    }
  }

  /// github.com/Stremio/stremio-static-addon-example, as it answered on 2026-12-27.
  private let exampleManifest = """
    {"id": "com.stremio.nowexample", "version": "0.0.1", "name": "Now.sh Example", "description": "Example Add-on",
     "resources": ["catalog", "meta", "stream"], "types": ["movie"],
     "catalogs": [{"type": "movie", "id": "BigBuckBunnyCatalog", "name": "Big Buck Bunny Catalog"}]}
    """
  private let exampleStreams = """
    {"streams": [{"availability": 1,
      "url": "http://distribution.bbb3d.renderfarming.net/video/mp4/bbb_sunflower_1080p_30fps_normal.mp4"}]}
    """

  private let shelfManifest = """
    {"id": "org.example.shelf", "version": "1.0.0", "name": "Моя полка", "description": "Фильмы",
     "types": ["movie", "series"], "idPrefixes": ["tt"], "catalogs": [],
     "resources": ["stream", "player", "library", 7, {"name": "meta", "types": ["movie"], "idPrefixes": ["shelf:"]}]}
    """

  private func addon(_ manifest: String, _ answers: [String: (String, Int)] = [:],
                     link: String = "https://shelf.example/key/manifest.json") async throws -> (Addon, Server) {
    let path = "/" + link.split(separator: "/").dropFirst(2).joined(separator: "/")
    let server = Server(answers.merging([path: (manifest, 200)]) { $1 })
    return (try await Addon.connect(to: link, send: server.send), server)
  }

  private func film(_ imdb: String? = "tt0133093") -> TitleQuery {
    TitleQuery(kind: .movie, ids: Set([imdb.map { ExternalID(.imdb, $0) }].compactMap { $0 }), names: ["Матрица"])
  }

  private let series = TitleQuery(kind: .show, ids: [ExternalID(.imdb, "tt0898266")])

  private func assertRefused(_ link: String, _ error: AddonError, line: UInt = #line) {
    XCTAssertThrowsError(try AddonAddress(link), line: line) { XCTAssertEqual($0 as? AddonError, error, line: line) }
  }

  private func connectError(_ answer: (String, Int)) async -> AddonError? {
    let server = Server(["*": answer])
    do {
      _ = try await Addon.connect(to: "https://shelf.example/manifest.json", send: server.send)
      return nil
    } catch { return error as? AddonError }
  }

  // MARK: The link

  func testOnlyASecureLinkToAManifestIsTaken() throws {
    XCTAssertEqual(try AddonAddress(" https://a.example/k%3D1/manifest.json\n").manifestURL.absoluteString,
                   "https://a.example/k%3D1/manifest.json")
    XCTAssertEqual(try AddonAddress("stremio://a.example/manifest.json").manifestURL.scheme, "https")
    assertRefused("http://a.example/manifest.json", .insecureAddress)
    assertRefused("https://a.example/", .badAddress)
    assertRefused("ftp://a.example/manifest.json", .badAddress)
    assertRefused("a.example/manifest.json", .badAddress)
    assertRefused("", .badAddress)
  }

  func testPlainHTTPIsForTheHomeNetworkAlone() throws {
    for host in ["localhost:7000", "nas.local", "192.168.1.5:7000", "10.0.0.2", "172.16.0.1"] {
      XCTAssertTrue(try AddonAddress("http://\(host)/manifest.json").isLocal, host)
    }
    for host in ["172.32.0.1", "8.8.8.8", "192.168.1.5.example.com", "10.example.com", "notlocal"] {
      assertRefused("http://\(host)/manifest.json", .insecureAddress)
    }
  }

  func testTheKeyInTheLinkIsNotPrinted() throws {
    let address = try AddonAddress("https://a.example/secret/manifest.json?token=secret")
    XCTAssertEqual("\(address)", "a.example")
    XCTAssertFalse(String(reflecting: address).contains("secret"))
  }

  func testAnIDStaysInItsPlaceInThePath() throws {
    let address = try AddonAddress("https://a.example/key%2F1/manifest.json?token=t")
    XCTAssertEqual(address.url("stream", type: "movie", id: "../a/b?c")?.absoluteString,
                   "https://a.example/key%2F1/stream/movie/..%2Fa%2Fb%3Fc.json?token=t")
  }

  // MARK: The manifest

  func testAPluginIsWhatItsManifestSays() async throws {
    let (shelf, _) = try await addon(shelfManifest)
    XCTAssertEqual(shelf.id, "addon:org.example.shelf")
    XCTAssertEqual(shelf.provider?.displayName, "Моя полка")
    XCTAssertEqual(shelf.tracker?.scrobbles, true)
    XCTAssertTrue(shelf.manifest.answers(.stream, .series, id: "tt1:1:1"))
    XCTAssertFalse(shelf.manifest.answers(.stream, .movie, id: "kitsu:1"))

    let (example, _) = try await addon(exampleManifest)
    XCTAssertNotNil(example.provider)
    XCTAssertNil(example.tracker)
    XCTAssertFalse(example.manifest.answers(.stream, .series, id: "tt1:1:1"))
  }

  func testWhatCannotBeAddedSaysWhy() async {
    var error = await connectError(("<html>", 200))
    XCTAssertEqual(error, .notAddon)
    error = await connectError((#"{"id": "", "name": "", "resources": []}"#, 200))
    XCTAssertEqual(error, .notAddon)
    error = await connectError(("", 500))
    XCTAssertEqual(error, .http(500))
    error = await connectError((#"{"id": "a", "name": "A", "types": ["movie"], "resources": ["catalog"]}"#, 200))
    XCTAssertEqual(error, .nothingToUse)
    error = await connectError((#"{"id": "a", "name": "A", "types": ["tv"], "resources": ["stream"]}"#, 200))
    XCTAssertEqual(error, .nothingToUse)
    error = await connectError((#"{"id": "a", "name": "A", "types": ["movie"], "resources": ["stream"], "behaviorHints": {"configurationRequired": true}}"#, 200))
    XCTAssertEqual(error, .needsSetup)
  }

  // MARK: Playback

  private let matrix = #"""
    {"streams": [
      {"infoHash": "24c8802e2624e17d46cd555f364debd949f2c81e", "fileIdx": 0, "name": "4K"},
      {"ytId": "m8e-FF8MsqU"},
      {"externalUrl": "https://www.netflix.com/title/20557937", "name": "Netflix"},
      {"url": "http://cdn.example/a.mp4"},
      {"url": "https://cdn.example/a.mkv", "name": "4K"},
      {"url": "https://cdn.example/file?id=1", "behaviorHints": {"filename": "The.Matrix.2160p.mkv"}},
      {"url": 5},
      {"url": "https://cdn.example/master.m3u8", "name": "Полка\n1080p", "title": "Дубляж",
       "subtitles": [{"id": "1", "url": "https://cdn.example/ru.vtt", "lang": "rus"},
                     {"id": "2", "url": "https://cdn.example/f.vtt", "lang": "English forced"},
                     {"id": "3", "url": "http://127.0.0.1:11470/subtitles.vtt", "lang": "eng"}],
       "behaviorHints": {"notWebReady": true, "bingeGroup": "shelf-1080p", "videoSize": 4000000000,
                         "proxyHeaders": {"request": {"Referer": "https://shelf.example/"}}}},
      {"url": "https://cdn.example/a-sd.mp4", "description": "Оригинал, 480p"}
    ]}
    """#

  func testOnlyWhatThePlayerOpensIsOffered() async throws {
    let (shelf, server) = try await addon(shelfManifest, ["/key/stream/movie/tt0133093.json": (matrix, 200)])
    let provider = try XCTUnwrap(shelf.provider)
    let streams = try await provider.streams(for: film(), target: .title)
    XCTAssertEqual(streams.compactMap(\.url?.absoluteString), ["https://cdn.example/master.m3u8", "https://cdn.example/a-sd.mp4"])
    let first = try XCTUnwrap(streams.first)
    XCTAssertEqual(first.quality, .fullHD)
    XCTAssertEqual(first.details, "Дубляж")
    XCTAssertEqual(first.size, 4_000_000_000)
    XCTAssertEqual(first.group, "shelf-1080p")
    XCTAssertEqual(first.subtitles.map(\.language), ["ru", nil])
    XCTAssertEqual(first.subtitles.map(\.label), [nil, "English forced"])

    let offers = try await provider.offers(for: film(), target: .title)
    let offer = try XCTUnwrap(offers.first)
    XCTAssertEqual(offers.count, 1)
    XCTAssertTrue(offer.playsInApp)
    XCTAssertEqual(offer.qualities, [.fullHD, .sd])

    let best = try await provider.playback(of: first)
    XCTAssertEqual(best.url, first.url)
    XCTAssertEqual(best.headers, ["Referer": "https://shelf.example/"])
    XCTAssertEqual(best.subtitles, first.subtitles)
    XCTAssertEqual(best.alternates, [], "another stream may be another voice")
    let second = try await provider.playback(of: streams[1])
    XCTAssertEqual(second.url, streams[1].url)
    XCTAssertEqual(Set(server.asked.dropFirst()), ["/key/stream/movie/tt0133093.json"])
  }

  func testTheNextEpisodeGoesOnWithTheSameKind() {
    func stream(_ key: String, _ name: String?, details: String? = nil, group: String? = nil) -> PlaybackStream {
      PlaybackStream(provider: "addon:a", key: key, target: .title, name: name, details: details, group: group)
    }
    let streams = [stream("0", "4K", group: "4k"), stream("1", "HD"), stream("2", "HD", details: "Кубик")]
    XCTAssertEqual(AddonProvider.choice(from: streams)?.key, "0")
    XCTAssertEqual(AddonProvider.choice(from: streams, remembered: "HD")?.key, "1")
    XCTAssertEqual(AddonProvider.choice(from: streams, remembered: "LostFilm")?.key, "0")
    // Asked again, the plugin put them in another order.
    XCTAssertEqual(AddonProvider.choice(from: streams, picked: stream("0", "HD", details: "Кубик"))?.key, "2")
    XCTAssertNil(AddonProvider.choice(from: streams, picked: stream("0", "SD")))
  }

  func testAnEpisodeIsAskedByItsNumbers() async throws {
    let answer = #"{"streams": [{"url": "https://cdn.example/e.mp4"}]}"#
    let (shelf, server) = try await addon(shelfManifest, ["*": (answer, 200)])
    let provider = try XCTUnwrap(shelf.provider)
    _ = try await provider.offers(for: series, target: .title)
    _ = try await provider.streams(for: series, target: .episode(season: 9, number: 17))
    XCTAssertEqual(Array(server.asked.dropFirst()), ["/key/stream/series/tt0898266%3A1%3A1.json",
                                                     "/key/stream/series/tt0898266%3A9%3A17.json"])
  }

  func testATitleItCannotKnowIsNotAskedAbout() async throws {
    let (shelf, server) = try await addon(shelfManifest)
    let provider = try XCTUnwrap(shelf.provider)
    let nameless = try await provider.offers(for: film(nil), target: .title)
    XCTAssertEqual(nameless, [])
    XCTAssertEqual(server.asked.count, 1, "the manifest alone")
    // 404: a plugin made of files.
    let missing = try await provider.offers(for: film(), target: .title)
    XCTAssertEqual(missing, [])
  }

  func testABrokenPluginFailsInsteadOfHavingNothing() async throws {
    for answer in [("", 500), ("", 0), ("<html>", 200)] {
      let (shelf, _) = try await addon(shelfManifest, ["*": answer])
      let provider = try XCTUnwrap(shelf.provider)
      do {
        _ = try await provider.offers(for: film(), target: .title)
        XCTFail("\(answer) read as an answer")
      } catch {}
    }
  }

  func testTheExampleHasOnlyAnInsecureStream() async throws {
    let (example, _) = try await addon(exampleManifest, ["*": (exampleStreams, 200)])
    let offers = try await XCTUnwrap(example.provider).offers(for: film(), target: .title)
    XCTAssertEqual(offers, [])
    let answer = try JSONDecoder().decode(AddonStreamAnswer.self, from: Data(exampleStreams.utf8))
    XCTAssertEqual(answer.streams?.values.count, 1)
  }

  func testAHomeServerMayPlayOverPlainHTTP() async throws {
    let answer = #"{"streams": [{"url": "http://192.168.1.5:7000/a.mp4"}, {"url": "http://cdn.example/a.mp4"}]}"#
    let (home, _) = try await addon(shelfManifest, ["*": (answer, 200)], link: "http://192.168.1.5:7000/manifest.json")
    let streams = try await XCTUnwrap(home.provider).streams(for: film(), target: .title)
    XCTAssertEqual(streams.compactMap(\.url?.absoluteString), ["http://192.168.1.5:7000/a.mp4"])
    let (far, _) = try await addon(shelfManifest, ["*": (answer, 200)])
    let none = try await XCTUnwrap(far.provider).streams(for: film(), target: .title)
    XCTAssertEqual(none, [], "a server on the internet doesn't point into the home")
    do {
      _ = try await XCTUnwrap(far.provider).playback(of: XCTUnwrap(streams.first))
      XCTFail("the same plugin by another link plays what only the home server may")
    } catch {
      XCTAssertEqual(error as? AddonError, .noStream)
    }
  }

  func testQualityInAPluginsWords() {
    let words: [(String, Offer.Quality?)] = [
      ("4K HDR", .uhd), ("The.Matrix.1999.2160p.WEB", .uhd), ("Full HD", .fullHD), ("🎬 1080p", .fullHD),
      ("HD", .hd), ("HDR", nil), ("SD", .sd), ("Полка", nil),
    ]
    for (text, quality) in words { XCTAssertEqual(AddonStreamAnswer.quality(in: text), quality, text) }
  }

  func testIMDbNumbersInOneForm() {
    XCTAssertEqual(Addon.imdb("133093"), "tt0133093")
    XCTAssertEqual(Addon.imdb("tt0133093"), "tt0133093")
    XCTAssertEqual(Addon.imdb("tt10872600"), "tt10872600")
    for bad in [nil, "", "0", "tt", "movie/603"] { XCTAssertNil(Addon.imdb(bad)) }
  }

  // MARK: Tracking

  private let ids = ["imdb": "tt0898266"]

  private func job(season: Int? = nil, episode: Int? = nil) -> TrackerJob {
    TrackerJob(service: "addon:org.example.shelf", kinopubID: 1, season: season, episode: episode, watchedAt: Date())
  }

  func testThePlayersPlaceGoesInMilliseconds() async throws {
    let (shelf, server) = try await addon(shelfManifest, ["*": ("{}", 200)])
    let tracker = try XCTUnwrap(shelf.tracker)
    let item = ScrobbleItem(kinopubID: 1, season: 9, episode: 17, duration: 1200)
    let outcome = await tracker.scrobble(.pause, item: item, progress: 25, ids: ids)
    XCTAssertEqual(outcome, .done)
    XCTAssertEqual(server.asked.last,
                   "/key/player/series/tt0898266%3A9%3A17/action=pause&currentTime=300000&duration=1200000.json")
    let unknown = await tracker.scrobble(.stop, item: ScrobbleItem(kinopubID: 1, season: nil, episode: nil),
                                         progress: 100, ids: ids)
    XCTAssertEqual(unknown, .drop)
  }

  func testWatchedFilmsEpisodesAndSeasons() async throws {
    let (shelf, server) = try await addon(shelfManifest, ["*": ("{}", 200)])
    let tracker = try XCTUnwrap(shelf.tracker)
    _ = await tracker.send(job(), ids: ids)
    _ = await tracker.send(job(season: 1, episode: 2), ids: ids)
    var season = job(season: 1)
    season.plays = (1...101).map { EpisodeNumber(season: 1, episode: $0) }
    let outcome = await tracker.send(season, ids: ids)
    XCTAssertEqual(outcome, .done)
    let asked = Array(server.asked.dropFirst())
    XCTAssertEqual(asked.count, 4, "a hundred episodes a call")
    XCTAssertEqual(asked[0], "/key/library/movie/tt0898266/action=watched.json")
    XCTAssertEqual(asked[1], "/key/library/series/tt0898266/action=watched&videoId=tt0898266%3A1%3A2.json")
    XCTAssertEqual(asked[3], "/key/library/series/tt0898266/action=watched&videoId=tt0898266%3A1%3A101.json")
  }

  func testWhatATrackerPluginIsNotTold() async throws {
    let (shelf, server) = try await addon(shelfManifest, ["*": ("{}", 200)])
    let tracker = try XCTUnwrap(shelf.tracker)
    let film = TrackerSubject(itemID: 1, isSeries: false)
    XCTAssertFalse(tracker.rates(film))
    XCTAssertEqual(tracker.marks(job(), of: film, plays: [], at: .date(.distantPast)), [])
    XCTAssertEqual(tracker.marks(job(), of: film, plays: [], at: .now).count, 1)
    var rating = job()
    rating.score = 8
    let rated = await tracker.send(rating, ids: ids)
    XCTAssertEqual(rated, .drop)
    let wholeSeason = await tracker.send(job(season: 1), ids: ids)
    XCTAssertEqual(wholeSeason, .drop)
    let unmatched = await tracker.send(job(), ids: [:])
    XCTAssertEqual(unmatched, .retry)
    XCTAssertEqual(server.asked.count, 1, "the manifest alone")
  }

  func testAMarkIsKeptWhileThePluginIsDown() async throws {
    for (status, expected) in [(0, TrackerOutcome.retry), (503, .retry), (429, .retry), (404, .drop), (200, .done)] {
      let (shelf, _) = try await addon(shelfManifest, ["*": ("", status)])
      let outcome = await shelf.tracker?.send(job(), ids: ids)
      XCTAssertEqual(outcome, expected, "\(status)")
    }
  }

  // MARK: Kept by the app

  func testASavedPluginIsTheSamePluginWithoutTheNetwork() async throws {
    let (shelf, _) = try await addon(shelfManifest)
    let kept = try JSONEncoder().encode(SavedAddon(shelf))
    let again = try XCTUnwrap(JSONDecoder().decode(SavedAddon.self, from: kept).addon())
    XCTAssertEqual(again.manifest, shelf.manifest)
    XCTAssertEqual(again.address.manifestURL, shelf.address.manifestURL)
    XCTAssertNotNil(again.provider)
    XCTAssertNotNil(again.tracker)
  }

  func testTheListKeepsOneOfEachPlugin() async throws {
    let (shelf, _) = try await addon(shelfManifest)
    let (example, _) = try await addon(exampleManifest)
    let (moved, _) = try await addon(shelfManifest, link: "https://shelf.example/new/manifest.json")
    var mine = AddonList()
    mine.add(shelf)
    mine.add(example)
    mine.add(moved)
    XCTAssertEqual(mine.items, [SavedAddon(moved), SavedAddon(example)])

    var theirs = AddonList()
    theirs.add(shelf)
    XCTAssertEqual(mine.merged(with: theirs).items, [SavedAddon(shelf), SavedAddon(example)])
    mine.remove(shelf)
    XCTAssertEqual(mine.items, [SavedAddon(example)])
  }

  func testAnUnreadablePluginDoesNotTakeTheOthersWithIt() async throws {
    let (shelf, _) = try await addon(shelfManifest)
    let one = String(decoding: try JSONEncoder().encode(SavedAddon(shelf)), as: UTF8.self)
    let list = try JSONDecoder().decode(AddonList.self, from: Data("[{\"link\": 7}, \(one)]".utf8))
    XCTAssertEqual(list.items, [SavedAddon(shelf)])
  }

  /// Requests with a key in their address are kept out of the network log by this.
  func testEveryRequestStartsWithTheAddressPrefix() throws {
    let address = try AddonAddress("stremio://shelf.example:8080/key/manifest.json?token=1")
    XCTAssertEqual(address.requestPrefix, "https://shelf.example:8080/key/")
    let url = try XCTUnwrap(address.url("stream", type: "movie", id: "tt0133093"))
    XCTAssertTrue(url.absoluteString.hasPrefix(address.requestPrefix))
    XCTAssertTrue(address.manifestURL.absoluteString.hasPrefix(address.requestPrefix))
  }
}
