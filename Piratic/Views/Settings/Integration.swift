//
//  Integration.swift
//  Piratic
//
//  Settings › Integrations, the app's side of the catalog: wording in the interface language,
//  colours, marks, and the accounts and keys themselves. What each service is, it says in its
//  own file of the `Integrations` module. One catalog for every platform: the macOS / iOS form
//  (`IntegrationsSettingsPane`, `IntegrationDetailView`) and the tvOS TVSettingKit pages
//  (`TVSettingsCatalog.integrationSections`) both read it. Laid out like macOS Internet
//  Accounts: a row per source with its icon, each opening a page to connect, switch off or
//  read about it (Sasha, 2026-11-09).
//

import SwiftUI
import Integrations
import PiraticUI

// MARK: - Wording and looks

extension Integration {
  var name: String { nameKey.localized }
  var about: String { aboutKey.localized }
  var connectHelp: String { helpKey.localized }

  var markImage: Image? { icon.mark.map(ProviderMark.integrationArtwork(named:)).flatMap(ProviderMark.image(named:)) }
  var brandColor: Color { Color(red: icon.red, green: icon.green, blue: icon.blue) }

  /// The tracker signed in to, or how many are: two names already cut the row's own title.
  static var trackingSummary: String? {
    let names = trackers.filter(\.isConnected).map(\.name)
    return names.count > 1 ? "\(names.count)" : names.first
  }
}

extension Integration.Status {
  var title: String {
    switch self {
    case .byDefault: "By default".localized
    case .apiKey: "Integration_Status_APIKey".localized
    case .account(let name): name
    case .connected: "Source_Connected".localized
    case .notConnected: "Not connected".localized
    case .comingSoon: "Coming soon".localized
    }
  }
}

extension Integration.Palette {
  var color: Color {
    switch self {
    case .blue: .blue
    case .gray: .gray
    case .green: .green
    case .indigo: .indigo
    case .orange: .orange
    case .pink: .pink
    case .purple: .purple
    case .red: .red
    case .teal: .teal
    case .yellow: .yellow
    }
  }
}

// MARK: - Keys and accounts

/// An account signed in to with a token pasted from the service's site.
@MainActor
protocol TokenSigningIn: AnyObject {
  /// Why it failed, nil when connected.
  func connect(token: String) async -> String?
  func signOut()
}

extension MyShowsAccount: TokenSigningIn {}

extension Integration {
  /// The sign-ins behind the services that have an account: a new one is a line here.
  @MainActor private static let accounts: [Integration: any AccountSigningIn] = [
    .trakt: TraktAccount.shared, .plex: PlexAccount.shared, .simkl: SimklAccount.shared,
    .shikimori: ShikimoriAccount.shared, .wetrakr: WetrakrAccount.shared, .anilist: AniListAccount.shared,
    .cub: CubAccount.shared,
  ]
  @MainActor private static let tokenAccounts: [Integration: any TokenSigningIn] = [.myShows: MyShowsAccount.shared]

  /// The account behind a code sign-in.
  @MainActor var account: (any AccountSigningIn)? { Self.accounts[self] }
  @MainActor var tokenAccount: (any TokenSigningIn)? { Self.tokenAccounts[self] }

  @MainActor
  func signOut() {
    account?.signOut()
    tokenAccount?.signOut()
  }

  /// The viewer's own key, for the sources that take one.
  var keyProvider: IntegrationKeyProvider? { IntegrationKeyProvider.all[self] }
}

// MARK: - Watching the state

/// Counts the changes of what `Integration`'s state is read from. The state lives in
/// UserDefaults and nothing caches it, so a page that draws it reads `count` in its body to be
/// drawn again when a switch, a key or an account changes, on it or on another page.
@MainActor
@Observable
final class IntegrationChanges {
  static let shared = IntegrationChanges()

  private(set) var count = 0
  @ObservationIgnored private var watcher: DefaultsWatcher?

  private init() {
    watcher = DefaultsWatcher(keys: Integration.storageKeys) { [weak self] in self?.count += 1 }
  }
}

/// `@AppStorage` for a list of keys known only at run time.
private final class DefaultsWatcher: NSObject {
  private let changed: @MainActor @Sendable () -> Void

  /// Watches for as long as the app runs: its owner is shared.
  init(keys: Set<String>, changed: @escaping @MainActor @Sendable () -> Void) {
    self.changed = changed
    super.init()
    for key in keys { UserDefaults.standard.addObserver(self, forKeyPath: key, context: nil) }
  }

  // swiftlint:disable:next block_based_kvo
  override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                             change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
    let changed = changed
    // At once on the main thread, so a switch moves with the tap; settings from iCloud may
    // be written on another.
    if Thread.isMainThread {
      MainActor.assumeIsolated { changed() }
    } else {
      Task { @MainActor in changed() }
    }
  }
}

// MARK: - Icons

/// The source's logo in a rounded square, or its short name on the brand colour.
struct IntegrationIconView: View {
  let integration: Integration
  var size: CGFloat = SettingsIconView.rowSize

  var body: some View {
    if let mark = integration.markImage {
      // The marks carry their own shape (disc, rounded square); drawn as they are.
      mark
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    } else {
      SettingsIconView(systemImage: integration.icon.symbol, color: integration.brandColor, size: size)
        .accessibilityHidden(true)
    }
  }
}

/// One row of what a source brings: its mark, or a symbol tile, at the sidebar's size.
struct IntegrationProvidedIcon: View {
  let item: Integration.Provided
  var size: CGFloat = SettingsIconView.rowSize

  var body: some View {
    if let mark = item.mark.map(ProviderMark.integrationArtwork(named:)).flatMap(ProviderMark.image(named:)) {
      mark
        .resizable()
        .scaledToFit()
        .frame(width: size, height: size)
    } else {
      SettingsIconView(systemImage: item.symbol, color: item.color.color, size: size)
    }
  }
}
