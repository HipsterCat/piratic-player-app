import CoreMediaServers
import CoreModels
import Foundation

/// **Plex as a plugin**: a viewer's Plex server among the kinds of servers the app plays
/// films and series from.
public struct PlexPlugin: MediaServerPlugin {
  public let id: ProviderID = "plex"
  public let displayName = "Plex"
  public let helloPath = "identity"

  private let accountToken: @Sendable () -> String?

  /// - Parameter accountToken: the viewer's Plex account, which knows every address of their
  ///   servers; nil while they are signed out.
  public init(accountToken: @escaping @Sendable () -> String?) {
    self.accountToken = accountToken
  }

  public func library(at connection: MediaServerConnection) -> (any MediaServerLibrary)? {
    connection.token.map {
      PlexServerClient(baseURL: connection.url, token: $0, isRelay: connection.reach == .relay)
    }
  }

  public var findsAddresses: Bool { accountToken() != nil }

  public func addressInstead(of connection: MediaServerConnection) async -> MediaServerAddress? {
    guard let server = await server(of: connection),
          // Plain HTTP only where the viewer already agreed to it.
          let address = await PlexServerClient.reachable(
            server.candidates(allowsInsecure: connection.allowsInsecure), of: server),
          address.url != connection.url else { return nil }
    return address
  }

  public func addressNearer(than connection: MediaServerConnection) async -> MediaServerAddress? {
    guard let server = await server(of: connection) else { return nil }
    let nearer = await PlexServerClient.reachable(
      server.candidates(nearerThan: connection.url, allowsInsecure: connection.allowsInsecure), of: server)
    return nearer ?? server.connections.first { $0.url == connection.url }
  }

  private func server(of connection: MediaServerConnection) async -> PlexServerClient.Server? {
    guard let token = accountToken() else { return nil }
    return try? await PlexServerClient.servers(accountToken: token).first { $0.id == connection.accountID }
  }
}

extension PlexServerClient.ClientError: MediaServerError {
  public var fault: MediaServerFault {
    switch self {
    case .http(let code): .http(code)
    case .noStream: .noStream
    case .noServer, .unreachable: .other
    }
  }
}
