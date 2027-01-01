//
//  MyShowsAccount.swift
//  Piratic
//
//  The viewer's MyShows account (Sasha, 2026-12-22), through MyShows' own watch API
//  (myshows.me/scrobble; reference clients: github.com/myshowsme/myshows-scrobbler and
//  myshows-scrobbler-lampa; docs/providers/myshows.md). There is no sign-in page for apps:
//  the viewer copies a personal token from myshows.me/profile/watch-history and pastes it
//  here. It is checked, then kept in the Keychain, which iCloud carries to the viewer's
//  other devices, so nobody types it on an Apple TV.
//
//  What reaches the end lands in «История просмотров» on MyShows. With MyShows Pro and
//  auto-confirm on, MyShows marks it watched itself; without Pro the viewer confirms it there.
//

import Foundation
import PiraticLogging
import Observation
import PiraticKit
import Trackers

private extension Key where Value == String {
  static var myShowsToken: Key<String> { .init(rawValue: "token") }
}

@Observable
@MainActor
final class MyShowsAccount {
  static let shared = MyShowsAccount()

  private(set) var isSignedIn: Bool = MyShowsAccount.isConnected

  nonisolated static let connectedDefaultsKey = "myShowsConnected"
  /// Read by the Integrations list without touching the Keychain.
  nonisolated static var isConnected: Bool {
    // A test copy has no token, and «connected» is the viewer's: it stays as it is.
    !BackgroundCopy.isOn && UserDefaults.standard.bool(forKey: connectedDefaultsKey)
  }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.myshows")

  var token: String? { isSignedIn ? Self.storage.object(for: .myShowsToken) : nil }

  /// Follows the Keychain, which iCloud syncs: a token added on another device connects this
  /// one, a token removed there disconnects it. Called when the app comes forward.
  func syncWithKeychain() {
    let stored: String? = Self.storage.object(for: .myShowsToken)
    setConnected(stored?.isEmpty == false)
  }

  /// Counts the checks: an answer to an earlier token, back after a later one was sent (the
  /// Apple TV alert closes at once), changes nothing.
  private var latestCheck = 0

  /// Checks the token with MyShows and keeps it. Returns why it failed, nil when connected or
  /// when a later check took over.
  func connect(token raw: String) async -> String? {
    guard let token = Self.normalized(raw) else { return "Integration_MyShows_TokenRejected".localized }
    latestCheck += 1
    let check = latestCheck
    var request = URLRequest(url: MyShowsTracker.apiURL.appending(path: "check"), timeoutInterval: 15)
    MyShowsTracker.headers(token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    let answer = try? await URLSession.shared.resolvedData(for: request)
    guard check == latestCheck else { return nil }
    guard let status = (answer?.1 as? HTTPURLResponse)?.statusCode else {
      return String(format: "Account_Error_Network".localized, "MyShows")
    }
    switch status {
    case 200..<300:
      guard Self.storage.save(token, for: .myShowsToken) else { return "Account_Error_KeyNotSaved".localized }
      setConnected(true)
      return nil
    case 401, 403:
      return "Integration_MyShows_TokenRejected".localized
    default:
      return String(format: "Account_Error_HTTP".localized, "MyShows", status)
    }
  }

  func signOut() {
    Self.storage.setObject(nil as String?, for: .myShowsToken)
    setConnected(false)
  }

  private func setConnected(_ connected: Bool) {
    guard connected != isSignedIn || connected != Self.isConnected else { return }
    NamedAccounts.keep(connected, for: Self.connectedDefaultsKey)
    isSignedIn = connected
    // What still waited to be sent belongs to the account that left.
    if !connected { TrackerOutbox.shared.removeJobs(for: .myshows) }
  }

  /// A pasted token without the spaces around it or a leading «Bearer»; nil when it cannot
  /// be one (a header takes printable ASCII only).
  nonisolated static func normalized(_ raw: String) -> String? {
    var token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if token.lowercased().hasPrefix("bearer ") {
      token = String(token.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    }
    guard !token.isEmpty, token.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
    return token
  }
}
