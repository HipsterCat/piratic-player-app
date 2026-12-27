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
import ProviderJellyfin
import ProviderPlex

enum MediaServerPlugins {
  static let all: [any MediaServerPlugin] = [
    PlexPlugin(accountToken: { PlexAccount.storedToken }),
    JellyfinPlugin(.jellyfin),
    JellyfinPlugin(.emby),
  ]

  /// Nil for a playlist, which has channels alone.
  static func of(_ kind: TVSource.Kind) -> (any MediaServerPlugin)? {
    all.first { $0.id.rawValue == kind.rawValue }
  }
}

extension TVSource {
  var connection: MediaServerConnection {
    MediaServerConnection(url: url, token: token, accountID: accountID, reach: place,
                          allowsInsecure: allowsInsecure, deviceID: deviceID)
  }
}
