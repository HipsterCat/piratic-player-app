import Nuke
import XCTest
@testable import PiraticUI

/// One title picture is one file on disk, whatever the day and whichever screen asks.
final class ArtworkKeptCopyTests: XCTestCase {
  private let day: TimeInterval = 86_400
  private var directory: URL!
  private var cache: DataCache!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("KeptCopy-\(UUID().uuidString)")
    cache = try DataCache(path: directory)
    AnswerURLProtocol.reset()
  }

  override func tearDown() {
    cache.flush()
    try? FileManager.default.removeItem(at: directory)
  }

  private func poster(_ id: Int, _ query: String) throws -> URL {
    try XCTUnwrap(URL(string: "https://w.test/img/poster/by/kinopub/\(id)?\(query)"))
  }

  private func freshID() -> Int { Int.random(in: 10_000_000...99_999_999) }

  private var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [AnswerURLProtocol.self]
    return URLSession(configuration: configuration)
  }

  /// «Подписки» knows no IMDb id, «Сериалы» does; tomorrow is another day. One picture.
  func testOneKeyForAnyDayAndAnyIDsTheScreenKnows() throws {
    let shelf = try poster(1, "w=410&imdb=tt37196475&kinopoisk=8251366&lang=ru")
    let follows = try poster(1, "w=410&lang=ru")
    let now = Date(timeIntervalSince1970: day * 20_000)
    let keys = [WorkerArtwork.daily(shelf, now: now), WorkerArtwork.daily(follows, now: now),
                WorkerArtwork.daily(shelf, now: now + day)].map(WorkerArtwork.cacheID(for:))
    XCTAssertEqual(Set(keys).count, 1)
    XCTAssertEqual(Artwork.request(shelf).imageID, Artwork.request(follows).imageID)
    XCTAssertEqual(Artwork.originalRequest(shelf).imageID, Artwork.request(follows).imageID)
  }

  func testAnotherPictureIsAnotherKey() throws {
    let base = WorkerArtwork.cacheID(for: try poster(1, "w=410&lang=ru"))
    for other in ["w=600&lang=ru", "w=410&lang=en", "w=410&lang=ru&s=2", "w=410&lang=ru&edit=w5"] {
      XCTAssertNotEqual(base, WorkerArtwork.cacheID(for: try poster(1, other)), other)
    }
    XCTAssertNotEqual(base, WorkerArtwork.cacheID(for: try poster(2, "w=410&lang=ru")))
    XCTAssertNil(WorkerArtwork.cacheID(for: try XCTUnwrap(URL(string: "https://m.staticpop.net/poster/item/big/1.jpg"))))
  }

  /// A cover an older build left under yesterday's address is drawn, not downloaded again.
  func testACopyUnderAFormerDaysAddressIsTakenOver() throws {
    let id = freshID()
    let today = WorkerArtwork.day()
    let asked = try poster(id, "w=410&imdb=tt1&lang=ru&art=2&d=\(today)")
    let newest = Data("two days ago".utf8)
    cache.storeData(newest, for: try poster(id, "w=410&imdb=tt1&lang=ru&art=2&d=\(today - 2)").absoluteString)
    cache.storeData(Data("older".utf8), for: try poster(id, "w=410&imdb=tt1&lang=ru&art=2&d=\(today - 5)").absoluteString)

    XCTAssertEqual(Artwork.adoptKeptCopy(for: asked, in: cache), newest)
    // Neither is left behind, and the worker is still to be asked about it.
    XCTAssertTrue(WorkerArtwork.formerKeys(of: asked).allSatisfy { !cache.containsData(for: $0.key) })
    XCTAssertNotEqual(Artwork.keptCopies.value(for: asked)?.day, today)
  }

  /// The worker gives a title a new edit token when any of its pictures changed: the copy
  /// before it is drawn at once and checked, except after a pick made on this device.
  func testANewEditTokenTakesOverTheCopyBeforeIt() throws {
    let id = freshID()
    let before = try poster(id, "w=410&lang=ru&edit=w1")
    let bytes = Data("cover".utf8)
    Artwork.keptCopies.set(ArtworkKeptCopy(edit: "w1", day: WorkerArtwork.day(), file: "abc"), for: before)
    cache.storeData(bytes, for: try XCTUnwrap(WorkerArtwork.cacheID(for: before)))

    XCTAssertNil(Artwork.adoptKeptCopy(for: try poster(id, "w=410&lang=ru&edit=l2"), in: cache))
    let after = try poster(id, "w=410&lang=ru&edit=w2")
    XCTAssertEqual(Artwork.adoptKeptCopy(for: after, in: cache), bytes)
    XCTAssertEqual(Artwork.keptCopies.value(for: after), ArtworkKeptCopy(edit: "w2", day: 0, file: "abc"))
  }

  private func external(_ tmdb: Int, _ query: String) throws -> URL {
    try XCTUnwrap(URL(string: "https://w.test/img/poster/by/tmdb/tv/\(tmdb)?\(query)"))
  }

  /// A title Кинопаб lacks is asked for by its TMDB id: one key too, whatever the day.
  func testATMDBRouteIsATitlePictureToo() throws {
    let url = try external(259_878, "w=454")
    XCTAssertEqual(WorkerArtwork.titleID(of: url), -1_000_519_757)
    XCTAssertEqual(WorkerArtwork.titleID(of: try XCTUnwrap(URL(string: "https://w.test/img/poster/by/tmdb/movie/603"))),
                   -1_000_001_206)
    let now = Date(timeIntervalSince1970: day * 20_000)
    XCTAssertNotEqual(WorkerArtwork.daily(url, now: now), WorkerArtwork.daily(url, now: now + day))
    XCTAssertEqual(WorkerArtwork.cacheID(for: WorkerArtwork.daily(url, now: now)),
                   WorkerArtwork.cacheID(for: WorkerArtwork.daily(url, now: now + day)))
    for other in ["https://w.test/t/p/w500/a.jpg", "https://w.test/img/poster/by/kinopub/1/ru/poster.jpg",
                  "https://w.test/img/poster/by/tmdb/person/5"] {
      XCTAssertNil(WorkerArtwork.titleID(of: try XCTUnwrap(URL(string: other))), other)
    }
  }

  /// «Рассвет Воут»: an old answer kept under the title's newest token gives way to today's.
  func testAnOldAnswerOfATMDBRouteIsTakenOverAndReplaced() async throws {
    let tmdb = freshID()
    let kept = try external(tmdb, "w=454&edit=w7")
    cache.storeData(Data("english".utf8), for: kept.absoluteString)
    let asked = WorkerArtwork.daily(kept)
    XCTAssertEqual(Artwork.adoptKeptCopy(for: asked, in: cache), Data("english".utf8))
    XCTAssertFalse(cache.containsData(for: kept.absoluteString))
    XCTAssertNotEqual(Artwork.keptCopies.value(for: asked)?.day, WorkerArtwork.day())

    // Nuke files what was adopted under the picture's key.
    let key = try XCTUnwrap(WorkerArtwork.cacheID(for: asked))
    cache.storeData(Data("english".utf8), for: key)
    AnswerURLProtocol.answer(body: Data("russian cover".utf8), file: "ru")
    let said = expectation(forNotification: Artwork.pictureDidChange, object: nil) {
      $0.userInfo?["titleID"] as? Int == -(1_000_000_000 + tmdb * 2 + 1)
    }
    await Artwork.checkKeptCopy(at: asked, session: session, cache: cache)
    await fulfillment(of: [said], timeout: 2)
    XCTAssertEqual(cache.cachedData(for: key), Data("russian cover".utf8))
  }

  private func keep(_ bytes: Data, file: String, at url: URL) throws {
    Artwork.keptCopies.set(ArtworkKeptCopy(edit: "", day: 1, file: file), for: url)
    cache.storeData(bytes, for: try XCTUnwrap(WorkerArtwork.cacheID(for: url)))
  }

  func testACheckThatFindsTheSameFileDownloadsNothing() async throws {
    let url = try poster(freshID(), "w=410&lang=ru")
    try keep(Data("cover".utf8), file: "abc", at: url)
    AnswerURLProtocol.answer(body: Data("other length".utf8), file: "abc")
    await Artwork.checkKeptCopy(at: url, session: session, cache: cache)
    XCTAssertEqual(AnswerURLProtocol.methods, ["HEAD"])
    XCTAssertEqual(Artwork.keptCopies.value(for: url)?.day, WorkerArtwork.day())
  }

  func testACheckThatFindsAnotherFileReplacesTheCopyAndSaysSo() async throws {
    let id = freshID()
    let url = try poster(id, "w=410&lang=ru")
    try keep(Data("english".utf8), file: "en", at: url)
    AnswerURLProtocol.answer(body: Data("russian cover".utf8), file: "ru")
    let said = expectation(forNotification: Artwork.pictureDidChange, object: nil) {
      $0.userInfo?["titleID"] as? Int == id
    }
    await Artwork.checkKeptCopy(at: url, session: session, cache: cache)
    await fulfillment(of: [said], timeout: 2)
    XCTAssertEqual(AnswerURLProtocol.methods, ["HEAD", "GET"])
    XCTAssertEqual(cache.cachedData(for: try XCTUnwrap(WorkerArtwork.cacheID(for: url))), Data("russian cover".utf8))
    XCTAssertEqual(Artwork.keptCopies.value(for: url)?.file, "ru")
  }

  /// Its picture on disk, its note lost: the check says which file it is.
  func testACopyWithNoNoteIsAskedAboutToo() async throws {
    let url = try poster(freshID(), "w=410&lang=ru")
    cache.storeData(Data("cover".utf8), for: try XCTUnwrap(WorkerArtwork.cacheID(for: url)))
    XCTAssertNil(Artwork.keptCopies.value(for: url))
    AnswerURLProtocol.answer(body: Data("cover".utf8), file: "abc")
    await Artwork.checkKeptCopy(at: url, session: session, cache: cache)
    XCTAssertEqual(Artwork.keptCopies.value(for: url)?.file, "abc")
    XCTAssertEqual(Artwork.keptCopies.value(for: url)?.day, WorkerArtwork.day())
  }

  func testAFailedCheckKeepsTheCopy() async throws {
    let url = try poster(freshID(), "w=410&lang=ru")
    try keep(Data("cover".utf8), file: "abc", at: url)
    AnswerURLProtocol.answer(status: 502, body: Data(), file: nil)
    await Artwork.checkKeptCopy(at: url, session: session, cache: cache)
    XCTAssertEqual(cache.cachedData(for: try XCTUnwrap(WorkerArtwork.cacheID(for: url))), Data("cover".utf8))
    XCTAssertEqual(Artwork.keptCopies.value(for: url)?.day, 1)
  }

  func testSameFileByNameElseByLength() {
    let named = ArtworkKeptCopy(edit: "", day: 1, file: "abc")
    XCTAssertEqual(named.isSameFile(name: "abc", length: 9, keptBytes: 5), true)
    XCTAssertEqual(named.isSameFile(name: "xyz", length: 5, keptBytes: 5), false)
    let unnamed = ArtworkKeptCopy(edit: "", day: 1, file: "")
    XCTAssertEqual(unnamed.isSameFile(name: "abc", length: 5, keptBytes: 5), true)
    XCTAssertNil(unnamed.isSameFile(name: nil, length: 0, keptBytes: 5))
    XCTAssertEqual(ArtworkKeptCopy(rawValue: named.rawValue), named)
  }
}

private final class AnswerURLProtocol: URLProtocol, @unchecked Sendable {
  private struct Answer { var status = 200; var body = Data(); var file: String? }
  nonisolated(unsafe) private static var current = Answer()
  nonisolated(unsafe) private(set) static var methods: [String] = []

  static func reset() { current = Answer(); methods = [] }
  static func answer(status: Int = 200, body: Data, file: String?) {
    current = Answer(status: status, body: body, file: file)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let answer = Self.current
    Self.methods.append(request.httpMethod ?? "")
    var headers = ["Content-Type": "image/webp", "Content-Length": String(answer.body.count)]
    headers["X-Piratic-File"] = answer.file
    let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil,
                                   headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if request.httpMethod != "HEAD" { client?.urlProtocol(self, didLoad: answer.body) }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
