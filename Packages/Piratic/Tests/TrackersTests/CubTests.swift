import CoreModels
import Foundation
import Synchronization
import XCTest
@testable import Trackers

/// CUB: what it is told, how its answers read, and a token that is renewed once.
final class CubTests: XCTestCase {
  /// Answers in turn and keeps what was asked.
  private final class Service: Sendable {
    private let state: Mutex<(calls: [(path: String, body: String)], answers: [(String, Int)])>
    init(_ answers: [(String, Int)] = [(#"{"secuses":true}"#, 200)]) { state = Mutex(([], answers)) }
    var calls: [(path: String, body: String)] { state.withLock { $0.calls } }

    @Sendable func send(_ request: URLRequest) async throws -> (Data, Int) {
      let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
        .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
      let answer: (String, Int)? = state.withLock { state in
        state.calls.append((String(request.url!.path().dropFirst("/api/".count)), String(decoding: body ?? Data(), as: UTF8.self)))
        return state.answers.isEmpty ? nil : state.answers.removeFirst()
      }
      // Lets another caller in while this one waits.
      try? await Task.sleep(for: .milliseconds(20))
      guard let answer else { throw URLError(.notConnectedToInternet) }
      return (Data(answer.0.utf8), answer.1)
    }

    var tracker: CubTracker { CubTracker(connection: TrackerConnection(access: { .token("t") }, send: send)) }
  }

  private let film = ["tmdb": "movie/603", "imdb": "tt0133093"]
  private let show = ["tmdb": "tv/1399", "tvdb": "121361"]

  private func job(season: Int? = nil, episode: Int? = nil, at date: Date = Date()) -> TrackerJob {
    TrackerJob(service: .cub, kinopubID: 1, season: season, episode: episode, watchedAt: date)
  }

  // MARK: Views

  func testWhatPlays() async {
    let service = Service([("{}", 200), ("{}", 200)])
    let film = await service.tracker.scrobble(.start, item: ScrobbleItem(kinopubID: 1, season: nil, episode: nil, duration: 8160.4),
                                              progress: 12.345, ids: film)
    _ = await service.tracker.scrobble(.stop, item: ScrobbleItem(kinopubID: 2, season: 2, episode: 3), progress: 100, ids: show)
    XCTAssertEqual(film, .done)
    XCTAssertEqual(service.calls.map(\.path), ["scrobble/start", "scrobble/stop"])
    XCTAssertEqual(service.calls[0].body, #"{"duration":8160,"imdb":"tt0133093","progress":12.35,"tmdb":603,"type":"movie"}"#)
    XCTAssertEqual(service.calls[1].body,
                   #"{"episode":3,"progress":100,"season":2,"show_tmdb":1399,"show_tvdb":121361,"type":"episode"}"#)
  }

  /// A series matched to a film's number is not that film.
  func testANumberOfTheOtherKindIsNotSent() {
    XCTAssertNil(CubTracker.cardID(["tmdb": "movie/603"], isSeries: true))
    XCTAssertEqual(CubTracker.cardID(["tmdb": "tv/1399"], isSeries: true), "tv_1399")
  }

  func testAnOldEndKeepsItsDate() async {
    let service = Service()
    _ = await service.tracker.send(job(season: 1, episode: 2, at: Date(timeIntervalSince1970: 1000)), ids: show)
    XCTAssertEqual(service.calls.first?.path, "history/add")
    XCTAssertEqual(service.calls.first?.body, #"{"card_id":"tv_1399","episode":2,"season":1,"watched_at":"1000000"}"#)
  }

  func testAMarkIsAJobAnEpisode() async {
    let service = Service()
    let subject = TrackerSubject(itemID: 1, isSeries: true, season: 1)
    var mark = job(season: 1)
    mark.isSeries = true
    let jobs = service.tracker.marks(mark, of: subject, plays: [EpisodeNumber(season: 1, episode: 1), EpisodeNumber(season: 1, episode: 2)],
                                     at: .unknown)
    XCTAssertEqual(Set(jobs.map(\.id)).count, 2)
    XCTAssertFalse(jobs[0].repeats(jobs[1]))
    _ = await service.tracker.send(jobs[1], ids: show)
    XCTAssertEqual(service.calls.first?.body, #"{"card_id":"tv_1399","episode":2,"season":1,"watched_at":"release"}"#)
  }

  /// Its refusals come with HTTP 500.
  func testItsOwnCodeDecides() async {
    let answers: [(String, TrackerOutcome)] = [
      (#"{"error":true,"code":300}"#, .drop), (#"{"error":true,"code":710}"#, .drop),
      (#"{"error":true,"code":700}"#, .retry), ("<html>", .retry),
    ]
    for (answer, expected) in answers {
      let outcome = await Service([(answer, 500)]).tracker.send(job(), ids: film)
      XCTAssertEqual(outcome, expected, answer)
    }
  }

  // MARK: Bookmarks

  func testABookmarkIsTheCard() throws {
    let details = #"{"id":603,"title":"Матрица","original_title":"The Matrix","homepage":"x","imdb_id":null,"genres":[{"id":28,"name":"боевик"}]}"#
    let card = try XCTUnwrap(CubTracker.card(details: Data(details.utf8)))
    XCTAssertEqual(card, #"{"genre_ids":[28],"id":603,"original_title":"The Matrix","source":"tmdb","title":"Матрица"}"#)
    XCTAssertNil(CubTracker.card(details: Data("{}".utf8)))
  }

  /// A film and a series under one number, and another list's entry, stay.
  func testOnlyTheSameTitlesBookmarkIsRemoved() async {
    let list = #"""
    {"secuses":true,"bookmarks":[
      {"id":1,"type":"book","card_id":603,"data":"{\"title\":\"Матрица\"}"},
      {"id":2,"type":"book","card_id":603,"data":"{\"name\":\"Сериал\"}"},
      {"id":3,"type":"like","card_id":603,"data":"{\"title\":\"Матрица\"}"},
      {"id":4,"type":"book","card_id":603,"data":"{}"}]}
    """#
    let service = Service([(list, 200), ("{}", 200)])
    let outcome = await service.tracker.removeBookmark(tmdbID: 603, isSeries: false)
    XCTAssertEqual(outcome, .done)
    XCTAssertEqual(service.calls.map(\.path), ["bookmarks/dump", "bookmarks/remove"])
    XCTAssertEqual(service.calls.last?.body, #"{"id":1}"#)
  }

  // MARK: The token

  private final class Keychain: Sendable {
    private let state: Mutex<(token: CubSession.Token?, lost: Int)>
    init(expiresIn: TimeInterval) {
      state = Mutex((.init(accessToken: "old", refreshToken: "r1", expiresAt: Date().addingTimeInterval(expiresIn), clientID: "app"), 0))
    }
    var token: CubSession.Token? { state.withLock { $0.token } }
    var lost: Int { state.withLock { $0.lost } }

    func session(_ service: Service) -> CubSession {
      CubSession(load: { self.token }, save: { new in self.state.withLock { $0.token = new }; return true },
                 lost: { self.state.withLock { $0.lost += 1 } }, send: service.send)
    }
  }

  private let renewed = (#"{"access_token":"new","refresh_token":"r2","expires_in":86400}"#, 200)

  /// The old refresh token sent twice would revoke every token the app has.
  func testManyCallersRenewOnce() async {
    let (service, keychain) = (Service([renewed]), Keychain(expiresIn: 60))
    let session = keychain.session(service)
    let all = await withTaskGroup(of: TrackerAccess.self) { group in
      for _ in 0..<5 { group.addTask { await session.access() } }
      return await group.reduce(into: []) { $0.append($1) }
    }
    XCTAssertEqual(all, Array(repeating: .token("new"), count: 5))
    XCTAssertEqual(service.calls.count, 1)
    XCTAssertEqual(service.calls.first?.body, #"{"client_id":"app","grant_type":"refresh_token","refresh_token":"r1"}"#)
    XCTAssertEqual(keychain.token?.refreshToken, "r2")
  }

  func testARefusedTokenIsRenewedOrForgotten() async {
    let keychain = Keychain(expiresIn: 86_400)
    let service = Service([(#"{"error":"invalid_grant"}"#, 400)])
    let session = keychain.session(service)
    let good = await session.access()
    XCTAssertEqual(good, .token("old"))
    await session.refused("another")
    XCTAssertGreaterThan(keychain.token?.expiresAt ?? .distantPast, Date())
    await session.refused("old")
    let gone = await session.access()
    XCTAssertEqual(gone, .signedOut)
    XCTAssertNil(keychain.token)
    XCTAssertEqual(keychain.lost, 1)
  }

  func testNoNetworkKeepsTheSignIn() async {
    let keychain = Keychain(expiresIn: -1)
    let access = await keychain.session(Service([])).access()
    XCTAssertEqual(access, .renewing)
    XCTAssertEqual(keychain.token?.refreshToken, "r1")
    XCTAssertEqual(keychain.lost, 0)
  }

  func testSigningIn() async throws {
    let code = #"{"device_code":"d","user_code":"WDJB-MJHT","verification_uri":"https://cub.best/activate","expires_in":600,"interval":5}"#
    let service = Service([(code, 200), (#"{"error":"authorization_pending"}"#, 400), (#"{"error":"slow_down"}"#, 400),
                           (#"{"error":"access_denied"}"#, 400), renewed])
    let session = Keychain(expiresIn: 0).session(service)
    let device = try await session.requestCode(clientID: "app")
    XCTAssertEqual(device.userCode, "WDJB-MJHT")
    var polls: [CubSession.Poll] = []
    for _ in 0..<3 { polls.append(try await session.poll(device, clientID: "app")) }
    XCTAssertEqual(polls, [.waiting, .slower, .declined])
    guard case .signedIn(let token) = try await session.poll(device, clientID: "app") else { return XCTFail("signed in") }
    XCTAssertEqual(token.accessToken, "new")
    XCTAssertEqual(token.clientID, "app")
  }

  func testItsName() {
    XCTAssertEqual(CubSession.name(in: Data(#"{"secuses":true,"user":{"id":1,"email":"viewer"}}"#.utf8)), "viewer")
    XCTAssertNil(CubSession.name(in: Data(#"{"secuses":true}"#.utf8)))
  }

  // MARK: Shorts

  func testShortsOfATitle() async throws {
    let one = #"{"id":3361,"status":"ready","file":"https://v.test/o/3361/o.mp4","screen":"https://v.test/o/3361/s.jpg","season":1,"episode":4,"start_point":235,"end_point":315}"#
    let film = #"{"id":833,"status":"ready","file":"https://v.test/o/833/o.mp4","screen":"","season":0,"episode":0,"start_point":7641,"end_point":7895}"#
    let service = Service([(#"{"secuses":true,"results":[\#(one),{"id":1,"status":"processing"},\#(film)]}"#, 200), (#"{"results":[]}"#, 200), (#"{"error":true,"code":500}"#, 500)])

    let found = await CubShots.shots(tmdbID: 95396, isSeries: true, send: service.send)
    let shots = try XCTUnwrap(found)
    XCTAssertEqual(shots.map(\.id), [3361, 833])
    XCTAssertEqual(shots[0].seconds, 80)
    XCTAssertEqual(shots[0].season, 1)
    XCTAssertEqual(shots[0].episode, 4)
    XCTAssertEqual(shots[0].videoURL.absoluteString, "https://v.test/o/3361/o.mp4")
    XCTAssertNil(shots[1].season)
    XCTAssertNil(shots[1].stillURL)

    let none = await CubShots.shots(tmdbID: 550, isSeries: false, send: service.send)
    XCTAssertEqual(none, [])
    let silent = await CubShots.shots(tmdbID: 550, isSeries: false, send: service.send)
    XCTAssertNil(silent, "no answer is not «none»")
    XCTAssertEqual(service.calls.map(\.path), ["shots/card/95396/tv", "shots/card/550/movie", "shots/card/550/movie"])
  }

  func testShortPlayedUnaskedIsAnEarlyOne() throws {
    func shot(_ id: Int, season: Int = 0, episode: Int = 0, start: Int) throws -> CubShot {
      try JSONDecoder().decode(CubShot.self, from: Data(#"{"id":\#(id),"status":"ready","file":"https://v.test/\#(id).mp4","season":\#(season),"episode":\#(episode),"start_point":\#(start),"end_point":\#(start + 60)}"#.utf8))
    }
    XCTAssertNil(CubShots.opening(of: []))
    XCTAssertNil(CubShots.opening(of: [try shot(1, start: 7641)]), "a film's ending")
    XCTAssertEqual(CubShots.opening(of: [try shot(1, start: 7641), try shot(2, start: 900), try shot(3, start: 300)])?.id, 3)
    XCTAssertNil(CubShots.opening(of: [try shot(1, season: 2, episode: 1, start: 10), try shot(2, season: 1, episode: 10, start: 10)]))
    XCTAssertEqual(CubShots.opening(of: [try shot(1, season: 1, episode: 3, start: 5), try shot(2, season: 1, episode: 1, start: 900)])?.id, 2)
  }
}
