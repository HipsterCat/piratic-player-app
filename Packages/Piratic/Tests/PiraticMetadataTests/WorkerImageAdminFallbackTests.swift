import Foundation
import Synchronization
import XCTest
@testable import PiraticMetadata

/// A network that cuts the TLS handshake to the main worker name (Dubai Mall Wi‑Fi,
/// 2026-12-14): admin calls go to the next name and stay there.
final class WorkerImageAdminFallbackTests: XCTestCase {
  override func setUp() {
    super.setUp()
    WorkerImageAdminClient.resetReachableBase()
    BlockedHostStub.hosts.withLock { $0 = [] }
  }

  override func tearDown() {
    WorkerImageAdminClient.resetReachableBase()
    BlockedHostStub.hosts.withLock { $0 = [] }
    super.tearDown()
  }

  func testBlockedHostFallsBackAndSticks() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [BlockedHostStub.self]
    let session = URLSession(configuration: configuration)
    let client = WorkerImageAdminClient(
      baseURL: URL(string: "https://blocked.fallback.test")!,
      token: "t",
      fallbackBaseURLs: [URL(string: "https://open.fallback.test")!],
      session: session
    )

    let stats = try await client.imageStats()
    XCTAssertEqual(stats["timeout"], 3)
    // Shared session, then a fresh one for every name.
    XCTAssertEqual(BlockedHostStub.hosts.withLock { $0 },
                   ["blocked.fallback.test", "blocked.fallback.test", "open.fallback.test"])

    _ = try await client.imageStats()
    XCTAssertEqual(BlockedHostStub.hosts.withLock { $0 }.last, "open.fallback.test")
    XCTAssertEqual(BlockedHostStub.hosts.withLock { $0 }.count, 4, "second call skips the blocked name")
  }

  func testOnlyConnectionFailuresCountAsUnreachable() {
    XCTAssertTrue(WorkerImageAdminClient.isHostUnreachable(URLError(.secureConnectionFailed)))
    XCTAssertTrue(WorkerImageAdminClient.isHostUnreachable(URLError(.cannotFindHost)))
    XCTAssertFalse(WorkerImageAdminClient.isHostUnreachable(URLError(.timedOut)))
    XCTAssertFalse(WorkerImageAdminClient.isHostUnreachable(WorkerImageAdminError.http(500)))
  }
}

private final class BlockedHostStub: URLProtocol {
  static let hosts = Mutex<[String]>([])

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    Self.hosts.withLock { $0.append(url.host ?? "") }
    if url.host == "blocked.fallback.test" {
      client?.urlProtocol(self, didFailWithError: URLError(.secureConnectionFailed))
      return
    }
    let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(#"{"ok":true,"timeout":3}"#.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
