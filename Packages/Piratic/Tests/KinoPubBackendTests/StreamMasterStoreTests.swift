//
//  StreamMasterStoreTests.swift
//  KinoPubBackendTests
//

import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
@testable import KinoPubBackend

final class StreamMasterStoreTests: XCTestCase {

  /// What each host does with the request; remembers who was asked.
  private final class Hosts: Sendable {
    struct Reply: Sendable {
      var status = 200
      var body = "#EXTM3U\n"
      var after: TimeInterval = 0
      var error: URLError.Code?
    }
    private let replies: Mutex<[String: Reply]>
    private let log = Mutex<[String]>([])
    var asked: [String] { log.withLock { $0 } }

    init(_ replies: [String: Reply]) { self.replies = Mutex(replies) }
    func set(_ host: String, _ reply: Reply) { replies.withLock { $0[host] = reply } }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
      let url = request.url!
      log.withLock { $0.append(url.host!) }
      let reply = replies.withLock { $0[url.host!] } ?? Reply()
      if reply.after > 0 { try await Task.sleep(nanoseconds: UInt64(reply.after * 1_000_000_000)) }
      if let code = reply.error { throw URLError(code) }
      return (Data(reply.body.utf8),
              HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: nil, headerFields: nil)!)
    }
  }

  private let url = URL(string: "https://mirror.example/manifest/hls4/a%3Bb/7.m3u8?loc=nl")!

  private func store(_ hosts: Hosts, others: [String] = ["main.example"],
                     now: @escaping @Sendable () -> Date = { Date() }) -> StreamMasterStore {
    let all = (["mirror.example"] + others).map { URL(string: "https://\($0)")! }
    return StreamMasterStore(send: hosts.send, addresses: { StreamMasterStore.addresses(of: $0, hosts: all) },
                             hedgeDelay: 0.05, now: now)
  }

  func testASilentHostIsOvertakenByTheNext() async throws {
    let hosts = Hosts(["mirror.example": .init(after: 20)])
    let started = Date()
    let master = try await store(hosts).master(at: url)
    XCTAssertEqual(master.base.absoluteString, "https://main.example/manifest/hls4/a%3Bb/7.m3u8?loc=nl")
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
  }

  func testSilenceAsksOneMoreHostAndNoOther() async throws {
    let hosts = Hosts(["mirror.example": .init(after: 20), "main.example": .init(after: 0.4)])
    _ = try await store(hosts, others: ["main.example", "third.example"]).master(at: url)
    XCTAssertEqual(hosts.asked, ["mirror.example", "main.example"])
  }

  func testAskingAheadNeverAsksASecondHost() async throws {
    let hosts = Hosts(["mirror.example": .init(after: 0.3)])
    await store(hosts).warm(url)
    XCTAssertEqual(hosts.asked, ["mirror.example"])
    let failing = Hosts(["mirror.example": .init(error: .timedOut)])
    await store(failing).warm(url)
    XCTAssertEqual(failing.asked, ["mirror.example"])
  }

  func testAPressOvertakesASilentRequestMadeAhead() async throws {
    let hosts = Hosts(["mirror.example": .init(after: 20)])
    let store = store(hosts)
    let url = url
    let warm = Task { await store.warm(url) }
    while hosts.asked.isEmpty { try await Task.sleep(nanoseconds: 1_000_000) }
    let started = Date()
    let master = try await store.master(at: url)
    XCTAssertEqual(master.base.host, "main.example")
    XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    XCTAssertEqual(hosts.asked, ["mirror.example", "main.example"])
    await warm.value
  }

  func testAHostThatAnswersIsTheOnlyOneAsked() async throws {
    let hosts = Hosts([:])
    _ = try await store(hosts).master(at: url)
    XCTAssertEqual(hosts.asked, ["mirror.example"])
  }

  func testAFailureMovesOnAtOnceAndTheLastOneIsThrown() async {
    let hosts = Hosts(["mirror.example": .init(error: .timedOut), "main.example": .init(status: 502)])
    do {
      _ = try await store(hosts).master(at: url)
      XCTFail("nobody had it")
    } catch {
      XCTAssertEqual((error as? URLError)?.code, .badServerResponse)
    }
    XCTAssertEqual(hosts.asked, ["mirror.example", "main.example"])
  }

  func testAPageInPlaceOfThePlaylistIsNoAnswer() async throws {
    let hosts = Hosts(["mirror.example": .init(body: "<html></html>")])
    let master = try await store(hosts).master(at: url)
    XCTAssertEqual(master.base.host, "main.example")
  }

  func testARefusalIsFinal() async {
    let hosts = Hosts(["mirror.example": .init(status: 403)])
    do {
      _ = try await store(hosts).master(at: url)
      XCTFail("refused")
    } catch {
      XCTAssertEqual((error as? URLError)?.code, .noPermissionsToReadFile)
    }
    XCTAssertEqual(hosts.asked, ["mirror.example"])
  }

  func testThePlayerJoinsTheWarmRequestAndThenUsesItsAnswer() async throws {
    let hosts = Hosts(["mirror.example": .init(after: 0.02)])
    let store = store(hosts, others: [])
    let url = url
    async let warm: Void = store.warm(url)
    async let played = store.master(at: url)
    _ = try await (warm, played)
    _ = try await store.master(at: url)
    XCTAssertEqual(hosts.asked.count, 1)
  }

  func testKeptUntilItAgesOrIsDropped() async throws {
    let hosts = Hosts([:])
    let clock = Mutex(Date(timeIntervalSince1970: 0))
    let store = store(hosts, now: { clock.withLock { $0 } })
    await store.warm(url)
    await store.warm(url)
    XCTAssertEqual(hosts.asked.count, 1)
    store.drop(url)
    await store.warm(url)
    XCTAssertEqual(hosts.asked.count, 2)
    clock.withLock { $0 += StreamMasterStore.lifetime }
    await store.warm(url)
    XCTAssertEqual(hosts.asked.count, 3)
  }

  func testAFailureIsNotKept() async throws {
    let hosts = Hosts(["mirror.example": .init(error: .timedOut)])
    let store = store(hosts, others: [])
    await store.warm(url)
    hosts.set("mirror.example", .init())
    _ = try await store.master(at: url)
    XCTAssertEqual(hosts.asked.count, 2)
  }

  func testAddressesAreOnlyForAMasterOfOneOfTheHosts() {
    let hosts = APIHostPool.defaultHostURLs
    let master = URL(string: "https://api.boramoraboom.ru/manifest/hls4/x/1.m3u8")!
    XCTAssertEqual(StreamMasterStore.addresses(of: master, hosts: hosts).map { $0.host! },
                   ["api.service-kp.com", "api.srvkp.com", "api.srvkp.net", "api.alador.space", "api.teleos.club",
                    "api.soi.lat"])
    for other in ["https://ams.cdn.example/manifest/hls4/x/1.m3u8", "https://api.srvkp.com/v1/types"] {
      XCTAssertEqual(StreamMasterStore.addresses(of: URL(string: other)!, hosts: hosts), [])
    }
  }
}
