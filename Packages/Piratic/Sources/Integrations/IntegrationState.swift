//
//  IntegrationState.swift
//  Integrations
//
//  Where a service stands right now, read from storage each time; nothing caches it.
//

import Foundation
import PiraticMetadata

extension Integration {
  /// What the list and the page say about the source.
  public enum Status: Equatable, Sendable {
    /// Working without anything from the viewer.
    case byDefault
    /// The viewer's own key is connected and switched on.
    case apiKey
    /// Signed in to an account, by its name.
    case account(String)
    /// Signed in with a token that carries no name.
    case connected
    case notConnected
    case comingSoon

    /// Shown on the list row's trailing edge. A source not connected says nothing there.
    public var isShownInList: Bool {
      switch self {
      case .byDefault, .apiKey, .account, .connected: true
      case .notConnected, .comingSoon: false
      }
    }
  }

  /// Works without anything from the viewer.
  public var worksByDefault: Bool {
    worksWithoutViewer && (clientIDInfoKey.map {
      MyAnimeListCredentials.sanitize(Bundle.main.object(forInfoDictionaryKey: $0) as? String) != nil
    } ?? true)
  }

  /// A source that feeds the title page without anything from the viewer, and can be
  /// switched off.
  public var hasDataSwitch: Bool { dataSwitch != nil && worksByDefault }

  /// Its data is let in. A source without a switch always is.
  public var isDataOn: Bool { dataSwitch?.isOn ?? true }

  /// The viewer's own key or account is connected.
  public var isConnected: Bool {
    switch connection {
    case .builtIn: false
    case .key(let entry): UserDefaults.standard.bool(forKey: entry.validatedKey)
    case .account(let account): account.isConnected
    }
  }

  public var status: Status {
    guard isSupported else { return .comingSoon }
    switch connection {
    case .builtIn: break
    case .key(let entry):
      if isConnected, UserDefaults.standard.object(forKey: entry.enabledKey) as? Bool ?? true { return .apiKey }
    case .account(let account):
      if let name = account.storedName { return .account(name) }
      if account.isConnected { return .connected }
    }
    return worksByDefault && isDataOn ? .byDefault : .notConnected
  }

  /// «Доступно»: what works by default, and whatever the viewer has connected — a source
  /// moves here once connected (Sasha, 2026-11-09).
  public static var available: [Integration] { allCases.filter { $0.worksByDefault || $0.isConnected } }
  /// «Дополнительно»: the rest. Rows of sources that cannot be connected yet are disabled.
  public static var additional: [Integration] { allCases.filter { !available.contains($0) } }

  /// Every UserDefaults key the state is read from: a page that shows it watches these.
  public static let storageKeys: Set<String> = Set(allCases.flatMap { service -> [String] in
    [service.dataSwitch?.key, service.keyEntry?.validatedKey, service.keyEntry?.enabledKey,
     service.accountEntry?.storageKey].compactMap(\.self) + service.trackingSwitches.map(\.key)
  })
}

extension Integration.Account {
  var storedName: String? {
    if case .code = signIn { UserDefaults.standard.string(forKey: storageKey) } else { nil }
  }

  var isConnected: Bool {
    switch signIn {
    case .code: storedName != nil
    case .token: UserDefaults.standard.bool(forKey: storageKey)
    }
  }
}
