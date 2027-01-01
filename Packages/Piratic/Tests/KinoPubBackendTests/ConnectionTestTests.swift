import XCTest
@testable import KinoPubBackend

final class ConnectionTestTests: XCTestCase {

  private static func sample(_ status: Int, _ head: [UInt8], ms: Int = 100) -> ConnectionSample {
    var sample = ConnectionSample()
    sample.status = status
    sample.head = Data(head)
    sample.bytes = head.count
    sample.firstByte = Double(ms) / 1000
    return sample
  }

  private static func broken(_ code: URLError.Code, after bytes: Int = 0) -> ConnectionSample {
    var sample = ConnectionSample()
    sample.error = code
    sample.bytes = bytes
    return sample
  }

  private static let refusal = Array(#"{"status":401}"#.utf8)
  private static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0]
  private static let page = Array("<html>".utf8)

  private func hosts(_ names: String...) -> [APIHostPool.Host] {
    names.map { APIHostPool.Host(URL(string: "https://\($0)")!) }
  }

  func testAPIIsTheQuickestHostThatAnswers() async {
    let answers = ["a": Self.broken(.timedOut), "b": Self.sample(401, Self.refusal, ms: 300),
                   "c": Self.sample(401, Self.refusal, ms: 120)]
    let outcome = await ConnectionTest.api(hosts("a", "b", "c")) { request, _ in answers[request.url!.host!]! }
    XCTAssertEqual(outcome, .works(host: "c", milliseconds: 120, megabitsPerSecond: nil))
  }

  func testAPIFailuresNameTheReason() async {
    for (sample, failure) in [(Self.sample(502, Self.page), ConnectionTest.Failure.refused(status: 502)),
                              (Self.sample(200, Self.page), .foreignPage),
                              (Self.broken(.cannotFindHost), .addressNotFound),
                              (Self.broken(.timedOut), .silent),
                              (Self.broken(.timedOut, after: 16_000), .cutOff),
                              (Self.broken(.secureConnectionFailed), .notSecure)] {
      let outcome = await ConnectionTest.api(hosts("a")) { _, _ in sample }
      XCTAssertEqual(outcome, .failed(host: "a", failure))
    }
  }

  func testPicturesNeedEverySourceButOnlyOneOfItsAddresses() async {
    let groups = [["https://w1/p", "https://w2/p"], ["https://k1/p.jpg"]].map { $0.map { URL(string: $0)! } }
    let outcomes = await ConnectionTest.pictures(groups) { request, _ in
      switch request.url!.host! {
      case "w1": Self.broken(.timedOut)
      case "w2": Self.sample(200, Self.jpeg, ms: 200)
      default: Self.sample(200, Self.page)
      }
    }
    XCTAssertEqual(outcomes, [.works(host: "w2", milliseconds: 200, megabitsPerSecond: nil),
                              .failed(host: "k1", .foreignPage)])
    XCTAssertEqual(ConnectionTest.summary(outcomes), .failed(host: "k1", .foreignPage))
  }

  func testVideoAsksForARangeAndMeasuresSpeed() async {
    let outcome = await ConnectionTest.video(URL(string: "https://cdn/film.mp4")!) { request, limit in
      XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=0-\(limit - 1)")
      var sample = Self.sample(206, [0, 0, 0, 0x20])
      sample.transferred = 5_000_000
      sample.transfer = 2
      return sample
    }
    XCTAssertEqual(outcome, .works(host: "cdn", milliseconds: 100, megabitsPerSecond: 20))
  }

  func testServerSpeedFallsBackToTheSpareMachine() async {
    let outcome = await ConnectionTest.speed(of: .russia) { request, _ in
      guard request.url!.host!.contains("msk-static-06") else { return Self.broken(.timedOut) }
      var sample = Self.sample(200, [1, 2, 3])
      (sample.transferred, sample.transfer) = (5_000_000, 1)
      return sample
    }
    XCTAssertEqual(outcome, .works(host: "speed.msk-static-06.cdntogo.net", milliseconds: 100, megabitsPerSecond: 40))
  }

  func testAChangeIsSuggestedOnlyAfterASecondLook() async {
    func measure(_ speeds: [Double]) async -> (outcomes: [ConnectionTest.VideoServer: ConnectionTest.Outcome], asked: Int) {
      let asked = Counter()
      let outcomes = await ConnectionTest.servers(current: .netherlands, using: { _, _ in
        var sample = Self.sample(200, [1, 2, 3])
        (sample.transferred, sample.transfer) = (5_000_000, 40 / speeds[await asked.next()])
        return sample
      }, update: { _, _ in })
      return (outcomes, await asked.count)
    }
    let chance = await measure([10, 40, 50, 20])
    XCTAssertEqual(ConnectionTest.advice(chance.outcomes, current: .netherlands), .keep(.netherlands))
    XCTAssertEqual(chance.asked, 4)
    let real = await measure([10, 40, 12, 20])
    XCTAssertEqual(ConnectionTest.advice(real.outcomes, current: .netherlands), .choose(.russia))
    let fine = await measure([40, 40])
    XCTAssertEqual(fine.asked, 2, "nothing to change, nothing more to download")
  }

  func testServerAdviceKeepsWhatWorks() {
    func advice(_ netherlands: Double?, _ russia: Double?, _ current: ConnectionTest.VideoServer?) -> ConnectionTest.ServerAdvice? {
      func outcome(_ speed: Double?) -> ConnectionTest.Outcome {
        speed.map { .works(host: "a", milliseconds: 1, megabitsPerSecond: $0) } ?? .failed(host: "a", .silent)
      }
      return ConnectionTest.advice([.netherlands: outcome(netherlands), .russia: outcome(russia)], current: current)
    }
    XCTAssertEqual(advice(8, 40, .netherlands), .choose(.russia))
    XCTAssertEqual(advice(nil, 30, .netherlands), .choose(.russia))
    XCTAssertEqual(advice(30, 200, .netherlands), .keep(.netherlands), "fast enough for 4K")
    XCTAssertEqual(advice(10, 13, .netherlands), .keep(.netherlands), "not clearly faster")
    XCTAssertEqual(advice(40, 8, .netherlands), .keep(.netherlands))
    XCTAssertEqual(advice(40, 8, nil), .choose(.netherlands))
    XCTAssertEqual(advice(90, 50, nil), .either)
    XCTAssertEqual(advice(4, 3, .russia), .allSlow)
    XCTAssertEqual(advice(1.1, 2.6, .netherlands), .allSlow, "a slow line, not a slow server")
    XCTAssertEqual(advice(nil, 0.2, .netherlands), .allSlow)
    XCTAssertEqual(advice(4, 3, nil), .allSlow)
    XCTAssertEqual(advice(nil, nil, .russia), .noneAnswers)
    XCTAssertNil(ConnectionTest.advice([:], current: nil))
  }

  func testVerdict() {
    let ok = ConnectionTest.Outcome.works(host: "a", milliseconds: 1, megabitsPerSecond: nil)
    let bad = ConnectionTest.Outcome.failed(host: "a", .silent)
    func video(_ speed: Double) -> ConnectionTest.Outcome { .works(host: "a", milliseconds: 1, megabitsPerSecond: speed) }
    XCTAssertEqual(ConnectionTest.verdict(api: ok, pictures: [ok, ok], video: video(50)), .allWorks)
    XCTAssertEqual(ConnectionTest.verdict(api: ok, pictures: [ok, ok], video: nil), .allWorks)
    XCTAssertEqual(ConnectionTest.verdict(api: ok, pictures: [ok, ok], video: video(3)), .slowVideo)
    XCTAssertEqual(ConnectionTest.verdict(api: ok, pictures: [ok, ok], video: bad), .noVideo)
    XCTAssertEqual(ConnectionTest.verdict(api: ok, pictures: [ok, bad], video: video(50)), .noPictures)
    XCTAssertEqual(ConnectionTest.verdict(api: ok, pictures: [bad, ok], video: bad), .noPicturesNoVideo)
    XCTAssertEqual(ConnectionTest.verdict(api: bad, pictures: [ok, bad], video: nil), .kinopubDoesNotAnswer)
    XCTAssertEqual(ConnectionTest.verdict(api: bad, pictures: [bad, bad], video: nil), .nothingAnswers)
  }

  /// A server that ignores `Range` sends the whole film: reading stops at the limit.
  func testReadingStopsAtTheLimit() async {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [EndlessProtocol.self]
    let sample = await ConnectionSample.read(URLRequest(url: URL(string: "https://cdn/film.mp4")!), limit: 1_000_000,
                                             configuration: configuration)
    XCTAssertNil(sample.error)
    XCTAssertEqual(sample.status, 200)
    XCTAssertGreaterThanOrEqual(sample.bytes, 1_000_000)
    XCTAssertLessThan(sample.bytes, 20_000_000)
    XCTAssertNotNil(sample.megabitsPerSecond)
  }
}

/// 100 KB every 5 ms until it is stopped.
private final class EndlessProtocol: URLProtocol {
  private let lock = NSLock()
  private var isStopped = false

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                          headerFields: nil)!, cacheStoragePolicy: .notAllowed)
    nonisolated(unsafe) let loader = self
    Thread.detachNewThread {
      for _ in 0..<1000 where !loader.lock.withLock({ loader.isStopped }) {
        loader.client?.urlProtocol(loader, didLoad: Data(count: 100_000))
        Thread.sleep(forTimeInterval: 0.005)
      }
    }
  }

  override func stopLoading() { lock.withLock { isStopped = true } }
}

private actor Counter {
  private(set) var count = 0
  func next() -> Int {
    defer { count += 1 }
    return count
  }
}
