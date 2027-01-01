import XCTest
@testable import PiraticMetadata

/// The worker's `/v1/ratings/all` (`workers/tmdb-proxy/src/ratingsbundle.js`): one call for every
/// worker-side score of a title (Sasha 2026-12-20, «ддосим» our own worker; scores flew in one by one).
final class RatingsBundleTests: XCTestCase {
  private let base = URL(string: "https://w.test")!
  private let matrix = MediaIdentity(kinopubId: 77, imdb: "tt0133093", kinopoisk: 301, title: "Матрица",
                                     originalTitle: "The Matrix", year: 1999, isSeries: false, runtimeMinutes: 136,
                                     linkedTMDB: "movie/603")
  private let gift = MediaIdentity(kinopubId: 0, imdb: "tt1234567", kinopoisk: nil, title: "Дар",
                                   originalTitle: "Gift", year: 2026, isSeries: true)

  /// As the worker answers it: each route's own status and body, the late and the failed keys.
  private let workerAnswer = #"""
  {"scores":{"ivi":{"value":8.22,"votes":42722,"url":"https://www.ivi.ru/watch/matrix"}},
   "sources":{
     "kinopoisk":{"status":200,"body":{"kinopoisk_id":301,"kinopoisk":null,"kinopoisk_votes":69,"imdb":{"value":8.7,"votes":2000000}}},
     "imdb":{"status":200,"body":{"imdb_id":"tt0133093","imdb":{"value":8.7,"votes":2100000},"distribution":[1,1,1,1,1,1,1,1,1,10]}},
     "ivi":{"status":200,"body":{"id":9187,"url":"https://www.ivi.ru/watch/matrix","score":8.22,"votes":42722}},
     "okko":{"status":200,"body":{"alias":null}},
     "douban":{"status":404,"body":{"error":"not_found"}},
     "wink":{"status":200,"body":{"id":null,"pending":true}},
     "critics":{"status":200,"body":{"rotten_tomatoes":{"url":"https://www.rottentomatoes.com/m/matrix","critics":{"score":83,"votes":160}},"letterboxd":{"url":"https://letterboxd.com/film/the-matrix/","value":4.2,"votes":1500000}}}
   },
   "missing":["wink","kion"],"failed":["must"],"fetched_at":"2026-12-20T10:00:00.000Z"}
  """#

  func testAfterTheIDsChangeTheEdgeIsAskedByAnotherAddress() throws {
    let url = try XCTUnwrap(RatingsBundleClient.url(base: base, identity: matrix, keys: ["ivi"]))
    let changed = Date(timeIntervalSince1970: 1_000)
    RatingsBundleClient.noteIDsChanged(at: changed)
    defer { RatingsBundleClient.noteIDsChanged(at: .distantPast) }
    XCTAssertEqual(RatingsBundleClient.pastEdge(url, now: changed + 10).query, (url.query ?? "") + "&after=1000")
    XCTAssertEqual(RatingsBundleClient.pastEdge(url, now: changed + RatingsBundleClient.edgeTTL), url)
  }

  func testDecodesEachRoutesAnswerAndTheLateOnes() throws {
    let bundle = try XCTUnwrap(RatingsBundle.decode(Data(workerAnswer.utf8), url: "u"))
    XCTAssertEqual(bundle.missing, ["wink", "kion"])
    XCTAssertEqual(bundle.failed, ["must"])
    XCTAssertFalse(bundle.isSettled)
    if case .body(let data) = bundle.outcome("ivi") {
      let dto = try JSONDecoder().decode(IviTitleDTO.self, from: data)
      XCTAssertEqual(dto.score, 8.22)
      XCTAssertEqual(dto.votes, 42722)
    } else {
      XCTFail("ivi has a body")
    }
    XCTAssertEqual(bundle.outcome("douban"), .notFound)
    XCTAssertEqual(bundle.outcome("kion"), .pending)
    XCTAssertEqual(bundle.outcome("must"), .noAnswer)
    XCTAssertNil(bundle.outcome("soap4me"), "not asked: the title has nothing soap4.me goes by")
    XCTAssertNil(RatingsBundle.decode(Data(#"{"error":"bad_request"}"#.utf8)), "an older worker's answer is no bundle")
  }

  func testACopyWithoutAKinopoiskOrIMDbScoreIsToldApart() {
    func lacks(_ key: String, _ status: Int, _ body: String) -> Bool {
      RatingsBundle(answers: [key: .init(status: status, body: Data(body.utf8))]).lacksOwnScore
    }
    XCTAssertTrue(lacks("kinopoisk", 404, #"{"error":"not_found"}"#))
    XCTAssertTrue(lacks("kinopoisk", 200, #"{"kinopoisk":null,"imdb":{"value":8.7,"votes":20}}"#))
    XCTAssertTrue(lacks("imdb", 404, "null"))
    XCTAssertFalse(lacks("kinopoisk", 200, #"{"kinopoisk":{"value":7.2,"votes":821},"imdb":null}"#))
    XCTAssertFalse(lacks("ivi", 404, "null"), "no card of its own to say «Оценок нет»")
  }

  /// «Ну, Новый год, погоди!»: only a Kinopoisk id, and still asked by it.
  func testAKinopoiskIDAloneAsksTheBundle() {
    let film = MediaIdentity(kinopubId: 130531, imdb: nil, kinopoisk: 15766584, title: "Ну, Новый год, погоди!",
                             originalTitle: "", year: 2026, isSeries: false)
    XCTAssertFalse(film.canFindTMDB)
    XCTAssertTrue(matrix.canFindTMDB)
    let query = RatingsBundleClient.url(base: base, identity: film, keys: ["kinopoisk"])?.query ?? ""
    XCTAssertTrue(query.contains("kp=15766584"), query)
  }

  func testTheDeviceCopyKeepsEveryAnswer() throws {
    let bundle = try XCTUnwrap(RatingsBundle.decode(Data(workerAnswer.utf8)))
    let again = try XCTUnwrap(RatingsBundle.decode(bundle.encoded()))
    XCTAssertEqual(again.missing, bundle.missing)
    XCTAssertEqual(again.failed, bundle.failed)
    XCTAssertEqual(Set(again.answers.keys), Set(bundle.answers.keys))
    if case .body(let data) = again.outcome("imdb") {
      let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: data)
      XCTAssertEqual(dto.imdb?.votes, 2_100_000)
      XCTAssertEqual(dto.distribution?.last, 10)
    } else {
      XCTFail("imdb has a body")
    }
  }

  func testAFollowUpIsLaidOverTheFirstAnswer() throws {
    let first = try XCTUnwrap(RatingsBundle.decode(Data(workerAnswer.utf8)))
    let later = RatingsBundle(answers: ["wink": .init(status: 200, body: Data(#"{"id":5,"score":{"value":7.9}}"#.utf8))],
                              missing: ["kion"], url: "later")
    let merged = first.merging(later)
    XCTAssertEqual(merged.missing, ["kion"], "wink came; kion is still being read")
    XCTAssertEqual(merged.failed, ["must"])
    XCTAssertEqual(merged.answers["ivi"], first.answers["ivi"])
    if case .body(let data) = merged.outcome("wink") {
      XCTAssertEqual(try JSONDecoder().decode(WinkTitleDTO.self, from: data).id, 5)
    } else {
      XCTFail("wink has a body")
    }
  }

  /// Sasha, 2026-12-31: a source silent this time does not take its last known score away.
  func testASilentSourceKeepsTheScoreTheDeviceHad() {
    func body(_ text: String) -> RatingsBundle.Answer { .init(status: 200, body: Data(text.utf8)) }
    let before = RatingsBundle(answers: ["wink": body("old"), "kion": body("old"), "ivi": body("old"), "okko": body("old")],
                               missing: [], url: "before")
    var now = RatingsBundle(answers: ["ivi": body("new"), "must": body("new")], missing: ["kion"], url: "now")
    now.failed = ["wink"]
    let kept = now.keepingScores(of: before)
    XCTAssertEqual(kept.answers["wink"], body("old"))
    XCTAssertEqual(kept.answers["kion"], body("old"))
    XCTAssertEqual(kept.answers["ivi"], body("new"))
    XCTAssertNil(kept.answers["okko"], "not asked now: the title has no such id any more")
    XCTAssertEqual(kept.missing, ["kion"], "still asked again")
    XCTAssertEqual(kept.failed, ["wink"])
  }

  func testTheAddressCarriesTheTitleOnceAndTheKeysAsked() throws {
    let url = try XCTUnwrap(RatingsBundleClient.url(base: base, identity: matrix, keys: ["ivi", "imdb", "kinopoisk"]))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    XCTAssertEqual(url.path, "/v1/ratings/all")
    XCTAssertEqual(query["kinopub"], "77")
    XCTAssertEqual(query["imdb"], "tt0133093")
    XCTAssertEqual(query["kp"], "301")
    XCTAssertEqual(query["tmdb"], "movie/603")
    XCTAssertEqual(query["ru"], "Матрица")
    XCTAssertEqual(query["title"], "The Matrix")
    XCTAssertEqual(query["year"], "1999")
    XCTAssertEqual(query["runtime"], "136")
    XCTAssertEqual(query["series"], "0")
    XCTAssertNil(query["anime"])
    XCTAssertEqual(query["sources"], "imdb,ivi,kinopoisk")
    // The ids stand in the device key, so «clear this title» finds it.
    XCTAssertTrue(RatingsBundleClient.cacheKey(identity: matrix, url: url).hasPrefix("ratingsBundle/tt0133093/301/"))

    // A title with no id but Кинопаб's: its answers are found by that number, and only by it.
    let ring = MediaIdentity(kinopubId: 17975, imdb: nil, kinopoisk: nil, title: "Музыкальный Ринг",
                             originalTitle: "", year: 1989, isSeries: true)
    let key = RatingsBundleClient.cacheKey(identity: ring, url: url)
    XCTAssertEqual(MetadataCache.matcher(imdb: nil, kinopoisk: nil, tmdbIDs: [], kinopub: 17975)?(key), true)
    XCTAssertEqual(MetadataCache.matcher(imdb: nil, kinopoisk: nil, tmdbIDs: [], kinopub: 1797)?(key), false)
    XCTAssertEqual(MetadataCache.matcher(imdb: nil, kinopoisk: nil, tmdbIDs: [], kinopub: 301)?("ratingsBundle/tt0133093/301/x"), false)
  }

  // MARK: - Each source maps its route's body as its own call did

  func testKinopoiskVotesOnlyAndIMDbsOwnCopy() async throws {
    let bundle = try XCTUnwrap(RatingsBundle.decode(Data(workerAnswer.utf8)))
    let source = KinopoiskLiveRatingsSource(configuration: MetadataConfiguration(proxyBaseURL: base))
    let part = await source.bundlePart(bundle, identity: matrix)
    // «Недостаточно оценок»: the votes without a score, as from its own route.
    XCTAssertNil(part.relayedKinopoiskRating)
    XCTAssertEqual(part.relayedKinopoiskVotes, 69)
    XCTAssertEqual(part.kinopoiskID, 301)
    // IMDb's own reading over Kinopoisk's copy: more votes.
    XCTAssertEqual(part.relayedIMDbVotes, 2_100_000)
    XCTAssertEqual(part.imdbDistribution.last, 10)
    XCTAssertTrue(part.attribution.contains(.kinopoiskLive))
    XCTAssertEqual(part.debugLog.count, 2)
    XCTAssertTrue(part.debugLog.allSatisfy(\.succeeded))
  }

  func testIviOkkoDoubanAndCritics() async throws {
    let bundle = try XCTUnwrap(RatingsBundle.decode(Data(workerAnswer.utf8), url: "u"))
    let config = MetadataConfiguration(proxyBaseURL: base)
    let ivi = await IviSource(configuration: config, access: Enabled()).bundlePart(bundle, identity: matrix)
    let score = try XCTUnwrap(ivi.externalRatings.first)
    XCTAssertEqual(score.kind, .ivi)
    XCTAssertEqual(score.value, 8.22)
    XCTAssertEqual(score.votes, 42722)
    // A route's own miss (`{ "alias": null }`, a 404) adds nothing.
    let okko = await OkkoSource(configuration: config, access: Enabled()).bundlePart(bundle, identity: matrix)
    XCTAssertTrue(okko.externalRatings.isEmpty)
    XCTAssertEqual(okko.debugLog.first?.succeeded, false)
    let douban = await DoubanSource(configuration: config, access: Enabled()).bundlePart(bundle, identity: matrix)
    XCTAssertTrue(douban.externalRatings.isEmpty)
    XCTAssertEqual(douban.debugLog.first?.responseBody, "Douban does not know this title.")
    let critics = await CriticsLiveRatingsSource(configuration: config).bundlePart(bundle, identity: matrix)
    XCTAssertEqual(critics.externalRatings.first { $0.kind == .rottenTomatoes }?.value, 83)
    XCTAssertEqual(critics.externalRatings.first { $0.kind == .letterboxd }?.value, 4.2)
  }

  func testAStillReadingSourceSaysSo() async throws {
    let bundle = try XCTUnwrap(RatingsBundle.decode(Data(workerAnswer.utf8)))
    let config = MetadataConfiguration(proxyBaseURL: base)
    let wink = await WinkSource(configuration: config, access: Enabled()).bundlePart(bundle, identity: matrix)
    XCTAssertTrue(wink.externalRatings.isEmpty)
    XCTAssertEqual(wink.debugLog.first?.responseBody, "Still being read by the worker — asked again in a moment.")
    // Without a Kinopoisk id or a Russian name with a year, KION is not asked at all.
    let noIDs = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Gift", originalTitle: "Gift",
                              year: 2026, isSeries: true)
    let kion = await KionSource(configuration: config, access: Enabled()).bundlePart(bundle, identity: noIDs)
    XCTAssertTrue(kion.attribution.isEmpty)
    XCTAssertTrue(kion.debugLog.isEmpty)
  }

  /// The worker knew it by the MAL id our title holds; the page does not call it anime
  /// («Задача трёх тел: Параллельные миры», a Chinese animation; Sasha, 2026-12-25).
  func testAnAnimeAnswerIsTakenThoughThePageIsNotAnime() async throws {
    let answer = #"""
    {"sources":{"anime":{"status":200,"body":{"id":65529,"anilist":{"id":220211},
     "shikimori":{"id":65529,"url":"https://shikimori.io/animes/65529","score":4,"votes":4,
      "screenshots":[{"url":"https://shikimori.io/o/a.webp","preview":"https://shikimori.io/p/a.webp"}]}}}},
     "missing":[],"failed":[]}
    """#
    let source = MyAnimeListSource(access: AnimeEnabled(), worker: MetadataConfiguration(proxyBaseURL: base))
    let bundle = try XCTUnwrap(RatingsBundle.decode(Data(answer.utf8)))
    XCTAssertFalse(gift.isAnime)
    let part = await source.bundlePart(bundle, identity: gift)
    XCTAssertEqual(part.malID, 65529)
    XCTAssertEqual(part.externalRatings.first { $0.kind == .shikimori }?.votes, 4)
    XCTAssertEqual(part.stills.count, 1)
    // Not asked by the worker: still skipped.
    let skipped = await source.bundlePart(RatingsBundle(), identity: gift)
    XCTAssertNil(skipped.malID)
  }

  // MARK: - MetadataService

  /// One worker call for every member, their parts drawn together, the rest asked as before.
  func testOneCallForEveryMemberDrawnOnce() async {
    let fetcher = StubFetcher { keys, _, _ in
      RatingsBundle(answers: answered(keys))
    }
    let service = MetadataService(sources: [
      StubMember(id: .kinopoiskLive, bundleKeys: ["kinopoisk", "imdb"]) { _, _ in
        var meta = TitleMetadata()
        meta.relayedIMDbRating = 7.6
        meta.relayedIMDbVotes = 120
        return meta
      },
      StubMember(id: .ivi, bundleKeys: ["ivi"]) { _, _ in
        var meta = TitleMetadata()
        meta.externalRatings = [ExternalRating(kind: .ivi, value: 8.2)]
        return meta
      },
      Plain(id: .douban, delay: 0.3),
    ], ratingsBundle: fetcher)
    let drawn = Draws()
    let result = await service.metadata(for: matrix, only: nil, excluding: [], base: nil,
                                        earlyAfter: nil, earlyNeeds: [], onEarly: nil,
                                        onProgress: { meta in await drawn.note(meta) })
    XCTAssertEqual(result.relayedIMDbRating, 7.6)
    XCTAssertEqual(result.externalRatings.first { $0.kind == .ivi }?.value, 8.2)
    XCTAssertNotNil(result.parts[.ivi], "each member keeps its own part")
    XCTAssertNotNil(result.parts[.kinopoiskLive])
    let calls = await fetcher.calls
    XCTAssertEqual(calls.count, 1)
    XCTAssertEqual(calls.first?.keys, ["kinopoisk", "imdb", "ivi"])
    XCTAssertEqual(calls.first?.cached, true)
    // The first draw has both scores at once.
    let first = await drawn.all.first
    XCTAssertEqual(first?.relayedIMDbRating, 7.6)
    XCTAssertEqual(first?.externalRatings.first { $0.kind == .ivi }?.value, 8.2)
  }

  /// A source the worker was still reading: drawn without it, asked once more for it alone.
  func testTheMissingOnesAreAskedOnceMore() async {
    let fetcher = StubFetcher { keys, _, call in
      if call == 1 {
        return RatingsBundle(answers: ["ivi": .init(status: 200, body: Data("{}".utf8))], missing: ["wink"])
      }
      return RatingsBundle(answers: answered(keys))
    }
    let service = MetadataService(sources: [
      StubMember(id: .ivi, bundleKeys: ["ivi"]) { _, _ in
        var meta = TitleMetadata()
        meta.externalRatings = [ExternalRating(kind: .ivi, value: 8.2)]
        return meta
      },
      StubMember(id: .wink, bundleKeys: ["wink"]) { bundle, _ in
        var meta = TitleMetadata()
        if case .body = bundle.outcome("wink") { meta.externalRatings = [ExternalRating(kind: .wink, value: 7.9)] }
        return meta
      },
    ], ratingsBundle: fetcher)
    let result = await service.metadata(for: matrix)
    XCTAssertEqual(result.externalRatings.first { $0.kind == .wink }?.value, 7.9)
    XCTAssertEqual(result.externalRatings.first { $0.kind == .ivi }?.value, 8.2)
    let calls = await fetcher.calls
    XCTAssertEqual(calls.count, 2)
    XCTAssertEqual(calls.last?.keys, ["wink"])
    XCTAssertEqual(calls.last?.cached, false)
    XCTAssertEqual(calls.last?.previousMissing, ["wink"])
  }

  /// TMDB and the ratings in: the page is drawn a moment later, not at the early step's own
  /// clock with a slow straggler (Plex on Sasha's Mac, 2026-12-25).
  func testTheEarlyStepDoesNotWaitForItsClockOnceTheRatingsAreIn() async {
    let service = MetadataService(sources: [
      Plain(id: .tmdb, delay: 0.05),
      StubMember(id: .ivi, bundleKeys: ["ivi"]) { _, _ in
        var meta = TitleMetadata()
        meta.externalRatings = [ExternalRating(kind: .ivi, value: 8.2)]
        return meta
      },
      Plain(id: .plex, delay: 2.5),
    ], ratingsBundle: StubFetcher { keys, _, _ in RatingsBundle(answers: answered(keys)) })
    let early = Draws()
    let started = Date()
    let drawnAt = Moment()
    _ = await service.metadata(for: matrix, only: nil, excluding: [], base: nil,
                               earlyAfter: 2, earlyNeeds: [.tmdb],
                               onEarly: { meta in
                                 await early.note(meta)
                                 await drawnAt.note(Date())
                               })
    let all = await early.all
    XCTAssertEqual(all.count, 1)
    XCTAssertEqual(all.first?.externalRatings.first { $0.kind == .ivi }?.value, 8.2)
    let at = await drawnAt.date
    XCTAssertLessThan(at.map { $0.timeIntervalSince(started) } ?? 99, 1.5)
  }

  /// An older worker without the route: each member asks on its own, as before.
  func testNoBundleFallsBackToEachSource() async {
    let fetcher = StubFetcher { _, _, _ in nil }
    let service = MetadataService(sources: [
      StubMember(id: .ivi, bundleKeys: ["ivi"], own: 6.5) { _, _ in TitleMetadata() },
    ], ratingsBundle: fetcher)
    let result = await service.metadata(for: matrix)
    XCTAssertEqual(result.externalRatings.first { $0.kind == .ivi }?.value, 6.5)
  }

  /// A slow network: the bundle misses its deadline. The page draws the other sources, and
  /// the scores join it when they come (Frieren, 2026-12-25: they never did).
  func testABundlePastItsDeadlineIsWaitedForOnceMore() async {
    let fetcher = StubFetcher(delays: [5]) { keys, _, _ in RatingsBundle(answers: answered(keys)) }
    let service = lateRatingsService(fetcher)
    let draws = Draws()
    let result = await service.metadata(for: matrix, only: nil, excluding: [], base: nil,
                                        earlyAfter: nil, earlyNeeds: [], onEarly: nil,
                                        onProgress: { await draws.note($0) })
    XCTAssertEqual(result.externalRatings.first { $0.kind == .ivi }?.value, 8.2)
    let first = await draws.all.first
    XCTAssertEqual(first?.kinopoiskID, 301)
    XCTAssertEqual(first?.externalRatings.isEmpty, true)
    let calls = await fetcher.calls
    XCTAssertEqual(calls.map(\.cached), [true, true])
  }

  /// No answer the second time either: the page goes on without the scores.
  func testABundleIsNotWaitedForForever() async {
    let fetcher = StubFetcher(delays: [5, 5, 5]) { keys, _, _ in RatingsBundle(answers: answered(keys)) }
    let result = await lateRatingsService(fetcher).metadata(for: matrix)
    XCTAssertTrue(result.externalRatings.isEmpty)
    XCTAssertEqual(result.kinopoiskID, 301)
    let calls = await fetcher.calls
    XCTAssertEqual(calls.count, 2)
  }

  /// Whose score is still to come, as the page draws; nothing once the site has answered.
  func testAnUnansweredScoreIsNotAMissingOne() async {
    func service(_ fetcher: StubFetcher) -> MetadataService {
      MetadataService(sources: [
        Plain(id: .wikidata, kinopoiskID: 301),
        StubMember(id: .kinopoiskLive, bundleKeys: ["kinopoisk", "imdb"]) { _, _ in TitleMetadata() },
      ], ratingsBundle: fetcher, ratingsDeadline: 0.3)
    }
    let draws = Draws()
    let late = await service(StubFetcher(delays: [5]) { keys, _, _ in RatingsBundle(answers: answered(keys)) })
      .metadata(for: matrix, only: nil, excluding: [], base: nil, earlyAfter: nil, earlyNeeds: [], onEarly: nil,
                onProgress: { await draws.note($0) })
    let first = await draws.all.first
    XCTAssertEqual(first?.scoreStates, [.kinopoisk: .awaited, .imdb: .awaited])
    XCTAssertEqual(late.scoreStates, [:])

    let never = await service(StubFetcher(delays: [5, 5]) { keys, _, _ in RatingsBundle(answers: answered(keys)) })
      .metadata(for: matrix)
    XCTAssertEqual(never.scoreStates, [.kinopoisk: .unanswered, .imdb: .unanswered])
  }

  /// Kinopoisk's route failed on the worker, IMDb's said the title has no score.
  func testAFailedRouteIsNotAMissingScore() async {
    let bundle = RatingsBundle(answers: ["imdb": .init(status: 404, body: Data("null".utf8))], failed: ["kinopoisk"])
    let source = KinopoiskLiveRatingsSource(configuration: MetadataConfiguration(proxyBaseURL: base))
    let part = await source.bundlePart(bundle, identity: matrix)
    XCTAssertEqual(part.scoreStates, [.kinopoisk: .unanswered])
  }

  private func lateRatingsService(_ fetcher: StubFetcher) -> MetadataService {
    MetadataService(sources: [
      Plain(id: .wikidata, kinopoiskID: 301),
      StubMember(id: .ivi, bundleKeys: ["ivi"]) { _, _ in
        var meta = TitleMetadata()
        meta.externalRatings = [ExternalRating(kind: .ivi, value: 8.2)]
        return meta
      },
    ], ratingsBundle: fetcher, ratingsDeadline: 0.3)
  }

  /// «Дар»: no Kinopoisk score by the IMDb id; another source named the id: the bundle is
  /// asked again with it, for Kinopoisk alone.
  func testKinopoiskAskedAgainThroughTheBundleByTheFoundID() async {
    let fetcher = StubFetcher { keys, _, _ in
      RatingsBundle(answers: answered(keys))
    }
    let service = MetadataService(sources: [
      StubMember(id: .kinopoiskLive, bundleKeys: ["kinopoisk", "imdb"]) { _, identity in
        var meta = TitleMetadata()
        if identity.kinopoisk == 13_624_611 { meta.relayedKinopoiskVotes = 69 }
        return meta
      },
      Plain(id: .wikidata, delay: 0.1, kinopoiskID: 13_624_611),
    ], ratingsBundle: fetcher)
    let result = await service.metadata(for: gift)
    XCTAssertEqual(result.relayedKinopoiskVotes, 69)
    let calls = await fetcher.calls
    XCTAssertEqual(calls.map(\.kinopoisk), [nil, 13_624_611])
    XCTAssertEqual(calls.last?.keys, ["kinopoisk", "imdb"])
  }
}

/// Every key answered 200 with an empty body.
private func answered(_ keys: Set<String>) -> [String: RatingsBundle.Answer] {
  var answers: [String: RatingsBundle.Answer] = [:]
  for key in keys { answers[key] = RatingsBundle.Answer(status: 200, body: Data("{}".utf8)) }
  return answers
}

private struct Enabled: IviAccessProviding, OkkoAccessProviding, DoubanAccessProviding, WinkAccessProviding,
                        KionAccessProviding {
  var isIviEnabled: Bool { true }
  var isOkkoEnabled: Bool { true }
  var isDoubanEnabled: Bool { true }
  var isWinkEnabled: Bool { true }
  var isKionEnabled: Bool { true }
}

private actor Moment {
  private(set) var date: Date?
  func note(_ date: Date) { self.date = date }
}

private actor Draws {
  private(set) var all: [TitleMetadata] = []
  func note(_ meta: TitleMetadata) { all.append(meta) }
}

private actor StubFetcher: RatingsBundleFetching {
  struct Call: Sendable {
    let keys: Set<String>
    let cached: Bool
    let previousMissing: Set<String>?
    let kinopoisk: Int?
  }
  private(set) var calls: [Call] = []
  private let respond: @Sendable (Set<String>, MediaIdentity, Int) -> RatingsBundle?

  /// Seconds each call takes, in turn; the calls past the list answer at once.
  private let delays: [Double]

  init(delays: [Double] = [],
       respond: @escaping @Sendable (Set<String>, MediaIdentity, Int) -> RatingsBundle?) {
    self.delays = delays
    self.respond = respond
  }

  func bundle(for identity: MediaIdentity, keys: Set<String>, cached: Bool,
              previous: RatingsBundle?) async -> RatingsBundle? {
    calls.append(Call(keys: keys, cached: cached, previousMissing: previous?.missing, kinopoisk: identity.kinopoisk))
    let call = calls.count
    if call <= delays.count { try? await Task.sleep(for: .seconds(delays[call - 1])) }
    return respond(keys, identity, call)
  }
}

/// A bundle member; asked on its own (no bundle) it answers `own` as its score.
private struct StubMember: RatingsBundleMember {
  let id: MetadataSourceID
  let bundleKeys: [String]
  var own: Double?
  let map: @Sendable (RatingsBundle, MediaIdentity) -> TitleMetadata
  var isConfigured: Bool { true }

  init(id: MetadataSourceID, bundleKeys: [String], own: Double? = nil,
       map: @escaping @Sendable (RatingsBundle, MediaIdentity) -> TitleMetadata) {
    self.id = id
    self.bundleKeys = bundleKeys
    self.own = own
    self.map = map
  }

  func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    var meta = TitleMetadata()
    if let own { meta.externalRatings = [ExternalRating(kind: .ivi, value: own)] }
    return meta
  }

  func bundlePart(_ bundle: RatingsBundle, identity: MediaIdentity) async -> TitleMetadata {
    map(bundle, identity)
  }
}

/// A source outside the bundle.
private struct Plain: MetadataSource {
  let id: MetadataSourceID
  var delay: Double = 0
  var kinopoiskID: Int?
  var isConfigured: Bool { true }

  func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
    var meta = TitleMetadata()
    meta.kinopoiskID = kinopoiskID
    return meta
  }
}

private struct AnimeEnabled: MyAnimeListAccessProviding {
  var isMyAnimeListEnabled: Bool { true }
  func malClientID() -> String? { nil }
}
