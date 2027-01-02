//
//  APIHostPoolTests.swift
//  KinoPubBackendTests
//

import XCTest
@testable import KinoPubBackend

/// Answers per host: a status, or a transport error. Records which URLs were asked.
private final class HostRoutingSession: URLSessionProtocol, @unchecked Sendable {
  enum Reply { case status(Int), page(Int), error(URLError.Code) }
  var replies: [String: Reply] = [:]
  /// The network's check asks beside the requests: without the lock one of the two is lost.
  private let lock = NSLock()
  private var log: [URL] = []
  var asked: [URL] { lock.withLock { log } }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = request.url!
    lock.withLock { log.append(url) }
    let key = url.host! + (url.path.hasPrefix("/api/") ? "/api" : "")
    switch replies[key] ?? .status(200) {
    case .error(let code):
      // As `URLSessionImpl` throws it.
      throw APIClientError.networkError(URLError(code))
    case .status(let code):
      let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
      return (Data(#"{"user":{"username":"u"}}"#.utf8), response)
    case .page(let code):
      // nginx's own page, as kino.pub's fronts served it on 2026-12-06.
      let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil,
                                     headerFields: ["Content-Type": "text/html"])!
      return (Data("\r\n<html>\r\n<head><title>404 Not Found</title></head>\r\n<body></body></html>".utf8), response)
    }
  }
}

private struct Probe: Decodable {}

private struct ReadRequest: Endpoint {
  var path: String { "/v1/user" }
  var method: String { "GET" }
  var headers: [String: String]? { nil }
  var parameters: [String: Any]? { nil }
}

private struct WriteRequest: Endpoint {
  var path: String { "/v1/bookmarks/toggle-item" }
  var method: String { "POST" }
  var headers: [String: String]? { nil }
  var parameters: [String: Any]? { ["item": 1] }
}

final class APIHostPoolTests: XCTestCase {

  private let suite = "APIHostPoolTests"

  override func setUp() {
    super.setUp()
    UserDefaults().removePersistentDomain(forName: suite)
  }

  private func makeClient(_ session: HostRoutingSession) -> (APIClient, APIHostPool) {
    let pool = APIHostPool(primary: URL(string: "https://api.service-kp.com")!, defaults: .suite(suite))
    let client = APIClient(baseUrl: "https://api.service-kp.com", session: session, hosts: pool)
    return (client, pool)
  }

  func testConfiguredPrimaryComesBeforeTheFallbacks() {
    let pool = APIHostPool(primary: URL(string: "https://api.service-kp.com/")!, defaults: .suite(suite))
    XCTAssertEqual(pool.hosts.map(\.label), [
      "api.service-kp.com", "api.srvkp.com", "kino.watch/api", "api.srvkp.net", "api.alador.space",
      "api.teleos.club", "api.soi.lat", "api.boramoraboom.ru"
    ])
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testPrefixedHostKeepsItsPrefix() throws {
    let builder = RequestBuilder(baseURL: URL(string: "https://api.service-kp.com")!)
    let request = try XCTUnwrap(builder.build(with: ReadRequest(), host: URL(string: "https://kino.watch/api")!))
    XCTAssertEqual(request.url?.absoluteString, "https://kino.watch/api/v1/user")
  }

  func testGatewayFailureAsksTheNextHostForThatRequestOnly() async throws {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .status(502)
    let (client, pool) = makeClient(session)

    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.map { $0.host! }, ["api.service-kp.com", "api.srvkp.com"])
    XCTAssertEqual(pool.current.label, "api.service-kp.com")

    // However often: a host that answers with an error is not out of reach.
    for _ in 0..<20 { _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self) }
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
    XCTAssertNil(pool.snapshot().lastSwitch)
  }

  /// Answers checks by host label; remembers who was asked.
  private final class Checks: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    let alive: [String: TimeInterval]
    init(_ alive: [String: TimeInterval]) { self.alive = alive }
    var asked: [String] { lock.withLock { log } }
    func check(_ host: APIHostPool.Host) async -> TimeInterval? {
      lock.withLock { log.append(host.label) }
      return alive[host.label]
    }
  }

  private func pool() -> APIHostPool {
    APIHostPool(primary: URL(string: "https://api.service-kp.com")!, defaults: .suite(suite))
  }

  func testAHostIsChosenOncePerNetwork() async {
    let pool = pool()
    let checks = Checks(["api.service-kp.com": 1])
    await pool.arrived(at: "wifi a", check: checks.check)
    await pool.arrived(at: "wifi a", check: checks.check)
    await self.pool().arrived(at: "wifi a", check: checks.check)
    XCTAssertEqual(checks.asked, ["api.service-kp.com"])
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
    await pool.arrived(at: "cellular", check: checks.check)
    XCTAssertEqual(checks.asked.count, 2)
  }

  /// Whom the provider lets through: writes before reads only, then the quickest.
  func testABlockedMainHostGivesWayAndComesBackElsewhere() async {
    let pool = pool()
    let blocked = Checks(["api.alador.space": 0.1, "kino.watch/api": 0.5, "api.srvkp.com": 0.9])
    await pool.choose(isNewNetwork: true, secondCheckDelay: 0, check: blocked.check)
    XCTAssertEqual(pool.current.label, "kino.watch/api")
    XCTAssertEqual(blocked.asked.prefix(2), ["api.service-kp.com", "api.service-kp.com"])
    XCTAssertEqual(self.pool().current.label, "kino.watch/api")
    await pool.arrived(at: "home", check: Checks(["api.service-kp.com": 2]).check)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testNobodyAnsweringChangesNothingAndIsAskedAgain() async {
    let pool = pool()
    let silent = await pool.choose(isNewNetwork: true, secondCheckDelay: 0, check: Checks([:]).check)
    XCTAssertFalse(silent)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testOnlyAHostOutOfReachWhileAnotherAnswersIsReconsidered() async {
    let pool = pool()
    let (main, other) = (pool.hosts[0], pool.hosts[1])
    func miss() { pool.recordAnswer(from: other, status: 200, unreached: [main]) }
    miss(); miss()
    pool.recordAnswer(from: main, status: 200)
    miss(); miss()
    XCTAssertFalse(pool.isOutOfReach)
    miss()
    XCTAssertTrue(pool.isOutOfReach)
    // It was a bad moment: the main host answers the check and stays.
    await pool.choose(check: Checks(["api.service-kp.com": 3, "api.srvkp.com": 0.1]).check)
    XCTAssertEqual(pool.current, main)
    XCTAssertFalse(pool.isOutOfReach)
    // And nobody is asked again right after.
    let again = Checks([:])
    await pool.choose(check: again.check)
    XCTAssertEqual(again.asked, [])
  }

  func testNoNetworkNeverLeavesTheHost() async {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    for host in pool.hosts {
      session.replies[host.url.host! + (host.url.path.hasPrefix("/api") ? "/api" : "")] = .error(.timedOut)
    }
    for _ in 0..<20 { _ = try? await client.performRequest(with: ReadRequest(), decodingType: Probe.self) }
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testUnreachableHostMovesOnToTheNext() async throws {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .error(.cannotFindHost)
    session.replies["api.srvkp.com"] = .error(.cannotConnectToHost)
    let (client, pool) = makeClient(session)

    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.absoluteString, "https://kino.watch/api/v1/user")
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
    let snapshot = pool.snapshot()
    XCTAssertEqual(snapshot.outcomes["https://api.service-kp.com"]?.kind, .failed(reason: "host not found"))
    XCTAssertNil(snapshot.lastSwitch)
  }

  func testAWriteIsNeverSentTwiceAfterAGatewayAnswer() async {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .status(502)
    let (client, pool) = makeClient(session)

    do {
      _ = try await client.performRequest(with: WriteRequest(), decodingType: Probe.self)
      XCTFail("a 502 is an error")
    } catch {}
    XCTAssertEqual(session.asked.count, 1)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testHTMLPageMovesAReadOnLikeAGatewayFailure() async throws {
    for code in [200, 404] {
      UserDefaults().removePersistentDomain(forName: suite)
      let session = HostRoutingSession()
      session.replies["api.service-kp.com"] = .page(code)
      let (client, pool) = makeClient(session)

      _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
      XCTAssertEqual(session.asked.map { $0.host! }, ["api.service-kp.com", "api.srvkp.com"])
      XCTAssertEqual(pool.current.label, "api.service-kp.com")
      XCTAssertEqual(pool.snapshot().outcomes["https://api.service-kp.com"]?.kind,
                     .failed(reason: "HTML page, HTTP \(code)"))
    }
  }

  func testAWriteIsNeverSentTwiceAfterAnHTMLPage() async {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .page(200)
    let (client, pool) = makeClient(session)

    do {
      _ = try await client.performRequest(with: WriteRequest(), decodingType: Probe.self)
      XCTFail("a page in place of JSON is an error")
    } catch {
      XCTAssertTrue((error as? APIClientError)?.isGatewayFailure == true, "\(error)")
    }
    XCTAssertEqual(session.asked.count, 1)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testHTMLPageEverywhereIsAGatewayErrorAndKeepsTheCurrentHost() async {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    for host in pool.hosts { session.replies[host.label] = .page(200) }

    do {
      _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
      XCTFail("pages everywhere are an error")
    } catch {
      guard case .httpStatus(200, _)? = error as? APIClientError else {
        return XCTFail("expected httpStatus(200), got \(error)")
      }
      XCTAssertTrue((error as? APIClientError)?.isGatewayFailure == true)
    }
    XCTAssertEqual(session.asked.count, pool.hosts.count)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testAToggleOnGetIsNotRepeatable() {
    XCTAssertFalse(ToggleWatchingRequest(id: 1, video: 1, season: nil).isRepeatable)
    XCTAssertFalse(VoteRequest(id: 1, like: 1).isRepeatable)
    XCTAssertTrue(ReadRequest().isRepeatable)
  }

  func testOnlyCatalogueReadsUseTheNewMirrorsAndTheChosenMirrorStaysSelected() async throws {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    let established = ["api.service-kp.com", "api.srvkp.com", "kino.watch/api"]
    for host in established { session.replies[host] = .status(503) }

    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.host, "api.srvkp.net")
    pool.select(pool.hosts[3])

    let writesAndOAuth: [any Endpoint] = [
      WriteRequest(), VoteRequest(id: 1, like: 1), MarkTimeRequest(id: 1, time: 30),
      ToggleWatchingRequest(id: 1, video: 1, season: nil),
      RefreshTokenRequest(clientID: "fixture", clientSecret: "fixture", refreshToken: "fixture")
    ]
    for request in writesAndOAuth {
      XCTAssertEqual(pool.attemptOrder(for: request).map(\.label), established)
    }
    session.replies["api.service-kp.com"] = .status(200)
    _ = try await client.performRequest(with: writesAndOAuth[0], decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.host, "api.service-kp.com")
    XCTAssertEqual(pool.current.label, "api.srvkp.net")
  }

  func testADeviceLeftOnAMirrorByTheOldRuleReturns() async throws {
    let defaults = UserDefaults(suiteName: suite)!
    defaults.set("https://api.boramoraboom.ru", forKey: "KinoPubAPIHost")
    defaults.set(["date": Date().addingTimeInterval(-86_400), "from": "api.service-kp.com",
                  "to": "api.boramoraboom.ru", "reason": "timed out"], forKey: "KinoPubAPIHost.lastSwitch")
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .status(401)
    let (client, pool) = makeClient(session)
    XCTAssertEqual(pool.current.label, "api.boramoraboom.ru")
    pool.noteNetwork("wifi a")
    XCTAssertTrue(session.asked.isEmpty, "nothing before the app asks Кинопаб for something")
    // Once back, the 401 above is every answer here.
    for _ in 0..<3 { _ = try? await client.performRequest(with: ReadRequest(), decodingType: Probe.self) }
    for _ in 0..<100 where pool.current.label != "api.service-kp.com" {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
    XCTAssertEqual(session.asked.filter { $0.path == "/v1/types" }.count, 1)
  }

  /// Links asked through it are signed for its address, not the viewer's.
  func testTheMirrorThatSpoilsLinksIsTheLastResort() async {
    let spoils = "api.boramoraboom.ru"
    let pool = pool()
    let slowOther = Checks([spoils: 0.1, "api.alador.space": 3])
    await pool.choose(secondCheckDelay: 0, check: slowOther.check)
    XCTAssertEqual(pool.current.label, "api.alador.space")
    for host in pool.hosts where host.label != spoils { pool.recordFailure(of: host, reason: "timed out") }
    XCTAssertEqual(pool.attemptOrder(for: MediaLinksRequest(mediaId: 1)).last?.label, spoils)
    XCTAssertEqual(pool.attemptOrder(for: ReadRequest())[1].label, spoils)
  }

  func testTheViewersChoiceIsNeverLeft() async {
    let pool = pool()
    let checks = Checks(["api.service-kp.com": 1])
    pool.select(pool.hosts[1])
    await pool.arrived(at: "wifi a", check: checks.check)
    pool.setPersonal(URL(string: "https://mine.example.org")!)
    await pool.arrived(at: "wifi b", check: checks.check)
    XCTAssertEqual(pool.current.label, "mine.example.org")
    XCTAssertEqual(checks.asked, [])
  }

  func testAWriteMovesOnWhenTheHostWasNeverReached() async throws {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .error(.cannotFindHost)
    let (client, _) = makeClient(session)

    _ = try await client.performRequest(with: WriteRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.map { $0.host! }, ["api.service-kp.com", "api.srvkp.com"])
  }

  func testOfflineDoesNotWalkTheHosts() async {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .error(.notConnectedToInternet)
    let (client, pool) = makeClient(session)

    do {
      _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
      XCTFail("offline is an error")
    } catch {}
    XCTAssertEqual(session.asked.count, 1)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testEveryHostFailingLeavesTheCurrentOneAlone() async {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    for host in pool.hosts { session.replies[host.label] = .status(502) }

    do {
      _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
      XCTFail("502 everywhere is an error")
    } catch {}
    XCTAssertEqual(session.asked.count, pool.hosts.count)
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testTheBranchEndpointKeepsItsOwnHost() async throws {
    let session = HostRoutingSession()
    let (client, _) = makeClient(session)
    _ = try? await client.performRequest(with: ItemCollectionsRequest(itemId: 24), decodingType: Probe.self)
    XCTAssertEqual(session.asked.first?.absoluteString, "https://api.srvkp.com/api2/v1.1/items/collections/24")
  }

  // MARK: - Personal mirror

  func testThePersonalMirrorLeadsTakesWritesAndFallsBack() async throws {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    pool.setPersonal(URL(string: "https://mine.example.org/api/")!)
    XCTAssertEqual(pool.snapshot().personal?.label, "mine.example.org/api")

    _ = try await client.performRequest(with: WriteRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.absoluteString, "https://mine.example.org/api/v1/bookmarks/toggle-item")

    session.replies["mine.example.org/api"] = .error(.cannotFindHost)
    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.host, "api.service-kp.com")
    XCTAssertEqual(pool.current.label, "mine.example.org/api")
  }

  func testThePersonalMirrorIsKeptAndRemoved() {
    let pool = APIHostPool(defaults: .suite(suite))
    let shared = pool.hosts
    pool.setPersonal(URL(string: "https://mine.example.org")!)
    let relaunched = APIHostPool(defaults: .suite(suite))
    XCTAssertEqual(relaunched.current.label, "mine.example.org")
    XCTAssertEqual(relaunched.hosts.count, shared.count + 1)

    // Another address takes its place.
    relaunched.setPersonal(URL(string: "https://other.example.org")!)
    XCTAssertEqual(relaunched.hosts.map(\.label).filter { $0.hasSuffix("example.org") }, ["other.example.org"])

    relaunched.setPersonal(nil)
    XCTAssertEqual(relaunched.hosts, shared)
    XCTAssertEqual(relaunched.current, shared[0])
    XCTAssertEqual(APIHostPool(defaults: .suite(suite)).hosts, shared)
  }

  func testASharedHostTypedAsThePersonalOneIsOnlySelected() {
    let pool = APIHostPool(defaults: .suite(suite))
    let shared = pool.hosts
    pool.setPersonal(URL(string: "https://kino.watch/api")!)
    XCTAssertNil(pool.personal)
    XCTAssertEqual(pool.hosts, shared)
    XCTAssertEqual(pool.current.label, "kino.watch/api")
  }

  // MARK: - Silence

  func testSilenceLastsFromTheFirstAskUntilAnyAnswer() {
    let pool = APIHostPool(primary: URL(string: "https://api.service-kp.com")!, defaults: .suite(suite))
    XCTAssertNil(pool.silentSince)
    let asked = Date(timeIntervalSince1970: 100)
    pool.requestStarted(now: asked)
    pool.requestStarted(now: asked.addingTimeInterval(5))
    XCTAssertEqual(pool.silentSince, asked)
    // A refusal is an answer.
    pool.recordAnswer(from: pool.current, status: 401)
    XCTAssertNil(pool.silentSince)
    XCTAssertTrue(pool.hasAnswered)
  }

  func testOnlyADroppedRequestIsNoSilence() {
    let pool = APIHostPool(primary: URL(string: "https://api.service-kp.com")!, defaults: .suite(suite))
    pool.requestStarted()
    pool.requestEnded(cancelled: true)
    XCTAssertNil(pool.silentSince)

    pool.requestStarted()
    pool.recordFailure(of: pool.current, reason: "timed out")
    pool.requestEnded(cancelled: true)
    XCTAssertNotNil(pool.silentSince, "a host had failed before the page was left")
  }

  /// A page that stops waiting drops its requests: kino.pub is no less silent for that.
  func testGivingUpOnALongSilenceDoesNotEndIt() {
    let pool = APIHostPool(primary: URL(string: "https://api.service-kp.com")!, defaults: .suite(suite))
    let asked = Date(timeIntervalSince1970: 100)
    pool.requestStarted(now: asked)
    pool.requestEnded(cancelled: true, now: asked.addingTimeInterval(APIHostPool.silenceThatCounts))
    XCTAssertEqual(pool.silentSince, asked)
  }

  func testEveryHostDeadIsSilence() async {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    for host in pool.hosts {
      let prefix = host.url.path.hasPrefix("/api") ? "/api" : ""
      session.replies[host.url.host! + prefix] = .error(.timedOut)
    }
    _ = try? await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertNotNil(pool.silentSince)
    XCTAssertFalse(pool.hasAnswered)
  }

  // MARK: - Names that resolve again (`EncryptedDNS`)

  /// The host is asked again once its name resolves, and no mirror is.
  func testAHostWhoseNameResolvesAgainIsAskedOnceMore() async throws {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .error(.cannotFindHost)
    let pool = APIHostPool(defaults: .suite(suite))
    let client = APIClient(baseUrl: "https://api.service-kp.com", session: session, hosts: pool,
                           nameRecovery: { _, _, _ in
      session.replies["api.service-kp.com"] = .status(200)
      return true
    })
    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.compactMap(\.host), ["api.service-kp.com", "api.service-kp.com"])
    XCTAssertEqual(pool.current.url.host, "api.service-kp.com")
  }

  /// A lying DNS is healed before the pool hears of a miss.
  func testARecoveredHostHasNoMiss() async throws {
    let session = HostRoutingSession()
    let pool = APIHostPool(defaults: .suite(suite))
    let client = APIClient(baseUrl: "https://api.service-kp.com", session: session, hosts: pool,
                           nameRecovery: { _, _, _ in
      session.replies["api.service-kp.com"] = .status(200)
      return true
    })
    for _ in 0..<APIHostPool.missesToChoose + 1 {
      session.replies["api.service-kp.com"] = .error(.cannotFindHost)
      _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    }
    XCTAssertFalse(pool.isOutOfReach)
    XCTAssertEqual(pool.current.url.host, "api.service-kp.com")
  }

  /// The branch endpoint has one host and no mirrors: there again, and nowhere else.
  func testAnEndpointWithItsOwnHostIsAskedOnceMoreThere() async throws {
    let session = HostRoutingSession()
    let request = ItemCollectionsRequest(itemId: 1)
    let host = try XCTUnwrap(request.baseURLOverride?.host)
    session.replies[host] = .error(.cannotFindHost)
    let client = APIClient(baseUrl: "https://api.service-kp.com", session: session,
                           hosts: APIHostPool(defaults: .suite(suite)),
                           nameRecovery: { asked, _, _ in
      session.replies[host] = .status(200)
      return asked == host
    })
    _ = try? await client.performRequest(with: request, decodingType: Probe.self)
    XCTAssertEqual(session.asked.compactMap(\.host), [host, host])
  }

  /// A write that timed out may have been applied: the name is looked into, the write is not
  /// sent again.
  func testATimedOutWriteIsNotRepeatedAfterRecovery() async {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .error(.timedOut)
    let client = APIClient(baseUrl: "https://api.service-kp.com", session: session,
                           hosts: APIHostPool(defaults: .suite(suite)), nameRecovery: { _, _, _ in true })
    _ = try? await client.performRequest(with: WriteRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.count, 1)
  }
}
