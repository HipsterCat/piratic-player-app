import CoreModels
import Foundation

/// How a server is reached: in its own network, over the internet, or through Plex's relay.
public enum ServerReach: String, Codable, Sendable { case home, remote, relay }

/// A server the viewer connected: where it answers and what lets us in.
public struct MediaServerConnection: Sendable {
  public var url: URL
  public var token: String?
  /// Plex: the server's machine id; Jellyfin, Emby: the user id.
  public var accountID: String?
  /// Nil when it is not known how `url` leads there.
  public var reach: ServerReach?
  /// The viewer agreed to plain HTTP.
  public var allowsInsecure: Bool
  /// The device the token was given to, when it was not this one.
  public var deviceID: String?

  public init(url: URL, token: String?, accountID: String? = nil, reach: ServerReach? = nil,
              allowsInsecure: Bool = false, deviceID: String? = nil) {
    self.url = url
    self.token = token
    self.accountID = accountID
    self.reach = reach
    self.allowsInsecure = allowsInsecure
    self.deviceID = deviceID
  }
}

/// One of a server's addresses.
public struct MediaServerAddress: Hashable, Sendable {
  public let url: URL
  public let place: ServerReach

  public init(url: URL, place: ServerReach) {
    self.url = url
    self.place = place
  }

  public var isSecure: Bool { url.scheme?.lowercased() == "https" }
}

/// **A kind of server** (Plex, Jellyfin, Emby) as a plugin: all the app knows of it. Each
/// lives in its own `Provider…` target; the app lists them once and asks every one the same.
public protocol MediaServerPlugin: Sendable {
  var id: ProviderID { get }
  /// The name the viewer sees.
  var displayName: String { get }
  /// A path that answers without a token: is anything there at all.
  var helloPath: String { get }

  /// The server's films and series; nil when it can't be asked (signed out).
  func library(at connection: MediaServerConnection) -> (any MediaServerLibrary)?

  /// Whether the server's other addresses can be asked for now.
  var findsAddresses: Bool { get }
  /// An address the server answers at now that `connection`'s does not; nil when there is none.
  func addressInstead(of connection: MediaServerConnection) async -> MediaServerAddress?
  /// The server answers, but far: a nearer address, else the one in use with how it leads
  /// there. Nil when neither is known.
  func addressNearer(than connection: MediaServerConnection) async -> MediaServerAddress?
}

/// A server with one address, the one the viewer typed.
extension MediaServerPlugin {
  public var findsAddresses: Bool { false }
  public func addressInstead(of connection: MediaServerConnection) async -> MediaServerAddress? { nil }
  public func addressNearer(than connection: MediaServerConnection) async -> MediaServerAddress? { nil }
}

/// What went wrong, in terms the app words the same for every kind of server.
public enum MediaServerFault: Equatable, Sendable {
  case http(Int)
  /// It has the file but no stream of it for us.
  case noStream
  case other
}

/// An error of a server's own client.
public protocol MediaServerError: Error {
  var fault: MediaServerFault { get }
}
