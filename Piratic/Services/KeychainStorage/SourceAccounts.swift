//
//  SourceAccounts.swift
//  Piratic
//
//  The viewer's own accounts at playback sources other than kino.pub, connected from
//  «Добавить источник» (`AddSourceSheet`, Sasha 2026-12-05): soap4.me with login and
//  password, sakh.tv and Filmix with their device codes. The sessions follow the viewer through
//  iCloud Keychain (Sasha 2026-12-22: signed in once, signed in everywhere). Only kino.pub's
//  stays on one device: it rotates its token and counts devices (`KeychainStorageImpl`).
//
//  Filmix's token is used for playback (720p signed in, more with PRO; 480p without it);
//  soap4.me plays through the viewer's own account when signed in (`Soap4meAccountClient`,
//  Sasha 2026-12-13), else through the worker's on the owner's devices; sakh.tv not at all.
//

import CoreMediaServers
import Foundation
import KinoPubBackend
import Observation
import OSLog
import PiraticLogging
import PiraticMetadata
import ProviderFilmix
import ProviderLampac
import ProviderSoap4me

// MARK: - Shared session

/// A source's session in iCloud Keychain. Builds before 2026-12-22 kept it on one device under
/// `service`, and still pull a synced item found there back to themselves; hence a name of its
/// own (`….shared`). The old item is copied over once per install and left where it is: an
/// older build beside this one (TestFlight next to Xcode on a Mac) still signs in with it.
final class SharedSourceSession<Value: Codable & Sendable>: Sendable {
  private let shared: KeychainStorageImpl
  private let old: KeychainStorageImpl
  private let key: String
  /// Completes an old item before other devices see it.
  private let adopt: @Sendable (Value) -> Value
  /// This install already had its chance to copy the old item: from then on an empty shared
  /// place means the viewer signed out, here or elsewhere.
  private let isMoved: @Sendable () -> Bool
  private let markMoved: @Sendable () -> Void

  convenience init(service: String, key: String, adopt: @escaping @Sendable (Value) -> Value = { $0 }) {
    let flag = "sourceSessionShared.\(service)"
    self.init(shared: KeychainStorageImpl(service: service + ".shared"),
              old: KeychainStorageImpl(service: service, syncsAcrossDevices: false), key: key, adopt: adopt,
              isMoved: { UserDefaults.standard.bool(forKey: flag) },
              markMoved: { UserDefaults.standard.set(true, forKey: flag) })
  }

  init(shared: KeychainStorageImpl, old: KeychainStorageImpl, key: String,
       adopt: @escaping @Sendable (Value) -> Value = { $0 },
       isMoved: @escaping @Sendable () -> Bool, markMoved: @escaping @Sendable () -> Void) {
    self.shared = shared
    self.old = old
    self.key = key
    self.adopt = adopt
    self.isMoved = isMoved
    self.markMoved = markMoved
  }

  var value: Value? {
    let key = Key<Value>(rawValue: key)
    if let value: Value = shared.object(for: key) {
      if !isMoved() { markMoved() }
      return value
    }
    guard !isMoved(), let item: Value = old.object(for: key) else { return nil }
    let value = adopt(item)
    shared.setObject(value, for: key)
    // Asked again next time unless the new place really has it.
    if (shared.object(for: key) as Value?) != nil { markMoved() }
    return value
  }

  func set(_ value: Value?) {
    shared.setObject(value, for: Key<Value>(rawValue: key))
    markMoved()
    // A sign-out ends the session at the service: an older build must not keep it.
    if value == nil { old.setObject(nil as Value?, for: Key<Value>(rawValue: key)) }
  }
}

// MARK: - soap4.me

/// soap4.me signs in as its own TVML app does (a-ignatov-parc/tvos-soap4.me, and our
/// worker's `soap4meauth.js`): `GET auth/check/` hands out an anonymous token and a
/// PHPSESSID cookie; `POST auth/ {login, password}` with both answers the account's token.
/// Later calls need that token AND the cookie (docs/providers/soap4me.md).
@Observable
@MainActor
final class Soap4meAccount {
  static let shared = Soap4meAccount()

  struct Session: Codable, Sendable {
    var token: String
    var cookies: [String: String]
    var login: String
    /// The subscription's end, when soap4.me says it.
    var till: Date?
    var syncFollows: Bool? = nil
  }

  enum SignInError: LocalizedError, Equatable {
    case wrongCredentials
    case http(Int)
    case unreachable

    var errorDescription: String? {
      switch self {
      case .wrongCredentials: "Source_Soap4me_Error_Credentials".localized
      case .http(let status): String(format: "Account_Error_HTTP".localized, "soap4.me", status)
      case .unreachable: String(format: "Account_Error_Network".localized, "soap4.me")
      }
    }

    /// What a sign-in without `ok` means. soap4.me's own words («forbiden») never reach the
    /// viewer. `isAnswer`: soap4.me's JSON came back; a bare 403 is a block page on the way.
    static func refusal(status: Int, isAnswer: Bool) -> SignInError {
      switch status {
      case 200, 400, 401, 403, 422: isAnswer ? .wrongCredentials : .http(status)
      default: .http(status)
      }
    }
  }

  private(set) var session: Session? = Soap4meAccount.storage.value
  var isSignedIn: Bool { session != nil }

  /// The viewer's own account for playback, read straight from the Keychain so the player
  /// (off the main actor) can save progress with it. Nil when not signed in.
  nonisolated static var client: Soap4meAccountClient? {
    storage.value.map {
      Soap4meAccountClient(session: .init(token: $0.token, cookies: $0.cookies))
    }
  }

  /// soap4.me stopped taking the token (401): the session is dropped so Settings offers to
  /// sign in again, instead of every play failing the same way. `token`: the refused one, so
  /// a late refusal never costs the viewer a session signed in since.
  func expire(token: String) {
    // Another device may have signed in again: its session is the one to keep.
    reload()
    guard session?.token == token else { return }
    Self.storage.set(nil)
    session = nil
  }

  /// Another device may have signed in or out since this object read the Keychain.
  func reload() {
    let stored = Self.storage.value
    if stored?.token != session?.token || stored?.syncFollows != session?.syncFollows { session = stored }
  }

  nonisolated private static let storage = SharedSourceSession<Session>(service: "com.soda.kinopub.soap4me", key: "session")
  nonisolated static let api = URL(string: "https://api.soap4uand.me/v2/")!
  nonisolated private static let userAgent = "ATV: soap4atv 1.0"

  func signIn(login: String, password: String) async throws {
    var jar: [String: String] = [:]
    do {
      let (checkData, _) = try await Self.call("auth/check/", jar: &jar)
      let anonymous = Self.json(checkData)?["token"] as? String
      let (data, status) = try await Self.call("auth/", method: "POST", token: anonymous, jar: &jar,
                                               form: ["login": login, "password": password])
      let object = Self.json(data)
      let answer = object ?? [:]
      guard Self.isTrue(answer["ok"]), let token = (answer["token"] as? String) ?? anonymous else {
        Logger.app.info("soap4.me sign-in refused: HTTP \(status), \(answer["msg"] as? String ?? "no message")")
        throw SignInError.refusal(status: status, isAnswer: object != nil)
      }
      let till = (answer["till"] as? NSNumber)?.doubleValue ?? Double(answer["till"] as? String ?? "")
      let session = Session(token: token, cookies: jar,
                            login: (answer["login"] as? String) ?? login,
                            till: till.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
      // The form closed while soap4.me answered: nothing is kept.
      try Task.checkCancellation()
      Self.storage.set(session)
      self.session = session
    } catch let error as SignInError {
      throw error
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw SignInError.unreachable
    }
  }

  func setFollowSync(_ enabled: Bool) {
    reload()
    guard var session else { return }
    session.syncFollows = enabled
    Self.storage.set(session)
    self.session = session
    if enabled {
#if !os(tvOS)
      NotificationPermission.shared.requestInContext()
#endif
      NewEpisodesBackgroundRefresh.schedule()
      Task {
        let context = AppContext.shared
        if (context.accessTokenService.token() as AccessToken?) != nil {
          await WatchingListCache.shared.refreshFollowed(using: context.contentService)
        }
        await Soap4meFollowCheck.run(force: true)
      }
    }
  }

  func signOut() {
    if let session {
      let cookies = session.cookies
      let token = session.token
      Task.detached {
        var jar = cookies
        _ = try? await Self.call("auth/logout/", method: "POST", token: token, jar: &jar)
      }
    }
    Self.storage.set(nil)
    session = nil
  }

  // MARK: HTTP

  /// One call as the TVML app makes it; `jar` collects the Set-Cookie pairs.
  nonisolated private static func call(_ path: String, method: String = "GET", token: String? = nil,
                                       jar: inout [String: String],
                                       form: [String: String]? = nil) async throws -> (Data, Int) {
    var request = URLRequest(url: api.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = 20
    request.httpShouldHandleCookies = false
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue(userAgent, forHTTPHeaderField: "X-User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token { request.setValue(token, forHTTPHeaderField: "X-Api-Token") }
    if !jar.isEmpty {
      request.setValue(jar.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; "),
                       forHTTPHeaderField: "Cookie")
    }
    if let form {
      var components = URLComponents()
      components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
      // `+` and `&` inside a password must arrive as themselves.
      let body = components.percentEncodedQuery?
        .replacingOccurrences(of: "+", with: "%2B") ?? ""
      request.httpBody = Data(body.utf8)
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    }
    // The password never follows a redirect down to plain HTTP.
    let (data, response) = try await URLSession.shared.resolvedData(for: request, delegate: NoDowngradeRedirects.shared)
    let http = response as? HTTPURLResponse
    if let http, let url = http.url {
      let fields = http.allHeaderFields.reduce(into: [String: String]()) { result, pair in
        if let key = pair.key as? String, let value = pair.value as? String { result[key] = value }
      }
      for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
        jar[cookie.name] = cookie.value
      }
    }
    return (data, http?.statusCode ?? 0)
  }

  nonisolated private static func json(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  nonisolated private static func isTrue(_ value: Any?) -> Bool {
    switch value {
    case let flag as Bool: flag
    case let number as NSNumber: number.intValue != 0
    case let text as String: text == "1" || text.lowercased() == "true"
    default: false
    }
  }
}

// MARK: - sakh.tv

private struct SakhTVStored: Codable, Sendable {
  var token: String
  var name: String
}

/// sakh.tv's device code, the flow without a captcha (docs/providers/sakhtv.md): a guest
/// token from `v1/users/get_token`, with it a five-character code from
/// `v1/users/get_device_code`; the viewer enters it at sakh.tv/user/devices and
/// `v1/users/get` turns into their account (id ≠ 0). The token then is theirs, long-lived.
@Observable
@MainActor
final class SakhTVAccount: AccountSigningIn {
  static let shared = SakhTVAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = SakhTVAccount.storage.value?.name
  var isSignedIn: Bool { username != nil }

  nonisolated private static let storage = SharedSourceSession<SakhTVStored>(service: "com.soda.kinopub.sakhtv", key: "token")
  nonisolated static var storedToken: String? { storage.value?.token }

  /// Another device may have signed in or out since this object read the Keychain.
  func reload() {
    let name = Self.storage.value?.name
    if name != username { username = name }
  }

  private let api = URL(string: "https://sakh.tv/api/")!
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

  func signOut() {
    cancelSignIn()
    if let token = Self.storedToken {
      let request = self.request("v1/users/logout", token: token)
      Task.detached { _ = try? await URLSession.shared.data(for: request) }
    }
    Self.storage.set(nil)
    username = nil
  }

  private func runSignIn() async {
    guard !Task.isCancelled else { return }
    signIn = .requestingCode
    do {
      guard let guest = Self.string(try await get("v1/users/get_token"), "token"), !guest.isEmpty,
            let code = Self.string(try await get("v1/users/get_device_code", token: guest), "code"),
            !code.isEmpty else { throw URLError(.cannotParseResponse) }
      var link = URLComponents(string: "https://sakh.tv/user/devices")!
      link.queryItems = [URLQueryItem(name: "code", value: code)]
      // The site names no lifetime for the code; ten minutes, then a new one.
      let expiresAt = Date().addingTimeInterval(600)
      // Cancelled while the code arrived: a stale code would stop the next open from asking.
      guard !Task.isCancelled else { return }
      signIn = .awaitingUser(code: code, url: link.url!, expiresAt: expiresAt)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(3))
        let user: [String: Any]
        do {
          user = try await get("v1/users/get", token: guest)
        } catch let error as HTTPError where error.status == 403 {
          // A refusal (a blocked account, for one) does not pass by waiting.
          throw error
        } catch {
          continue
        }
        let id = Self.int(user, "id") ?? 0
        guard id != 0 else { continue }
        let name = ["login", "name", "username", "email"].lazy.compactMap { Self.string(user, $0) }
          .first { !$0.isEmpty } ?? "sakh.tv"
        // Cancelled or replaced while this poll was in flight: nothing is kept.
        guard !Task.isCancelled else { return }
        Self.storage.set(SakhTVStored(token: guest, name: name))
        username = name
        signIn = .idle
        return
      }
      guard !Task.isCancelled else { return }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch {
      // A cancelled request throws URLError(.cancelled), not CancellationError.
      if Task.isCancelled { return }
      signIn = .failed(Self.message(for: error))
    }
  }

  /// sakh.tv answered, but with this status instead of data.
  struct HTTPError: Error {
    let status: Int
  }

  /// A site that refuses is not a broken connection: sakh.tv answers 403 «denied» to the very
  /// first call from an address it does not let in (measured 2026-12-22).
  static func message(for error: any Error) -> String {
    guard let status = (error as? HTTPError)?.status else {
      return String(format: "Account_Error_Network".localized, "sakh.tv")
    }
    let format = status == 401 || status == 403 ? "Account_Error_Refused" : "Account_Error_HTTP"
    return String(format: format.localized, "sakh.tv", status)
  }

  // MARK: HTTP

  private func request(_ path: String, token: String? = nil) -> URLRequest {
    var request = URLRequest(url: api.appending(path: path))
    request.timeoutInterval = 20
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token { request.setValue(token, forHTTPHeaderField: "Authorization") }
    return request
  }

  /// The answer's object (unwrapped from `data` / `user` / `result` when it comes wrapped).
  private func get(_ path: String, token: String? = nil) async throws -> [String: Any] {
    let (data, response) = try await URLSession.shared.resolvedData(for: request(path, token: token))
    if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw HTTPError(status: status) }
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      throw URLError(.cannotParseResponse)
    }
    for wrapper in ["data", "user", "result"] {
      if let inner = object[wrapper] as? [String: Any] { return inner.merging(object) { inner, _ in inner } }
    }
    return object
  }

  private static func string(_ object: [String: Any], _ key: String) -> String? {
    switch object[key] {
    case let text as String: text
    case let number as NSNumber: number.stringValue
    default: nil
    }
  }

  private static func int(_ object: [String: Any], _ key: String) -> Int? {
    switch object[key] {
    case let number as NSNumber: number.intValue
    case let text as String: Int(text)
    default: nil
    }
  }
}

// MARK: - Filmix

private struct FilmixStored: Codable, Sendable {
  var token: String
  var name: String
  var isPro: Bool
  /// The device id the token was given to: Filmix ties the two, so both travel together.
  /// Nil only in an item an older build kept.
  var deviceID: String?
}

/// Filmix's device code (its Android app's flow, `FilmixClient`): `token_request` gives a
/// code and a four-character `user_code`; the viewer enters it at filmix.my/consoles and the
/// code becomes this device's token. `user_profile` answers `{}` until then. Without an
/// account Filmix plays 480p only; an account 720, PRO above (measured 2026-12-08).
@Observable
@MainActor
final class FilmixAccount: AccountSigningIn {
  static let shared = FilmixAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = FilmixAccount.storage.value?.name
  private(set) var isPro: Bool = FilmixAccount.storage.value?.isPro ?? false
  var isSignedIn: Bool { username != nil }

  nonisolated private static let storage = SharedSourceSession<FilmixStored>(
    service: "com.soda.kinopub.filmix", key: "token",
    // An old item was made on this device: its id goes along.
    adopt: { item in
      var item = item
      item.deviceID = item.deviceID ?? installDeviceID
      return item
    })
  nonisolated static var storedToken: String? { storage.value?.token }

  /// Another device may have signed in or out since this object read the Keychain.
  func reload() {
    let item = Self.storage.value
    if item?.name != username { username = item?.name }
    if (item?.isPro ?? false) != isPro { isPro = item?.isPro ?? false }
  }

  /// The device id to call Filmix with: the session's, else this install's.
  nonisolated static var deviceID: String { storage.value?.deviceID ?? installDeviceID }

  nonisolated private static var installDeviceID: String {
    let key = "filmixDeviceID"
    if let kept = UserDefaults.standard.string(forKey: key), kept.count == 16 { return kept }
    let made = FilmixClient.newDeviceID()
    UserDefaults.standard.set(made, forKey: key)
    return made
  }

  /// The best quality this device plays now: 480 without an account.
  var qualityLimit: Int {
    guard isSignedIn else { return FilmixClient.guestQuality }
    return isPro ? FilmixClient.proQuality : FilmixClient.accountQuality
  }

  @ObservationIgnored private var refreshedToken: String?

  /// PRO is bought or runs out after the sign-in: asked again once a run, so the quality
  /// follows the account. An answer that names no account changes nothing.
  func refreshProfile() {
    guard let stored = Self.storage.value, refreshedToken != stored.token else { return }
    refreshedToken = stored.token
    Task {
      guard let profile = try? await FilmixClient.profile(token: stored.token, deviceID: stored.deviceID ?? Self.deviceID),
            profile.login != nil else {
        refreshedToken = nil
        return
      }
      Logger.app.notice("filmix account: pro=\(profile.isPro) \(profile.proFields, privacy: .public)")
      guard var current = Self.storage.value, current.token == stored.token, current.isPro != profile.isPro else { return }
      current.isPro = profile.isPro
      Self.storage.set(current)
      isPro = profile.isPro
    }
  }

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

  func signOut() {
    cancelSignIn()
    Self.storage.set(nil)
    username = nil
    isPro = false
  }

  private func runSignIn() async {
    guard !Task.isCancelled else { return }
    signIn = .requestingCode
    let device = Self.deviceID
    do {
      let request = try await FilmixClient.tokenRequest(deviceID: device)
      guard !Task.isCancelled else { return }
      signIn = .awaitingUser(code: request.userCode, url: FilmixClient.consolesURL, expiresAt: request.expiresAt)
      while Date() < request.expiresAt {
        try await Task.sleep(for: .seconds(3))
        guard let profile = try? await FilmixClient.profile(token: request.code, deviceID: device) else { continue }
        // Cancelled or replaced while this poll was in flight: nothing is kept.
        guard !Task.isCancelled else { return }
        let name = profile.login ?? "Filmix"
        Self.storage.set(FilmixStored(token: request.code, name: name, isPro: profile.isPro, deviceID: device))
        username = name
        isPro = profile.isPro
        signIn = .idle
        return
      }
      guard !Task.isCancelled else { return }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch {
      if Task.isCancelled { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "Filmix"))
    }
  }
}

// MARK: - Lampac

private extension Key where Value == LampacServer {
  static var lampacServer: Key<LampacServer> { .init(rawValue: "server") }
  /// «Наш» server, handed out by the worker to the TestFlight build (`refreshBuiltIn`).
  static var lampacBuiltInServer: Key<LampacServer> { .init(rawValue: "builtInServer") }
}

/// The viewer's own Lampac server (lampac-nextgen/lampac): its address and the key its
/// `accsdb` knows them by (Sasha 2026-12-11: Rezka, Kodik, Collaps through his Lampac).
/// Lampac does each site's work; the app asks it which sources carry a title and plays what
/// they give (`LampacClient`). Unlike the other sources it follows the viewer through iCloud
/// Keychain: an address and a fixed key are not a session that rotates or counts devices,
/// and a new Mac came up without it (2026-12-15). A copy kept on this device only by an
/// older build moves to iCloud on its first read (`KeychainStorageImpl.object`).
@Observable
@MainActor
final class LampacAccount {
  static let shared = LampacAccount()

  enum ConnectError: LocalizedError {
    case badAddress
    case refused
    case unreachable

    var errorDescription: String? {
      switch self {
      case .badAddress: "Source_Lampac_Error_Address".localized
      case .refused: "Source_Lampac_Error_Key".localized
      case .unreachable: String(format: "Account_Error_Network".localized, "Lampac")
      }
    }
  }

  /// The server the viewer connected themselves; it wins over the built-in one.
  private(set) var ownServer: LampacServer? = LampacAccount.storage.object(for: .lampacServer)
  /// «Наш» Lampac (Sasha 2026-12-13): every copy of the TestFlight build gets the owner's server
  /// from the worker (`GET /v1/lampac/server` with the build's app key), no typing. Off once the
  /// viewer disconnects it in Settings. The owner's devices get it with their admin token, so
  /// a local build has it too (Sasha 2026-12-22).
  private(set) var builtInServer: LampacServer? = LampacAccount.builtInIfOn
  /// The one everything asks, from memory: a Keychain read on the main thread took ~18 ms of
  /// every title opened on the Mac (2026-12-27).
  var server: LampacServer? { ownServer ?? builtInServer }
  var isSignedIn: Bool { server != nil }
  /// Whether the server in use is the built-in one.
  var usesBuiltIn: Bool { ownServer == nil && builtInServer != nil }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.lampac")
  nonisolated private static let builtInOffKey = "lampacBuiltInOff"
  nonisolated private static var builtInIfOn: LampacServer? {
    UserDefaults.standard.bool(forKey: builtInOffKey) ? nil : storage.object(for: .lampacBuiltInServer)
  }

  /// Asks the worker for the built-in server (at launch, and when an admin token is entered);
  /// kept in the Keychain so it works offline and when the worker is slow. A build with neither
  /// the app key nor an admin token asks nothing. A 404 to the app key (retired, the server
  /// gone) drops it; one to an admin token may be a mistyped token, and changes nothing.
  func refreshBuiltIn() async {
    // The server may have changed on another device since this object read it (iCloud
    // Keychain): settings show what playback will use.
    reload()
    let appKey = (Bundle.main.object(forInfoDictionaryKey: "PiraticAppKey") as? String)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .flatMap { $0.isEmpty || $0.hasPrefix("$(") ? nil : $0 }
    let adminToken = WorkerImageAdminTokenStore.token
    guard appKey != nil || adminToken != nil,
          let base = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:)) else { return }
    var request = URLRequest(url: base.appending(path: "v1/lampac/server"))
    request.timeoutInterval = 15
    if let appKey { request.setValue(appKey, forHTTPHeaderField: "X-Piratic-App-Key") }
    if let adminToken { request.setValue("Bearer \(adminToken)", forHTTPHeaderField: "Authorization") }
    guard let (data, response) = try? await URLSession.shared.resolvedData(for: request),
          let status = (response as? HTTPURLResponse)?.statusCode else { return }
    struct Answer: Decodable { let address: String; let uid: String }
    let server: LampacServer?
    if status == 200, let answer = try? JSONDecoder().decode(Answer.self, from: data),
       let url = Self.serverURL(from: answer.address) {
      server = LampacServer(baseURL: url, uid: answer.uid)
    } else if status == 404, appKey != nil {
      server = nil
    } else {
      return
    }
    guard server != Self.storage.object(for: .lampacBuiltInServer) else { return }
    if usesBuiltIn { LampacPlaybackHistory.shared.clear() }
    Self.storage.setObject(server, for: .lampacBuiltInServer)
    builtInServer = Self.builtInIfOn
  }

  /// A new admin token opens «наш» Lampac at once. Settings store it on every keystroke, so
  /// the worker is asked once typing stops.
  func adminTokenChanged() {
    adminTokenRefresh?.cancel()
    adminTokenRefresh = Task {
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      await refreshBuiltIn()
    }
  }

  @ObservationIgnored private var adminTokenRefresh: Task<Void, Never>?

  /// Re-reads the viewer's server: another device may have changed it through iCloud
  /// Keychain since this object read it. At launch, when Settings shows it, and before a
  /// disconnect, so the server removed is the one playback uses.
  func reload() {
    let stored = Self.storage.object(for: .lampacServer)
    if stored != ownServer { ownServer = stored }
    let builtIn = Self.builtInIfOn
    if builtIn != builtInServer { builtInServer = builtIn }
  }

  /// Turns the built-in server back on after a disconnect.
  func useBuiltIn() {
    UserDefaults.standard.set(false, forKey: Self.builtInOffKey)
    builtInServer = Self.builtInIfOn
  }

  /// Whether this build has a built-in server to offer (Settings «Подключить наш»).
  var hasBuiltIn: Bool { Self.storage.object(for: .lampacBuiltInServer) != nil }

  /// «89.110.70.54:9118», «lampac.example.com», a full URL: http when no scheme is typed
  /// (Lampac listens on plain http unless put behind a proxy).
  nonisolated static func serverURL(from text: String) -> URL? {
    var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    while text.hasSuffix("/") { text.removeLast() }
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "http://" + text }
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
    return url
  }

  /// Checks the server with a title every Lampac has sources for (Дюна, 2021) and keeps it
  /// once it lists some. A private server without the right key answers an object, not a list.
  func connect(address: String, key: String) async throws {
    guard let url = Self.serverURL(from: address) else { throw ConnectError.badAddress }
    let server = LampacServer(baseURL: url, uid: key)
    let probe = LampacQuery(kinopoiskID: 409424, imdbID: "tt1160419", title: "Дюна", originalTitle: "Dune",
                            year: 2021, isSeries: false)
    let balancers: [LampacBalancer]
    do {
      balancers = try await LampacClient.balancers(for: probe, server: server)
    } catch is CancellationError {
      throw CancellationError()
    } catch let error as URLError where error.code == .userAuthenticationRequired {
      throw ConnectError.refused
    } catch is DecodingError {
      throw ConnectError.refused
    } catch let error as NSError where error.domain == NSCocoaErrorDomain {
      // Not JSON at all: something else answers at this address.
      throw ConnectError.badAddress
    } catch {
      throw ConnectError.unreachable
    }
    guard !balancers.isEmpty else { throw ConnectError.refused }
    try Task.checkCancellation()
    LampacPlaybackHistory.shared.clear()
    Self.storage.setObject(server, for: .lampacServer)
    ownServer = server
  }

  /// Disconnects the server in use: the viewer's own (the built-in one, if any, takes over),
  /// else the built-in one, which stays off until `useBuiltIn`.
  func signOut() {
    LampacPlaybackHistory.shared.clear()
    reload()
    if ownServer != nil {
      Self.storage.setObject(nil as LampacServer?, for: .lampacServer)
      ownServer = nil
    } else {
      UserDefaults.standard.set(true, forKey: Self.builtInOffKey)
      builtInServer = nil
    }
  }
}

// MARK: - All of them

/// Re-reads every source's session after iCloud Keychain may have brought a change.
@MainActor
enum SourceAccounts {
  static func reload() {
    Soap4meAccount.shared.reload()
    SakhTVAccount.shared.reload()
    FilmixAccount.shared.reload()
    LampacAccount.shared.reload()
  }
}
