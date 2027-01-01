//
//  SessionRenewalTests.swift
//  PiraticTests
//
//  Two apps on one Mac share Кинопаб's session: one of them renews it, the other takes the
//  new token from the Keychain.
//

import XCTest
import Synchronization
import KinoPubBackend
import PiraticKit
@testable import Piratic

@MainActor
final class SessionRenewalTests: XCTestCase {
  private struct TestConfiguration: Configuration {
    var clientID = "test-client-id"
    var clientSecret = "test-client-secret"
    var baseURL = "https://api.example.com"
    var tmdbProxyBaseURL: String?
  }

  private final class MemoryStore: KeychainDataStore {
    private let state = Mutex<[String: Data]>([:])
    var items: [String: Data] { state.withLock { $0 } }
    func getData(_ key: String) throws -> Data? { items[key] }
    func set(_ value: Data, key: String) throws { state.withLock { $0[key] = value } }
    func remove(_ key: String) throws { state.withLock { $0[key] = nil } }
    func removeAll() throws { state.withLock { $0 = [:] } }
  }

  private final class CountingSession: URLSessionProtocol {
    private let count = Mutex(0)
    var requestCount: Int { count.withLock { $0 } }
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
      count.withLock { $0 += 1 }
      throw URLError(.notConnectedToInternet)
    }
  }

  func testARefusedSessionIsNotUnlinked() async throws {
    let session = CountingSession()
    let tokenService = AccessTokenServiceImpl(storage: KeychainStorageImpl(
      synchronizableStore: MemoryStore(), localStore: MemoryStore()))
    tokenService.set(token: AccessToken(accessToken: "access", refreshToken: "refresh", expiresIn: 3600))
    let authService = AuthorizationServiceImpl(
      apiClient: APIClient(baseUrl: "https://api.example.com", session: session),
      configuration: TestConfiguration(), accessTokenService: tokenService)
    authService.logout(userInitiated: false)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(session.requestCount, 0, "another app on the Mac may be using it")
    XCTAssertNil(tokenService.token() as AccessToken?)
  }

  /// Кинопаб: every renewal ends the session it was given.
  private final class RotatingServer: URLSessionProtocol {
    private struct State { var refresh = "refresh-0"; var access = "access-0"; var renewals = 0; var requests = 0 }
    private let state = Mutex(State())
    var live: String { state.withLock { $0.access } }
    var renewals: Int { state.withLock { $0.renewals } }
    var requests: Int { state.withLock { $0.requests } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
      let sent = (request.url?.absoluteString ?? "") + (request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "")
      try await Task.sleep(for: .milliseconds(150))
      let (status, body) = state.withLock { state -> (Int, String) in
        state.requests += 1
        guard sent.contains(state.refresh) else { return (400, #"{"error":"invalid_grant"}"#) }
        state.renewals += 1
        state.refresh = "refresh-\(state.renewals)"
        state.access = "access-\(state.renewals)"
        return (200, #"{"access_token":"\#(state.access)","refresh_token":"\#(state.refresh)","expires_in":3600}"#)
      }
      let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
      return (Data(body.utf8), response)
    }
  }

  private func macApp(_ server: RotatingServer, _ keychain: KeychainStorageImpl, lock: ProcessLock,
                      wait: Swift.Duration = .seconds(20)) -> (AuthorizationServiceImpl, AccessTokenServiceImpl) {
    let tokens = AccessTokenServiceImpl(storage: keychain)
    _ = tokens.token() as AccessToken?
    return (AuthorizationServiceImpl(apiClient: APIClient(baseUrl: "https://api.example.com", session: server),
                                     configuration: TestConfiguration(), accessTokenService: tokens,
                                     renewalLock: lock, renewalWait: wait), tokens)
  }

  private func sharedKeychain(expiresIn: Int) -> KeychainStorageImpl {
    let keychain = KeychainStorageImpl(synchronizableStore: MemoryStore(),
                                       localStore: MemoryStore())
    AccessTokenServiceImpl(storage: keychain)
      .set(token: AccessToken(accessToken: "access-0", refreshToken: "refresh-0", expiresIn: expiresIn))
    return keychain
  }

  func testTwoAppsRenewingAtOnceRenewOnce() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "renewal-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    let server = RotatingServer()
    let keychain = sharedKeychain(expiresIn: 60)
    let (one, oneTokens) = macApp(server, keychain, lock: ProcessLock(file: file))
    let (two, twoTokens) = macApp(server, keychain, lock: ProcessLock(file: file))

    async let first: Void = one.refreshToken()
    async let second: Void = two.refreshToken()
    _ = try await (first, second)

    XCTAssertEqual(server.requests, 1)
    XCTAssertEqual(server.renewals, 1)
    XCTAssertEqual((oneTokens.token() as AccessToken?)?.accessToken, server.live)
    XCTAssertEqual((twoTokens.token() as AccessToken?)?.accessToken, server.live)
    XCTAssertFalse(twoTokens.isAccessTokenExpiring(within: 90))
  }

  func testARenewalThatNeverEndsElsewhereIsWaitedOutOnlyForAnExpiredToken() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: "renewal-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    guard case .held(let hold) = await ProcessLock(file: file).acquire(timeout: .zero) else {
      return XCTFail("the lock is free")
    }
    defer { hold.release() }

    let server = RotatingServer()
    let (good, goodTokens) = macApp(server, sharedKeychain(expiresIn: 60), lock: ProcessLock(file: file),
                                    wait: .milliseconds(200))
    do {
      try await good.refreshToken()
      XCTFail("renewed beside another renewal")
    } catch is AuthorizationServiceImpl.RenewalBusyError {}
    XCTAssertEqual(server.requests, 0)
    XCTAssertEqual((goodTokens.token() as AccessToken?)?.accessToken, "access-0")

    let (expired, expiredTokens) = macApp(server, sharedKeychain(expiresIn: 0), lock: ProcessLock(file: file),
                                          wait: .milliseconds(200))
    try await expired.refreshToken()
    XCTAssertEqual(server.renewals, 1)
    XCTAssertEqual((expiredTokens.token() as AccessToken?)?.accessToken, server.live)
  }

  func testTheSpreadOnlyBringsARenewalForward() {
    XCTAssertEqual(AuthState.renewalDelay(untilExpiry: 3600, spread: 0), 3510, "one app on a device: as before")
    XCTAssertEqual(AuthState.renewalDelay(untilExpiry: 3600, spread: 300), 3210)
    for left in stride(from: 1.0, through: 4000, by: 37) {
      for spread in [0, 60, 300.0] {
        XCTAssertLessThanOrEqual(AuthState.renewalDelay(untilExpiry: left, spread: spread), left - 90)
      }
    }
    XCTAssertGreaterThan(AuthState.renewalDelay(untilExpiry: 200, spread: 300), 0, "a short-lived token is not renewed in a loop")
  }
}
