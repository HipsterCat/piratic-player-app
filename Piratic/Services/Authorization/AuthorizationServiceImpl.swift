import Foundation
import KinoPubBackend
import PiraticKit

final class AuthorizationServiceImpl: AuthorizationService, Sendable {
  
  private let apiClient: APIClient
  private let configuration: Configuration
  private let accessTokenService: AccessTokenService
  /// A test copy. It gets no session: the code of a sign-in under way is kept in preferences it
  /// shares with the viewer's app. Were it to have one, it must not renew or unlink it, nor clear the lists and caches it shares with the viewer's app.
  private let isHeld: Bool

  struct HeldError: Error {}

  /// Two apps on one Mac (the installed one and one run from Xcode) share the session in the
  /// Keychain. Renewed by both at once, Кинопаб ends one of the two new ones, and the Keychain
  /// may be left with that one (2027-01-01). Nil on the other devices: one app, its own session.
  private let renewalLock: ProcessLock?
  private let renewalWait: Swift.Duration

  static let sharedRenewalLock: ProcessLock? = {
#if os(macOS)
    ProcessLock(name: "session-renewal.lock", appID: "com.soda.kinopub")
#else
    nil
#endif
  }()

  /// Another app on this Mac is still renewing the session, and the token here is still good.
  struct RenewalBusyError: Error {}

  init(apiClient: APIClient, configuration: Configuration, accessTokenService: AccessTokenService,
       isHeld: Bool = BackgroundCopy.isOn,
       renewalLock: ProcessLock? = AuthorizationServiceImpl.sharedRenewalLock,
       renewalWait: Swift.Duration = .seconds(20)) {
    self.renewalLock = renewalLock
    self.renewalWait = renewalWait
    self.isHeld = isHeld
    self.apiClient = apiClient
    self.configuration = configuration
    self.accessTokenService = accessTokenService
  }

  func fetchDeviceCode() async throws -> VerificationResponse {
    if isHeld { throw HeldError() }
    let request = DeviceCodeRequest(grantType: .deviceCode, clientID: configuration.clientID, clientSecret: configuration.clientSecret)
    return try await apiClient.performRequest(with: request, decodingType: VerificationResponse.self)
  }

  func fetchToken(by verification: VerificationResponse) async throws {
    if isHeld { throw HeldError() }
    let request = DeviceCodeRequest(grantType: .deviceToken, clientID: configuration.clientID, clientSecret: configuration.clientSecret, code: verification.code)
    let token = try await apiClient.performRequest(with: request, decodingType: AccessToken.self)
    accessTokenService.set(token: token)
  }

  func refreshToken() async throws {
    // Thrown, not skipped: a skipped one reads as renewed and is asked for again at once.
    if isHeld { throw HeldError() }
    // Held until the new token is in the Keychain: whoever waited finds it there just below.
    let renewal = await renewalLock?.acquire(timeout: renewalWait)
    defer { if case .held(let hold) = renewal { hold.release() } }
    // Re-read Keychain before hitting `/oauth2/token`: if another Apple device already
    // refreshed the token in iCloud Keychain, adopt the synced token instead of sending
    // a stale `refresh_token` that kino.pub has already retired.
    let preflight = accessTokenService.reloadFromKeychain()
    guard let token = preflight.token else {
      recordDevSession("refresh skipped: no token in keychain")
      return
    }
    if preflight.didChangeExternally {
      recordDevSession("refresh skipped: adopted a token synced into keychain", token)
      return
    }

    // Waited in vain: only a token that is no good any more is worth the risk of two at once.
    if case .busy = renewal, !accessTokenService.isAccessTokenExpiring(within: 0) {
      recordDevSession("refresh put off: another app on this Mac is renewing", token)
      throw RenewalBusyError()
    }

    let request = RefreshTokenRequest(clientID: configuration.clientID,
                                      clientSecret: configuration.clientSecret,
                                      refreshToken: token.refreshToken)
    recordDevSession("refresh start", token)
    do {
      let newToken = try await apiClient.performRequest(with: request, decodingType: AccessToken.self)
      recordDevSession("refresh ok, new", newToken)
      accessTokenService.set(token: newToken)
    } catch {
      recordDevSession("refresh failed: \(Self.describeRefreshFailure(error))", token)
      // If another device rotated the refresh token while our request was in flight (or
      // iCloud Keychain finished syncing right after we started), adopt the newer
      // Keychain token instead of treating the 400 as a dead session.
      let postFailure = accessTokenService.reloadFromKeychain()
      if let synced = postFailure.token,
         (synced.refreshToken != token.refreshToken || synced.accessToken != token.accessToken) {
        recordDevSession("refresh failure absorbed: keychain has a newer token", synced)
        return
      }
#if DEBUG && (targetEnvironment(simulator) || os(macOS))
      // kino.pub rotates refresh tokens: refreshing invalidates the token that was used.
      // Debug builds share one session file, so a second build refreshing a minute later
      // presents a token the backend already retired and gets a 400 — even though the
      // session is perfectly alive under the *new* token. Adopt whatever the shared file
      // holds now before treating this as a dead session.
      if let shared = DevSessionMirror.load(), shared.refreshToken != token.refreshToken {
        DevSessionMirror.record("refresh failure absorbed: adopting the shared file", shared)
        accessTokenService.set(token: shared)
        return
      }
      // Only kino.pub's own rejection of the refresh token ends the session. A 502 or a
      // timeout is not one: AuthState keeps the session and retries.
      let rejected = (error as? APIClientError)?.isFatalAuthError == true
      // UI-test and fixture runs leave the file alone: they are not the session's owner,
      // and a run against a dead session must not decide for every other build.
      let arguments = ProcessInfo.processInfo.arguments
      let isTestRun = arguments.contains("-ui-testing")
        || arguments.contains { $0.hasPrefix("-PIRATIC") && $0.hasSuffix("Fixture") }
      if rejected, !isTestRun,
         let shared = DevSessionMirror.load(), shared.refreshToken == token.refreshToken {
        // The shared file holds the very token kino.pub just refused, so it is dead for
        // every debug build. Kept, it re-seeded the Keychain the moment logout cleared
        // it, and each content 401 refreshed with it again — an endless 401 loop on the
        // title page instead of the activation screen (2026-11-08).
        DevSessionMirror.delete(reason: "refresh token rejected by kino.pub")
      }
#endif
      if (error as? APIClientError)?.isFatalAuthError == true {
        recordDevSession("refresh failed for good: session is over", token)
      } else {
        recordDevSession("refresh failed, transient: session kept", token)
      }
      throw error
    }
  }

  /// The refresh error with kino.pub's OAuth code, not `BackendError error 1`.
  private static func describeRefreshFailure(_ error: Error) -> String {
    guard let apiError = error as? APIClientError else { return "\(error)" }
    if case .networkError(let inner) = apiError, let backend = inner as? BackendError {
      let status = backend.status > 0 ? "HTTP \(backend.status) " : ""
      return "\(status)\(backend.errorCode.rawValue)\(backend.errorDescription.map { " (\($0))" } ?? "")"
    }
    return apiError.description
  }

  /// Debug builds only: a line in the shared dev-session log (`DevSessionMirror.record`).
  private func recordDevSession(_ event: String, _ token: AccessToken? = nil) {
#if DEBUG && (targetEnvironment(simulator) || os(macOS))
    DevSessionMirror.record(event, token)
#endif
  }

  @MainActor
  func logout() {
    logout(userInitiated: true)
  }

  @MainActor
  func logout(userInitiated: Bool) {
    // Capture the token first: `device/unlink` must still authenticate after we
    // wipe Keychain. Fire-and-forget so a dead network never holds local sign-out.
    // Only the viewer's own sign-out unlinks the device: a session refused here may be alive in
    // another app on this Mac, or about to be replaced by the one it renewed.
    if userInitiated, let token: AccessToken = accessTokenService.token() {
      scheduleDeviceUnlink(accessToken: token.accessToken)
    }
    accessTokenService.clear(userInitiated: userInitiated)
    if isHeld { return }
    // The device record belonged to the account we just left — the next activation has
    // to register its identity and streaming profile from scratch.
    DeviceProfileRegistry.reset()
    // While the lists are still here: the sign-out below empties them.
    KinoPubKeptLibrary.shared.noteLeaving()
    // Intentional sign-out drops personal data immediately. A ban / refused grant only
    // clears credentials here so the same person can re-auth without losing bookmarks
    // and continue-watching; a *different* account triggers `clearPersonalSessionData`
    // after device-code success.
    if userInitiated {
      clearPersonalSessionData(signedOut: true)
    } else {
      SharedContentRequests.shared.clearSession()
    }
    // History, follows and bookmarks the switches in Кинопаб's settings keep go to the
    // guest lists — after a ban too, when nothing can be asked any more.
    KinoPubKeptLibrary.shared.accountLeft(userInitiated: userInitiated)
    // Do NOT clear ResponseCache — we only cache immutable reference lists
    // (genres/countries). Those never change per account on kino.pub.
  }

  /// Best-effort `POST /v1/device/unlink` for the token that is about to die.
  /// Tests await the returned task; sign-out itself never does.
  @discardableResult
  func scheduleDeviceUnlink(accessToken: String) -> Task<Void, Never> {
    if isHeld { return Task {} }
    let client = apiClient
    return Task.detached(priority: .utility) {
      _ = try? await client.performRequest(
        with: UnlinkDeviceRequest(accessToken: accessToken),
        decodingType: EmptyResponseData.self
      )
    }
  }

  /// Synchronous on purpose: a deferred clear ran *after* the caller had already saved
  /// the new account's profile (`AuthState.reconcileAccountAfterInteractiveSignIn`) and
  /// wiped it, and for a turn the previous account's rows were still served.
  @MainActor
  func clearPersonalSessionData() {
    clearPersonalSessionData(signedOut: false)
  }

  /// `signedOut`, not an account switch: a sign-out with Кинопаб's «История» switch on leaves this
  /// device's own plays (resume points) for the guest «История». An account switch drops
  /// them: they would draw in the next account's «Продолжить».
  @MainActor
  func clearPersonalSessionData(signedOut: Bool) {
    if isHeld { return }
    AutomaticDownloadExclusions.shared.clear()
    BookmarkMembershipStore.shared.clear()
    TitlePageFactsStore.shared.clear()
    TitlePageMemory.shared.clear()
    AppContext.shared.libraryState.clear()
    DownloadWatched.accountItems = [:]
    if !(signedOut && KeepAfterSignOut.history.isOn()) {
      AppContext.shared.localProgressStore.clearAll()
      RecentTitles.shared.clear()
    }
    BookmarkFoldersStore.shared.clear()
    AppContext.shared.contentStore.clearPersonalAccountData(signedOut: signedOut)
    UserProfileStore.shared.clear()
    MediaLinksResolver.shared.clear()
    DeviceSettingsCache.clear()
    // Spotlight and Siri Suggestions held this account's titles.
    TitleSpotlightIndex.shared.clear()
    TitleIntentDonation.forgetAll()
#if os(tvOS)
    // The shelf showed this account's titles; signed out, it is the static image again.
    TopShelfPublisher.clear()
#elseif os(iOS) || os(macOS)
    WidgetPublisher.clear()
#endif
  }

}
