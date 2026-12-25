//
//  WorkerImageAdminTokenStore.swift
//

import Foundation
import PiraticMetadata

private let service = "com.soda.kinopub.workerImageAdmin"

extension Key where Value == String {
  fileprivate static var workerImageAdminToken: Key<String> { .init(rawValue: "adminToken") }
}

/// Bearer token for the TMDB proxy `/admin/*` routes. Not session-scoped — survives logout.
@MainActor
enum WorkerImageAdminTokenStore {
  private static let storage = KeychainStorageImpl(service: service)

  /// Read from the Keychain once per launch: every card's context menu asks for it from
  /// its body, and a Keychain query per card showed up in the main thread's samples
  /// (2026-11-17). `reload` drops the copy when another device's token arrives.
  private static var cached: String??

  static var token: String? {
    get {
      if let cached { return cached }
      let raw: String? = storage.object(for: .workerImageAdminToken)
      let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let value = trimmed.isEmpty ? nil : trimmed
      cached = .some(value)
      return value
    }
    set {
      let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let value = trimmed.isEmpty ? nil : trimmed
      let changed = value != token
      storage.setObject(value, for: .workerImageAdminToken)
      cached = .some(value)
      if changed, value != nil { LampacAccount.shared.adminTokenChanged() }
    }
  }

  /// Another device entered or removed the token (`AccountRelay`).
  static func reload() {
    let old = token
    cached = nil
    if token != old, token != nil { LampacAccount.shared.adminTokenChanged() }
  }

  static var isConfigured: Bool { token != nil }

  static func client(proxyBaseURL: URL?) -> WorkerImageAdminClient? {
    guard let baseURL = proxyBaseURL, let token else { return nil }
    return WorkerImageAdminClient(baseURL: baseURL, token: token, fallbackBaseURLs: fallbackBaseURLs)
  }

  /// Other names of the same worker (Info.plist `WorkerFallbackBaseURLs`), for networks
  /// that cut the connection to the main one (public Wi‑Fi filters).
  private static let fallbackBaseURLs: [URL] = {
    let raw = Bundle.main.object(forInfoDictionaryKey: "WorkerFallbackBaseURLs") as? [String] ?? []
    return raw.compactMap { URL(string: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
      .filter { $0.host != nil }
  }()
}
