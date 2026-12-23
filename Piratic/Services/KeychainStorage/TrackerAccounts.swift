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
//  `TrackerSync` (below) marks a finished film or episode on each, the moment the player
//  reports it finished to kino.pub, through `TrackerOutbox` (kept on disk, retried);
//  `TrackerScrobbler` tells Trakt, WeTrakr and MyShows (`MyShowsAccount`) what plays as it
//  happens.
//

import Foundation
import Observation
import OSLog
import PiraticLogging
import PiraticMetadata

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
  @MainActor
  static func forgetNamesWithoutKeys() async {
    let accounts: [any NamedAccount] = [
      TraktAccount.shared, PlexAccount.shared, SimklAccount.shared,
      ShikimoriAccount.shared, WetrakrAccount.shared, AniListAccount.shared,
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
  nonisolated static var storedUsername: String? { UserDefaults.standard.string(forKey: usernameDefaultsKey) }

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
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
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
    components.queryItems = Self.appParameters(clientID: clientID)
    var request = URLRequest(url: components.url!)
    request.httpMethod = "POST"
    Self.headers(clientID: clientID).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    if let result = try? await URLSession.shared.data(for: request),
       (result.1 as? HTTPURLResponse)?.statusCode == 200,
       let found = (try? JSONDecoder().decode(Settings.self, from: result.0))?.user?.name, !found.isEmpty {
      name = found
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
    username = name
  }

  /// Simkl asks every call for the app's id, name and version (api.simkl.org conventions).
  nonisolated static func appParameters(clientID: String) -> [URLQueryItem] {
    [URLQueryItem(name: "client_id", value: clientID),
     URLQueryItem(name: "app-name", value: "piratic"),
     URLQueryItem(name: "app-version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")]
  }

  nonisolated static func headers(clientID: String) -> [String: String] {
    ["Accept": "application/json", "Content-Type": "application/json",
     "simkl-api-key": clientID, "User-Agent": "Piratic"]
  }

  private func post(_ path: String, _ body: [String: String]) async throws -> (Data, Int) {
    var request = URLRequest(url: baseURL.appending(path: path))
    request.httpMethod = "POST"
    Self.headers(clientID: body["client_id"] ?? "").forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.data(for: request)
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
  nonisolated static var storedUsername: String? { UserDefaults.standard.string(forKey: usernameDefaultsKey) }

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
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    UserDefaults.standard.removeObject(forKey: Self.userIDDefaultsKey)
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
      signIn = .failed(String(format: "Account_Error_Network".localized, "Shikimori"))
    }
  }

  nonisolated static let userIDDefaultsKey = "shikimoriUserID"
  /// The viewer's Shikimori user id: `user_rates` are filed under it.
  nonisolated static var storedUserID: Int? {
    let id = UserDefaults.standard.integer(forKey: userIDDefaultsKey)
    return id > 0 ? id : nil
  }

  private func loadUsername(token: String) async {
    struct WhoAmI: Decodable { let id: Int?; let nickname: String? }
    var name = "Shikimori"
    var request = URLRequest(url: ShikimoriOAuth.apiBaseURL.appending(path: "users/whoami"))
    for (key, value) in ShikimoriOAuth.headers(accessToken: token) { request.setValue(value, forHTTPHeaderField: key) }
    if let (data, response) = try? await URLSession.shared.data(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200,
       let me = try? JSONDecoder().decode(WhoAmI.self, from: data) {
      if let found = me.nickname, !found.isEmpty { name = found }
      if let id = me.id { UserDefaults.standard.set(id, forKey: Self.userIDDefaultsKey) }
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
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
    let (data, response) = try await URLSession.shared.data(for: request)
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
  nonisolated static var storedUsername: String? { UserDefaults.standard.string(forKey: usernameDefaultsKey) }
  nonisolated static let apiURL = URL(string: "https://api.wetrakr.com")!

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
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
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

  nonisolated static func headers(clientID: String, token: String? = nil) -> [String: String] {
    var headers = ["Accept": "application/json", "Content-Type": "application/json",
                   "wetrakr-api-key": clientID, "wetrakr-api-version": "1", "User-Agent": "Piratic"]
    if let token { headers["Authorization"] = "Bearer \(token)" }
    return headers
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
    var request = URLRequest(url: Self.apiURL.appending(path: "account/settings"))
    Self.headers(clientID: clientID, token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    if let (data, response) = try? await URLSession.shared.data(for: request),
       (response as? HTTPURLResponse)?.statusCode == 200,
       let info = (try? JSONDecoder().decode(Settings.self, from: data))?.info,
       let found = [info.displayName, info.username].compactMap({ $0 }).first(where: { !$0.isEmpty }) {
      name = found
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
    username = name
  }

  private func post(_ path: String, _ body: [String: String]) async throws -> (Data, Int) {
    var request = URLRequest(url: Self.apiURL.appending(path: path))
    request.httpMethod = "POST"
    Self.headers(clientID: body["client_id"] ?? Self.clientID ?? "").forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, response) = try await URLSession.shared.data(for: request)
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
  nonisolated static var storedUsername: String? { UserDefaults.standard.string(forKey: usernameDefaultsKey) }
  nonisolated static let graphQLURL = URL(string: "https://graphql.anilist.co")!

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
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
    username = nil
  }

  func signOut() {
    cancelSignIn()
    Self.storage.setObject(nil as TrackerToken?, for: .trackerToken)
    UserDefaults.standard.removeObject(forKey: Self.usernameDefaultsKey)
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
      signIn = .failed(String(format: "Account_Error_Network".localized, "AniList"))
    }
  }

  private func loadUsername(token: String) async {
    struct Answer: Decodable {
      struct DataBlock: Decodable { struct Viewer: Decodable { let name: String? }; let Viewer: Viewer? }
      let data: DataBlock?
    }
    var name = "AniList"
    if let (data, status) = try? await Self.graphQL("query { Viewer { name } }", variables: [:], token: token),
       status == 200, let found = (try? JSONDecoder().decode(Answer.self, from: data))?.data?.Viewer?.name, !found.isEmpty {
      name = found
    }
    UserDefaults.standard.set(name, forKey: Self.usernameDefaultsKey)
    username = name
  }

  nonisolated static func graphQL(_ query: String, variables: [String: any Sendable], token: String) async throws -> (Data, Int) {
    var request = URLRequest(url: graphQLURL)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
    let (data, response) = try await URLSession.shared.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }

  private func send(_ url: URL, method: String) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await URLSession.shared.data(for: request)
    return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
  }
}

// MARK: - Preferences

/// The switches on a tracker's page, shown once the viewer is signed in (Sasha, 2026-12-18:
/// «скроббл как опцию чтобы отключить/включить можно было после подключения (как и закладки)»).
enum TrackerPreferences {
  /// Trakt: what plays shows as «смотрит сейчас», a film or episode watched to the end is logged.
  static let traktScrobbleKey = "traktScrobbleEnabled"
  /// Trakt: «Закладки» copied to its watchlist (`BookmarkSourceMirror`).
  static let traktWatchlistKey = "traktWatchlistMirrorEnabled"
  /// WeTrakr: the same scrobbling.
  static let wetrakrScrobbleKey = "wetrakrScrobbleEnabled"
  /// MyShows: the same (Sasha, 2026-12-22).
  static let myShowsScrobbleKey = "myShowsScrobbleEnabled"
  /// Simkl, Shikimori, AniList: what is watched to the end, marked there.
  static let simklHistoryKey = "simklHistoryEnabled"
  static let shikimoriHistoryKey = "shikimoriHistoryEnabled"
  static let anilistHistoryKey = "anilistHistoryEnabled"

  static func isOn(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

  /// The services told what plays as it happens: signed in to, and not switched off.
  @MainActor static var scrobbleServices: [TrackerOutbox.Service] {
    var services: [TrackerOutbox.Service] = []
    if TraktAccount.shared.isSignedIn, isOn(traktScrobbleKey) { services.append(.trakt) }
    if WetrakrAccount.shared.isSignedIn, isOn(wetrakrScrobbleKey) { services.append(.wetrakr) }
    if MyShowsAccount.shared.isSignedIn, isOn(myShowsScrobbleKey) { services.append(.myshows) }
    return services
  }
}

// MARK: - Scrobbling

/// What plays, told to Trakt, WeTrakr and MyShows as it happens: start (play, resume), pause,
/// stop (leaving the player), and the end (Sasha, 2026-12-18). All take the same body: the film
/// or the show by its ids, the episode by season and number, progress 0–100 (MyShows writes its
/// ids its own way, `MyShowsAccount.watchBody`); all log a play when a stop comes at 80 % or more. A live call that fails is dropped, except the end, which goes to
/// `TrackerOutbox` so the play is logged once the network is back.
@MainActor
final class TrackerScrobbler {
  static let shared = TrackerScrobbler()

  struct Item: Equatable, Sendable {
    let kinopubID: Int
    let season: Int?
    let episode: Int?
    var isSeries: Bool { season != nil }
  }

  enum Action: String { case start, pause, stop }

  private var last: (action: Action, item: Item)?
  /// Calls go out in order, each after the one before.
  private var chain: Task<Void, Never>?

  func report(_ action: Action, item: Item, progress: Double) {
    let services = TrackerPreferences.scrobbleServices
    guard !services.isEmpty, progress.isFinite else { return }
    // A pause or stop of what was never started, or the same call twice, says nothing new.
    if let last, last.item == item, last.action == action { return }
    if action != .start, last?.item != item || last?.action == .stop { return }
    last = (action, item)
    let progress = min(max(progress, 0), 100)
    enqueue { _ = await Self.send(action, item: item, progress: progress, to: services) }
  }

  /// The end: a stop at 100 %, which logs the play. What did not get through is kept for later.
  func finished(item: Item) {
    let services = TrackerPreferences.scrobbleServices
    last = (.stop, item)
    guard !services.isEmpty else { return }
    enqueue {
      let failed = await Self.send(.stop, item: item, progress: 100, to: services)
      guard !failed.isEmpty else { return }
      TrackerOutbox.shared.enqueue(failed, item: item, watchedAt: Date())
    }
  }

  private func enqueue(_ work: @escaping @MainActor () async -> Void) {
    let previous = chain
    chain = Task { await previous?.value; await work() }
  }

  /// The services that refused or could not be reached (to retry the end later).
  private static func send(_ action: Action, item: Item, progress: Double,
                           to services: [TrackerOutbox.Service]) async -> [TrackerOutbox.Service] {
    guard let ids = await TrackerSync.titleIDs(kinopubID: item.kinopubID) else { return services }
    let common = scrobbleBody(ids: ids, item: item, progress: progress)
    var failed: [TrackerOutbox.Service] = []
    for service in services {
      let outcome: TrackerOutbox.Outcome
      if service == .myshows {
        outcome = await TrackerSync.postMyShows(action, ids: ids, item: item, progress: progress)
      } else if let common {
        outcome = service == .trakt
          ? await TrackerSync.postTrakt("scrobble/\(action.rawValue)", body: common)
          : await TrackerSync.postWetrakr("scrobble/\(action.rawValue)", body: common)
      } else {
        // No id they know: kept, our catalogue may learn one.
        outcome = .retry
      }
      if outcome == .retry { failed.append(service) }
    }
    return failed
  }

  /// `{ movie: { ids } , progress }` or `{ show: { ids }, episode: { season, number }, progress }`.
  static func scrobbleBody(ids: [String: String], item: Item, progress: Double) -> [String: Any]? {
    let known = TrackerSync.commonIDs(ids, isSeries: item.isSeries)
    guard !known.isEmpty else { return nil }
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    let rounded = (progress * 100).rounded() / 100
    guard item.isSeries else { return ["movie": ["ids": known], "progress": rounded, "app_version": version] }
    guard let episode = item.episode else { return nil }
    return ["show": ["ids": known], "episode": ["season": item.season ?? 1, "number": episode],
            "progress": rounded, "app_version": version]
  }
}

// MARK: - Outbox

/// Watched marks that still have to reach a tracker, kept on disk and retried with growing
/// pauses (Sasha, 2026-12-18: «общая очередь»): Simkl, Shikimori and AniList get every finished
/// film or episode here; Trakt, WeTrakr and MyShows only an end their scrobble could not deliver.
/// A job is dropped when the service refuses it for good, when the viewer signed out, after 12 tries or
/// after two weeks.
@MainActor
final class TrackerOutbox {
  static let shared = TrackerOutbox()

  enum Service: String, Codable, CaseIterable, Sendable { case simkl, shikimori, anilist, trakt, wetrakr, myshows }
  enum Outcome { case done, retry, drop }

  struct Job: Codable, Identifiable, Equatable {
    var id = UUID()
    var service: Service
    var kinopubID: Int
    var season: Int?
    var episode: Int?
    var watchedAt: Date
    var attempts = 0
    var notBefore = Date.distantPast
    // Optional, so a queue kept by an earlier version still reads.
    /// A rating, not a watched mark: 1–10, or 0 for one taken back.
    var score: Int?
    /// Set with `score` or `plays`: a whole series has no `season` to tell it from a film.
    var isSeries: Bool?
    /// A mark the viewer dated (`TrackerRatings`): the episodes it covers, none for a film.
    var plays: [EpisodeNumber]?
    /// When it was watched; nil with `plays` when the viewer doesn't remember.
    var playedAt: Date?

    /// The same thing told to the same service, so `other` can stand in for this. A dated
    /// mark only when `other` covers all its episodes: a season's next mark has just the new ones.
    func repeats(_ other: Job) -> Bool {
      guard service == other.service, kinopubID == other.kinopubID, season == other.season, episode == other.episode,
            (score == nil) == (other.score == nil), (plays == nil) == (other.plays == nil) else { return false }
      return Set(plays ?? []).isSubset(of: other.plays ?? [])
    }
  }

  private(set) var jobs: [Job]
  private var flushing: Task<Void, Never>?
  private static let maxAttempts = 12
  private static let maxAge: TimeInterval = 14 * 86_400

  private static var fileURL: URL? {
    guard let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appending(path: "Trackers", directoryHint: .isDirectory) else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder.appending(path: "outbox.json")
  }

  private init() {
    jobs = Self.fileURL.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode([Job].self, from: $0) } ?? []
  }

  func enqueue(_ services: [Service], item: TrackerScrobbler.Item, watchedAt: Date) {
    guard !services.isEmpty else { return }
    for service in services {
      let job = Job(service: service, kinopubID: item.kinopubID, season: item.season, episode: item.episode,
                    watchedAt: watchedAt)
      // One mark per episode and service is enough.
      if !jobs.contains(where: job.repeats) { jobs.append(job) }
    }
    save()
    flush()
  }

  /// Ratings and dated marks: the viewer's last word replaces one still waiting.
  func enqueue(_ new: [Job]) {
    guard !new.isEmpty else { return }
    jobs.removeAll { old in new.contains(where: old.repeats) }
    jobs += new
    save()
    flush()
  }

  func removeJobs(for service: Service) {
    guard jobs.contains(where: { $0.service == service }) else { return }
    jobs.removeAll { $0.service == service }
    save()
  }

  /// Sends what is due, one job at a time. Called on enqueue and when the app comes forward.
  func flush() {
    guard flushing == nil, jobs.contains(where: { $0.notBefore <= Date() }) else { return }
    flushing = Task {
      defer { flushing = nil }
      // Read afresh each time: a job may be added, or replaced, while one is on its way.
      while let job = jobs.first(where: { $0.notBefore <= Date() }) {
        let outcome = job.watchedAt.timeIntervalSinceNow < -Self.maxAge ? .drop : await TrackerSync.send(job)
        guard let index = jobs.firstIndex(where: { $0.id == job.id }) else { continue }
        switch outcome {
        case .done, .drop:
          jobs.remove(at: index)
        case .retry:
          jobs[index].attempts += 1
          if jobs[index].attempts >= Self.maxAttempts {
            Logger.app.error("Tracker outbox: \(job.service.rawValue, privacy: .public) gave up after \(Self.maxAttempts) tries")
            jobs.remove(at: index)
          } else {
            // 1, 2, 4… minutes, at most six hours.
            let pause = min(60 * pow(2, Double(jobs[index].attempts - 1)), 6 * 3600)
            jobs[index].notBefore = Date().addingTimeInterval(pause)
          }
        }
        save()
      }
    }
  }

  private func save() {
    guard let url = Self.fileURL, let data = try? JSONEncoder().encode(jobs) else { return }
    try? data.write(to: url, options: .atomic)
  }
}

// MARK: - Watched marks

/// A film or episode the player has just reported finished to kino.pub, marked on Simkl,
/// Shikimori and AniList too when the viewer is signed in there (Sasha, 2026-11-29, AniList
/// 2026-12-18), through `TrackerOutbox`. Trakt, WeTrakr and MyShows learn it from the
/// scrobble's end (`TrackerScrobbler.finished`). Ids come from our worker's title (`/v1/title?any=kinopub:{id}`:
/// imdb, tmdb, mal…), so Shikimori and AniList mark only what the anime route has matched to a
/// MyAnimeList id. kino.pub's own `marktime` (ticks and the end) goes through
/// `WatchMarkOutbox`, not this queue, so a tracker outage never holds it up.
@MainActor
enum TrackerSync {
  private static let seasons = AnimeSeasonIDs()

  /// The season's own entry on the anime lists, found along AniList's sequels.
  static func animeEntry(mal: Int, season: Int?) async -> (mal: Int, anilist: Int?)? {
    guard (season ?? 1) > 1 else { return (mal, nil) }
    guard let found = await seasons.ids(mal: mal, season: season) else { return nil }
    return (found.mal, found.anilist)
  }

  private static var idCache: [Int: [String: String]] = [:]

  static func markWatched(kinopubID: Int, season: Int?, episode: Int?, isSeries: Bool) async {
    let item = TrackerScrobbler.Item(kinopubID: kinopubID, season: isSeries ? (season ?? 1) : nil,
                                     episode: isSeries ? episode : nil)
    TrackerScrobbler.shared.finished(item: item)
    var services: [TrackerOutbox.Service] = []
    if SimklAccount.shared.isSignedIn, TrackerPreferences.isOn(TrackerPreferences.simklHistoryKey) { services.append(.simkl) }
    if ShikimoriAccount.shared.isSignedIn, TrackerPreferences.isOn(TrackerPreferences.shikimoriHistoryKey) { services.append(.shikimori) }
    if AniListAccount.shared.isSignedIn, TrackerPreferences.isOn(TrackerPreferences.anilistHistoryKey) { services.append(.anilist) }
    TrackerOutbox.shared.enqueue(services, item: item, watchedAt: Date())
  }

  /// One job of the outbox.
  static func send(_ job: TrackerOutbox.Job) async -> TrackerOutbox.Outcome {
    guard let ids = await titleIDs(kinopubID: job.kinopubID) else { return .retry }
    if let score = job.score { return await sendRating(job, score: score, ids: ids) }
    if let plays = job.plays, let outcome = await sendPlays(job, plays: plays, ids: ids) { return outcome }
    let isSeries = job.season != nil
    switch job.service {
    case .simkl:
      guard let body = simklHistory(ids: ids, season: job.season, episode: job.episode, isSeries: isSeries,
                                    watchedAt: job.watchedAt) else { return .drop }
      return await postSimkl("sync/history", body: body)
    case .shikimori:
      guard let token = await ShikimoriAccount.shared.validAccessToken() else {
        return withoutToken(ShikimoriAccount.shared.isSignedIn)
      }
      guard let userID = ShikimoriAccount.storedUserID else { return .drop }
      guard let mal = ids["mal"].flatMap(Int.init) else { return .drop }
      return await markOnShikimori(token: token, userID: userID, mal: mal, season: job.season,
                                   episode: isSeries ? job.episode : 1)
    case .anilist:
      guard let token = AniListAccount.shared.validAccessToken() else { return .drop }
      guard let mal = ids["mal"].flatMap(Int.init) else { return .drop }
      return await markOnAniList(token: token, mal: mal, season: job.season, episode: isSeries ? job.episode : 1)
    case .trakt:
      guard TraktAccount.shared.isSignedIn else { return .drop }
      guard let body = traktHistory(ids: ids, season: job.season, episode: job.episode, isSeries: isSeries,
                                    watchedAt: job.watchedAt) else { return .drop }
      return await postTrakt("sync/history", body: body)
    case .wetrakr:
      guard WetrakrAccount.shared.isSignedIn else { return .drop }
      let item = TrackerScrobbler.Item(kinopubID: job.kinopubID, season: job.season, episode: job.episode)
      guard let body = TrackerScrobbler.scrobbleBody(ids: ids, item: item, progress: 100) else { return .drop }
      return await postWetrakr("scrobble/stop", body: body)
    case .myshows:
      let item = TrackerScrobbler.Item(kinopubID: job.kinopubID, season: job.season, episode: job.episode)
      return await postMyShows(.stop, ids: ids, item: item, progress: 100)
    }
  }

  // MARK: Our ids

  static func titleIDs(kinopubID: Int) async -> [String: String]? {
    if let cached = idCache[kinopubID] { return cached }
    struct Answer: Decodable {
      struct Result: Decodable { let ids: [String: String]? }
      let results: [Result]?
    }
    guard let base = ShikimoriAccount.workerURL,
          var components = URLComponents(url: base.appending(path: "v1/title"), resolvingAgainstBaseURL: false)
    else { return nil }
    // A title Кинопаб does not have: its page's id stands for a TMDB one.
    let external = ExternalTitle(itemID: kinopubID)
    components.queryItems = [URLQueryItem(name: "any", value: external.map { "tmdb:\($0.tmdbKey)" } ?? "kinopub:\(kinopubID)")]
    guard let url = components.url,
          let (data, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse)?.statusCode == 200,
          let answer = try? JSONDecoder().decode(Answer.self, from: data),
          let ids = answer.results?.first?.ids ?? external.map({ ["tmdb": $0.tmdbKey] }) else { return nil }
    idCache[kinopubID] = ids
    return ids
  }

  /// Trakt's and WeTrakr's id block: IMDb, TMDB (the number of our `movie/603`, `tv/1399`), TVDB
  /// for a series.
  static func commonIDs(_ ids: [String: String], isSeries: Bool) -> [String: Any] {
    var known: [String: Any] = [:]
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { known["imdb"] = imdb }
    if let tmdb = ids["tmdb"], let number = tmdb.split(separator: "/").last.flatMap({ Int($0) }) { known["tmdb"] = number }
    if isSeries, let tvdb = ids["tvdb"].flatMap(Int.init) { known["tvdb"] = tvdb }
    return known
  }

  // MARK: HTTP

  /// 2xx done; 409 (Trakt: already scrobbled) done; 401/403 and other 4xx dropped; else retried.
  static func outcome(status: Int?) -> TrackerOutbox.Outcome {
    guard let status else { return .retry }
    switch status {
    case 200..<300, 409: return .done
    case 429: return .retry
    case 400..<500: return .drop
    default: return .retry
    }
  }

  /// No token to send with. While signed in, its renewal did not get through: later.
  static func withoutToken(_ isSignedIn: Bool) -> TrackerOutbox.Outcome { isSignedIn ? .retry : .drop }

  static func postTrakt(_ path: String, body: [String: Any]) async -> TrackerOutbox.Outcome {
    guard let clientID = TraktAccount.clientID else { return .drop }
    guard let token = await TraktAccount.shared.validAccessToken() else { return withoutToken(TraktAccount.shared.isSignedIn) }
    var request = URLRequest(url: URL(string: "https://api.trakt.tv")!.appending(path: path))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("2", forHTTPHeaderField: "trakt-api-version")
    request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    return await perform(request, label: "Trakt \(path)")
  }

  static func postWetrakr(_ path: String, body: [String: Any]) async -> TrackerOutbox.Outcome {
    guard let clientID = WetrakrAccount.clientID else { return .drop }
    guard let token = await WetrakrAccount.shared.validAccessToken() else { return withoutToken(WetrakrAccount.shared.isSignedIn) }
    var request = URLRequest(url: WetrakrAccount.apiURL.appending(path: path))
    request.httpMethod = "POST"
    WetrakrAccount.headers(clientID: clientID, token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    return await perform(request, label: "WeTrakr \(path)")
  }

  static func postMyShows(_ action: TrackerScrobbler.Action, ids: [String: String],
                          item: TrackerScrobbler.Item, progress: Double) async -> TrackerOutbox.Outcome {
    guard let token = MyShowsAccount.shared.token else { return .drop }
    // No id MyShows knows: kept, our catalogue may learn one.
    guard let body = MyShowsAccount.watchBody(ids: ids, season: item.season, episode: item.episode, progress: progress)
    else { return .retry }
    var request = URLRequest(url: MyShowsAccount.apiURL.appending(path: action.rawValue))
    request.httpMethod = "POST"
    MyShowsAccount.headers(token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    return await perform(request, label: "MyShows \(action.rawValue)")
  }

  private static func perform(_ request: URLRequest, label: String) async -> TrackerOutbox.Outcome {
    let status = (try? await URLSession.shared.data(for: request)).flatMap { ($0.1 as? HTTPURLResponse)?.statusCode }
    let result = outcome(status: status)
    if result != .done { Logger.app.error("\(label, privacy: .public): HTTP \(status ?? -1)") }
    return result
  }

  // MARK: Simkl

  /// `POST /sync/history`: a film by its ids, an episode by its show's ids, season and number.
  static func simklHistory(ids: [String: String], season: Int?, episode: Int?, isSeries: Bool,
                           watchedAt: Date = Date()) -> [String: Any]? {
    history(simklIDs(ids), season: season, episode: episode, isSeries: isSeries, watchedAt: watchedAt)
  }

  static func simklIDs(_ ids: [String: String]) -> [String: Any] {
    var known: [String: Any] = [:]
    if let imdb = ids["imdb"], imdb.hasPrefix("tt") { known["imdb"] = imdb }
    // Our tmdb keys read movie/603 or tv/1399.
    if let tmdb = ids["tmdb"], let number = tmdb.split(separator: "/").last.flatMap({ Int($0) }) { known["tmdb"] = number }
    if let mal = ids["mal"].flatMap(Int.init) { known["mal"] = mal }
    if let kp = ids["kinopoisk"].flatMap(Int.init) { known["kinopoisk"] = kp }
    return known
  }

  /// Trakt's `POST /sync/history`: the same shape, its own ids.
  static func traktHistory(ids: [String: String], season: Int?, episode: Int?, isSeries: Bool,
                           watchedAt: Date = Date()) -> [String: Any]? {
    history(commonIDs(ids, isSeries: isSeries), season: season, episode: episode, isSeries: isSeries, watchedAt: watchedAt)
  }

  private static func history(_ known: [String: Any], season: Int?, episode: Int?, isSeries: Bool,
                              watchedAt: Date) -> [String: Any]? {
    guard !known.isEmpty else { return nil }
    let when = ISO8601DateFormatter().string(from: watchedAt)
    guard isSeries else { return ["movies": [["ids": known, "watched_at": when]]] }
    guard let episode else { return nil }
    return ["shows": [["ids": known,
                       "seasons": [["number": season ?? 1,
                                    "episodes": [["number": episode, "watched_at": when]]]]]]]
  }

  static func postSimkl(_ path: String, body: [String: Any]) async -> TrackerOutbox.Outcome {
    guard let clientID = SimklAccount.clientID,
          var components = URLComponents(string: "https://api.simkl.com/\(path)") else { return .drop }
    guard let token = await SimklAccount.shared.validAccessToken() else { return withoutToken(SimklAccount.shared.isSignedIn) }
    components.queryItems = SimklAccount.appParameters(clientID: clientID)
    var request = URLRequest(url: components.url!)
    request.httpMethod = "POST"
    SimklAccount.headers(clientID: clientID).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    return await perform(request, label: "Simkl \(path)")
  }

  // MARK: Shikimori

  /// The viewer's rate for the anime (season N is its own MAL entry, found along AniList's
  /// sequels): created as «watching», its episode count raised to this one, never lowered.
  private static func markOnShikimori(token: String, userID: Int, mal: Int, season: Int?, episode: Int?) async -> TrackerOutbox.Outcome {
    guard let episode, episode > 0 else { return .drop }
    var target: Int? = mal
    if (season ?? 1) > 1 { target = await seasons.ids(mal: mal, season: season)?.mal }
    guard let target else { return .drop }
    struct Rate: Decodable { let id: Int; let episodes: Int?; let status: String? }
    let api = ShikimoriOAuth.apiBaseURL.appending(path: "v2/user_rates")
    var list = URLComponents(url: api, resolvingAgainstBaseURL: false)!
    list.queryItems = [URLQueryItem(name: "user_id", value: String(userID)),
                       URLQueryItem(name: "target_id", value: String(target)),
                       URLQueryItem(name: "target_type", value: "Anime")]
    guard let (data, status) = try? await shikimori(list.url!, method: "GET", token: token, body: nil) else { return .retry }
    guard status == 200 else { return outcome(status: status) }
    let existing = (try? JSONDecoder().decode([Rate].self, from: data))?.first
    let written: Int?
    if let existing {
      guard (existing.episodes ?? 0) < episode else { return .done }
      var fields: [String: Any] = ["episodes": episode]
      if existing.status == "planned" { fields["status"] = "watching" }
      written = try? await shikimori(api.appending(path: String(existing.id)), method: "PATCH", token: token,
                                     body: ["user_rate": fields]).1
    } else {
      written = try? await shikimori(api, method: "POST", token: token, body: ["user_rate": [
        "user_id": userID, "target_id": target, "target_type": "Anime", "episodes": episode, "status": "watching",
      ]]).1
    }
    return outcome(status: written)
  }

  static func shikimori(_ url: URL, method: String, token: String, body: [String: Any]?) async throws -> (Data, Int) {
    var request = URLRequest(url: url)
    request.httpMethod = method
    ShikimoriOAuth.headers(accessToken: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
    let (data, response) = try await URLSession.shared.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if !(200..<300).contains(status) { Logger.app.error("Shikimori user_rates \(method): HTTP \(status)") }
    return (data, status)
  }

  // MARK: AniList

  /// The viewer's list entry for the anime (season N found along AniList's sequels, as for
  /// Shikimori): progress raised to this episode, never lowered; CURRENT, or COMPLETED at the
  /// last episode. A film is episode 1 of 1.
  private static func markOnAniList(token: String, mal: Int, season: Int?, episode: Int?) async -> TrackerOutbox.Outcome {
    guard let episode, episode > 0 else { return .drop }
    var anilistID: Int?
    var targetMAL = mal
    if (season ?? 1) > 1 {
      guard let found = await seasons.ids(mal: mal, season: season) else { return .drop }
      anilistID = found.anilist
      targetMAL = found.mal
    }
    struct Answer: Decodable {
      struct DataBlock: Decodable {
        struct Media: Decodable {
          struct Entry: Decodable { let progress: Int?; let status: String? }
          let id: Int
          let episodes: Int?
          let mediaListEntry: Entry?
        }
        let Media: Media?
      }
      let data: DataBlock?
    }
    let query = anilistID == nil
      ? "query($mal:Int){Media(idMal:$mal,type:ANIME){id episodes mediaListEntry{progress status}}}"
      : "query($id:Int){Media(id:$id,type:ANIME){id episodes mediaListEntry{progress status}}}"
    let variables: [String: any Sendable] = anilistID.map { ["id": $0] } ?? ["mal": targetMAL]
    guard let (data, status) = try? await AniListAccount.graphQL(query, variables: variables, token: token) else { return .retry }
    guard status == 200 else { return status == 404 ? .drop : outcome(status: status) }
    guard let media = (try? JSONDecoder().decode(Answer.self, from: data))?.data?.Media else { return .drop }
    if let entry = media.mediaListEntry, (entry.progress ?? 0) >= episode, entry.status != "PLANNING" { return .done }
    let completes = media.episodes.map { episode >= $0 } ?? false
    let mutation = "mutation($id:Int,$progress:Int,$status:MediaListStatus){SaveMediaListEntry(mediaId:$id,progress:$progress,status:$status){id}}"
    let current = media.mediaListEntry?.status == "REPEATING" ? "REPEATING" : "CURRENT"
    let saved = try? await AniListAccount.graphQL(mutation, variables: [
      "id": media.id, "progress": episode, "status": completes ? "COMPLETED" : current,
    ], token: token)
    return outcome(status: saved?.1)
  }
}
