//
//  AddSourceSheet.swift
//  Piratic
//
//  «Добавить источник»: macOS System Settings › Internet Accounts › Add Account, for our
//  playback sources (Sasha 2026-12-05). One inset group of cells, each the provider's
//  logo, large; a cell darkens under the pointer and on press; each opens that source's
//  own sign-in over this sheet, as Add Account stacks the provider's page over itself:
//  kino.pub's and sakh.tv's device codes, soap4.me's login and password, Plex's PIN with
//  its servers, Jellyfin's or Emby's server and account, an IPTV playlist's address (the TV page's
//  forms, `TVSourceSheet`). The Info sheet's glass header instead of a Cancel button.
//
//  Full wordmarks: an image named `source_<id>` in PiraticUI's Media.xcassets replaces
//  the mark + name a cell draws until then (`SourceLogo`).
//

import SwiftUI
#if os(tvOS)
import UIKit
#endif
import PiraticKit
import PiraticUI
import PiraticMetadata
import ProviderLampac

/// A playback source the viewer connects with their own account or address.
enum SourceProvider: String, CaseIterable, Identifiable {
  case kinopub
  case soap4me
  case sakhtv
  case filmix
  case lampac
  case plex
  case jellyfin
  case emby
  case playlist

  var id: String { rawValue }

  /// The cells, top to bottom; the playlist is the group's last line, as Add Account's
  /// «Add Other Account…».
  static let cells: [SourceProvider] = [.kinopub, .soap4me, .sakhtv, .filmix, .lampac, .plex, .jellyfin, .emby]

  /// Brand names as their owners write them; kino.pub is «Кинопаб» / Kinopub in the UI.
  var name: String {
    switch self {
    case .kinopub: "KinoPub".localized
    case .soap4me: "soap4.me"
    case .sakhtv: "sakh.tv"
    case .filmix: "Filmix"
    case .lampac: "Lampac"
    case .plex: "Plex"
    case .jellyfin: "Jellyfin"
    case .emby: "Emby"
    case .playlist: "IPTV"
    }
  }

  /// The full logo, once supplied (light and dark appearances in one image set).
  var wordmarkName: String { "source_\(rawValue)" }

  /// The square mark the app already has, drawn beside the name until the wordmark comes.
  var markName: String? {
    switch self {
    case .kinopub: "kinopub_big_color"
    case .soap4me: "soap4me"
    case .sakhtv: "sakhtv"
    case .plex: WatchServiceMark.appArtwork(named: "plex") ?? "plex"
    case .jellyfin: "jellyfin"
    case .emby: "emby"
    case .lampac: WatchServiceMark.lampacArtwork
    case .filmix, .playlist: nil
    }
  }

  /// A square mark for icon places (Apple TV's Settings › Accounts rows): `markName`, or
  /// the «Где смотреть» mark where the sign-in sheet draws a wordmark instead.
  var squareMarkName: String? {
    switch self {
    case .plex: "app-ios-plex"
    case .filmix: "filmix"
    default: markName
    }
  }

  var symbol: String {
    switch self {
    case .playlist: "list.bullet.rectangle"
    default: "server.rack"
    }
  }

  var tvKind: TVSource.Kind? {
    switch self {
    case .plex: .plex
    case .jellyfin: .jellyfin
    case .emby: .emby
    case .playlist: .playlist
    default: nil
    }
  }
}

#if !os(tvOS)
struct AddSourceSheet: View {
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var authState: AuthState
  @State private var soap4me = Soap4meAccount.shared
  @State private var sakhTV = SakhTVAccount.shared
  @State private var filmix = FilmixAccount.shared
  @State private var lampac = LampacAccount.shared
  /// The source whose sign-in is open over this sheet.
  @State private var flow: SourceProvider?
  @State private var signingOut: SourceProvider?
#if os(macOS)
  /// The cell under the pointer, pressed or focused: the separators beside it hide.
  @State private var highlighted: SourceProvider?
#endif

  var body: some View {
    content
      // The Lampac server may have changed on another device (iCloud Keychain).
      .onAppear { lampac.reload() }
      .sheet(item: $flow) { provider in
        SourceSignInFlow(provider: provider,
                         onClose: { flow = nil },
                         onCompleted: {
                           flow = nil
                           dismiss()
                         })
      }
      .confirmationDialog(
        signingOut.map { String(format: "Source_SignOut_Title".localized, $0.name) } ?? "",
        isPresented: Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } }),
        titleVisibility: .visible,
        presenting: signingOut
      ) { provider in
        Button("Source_SignOut", role: .destructive) { signOut(provider) }
      }
  }

  private var title: String { "Source_Add_Title".localized }

  // MARK: Layout

  @ViewBuilder
  private var content: some View {
#if os(macOS)
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        Text("Source_Add_Choose")
          .font(.headline)
          .padding(.leading, 4)
        VStack(spacing: 0) {
          ForEach(SourceProvider.cells) { provider in
            cell(provider)
            // A list's separator steps aside for the highlighted row on either side of it,
            // as System Settings' lists do.
            Divider()
              .padding(.horizontal, 16)
              .opacity(separatorHidden(after: provider) ? 0 : 1)
          }
          cell(.playlist)
        }
        .background(.fill.quinary, in: .rect(cornerRadius: SourceCellButtonStyle.groupRadius))
        .clipShape(.rect(cornerRadius: SourceCellButtonStyle.groupRadius))
        Text("Source_Add_Footer")
          .font(.footnote)
          .foregroundStyle(.secondary)
          .padding(.horizontal, 4)
          .fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 24)
      .padding(.top, 4)
      .padding(.bottom, 24)
    }
    .scrollBounceBehavior(.basedOnSize)
    .scrollEdgeEffectStyle(.soft, for: .top)
    .safeAreaBar(edge: .top) { macHeader }
    .frame(width: 480)
#else
    NavigationStack {
      List {
        Section {
          ForEach(SourceProvider.cells) { provider in
            cell(provider)
          }
          cell(.playlist)
        } header: {
          Text("Source_Add_Choose")
        } footer: {
          Text("Source_Add_Footer")
        }
      }
      .listStyle(.insetGrouped)
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(role: .close) { dismiss() }
        }
      }
    }
#endif
  }

#if os(macOS)
  /// The separator under `provider` hides while it or the cell below is highlighted.
  private func separatorHidden(after provider: SourceProvider) -> Bool {
    guard let highlighted else { return false }
    let order = SourceProvider.cells + [.playlist]
    guard let index = order.firstIndex(of: provider) else { return false }
    return highlighted == provider || (index + 1 < order.count && order[index + 1] == highlighted)
  }

  /// The Info sheet's header: the glass xmark, the title centred.
  private var macHeader: some View {
    HStack {
      SheetCloseButton { dismiss() }
      Spacer(minLength: 0)
    }
    .overlay {
      Text(verbatim: title)
        .font(.headline)
        .lineLimit(1)
    }
    .padding(.horizontal, SheetCloseButton.inset)
    .padding(.top, SheetCloseButton.inset)
    .padding(.bottom, 6)
  }
#endif

  private func cell(_ provider: SourceProvider) -> some View {
    Button { open(provider) } label: {
      HStack(spacing: 12) {
        if provider == .playlist {
          // Add Account's «Add Other Account…»: a link-coloured line under the logos.
          Text("Source_Add_Playlist")
            .foregroundStyle(.link)
        } else {
          SourceLogo(provider: provider)
        }
        Spacer(minLength: 0)
        if isConnected(provider) {
          Text("Source_Connected")
            .foregroundStyle(.secondary)
        }
      }
      .contentShape(.rect)
    }
#if os(macOS)
    .buttonStyle(SourceCellButtonStyle(isCompact: provider == .playlist) { lit in
      if lit { highlighted = provider } else if highlighted == provider { highlighted = nil }
    })
#else
    .foregroundStyle(.primary)
#endif
    .disabled(provider == .kinopub && isConnected(.kinopub))
    .accessibilityLabel(provider == .playlist ? Text("Source_Add_Playlist") : Text(verbatim: provider.name))
  }

  // MARK: State

  private func isConnected(_ provider: SourceProvider) -> Bool {
    provider.isConnected(kinoPubPhase: authState.phase)
  }

  private func open(_ provider: SourceProvider) {
    switch provider {
    case .soap4me where soap4me.isSignedIn, .sakhtv where sakhTV.isSignedIn, .filmix where filmix.isSignedIn,
         .lampac where lampac.isSignedIn:
      signingOut = provider
    default:
      flow = provider
    }
  }

  private func signOut(_ provider: SourceProvider) {
    switch provider {
    case .soap4me: soap4me.signOut()
    case .sakhtv: sakhTV.signOut()
    case .filmix: filmix.signOut()
    case .lampac: lampac.signOut()
    default: break
    }
  }
}

// MARK: - Connected sources

/// One connected account or address, as a row of Internet Accounts' list.
struct ConnectedSource: Identifiable, Hashable {
  let id: String
  let provider: SourceProvider
  /// The service's name, or a TV source's own.
  let title: String
  /// Whose account, or what kind of TV source.
  let detail: String?
  var tvSourceID: UUID?
}

extension ConnectedSource {
  /// Everything connected now, kino.pub first.
  @MainActor
  static func all(kinoPubUser: String?) -> [ConnectedSource] {
    var rows: [ConnectedSource] = []
    if let kinoPubUser {
      rows.append(ConnectedSource(id: "kinopub", provider: .kinopub, title: SourceProvider.kinopub.name,
                                  detail: kinoPubUser.isEmpty ? nil : kinoPubUser))
    }
    if let session = Soap4meAccount.shared.session {
      rows.append(ConnectedSource(id: "soap4me", provider: .soap4me, title: SourceProvider.soap4me.name,
                                  detail: session.login))
    }
    if let name = SakhTVAccount.shared.username {
      rows.append(ConnectedSource(id: "sakhtv", provider: .sakhtv, title: SourceProvider.sakhtv.name, detail: name))
    }
    if let name = FilmixAccount.shared.username {
      rows.append(ConnectedSource(id: "filmix", provider: .filmix, title: SourceProvider.filmix.name,
                                  detail: FilmixAccount.shared.isPro ? "\(name) · PRO" : name))
    }
    if let server = LampacAccount.shared.server {
      rows.append(ConnectedSource(id: "lampac", provider: .lampac, title: SourceProvider.lampac.name,
                                  detail: LampacAccount.shared.usesBuiltIn ? "Source_Lampac_BuiltIn".localized
                                                                           : server.baseURL.host()))
    }
    for source in TVSourceStore.shared.sources {
      let provider: SourceProvider = switch source.kind {
      case .plex: .plex
      case .jellyfin: .jellyfin
      case .emby: .emby
      case .playlist: .playlist
      }
      rows.append(ConnectedSource(id: source.id.uuidString, provider: provider, title: source.name,
                                  detail: [source.kind.title, source.userName].compactMap { $0 }.joined(separator: " · "),
                                  tvSourceID: source.id))
    }
    return rows
  }

  /// The Settings profile row's second line without kino.pub: which sources, or none.
  @MainActor
  static func summary(kinoPubUser: String?) -> String {
    let names = all(kinoPubUser: kinoPubUser).map(\.provider).reduce(into: [String]()) { names, provider in
      let name = provider == .playlist ? "IPTV" : provider.name
      if !names.contains(name) { names.append(name) }
    }
    return names.isEmpty ? "Source_None".localized : names.joined(separator: ", ")
  }
}

/// Settings › account: the connected sources as rows (mark, name, whose), then «Добавить
/// источник…», as Internet Accounts lists accounts above Add Account (Sasha, 2026-12-05:
/// not kino.pub alone). A row's click offers to disconnect it.
struct SourceAccountsSection: View {
  /// kino.pub's user name while signed in.
  let kinoPubUser: String?
  let onAdd: () -> Void
  /// kino.pub's own logout (its alert also ends the session's data).
  let onKinoPubLogout: () -> Void
  @State private var soap4me = Soap4meAccount.shared
  @State private var sakhTV = SakhTVAccount.shared
  @State private var tvSources = TVSourceStore.shared
  @State private var removing: ConnectedSource?
#if os(macOS)
  @Environment(SettingsHistory.self) private var history: SettingsHistory?
  @State private var editsLampac = false
#endif

  var body: some View {
    let rows = ConnectedSource.all(kinoPubUser: kinoPubUser)
    Section {
      ForEach(rows) { row in
#if os(macOS)
        macRow(row)
#else
        Button { removing = row } label: {
          sourceLabel(row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
#endif
      }
#if !os(macOS)
      // iOS Settings' Accounts: «Add Account» is the list's last row.
      Button("Source_AddEllipsis", action: onAdd)
#endif
    } header: {
      Text("Source_Section")
    } footer: {
#if os(macOS)
      // A Mac button stands on its own under the group, trailing, never inside a
      // row's box (System Settings › Internet Accounts' «Add Account…»; Sasha 2026-12-05).
      SettingsGroupFooter {
        if rows.isEmpty { Text("Source_ConnectMessage") }
      } buttons: {
        Button("Source_AddEllipsis", action: onAdd)
      }
#else
      if rows.isEmpty { Text("Source_ConnectMessage") }
#endif
    }
    // Another device may have signed in or out (iCloud Keychain).
    .onAppear { SourceAccounts.reload() }
    .confirmationDialog(
      removing.map { String(format: "Source_SignOut_Title".localized, $0.title) } ?? "",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      titleVisibility: .visible,
      presenting: removing
    ) { row in
      Button(row.tvSourceID == nil ? "Source_SignOut" : "TVSource_Remove", role: .destructive) {
        disconnect(row)
      }
    }
#if os(macOS)
    .sheet(isPresented: $editsLampac) {
      SourceFormSheet(title: SourceProvider.lampac.name) {
        LampacConnectForm(server: LampacAccount.shared.ownServer, done: { editsLampac = false })
      }
    }
#endif
  }

#if os(macOS)
  /// Internet Accounts / Wi‑Fi: a click on the row opens what the source has to set
  /// (kino.pub › «Сеть и подключение», Lampac › its address and key), with a chevron
  /// where there is something; signing out sits in the row's «…» menu (Sasha
  /// 2026-12-13), never as a bordered button in the row's box.
  private func macRow(_ row: ConnectedSource) -> some View {
    let opensSettings = hasSettings(row)
    return HStack(spacing: 8) {
      if opensSettings {
        Button { openSettings(row) } label: {
          sourceLabel(row)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
      } else {
        sourceLabel(row)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      SourceRowMenu {
        Button(row.tvSourceID == nil ? "Logout…" : "TVSource_RemoveEllipsis", role: .destructive) {
          removing = row
        }
        .systemDestructiveTint()
      }
      if opensSettings {
        Image(systemName: "chevron.right")
          .font(.footnote.weight(.semibold))
          .foregroundStyle(.tertiary)
          .contentShape(.rect)
          .onTapGesture { openSettings(row) }
          .accessibilityHidden(true)
      }
    }
  }

  private func hasSettings(_ row: ConnectedSource) -> Bool {
    guard row.tvSourceID == nil else { return false }
    return row.provider == .kinopub || row.provider == .lampac
  }

  private func openSettings(_ row: ConnectedSource) {
    switch row.provider {
    case .kinopub: history?.visit(SettingsLocation(category: .network))
    case .lampac: editsLampac = true
    default: break
    }
  }
#endif

  private func sourceLabel(_ row: ConnectedSource) -> some View {
    HStack(spacing: 10) {
      SourceMark(provider: row.provider, side: 28)
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: row.title)
          .foregroundStyle(.primary)
        if let detail = row.detail, !detail.isEmpty {
          Text(verbatim: detail)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  private func disconnect(_ row: ConnectedSource) {
    if let id = row.tvSourceID { tvSources.remove(id); return }
    switch row.provider {
    case .kinopub: onKinoPubLogout()
    case .soap4me: soap4me.signOut()
    case .sakhtv: sakhTV.signOut()
    case .filmix: FilmixAccount.shared.signOut()
    case .lampac: LampacAccount.shared.signOut()
    default: break
    }
  }
}

#endif

// MARK: - Sign-in flows

/// One source's own sign-in alone over a sheet — as Add Account stacks a provider's page
/// over its list. «Добавить источник» and the onboarding's sources step share it, so the
/// flow's lifecycle lives in one place: `onClose` dismisses the flow's own sheet,
/// `onCompleted` a finished sign-in closes it **and** the sheet that presented it (Add
/// Account closes its whole stack; the onboarding stays open underneath).
struct SourceSignInFlow: View {
  let provider: SourceProvider
  let onClose: () -> Void
  let onCompleted: () -> Void
  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @State private var sakhTV = SakhTVAccount.shared
  @State private var filmix = FilmixAccount.shared

  var body: some View {
    content
      // Connected: the sign-in closes itself, and with it the sheet above (Add Account
      // does; kino.pub's own screen only reports through `authState`).
      .onChange(of: authState.phase) { _, phase in
        if phase == .signedIn, provider == .kinopub { onCompleted() }
      }
      .onChange(of: sakhTV.isSignedIn) { _, signedIn in
        if signedIn, provider == .sakhtv { onCompleted() }
      }
      .onChange(of: filmix.isSignedIn) { _, signedIn in
        if signedIn, provider == .filmix { onCompleted() }
      }
      // The code screen's X cancels; a swipe or Esc must too, or the poll would connect
      // the account after the viewer left.
      .onDisappear {
        if provider == .sakhtv, !sakhTV.isSignedIn { sakhTV.cancelSignIn() }
        if provider == .filmix, !filmix.isSignedIn { filmix.cancelSignIn() }
      }
  }

  @ViewBuilder
  private var content: some View {
    switch provider {
    case .kinopub:
#if os(macOS)
      AuthView(model: AuthModel.shared(authService: appContext.authService, authState: authState),
               onClose: onClose)
        .frame(width: 440)
#else
      AuthView(model: AuthModel(authService: appContext.authService, authState: authState),
               onClose: onClose)
#endif
    case .soap4me:
      SourceFormSheet(title: String(format: "Account_SignIn_Title".localized, provider.name)) {
        Soap4meSignInForm(done: onCompleted)
      }
    case .sakhtv:
      AccountSignInView(account: sakhTV, name: provider.name, host: "sakh.tv",
                        mark: provider.markName.flatMap(ProviderMark.image(named:)),
                        // sakh.tv's device codes are five characters.
                        placeholderTiles: 5)
    case .filmix:
      // Filmix's site is filmix.my/consoles; its codes are four characters.
      AccountSignInView(account: filmix, name: provider.name, host: "filmix.my/consoles",
                        mark: nil, placeholderTiles: 4)
    case .lampac:
      SourceFormSheet(title: String(format: "Account_SignIn_Title".localized, provider.name)) {
        LampacConnectForm(done: onCompleted)
      }
    case .plex, .jellyfin, .emby, .playlist:
      if let kind = provider.tvKind {
        TVSourceSheet(kind: kind, onAdded: onCompleted)
      }
    }
  }
}

/// Whether the viewer has this source connected right now — the «Подключён» state of a
/// row in «Добавить источник» and the onboarding's list alike.
extension SourceProvider {
  @MainActor
  func isConnected(kinoPubPhase: AuthPhase) -> Bool {
    switch self {
    case .kinopub: kinoPubPhase == .signedIn
    case .soap4me: Soap4meAccount.shared.isSignedIn
    case .sakhtv: SakhTVAccount.shared.isSignedIn
    case .filmix: FilmixAccount.shared.isSignedIn
    case .lampac: LampacAccount.shared.isSignedIn
    case .plex, .jellyfin, .emby, .playlist:
      TVSourceStore.shared.sources.contains { $0.kind == tvKind }
    }
  }
}

// MARK: - Logo

/// A source's logo in its cell: the full wordmark when the asset exists, else the square
/// mark and the name set large, as Add Account's iCloud row.
struct SourceLogo: View {
  let provider: SourceProvider
  @ScaledMetric(relativeTo: .title) private var height: CGFloat = 34

  var body: some View {
    if let wordmark = ProviderMark.image(named: provider.wordmarkName) {
      wordmark
        .resizable()
        .scaledToFit()
        .frame(height: height)
        .accessibilityHidden(true)
    } else {
      HStack(spacing: 10) {
        mark
          .frame(width: height, height: height)
          .accessibilityHidden(true)
        Text(verbatim: provider.name)
          .font(.title.weight(.semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
    }
  }

  private var mark: some View {
    SourceMark(provider: provider, side: height)
  }
}

/// A source's square mark (the app's asset), or its symbol on a tile.
struct SourceMark: View {
  let provider: SourceProvider
  let side: CGFloat

  var body: some View {
    if let asset = provider.squareMarkName, let image = ProviderMark.image(named: asset) {
      image
        .resizable()
        .scaledToFit()
        .frame(width: side, height: side)
        .clipShape(.rect(cornerRadius: cornerRadius(for: asset), style: .continuous))
    } else {
      Image(systemName: provider.symbol)
        .font(.system(size: side * 0.48, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: side, height: side)
        .background(.fill.tertiary, in: .rect(cornerRadius: side * 0.22, style: .continuous))
    }
  }

  private func cornerRadius(for asset: String) -> CGFloat {
#if os(tvOS)
    side * 0.22
#else
    WatchServiceMark.isAppArtwork(asset) ? 0 : side * 0.22
#endif
  }
}

/// One source's own form alone in a sheet, without the provider list: what Apple TV's
/// Settings › Accounts opens (`TVSettingsCatalog.accountSections`). soap4.me signs
/// in with login and password, Lampac connects by address and key.
struct SourceSignInSheet: View {
  let provider: SourceProvider
  @Environment(\.dismiss) private var dismiss

  var body: some View {
#if os(tvOS)
    // Apple TV signs in on a full screen of its own (Settings › Accounts, the TV app):
    // no bar, no close button (Menu closes), the logo is the only title.
    form
#else
    SourceFormSheet(title: provider.name) { form }
#endif
  }

  @ViewBuilder
  private var form: some View {
    switch provider {
    case .lampac: LampacConnectForm(server: LampacAccount.shared.ownServer, done: { dismiss() })
    default: Soap4meSignInForm(done: { dismiss() })
    }
  }
}

#if os(tvOS)
/// A source's sign-in on Apple TV, as the system's own (Settings › Accounts, the TV app):
/// the logo, the plain system fields one under another — each field is its own plate, never
/// inside a Form row's plate (a friend's Apple TV showed «поле в поле», Sasha 2026-12-14) —
/// the footer or the error under them, and the wide prominent capsule under everything,
/// the sign-in screens' `DeviceCodeSignInView` button. Menu closes the screen.
struct SourceSignInTVLayout<Fields: View>: View {
  let provider: SourceProvider
  /// Nil: nothing under the fields but an error when there is one.
  let footer: Text?
  let error: String?
  let confirmTitle: String
  let canConfirm: Bool
  let isBusy: Bool
  let confirm: @MainActor () -> Void
  @ViewBuilder let fields: Fields

  var body: some View {
    SourceTVColumn(provider: provider) {
      fields.disabled(isBusy)
    } message: {
      // The footer's place is held by the error, so the button never moves.
      if let error {
        Text(verbatim: error).foregroundStyle(.red)
      } else if let footer {
        footer.foregroundStyle(.secondary)
      }
    } actions: {
      // As wide as the fields above it, as the system's own sign-in screens.
      TVSourcePrimaryButton(title: confirmTitle, isEnabled: canConfirm, isBusy: isBusy,
                            maxWidth: .infinity, action: confirm)
    }
  }
}

/// The column every source screen on Apple TV is laid out in: the logo as the only title,
/// the fields or rows, a line under them, the buttons. It draws no background of its own:
/// the full-screen presentation brings the system's blurred one, and a material over that
/// left Plex, Jellyfin and Emby almost black (Sasha 2026-12-25).
struct SourceTVColumn<Content: View, Message: View, Actions: View>: View {
  let provider: SourceProvider
  @ViewBuilder let content: Content
  @ViewBuilder let message: Message
  @ViewBuilder let actions: Actions

  var body: some View {
    VStack(spacing: 44) {
      SourceLogo(provider: provider)
      VStack(spacing: 20) {
        content
      }
      Group {
        message
      }
      .font(.caption)
      .multilineTextAlignment(.center)
      .fixedSize(horizontal: false, vertical: true)
      VStack(spacing: 20) {
        actions
      }
    }
    .frame(maxWidth: 900)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}
#endif

#if os(tvOS)
extension View {
  /// A sign-in or source form over a page exactly as Settings › Accounts opens it: UIKit's
  /// full screen, on the system's blurred backdrop. SwiftUI's own cover is see-through here,
  /// and a material under it came out almost black (Sasha 2026-12-25).
  func tvFullScreenForm<Item: Identifiable, Form: View>(
    item: Binding<Item?>, @ViewBuilder form: @escaping (Item) -> Form
  ) -> some View {
    modifier(TVFullScreenForm(item: item, form: form))
  }
}

private struct TVFullScreenForm<Item: Identifiable, Form: View>: ViewModifier {
  @Binding var item: Item?
  let form: (Item) -> Form

  @Environment(\.appContext) private var appContext
  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @EnvironmentObject private var authState: AuthState
  @EnvironmentObject private var networkMonitor: NetworkMonitor

  func body(content: Content) -> some View {
    content.onChange(of: item?.id) {
      if let item { present(item) }
    }
  }

  /// The form closes itself (`dismiss`, Menu); that clears the item.
  private func present(_ item: Item) {
    guard let presenter = UIApplication.shared.topPresentedController else {
      self.item = nil
      return
    }
    let controller = TVFullScreenFormController(rootView: form(item)
      .onDisappear { self.item = nil }
      .environment(\.appContext, appContext)
      .environment(navigationState)
      .environment(errorHandler)
      .environmentObject(authState)
      .environmentObject(networkMonitor))
    controller.modalPresentationStyle = .fullScreen
    presenter.present(controller, animated: true)
  }
}

/// The blurred backdrop is the system's own, behind the app's window: a full screen shows it
/// by taking its presenter off screen. Over a see-through cover («Где смотреть») that takes
/// away the cover alone, and the page under it stayed in sight; this hides the page too.
private final class TVFullScreenFormController<Content: View>: UIHostingController<Content> {
  private var covered: [UIView] = []

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    guard isBeingPresented else { return }
    var under = presentingViewController?.presentingViewController
    while let controller = under {
      covered.append(controller.view)
      under = controller.presentingViewController
    }
    fadeCovered(to: 0)
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    // Not under the system keyboard, which covers the form without closing it.
    if isBeingDismissed { fadeCovered(to: 1) }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // Closed together with the cover under it: only that one is «being dismissed».
    guard presentedViewController == nil else { return }
    covered.forEach { $0.alpha = 1 }
    covered = []
  }

  private func fadeCovered(to alpha: CGFloat) {
    let views = covered
    let change = { views.forEach { $0.alpha = alpha } }
    guard let transitionCoordinator else { return change() }
    transitionCoordinator.animate(alongsideTransition: { _ in change() })
  }
}
#endif

/// Filmix's device code alone over Settings (Apple TV). The code screen closes itself once
/// Filmix confirms the code and cancels it if the viewer leaves (`AccountSignInView`).
struct FilmixSignInSheet: View {
  var body: some View {
    // Filmix's site is filmix.my/consoles; its codes are four characters.
    AccountSignInView(account: FilmixAccount.shared, name: SourceProvider.filmix.name,
                      host: "filmix.my/consoles", mark: nil, placeholderTiles: 4)
  }
}

#if os(macOS)
/// Add Account's cell: under the pointer the row gets a rounded highlight inset from the
/// group's edges (concentric with its corners), darker on press, and the separators beside
/// it hide, as System Settings' lists; keyboard focus gets exactly the pointer's look
/// (focus = hover).
private struct SourceCellButtonStyle: ButtonStyle {
  var isCompact = false
  /// Tells the list whether this cell is highlighted, so it can hide the separators beside it.
  var onHighlight: (Bool) -> Void = { _ in }

  /// The group's corner radius, and how far the highlight stands in from its edges.
  static let groupRadius: CGFloat = 12
  static let inset: CGFloat = 4

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    SourceCell(configuration: configuration, isCompact: isCompact, onHighlight: onHighlight)
  }

  private struct SourceCell: View {
    let configuration: ButtonStyleConfiguration
    let isCompact: Bool
    let onHighlight: (Bool) -> Void
    @State private var isHovering = false
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled

    private var isLit: Bool { isEnabled && (configuration.isPressed || isHovering || isFocused) }

    var body: some View {
      configuration.label
        .padding(.horizontal, 16)
        .padding(.vertical, isCompact ? 12 : 13)
        .frame(maxWidth: .infinity, minHeight: isCompact ? 44 : 60, alignment: .leading)
        .background {
          if isLit {
            RoundedRectangle(cornerRadius: SourceCellButtonStyle.groupRadius - SourceCellButtonStyle.inset,
                             style: .continuous)
              .fill(configuration.isPressed ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.fill.tertiary))
              .padding(SourceCellButtonStyle.inset)
          }
        }
        .contentShape(.rect)
        .onHover { isHovering = $0 }
        .onChange(of: isLit) { _, lit in onHighlight(lit) }
        .focusEffectDisabled()
    }
  }
}
#endif

// MARK: - Lampac

/// The viewer's Lampac server: its address and the key (`uid`) its `accsdb` knows them by,
/// checked by asking it for a title's sources before the sheet closes.
struct LampacConnectForm: View {
  let done: () -> Void
  @State private var address: String
  @State private var key: String
  @State private var isWorking = false
  @State private var error: String?
  @State private var task: Task<Void, Never>?
  /// Opened from Settings to change a connected server: its confirm says «Готово».
  private let isEditing: Bool

  /// `server`: the connected one, when Settings opens it to change.
  init(server: LampacServer? = nil, done: @escaping () -> Void) {
    self.done = done
    isEditing = server != nil
    var address = server?.baseURL.absoluteString ?? ""
    if address.hasSuffix("/") { address.removeLast() }
    _address = State(initialValue: address)
    _key = State(initialValue: server?.uid ?? "")
  }

  private var canConnect: Bool { LampacAccount.serverURL(from: address) != nil }

  private var confirmTitle: String { (isEditing ? "Done" : "Source_Lampac_Connect").localized }

  var body: some View {
#if os(tvOS)
    SourceSignInTVLayout(provider: .lampac, footer: Text("Source_Lampac_Footer"), error: error,
                         confirmTitle: confirmTitle, canConfirm: canConnect, isBusy: isWorking,
                         confirm: connect) {
      addressField
      keyField
    }
    .onChange(of: address) { error = nil }
    .onChange(of: key) { error = nil }
    .onDisappear { task?.cancel() }
#else
    Form {
      Section {
        SourceLogo(provider: .lampac)
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
      }
      Section {
        addressField
        keyField
      } footer: {
        if let error {
          Text(error).foregroundStyle(.red)
        } else {
          Text("Source_Lampac_Footer")
        }
      }
    }
    .disabled(isWorking)
    .onChange(of: address) { error = nil }
    .onChange(of: key) { error = nil }
    .onDisappear { task?.cancel() }
    .tvSourceConfirm(confirmTitle, isEnabled: canConnect, isBusy: isWorking) {
      connect()
    }
#endif
  }

  private var addressField: some View {
    TextField("Source_Lampac_Address".localized, text: $address, prompt: Text(verbatim: "89.110.70.54:9118"))
      .textContentType(.URL)
#if !os(macOS)
      .textInputAutocapitalization(.never)
      .keyboardType(.URL)
#endif
      .autocorrectionDisabled()
  }

  private var keyField: some View {
    SecureField("Source_Lampac_Key".localized, text: $key)
      .onSubmit { connect() }
  }

  private func connect() {
    guard canConnect, !isWorking else { return }
    isWorking = true
    let address = address
    let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
    task = Task {
      defer { isWorking = false }
      do {
        try await LampacAccount.shared.connect(address: address, key: key)
        guard !Task.isCancelled else { return }
        done()
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
      }
    }
  }
}

// MARK: - soap4.me

/// soap4.me's login and password, checked by signing in before the sheet closes.
struct Soap4meSignInForm: View {
  let done: () -> Void
  @State private var login = ""
  @State private var password = ""
  @State private var isWorking = false
  @State private var asksForFollowSync = false
  @State private var error: String?
  @State private var task: Task<Void, Never>?

  private var canSignIn: Bool {
    !login.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
  }

  var body: some View {
    Group {
#if os(tvOS)
    // No footer: «stays on this device» told the viewer nothing they could act on
    // (Sasha 2026-12-17); the error takes the place when there is one.
    SourceSignInTVLayout(provider: .soap4me, footer: nil, error: error,
                         confirmTitle: "TVSource_SignIn".localized, canConfirm: canSignIn,
                         isBusy: isWorking, confirm: startSignIn) {
      loginField
      passwordField
    }
    .onChange(of: login) { error = nil }
    .onChange(of: password) { error = nil }
    .onDisappear { task?.cancel() }
#else
    Form {
      Section {
        SourceLogo(provider: .soap4me)
          .frame(maxWidth: .infinity)
          .listRowBackground(Color.clear)
      }
      Section {
        loginField
        passwordField
      } footer: {
        if let error {
          Text(error).foregroundStyle(.red)
        } else {
          Text("Source_Soap4me_Footer")
        }
      }
    }
    .disabled(isWorking)
    .onChange(of: login) { error = nil }
    .onChange(of: password) { error = nil }
    // Closed mid sign-in: the attempt ends with the form, so it can neither keep the
    // account nor close a flow opened after it.
    .onDisappear { task?.cancel() }
    .tvSourceConfirm("TVSource_SignIn".localized, isEnabled: canSignIn, isBusy: isWorking) {
      startSignIn()
    }
#endif
    }
    .alert("Source_Soap4me_FollowPrompt", isPresented: $asksForFollowSync) {
      Button("Source_Soap4me_FollowEnable") {
        Soap4meAccount.shared.setFollowSync(true)
        done()
      }
      Button("Source_Soap4me_FollowSkip", role: .cancel) { done() }
    } message: {
      Text("Source_Soap4me_FollowMessage")
    }
  }

  private var loginField: some View {
    TextField("Source_Login".localized, text: $login)
      .textContentType(.username)
#if !os(macOS)
      .textInputAutocapitalization(.never)
      .keyboardType(.emailAddress)
#endif
      .autocorrectionDisabled()
  }

  private var passwordField: some View {
    SecureField("TVSource_Password".localized, text: $password)
      .textContentType(.password)
      .onSubmit { startSignIn() }
  }

  private func startSignIn() {
    guard canSignIn, !isWorking else { return }
    isWorking = true
    let login = login.trimmingCharacters(in: .whitespaces)
    let password = password
    task = Task {
      defer { isWorking = false }
      do {
        try await Soap4meAccount.shared.signIn(login: login, password: password)
        guard !Task.isCancelled else { return }
        asksForFollowSync = true
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        self.error = error.localizedDescription
      }
    }
  }
}

#if os(macOS)
/// A source row's «…»: dots at rest, a small grey circle under the pointer, as the
/// bordered circle drew it — but a 28-pt square takes the click. The AppKit-backed
/// `.bordered`/`.borderless` menu buttons size to the glyph and ignore the label's frame
/// (AX 12×12 and 20×14), so the click landed only on the dots (Sasha 2026-12-14,
/// «феноменальная область тапа»); a `.plain` menu button is as big as its label.
private struct SourceRowMenu<Items: View>: View {
  @ViewBuilder let items: () -> Items
  @State private var hovering = false

  var body: some View {
    Menu(content: items) {
      Image(systemName: "ellipsis")
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .background {
          Circle()
            .fill(.fill.tertiary)
            .frame(width: 18, height: 18)
            .opacity(hovering ? 1 : 0)
        }
        .contentShape(.rect)
        .accessibilityLabel(Text("SectionMenuMore"))
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
    .fixedSize()
    .onHover { hovering = $0 }
  }
}
#endif
