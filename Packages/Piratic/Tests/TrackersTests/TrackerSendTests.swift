import CoreModels
import Foundation
import PiraticMetadata
import Synchronization
import XCTest
@testable import Trackers

/// A job from start to finish, with a stand-in for the service.
final class TrackerSendTests: XCTestCase {
  /// Answers in turn and keeps what was asked.
  private final class Service: Sendable {
    struct Call: Sendable { let method: String, url: String, body: String, authorization: String? }
    private let state: Mutex<(calls: [Call], answers: [(String, Int)])>

    init(_ answers: [(String, Int)] = [("{}", 200)]) { state = Mutex(([], answers)) }

    var calls: [Call] { state.withLock { $0.calls } }

    func connection(_ access: TrackerAccess = .token("t")) -> TrackerConnection {
      TrackerConnection(access: { access }, send: { request in
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }
          .flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
        let call = Call(method: request.httpMethod ?? "GET", url: request.url!.absoluteString,
                        body: String(decoding: body ?? Data(), as: UTF8.self),
                        authorization: request.value(forHTTPHeaderField: "Authorization"))
        let answer: (String, Int)? = self.state.withLock { state in
          state.calls.append(call)
          return state.answers.isEmpty ? nil : state.answers.removeFirst()
        }
        guard let answer else { throw URLError(.notConnectedToInternet) }
        return (Data(answer.0.utf8), answer.1)
      })
    }
  }

  private let day = Date(timeIntervalSince1970: 0)
  private let film = ["imdb": "tt0133093"]

  private func job(_ service: ProviderID, season: Int? = nil, episode: Int? = nil, score: Int? = nil) -> TrackerJob {
    var job = TrackerJob(service: service, kinopubID: 1, season: season, episode: episode, watchedAt: day)
    job.score = score
    return job
  }

  // MARK: Trakt

  func testTraktLogsAFilmWithTheViewersToken() async {
    let service = Service([("{}", 201)])
    let outcome = await TraktTracker(clientID: "id", connection: service.connection()).send(job(.trakt), ids: film)
    XCTAssertEqual(outcome, .done)
    XCTAssertEqual(service.calls.map(\.url), ["https://api.trakt.tv/sync/history"])
    XCTAssertEqual(service.calls.first?.authorization, "Bearer t")
    XCTAssertEqual(service.calls.first?.body,
                   #"{"movies":[{"ids":{"imdb":"tt0133093"},"watched_at":"1970-01-01T00:00:00Z"}]}"#)
  }

  func testARatingTakenBackGoesToRemove() async {
    let service = Service()
    _ = await TraktTracker(clientID: "id", connection: service.connection()).send(job(.trakt, score: 0), ids: film)
    XCTAssertEqual(service.calls.map(\.url), ["https://api.trakt.tv/sync/ratings/remove"])
  }

  func testWithoutATokenNothingIsSent() async {
    let service = Service()
    let renewing = await TraktTracker(clientID: "id", connection: service.connection(.renewing)).send(job(.trakt), ids: film)
    let out = await TraktTracker(clientID: "id", connection: service.connection(.signedOut)).send(job(.trakt), ids: film)
    XCTAssertEqual(renewing, .retry, "the renewal did not get through")
    XCTAssertEqual(out, .drop)
    XCTAssertTrue(service.calls.isEmpty)
  }

  func testNoNetworkIsAnotherTry() async {
    let outcome = await TraktTracker(clientID: "id", connection: Service([]).connection()).send(job(.trakt), ids: film)
    XCTAssertEqual(outcome, .retry)
  }

  /// An end with no id they know waits for our catalogue; a job from the queue is given up.
  func testAnUnknownFilmIsKeptOnlyByTheLiveReport() async {
    let tracker = TraktTracker(clientID: "id", connection: Service().connection())
    let item = ScrobbleItem(kinopubID: 1, season: nil, episode: nil)
    let live = await tracker.scrobble(.stop, item: item, progress: 100, ids: ["kinopub": "1"])
    let queued = await tracker.send(job(.trakt), ids: ["kinopub": "1"])
    XCTAssertEqual(live, .retry)
    XCTAssertEqual(queued, .drop)
  }

  // MARK: The others with a history

  func testWetrakrIsToldTheDayIsForgotten() async {
    let service = Service()
    var mark = job(.wetrakr)
    mark.plays = []
    _ = await WetrakrTracker(clientID: "id", connection: service.connection()).send(mark, ids: film)
    XCTAssertEqual(service.calls.first?.url, "https://api.wetrakr.com/sync/tracking")
    XCTAssertEqual(service.calls.first?.body,
                   #"{"movies":[{"ids":{"imdb":"tt0133093"},"status":"watched","tracked_at_unknown":true}]}"#)
  }

  func testSimklNamesTheAppInTheAddress() async {
    let service = Service()
    _ = await SimklTracker(clientID: "id", connection: service.connection()).send(job(.simkl), ids: film)
    XCTAssertTrue(service.calls.first?.url.hasPrefix("https://api.simkl.com/sync/history?client_id=id&app-name=piratic") == true)
  }

  func testMyShowsGetsAStopAndNoRatings() async {
    let service = Service()
    let tracker = MyShowsTracker(connection: service.connection())
    let mark = await tracker.send(job(.myshows, season: 1, episode: 2), ids: film)
    let rating = await tracker.send(job(.myshows, score: 8), ids: film)
    XCTAssertEqual(mark, .done)
    XCTAssertEqual(rating, .drop)
    XCTAssertEqual(service.calls.map(\.url), ["https://myshows.me/scrobble/stop"])
  }

  func testMyShowsTakesOnlyWhatIsWatchedNow() {
    let tracker = MyShowsTracker(connection: Service().connection())
    let film = TrackerSubject(itemID: 1, isSeries: false)
    let season = TrackerSubject(itemID: 1, isSeries: true, season: 1)
    XCTAssertEqual(tracker.marks(job(.myshows), of: film, plays: [], at: .now).count, 1)
    XCTAssertTrue(tracker.marks(job(.myshows), of: film, plays: [], at: .unknown).isEmpty)
    XCTAssertTrue(tracker.marks(job(.myshows), of: season, plays: [.init(season: 1, episode: 1)], at: .now).isEmpty)
  }

  // MARK: Anime lists

  private func shikimori(_ service: Service) -> ShikimoriTracker {
    ShikimoriTracker(seasons: AnimeSeasonIDs(), userID: { 7 }, connection: service.connection())
  }

  func testShikimoriRaisesTheCountAndNeverLowersIt() async {
    let raised = Service([(#"[{"id":5,"episodes":2,"status":"planned"}]"#, 200), ("{}", 200)])
    let done = await shikimori(raised).send(job(.shikimori, season: 1, episode: 3), ids: ["mal": "10"])
    XCTAssertEqual(done, .done)
    XCTAssertEqual(raised.calls.map(\.method), ["GET", "PATCH"])
    XCTAssertEqual(raised.calls.last?.body, #"{"user_rate":{"episodes":3,"status":"watching"}}"#)

    let further = Service([(#"[{"id":5,"episodes":9,"status":"watching"}]"#, 200)])
    let same = await shikimori(further).send(job(.shikimori, season: 1, episode: 3), ids: ["mal": "10"])
    XCTAssertEqual(same, .done)
    XCTAssertEqual(further.calls.count, 1)
  }

  func testShikimoriMakesAnEntryForARatedFilm() async {
    let service = Service([("[]", 200), ("{}", 201)])
    _ = await shikimori(service).send(job(.shikimori, score: 8), ids: ["mal": "10"])
    XCTAssertEqual(service.calls.last?.method, "POST")
    XCTAssertEqual(service.calls.last?.body,
                   #"{"user_rate":{"score":8,"status":"completed","target_id":10,"target_type":"Anime","user_id":7}}"#)
  }

  func testAnAnimeWithoutItsIDIsDropped() async {
    let service = Service()
    let outcome = await shikimori(service).send(job(.shikimori, season: 1, episode: 1), ids: film)
    XCTAssertEqual(outcome, .drop)
    XCTAssertTrue(service.calls.isEmpty)
  }

  func testAniListCompletesAtTheLastEpisode() async {
    let service = Service([(#"{"data":{"Media":{"id":3,"episodes":12,"mediaListEntry":{"progress":11,"status":"CURRENT"}}}}"#, 200), ("{}", 200)])
    let tracker = AniListTracker(seasons: AnimeSeasonIDs(), connection: service.connection())
    let outcome = await tracker.send(job(.anilist, season: 1, episode: 12), ids: ["mal": "10"])
    XCTAssertEqual(outcome, .done)
    XCTAssertTrue(service.calls.last?.body.contains(#""progress":12,"status":"COMPLETED""#) == true)
  }

  func testASeasonsMarkIsItsLastEpisodeSeasonBySeason() {
    let series = TrackerSubject(itemID: 1, isSeries: true)
    let plays = [EpisodeNumber(season: 2, episode: 1), .init(season: 1, episode: 1), .init(season: 1, episode: 4)]
    let jobs = shikimori(Service()).marks(job(.shikimori), of: series, plays: plays, at: .unknown)
    XCTAssertEqual(jobs.map(\.season), [1, 2])
    XCTAssertEqual(jobs.map(\.episode), [4, 1])
    XCTAssertEqual(Set(jobs.map(\.id)).count, 2)
  }
}
