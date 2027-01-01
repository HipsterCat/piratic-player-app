import CoreMediaServers
import Foundation

/// A viewer's Jellyfin server: sign-in (name and password, or Quick Connect, a code approved
/// in another Jellyfin app), favourites and the requests. An Emby server is the same client
/// with another `product`: Jellyfin began as its fork, and the few answers that differ are
/// asked by it. Films and series are `JellyfinLibrary.swift`; Live TV is the app's.
///
/// The calls are Jellyfin's REST API as strimr, Swiftfin and Sodalite use it (studied
/// 2026-12-04; GPL / MPL code, so this is our own): the `MediaBrowser` Authorization header
/// names the client and device, `/Users/AuthenticateByName` and `/QuickConnect/*` return an
/// `AccessToken`. The token never leaves the server's host.
public struct JellyfinClient: Sendable {
  /// Whose server it is, where the two differ (docs/providers/media-servers.md).
  public enum Product: Sendable { case jellyfin, emby }

  public let baseURL: URL
  public var token: String?
  public var userID: String?
  var product = Product.jellyfin
  /// The device the token was given to, when another of the viewer's devices signed in.
  var sessionDeviceID: String?
  /// Another one only in tests.
  var session = URLSession.shared

  public init(baseURL: URL, token: String? = nil, userID: String? = nil, product: Product = .jellyfin,
              sessionDeviceID: String? = nil) {
    self.baseURL = baseURL
    self.token = token
    self.userID = userID
    self.product = product
    self.sessionDeviceID = sessionDeviceID
  }

  public enum ClientError: Error, Equatable {
    case http(Int)
    case wrongCredentials
    case quickConnectDisabled
    case noStream
    case notJellyfin
    /// `ErrorCode` in PlaybackInfo: `NotAllowed`, `NoCompatibleStream`, `RateLimitExceeded`.
    case playback(String)
  }

  /// One per install: Jellyfin keys a session (and its token) to the device id.
  public static var deviceID: String {
    let key = "jellyfinDeviceIdentifier"
    if let id = UserDefaults.standard.string(forKey: key) { return id }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: key)
    return id
  }

  /// The device id sent with each call: the session's own.
  public var callingDeviceID: String { sessionDeviceID ?? Self.deviceID }

  // MARK: - Server

  public struct PublicInfo: Decodable, Sendable {
    public let serverName: String?
    public let id: String?
    public let version: String?
    public let productName: String?
    private enum CodingKeys: String, CodingKey {
      case serverName = "ServerName", id = "Id", version = "Version", productName = "ProductName"
    }

    /// Jellyfin names itself; Emby does not, but its versions stop at 4 where Jellyfin's
    /// start at 10. Nil when neither tells.
    public var product: Product? {
      if productName?.localizedCaseInsensitiveContains("jellyfin") == true { return .jellyfin }
      guard let major = version?.split(separator: ".").first.flatMap({ Int($0) }) else { return nil }
      return major < 10 ? .emby : .jellyfin
    }
  }

  public func publicInfo() async throws -> PublicInfo {
    let info: PublicInfo = try await get(["System", "Info", "Public"])
    guard info.id != nil else { throw ClientError.notJellyfin }
    return info
  }

  // MARK: - Sign in

  public struct Session: Sendable {
    public let token: String
    public let userID: String
    public let userName: String
  }

  private struct AuthenticationResult: Decodable {
    struct User: Decodable {
      let id: String
      let name: String?
      private enum CodingKeys: String, CodingKey { case id = "Id", name = "Name" }
    }
    let accessToken: String
    let user: User
    private enum CodingKeys: String, CodingKey { case accessToken = "AccessToken", user = "User" }
  }

  public func signIn(user: String, password: String) async throws -> Session {
    struct Body: Encodable {
      let Username: String
      let Pw: String
    }
    do {
      let result: AuthenticationResult = try await send(["Users", "AuthenticateByName"], method: "POST",
                                                        body: Body(Username: user, Pw: password))
      return Session(token: result.accessToken, userID: result.user.id, userName: result.user.name ?? user)
    } catch ClientError.http(let code) where code == 401 || code == 400 {
      throw ClientError.wrongCredentials
    }
  }

  public struct QuickConnect: Decodable, Sendable {
    public let secret: String
    public let code: String
    public let authenticated: Bool?
    private enum CodingKeys: String, CodingKey { case secret = "Secret", code = "Code", authenticated = "Authenticated" }
  }

  public func startQuickConnect() async throws -> QuickConnect {
    do {
      return try await send(["QuickConnect", "Initiate"], method: "POST", body: Optional<String>.none)
    } catch ClientError.http(let code) where code == 401 || code == 403 || code == 404 {
      throw ClientError.quickConnectDisabled
    }
  }

  public func quickConnectState(secret: String) async throws -> QuickConnect {
    try await get(["QuickConnect", "Connect"], query: [URLQueryItem(name: "Secret", value: secret)])
  }

  public func finishQuickConnect(secret: String) async throws -> Session {
    struct Body: Encodable { let Secret: String }
    let result: AuthenticationResult = try await send(["Users", "AuthenticateWithQuickConnect"], method: "POST",
                                                      body: Body(Secret: secret))
    return Session(token: result.accessToken, userID: result.user.id, userName: result.user.name ?? "Jellyfin")
  }

  public func signOut() async {
    _ = try? await sendRaw(["Sessions", "Logout"], method: "POST", body: nil)
  }

  /// AVPlayer sends no headers of ours, so a stream from the server carries the token in its
  /// address: `ApiKey`, the one name every Jellyfin takes (12 answers `api_key` with a 401),
  /// and `api_key` for Emby, whose files answer the other with a 401.
  public func withToken(_ url: URL) -> URL {
    guard let token, Self.sameOrigin(url, baseURL),
          var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    var items = parts.queryItems ?? []
    if !items.contains(where: { ["api_key", "apikey"].contains($0.name.lowercased()) }) {
      items.append(URLQueryItem(name: product == .emby ? "api_key" : "ApiKey", value: token))
    }
    parts.queryItems = items
    return parts.url ?? url
  }

  /// A path the server answered with («/videos/…»). It is relative to the server, which may
  /// itself live under a path («https://home.example/jellyfin»).
  public func address(ofServerPath path: String) -> URL? {
    if let url = URL(string: path), url.scheme != nil { return url }
    var base = baseURL.absoluteString
    while base.hasSuffix("/") { base.removeLast() }
    return URL(string: base + (path.hasPrefix("/") ? path : "/" + path))
  }

  /// Scheme, host and effective port all match: the token goes to this server only.
  private static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
    func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
    return lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
      && lhs.host?.lowercased() == rhs.host?.lowercased()
      && port(lhs) == port(rhs)
  }

  /// Jellyfin's dates carry seven fractional digits («2026-12-04T19:00:00.0000000Z»).
  public static func date(_ text: String) -> Date? {
    let plain = ISO8601DateFormatter()
    if let date = plain.date(from: text) { return date }
    guard let dot = text.firstIndex(of: ".") else { return nil }
    let zone = text[dot...].drop { $0.isNumber || $0 == "." }
    return plain.date(from: String(text[..<dot]) + (zone.isEmpty ? "Z" : String(zone)))
  }

  // MARK: - HTTP

  private var authorization: String {
#if os(tvOS)
    let device = "Apple TV"
#elseif os(macOS)
    let device = "Mac"
#else
    let device = "iPhone or iPad"
#endif
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    var value = "MediaBrowser Client=\"Piratic\", Device=\"\(device)\", DeviceId=\"\(callingDeviceID)\", Version=\"\(version)\""
    if let token { value += ", Token=\"\(token)\"" }
    return value
  }

  // MARK: Favourites (bookmarks mirrored from the device's «Закладки»)

  private struct ItemsPage: Decodable {
    struct Item: Decodable {
      let id: String
      let providerIDs: [String: String]?
      let userData: UserData?
      struct UserData: Decodable {
        let isFavorite: Bool?
        private enum CodingKeys: String, CodingKey { case isFavorite = "IsFavorite" }
      }
      private enum CodingKeys: String, CodingKey { case id = "Id", providerIDs = "ProviderIds", userData = "UserData" }
    }
    let items: [Item]
    let total: Int?
    private enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
  }

  /// The server's own item for a TMDB title, if its library has it, and whether it is a
  /// favourite. The answer is checked against the item's TMDB id: a server that ignores the
  /// filter lists anything.
  public func libraryItem(tmdbID: Int, isSeries: Bool) async throws -> (id: String, isFavorite: Bool)? {
    guard let userID else { return nil }
    // Some versions ignore `AnyProviderIdEquals` and list the whole library, so the pages
    // are read until the exact id turns up (capped, a huge library is not walked forever).
    let pageSize = 200
    var start = 0
    while start < 20_000 {
      let page: ItemsPage = try await get(["Items"], query: [
        URLQueryItem(name: "userId", value: userID),
        URLQueryItem(name: "Recursive", value: "true"),
        URLQueryItem(name: "IncludeItemTypes", value: isSeries ? "Series" : "Movie"),
        URLQueryItem(name: "AnyProviderIdEquals", value: "Tmdb.\(tmdbID)"),
        URLQueryItem(name: "HasTmdbId", value: "true"),
        URLQueryItem(name: "Fields", value: "ProviderIds"),
        URLQueryItem(name: "EnableUserData", value: "true"),
        URLQueryItem(name: "EnableImages", value: "false"),
        URLQueryItem(name: "StartIndex", value: String(start)),
        URLQueryItem(name: "Limit", value: String(pageSize)),
      ])
      if let match = page.items.first(where: { item in
        item.providerIDs?.first { $0.key.lowercased() == "tmdb" }?.value == String(tmdbID)
      }) { return (match.id, match.userData?.isFavorite ?? false) }
      start += pageSize
      if page.items.count < pageSize || start >= (page.total ?? 0) { return nil }
    }
    return nil
  }

  /// Marks or unmarks a favourite: `/UserFavoriteItems/{id}` (Jellyfin 10.9+), else the older
  /// `/Users/{user}/FavoriteItems/{id}`, the only one Emby has.
  public func setFavorite(_ itemID: String, _ favorite: Bool) async throws {
    guard let userID else { return }
    let method = favorite ? "POST" : "DELETE"
    do {
      try await sendRaw(["UserFavoriteItems", itemID], method: method, body: nil,
                        query: [URLQueryItem(name: "userId", value: userID)])
    } catch ClientError.http(404) {
      try await sendRaw(["Users", userID, "FavoriteItems", itemID], method: method, body: nil)
    }
  }

  public func get<Value: Decodable>(_ path: [String], query: [URLQueryItem] = []) async throws -> Value {
    let data = try await sendRaw(path, method: "GET", body: nil, query: query)
    return try JSONDecoder().decode(Value.self, from: data)
  }

  public func send<Value: Decodable, Body: Encodable>(_ path: [String], method: String, body: Body?,
                                                      query: [URLQueryItem] = []) async throws -> Value {
    let data = try await sendRaw(path, method: method, body: try body.map { try JSONEncoder().encode($0) }, query: query)
    return try JSONDecoder().decode(Value.self, from: data)
  }

  @discardableResult
  public func sendRaw(_ path: [String], method: String, body: Data?, query: [URLQueryItem] = []) async throws -> Data {
    var url = baseURL
    for component in path { url.append(path: component) }
    if !query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      parts.queryItems = query
      url = parts.url ?? url
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = 20
    request.setValue(authorization, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: request, delegate: NoDowngradeRedirects.shared)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw ClientError.http(status) }
    return data
  }
}
