//
//  CubAccount.swift
//  Piratic
//
//  The viewer's CUB account (cub.best, Lampa's sync service; Sasha, 2027-01-01): a code on
//  screen, sign-in on a phone, as with the other trackers. The calls and the token's life are
//  `CubSession` and `CubTracker` in the `Trackers` module; the app's public id comes from our
//  worker (`/oauth/cub/client`), CUB itself is asked directly.
//
//  The token stays on this device: CUB's refresh token works once, and one shared through
//  iCloud would be used by two devices and revoke both.
//

import Foundation
import Observation
import PiraticKit
import PiraticLogging
import Trackers

private extension Key where Value == CubSession.Token {
  static var cubToken: Key<CubSession.Token> { .init(rawValue: "token") }
}

@Observable
@MainActor
final class CubAccount: AccountSigningIn, NamedAccount {
  static let shared = CubAccount()

  private(set) var signIn: AccountSignIn = .idle
  private(set) var username: String? = CubAccount.storedUsername
  var isSignedIn: Bool { username != nil }

  nonisolated static let usernameDefaultsKey = "cubUsername"
  nonisolated static var storedUsername: String? { NamedAccounts.storedName(usernameDefaultsKey) }

  nonisolated private static let storage = KeychainStorageImpl(service: "com.soda.kinopub.cub", syncsAcrossDevices: false)
  nonisolated private static let session = CubSession(
    load: { storage.object(for: .cubToken) },
    save: { storage.save($0, for: .cubToken) },
    lost: { await shared.forget() })

  /// What is watched and bookmarked goes through it.
  nonisolated static let tracker = CubTracker(
    connection: TrackerConnection { await session.access() },
    refused: { await session.refused($0) })

  private var signInTask: Task<Void, Never>?

  func startSignIn() {
    signInTask?.cancel()
    signInTask = Task { await runSignIn() }
  }

  func cancelSignIn() {
    signInTask?.cancel()
    signInTask = nil
    signIn = .idle
  }

  func forgetNameWithoutKey() async {
    let storage = Self.storage
    guard username != nil, await Task.detached(operation: { storage.isMissing(.cubToken) }).value else { return }
    forget()
  }

  func signOut() {
    cancelSignIn()
    let token: CubSession.Token? = Self.storage.object(for: .cubToken)
    Self.storage.setObject(nil as CubSession.Token?, for: .cubToken)
    forget()
    if let token { Task { await Self.session.revoke(token) } }
  }

  private func forget() {
    NamedAccounts.keep(nil, for: Self.usernameDefaultsKey)
    username = nil
    // What still waits is this account's, not the next one's.
    TrackerOutbox.shared.removeJobs(for: .cub)
  }

  private func clientID() async throws -> String {
    struct Answer: Decodable {
      let clientID: String
      enum CodingKeys: String, CodingKey { case clientID = "client_id" }
    }
    guard let base = ShikimoriAccount.workerURL else { throw URLError(.badURL) }
    let (data, response) = try await URLSession.shared.resolvedData(
      for: URLRequest(url: base.appending(path: "oauth/cub/client")))
    guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
      throw CubSession.Refusal(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
    return answer.clientID
  }

  private func runSignIn() async {
    signIn = .requestingCode
    do {
      let clientID = try await clientID()
      let code = try await Self.session.requestCode(clientID: clientID)
      let expiresAt = Date().addingTimeInterval(code.expiresIn ?? 600)
      // The QR carries the code already; the code stays on screen.
      let page = (code.verificationURIComplete ?? code.verificationURI).flatMap(URL.init(string:))
        ?? URL(string: "https://cub.best/activate")!
      signIn = .awaitingUser(code: code.userCode, url: page, expiresAt: expiresAt)
      var interval = max(code.interval ?? 5, 2)
      while Date() < expiresAt {
        try await Task.sleep(for: .seconds(interval))
        switch try await Self.session.poll(code, clientID: clientID) {
        case .waiting: continue
        case .slower: interval += 5
        case .declined:
          signIn = .idle
          return
        case .expired:
          signIn = .failed("Trakt_Error_CodeExpired".localized)
          return
        case .signedIn(let token):
          try Task.checkCancellation()
          guard Self.storage.save(token, for: .cubToken) else {
            signIn = .failed("Account_Error_KeyNotSaved".localized)
            return
          }
          let name = await loadUsername(token: token.accessToken)
          NamedAccounts.keep(name, for: Self.usernameDefaultsKey)
          username = name
          signIn = .idle
          return
        }
      }
      signIn = .failed("Trakt_Error_CodeExpired".localized)
    } catch is CancellationError {
      // Cancelled by the viewer; `cancelSignIn` already reset the state.
    } catch let refusal as CubSession.Refusal {
      signIn = .failed(String(format: "Account_Error_HTTP".localized, "CUB", refusal.status))
    } catch {
      guard !Task.isCancelled else { return }
      signIn = .failed(String(format: "Account_Error_Network".localized, "CUB"))
    }
  }

  private func loadUsername(token: String) async -> String {
    var request = URLRequest(url: CubSession.apiURL.appending(path: "users/get"))
    CubTracker.headers(token: token).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    guard let (data, status) = try? await TrackerConnection.network(request), status == 200 else { return "CUB" }
    return CubSession.name(in: data) ?? "CUB"
  }
}
