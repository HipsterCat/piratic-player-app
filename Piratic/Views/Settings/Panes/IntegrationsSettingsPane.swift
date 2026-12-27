//
//  IntegrationsSettingsPane.swift
//  Piratic
//
//  Settings › Integrations on macOS, iOS and iPadOS, laid out like macOS Internet
//  Accounts: one row per source with its icon and state, each opening a page to add
//  one's own key, switch it off or read about the source. The catalog is `Integration`;
//  tvOS draws the same one through TVSettingKit (`TVSettingsCatalog.dataSourcesSections`).
//
//  Rows carry no subtitle: in Internet Accounts the subtitle lists what is switched on
//  inside an account, and nothing here can be switched per item yet (Sasha, 2026-11-09).
//

import Integrations
import SwiftUI
import PiraticUI

#if !os(tvOS)
struct IntegrationsSettingsPane: View {
  var body: some View {
    // The rows' states are read from storage: drawn again when a page changes one.
    let _ = IntegrationChanges.shared.count
    Form {
      Section {
        NavigationLink(value: SettingsDetailRoute.watchTracking) {
          HStack(spacing: 10) {
            SettingsIconView(systemImage: "checkmark.circle.fill", color: .green)
            Text("Tracking.title")
            Spacer(minLength: 8)
            Text(verbatim: Integration.trackingSummary ?? "")
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .accessibilityElement(children: .combine)
        }
      } footer: {
        Text("Tracking.entry.footer")
      }

      Section {
        ForEach(Integration.available) { integration in
          NavigationLink(value: SettingsDetailRoute.integration(integration)) {
            IntegrationRowLabel(integration: integration, status: integration.status)
          }
        }
      } header: {
        Text("Available")
      }

      Section {
        ForEach(Integration.additional) { integration in
          // A source that cannot be connected yet: the row is there, disabled.
          NavigationLink(value: SettingsDetailRoute.integration(integration)) {
            IntegrationRowLabel(integration: integration, status: integration.status)
          }
          .disabled(!integration.isSupported)
        }
      } header: {
        Text("Integrations_Section_Additional")
      }

      if FeatureFlags.addonsByLink { AddonsSection() }
    }
    .formStyle(.grouped)
  }
}

/// Icon and name; the state on the trailing edge for sources that work. The icon is the
/// Settings sidebar's size, as System Settings' own lists are (Sasha, 2026-11-09).
private struct IntegrationRowLabel: View {
  let integration: Integration
  /// Read by the list, which observes the stored flags: `Integration.status` reads storage
  /// directly, so a row handed only the (unchanged) integration would keep its old status.
  let status: Integration.Status

  var body: some View {
    HStack(spacing: 10) {
      IntegrationIconView(integration: integration)
      Text(verbatim: integration.name)
      Spacer(minLength: 8)
      if status.isShownInList {
        Text(verbatim: status.title)
          .foregroundStyle(.secondary)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// One source's page: who it is, the viewer's own key and its switch.
struct IntegrationDetailView: View {
  let integration: Integration

  @StateObject private var keyModel: IntegrationKeySettingsModel
  /// Kinopoisk: use the key. TMDB: ask TMDB directly with it (the proxy switch's inverse).
  @AppStorage private var keyEnabled: Bool
  @Environment(\.openURL) private var openURL

  @State private var isEnteringKey = false
  @State private var keyDraft = ""
  /// OpenSubtitles' account, optional beside its key.
  @State private var usernameDraft = ""
  @State private var passwordDraft = ""
  /// Set when Verify failed: the alert comes back saying why.
  @State private var keyFailure: String?
  @State private var isShowingHelp = false
  @State private var isConfirmingDisconnect = false
  @State private var isSigningIn = false
  /// MyShows' token is being checked.
  @State private var isCheckingToken = false
  @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 64

  init(integration: Integration) {
    self.integration = integration
    let provider = integration.keyProvider ?? .kinopoisk
    _keyModel = StateObject(wrappedValue: IntegrationKeySettingsModel(keyProvider: provider, integration: integration))
    _keyEnabled = AppStorage(wrappedValue: true, provider.enabledDefaultsKey)
  }

  private var isAccount: Bool { integration.accountEntry != nil }
  private var hasKey: Bool { !isAccount && isConnected }
  /// A key added, or an account signed in to.
  private var isConnected: Bool { integration.isConnected }

  var body: some View {
    // Everything here is read from storage, `Integration.status` included.
    let _ = (IntegrationChanges.shared.count, keyEnabled)
    Form {
      // The header card of a System Settings pane: the mark large and centred, the name,
      // what the source is, Learn More (Sasha, 2026-11-09). No mark, no picture.
      Section {
        header
        ForEach(integration.notes, id: \.self) { note in
          Text(verbatim: note.textKey.localized)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }

      // What the source brings, a small mark or symbol each; the connect buttons under it.
      Section {
        ForEach(integration.provides, id: \.self) { item in
          Label {
            Text(LocalizedStringKey(item.titleKey))
          } icon: {
            IntegrationProvidedIcon(item: item)
          }
        }
      } header: {
        if !integration.provides.isEmpty {
          Text("Integration_Provides")
        }
      } footer: {
        if integration != .tmdb, !integration.hasDataSwitch, !hasKey {
          actions
        }
      }

      if integration.hasDataSwitch, let data = integration.dataSwitch {
        Section {
          Toggle(LocalizedStringKey(data.titleKey), isOn: binding(data))
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(data.footerKey))
            actions
          }
        }
      } else if integration == .tmdb {
        Section {
          Toggle("TMDB Proxy", isOn: proxyBinding)
            .disabled(!hasKey)
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text(hasKey ? "Integration_TMDB_ProxyFooter" : "Integration_TMDB_ProxyFooter_NoKey")
            actions
          }
        }
      } else if hasKey {
        Section {
          Toggle("Integration_Status_APIKey", isOn: $keyEnabled)
        } footer: {
          VStack(alignment: .leading, spacing: 8) {
            Text("Integration_KeyToggle_Footer")
            actions
          }
        }
      }

      if isConnected {
        ForEach(integration.trackingSwitches) { item in
          Section {
            TrackingToggle(item: item)
          } footer: {
            Text(LocalizedStringKey(item.footerKey))
          }
        }
      }
    }
    .formStyle(.grouped)
    .alert(String(format: "Connect %@".localized, integration.name), isPresented: $isEnteringKey) {
      SecureField(LocalizedStringKey(integration.tokenEntry != nil ? "Integration_Token" : "API key"), text: $keyDraft)
#if os(iOS) || os(visionOS)
        .textContentType(.password)
#endif
      if integration.keyEntry?.takesLogin == true {
        TextField("Integration_OpenSubtitles_Username", text: $usernameDraft)
#if os(iOS) || os(visionOS)
          .textContentType(.username)
          .textInputAutocapitalization(.never)
#endif
          .autocorrectionDisabled()
        SecureField("Integration_OpenSubtitles_Password", text: $passwordDraft)
#if os(iOS) || os(visionOS)
          .textContentType(.password)
#endif
      }
      Button("Cancel", role: .cancel) {
        keyFailure = nil
      }
      Button("Verify", role: .confirm) {
        Task { await verify() }
      }
      .disabled(keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    } message: {
      Text(verbatim: keyFailure ?? keyPrompt)
    }
    .confirmationDialog(
      String(format: (isAccount ? "Sign out of %@?" : "Disconnect %@?").localized, integration.name),
      isPresented: $isConfirmingDisconnect
    ) {
      if isAccount {
        Button("Sign Out", role: .destructive) {
          integration.signOut()
        }
      } else {
        Button("Disconnect", role: .destructive) {
          keyModel.disconnect()
        }
      }
    } message: {
      Text(verbatim: (integration.accountEntry?.signOutKey ?? "Integration_Disconnect_Message").localized)
    }
    .sheet(isPresented: $isSigningIn) {
      AccountSignInView(integration: integration)
    }
  }

  private func binding(_ item: Integration.Switch) -> Binding<Bool> {
    Binding(get: { item.isOn }, set: { UserDefaults.standard.set($0, forKey: item.key) })
  }

  /// The TMDB proxy switch: on is the default path; off asks TMDB with the viewer's key.
  private var proxyBinding: Binding<Bool> {
    Binding(
      get: { !hasKey || !keyEnabled },
      set: { keyEnabled = !$0 }
    )
  }

  // MARK: Header

  private var header: some View {
    // Metrics of System Settings' own pane headers: 64 pt icon, spacing 5, bold title,
    // callout description with 2.5 line spacing, 8 above and 10 below.
    VStack(spacing: 5) {
      if integration.markImage != nil {
        IntegrationIconView(integration: integration, size: iconSize)
      }
      Text(verbatim: integration.name)
        .font(.title.weight(.bold))
      Text(verbatim: integration.about)
        .font(.callout)
        .lineSpacing(2.5)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 6) {
        // Secondary only on the status text: set on the whole row it also greyed the
        // «Learn More…» link, which keeps the system link/tint colour.
        Group {
          if keyModel.validationState == .checking || isCheckingToken {
            ProgressView()
              .controlSize(.small)
            Text("Checking…")
          } else {
            Text(verbatim: statusLine)
          }
          Text(verbatim: "·")
        }
        .foregroundStyle(.secondary)
        Button("Learn More…") { openURL(integration.website) }
          // System accent, link pointer, dims on hover / focus (Sasha, 2026-12-02):
          // `.link` drew AppKit's darker linkColor with no hover feedback.
          .buttonStyle(.systemLink)
          .help(integration.website.absoluteString)
      }
      .font(.callout)
    }
    .multilineTextAlignment(.center)
    .frame(maxWidth: .infinity)
    .padding(.top, 8)
    .padding(.bottom, 10)
  }

  private var statusLine: String {
    if integration.status == .apiKey, keyModel.validationState == .validButQuotaExceeded {
      return "Integration_Status_APIKey_Quota".localized
    }
    return integration.status.title
  }

  // MARK: Actions

  /// Under the last group, as Internet Accounts puts Delete Account… and its "?".
  private var actions: some View {
    HStack {
      if integration.isBuiltIn {
        // Nothing to connect: the switch above is the whole page.
      } else if isAccount {
        if isConnected {
          Button("Sign Out…") { isConfirmingDisconnect = true }
        } else {
          Button("Sign In…") {
            if integration.tokenEntry != nil { beginKeyEntry() } else { isSigningIn = true }
          }
          .disabled(!integration.isSupported || isCheckingToken)
        }
      } else if hasKey {
        Button("Change Key…") { beginKeyEntry() }
        Button("Disconnect…") { isConfirmingDisconnect = true }
      } else {
        Button("Add Key…") { beginKeyEntry() }
          .disabled(!integration.isSupported || keyModel.validationState == .checking)
      }
      Spacer()
      helpButton
    }
    .padding(.top, 8)
  }

  @ViewBuilder
  private var helpButton: some View {
#if os(macOS)
    HelpLink { isShowingHelp = true }
      .popover(isPresented: $isShowingHelp, arrowEdge: .bottom) { help }
#else
    Button {
      isShowingHelp = true
    } label: {
      Image(systemName: "questionmark")
    }
    .buttonStyle(.bordered)
    .buttonBorderShape(.circle)
    .accessibilityLabel("Help")
    .popover(isPresented: $isShowingHelp) {
      help.presentationCompactAdaptation(.popover)
    }
#endif
  }

  private var help: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(verbatim: integration.name)
        .font(.headline)
      Text(verbatim: integration.connectHelp)
        .fixedSize(horizontal: false, vertical: true)
      if let page = integration.keyPage {
        Link(String(format: (integration.tokenEntry != nil ? "Integration_GetToken" : "Get a key at %@").localized,
                    page.host() ?? integration.host),
             destination: page)
      }
      Link(integration.host, destination: integration.website)
    }
    .buttonStyle(.systemLink)
    .padding()
    .frame(idealWidth: 340, maxWidth: 380, alignment: .leading)
  }

  private var keyPrompt: String {
    (integration.keyEntry?.promptKey ?? integration.tokenEntry?.promptKey ?? integration.helpKey).localized
  }

  private func beginKeyEntry() {
    keyFailure = nil
    keyDraft = ""
    usernameDraft = integration.keyEntry?.takesLogin == true ? keyModel.storedUsername : ""
    passwordDraft = ""
    isEnteringKey = true
  }

  private func verify() async {
    if let account = integration.tokenAccount {
      isCheckingToken = true
      keyFailure = await account.connect(token: keyDraft)
      isCheckingToken = false
      if keyFailure == nil { keyDraft = "" } else { isEnteringKey = true }
      return
    }
    guard integration.keyProvider != nil else { return }
    await keyModel.check(key: keyDraft, username: usernameDraft, password: passwordDraft)
    if let failure = keyModel.failureText {
      // Back to the alert, the key still in the field, with why it failed.
      keyFailure = failure
      isEnteringKey = true
    } else {
      keyFailure = nil
      keyDraft = ""
      passwordDraft = ""
    }
  }
}
#endif
