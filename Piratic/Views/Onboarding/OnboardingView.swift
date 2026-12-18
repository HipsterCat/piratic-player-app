import SwiftUI
import PiraticUI

/// Offer setup once per process when there is no playback source. Closing it only
/// skips this launch unless the viewer explicitly switches off future offers.
@MainActor
@Observable
final class OnboardingCoordinator {
  static let shared = OnboardingCoordinator()
  static let dontShowAgainKey = "piraticOnboardingDontShowAgain"

  var checkedLaunch = false
  var showsOnboarding = false

  private init() {}

  static func shouldOffer(kinoPubPhase: AuthPhase) -> Bool {
    !UserDefaults.standard.bool(forKey: dontShowAgainKey)
      && !SourceProvider.allCases.contains { $0.isConnected(kinoPubPhase: kinoPubPhase) }
  }
}

struct OnboardingSheet: View {
  @EnvironmentObject private var authState: AuthState
  @Environment(\.dismiss) private var dismiss
  @AppStorage(OnboardingCoordinator.dontShowAgainKey) private var dontShowAgain = false
  @State private var source: SourceProvider?
  @State private var integration: Integration?
  @State private var expanded = false

  // Plex is already offered as a server above. Only show accounts that can sign in here.
  private var accounts: [Integration] {
    Integration.allCases.filter { $0 != .plex && $0.connection == .account }
  }

  private var phase: AuthPhase {
    #if DEBUG
    if DebugLaunch.onboarding && UserDefaults.standard.bool(forKey: "PIRATICOnboardingConnected") {
      return .signedIn
    }
    #endif
    return authState.phase
  }

  private var connected: Bool {
    SourceProvider.allCases.contains { $0.isConnected(kinoPubPhase: phase) }
  }

  private var actionTitle: LocalizedStringKey {
    connected ? "Done" : "Onboarding_Skip"
  }

  var body: some View {
    #if os(tvOS)
    VStack(spacing: 28) {
      heading
      List {
        choices
        Toggle("Onboarding_DontShowAgain", isOn: $dontShowAgain)
      }
      .padding(.horizontal, 48)
      .focusSection()
      Button(actionTitle) { dismiss() }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .controlSize(.large)
    }
    .padding(.vertical, 48)
    .frame(width: 1000, height: 880)
    .modifier(SetupBackground())
    .fullScreenCover(item: $source) { signIn($0) }
    .fullScreenCover(item: $integration) { accountSignIn($0) }
    #else
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 6) {
            heading
              .padding(.top, 28)
              .padding(.bottom, 12)
              .id("heading")
            choices
              .buttonStyle(.plain)
          }
          .padding(.horizontal, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: expanded) { _, open in
          withAnimation {
            proxy.scrollTo(open ? "setup.integrations" : "heading", anchor: .top)
          }
        }
      }
      Button { dismiss() } label: {
        Text(actionTitle)
          .font(.headline)
          .frame(maxWidth: .infinity, minHeight: 34)
      }
      .buttonStyle(.borderedProminent)
      .buttonBorderShape(.capsule)
      .tint(.blue)
      .controlSize(.large)
      .padding(.horizontal, 24)
      .padding(.vertical, 16)
      .accessibilityIdentifier("setup.dismiss")
      .keyboardShortcut(.defaultAction)
    }
    .sheet(item: $source) { signIn($0) }
    .sheet(item: $integration) { accountSignIn($0) }
    #if os(iOS)
    .presentationDetents([.height(760), .large])
    .presentationDragIndicator(.hidden)
    .modifier(SetupBackground())
    #endif
    #endif
  }

  private var heading: some View {
    VStack(spacing: 8) {
      Text(connected ? "Onboarding_Connected_Title" : "Onboarding_Sources_Title")
        .font(.title.bold())
        #if !os(tvOS)
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity)
        .overlay(alignment: .topTrailing) {
          Menu {
            Toggle("Onboarding_DontShowAgain", isOn: $dontShowAgain)
          } label: {
            Image(systemName: "ellipsis")
              .font(.headline)
              .frame(width: 34, height: 34)
              .background(.fill.quaternary, in: Circle())
          }
          #if os(macOS)
          .menuStyle(.borderlessButton)
          #endif
          .foregroundStyle(.primary)
          .menuIndicator(.hidden)
          .fixedSize()
          .accessibilityLabel("More")
        }
        #endif
      Text(connected ? "Onboarding_Connected_Message" : "Onboarding_Sources_Message")
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }
    .multilineTextAlignment(.center)
  }

  @ViewBuilder
  private var choices: some View {
    ForEach(SourceProvider.allCases) { provider in
      let active = provider.isConnected(kinoPubPhase: phase)
      row(provider.name, active: active, action: { source = provider }) {
        SourceMark(provider: provider, side: markSize)
      }
    }
    Button {
      expanded.toggle()
    } label: {
      HStack(spacing: 12) {
        HStack(spacing: 4) {
          ForEach(accounts.filter { $0.markName != nil }.prefix(3)) { item in
            IntegrationIconView(integration: item, size: markSize * 0.8)
          }
        }
        .accessibilityHidden(true)
        Text("Integrations")
        Spacer()
        Image(systemName: expanded ? "chevron.up" : "chevron.down")
          .foregroundStyle(.secondary)
      }
      .setupRow()
    }
    .id("setup.integrations")
    .accessibilityIdentifier("setup.integrations")
    if expanded {
      ForEach(accounts) { item in
        row(item.name, active: item.account?.isSignedIn == true, action: { integration = item }) {
          IntegrationIconView(integration: item, size: markSize)
        }
      }
    }
  }

  private var markSize: CGFloat {
    #if os(tvOS)
    50
    #else
    30
    #endif
  }

  private func row<Mark: View>(_ name: String, active: Bool, action: @escaping () -> Void,
                               @ViewBuilder mark: () -> Mark) -> some View {
    let label = HStack(spacing: 12) {
      mark().accessibilityHidden(true)
      Text(verbatim: name)
      Spacer()
      if active {
        Text("Source_Connected")
          .font(.subheadline)
          .foregroundStyle(.secondary)
        Image(systemName: "checkmark.circle.fill")
          .foregroundStyle(.green)
      } else {
        Image(systemName: "chevron.right")
          .foregroundStyle(.tertiary)
      }
    }
    .setupRow()
    return Group {
      if active {
        label.accessibilityElement(children: .combine)
      } else {
        Button(action: action) { label }
      }
    }
  }

  private func signIn(_ provider: SourceProvider) -> some View {
    SourceSignInFlow(provider: provider, onClose: { source = nil }, onCompleted: { source = nil })
  }

  private func accountSignIn(_ item: Integration) -> some View {
    AccountSignInView(integration: item)
      .onDisappear {
        if let account = item.account, !account.isSignedIn { account.cancelSignIn() }
      }
  }
}

#if os(iOS) || os(tvOS)
private struct SetupBackground: ViewModifier {
  @Environment(\.colorScheme) private var scheme

  private var fill: Color {
    #if os(tvOS)
    scheme == .dark ? .black : .white
    #else
    Color.Piratic.background
    #endif
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    #if DEBUG
    if DebugLaunch.onboarding && UserDefaults.standard.bool(forKey: "PIRATICOnboardingGlass") {
      content
    } else {
      content.presentationBackground(fill)
    }
    #else
    content.presentationBackground(fill)
    #endif
  }
}
#endif

private extension View {
  @ViewBuilder
  func setupRow() -> some View {
    #if os(tvOS)
    self
    #else
    self
      .padding(.horizontal, 16)
      .frame(minHeight: 48)
      .background(.fill.quaternary, in: .rect(cornerRadius: 18))
      .contentShape(.rect)
    #endif
  }
}

#Preview("Setup") {
  OnboardingSheet()
    .environmentObject(AuthState(authService: AppContext.shared.authService,
                                 accessTokenService: AppContext.shared.accessTokenService))
}
