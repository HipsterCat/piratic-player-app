//
//  TrackerAccounts.swift
//  Piratic
//
//  The viewer's Simkl and Shikimori accounts: a code on screen, sign-in on a phone, the
//  token in the Keychain (Sasha, 2026-11-29). Same screen as Trakt and Plex
//  (`AccountSignInView`).
//
//  Simkl: its OAuth 2.0 device flow (`POST api.simkl.com/oauth2/device`, the viewer enters
//  the code at simkl.com/pin or scans the QR, `POST /oauth2/token` is polled). The app is
//  registered as "TV, devices & command line": the Client ID alone, public by design
//  (`SimklClientID` in Info.plist). Access tokens last 7 days, refresh tokens 180. The
//  older /oauth/pin refuses this client id (measured on Sasha's Mac, 2026-11-29).
//
//  Shikimori: no device code of its own, and its token call needs the app secret, so our
//  worker plays that part (workers/tmdb-proxy/src/shikimoriauth.js): it hands out a code
//  and a link, takes Shikimori's redirect, and the app polls it for the tokens. Access
//  tokens last a day; the worker renews them. Every Shikimori call says `User-Agent: Piratic`.
//
//  WeTrakr (device flow) and AniList (worker PIN, like Shikimori) since 2026-12-18.
//
//  `TrackerSync` (TrackerSync.swift) marks a finished film or episode on each, the moment the player
//  reports it finished to kino.pub, through `TrackerOutbox` (kept on disk, retried);
//  `TrackerScrobbler` tells Trakt, WeTrakr and MyShows (`MyShowsAccount`) what plays as it
//  happens.
//

import CoreModels
import Foundation
import Observation
import OSLog
import PiraticKit
import PiraticLogging
import PiraticMetadata
import Trackers

private struct TrackerToken: Codable, Sendable {
  var accessToken: String
  var refreshToken: String?
  var expiresAt: Date?
}

private extension Key where Value == TrackerToken {
  static var trackerToken: Key<TrackerToken> { .init(rawValue: "token") }
}

/// An account whose name is kept in settings and whose key is in Keychain.
@MainActor
protocol NamedAccount: AnyObject {
  func forgetNameWithoutKey() async
}

/// Settings restored from a backup or moved to a new device can bring an account's name
/// without its key: Settings would show a sign-in that doesn't work.
enum NamedAccounts {
  /// The name kept beside an account's key. None in a test copy: the name is in the viewer's
  /// preferences, the key is not there for it, and a name without its key gets removed.
  static func storedName(_ key: String, in defaults: UserDefaults = .standard,
                         isHeld: Bool = BackgroundCopy.isOn) -> String? {
    isHeld ? nil : defaults.string(forKey: key)
  }

  /// Writes what is kept beside an account's key, nil to remove it. Not in a test copy: an
  /// account signed in there is the copy's own, and lives as long as it runs.
  static func keep(_ value: Any?, for key: String, in defaults: UserDefaults = .standard,
                   isHeld: Bool = BackgroundCopy.isOn) {
    if isHeld { return }
    if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
  }

  @MainActor
  static func forgetNamesWithoutKeys() async {
    let accounts: [any NamedAccount] = [
      TraktAccount.shared, PlexAccount.shared, SimklAccount.shared,
      ShikimoriAccount.shared, WetrakrAccount.shared, AniListAccount.shared, CubAccount.shared,
    ]
    for account in accounts { await account.forgetNameWithoutKey() }
  }
}

// MARK: - Simkl

@Observable
@MainActor
final class SimklAccount: AccountSigningIn, NamedAccount {
  static let shared = SimklAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = SimklAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "simklUsername"
  nonisolated static var storedUsername: String? { NamedAccounts.storedName(usernameDefaultsKey) }

  /// `SimklClientID` in Info.plist: Simkl's public app id, also its `simkl-api-key`.
  nonisolated static var clientID: String? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "SimklClientID") as? String else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed.contains("$(") ? nil : trimmed
  }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.simkl")

  private let baseURL = URL(string: "https://api.simkl.com")!
  /// Watched marks need `media:write`; without a scope Simkl grants read only.
  private let scope = "media:read media:write"
  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func forgetNameWithoutKey() async {
    let storage = Self.storage
    guard username != nil, await Task.detached(operation: { storage.isMissing(.trackerToken) }).value else { return }
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
    // What still waits is this account's, not the next one's.
    TrackerOutbox.shared.removeJobs(for: .simkl)
  }

  /// A token good for a while yet: access tokens last 7 days, refresh tokens 180 (sliding).
  func validAccessToken() async -> String? {
    guard isSignedIn, let clientID = Self.clientID,
          let token: TrackerToken = Self.storage.object(for: .trackerToken) else { return nil }
    guard let expiresAt = token.expiresAt, expiresAt.timeIntervalSinceNow < 60 * 60 else { return token.accessToken }
    guard let refresh = token.refreshToken,
          let (data, status) = try? await post("oauth2/token", ["grant_type": "refresh_token",
                                                                "refresh_token": refresh, "client_id": clientID]),
          status == 200, let renewed = (try? JSONDecoder().decode(TokenAnswer.self, from: data))?.token
    else { return nil }
    Self.storage.setObject(renewed, for: .trackerToken)
    return renewed.accessToken
  }

  private struct DeviceCode: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURI: String?
    let verificationURIComplete: String?
    let expiresIn: Double?
    let interval: Double?

    enum CodingKeys: String, CodingKey {
      case deviceCode = "device_code"
      case userCode = "user_code"
      case verificationURI = "verification_uri"
      case verificationURIComplete = "verification_uri_complete"
      case expiresIn = "expires_in"
      case interval
    }
  }

  private struct TokenAnswer: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Double?
    let error: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case error
    }

    var token: TrackerToken? {
      guard let accessToken, !accessToken.isEmpty else { return nil }
      return TrackerToken(accessToken: accessToken, refreshToken: refreshToken,
                          expiresAt: Date().addingTimeInterval(expiresIn ?? 7 * 86_400))
    }
  }

  /// Simkl's OAuth 2.0 device flow (api.simkl.org, «Device / PIN flow (AUTH V2)»): no
  /// secret for a "TV, devices" app. A declined code also reads `authorization_pending`,
  /// so the code's own expiry is the only end.
  private func runSignIn() async {
    guard let clientID = Self.clientID else {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Simkl"))
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await post("oauth2/device", ["client_id": clientID, "scope": scope])
      guard status == 200, let device = try? JSONDecoder().decode(DeviceCode.self, from: data) else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "Simkl", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(device.expiresIn ?? 900)
      // The QR carries the code already (`verification_uri_complete`); the code stays on screen.
      let page = (device.verificationURIComplete ?? device.verificationURI).flatMap(URL.init(string:))
        ?? URL(string: "https://simkl.com/pin")!
      signIn = .awaitingUser(code: device.userCode, url: page, expiresAt: expiresAt)
      var interval = max(device.interval ?? 5, 2)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(interval))
        let (data, _) = try await post("oauth2/token", [
          "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
          "device_code": device.deviceCode,
          "client_id": clientID,
        ])
        let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data)
        if let token = answer?.token {
          guard Self.storage.save(token, for: .trackerToken) else {
            signIn = .failed("Account_Error_KeyNotSaved".localized)
            return
          }
          await loadUsername(token: token.accessToken, clientID: clientID)
          signIn = .idle
          return
        }
        switch answer?.error {
        case "slow_down": interval += 5
        case "expired_token":
          signIn = .failed("Trakt_Error_CodeExpired".localized)
          return
        default: continue // authorization_pending
        }
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch {
      // A cancelled request throws URLError(.cancelled), not CancellationError.
      guard !Task.isCancelled else { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "Simkl"))
    }
  }

  private func loadUsername(token: String, clientID: String) async {
    struct Settings: Decodable {
      struct User: Decodable { let name: String? }
      let user: User?
    }
    var name = "Simkl"
    var components = URLComponents(url: baseURL.appending(path: "users/settings"), resolvingAgainstBaseURL: false)!
    components.queryItems = SimklTracker.appParameters(clientID: clientID)
    var request = URLRequest(url: components.url!)
    request.httpMethod = "POST"
    SimklTracker.headers(clientID: clientID).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    if let result = try? await URLSession.shared.resolvedData(for: request),
       (result.1 as? HTTPURLResponse)?.statusCode == 200,
       let found = (try? JSONDecoder().decode(Settings.self, from: result.0))?.user?.name, !found.isEmpty {
      name = found
    }
    NamedAccounts.keep(name, for: Self.usernameDefaultsKey)
    username = name
  }

  private func post(_ path: String, _ body: [String: String]) async throws -> (Data, Int) {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = "POST"
    SimklTracker.headers(clientID: body["client_id"] ?? "").forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.resolvedData(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

// MARK: - Shikimori

@Observable
@MainActor
final class ShikimoriAccount: AccountSigningIn, NamedAccount {
  static let shared = ShikimoriAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = ShikimoriAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "shikimoriUsername"
  nonisolated static var storedUsername: String? { NamedAccounts.storedName(usernameDefaultsKey) }

  /// Our worker, which holds Shikimori's app secret.
  nonisolated static var workerURL: URL? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "TMDBProxyBaseURL") as? String else { return nil }
    return URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.shikimori")

  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func forgetNameWithoutKey() async {
    let storage = Self.storage
    guard username != nil, await Task.detached(operation: { storage.isMissing(.trackerToken) }).value else { return }
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    NamedAccounts.keep(nil, for: Self.userIDDefaultsKey)
    username = nil
    // What still waits is this account's, not the next one's.
    TrackerOutbox.shared.removeJobs(for: .shikimori)
  }

  /// A token good for a while yet, renewed through the worker when it is about to lapse.
  func validAccessToken() async -> String? {
    guard isSignedIn, let token: TrackerToken = Self.storage.object(for: .trackerToken) else { return nil }
    if let expiresAt = token.expiresAt, expiresAt.timeIntervalSinceNow < 60 * 10 {
      guard let refresh = token.refreshToken, let base = Self.workerURL,
            let renewed = try? await tokens(base.appending(path: "oauth/shikimori/refresh"), method: "POST",
                                            body: ["refresh_token": refresh]) else { return nil }
      Self.storage.setObject(renewed, for: .trackerToken)
      return renewed.accessToken
    }
    return token.accessToken
  }

  private struct Pin: Decodable {
    let code: String
    let url: String
    let expiresIn: Double?
    enum CodingKeys: String, CodingKey {
      case code, url
      case expiresIn = "expires_in"
    }
  }

  private struct TokenAnswer: Decodable {
    let accessToken: String
    let refreshToken: String?
    let expiresIn: Double?
    let createdAt: Double?
    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case createdAt = "created_at"
    }

    var token: TrackerToken {
      let start = createdAt.map(Date.init(timeIntervalSince1970:)) ?? Date()
      return TrackerToken(accessToken: accessToken, refreshToken: refreshToken,
                          expiresAt: start.addingTimeInterval(expiresIn ?? 86_400))
    }
  }

  private func runSignIn() async {
    guard let base = Self.workerURL else {
      signIn = .failed(String(format: "Account_Error_Network".localized, "Shikimori"))
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await send(base.appending(path: "oauth/shikimori/pin"), method: "POST")
      guard status == 200, let pin = try? JSONDecoder().decode(Pin.self, from: data),
            let page = URL(string: pin.url) else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "Shikimori", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(pin.expiresIn ?? 600)
      signIn = .awaitingUser(code: pin.code, url: page, expiresAt: expiresAt)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(3))
        let (data, status) = try await send(base.appending(path: "oauth/shikimori/pin/\(pin.code)"), method: "GET")
        switch status {
        case 200:
          guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) else { continue }
          guard Self.storage.save(answer.token, for: .trackerToken) else {
            signIn = .failed("Account_Error_KeyNotSaved".localized)
            return
          }
          await loadUsername(token: answer.accessToken)
          signIn = .idle
          return
        case 202:
          continue
        case 404:
          signIn = .failed("Trakt_Error_CodeExpired".localized)
          return
        default:
          signIn = .failed(String(format: "Account_Error_HTTP".localized, "Shikimori", status))
          return
        }
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer.
    } catch {
      // A cancelled request throws URLError(.cancelled), not CancellationError.
      guard !Task.isCancelled else { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "Shikimori"))
    }
  }

  nonisolated static let userIDDefaultsKey = "shikimoriUserID"
  /// The viewer's Shikimori user id: `user_rates` are filed under it.
  nonisolated static var storedUserID: Int? {
    if BackgroundCopy.isOn { return nil }
    let id = UserDefaults.standard.integer(forKey: userIDDefaultsKey)
    return id > 0 ? id : nil
  }

  private func loadUsername(token: String) async {
    struct WhoAmI: Decodable { let id: Int?; let nickname: String? }
    var name = "Shikimori"
    var request = URLRequest(url: ShikimoriOAuth.apiBaseURL.appending(path: "users/whoami"))
    for (key, value) in ShikimoriOAuth.headers(accessToken: token) { request.setValue(value, forHTTPHeaderField: key) }
    if let (data, response) = try? await URLSession.shared.resolvedData(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200,
       let me = try? JSONDecoder().decode(WhoAmI.self, from: data) {
      if let found = me.nickname, !found.isEmpty { name = found }
      if let id = me.id { NamedAccounts.keep(id, for: Self.userIDDefaultsKey) }
    }
    NamedAccounts.keep(name, for: Self.usernameDefaultsKey)
    username = name
  }

  private func tokens(_ url: URL, method: String, body: [String: String]) async throws -> TrackerToken? {
    let (data, status) = try await send(url, method: method, body: body)
    guard status == 200 else { return nil }
    return (try? JSONDecoder().decode(TokenAnswer.self, from: data))?.token
  }

  private func send(_ url: URL, method: String, body: [String: String]? = nil) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await URLSession.shared.resolvedData(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

// MARK: - WeTrakr

/// The viewer's WeTrakr account (Sasha, 2026-12-18: «витракр да было бы здорово тоже сделать»):
/// its device flow (`POST api.wetrakr.com/oauth/device/code`, the code entered at
/// wetrakr.com/activate, `/oauth/device/token` polled) with the app's public key alone
/// (`WetrakrClientID` in Info.plist, from wetrakr.com › Settings › API). Every call carries the
/// key in `wetrakr-api-key` and `wetrakr-api-version: 1`. Access tokens last 7 days, refresh
/// tokens 180 (rotated on refresh). Used for scrobbling (`TrackerScrobbler`).
@Observable
@MainActor
final class WetrakrAccount: AccountSigningIn, NamedAccount {
  static let shared = WetrakrAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = WetrakrAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "wetrakrUsername"
  nonisolated static var storedUsername: String? { NamedAccounts.storedName(usernameDefaultsKey) }

  nonisolated static var clientID: String? {
    guard let raw = Bundle.main.object(forInfoDictionaryKey: "WetrakrClientID") as? String else { return nil }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty || trimmed.contains("$(") ? nil : trimmed
  }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.wetrakr")
  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func forgetNameWithoutKey() async {
    let storage = Self.storage
    guard username != nil, await Task.detached(operation: { storage.isMissing(.trackerToken) }).value else { return }
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
    // What still waits is this account's, not the next one's.
    TrackerOutbox.shared.removeJobs(for: .wetrakr)
  }

  /// A token good for a day yet, refreshed first when it is not.
  func validAccessToken() async -> String? {
    guard isSignedIn, let token: TrackerToken = Self.storage.object(for: .trackerToken) else { return nil }
    guard let expiresAt = token.expiresAt, expiresAt.timeIntervalSinceNow < 24 * 60 * 60 else { return token.accessToken }
    guard let refresh = token.refreshToken,
          let (data, status) = try? await post("oauth/token/refresh", ["refresh_token": refresh]),
          status == 200, let renewed = (try? JSONDecoder().decode(TokenAnswer.self, from: data))?.token
    else { return expiresAt > Date() ? token.accessToken : nil }
    Self.storage.setObject(renewed, for: .trackerToken)
    return renewed.accessToken
  }

  private struct DeviceCode: Decodable {
    let deviceCode: String
    let userCode: String
    let verificationURL: String?
    let expiresIn: Double?
    let interval: Double?

    enum CodingKeys: String, CodingKey {
      case deviceCode = "device_code"
      case userCode = "user_code"
      case verificationURL = "verification_url"
      case expiresIn = "expires_in"
      case interval
    }
  }

  private struct TokenAnswer: Decodable {
    let accessToken: String?
    let refreshToken: String?
    let expiresIn: Double?
    let error: String?

    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case error
    }

    var token: TrackerToken? {
      guard let accessToken, !accessToken.isEmpty else { return nil }
      return TrackerToken(accessToken: accessToken, refreshToken: refreshToken,
                          expiresAt: Date().addingTimeInterval(expiresIn ?? 7 * 86_400))
    }
  }

  private func runSignIn() async {
    guard let clientID = Self.clientID else {
      signIn = .failed("Wetrakr_Error_NoClientID".localized)
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await post("oauth/device/code", ["client_id": clientID])
      guard status == 200, let device = try? JSONDecoder().decode(DeviceCode.self, from: data) else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "WeTrakr", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(device.expiresIn ?? 600)
      let page = device.verificationURL.flatMap(URL.init(string:)) ?? URL(string: "https://wetrakr.com/activate")!
      signIn = .awaitingUser(code: device.userCode, url: page, expiresAt: expiresAt)
      let interval = max(device.interval ?? 5, 2)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(interval))
        let (data, status) = try await post("oauth/device/token", ["code": device.deviceCode, "client_id": clientID])
        let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data)
        if status == 200, let token = answer?.token {
          guard Self.storage.save(token, for: .trackerToken) else {
            signIn = .failed("Account_Error_KeyNotSaved".localized)
            return
          }
          await loadUsername(token: token.accessToken, clientID: clientID)
          signIn = .idle
          return
        }
        // 400 authorization_pending: keep polling. Anything else ends it.
        if status == 400, answer?.error == nil || answer?.error == "authorization_pending" { continue }
        signIn = .failed(status == 410 || status == 404 ? "Trakt_Error_CodeExpired".localized
                         : String(format: "Account_Error_HTTP".localized, "WeTrakr", status))
        return
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer.
    } catch {
      // A cancelled request throws URLError(.cancelled), not CancellationError.
      guard !Task.isCancelled else { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "WeTrakr"))
    }
  }

  private func loadUsername(token: String, clientID: String) async {
    struct Settings: Decodable {
      struct Info: Decodable {
        let username: String?
        let displayName: String?
        enum CodingKeys: String, CodingKey { case username; case displayName = "display_name" }
      }
      let info: Info?
    }
    var name = "WeTrakr"
    var request = URLRequest(url: WetrakrTracker.apiURL.appending(path: "account/settings"))
    WetrakrTracker.headers(clientID: clientID, token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    if let (data, response) = try? await URLSession.shared.resolvedData(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200,
       let info = (try? JSONDecoder().decode(Settings.self, from: data))?.info,
       let found = [info.displayName, info.username].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
      name = found
    }
    NamedAccounts.keep(name, for: Self.usernameDefaultsKey)
    username = name
  }

  private func post(_ path: String, _ body: [String: String]) async throws -> (Data, Int) {
    var request = URLRequest(url: WetrakrTracker.apiURL.appending(path: path))
    request.httpMethod = "POST"
    WetrakrTracker.headers(clientID: body["client_id"] ?? Self.clientID ?? "").forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.resolvedData(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

// MARK: - AniList

/// The viewer's AniList account, to mark watched anime there (Sasha, 2026-12-18: «анилист как
/// трекер»). AniList has no device code and its token call needs the client secret, so our worker
/// plays that part like it does for Shikimori (workers/tmdb-proxy/src/anilistauth.js). Tokens last
/// a year and have no refresh: the viewer signs in again then.
@Observable
@MainActor
final class AniListAccount: AccountSigningIn, NamedAccount {
  static let shared = AniListAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = AniListAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "anilistUsername"
  nonisolated static var storedUsername: String? { NamedAccounts.storedName(usernameDefaultsKey) }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.anilist")
  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func forgetNameWithoutKey() async {
    let storage = Self.storage
    guard username != nil, await Task.detached(operation: { storage.isMissing(.trackerToken) }).value else { return }
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
    // What still waits is this account's, not the next one's.
    TrackerOutbox.shared.removeJobs(for: .anilist)
  }

  /// The token while it lasts; nil once the year is up (sign in again).
  func validAccessToken() -> String? {
    guard isSignedIn, let token: TrackerToken = Self.storage.object(for: .trackerToken) else { return nil }
    if let expiresAt = token.expiresAt, expiresAt < Date() { return nil }
    return token.accessToken
  }

  private struct Pin: Decodable {
    let code: String
    let url: String
    let expiresIn: Double?
    enum CodingKeys: String, CodingKey { case code, url; case expiresIn = "expires_in" }
  }

  private struct TokenAnswer: Decodable {
    let accessToken: String
    let expiresIn: Double?
    enum CodingKeys: String, CodingKey { case accessToken = "access_token"; case expiresIn = "expires_in" }
  }

  private func runSignIn() async {
    guard let base = ShikimoriAccount.workerURL else {
      signIn = .failed(String(format: "Account_Error_Network".localized, "AniList"))
      return
    }
    signIn = .requestingCode
    do {
      let (data, status) = try await send(base.appending(path: "oauth/anilist/pin"), method: "POST")
      guard status == 200, let pin = try? JSONDecoder().decode(Pin.self, from: data), let page = URL(string: pin.url) else {
        signIn = .failed(String(format: "Account_Error_HTTP".localized, "AniList", status))
        return
      }
      let expiresAt = Date().addingTimeInterval(pin.expiresIn ?? 600)
      signIn = .awaitingUser(code: pin.code, url: page, expiresAt: expiresAt)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(3))
        let (data, status) = try await send(base.appending(path: "oauth/anilist/pin/\(pin.code)"), method: "GET")
        switch status {
        case 200:
          guard let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data) else { continue }
          guard Self.storage.save(TrackerToken(accessToken: answer.accessToken, refreshToken: nil,
                                              expiresAt: Date().addingTimeInterval(answer.expiresIn ?? 365 * 86_400)), for: .trackerToken) else {
            signIn = .failed("Account_Error_KeyNotSaved".localized)
            return
          }
          await loadUsername(token: answer.accessToken)
          signIn = .idle
          return
        case 202:
          continue
        case 404:
          signIn = .failed("Trakt_Error_CodeExpired".localized)
          return
        default:
          signIn = .failed(String(format: "Account_Error_HTTP".localized, "AniList", status))
          return
        }
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer.
    } catch {
      // A cancelled request throws URLError(.cancelled), not CancellationError.
      guard !Task.isCancelled else { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "AniList"))
    }
  }

  private func loadUsername(token: String) async {
    struct Answer: Decodable {
      struct DataBlock: Decodable { struct Viewer: Decodable { let name: String? }; let Viewer: Viewer? }
      let data: DataBlock?
    }
    var name = "AniList"
    if let request = try? AniListTracker.request("query { Viewer { name } }", variables: [:], token: token),
       let (data, status) = try? await TrackerConnection.network(request),
       status == 200, let found = (try? JSONDecoder().decode(Answer.self, from: data))?.data?.Viewer?.name, !found.isEmpty {
      name = found
    }
    NamedAccounts.keep(name, for: Self.usernameDefaultsKey)
    username = name
  }

  private func send(_ url: URL, method: String) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await URLSession.shared.resolvedData(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}
