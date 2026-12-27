//
//  MediaServerPlugins.swift
//  Piratic
//
//  The kinds of servers the app plays films and series from. A new kind is one line here and
//  a `Provider…` module of its own.
//

import CoreMediaServers
import CoreModels
import Foundation
import ProviderPlex

enum MediaServerPlugins {
  static let all: [any MediaServerPlugin] = [
    PlexPlugin(accountToken: { PlexAccount.storedToken }),
    JellyfinPlugin(id: "jellyfin", displayName: "Jellyfin", product: .jellyfin),
    JellyfinPlugin(id: "emby", displayName: "Emby", product: .emby),
  ]

  /// Nil for a playlist, which has channels alone.
  static func of(_ kind: TVSource.Kind) -> (any MediaServerPlugin)? {
    all.first { $0.id.rawValue == kind.rawValue }
  }
}

/// Jellyfin and Emby, which grew out of one server and answer to nearly the same requests.
struct JellyfinPlugin: MediaServerPlugin {
  let id: ProviderID
  let displayName: String
  let product: JellyfinClient.Product
  let helloPath = "System/Info/Public"

  func library(at connection: MediaServerConnection) -> (any MediaServerLibrary)? {
    guard let token = connection.token else { return nil }
    return JellyfinClient(baseURL: connection.url, token: token, userID: connection.accountID, product: product,
                          sessionDeviceID: connection.deviceID)
  }
}

extension JellyfinClient.ClientError: MediaServerError {
  var fault: MediaServerFault {
    switch self {
    case .http(let code): .http(code)
    case .noStream, .playback: .noStream
    case .wrongCredentials, .quickConnectDisabled, .notJellyfin: .other
    }
  }
}

extension TVSource {
  var connection: MediaServerConnection {
    MediaServerConnection(url: url, token: token, accountID: accountID, reach: place,
                          allowsInsecure: allowsInsecure, deviceID: deviceID)
  }
}
