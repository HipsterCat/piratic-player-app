import CoreModels
import Foundation

/// The viewer's CUB sign-in (cub.best, Lampa's sync service): its device code and the token after
/// it. The app is registered without a secret; docs: piratic-watch, providers/cub.
///
/// A refresh token works once, and a used one sent again revokes all of the app's tokens: so the
/// token is kept on this device alone, and every caller waits for the one renewal under way.
public actor CubSession {
  public static let apiURL = URL(string: "https://cub.best/api")!
  /// What the app does there and no more, by CUB's terms. Reading bookmarks finds the one to remove.
  public static let scope = "profile scrobble history:write bookmarks:read bookmarks:write"

  public struct Token: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    /// The app it was given to: it is renewed by the same one.
    public var clientID: String

    public init(accessToken: String, refreshToken: String?, expiresAt: Date, clientID: String) {
      self.accessToken = accessToken
      self.refreshToken = refreshToken
      self.expiresAt = expiresAt
      self.clientID = clientID
    }
  }

  public struct DeviceCode: Decodable, Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURI: String?
    public let verificationURIComplete: String?
    public let expiresIn: Double?
    public let interval: Double?

    enum CodingKeys: String, CodingKey {
      case deviceCode = "device_code"
      case userCode = "user_code"
      case verificationURI = "verification_uri"
      case verificationURIComplete = "verification_uri_complete"
      case expiresIn = "expires_in"
      case interval
    }
  }

  public enum Poll: Equatable, Sendable { case waiting, slower, signedIn(Token), declined, expired }

  public struct Refusal: Error, Equatable {
    public let status: Int
    public init(status: Int) { self.status = status }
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

    func token(clientID: String) -> Token? {
      guard let accessToken, !accessToken.isEmpty else { return nil }
      return Token(accessToken: accessToken, refreshToken: refreshToken,
                   expiresAt: Date().addingTimeInterval(expiresIn ?? 86_400), clientID: clientID)
    }
  }

  private let load: @Sendable () -> Token?
  private let save: @Sendable (Token?) -> Bool
  /// The viewer disconnected the app on CUB's site, or the sign-in ran out.
  private let lost: @Sendable () async -> Void
  private let send: @Sendable (URLRequest) async throws -> (Data, Int)
  private var renewal: Task<TrackerAccess, Never>?

  public init(load: @escaping @Sendable () -> Token?, save: @escaping @Sendable (Token?) -> Bool,
              lost: @escaping @Sendable () async -> Void,
              send: @escaping @Sendable (URLRequest) async throws -> (Data, Int) = TrackerConnection.network) {
    self.load = load
    self.save = save
    self.lost = lost
    self.send = send
  }

  // MARK: Signing in

  public func requestCode(clientID: String) async throws -> DeviceCode {
    let (data, status) = try await send(Self.request("oauth/device/code", ["client_id": clientID, "scope": Self.scope]))
    guard status == 200, let code = try? JSONDecoder().decode(DeviceCode.self, from: data) else {
      throw Refusal(status: status)
    }
    return code
  }

  public func poll(_ code: DeviceCode, clientID: String) async throws -> Poll {
    let (data, status) = try await send(Self.request("oauth/token", [
      "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
      "device_code": code.deviceCode, "client_id": clientID,
    ]))
    let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data)
    if let token = answer?.token(clientID: clientID) { return .signedIn(token) }
    switch answer?.error {
    case "authorization_pending": return .waiting
    case "slow_down", "too_many_requests": return .slower
    case "access_denied": return .declined
    case "expired_token": return .expired
    // A server that is down for a moment does not end the sign-in.
    case _ where status >= 500: return .waiting
    default: throw Refusal(status: status)
    }
  }

  // MARK: The token

  /// A token good for a while yet, renewed first when it is about to lapse.
  public func access() async -> TrackerAccess {
    if let renewal { return await renewal.value }
    guard let token = load() else { return .signedOut }
    if token.expiresAt.timeIntervalSinceNow > 60 * 60 { return .token(token.accessToken) }
    let task = Task { await renew(token) }
    renewal = task
    let access = await task.value
    renewal = nil
    return access
  }

  /// CUB says the token is no longer good (700): the next call renews it, or learns it is gone.
  public func refused(_ accessToken: String) {
    guard renewal == nil, var token = load(), token.accessToken == accessToken else { return }
    token.expiresAt = .distantPast
    _ = save(token)
  }

  /// Takes the app off the account; the caller has already forgotten the token here.
  public func revoke(_ token: Token) async {
    _ = try? await send(Self.request("oauth/revoke", ["token": token.refreshToken ?? token.accessToken,
                                                      "client_id": token.clientID]))
  }

  private func renew(_ token: Token) async -> TrackerAccess {
    let current: TrackerAccess = token.expiresAt > Date() ? .token(token.accessToken) : .renewing
    guard let refresh = token.refreshToken else { return current }
    guard let (data, status) = try? await send(Self.request("oauth/token", [
      "grant_type": "refresh_token", "refresh_token": refresh, "client_id": token.clientID,
    ])) else { return current }
    // Signed out, or in to another account, while this was on its way.
    guard load()?.refreshToken == refresh else { return .signedOut }
    let answer = try? JSONDecoder().decode(TokenAnswer.self, from: data)
    if let renewed = answer?.token(clientID: token.clientID) {
      _ = save(renewed)
      return .token(renewed.accessToken)
    }
    guard status == 400 || status == 401, answer?.error == "invalid_grant" else { return current }
    _ = save(nil)
    await lost()
    return .signedOut
  }

  /// JSON, which CUB takes as well as a form: the network log hides tokens by their field names.
  private static func request(_ path: String, _ body: [String: String]) -> URLRequest {
    var request = URLRequest(url: apiURL.appending(path: path))
    request.httpMethod = "POST"
    CubTracker.headers().forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    request.httpBody = try? JSONSerialization.data(withJSONObject: body)
    return request
  }

  // MARK: The account

  /// The name to show: what `users/get` has of a name. Its answer is not in CUB's docs, so it is
  /// looked for under `user` and at the top.
  public static func name(in data: Data) -> String? {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    let places = [root["user"] as? [String: Any], root["result"] as? [String: Any], root].compactMap(\.self)
    for place in places {
      for key in ["nickname", "name", "login", "username", "email"] {
        if let name = place[key] as? String, !name.isEmpty { return name }
      }
    }
    return nil
  }
}
