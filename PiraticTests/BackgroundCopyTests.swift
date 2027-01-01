//
//  BackgroundCopyTests.swift
//  PiraticTests
//
//  A test copy beside the viewer's app (`BackgroundCopy`) has no accounts and leaves the
//  viewer's alone.
//

import XCTest
import Synchronization
import KinoPubBackend
@testable import Piratic

@MainActor
final class BackgroundCopyTests: XCTestCase {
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

  func testAHeldStorageNeverOpensTheKeychain() throws {
    let relayed = Mutex(0)
    let service = "test.held.\(UUID().uuidString)"
    for syncs in [true, false] {
      let storage = KeychainStorageImpl(
        service: service, syncsAcrossDevices: syncs, isHeld: true,
        systemStores: { _ in
          XCTFail("a test copy opened the Keychain")
          return (MemoryStore(), MemoryStore())
        },
        relay: { _, _, _ in relayed.withLock { $0 += 1 } })
      let key = Key<String>(rawValue: "item.\(syncs)")
      XCTAssertNil(storage.object(for: key))
      XCTAssertTrue(storage.isMissing(key))
      storage.setObject("kept", for: key)
      XCTAssertEqual(storage.object(for: key), "kept")
      // Another object for the same service sees it, as it would in the Keychain.
      let second = KeychainStorageImpl(service: service, syncsAcrossDevices: syncs, isHeld: true)
      XCTAssertEqual(second.object(for: key), "kept")
      XCTAssertNotNil(try second.rawData(key.rawValue))
      storage.setObject(nil, for: key)
      XCTAssertNil(second.object(for: key))
      storage.setRawData(Data("\"raw\"".utf8), key.rawValue)
      storage.clear()
      XCTAssertNil(second.object(for: key))
    }
    XCTAssertEqual(relayed.withLock { $0 }, 0, "no other device hears of a copy's accounts")
  }

  func testWithoutTheFlagTheStorageUsesTheKeychainAndTellsTheRelay() {
    let (synced, local) = (MemoryStore(), MemoryStore())
    let relayed = Mutex<[String]>([])
    let storage = KeychainStorageImpl(service: "test.own", isHeld: false,
                                      systemStores: { XCTAssertEqual($0, "test.own"); return (synced, local) },
                                      relay: { service, key, removed in
                                        relayed.withLock { $0.append("\(service) \(key) \(removed)") }
                                      })
    let key = Key<String>(rawValue: "item")
    storage.setObject("kept", for: key)
    XCTAssertNotNil(synced.items["item"])
    storage.setObject(nil, for: key)
    XCTAssertNil(synced.items["item"])
    XCTAssertEqual(relayed.withLock { $0 }, ["test.own item false", "test.own item true"])
  }

  func testATestCopyNeverRenewsOrUnlinksASession() async throws {
    let session = CountingSession()
    let keychain = KeychainStorageImpl(synchronizableStore: MemoryStore(),
                                       localStore: MemoryStore())
    let tokenService = AccessTokenServiceImpl(storage: keychain, isHeld: true)
    tokenService.set(token: AccessToken(accessToken: "access", refreshToken: "refresh", expiresIn: 1))
    let authService = AuthorizationServiceImpl(
      apiClient: APIClient(baseUrl: "https://api.example.com", session: session),
      configuration: TestConfiguration(), accessTokenService: tokenService, isHeld: true)

    do {
      try await authService.refreshToken()
      XCTFail("a renewal that did not happen must not read as one")
    } catch is AuthorizationServiceImpl.HeldError {}
    do {
      _ = try await authService.fetchDeviceCode()
      XCTFail("a new code would replace the viewer's pending one")
    } catch is AuthorizationServiceImpl.HeldError {}
    await authService.scheduleDeviceUnlink(accessToken: "access").value
    authService.logout(userInitiated: true)
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(session.requestCount, 0)
    XCTAssertNil(tokenService.token() as AccessToken?)
  }

  func testATestCopyKeepsARefusalToItself() throws {
    let name = "test.refused.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let mark = "KinoPub.refusedRefreshTokenFingerprint"
    let token = AccessToken(accessToken: "access", refreshToken: "refresh", expiresIn: 3600)
    func service(isHeld: Bool) -> AccessTokenServiceImpl {
      AccessTokenServiceImpl(storage: KeychainStorageImpl(synchronizableStore: MemoryStore(),
                                                          localStore: MemoryStore()),
                             defaults: defaults, isHeld: isHeld)
    }

    defaults.set("the viewer's own", forKey: mark)
    let held = service(isHeld: true)
    held.set(token: token)
    XCTAssertEqual(held.token(), token)
    held.clear(userInitiated: false)
    XCTAssertNil(held.token() as AccessToken?)
    held.clear(userInitiated: true)
    XCTAssertEqual(defaults.string(forKey: mark), "the viewer's own")

    let own = service(isHeld: false)
    own.set(token: token)
    XCTAssertNil(defaults.string(forKey: mark))
    own.clear(userInitiated: false)
    XCTAssertNotNil(defaults.string(forKey: mark))
    XCTAssertNil(own.token() as AccessToken?)
  }

  func testATestCopyReadsNoAccountNameAndNoQueuedMarks() throws {
    let name = "test.names.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("viewer", forKey: "traktUsername")
    XCTAssertNil(NamedAccounts.storedName("traktUsername", in: defaults, isHeld: true))
    XCTAssertEqual(NamedAccounts.storedName("traktUsername", in: defaults, isHeld: false), "viewer")

    let file = FileManager.default.temporaryDirectory.appending(path: "outbox-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let job = TrackerOutbox.Job(service: .trakt, kinopubID: 1, season: nil, episode: nil, watchedAt: Date())
    let before = try JSONEncoder().encode([job])
    try before.write(to: file)
    let held = TrackerOutbox(fileURL: file, isHeld: true)
    XCTAssertTrue(held.jobs.isEmpty)
    held.flush()
    held.removeJobs(for: .trakt)
    XCTAssertEqual(try Data(contentsOf: file), before)
    XCTAssertEqual(TrackerOutbox(fileURL: file, isHeld: false).jobs.count, 1)
  }

  func testATestCopyWritesAndRemovesNoAccountName() throws {
    let name = "test.keep.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("viewer", forKey: "simklUsername")
    NamedAccounts.keep("copy", for: "simklUsername", in: defaults, isHeld: true)
    NamedAccounts.keep(nil, for: "simklUsername", in: defaults, isHeld: true)
    NamedAccounts.keep(true, for: "myShowsConnected", in: defaults, isHeld: true)
    XCTAssertEqual(defaults.string(forKey: "simklUsername"), "viewer")
    XCTAssertNil(defaults.object(forKey: "myShowsConnected"))

    NamedAccounts.keep("new", for: "simklUsername", in: defaults, isHeld: false)
    XCTAssertEqual(defaults.string(forKey: "simklUsername"), "new")
    NamedAccounts.keep(nil, for: "simklUsername", in: defaults, isHeld: false)
    XCTAssertNil(defaults.string(forKey: "simklUsername"))
    NamedAccounts.keep(true, for: "myShowsConnected", in: defaults, isHeld: false)
    XCTAssertTrue(defaults.bool(forKey: "myShowsConnected"))
  }
}
