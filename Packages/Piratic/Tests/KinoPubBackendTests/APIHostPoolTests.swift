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
  private(set) var asked: [URL] = []

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let url = request.url!
    asked.append(url)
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
      "api.service-kp.com", "api.srvkp.com", "kino.watch/api", "api.boramoraboom.ru", "api.alador.space",
      "api.teleos.club", "api.soi.lat"
    ])
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
  }

  func testPrefixedHostKeepsItsPrefix() throws {
    let builder = RequestBuilder(baseURL: URL(string: "https://api.service-kp.com")!)
    let request = try XCTUnwrap(builder.build(with: ReadRequest(), host: URL(string: "https://kino.watch/api")!))
    XCTAssertEqual(request.url?.absoluteString, "https://kino.watch/api/v1/user")
  }

  func testGatewayFailureMovesAReadOnAndTheWorkingHostSticks() async throws {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .status(502)
    let (client, pool) = makeClient(session)

    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.map { $0.host! }, ["api.service-kp.com", "api.srvkp.com"])
    XCTAssertEqual(pool.current.label, "api.srvkp.com")

    // The next request starts on the host that worked.
    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.host, "api.srvkp.com")
    XCTAssertEqual(session.asked.count, 3)

    // And so does the next launch.
    let relaunched = APIHostPool(primary: URL(string: "https://api.service-kp.com")!, defaults: .suite(suite))
    XCTAssertEqual(relaunched.current.label, "api.srvkp.com")
  }

  func testUnreachableHostMovesOnToTheNext() async throws {
    let session = HostRoutingSession()
    session.replies["api.service-kp.com"] = .error(.cannotFindHost)
    session.replies["api.srvkp.com"] = .error(.cannotConnectToHost)
    let (client, pool) = makeClient(session)

    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(session.asked.last?.absoluteString, "https://kino.watch/api/v1/user")
    XCTAssertEqual(pool.current.label, "kino.watch/api")
    let snapshot = pool.snapshot()
    XCTAssertEqual(snapshot.outcomes["https://api.service-kp.com"]?.kind, .failed(reason: "host not found"))
    XCTAssertNotNil(snapshot.lastSwitch)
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
      XCTAssertEqual(pool.current.label, "api.srvkp.com")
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

  func testOnlyCatalogueReadsUseTheNewMirrorsAndTheWinningMirrorStaysSelected() async throws {
    let session = HostRoutingSession()
    let (client, pool) = makeClient(session)
    let established = ["api.service-kp.com", "api.srvkp.com", "kino.watch/api"]
    for host in established + ["api.boramoraboom.ru"] { session.replies[host] = .status(503) }

    _ = try await client.performRequest(with: ReadRequest(), decodingType: Probe.self)
    XCTAssertEqual(pool.current.label, "api.alador.space")
    XCTAssertEqual(session.asked.last?.host, "api.alador.space")
    let relaunched = APIHostPool(defaults: .suite(suite))
    XCTAssertEqual(relaunched.current.label, "api.alador.space")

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
    XCTAssertEqual(pool.current.label, "api.alador.space")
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
    XCTAssertEqual(pool.current.label, "api.service-kp.com")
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
