//
//  AuthFlowAndKeychainSyncTests.swift
//  PiraticTests
//

import XCTest
import Synchronization
import KinoPubBackend
@testable import Piratic

@MainActor
final class AuthFlowAndKeychainSyncTests: XCTestCase {

  // MARK: - Test Doubles

  private struct StubConfiguration: Configuration {
    var clientID: String = "test-client-id"
    var clientSecret: String = "test-client-secret"
    var baseURL: String = "https://api.example.com"
    var tmdbProxyBaseURL: String? = nil
  }

  private final class ControllableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
      self.current = start
    }

    var now: Date {
      lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
      lock.withLock {
        current = current.addingTimeInterval(seconds)
      }
    }
  }

  private final class BackgroundTaskSpy: AuthBackgroundTaskManaging {
    private(set) var beginCount = 0
    private(set) var endCount = 0
    private(set) var isRunning = false
    private var expirationHandler: (@MainActor () -> Void)?

    func beginBackgroundTask(expirationHandler: @escaping @MainActor () -> Void) {
      beginCount += 1
      isRunning = true
      self.expirationHandler = expirationHandler
    }

    func endBackgroundTask() {
      guard isRunning else { return }
      endCount += 1
      isRunning = false
      expirationHandler = nil
    }

    func simulateExpiration() {
      expirationHandler?()
    }
  }

  private final class FeedbackSpy: AuthFeedbackHandling {
    private(set) var prepareCount = 0
    private(set) var authorizedEvents: [Bool] = []

    func prepareForActivation() {
      prepareCount += 1
    }

    func didAuthorize(inBackground: Bool) {
      authorizedEvents.append(inBackground)
    }
  }

  private final class ScriptedAuthService: AuthorizationService, @unchecked Sendable {
    var deviceCodeResponses: [Result<VerificationResponse, Error>] = []
    var tokenResponses: [Result<Void, Error>] = []
    var refreshHandler: (() async throws -> Void)?

    private(set) var fetchDeviceCodeCallCount = 0
    private(set) var polledCodes: [String] = []
    private(set) var logoutCalls: [Bool] = []

    func fetchDeviceCode() async throws -> VerificationResponse {
      fetchDeviceCodeCallCount += 1
      guard !deviceCodeResponses.isEmpty else {
        return VerificationResponse(
          code: "device-\(fetchDeviceCodeCallCount)",
          userCode: "CODE\(fetchDeviceCodeCallCount)",
          verificationUri: "https://kino.pub/device",
          expiresIn: 300,
          interval: 5
        )
      }
      return try deviceCodeResponses.removeFirst().get()
    }

    func fetchToken(by verification: VerificationResponse) async throws {
      polledCodes.append(verification.userCode)
      guard !tokenResponses.isEmpty else {
        throw Self.pendingError
      }
      _ = try tokenResponses.removeFirst().get()
    }

    func refreshToken() async throws {
      try await refreshHandler?()
    }

    func logout() {
      logout(userInitiated: true)
    }

    func logout(userInitiated: Bool) {
      logoutCalls.append(userInitiated)
    }

    func clearPersonalSessionData() {}

    static var pendingError: APIClientError {
      let json = #"{"status":400,"error":"authorization_pending"}"#.data(using: .utf8)!
      let backendError = try! JSONDecoder().decode(BackendError.self, from: json)
      return .networkError(backendError)
    }

    static var slowDownError: APIClientError {
      let json = #"{"status":400,"error":"slow_down"}"#.data(using: .utf8)!
      let backendError = try! JSONDecoder().decode(BackendError.self, from: json)
      return .networkError(backendError)
    }

    static var invalidGrantError: APIClientError {
      let json = #"{"status":400,"error":"invalid_grant","error_description":"Expired code"}"#.data(using: .utf8)!
      let backendError = try! JSONDecoder().decode(BackendError.self, from: json)
      return .networkError(backendError)
    }

    static var expiredTokenError: APIClientError {
      let json = #"{"status":400,"error":"expired_token"}"#.data(using: .utf8)!
      let backendError = try! JSONDecoder().decode(BackendError.self, from: json)
      return .networkError(backendError)
    }
  }

  private final class InMemoryKeychainStore: KeychainDataStore {
    private struct State {
      var storage: [String: Data] = [:]
      var shouldThrowOnWrite = false
      var shouldThrowOnRead = false
      var setCallCount = 0
    }

    private struct StoreError: Error {}

    private let state = Mutex(State())

    var storage: [String: Data] {
      get { state.withLock { $0.storage } }
      set { state.withLock { $0.storage = newValue } }
    }
    var shouldThrowOnWrite: Bool {
      get { state.withLock { $0.shouldThrowOnWrite } }
      set { state.withLock { $0.shouldThrowOnWrite = newValue } }
    }
    var shouldThrowOnRead: Bool {
      get { state.withLock { $0.shouldThrowOnRead } }
      set { state.withLock { $0.shouldThrowOnRead = newValue } }
    }
    var setCallCount: Int { state.withLock { $0.setCallCount } }

    func getData(_ key: String) throws -> Data? {
      try state.withLock { state in
        if state.shouldThrowOnRead { throw StoreError() }
        return state.storage[key]
      }
    }

    func set(_ value: Data, key: String) throws {
      try state.withLock { state in
        if state.shouldThrowOnWrite { throw StoreError() }
        state.setCallCount += 1
        state.storage[key] = value
      }
    }

    func remove(_ key: String) throws {
      state.withLock { $0.storage[key] = nil }
    }

    func removeAll() throws {
      state.withLock { $0.storage = [:] }
    }
  }

  private final class StubURLSession: URLSessionProtocol {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let state = Mutex<(handler: Handler?, requestCount: Int)>((nil, 0))

    var handler: Handler? {
      get { state.withLock { $0.handler } }
      set { state.withLock { $0.handler = newValue } }
    }
    var requestCount: Int { state.withLock { $0.requestCount } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
      let handler = state.withLock { state in
        state.requestCount += 1
        return state.handler
      }
      if let handler {
        return try await handler(request)
      }
      throw URLError(.badServerResponse)
    }
  }

  private final class RecordingURLSession: URLSessionProtocol {
    typealias Handler = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private struct State {
      var handler: Handler?
      var requestCount = 0
      var lastRequest: URLRequest?
    }
    private let state = Mutex(State())

    var handler: Handler? {
      get { state.withLock { $0.handler } }
      set { state.withLock { $0.handler = newValue } }
    }
    var requestCount: Int { state.withLock { $0.requestCount } }
    var lastRequest: URLRequest? { state.withLock { $0.lastRequest } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
      let handler = state.withLock { state in
        state.lastRequest = request
        state.requestCount += 1
        return state.handler
      }
      if let handler {
        return try await handler(request)
      }
      throw URLError(.badServerResponse)
    }
  }

  /// Controls `AuthModel`'s polling sleep ticks deterministically so a test can drive the
  /// real `await model.run()` loop step-by-step like a human switching between KinoPub and Safari.
  @MainActor
  private final class ManualPollSleeper {
    private var pollWaiters: [UUID: (delay: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var pollOrder: [UUID] = []
    private(set) var recordedPollDelays: [TimeInterval] = []

    var pendingSleepCount: Int { pollOrder.count }

    func sleep(_ seconds: TimeInterval) async {
      // The 300s expiry timer also calls `sleep`; let `Task.sleep` handle it so task
      // cancellation unwinds cleanly without leaking a continuation.
      if seconds >= 100 {
        try? await Task.sleep(for: .seconds(seconds))
        return
      }
      recordedPollDelays.append(seconds)
      let id = UUID()
      await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          if Task.isCancelled {
            continuation.resume()
          } else {
            pollWaiters[id] = (seconds, continuation)
            pollOrder.append(id)
          }
        }
      } onCancel: {
        Task { @MainActor [weak self] in
          self?.resumeWaiter(id: id)
        }
      }
    }

    private func resumeWaiter(id: UUID) {
      guard let entry = pollWaiters.removeValue(forKey: id) else { return }
      pollOrder.removeAll { $0 == id }
      entry.continuation.resume()
    }

    func waitForNextPollSleep() async {
      while pollOrder.isEmpty {
        await Task.yield()
      }
    }

    func triggerNextPollTick() async {
      while pollOrder.isEmpty {
        await Task.yield()
      }
      let id = pollOrder.removeFirst()
      if let entry = pollWaiters.removeValue(forKey: id) {
        entry.continuation.resume()
      }
      await Task.yield()
      await Task.yield()
    }
  }

  // MARK: - 0. Reusing a stored code across launches

  /// A relaunch (or a reopened sheet) shows the code it already had instead of asking
  /// kino.pub for another one; a run-out code is dropped and a new one asked for.
  func testStoredDeviceCodeIsReusedUntilItRunsOut() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    let response = VerificationResponse(code: "dev-1", userCode: "KP111",
                                        verificationUri: "https://kino.watch/device",
                                        expiresIn: 300, interval: 5)
    let fresh = VerificationResponse(code: "dev-2", userCode: "KP222",
                                     verificationUri: "https://kino.watch/device",
                                     expiresIn: 300, interval: 5)
    authService.deviceCodeResponses = [.success(response), .success(fresh)]
    let store = InMemoryDeviceCodeStore()

    func makeModel() -> AuthModel {
      AuthModel(
        authService: authService,
        authState: AuthState(authService: authService, accessTokenService: AccessTokenServiceMock()),
        backgroundTaskManager: BackgroundTaskSpy(),
        feedbackHandler: FeedbackSpy(),
        now: { clock.now },
        sleep: { _ in },
        observesSystemLifecycle: false,
        codeStore: store
      )
    }

    let first = makeModel()
    await first.requestDeviceCodeIfNeeded()
    XCTAssertEqual(first.deviceCode, "KP111")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // "Relaunch" two minutes later: same code, no request.
    clock.advance(by: 120)
    let second = makeModel()
    await second.requestDeviceCodeIfNeeded()
    XCTAssertEqual(second.deviceCode, "KP111")
    XCTAssertEqual(second.verificationURL, "kino.watch/device")
    XCTAssertFalse(second.isRefreshing)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // After it ran out: a new one.
    clock.advance(by: 200)
    let third = makeModel()
    await third.requestDeviceCodeIfNeeded()
    XCTAssertEqual(third.deviceCode, "KP222")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 2)
  }

  // MARK: - 0a. The activation page opens with the code in it

  func testActivateOpensThePageWithTheCode() async {
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [.success(deviceCode("KP111"))]
    var opened: [URL] = []
    let model = AuthModel(
      authService: authService,
      authState: AuthState(authService: authService, accessTokenService: AccessTokenServiceMock()),
      backgroundTaskManager: BackgroundTaskSpy(),
      feedbackHandler: FeedbackSpy(),
      sleep: { _ in },
      openURLHandler: { opened.append($0) },
      observesSystemLifecycle: false
    )
    await model.requestDeviceCodeIfNeeded()
    model.activate()

    XCTAssertEqual(opened.map(\.absoluteString), ["https://kino.watch/device?code=KP111"])
    XCTAssertEqual(model.shareURL, opened.first)
    // What the viewer reads and types stays short.
    XCTAssertEqual(model.verificationURL, "kino.watch/device")
  }

  func testOnlyTheKnownActivationPageGetsTheCode() {
    func link(_ page: String, _ code: String) -> String {
      AuthModel.activationPage(URL(string: page)!, code: code).absoluteString
    }
    XCTAssertEqual(link("https://kino.watch/device?lang=ru", "A+B&C"),
                   "https://kino.watch/device?lang=ru&code=A%2BB%26C")
    XCTAssertEqual(link("https://kino.watch/device?code=OLD", "NEW"), "https://kino.watch/device?code=NEW")
    for page in ["https://mirror.example/device", "https://kino.watch/other"] {
      XCTAssertEqual(link(page, "KP111"), page)
    }
    XCTAssertEqual(link("https://kino.watch/device", ""), "https://kino.watch/device")
  }

  // MARK: - 0b. Nothing is asked for while the screen is closed

  private func makeClosableModel(_ authService: ScriptedAuthService, clock: ControllableClock,
                                 sleeper: ManualPollSleeper) -> AuthModel {
    AuthModel(
      authService: authService,
      authState: AuthState(authService: authService, accessTokenService: AccessTokenServiceMock()),
      backgroundTaskManager: BackgroundTaskSpy(),
      feedbackHandler: FeedbackSpy(),
      now: { clock.now },
      sleep: { seconds in await sleeper.sleep(seconds) },
      observesSystemLifecycle: false
    )
  }

  private func deviceCode(_ code: String) -> VerificationResponse {
    VerificationResponse(code: "dev-\(code)", userCode: code,
                         verificationUri: "https://kino.watch/device", expiresIn: 300, interval: 5)
  }

  func testClosedScreenDoesNotPollItsCodeWhenTheAppComesBack() async {
    let clock = ControllableClock()
    let sleeper = ManualPollSleeper()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [.success(deviceCode("KP111"))]
    let model = makeClosableModel(authService, clock: clock, sleeper: sleeper)

    let screen = Task { await model.run() }
    await sleeper.waitForNextPollSleep()
    screen.cancel()
    await screen.value
    XCTAssertFalse(model.isRunLoopActive)

    for _ in 0..<3 {
      model.appDidEnterBackground()
      clock.advance(by: 30)
      await model.appDidBecomeActive()
    }
    XCTAssertEqual(authService.polledCodes, [])
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)
    XCTAssertFalse(model.isInBackground)
  }

  func testClosedScreenDoesNotAskForANewCodeAfterAFailedOne() async {
    let sleeper = ManualPollSleeper()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .failure(APIClientError.networkError(URLError(.timedOut))),
      .success(deviceCode("KP222"))
    ]
    let model = makeClosableModel(authService, clock: ControllableClock(), sleeper: sleeper)

    let screen = Task { await model.run() }
    while model.errorMessage == nil { await Task.yield() }
    screen.cancel()
    await screen.value

    model.appDidEnterBackground()
    await model.appDidBecomeActive()
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)
    XCTAssertEqual(model.deviceCode, "")
  }

  func testReopenedScreenStartsWithANewCodeAfterTheLastOneRanOut() async {
    let clock = ControllableClock()
    let sleeper = ManualPollSleeper()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [.success(deviceCode("KP111")), .success(deviceCode("KP222"))]
    let model = makeClosableModel(authService, clock: clock, sleeper: sleeper)

    let first = Task { await model.run() }
    await sleeper.waitForNextPollSleep()
    clock.advance(by: 300)
    XCTAssertTrue(model.checkExpiration())
    XCTAssertEqual(model.deviceCode, "KP111", "An open screen keeps its code and says it ran out")
    first.cancel()
    await first.value

    let second = Task { await model.run() }
    while model.deviceCode != "KP222" { await Task.yield() }
    XCTAssertFalse(model.isExpired)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 2)
    second.cancel()
    await second.value
  }

  // MARK: - 1. Preserving Active Code Across Background / Foreground

  func testUnexpiredDeviceCodeIsPreservedAcrossBackgroundAndForegroundTransitions() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-1",
        userCode: "KP777",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    authService.tokenResponses = [
      .failure(ScriptedAuthService.pendingError),
      .failure(ScriptedAuthService.pendingError)
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let bgSpy = BackgroundTaskSpy()
    let feedbackSpy = FeedbackSpy()

    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: bgSpy,
      feedbackHandler: feedbackSpy,
      now: { clock.now },
      sleep: { _ in },
      observesSystemLifecycle: false
    )

    await model.requestDeviceCodeIfNeeded()
    XCTAssertEqual(model.deviceCode, "KP777")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // User copies code and switches to Safari (background).
    model.copyCode()
    XCTAssertEqual(feedbackSpy.prepareCount, 1)

    model.handleDidEnterBackground()
    XCTAssertTrue(model.isInBackground)
    XCTAssertEqual(bgSpy.beginCount, 1)
    XCTAssertTrue(bgSpy.isRunning)

    // Even if a background socket aborts with URLError.networkConnectionLost while switching,
    // the active code must not be discarded or show a false error.
    authService.tokenResponses.insert(.failure(APIClientError.networkError(URLError(.networkConnectionLost))), at: 0)
    let bgPollOutcome = await model.pollOnce()
    XCTAssertEqual(bgPollOutcome, .pending)
    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(model.deviceCode, "KP777")

    // User spends 45 seconds in Safari and returns to the app.
    clock.advance(by: 45)
    await model.handleDidBecomeActive()

    XCTAssertFalse(model.isInBackground)
    XCTAssertFalse(bgSpy.isRunning)
    XCTAssertEqual(bgSpy.endCount, 1)
    XCTAssertEqual(model.deviceCode, "KP777", "Returning from Safari must never regenerate an unexpired code")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)
    XCTAssertEqual(authService.polledCodes, ["KP777", "KP777"])

    // Re-running requestDeviceCodeIfNeeded (e.g. if SwiftUI re-runs .task) also preserves the code.
    await model.requestDeviceCodeIfNeeded()
    XCTAssertEqual(model.deviceCode, "KP777")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)
  }

  // MARK: - 2. Immediate Foreground Poll & Completing Auth After Safari Approval

  func testImmediatePollOnForegroundReturnCompletesAuthorizationAndFiresHaptics() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-safari",
        userCode: "AB123",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    // First poll is pending; second poll (when user returns from Safari) succeeds!
    authService.tokenResponses = [
      .failure(ScriptedAuthService.pendingError),
      .success(())
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let bgSpy = BackgroundTaskSpy()
    let feedbackSpy = FeedbackSpy()

    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: bgSpy,
      feedbackHandler: feedbackSpy,
      now: { clock.now },
      sleep: { _ in },
      observesSystemLifecycle: false
    )

    await model.requestDeviceCodeIfNeeded()
    let firstPoll = await model.pollOnce()
    XCTAssertEqual(firstPoll, .pending)
    XCTAssertEqual(authState.phase, .signedOut)

    model.handleDidEnterBackground()
    clock.advance(by: 20)

    // User approved AB123 in Safari and switches back to KinoPub.
    await model.handleDidBecomeActive()

    XCTAssertEqual(authState.phase, .signedIn)
    XCTAssertTrue(authState.didActivateDevice)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)
    XCTAssertEqual(authService.polledCodes, ["AB123", "AB123"])
    XCTAssertEqual(feedbackSpy.authorizedEvents, [false], "Foreground completion fires haptics with inBackground == false")
    XCTAssertFalse(bgSpy.isRunning)
  }

  func testBackgroundPollSuccessNotifiesInBackgroundAndEndsBackgroundTask() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-bg",
        userCode: "BG999",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    authService.tokenResponses = [
      .success(())
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let bgSpy = BackgroundTaskSpy()
    let feedbackSpy = FeedbackSpy()

    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: bgSpy,
      feedbackHandler: feedbackSpy,
      now: { clock.now },
      sleep: { _ in },
      observesSystemLifecycle: false
    )

    await model.requestDeviceCodeIfNeeded()
    model.handleDidEnterBackground()
    XCTAssertTrue(bgSpy.isRunning)

    // Background poll tick runs while user is still in Safari and succeeds.
    let outcome = await model.pollOnce()
    XCTAssertEqual(outcome, .authorized)
    XCTAssertEqual(authState.phase, .signedIn)
    XCTAssertEqual(feedbackSpy.authorizedEvents, [true], "Background completion triggers local notification + haptics")
    XCTAssertFalse(bgSpy.isRunning)
  }

  // MARK: - 3. Expiration Handling After 5-Minute TTL

  func testCodeExpiresAfterFiveMinutesAndRequiresExplicitRefresh() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-first",
        userCode: "OLD11",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      )),
      .success(VerificationResponse(
        code: "dev-second",
        userCode: "NEW22",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: BackgroundTaskSpy(),
      feedbackHandler: FeedbackSpy(),
      now: { clock.now },
      sleep: { _ in },
      observesSystemLifecycle: false
    )

    await model.requestDeviceCodeIfNeeded()
    XCTAssertEqual(model.deviceCode, "OLD11")
    XCTAssertFalse(model.isExpired)

    // At 299 seconds, still valid.
    clock.advance(by: 299)
    XCTAssertFalse(model.checkExpiration())
    XCTAssertFalse(model.isExpired)

    // At 300 seconds, TTL has elapsed -> transitions to expired without silently replacing the code.
    clock.advance(by: 1)
    let outcome = await model.pollOnce()
    XCTAssertEqual(outcome, .expired)
    XCTAssertTrue(model.isExpired)
    XCTAssertEqual(model.deviceCode, "OLD11")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1, "Must not silently fetch a new code on expiration")

    // User taps "Get New Code".
    await model.requestNewCode()
    XCTAssertFalse(model.isExpired)
    XCTAssertEqual(model.deviceCode, "NEW22")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 2)
  }

  // MARK: - 4. Error Handling & Manual Retry

  func testNetworkErrorVsPendingVsExpiredAndManualRetry() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    // 1st device code fetch fails offline; 2nd succeeds.
    authService.deviceCodeResponses = [
      .failure(APIClientError.networkError(URLError(.notConnectedToInternet))),
      .success(VerificationResponse(
        code: "dev-retry",
        userCode: "RT555",
        verificationUri: "kino.pub/device",
        expiresIn: 300,
        interval: 5
      )),
      .success(VerificationResponse(
        code: "dev-after-expired",
        userCode: "EX888",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    authService.tokenResponses = [
      .failure(ScriptedAuthService.pendingError),
      .failure(ScriptedAuthService.slowDownError),
      .failure(APIClientError.httpStatus(502, data: nil)),
      .failure(ScriptedAuthService.expiredTokenError),
      .success(())
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: BackgroundTaskSpy(),
      feedbackHandler: FeedbackSpy(),
      now: { clock.now },
      sleep: { _ in },
      observesSystemLifecycle: false
    )

    // Initial code fetch fails with network error.
    await model.requestDeviceCodeIfNeeded()
    XCTAssertTrue(model.deviceCode.isEmpty)
    XCTAssertNotNil(model.errorMessage)
    XCTAssertFalse(model.isExpired)

    // User taps Retry -> fetches RT555 and clears errorMessage.
    await model.retry()
    XCTAssertEqual(model.deviceCode, "RT555")
    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(model.activationURL, URL(string: "https://kino.pub/device"))
    XCTAssertTrue(model.shareMessage.contains("RT555"))

    // 1st poll: authorization_pending -> no error, still waiting.
    let pendingOutcome = await model.pollOnce()
    XCTAssertEqual(pendingOutcome, .pending)
    XCTAssertNil(model.errorMessage)

    // 2nd poll: slow_down -> backs off interval from 5s to 10s, no error.
    let slowDownOutcome = await model.pollOnce()
    XCTAssertEqual(slowDownOutcome, .pending)
    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(model.currentPollInterval(), 10)

    // 3rd poll: HTTP 502 server error -> surfaces errorMessage, preserves RT555!
    let serverErrorOutcome = await model.pollOnce()
    if case .failed = serverErrorOutcome {
      // expected
    } else {
      XCTFail("Expected .failed outcome on HTTP 502, got \(serverErrorOutcome)")
    }
    XCTAssertNotNil(model.errorMessage)
    XCTAssertEqual(model.deviceCode, "RT555", "Server error during poll must not wipe the active device code")

    // 4th poll (via retry): server answers expired_token -> marks code expired.
    await model.retry()
    XCTAssertTrue(model.isExpired)
    XCTAssertNil(model.errorMessage)

    // 5th step: user requests a new code after expiration and next poll succeeds.
    await model.retry()
    XCTAssertFalse(model.isExpired)
    XCTAssertEqual(model.deviceCode, "EX888")
    let finalOutcome = await model.pollOnce()
    XCTAssertEqual(finalOutcome, .authorized)
    XCTAssertEqual(authState.phase, .signedIn)
  }

  func testSmartPollingIntervalScalesWithElapsedTimeAndResetsOnInteraction() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: BackgroundTaskSpy(),
      feedbackHandler: FeedbackSpy(),
      now: { clock.now },
      sleep: { _ in },
      observesSystemLifecycle: false
    )

    await model.requestDeviceCodeIfNeeded()
    XCTAssertEqual(model.currentPollInterval(), 5)

    // After 75s without interaction, scales to 15s.
    clock.advance(by: 75)
    XCTAssertEqual(model.currentPollInterval(), 15)

    // After 190s without interaction, scales to 25s.
    clock.advance(by: 115)
    XCTAssertEqual(model.currentPollInterval(), 25)

    // Copying the code resets the interaction clock -> back to 5s!
    model.copyCode()
    XCTAssertEqual(model.currentPollInterval(), 5)
  }

  // MARK: - 5. Shared iCloud Keychain Migration & Fallback

  func testKeychainStorageMigratesLocalTokenToSynchronizableStoreAndFallsBackGracefully() {
    let syncedStore = InMemoryKeychainStore()
    let localStore = InMemoryKeychainStore()
    let keychain = KeychainStorageImpl(synchronizableStore: syncedStore, localStore: localStore)

    let tokenKey = Key<AccessToken>(rawValue: "com.soda.kinopub.token.test")
    let legacyToken = AccessToken(accessToken: "legacy-access", refreshToken: "legacy-refresh", expiresIn: 3600)
    localStore.storage[tokenKey.rawValue] = try! JSONEncoder().encode(legacyToken)

    // Reading migrates the legacy local token into the synchronizable iCloud Keychain store
    // and removes the local duplicate.
    let migrated: AccessToken? = keychain.object(for: tokenKey)
    XCTAssertEqual(migrated, legacyToken)
    XCTAssertNotNil(syncedStore.storage[tokenKey.rawValue])
    XCTAssertNil(localStore.storage[tokenKey.rawValue])

    // If synchronizable Keychain is unavailable (e.g. unsigned test environment), writing
    // falls back to the local store without losing the token.
    syncedStore.shouldThrowOnWrite = true
    syncedStore.shouldThrowOnRead = true
    let fallbackToken = AccessToken(accessToken: "fallback-access", refreshToken: "fallback-refresh", expiresIn: 3600)
    keychain.setObject(fallbackToken, for: tokenKey)
    XCTAssertEqual(keychain.object(for: tokenKey), fallbackToken)
  }

  func testDeviceOnlyKeychainTakesOverLegacySyncedTokenOnceAndNeverWritesToICloud() {
    let syncedStore = InMemoryKeychainStore()
    let localStore = InMemoryKeychainStore()
    let keychain = KeychainStorageImpl(synchronizableStore: syncedStore, localStore: localStore, syncsAcrossDevices: false)
    let tokenKey = Key<AccessToken>(rawValue: "com.soda.kinopub.token.device-only")

    // A token an older build left in iCloud Keychain moves here once and leaves iCloud.
    let legacy = AccessToken(accessToken: "shared-access", refreshToken: "shared-refresh", expiresIn: 3600)
    syncedStore.storage[tokenKey.rawValue] = try! JSONEncoder().encode(legacy)
    XCTAssertEqual(keychain.object(for: tokenKey), legacy)
    XCTAssertNotNil(localStore.storage[tokenKey.rawValue])
    XCTAssertNil(syncedStore.storage[tokenKey.rawValue])

    // A new token is written on this device only.
    let fresh = AccessToken(accessToken: "own-access", refreshToken: "own-refresh", expiresIn: 3600)
    keychain.setObject(fresh, for: tokenKey)
    XCTAssertEqual(keychain.object(for: tokenKey), fresh)
    XCTAssertNil(syncedStore.storage[tokenKey.rawValue])
    XCTAssertEqual(syncedStore.setCallCount, 0)

    // A token another device puts in iCloud later is not picked up.
    syncedStore.storage[tokenKey.rawValue] = try! JSONEncoder().encode(legacy)
    XCTAssertEqual(keychain.object(for: tokenKey), fresh)
  }

  func testKeychainTellsALostWriteAndAMissingItemFromAnUnreadableOne() {
    let syncedStore = InMemoryKeychainStore()
    let localStore = InMemoryKeychainStore()
    let keychain = KeychainStorageImpl(synchronizableStore: syncedStore, localStore: localStore)
    let tokenKey = Key<AccessToken>(rawValue: "com.soda.kinopub.token.lost")
    let token = AccessToken(accessToken: "access", refreshToken: "refresh", expiresIn: 3600)

    XCTAssertTrue(keychain.isMissing(tokenKey))
    XCTAssertTrue(keychain.save(token, for: tokenKey))
    XCTAssertFalse(keychain.isMissing(tokenKey))

    // Neither store takes the value: the sign-in must hear about it.
    keychain.setObject(nil as AccessToken?, for: tokenKey)
    syncedStore.shouldThrowOnWrite = true
    localStore.shouldThrowOnWrite = true
    XCTAssertFalse(keychain.save(token, for: tokenKey))

    // A store that can't be read says nothing about the item.
    syncedStore.shouldThrowOnRead = true
    XCTAssertFalse(keychain.isMissing(tokenKey))
  }

  /// sakh.tv refusing is told apart from no connection and from its own breakage.
  @MainActor
  func testSakhTVSignInSaysWhatHappened() {
    let refused = SakhTVAccount.message(for: SakhTVAccount.HTTPError(status: 403))
    let broken = SakhTVAccount.message(for: SakhTVAccount.HTTPError(status: 502))
    let offline = SakhTVAccount.message(for: URLError(.notConnectedToInternet))
    XCTAssertEqual(refused, String(format: "Account_Error_Refused".localized, "sakh.tv", 403))
    XCTAssertEqual(broken, String(format: "Account_Error_HTTP".localized, "sakh.tv", 502))
    XCTAssertEqual(offline, String(format: "Account_Error_Network".localized, "sakh.tv"))
    XCTAssertTrue(refused.contains("403"))
  }

  /// A mistyped soap4.me login reads as one, never as the server's own «forbiden»
  /// (Sasha 2026-12-23); a block page or a broken site is not blamed on the password.
  @MainActor
  func testSoap4meSignInNeverShowsServerText() {
    typealias Failure = Soap4meAccount.SignInError
    XCTAssertEqual(Failure.refusal(status: 403, isAnswer: true), .wrongCredentials)
    XCTAssertEqual(Failure.refusal(status: 200, isAnswer: true), .wrongCredentials)
    XCTAssertEqual(Failure.refusal(status: 403, isAnswer: false), .http(403))
    XCTAssertEqual(Failure.refusal(status: 502, isAnswer: true), .http(502))
    XCTAssertEqual(Failure.wrongCredentials.localizedDescription, "Source_Soap4me_Error_Credentials".localized)
  }

  /// The Кинопаб sign-in screen says an unknown refusal in its own words.
  func testKinopubSignInNeverShowsServerText() throws {
    let raw = Data(#"{"error":"invalid_scope","error_description":"scope is wrong"}"#.utf8)
    let unknown = APIClientError.networkError(try JSONDecoder().decode(BackendError.self, from: raw))
    XCTAssertEqual(unknown.signInMessage, "Auth_Error_Refused".localized)
    let offline = APIClientError.networkError(URLError(.notConnectedToInternet))
    XCTAssertEqual(offline.signInMessage, offline.userFacingMessage)
  }

  /// Source sessions (soap4.me, Filmix, sakh.tv): signed in once, signed in everywhere.
  private func sourceSession(synced: InMemoryKeychainStore, old: InMemoryKeychainStore) -> SharedSourceSession<String> {
    let moved = MovedFlag()
    return SharedSourceSession(
      shared: KeychainStorageImpl(synchronizableStore: synced, localStore: InMemoryKeychainStore()),
      old: KeychainStorageImpl(synchronizableStore: InMemoryKeychainStore(), localStore: old,
                               syncsAcrossDevices: false),
      key: "session", adopt: { $0 + "+device" },
      isMoved: { moved.value }, markMoved: { moved.set() })
  }

  private final class MovedFlag: Sendable {
    private let state = Mutex(false)
    var value: Bool { state.withLock { $0 } }
    func set() { state.withLock { $0 = true } }
  }

  func testSourceSessionReachesOtherDevicesAndASignOutElsewhereHolds() {
    let synced = InMemoryKeychainStore(), oldLocal = InMemoryKeychainStore()
    oldLocal.storage["session"] = try! JSONEncoder().encode("token")
    let mac = sourceSession(synced: synced, old: oldLocal)
    let tv = sourceSession(synced: synced, old: InMemoryKeychainStore())
    XCTAssertNil(tv.value)
    XCTAssertEqual(mac.value, "token+device")
    XCTAssertEqual(tv.value, "token+device")
    // An older build on the same Mac keeps its sign-in.
    XCTAssertNotNil(oldLocal.storage["session"])

    tv.set(nil)
    XCTAssertNil(mac.value)
    // Signing out here ends it for the older build too.
    mac.set(nil)
    XCTAssertNil(oldLocal.storage["session"])
  }

  func testSourceSessionIsMovedAgainWhenTheKeychainRefusedIt() {
    let synced = InMemoryKeychainStore(), old = InMemoryKeychainStore()
    synced.shouldThrowOnRead = true
    synced.shouldThrowOnWrite = true
    old.storage["session"] = try! JSONEncoder().encode("token")
    let broken = InMemoryKeychainStore()
    broken.shouldThrowOnRead = true
    broken.shouldThrowOnWrite = true
    let moved = MovedFlag()
    let session = SharedSourceSession<String>(
      shared: KeychainStorageImpl(synchronizableStore: synced, localStore: broken),
      old: KeychainStorageImpl(synchronizableStore: InMemoryKeychainStore(), localStore: old,
                               syncsAcrossDevices: false),
      key: "session", isMoved: { moved.value }, markMoved: { moved.set() })
    XCTAssertEqual(session.value, "token")
    XCTAssertFalse(moved.value)
    synced.shouldThrowOnRead = false
    synced.shouldThrowOnWrite = false
    XCTAssertEqual(session.value, "token")
    XCTAssertTrue(moved.value)
    XCTAssertNotNil(synced.storage["session"])
  }

  // MARK: - 6. Tandem Token Refresh (Reload-Before-Refresh & Race Recovery)

  func testRefreshTokenAdoptsNewerKeychainTokenWithoutCallingOAuthEndpoint() async throws {
    let syncedStore = InMemoryKeychainStore()
    let localStore = InMemoryKeychainStore()
    let keychain = KeychainStorageImpl(synchronizableStore: syncedStore, localStore: localStore)
    let tokenService = AccessTokenServiceImpl(storage: keychain)

    let initialToken = AccessToken(accessToken: "access-1", refreshToken: "refresh-1", expiresIn: 3600)
    tokenService.set(token: initialToken)
    XCTAssertEqual(tokenService.token(), initialToken)

    // Simulate another Apple device (e.g. Apple TV) refreshing the token and syncing
    // the new token pair into iCloud Keychain.
    let syncedFromAppleTV = AccessToken(accessToken: "access-2", refreshToken: "refresh-2", expiresIn: 3600)
    keychain.setObject(syncedFromAppleTV, for: Key<AccessToken>.token)

    let sessionMock = StubURLSession()
    sessionMock.handler = { request in
      let response = HTTPURLResponse(
        url: request.url ?? URL(string: "https://api.example.com/oauth2/token")!,
        statusCode: 400,
        httpVersion: nil,
        headerFields: nil
      )!
      return (#"{"error":"invalid_grant"}"#.data(using: .utf8)!, response)
    }

    let apiClient = APIClient(baseUrl: "https://api.example.com", session: sessionMock)
    let config = StubConfiguration()
    let authService = AuthorizationServiceImpl(
      apiClient: apiClient,
      configuration: config,
      accessTokenService: tokenService
    )

    // Refreshing reloads Keychain first, sees refresh-2 != refresh-1, and adopts it without hitting network!
    try await authService.refreshToken()
    XCTAssertEqual(sessionMock.requestCount, 0)
    let active: AccessToken? = tokenService.token()
    XCTAssertEqual(active, syncedFromAppleTV)
    XCTAssertFalse(tokenService.isAccessTokenExpiring(within: 90))
  }

  func testRefreshTokenRecoversWhenAnotherDeviceUpdatesKeychainDuringInFlight400() async throws {
    let syncedStore = InMemoryKeychainStore()
    let localStore = InMemoryKeychainStore()
    let keychain = KeychainStorageImpl(synchronizableStore: syncedStore, localStore: localStore)
    let tokenService = AccessTokenServiceImpl(storage: keychain)

    let initialToken = AccessToken(accessToken: "access-1", refreshToken: "refresh-1", expiresIn: 60)
    tokenService.set(token: initialToken)

    let syncedMidFlight = AccessToken(accessToken: "access-2", refreshToken: "refresh-2", expiresIn: 3600)

    final class MidFlightSyncSession: URLSessionProtocol {
      let keychain: KeychainStorageImpl
      let syncedToken: AccessToken

      init(keychain: KeychainStorageImpl, syncedToken: AccessToken) {
        self.keychain = keychain
        self.syncedToken = syncedToken
      }

      func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        // While this device's refresh request is in flight with refresh-1, iCloud Keychain
        // delivers refresh-2 from another device, and the server rejects refresh-1 with 400.
        keychain.setObject(syncedToken, for: Key<AccessToken>.token)
        let response = HTTPURLResponse(
          url: request.url ?? URL(string: "https://api.example.com/oauth2/token")!,
          statusCode: 400,
          httpVersion: nil,
          headerFields: nil
        )!
        let body = #"{"error":"invalid_grant","error_description":"Token already rotated"}"#.data(using: .utf8)!
        return (body, response)
      }
    }

    let apiClient = APIClient(
      baseUrl: "https://api.example.com",
      session: MidFlightSyncSession(keychain: keychain, syncedToken: syncedMidFlight)
    )
    let config = StubConfiguration()
    let authService = AuthorizationServiceImpl(
      apiClient: apiClient,
      configuration: config,
      accessTokenService: tokenService
    )
    let authState = AuthState(authService: authService, accessTokenService: tokenService)

    let recovered = await authState.recoverFromUnauthorized()
    XCTAssertTrue(recovered, "Should adopt the mid-flight synced token and recover instead of logging out")
    XCTAssertEqual(authState.phase, AuthPhase.signedIn)
    XCTAssertEqual(tokenService.token(), syncedMidFlight)
  }

  // MARK: - 7. Universal Apple Client Capabilities (4K + HDR + HEVC + SSL)

  func testUniversalDeviceCapabilitiesAlwaysKeepMaximumPlaybackProfile() {
    var downgradedSettings = DeviceSettings(
      supportSsl: false,
      supportHevc: false,
      supportHdr: false,
      support4k: false,
      mixedPlaylist: false,
      streamingType: 4,
      serverLocation: 1
    )

    let didChange = DeviceCapabilities.applyUniversalProfile(to: &downgradedSettings)
    XCTAssertTrue(didChange)
    XCTAssertTrue(downgradedSettings.support4k)
    XCTAssertTrue(downgradedSettings.supportHdr)
    XCTAssertTrue(downgradedSettings.supportHevc)
    XCTAssertTrue(downgradedSettings.supportSsl)
    XCTAssertTrue(downgradedSettings.mixedPlaylist)

    // Applying again when already at maximum capabilities is a no-op.
    XCTAssertFalse(DeviceCapabilities.applyUniversalProfile(to: &downgradedSettings))

    let request = UpdateDeviceSettingsRequest(id: 42, settings: downgradedSettings)
    XCTAssertEqual(request.parameters?["support4k"] as? Int, 1)
    XCTAssertEqual(request.parameters?["supportHdr"] as? Int, 1)
    XCTAssertEqual(request.parameters?["supportHevc"] as? Int, 1)
    XCTAssertEqual(request.parameters?["supportSsl"] as? Int, 1)
    XCTAssertEqual(request.parameters?["mixedPlaylist"] as? Int, 1)
  }

  // MARK: - 7b. device/unlink on sign-out

  func testDeviceUnlinkPostsBearerAndSwallowsOfflineErrors() async {
    let session = RecordingURLSession()
    session.handler = { request in
      throw URLError(.notConnectedToInternet)
    }
    let keychain = KeychainStorageImpl(synchronizableStore: InMemoryKeychainStore(),
                                       localStore: InMemoryKeychainStore())
    let tokenService = AccessTokenServiceImpl(storage: keychain)
    let authService = AuthorizationServiceImpl(
      apiClient: APIClient(baseUrl: "https://api.example.com", session: session),
      configuration: StubConfiguration(),
      accessTokenService: tokenService
    )

    await authService.scheduleDeviceUnlink(accessToken: "tok-keep").value
    XCTAssertEqual(session.requestCount, 1)
    XCTAssertEqual(session.lastRequest?.url?.path, "/v1/device/unlink")
    XCTAssertEqual(session.lastRequest?.httpMethod, "POST")
    XCTAssertEqual(session.lastRequest?.value(forHTTPHeaderField: "Authorization"), "Bearer tok-keep")
  }

  func testLogoutClearsTheTokenWithoutWaitingForUnlink() async {
    let session = RecordingURLSession()
    session.handler = { request in
      // Far longer than a busy CI Mac takes to sign out (1.2 s, 2026-12-24).
      try await Task.sleep(for: .seconds(20))
      let response = HTTPURLResponse(
        url: request.url ?? URL(string: "https://api.example.com/v1/device/unlink")!,
        statusCode: 200, httpVersion: nil, headerFields: nil
      )!
      return (#"{"status":200}"#.data(using: .utf8)!, response)
    }
    let keychain = KeychainStorageImpl(synchronizableStore: InMemoryKeychainStore(),
                                       localStore: InMemoryKeychainStore())
    let tokenService = AccessTokenServiceImpl(storage: keychain)
    tokenService.set(token: AccessToken(accessToken: "access-live", refreshToken: "refresh-live",
                                        expiresIn: 3600))
    let authService = AuthorizationServiceImpl(
      apiClient: APIClient(baseUrl: "https://api.example.com", session: session),
      configuration: StubConfiguration(),
      accessTokenService: tokenService
    )

    let started = Date()
    authService.logout(userInitiated: false)
    XCTAssertLessThan(Date().timeIntervalSince(started), 10,
                      "local sign-out must not wait for device/unlink")
    let cleared: AccessToken? = tokenService.token()
    XCTAssertNil(cleared)
  }

    func testLogoutSchedulesUnlinkWithTheTokenItIsAboutToClear() async throws {
    let session = RecordingURLSession()
    session.handler = { request in
      let response = HTTPURLResponse(
        url: request.url ?? URL(string: "https://api.example.com/v1/device/unlink")!,
        statusCode: 200, httpVersion: nil, headerFields: nil
      )!
      return (#"{"status":200}"#.data(using: .utf8)!, response)
    }
    let keychain = KeychainStorageImpl(synchronizableStore: InMemoryKeychainStore(),
                                       localStore: InMemoryKeychainStore())
    let tokenService = AccessTokenServiceImpl(storage: keychain)
    tokenService.set(token: AccessToken(accessToken: "access-live", refreshToken: "refresh-live",
                                        expiresIn: 3600))
    let authService = AuthorizationServiceImpl(
      apiClient: APIClient(baseUrl: "https://api.example.com", session: session),
      configuration: StubConfiguration(),
      accessTokenService: tokenService
    )

    authService.logout(userInitiated: true)
    let cleared: AccessToken? = tokenService.token()
    XCTAssertNil(cleared)

    for _ in 0..<50 where session.requestCount == 0 {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(session.lastRequest?.url?.path, "/v1/device/unlink")
    XCTAssertEqual(session.lastRequest?.value(forHTTPHeaderField: "Authorization"),
                   "Bearer access-live")
  }

  // MARK: - 8. End-to-End Human Journey Scenarios

  /// Human Scenario A (Fast Safari activation in background < 30s):
  /// User opens app -> `run()` fetches code `ABCD` -> user taps "Activate" (copies code & opens Safari) ->
  /// app enters background (`handleDidEnterBackground`) -> first background poll drops with
  /// `URLError(.networkConnectionLost)` during app switch -> background task keeps `run()` alive ->
  /// user submits `ABCD` in Safari at t=15s -> next background poll tick receives token while still in
  /// background -> local notification + success haptic fire -> `ABCD` was never regenerated.
  func testHumanScenarioA_FastSafariActivationCompletesInBackgroundWhileInSafari() async {
    let clock = ControllableClock()
    let sleeper = ManualPollSleeper()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-human-a",
        userCode: "ABCD",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    authService.tokenResponses = [
      // Tick 1 (t=5s, right as user switches to Safari): socket aborts in background
      .failure(APIClientError.networkError(URLError(.networkConnectionLost))),
      // Tick 2 (t=10s, user is typing code in Safari): still authorization_pending
      .failure(ScriptedAuthService.pendingError),
      // Tick 3 (t=15s, user submitted code in Safari): backend returns token!
      .success(())
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let bgSpy = BackgroundTaskSpy()
    let feedbackSpy = FeedbackSpy()
    var openedURLs: [URL] = []

    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: bgSpy,
      feedbackHandler: feedbackSpy,
      now: { clock.now },
      sleep: { seconds in await sleeper.sleep(seconds) },
      openURLHandler: { url in openedURLs.append(url) },
      observesSystemLifecycle: false
    )

    // 1. AuthView mounts and starts `.task { await model.run() }`.
    let runTask = Task { await model.run() }
    await sleeper.waitForNextPollSleep()
    XCTAssertEqual(model.deviceCode, "ABCD")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // 2. User taps "Activate" -> copies code to clipboard and opens https://kino.pub/device in Safari.
    model.activate()
    XCTAssertEqual(openedURLs, [URL(string: "https://kino.pub/device")!])
    XCTAssertGreaterThanOrEqual(feedbackSpy.prepareCount, 1)

    // 3. App moves to background as Safari comes to foreground.
    model.handleDidEnterBackground()
    XCTAssertTrue(model.isInBackground)
    XCTAssertTrue(bgSpy.isRunning)
    XCTAssertEqual(bgSpy.beginCount, 1)

    // 4. At t=5s, first background poll tick fires and fails with URLError.networkConnectionLost.
    clock.advance(by: 5)
    await sleeper.triggerNextPollTick()
    await sleeper.waitForNextPollSleep()
    XCTAssertEqual(model.deviceCode, "ABCD", "Socket drop during app switch must not reset code")
    XCTAssertNil(model.errorMessage)
    XCTAssertEqual(authState.phase, .signedOut)

    // 5. At t=10s, user is still typing in Safari -> authorization_pending.
    clock.advance(by: 5)
    await sleeper.triggerNextPollTick()
    await sleeper.waitForNextPollSleep()
    XCTAssertEqual(authState.phase, .signedOut)

    // 6. At t=15s, user submits ABCD in Safari -> background poll tick succeeds while still in background!
    clock.advance(by: 5)
    await sleeper.triggerNextPollTick()
    await runTask.value

    XCTAssertEqual(authState.phase, .signedIn)
    XCTAssertTrue(authState.didActivateDevice)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1, "Never generated a second code")
    XCTAssertEqual(authService.polledCodes, ["ABCD", "ABCD", "ABCD"])
    XCTAssertEqual(feedbackSpy.authorizedEvents, [true], "Fired background notification + success haptic")
    XCTAssertFalse(bgSpy.isRunning, "Ended background task upon completion")
  }

  /// Human Scenario B (Slow Safari activation > 30s after iOS kills background task):
  /// User sees code `ABCD`, taps "Activate" -> app enters background -> after 30s iOS invokes the
  /// `beginBackgroundTask` expiration handler (polling pauses in background) -> user finishes 2FA/login
  /// in Safari at t=90s and switches back to KinoPub (`handleDidBecomeActive` + `.task` re-entry) ->
  /// app keeps the exact same code `ABCD` (never calls `fetchDeviceCode` a second time!), immediately
  /// fires a poll on foreground entry without waiting 15–25s, gets the token, and logs in.
  func testHumanScenarioB_SlowSafariActivationAfterBackgroundTaskExpiresCompletesImmediatelyOnReturn() async {
    let clock = ControllableClock()
    let sleeper = ManualPollSleeper()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-human-b",
        userCode: "ABCD",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    authService.tokenResponses = [
      // Background poll at t=5s while user is logging in to kino.pub in Safari
      .failure(ScriptedAuthService.pendingError),
      // Foreground poll at t=90s when user returns from Safari after completing 2FA + code entry
      .success(())
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let bgSpy = BackgroundTaskSpy()
    let feedbackSpy = FeedbackSpy()
    var openedURLs: [URL] = []

    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: bgSpy,
      feedbackHandler: feedbackSpy,
      now: { clock.now },
      sleep: { seconds in await sleeper.sleep(seconds) },
      openURLHandler: { url in openedURLs.append(url) },
      observesSystemLifecycle: false
    )

    // 1. Start AuthView's `.task { await model.run() }`.
    let runTask = Task { await model.run() }
    await sleeper.waitForNextPollSleep()
    XCTAssertEqual(model.deviceCode, "ABCD")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // 2. User taps "Activate" and switches to Safari.
    model.activate()
    XCTAssertEqual(openedURLs.count, 1)
    model.handleDidEnterBackground()
    XCTAssertTrue(bgSpy.isRunning)

    // 3. One background poll happens at t=5s (still pending), then enters next poll sleep.
    clock.advance(by: 5)
    await sleeper.triggerNextPollTick()
    await sleeper.waitForNextPollSleep()
    XCTAssertEqual(authService.polledCodes, ["ABCD"])

    // 4. At t=30s, iOS expires the background task (`beginBackgroundTask` expiration handler fires).
    clock.advance(by: 25)
    bgSpy.simulateExpiration()
    // Long enough for the run loop to park until something changes: the sign-in below has
    // to wake it, or `run()` never returns.
    for _ in 0..<100 { await Task.yield() }
    XCTAssertFalse(bgSpy.isRunning, "Background task ended when iOS expiration handler fired")
    XCTAssertEqual(authService.polledCodes.count, 1, "Polling paused after background task expired")

    // 5. User takes until t=90s in Safari (logging in / 2FA / pasting ABCD), then returns to KinoPub.
    // Simulate both SwiftUI re-firing `.task` and `scenePhase == .active` (`handleDidBecomeActive`).
    clock.advance(by: 60)
    await model.requestDeviceCodeIfNeeded()
    XCTAssertEqual(model.deviceCode, "ABCD", "Code ABCD must still be alive at t=90s (210s remaining)")
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1, "Must NEVER regenerate code on foreground return!")

    await model.handleDidBecomeActive()
    let runReturned = expectation(description: "run() returns once signed in")
    Task {
      await runTask.value
      runReturned.fulfill()
    }
    await fulfillment(of: [runReturned], timeout: 5)

    // 6. Immediately polled on foreground entry without waiting for a timer tick, and signed in!
    XCTAssertEqual(authState.phase, .signedIn)
    XCTAssertTrue(authState.didActivateDevice)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)
    XCTAssertEqual(authService.polledCodes, ["ABCD", "ABCD"])
    XCTAssertEqual(feedbackSpy.authorizedEvents, [false], "Foreground completion fired success haptic")
  }

  /// Human Scenario C (User goes to Safari, comes back before finishing, copies again, goes back to Safari):
  /// Multiple background/foreground bounces within the 5-minute window never reset the code, and
  /// user actions (copy/activate/foreground) reset the fast 5s polling cadence.
  func testHumanScenarioC_MultipleSafariBouncesPreserveCodeAndKeepFastPollingCadence() async {
    let clock = ControllableClock()
    let authService = ScriptedAuthService()
    authService.deviceCodeResponses = [
      .success(VerificationResponse(
        code: "dev-human-c",
        userCode: "ABCD",
        verificationUri: "https://kino.pub/device",
        expiresIn: 300,
        interval: 5
      ))
    ]
    authService.tokenResponses = [
      .failure(ScriptedAuthService.pendingError), // Bounce 1 return (t=40s)
      .failure(ScriptedAuthService.pendingError), // Bounce 2 return (t=130s)
      .success(())                                // Bounce 3 return (t=175s)
    ]

    let authState = AuthState(authService: authService, accessTokenService: AccessTokenServiceMock())
    let bgSpy = BackgroundTaskSpy()
    let feedbackSpy = FeedbackSpy()

    let model = AuthModel(
      authService: authService,
      authState: authState,
      backgroundTaskManager: bgSpy,
      feedbackHandler: feedbackSpy,
      now: { clock.now },
      sleep: { _ in },
      openURLHandler: { _ in },
      observesSystemLifecycle: false
    )

    await model.requestDeviceCodeIfNeeded()
    XCTAssertEqual(model.deviceCode, "ABCD")

    // Bounce 1: User taps Activate, goes to Safari for 40s, comes back to check code because clipboard was overwritten.
    model.activate()
    model.handleDidEnterBackground()
    clock.advance(by: 40)
    await model.handleDidBecomeActive()
    XCTAssertEqual(model.deviceCode, "ABCD")
    XCTAssertEqual(authState.phase, .signedOut)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // User waits 90s on the screen (polling interval scales to 15s), then taps the code to copy it again.
    clock.advance(by: 90)
    XCTAssertEqual(model.currentPollInterval(), 15)
    model.copyCode()
    XCTAssertEqual(model.currentPollInterval(), 5, "Copying code resets polling interval back to fast 5s")

    // Bounce 2: User switches back to Safari for 20s, returns before hitting submit.
    model.handleDidEnterBackground()
    clock.advance(by: 20)
    await model.handleDidBecomeActive()
    XCTAssertEqual(model.deviceCode, "ABCD")
    XCTAssertEqual(authState.phase, .signedOut)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1)

    // Bounce 3: User switches to Safari again, hits submit at t=175s, and returns to KinoPub.
    model.handleDidEnterBackground()
    clock.advance(by: 25)
    await model.handleDidBecomeActive()

    XCTAssertEqual(authState.phase, .signedIn)
    XCTAssertEqual(authService.fetchDeviceCodeCallCount, 1, "Same ABCD code across 3 Safari bounces!")
    XCTAssertEqual(authService.polledCodes, ["ABCD", "ABCD", "ABCD"])
    XCTAssertEqual(feedbackSpy.authorizedEvents, [false])
  }

  // MARK: - Кинопаб not answering, session expired

  /// A session in the Keychain, until it is cleared.
  private final class StoredTokenService: AccessTokenService {
    private let stored = Mutex<AccessToken?>(AccessToken(accessToken: "a", refreshToken: "r", expiresIn: 0))
    var accessTokenExpiresAt: Date? { nil }
    func set<T>(token: T) where T: Token { stored.withLock { $0 = token as? AccessToken } }
    func token<T>() -> T? where T: Token { stored.withLock { $0 as? T } }
    func reloadFromKeychain() -> (token: AccessToken?, didChangeExternally: Bool) { (stored.withLock { $0 }, false) }
    func clear() { stored.withLock { $0 = nil } }
    func clear(userInitiated: Bool) { clear() }
    func isAccessTokenExpiring(within interval: TimeInterval) -> Bool { true }
  }

  func testARenewalThatFailsMakesKinopubOutUntilOneGetsThrough() async {
    let authService = ScriptedAuthService()
    let tokens = StoredTokenService()
    authService.refreshHandler = { throw APIClientError.networkError(URLError(.cannotConnectToHost)) }
    let authState = AuthState(authService: authService, accessTokenService: tokens,
                              hosts: APIHostPool(defaults: .suite("AuthStateOut"), storageKey: "test"))
    authState.markSignedIn()
    XCTAssertTrue(authState.usesKinopub)

    _ = await authState.recoverFromUnauthorized()
    XCTAssertEqual(authState.phase, .signedIn, "a dead host does not end the session")
    XCTAssertTrue(authState.isKinopubOut)
    XCTAssertFalse(authState.usesKinopub)

    authService.refreshHandler = nil
    _ = await authState.recoverFromUnauthorized()
    XCTAssertFalse(authState.isKinopubOut)
    XCTAssertTrue(authState.usesKinopub)
  }

  func testARefusedRenewalSaysTheSessionExpired() async {
    let authService = ScriptedAuthService()
    let tokens = StoredTokenService()
    authService.refreshHandler = {
      // As the real service does with a token Кинопаб refuses.
      tokens.clear()
      throw ScriptedAuthService.invalidGrantError
    }
    let authState = AuthState(authService: authService, accessTokenService: tokens)
    authState.markSignedIn()
    XCTAssertFalse(authState.sessionExpired)

    _ = await authState.recoverFromUnauthorized()
    XCTAssertEqual(authState.phase, .signedOut)
    XCTAssertTrue(authState.sessionExpired)

    authState.markSignedIn()
    XCTAssertFalse(authState.sessionExpired)
  }

  /// A renewal that timed out may have reached Кинопаб: the refusal after it gets one more try.
  func testARefusalRightAfterATimeoutKeepsTheSessionOnce() async {
    let authService = ScriptedAuthService()
    let tokens = StoredTokenService()
    authService.refreshHandler = { throw APIClientError.networkError(URLError(.timedOut)) }
    let authState = AuthState(authService: authService, accessTokenService: tokens)
    authState.markSignedIn()
    _ = await authState.recoverFromUnauthorized()

    authService.refreshHandler = { throw ScriptedAuthService.invalidGrantError }
    _ = await authState.recoverFromUnauthorized()
    XCTAssertEqual(authState.phase, .signedIn)

    authService.refreshHandler = {
      tokens.clear()
      throw ScriptedAuthService.invalidGrantError
    }
    _ = await authState.recoverFromUnauthorized()
    XCTAssertEqual(authState.phase, .signedOut)
  }
}
