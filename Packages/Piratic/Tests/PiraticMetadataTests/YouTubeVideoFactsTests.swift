//
//  YouTubeVideoFactsTests.swift
//
//  The worker's `/v1/youtube/videos` answer (piratic-watch `src/youtube.js`), asking ids
//  together, and what the videos rail takes from it.
//

import XCTest
@testable import PiraticMetadata

final class YouTubeVideoFactsTests: XCTestCase {
  private actor Calls {
    var asked: [[String]] = []
    func add(_ ids: [String]) { asked.append(ids) }
  }

  private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
  }

  private let base = URL(string: "https://worker.example")!

  private func video(_ key: String, name: String? = "Trailer", published: Date? = nil) -> TrailerRef {
    TrailerRef(site: "YouTube", key: key, type: "Trailer", official: true, language: "en",
               name: name, publishedAt: published)
  }

  func testDecodesWorkerAnswer() throws {
    let json = #"{"configured":true,"videos":{"aaaaaaaaaaa":{"id":"aaaaaaaaaaa","name":"Official Trailer","channel":"Warner Bros.","published":"2020-08-22T00:10:01Z","seconds":151,"live":null,"still":{"url":"https://i.ytimg.com/vi/aaaaaaaaaaa/maxresdefault.jpg","width":1280,"height":720}},"-_gone_gone":null,"livelivelive":{"id":"livelivelive","seconds":null,"live":"live","still":null}}}"#
    let answer = try XCTUnwrap(YouTubeVideoFactsStore.answer(from: Data(json.utf8)))
    XCTAssertTrue(answer.configured)
    XCTAssertEqual(answer.verdicts["-_gone_gone"], .gone)
    guard case .video(let facts)? = answer.verdicts["aaaaaaaaaaa"] else { return XCTFail("no facts") }
    XCTAssertEqual(facts.seconds, 151)
    XCTAssertEqual(facts.name, "Official Trailer")
    XCTAssertEqual(facts.published, Date(timeIntervalSince1970: 1_598_055_001))
    XCTAssertEqual(facts.still?.absoluteString, "https://i.ytimg.com/vi/aaaaaaaaaaa/maxresdefault.jpg")
    XCTAssertEqual(answer.verdicts["livelivelive"], .video(YouTubeVideoFacts()))
  }

  func testReadsWhetherTheVideoPlaysOutsideYouTube() throws {
    let json = #"{"configured":true,"videos":{"open":{"seconds":60,"embeddable":true,"age_restricted":false},"closed":{"seconds":60,"embeddable":false,"age_restricted":false},"adult":{"seconds":60,"embeddable":true,"age_restricted":true},"unsaid":{"seconds":60,"embeddable":null}}}"#
    let answer = try XCTUnwrap(YouTubeVideoFactsStore.answer(from: Data(json.utf8)))
    func plays(_ id: String) -> Bool? {
      guard case .video(let facts)? = answer.verdicts[id] else { return nil }
      return facts.playsEmbedded
    }
    XCTAssertEqual(plays("open"), true)
    XCTAssertEqual(plays("closed"), false)
    XCTAssertEqual(plays("adult"), false)
    XCTAssertEqual(plays("unsaid"), true)
  }

  func testAVerticalVideoIsKnownByItsShape() throws {
    let json = #"{"configured":true,"videos":{"short":{"seconds":20,"vertical":true},"teaser":{"seconds":20,"vertical":false},"unsaid":{"seconds":20,"vertical":null},"old":{"seconds":20}}}"#
    let answer = try XCTUnwrap(YouTubeVideoFactsStore.answer(from: Data(json.utf8)))
    let videos = ["short", "teaser", "unsaid", "old"].map { video($0) }
    let filled = YouTubeThumbnailProbe.applying(answer.verdicts, to: videos)
    XCTAssertEqual(filled.map(\.isVertical), [true, false, false, false])
  }

  func testWorkerWithoutTheKeyAnswersNothing() throws {
    let answer = try XCTUnwrap(YouTubeVideoFactsStore.answer(from: Data(#"{"configured":false,"videos":{},"reason":"no_key"}"#.utf8)))
    XCTAssertFalse(answer.configured)
    XCTAssertTrue(answer.verdicts.isEmpty)
    XCTAssertNil(YouTubeVideoFactsStore.answer(from: Data("<html>".utf8)))
  }

  func testFillsOnlyWhatWasMissing() {
    let said = YouTubeVideoFacts(seconds: 151, published: Date(timeIntervalSince1970: 10),
                                 name: "YouTube's name", still: URL(string: "https://i.ytimg.com/vi/k/maxresdefault.jpg"))
    let dated = video("k", published: Date(timeIntervalSince1970: 99)).filled(from: said)
    XCTAssertEqual(dated.seconds, 151)
    XCTAssertEqual(dated.name, "Trailer")
    XCTAssertEqual(dated.publishedAt, Date(timeIntervalSince1970: 99))
    XCTAssertEqual(dated.thumbnailURL?.lastPathComponent, "maxresdefault.jpg")
    XCTAssertEqual(dated.plainYouTubeStillURL?.lastPathComponent, "hqdefault.jpg")
    XCTAssertEqual(dated.webURL, video("k").webURL)

    let bare = video("k", name: nil).filled(from: said)
    XCTAssertEqual(bare.name, "YouTube's name")
    XCTAssertEqual(bare.publishedAt, Date(timeIntervalSince1970: 10))

    let stream = TrailerRef(site: "ivi", key: "ivi-0", type: "Trailer", official: true, language: "ru")
    XCTAssertEqual(stream.filled(from: said), stream)
    XCTAssertNil(stream.plainYouTubeStillURL)
  }

  func testAsksTogetherOnceAndRemembers() async {
    let calls = Calls()
    let store = YouTubeVideoFactsStore(base: base) { ids, _ in
      await calls.add(ids)
      var verdicts: [String: YouTubeVideoFactsStore.Verdict] = [:]
      for id in ids { verdicts[id] = id == "gone" ? .gone : .video(YouTubeVideoFacts(seconds: 60)) }
      return .init(configured: true, verdicts: verdicts)
    }
    let first = await store.verdicts(for: ["a", "b"], alongside: ["a", "b", "c", "gone"])
    XCTAssertEqual(first.keys.sorted(), ["a", "b"])
    // The rail scrolls on: the rest came with the first request.
    let second = await store.verdicts(for: ["c", "gone"], alongside: ["a", "b", "c", "gone"])
    XCTAssertEqual(second["gone"], .gone)
    XCTAssertEqual(second["c"], .video(YouTubeVideoFacts(seconds: 60)))
    let asked = await calls.asked
    XCTAssertEqual(asked, [["a", "b", "c", "gone"]])
  }

  func testMoreThanARequestHoldsIsSplit() async {
    let calls = Calls()
    let store = YouTubeVideoFactsStore(base: base) { ids, _ in
      await calls.add(ids)
      return .init(configured: true, verdicts: Dictionary(uniqueKeysWithValues: ids.map { ($0, .gone) }))
    }
    let keys = (0..<70).map { "k\($0)" }
    let told = await store.verdicts(for: keys, alongside: (0..<200).map { "m\($0)" })
    XCTAssertEqual(told.count, 70)
    let sizes = await calls.asked.map(\.count).sorted()
    XCTAssertEqual(sizes, [50, 50])
  }

  func testWorkerWithoutTheKeyIsLeftAloneForAWhile() async {
    let calls = Calls()
    let clock = Clock()
    let store = YouTubeVideoFactsStore(base: base, load: { ids, _ in
      await calls.add(ids)
      return .init(configured: false, verdicts: [:])
    }, now: { clock.date })
    let none = await store.verdicts(for: ["a"])
    XCTAssertTrue(none.isEmpty)
    _ = await store.verdicts(for: ["b"])
    var count = await calls.asked.count
    XCTAssertEqual(count, 1)
    clock.date += YouTubeVideoFactsStore.unconfiguredRest + 1
    _ = await store.verdicts(for: ["b"])
    count = await calls.asked.count
    XCTAssertEqual(count, 2)
  }

  func testNoWorkerNoQuestions() async {
    let calls = Calls()
    let store = YouTubeVideoFactsStore(base: nil) { ids, _ in
      await calls.add(ids)
      return nil
    }
    let none = await store.verdicts(for: ["a"])
    XCTAssertTrue(none.isEmpty)
    let count = await calls.asked.count
    XCTAssertEqual(count, 0)
  }

  func testSlowWorkerIsNotWaitedForAndItsAnswerFillsTheCardsLater() async {
    let gate = AsyncStream<Void>.makeStream()
    let store = YouTubeVideoFactsStore(base: base) { ids, _ in
      for await _ in gate.stream { break }
      return .init(configured: true, verdicts: Dictionary(uniqueKeysWithValues: ids.map {
        ($0, $0 == "gone" ? .gone : .video(YouTubeVideoFacts(seconds: 95)))
      }))
    }
    let early = await store.verdicts(for: ["a", "gone"], patience: 0.05)
    XCTAssertTrue(early.isEmpty)
    // The cards went up without the worker's word; it comes now.
    let shown = [video("a"), video("gone")]
    gate.continuation.yield()
    let told = await YouTubeThumbnailProbe.lateWord(on: shown, facts: store)
    XCTAssertEqual(told.map(\.key), ["a"])
    XCTAssertEqual(told.first?.seconds, 95)
    // Nothing new the second time: the same list.
    let again = await YouTubeThumbnailProbe.lateWord(on: told, facts: store)
    XCTAssertEqual(again, told)
  }

  func testRailDropsGoneVideosAndFillsTheRestWithoutCheckingStills() async {
    let store = YouTubeVideoFactsStore(base: base) { ids, _ in
      .init(configured: true, verdicts: Dictionary(uniqueKeysWithValues: ids.map {
        ($0, $0 == "gone" ? .gone : .video(YouTubeVideoFacts(seconds: 151)))
      }))
    }
    let videos = [video("a"), video("gone"), video("b")]
    let kept = await YouTubeThumbnailProbe.available(videos, facts: store)
    XCTAssertEqual(kept.map(\.key), ["a", "b"])
    XCTAssertEqual(kept.map(\.seconds), [151, 151])
  }
}
