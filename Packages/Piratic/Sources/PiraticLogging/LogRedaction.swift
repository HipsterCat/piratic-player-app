//
//  LogRedaction.swift
//  PiraticLogging
//
//  Request URLs go into the console and into logs people paste into chats. The OAuth
//  device flow carries the client secret and the device code in its query, and token
//  refreshes carry the refresh token: their values are replaced before a URL is logged.
//

import Foundation
import Synchronization

public enum LogRedaction {

  /// Query items whose value never reaches a log. Lower-case; matched case-insensitively.
  public static let sensitiveQueryItems: Set<String> = [
    "client_secret", "code", "device_code", "access_token", "refresh_token",
    "api_key", "apikey", "token", "password",
    "x-plex-token", "secret",  // a Plex server's token, Jellyfin's Quick Connect secret
    "uid", "account_email"  // a private Lampac server's viewer id
  ]

  private static let hiddenHosts = Mutex<Set<String>>([])

  /// A host that names the viewer (their own Кинопаб mirror): logs are shared, so they say
  /// `personal-mirror` in its place.
  public static func hide(host: String?) {
    guard let host = host?.lowercased() else { return }
    hiddenHosts.withLock { _ = $0.insert(host) }
  }

  /// Whether any host is hidden: rewriting a log event is skipped when none is.
  public static var hidesHosts: Bool { hiddenHosts.withLock { !$0.isEmpty } }

  /// `text` with every hidden host replaced.
  public static func hidingHosts(in text: String) -> String {
    hiddenHosts.withLock { $0 }.reduce(text) {
      $0.replacingOccurrences(of: $1, with: "personal-mirror", options: .caseInsensitive)
    }
  }

  /// `url` with every sensitive query value replaced by `***`; the rest unchanged.
  public static func redacted(_ url: URL?) -> String {
    guard var url else { return "?" }
    if let host = url.host?.lowercased(), hiddenHosts.withLock({ $0.contains(host) }),
       var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      components.host = "personal-mirror"
      url = components.url ?? url
    }
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let items = components.queryItems, !items.isEmpty else {
      return url.absoluteString
    }
    var changed = false
    components.queryItems = items.map { item in
      guard item.value != nil, sensitiveQueryItems.contains(item.name.lowercased()) else { return item }
      changed = true
      return URLQueryItem(name: item.name, value: "***")
    }
    guard changed else { return url.absoluteString }
    return components.string ?? url.absoluteString
  }
}
