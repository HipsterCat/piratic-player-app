import CoreMediaServers
import Foundation

/// A viewer's Plex Media Server: the servers their account reaches, the nearest address of
/// each, and the requests. Films and series are `PlexLibrary.swift`; Live TV is the app's.
///
/// The calls are Plex's as Plozz, strimr and Rivulet make them (studied 2026-12-04; GPL /
/// PolyForm code, so this is our own). `plex.tv/api/v2/resources` lists servers with their
/// connections (local, remote, relay) and a server token. Plex JSON is loose (numbers as
/// strings and back), so it is read as plain dictionaries.
public struct PlexServerClient: Sendable {
  public let baseURL: URL
  public let token: String
  /// `baseURL` is Plex's relay: about 1–2 Mbit/s, whatever the server and the viewer have.
  public var isRelay: Bool
  /// Another one only in tests.
  var session = URLSession.shared

  public enum ClientError: Error, Equatable {
    case noServer
    case unreachable
    case noStream
    case http(Int)
  }

  public init(baseURL: URL, token: String, isRelay: Bool = false) {
    self.baseURL = baseURL
    self.token = token
    self.isRelay = isRelay
  }

  /// One per install, as Plex asks; it names this device in the viewer's Plex account.
  public static var clientIdentifier: String {
    let key = "plexClientIdentifier"
    if let id = UserDefaults.standard.string(forKey: key) { return id }
    let id = UUID().uuidString
    UserDefaults.standard.set(id, forKey: key)
    return id
  }

  // MARK: - Servers of the account

  public struct Server: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let token: String
    public let connections: [Connection]
    public let owned: Bool

    public var addresses: [URL] { connections.map(\.url) }

    /// The addresses to try, the nearest first: at home, away, Plex's relay. Plain HTTP ones
    /// (the token travels in the clear) only when the viewer agreed; at home such an address
    /// then goes before any road over the internet.
    public func candidates(allowsInsecure: Bool) -> [Connection] {
      func rank(_ connection: Connection) -> Int {
        switch (connection.place, connection.isSecure) {
        case (.home, true): 0
        case (.home, false): 1
        case (.remote, true): 2
        case (.relay, true): 3
        case (.remote, false): 4
        case (.relay, false): 5
        }
      }
      return connections.filter { allowsInsecure || $0.isSecure }.sorted { rank($0) < rank($1) }
    }

    /// The addresses nearer than the one in use. One the server no longer publishes still
    /// answers, so it only gives way to an address of the server's own, not to the relay.
    public func candidates(nearerThan current: URL, allowsInsecure: Bool) -> [Connection] {
      let all = candidates(allowsInsecure: allowsInsecure)
      guard let place = all.firstIndex(where: { $0.url == current }) else { return all.filter { $0.place != .relay } }
      return Array(all[..<place])
    }
  }

  public typealias Connection = MediaServerAddress

  public static func servers(accountToken: String) async throws -> [Server] {
    var parts = URLComponents(string: "https://plex.tv/api/v2/resources")!
    parts.queryItems = [URLQueryItem(name: "includeHttps", value: "1"), URLQueryItem(name: "includeRelay", value: "1")]
    let data = try await request(parts.url!, token: accountToken)
    guard let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
    return list.compactMap { device in
      guard (device["provides"] as? String)?.contains("server") == true,
            let id = device["clientIdentifier"] as? String else { return nil }
      let connections = (device["connections"] as? [[String: Any]] ?? []).compactMap { connection -> Connection? in
        guard let url = (connection["uri"] as? String).flatMap(URL.init(string:)) else { return nil }
        let place: ServerReach = (connection["relay"] as? Bool) == true ? .relay
          : (connection["local"] as? Bool) == true ? .home : .remote
        return Connection(url: url, place: place)
      }
      return Server(id: id,
                    name: device["name"] as? String ?? "Plex",
                    token: device["accessToken"] as? String ?? accountToken,
                    connections: connections,
                    owned: (device["owned"] as? Bool) ?? false)
    }
  }

  /// The nearest of `candidates` where this very server answers. They are asked together, so
  /// the addresses at home cost a viewer who is away one timeout, not one each.
  public static func reachable(_ candidates: [Connection], of server: Server) async -> Connection? {
    await nearest(candidates) { await identity(at: $0.url) == server.id }
  }

  /// The first of `candidates` that answers, in their order: a farther one that was quicker
  /// waits until every nearer one has said no.
  static func nearest(_ candidates: [Connection],
                      answers: @escaping @Sendable (Connection) async -> Bool) async -> Connection? {
    await withTaskGroup(of: (Int, Bool).self) { group in
      for (offset, candidate) in candidates.enumerated() {
        group.addTask { (offset, await answers(candidate)) }
      }
      var answered: [Int: Bool] = [:]
      for await (offset, isThere) in group {
        answered[offset] = isThere
        for place in candidates.indices {
          guard let known = answered[place] else { break }
          if known {
            group.cancelAll()
            return candidates[place]
          }
        }
      }
      return nil
    }
  }

  /// The machine id of whatever answers there. Asked without the token: in another network a
  /// home address may belong to somebody else's machine.
  private static func identity(at address: URL) async -> String? {
    guard let data = try? await request(address.appending(path: "identity"), token: nil, timeout: 5),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return string((root["MediaContainer"] as? [String: Any])?["machineIdentifier"])
  }

  // MARK: - HTTP

  /// `waits`: how long each try stays silent before the next one is made, over a connection of
  /// its own. For reads only: a write could be done twice.
  public func json(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
                   waits: [TimeInterval] = [20]) async throws -> [String: Any] {
    let data = try await send(path, query: query, method: method, waits: waits)
    let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    return root?["MediaContainer"] as? [String: Any] ?? [:]
  }

  /// For a call whose answer is empty or not JSON.
  @discardableResult
  func send(_ path: String, query: [URLQueryItem] = [], method: String = "GET",
            waits: [TimeInterval] = [20]) async throws -> Data {
    var url = baseURL.appending(path: path)
    if !query.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      // `endsAt>` goes as `endsAt%3E`: the server decodes the name back to its operator.
      parts.queryItems = query
      url = parts.url ?? url
    }
    for wait in waits.dropLast() {
      do {
        return try await Self.request(url, token: token, method: method, timeout: wait, session: session)
      } catch let error as URLError where error.code == .timedOut { continue }
    }
    return try await Self.request(url, token: token, method: method, timeout: waits.last ?? 20, session: session)
  }

  private static func request(_ url: URL, token: String?, method: String = "GET",
                              timeout: TimeInterval = 20,
                              session: URLSession = .shared) async throws -> Data {
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = timeout
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let token { request.setValue(token, forHTTPHeaderField: "X-Plex-Token") }
    request.setValue("Piratic", forHTTPHeaderField: "X-Plex-Product")
    request.setValue(clientIdentifier, forHTTPHeaderField: "X-Plex-Client-Identifier")
    let (data, response) = try await session.data(for: request, delegate: NoDowngradeRedirects.shared)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(status) else { throw ClientError.http(status) }
    return data
  }

  public static func dictionaries(_ value: Any?) -> [[String: Any]] {
    if let list = value as? [[String: Any]] { return list }
    if let one = value as? [String: Any] { return [one] }
    return []
  }

  public static func string(_ value: Any?) -> String? {
    switch value {
    case let text as String: text.isEmpty ? nil : text
    case let number as NSNumber: number.stringValue
    default: nil
    }
  }

  public static func double(_ value: Any?) -> Double? {
    switch value {
    case let number as NSNumber: number.doubleValue
    case let text as String: Double(text)
    default: nil
    }
  }
}
