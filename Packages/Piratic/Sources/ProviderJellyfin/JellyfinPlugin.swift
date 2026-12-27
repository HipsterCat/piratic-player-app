import CoreMediaServers
import CoreModels
import Foundation

/// **Jellyfin and Emby as plugins**: one client, two kinds of servers. They grew out of one
/// server and answer to nearly the same requests.
public struct JellyfinPlugin: MediaServerPlugin {
  public let id: ProviderID
  public let displayName: String
  public let helloPath = "System/Info/Public"

  private let product: JellyfinClient.Product

  public init(_ product: JellyfinClient.Product) {
    self.product = product
    switch product {
    case .jellyfin: (id, displayName) = ("jellyfin", "Jellyfin")
    case .emby: (id, displayName) = ("emby", "Emby")
    }
  }

  public func library(at connection: MediaServerConnection) -> (any MediaServerLibrary)? {
    connection.token.map {
      JellyfinClient(baseURL: connection.url, token: $0, userID: connection.accountID, product: product,
                     sessionDeviceID: connection.deviceID)
    }
  }
}

extension JellyfinClient.ClientError: MediaServerError {
  public var fault: MediaServerFault {
    switch self {
    case .http(let code): .http(code)
    case .noStream, .playback: .noStream
    case .wrongCredentials, .quickConnectDisabled, .notJellyfin: .other
    }
  }
}
