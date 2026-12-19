import SwiftUI
import PiraticUI

/// Manual presentations in Developer settings. No launch policy or saved opt-out.
enum OnboardingVariant: String, CaseIterable, Identifiable {
  case sheet
  #if os(tvOS)
  case fullScreen
  #elseif os(iOS)
  case glass
  #endif

  var id: String { rawValue }

  var title: String {
    switch self {
    case .sheet: "Onboarding_Sheet".localized
    #if os(tvOS)
    case .fullScreen: "Onboarding_FullScreen".localized
    #elseif os(iOS)
    case .glass: "Onboarding_Glass".localized
    #endif
    }
  }

  static var launchPreview: Self? {
    #if DEBUG
    guard DebugLaunch.onboarding else { return nil }
    #if os(tvOS)
    if UserDefaults.standard.bool(forKey: "PIRATICOnboardingFullScreen") { return .fullScreen }
    #elseif os(iOS)
    if UserDefaults.standard.bool(forKey: "PIRATICOnboardingGlass") { return .glass }
    #endif
    return .sheet
    #else
    return nil
    #endif
  }
}

#if os(tvOS)
/// TVSettingKit requests presentation from the root, which owns the account environment.
@MainActor
@Observable
final class OnboardingCoordinator {
  static let shared = OnboardingCoordinator()
  var variant = OnboardingVariant.launchPreview
}
#endif

struct OnboardingSheet: View {
  let variant: OnboardingVariant
  @EnvironmentObject private var authState: AuthState
  @Environment(\.dismiss) private var dismiss
  @State private var dontShowAgain = false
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
    let gap: CGFloat = 24
    VStack(spacing: 16) {
      heading
      ScrollView {
        VStack(spacing: gap) {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: 2), spacing: gap) {
            sourceRows
          }
          trackerRows
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 20))
        .padding(.horizontal, 52)
        .padding(.vertical, 20)
      }
      .scrollBounceBehavior(.basedOnSize)
      .focusSection()
      HStack(spacing: gap) {
        if connected {
          Button("Done") { dismiss() }
        } else {
          Button("Onboarding_Skip") { dismiss() }
          Button("Onboarding_RemindLater") { dismiss() }
            .accessibilityIdentifier("setup.later")
        }
      }
      .buttonStyle(.bordered)
      .focusSection()
    }
    .padding(.vertical, 40)
    .frame(width: 1120, height: variant == .fullScreen ? 840 : 810)
    .foregroundStyle(.primary)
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
            Group {
              sourceRows
              trackerRows
            }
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
          .font(.body.weight(.medium))
          #if os(iOS)
          .frame(maxWidth: .infinity)
          #else
          .padding(.horizontal, 8)
          #endif
      }
      #if os(iOS)
      .buttonStyle(.glass)
      .controlSize(.large)
      .padding(.horizontal, 24)
      #else
      .buttonStyle(.bordered)
      .tint(.primary)
      .controlSize(.regular)
      .frame(minHeight: 44)
      #endif
      .buttonBorderShape(.capsule)
      .padding(.vertical, 8)
      .accessibilityIdentifier("setup.dismiss")
    }
    .sheet(item: $source) { signIn($0) }
    .sheet(item: $integration) { accountSignIn($0) }
    #if os(macOS)
    .macSheetFrame(width: 480, height: 700)
    #elseif os(iOS)
    .presentationDetents([.height(760), .large])
    .presentationDragIndicator(.hidden)
    .modifier(SetupBackground(variant: variant))
    #endif
    #endif
  }

  private var heading: some View {
    VStack(spacing: 8) {
      Text(connected ? "Onboarding_Connected_Title" : "Onboarding_Sources_Title")
        #if os(tvOS)
        .font(.title2.bold())
        #else
        .font(.title.bold())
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
  private var sourceRows: some View {
    ForEach(SourceProvider.allCases) { provider in
      let active = provider.isConnected(kinoPubPhase: phase)
      row(provider.name, active: active, action: { source = provider }) {
        SourceMark(provider: provider, side: markSize)
      }
    }
  }

  @ViewBuilder
  private var trackerRows: some View {
    Button {
      expanded.toggle()
    } label: {
      HStack(spacing: 12) {
        #if os(tvOS)
        Text("Onboarding_Trackers")
        Spacer()
        HStack(spacing: -8) {
          ForEach(accounts.filter { $0.markName != nil }.prefix(3)) { item in
            IntegrationIconView(integration: item, size: markSize)
          }
        }
        .accessibilityHidden(true)
        #else
        HStack(spacing: 4) {
          ForEach(accounts.filter { $0.markName != nil }.prefix(3)) { item in
            IntegrationIconView(integration: item, size: markSize)
          }
        }
        .accessibilityHidden(true)
        Text("Integrations")
        Spacer()
        #endif
        chevron(expanded ? "chevron.up" : "chevron.down")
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

  private func chevron(_ symbol: String) -> some View {
    Image(systemName: symbol)
      .foregroundStyle(.tertiary)
      #if !os(tvOS)
      .frame(width: 18)
      #endif
  }

  private var markSize: CGFloat {
    #if os(tvOS)
    44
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
        chevron("chevron.right")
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

#if os(iOS)
private struct SetupBackground: ViewModifier {
  let variant: OnboardingVariant

  @ViewBuilder
  func body(content: Content) -> some View {
    if variant == .glass {
      content
    } else {
      content.presentationBackground(Color.Piratic.background)
    }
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
  OnboardingSheet(variant: .sheet)
    .environmentObject(AuthState(authService: AppContext.shared.authService,
                                 accessTokenService: AppContext.shared.accessTokenService))
}
