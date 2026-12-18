//
//  OnboardingView.swift
//  Piratic
//
//  A single optional setup sheet. Each provider uses the same sign-in flow as
//  Add Source, so cancelling or completing sign-in returns to setup.
//

import SwiftUI
import PiraticUI
import PiraticMetadata

// MARK: - Coordinator

/// When the onboarding sheet is up and which page it shows. Process-scoped like
/// `SourceConnection`: a language change remounts the root, and the sheet comes back
/// over it from this state rather than from a `@State` that died with the old tree.
@MainActor
@Observable
final class OnboardingCoordinator {
  static let shared = OnboardingCoordinator()

  enum Step: Int, CaseIterable, Identifiable {
    case welcome
    case sources
    case finish

    var id: Int { rawValue }

    init?(debugName: String) {
      switch debugName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
      case "welcome": self = .welcome
      case "sources": self = .sources
      case "finish": self = .finish
      default: return nil
      }
    }
  }

  /// «Не предлагать больше» on the last page. Skipped only for this launch: without the
  /// switch the offer comes back at the next one, while nothing is connected (Sasha,
  /// 2026-12-18).
  static let dontShowAgainKey = "piraticOnboardingDontShowAgain"

  /// The sources the sheet offers — the accounts a person connects alone. Plex, Jellyfin
  /// and an IPTV playlist stay in «Добавить источник».
  static let offeredSources: [SourceProvider] = [.kinopub, .soap4me, .sakhtv, .filmix, .lampac]

  var checkedLaunch = false
  var showsOnboarding = false
  var step: Step = .welcome

  private init() {}

  func open(step: Step = .welcome) {
    self.step = step
    showsOnboarding = true
  }

  func dismiss() {
    showsOnboarding = false
  }

  /// Offered at launch while nothing is connected and the switch is off.
  static func shouldOffer(kinoPubPhase: AuthPhase) -> Bool {
    guard !UserDefaults.standard.bool(forKey: dontShowAgainKey) else { return false }
    return !anySourceConnected(kinoPubPhase: kinoPubPhase)
  }

  static func anySourceConnected(kinoPubPhase: AuthPhase) -> Bool {
    (offeredSources + [.plex, .jellyfin]).contains { $0.isConnected(kinoPubPhase: kinoPubPhase) }
      || !TVSourceStore.shared.sources.isEmpty
  }
}

// MARK: - Sheet

struct OnboardingSheet: View {
  @State private var coordinator = OnboardingCoordinator.shared
  @EnvironmentObject private var authState: AuthState
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var displayedStep: OnboardingCoordinator.Step
  @State private var direction: Direction = .forward
  @Environment(\.colorScheme) private var scheme
  @State private var moreSources = false
  @State private var integrations = false
  @State private var flow: SourceProvider?
  @State private var language = AppLanguage.shared
  @AppStorage(OnboardingCoordinator.dontShowAgainKey) private var dontShowAgain = false
  @AppStorage(AppearancePreference.storageKey) private var appearanceRaw =
    AppearancePreference.system.rawValue

  private enum Direction {
    case forward
    case backward
  }

  init(initialStep: OnboardingCoordinator.Step? = nil) {
    _displayedStep = State(initialValue: initialStep ?? OnboardingCoordinator.shared.step)
  }

  var body: some View {
    VStack(spacing: 0) {
      ZStack {
        page(displayedStep)
          .id(displayedStep)
          .geometryGroup()
          .transition(pageTransition)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      bottomBar
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    #if os(tvOS)
    .frame(width: 840, height: 780)
    #elseif os(macOS)
      // The Info sheet's header: the glass xmark leading, no title bar.
      .safeAreaBar(edge: .top) {
        HStack {
          SheetCloseButton { coordinator.dismiss() }
          Spacer(minLength: 0)
        }
        .padding(.horizontal, SheetCloseButton.inset)
        .padding(.top, SheetCloseButton.inset)
        .padding(.bottom, 6)
      }
    #endif
    #if os(iOS)
    .presentationDetents([.height(650), .large])
    .presentationDragIndicator(.visible)
    #endif
    #if !os(tvOS)
    .sheet(isPresented: $moreSources) { AddSourceSheet() }
    .sheet(isPresented: $integrations) {
      NavigationStack {
        IntegrationsSettingsPane()
          .navigationTitle("Integrations")
          .navigationDestination(for: SettingsDetailRoute.self) { route in
            if case .integration(let integration) = route {
              IntegrationDetailView(integration: integration)
                .navigationTitle(integration.name)
            }
          }
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { integrations = false }
            }
          }
      }
      #if os(macOS)
      .macSheetFrame(width: 480, height: 600)
      #endif
    }
    #endif
    .sheet(item: $flow) { provider in
      SourceSignInFlow(provider: provider,
                       onClose: { flow = nil },
                       onCompleted: { flow = nil })
    }
  }

  // MARK: Pages

  @ViewBuilder
  private func page(_ step: OnboardingCoordinator.Step) -> some View {
    switch step {
    case .welcome: welcomePage
    case .sources: sourcesPage
    case .finish: finishPage
    }
  }

  private var welcomePage: some View {
    ScrollView {
      VStack(spacing: 28) {
        Spacer(minLength: 20)
        Image("piratic_icon")
          .resizable()
          .scaledToFit()
          .frame(width: 96, height: 96)
          .clipShape(.rect(cornerRadius: 22, style: .continuous))
          .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
          .accessibilityHidden(true)
        VStack(spacing: 10) {
          Text(verbatim: "Piratic")
            .font(.largeTitle.weight(.bold))
          Text("Onboarding_Welcome_Message")
            .font(.body)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        languagePicker
        Spacer(minLength: 8)
      }
      #if !os(tvOS)
      .frame(maxWidth: 440)
      #endif
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 28)
      .padding(.top, 32)
      .padding(.bottom, 12)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private var languagePicker: some View {
    VStack(spacing: 10) {
      Text("Onboarding_Language")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
      HStack(spacing: 10) {
        // Each language in its own tongue, as every system picker writes them.
        languageCard(code: "ru", name: "Русский")
        languageCard(code: "en", name: "English")
      }
    }
  }

  private func languageCard(code: String, name: String) -> some View {
    let selected = language.code == code
    return Button {
      Task { await language.apply(code) }
    } label: {
      HStack(spacing: 8) {
        Text(verbatim: name)
          .font(.body.weight(.medium))
          .foregroundStyle(.primary)
        if selected {
          Image(systemName: "checkmark.circle.fill")
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 13)
      .contentShape(.rect)
    }
    #if os(tvOS)
    .buttonStyle(.card)
    #else
    .buttonStyle(.plain)
    #endif
    .background {
      selectionShape(selected: selected)
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private var sourcesPage: some View {
    ScrollView {
      VStack(spacing: 20) {
        VStack(spacing: 8) {
          Text("Onboarding_Sources_Title")
            .font(.title2.weight(.bold))
            .multilineTextAlignment(.center)
          Text("Onboarding_Sources_Message")
            .font(.subheadline)
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        VStack(spacing: 0) {
          ForEach(Array(OnboardingCoordinator.offeredSources.enumerated()), id: \.element) {
            index, provider in
            sourceRow(provider)
            if index < OnboardingCoordinator.offeredSources.count - 1 {
              Divider()
                .padding(.leading, 66)
            }
          }
        }
        .background(.fill.quinary, in: .rect(cornerRadius: 18, style: .continuous))
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        #if os(tvOS)
          .focusSection()
        #endif
        #if !os(tvOS)
        Button("Onboarding_MoreSources") { moreSources = true }
          .font(.subheadline)
          .buttonStyle(.glass)
        #endif
      }
      #if !os(tvOS)
      .frame(maxWidth: 480)
      #endif
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 24)
      .padding(.top, 32)
      .padding(.bottom, 12)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func sourceRow(_ provider: SourceProvider) -> some View {
    let connected = provider.isConnected(kinoPubPhase: authState.phase)
    return Button { if !connected { flow = provider } } label: {
      HStack(spacing: 12) {
        SourceMark(provider: provider, side: 40)
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: provider.name)
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
          Text(provider.onboardingDetail)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: 8)
        if connected {
          Image(systemName: "checkmark.circle.fill")
            .font(.body)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        } else {
          Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
        }
      }
      .padding(.horizontal, 13)
      .padding(.vertical, 11)
      .contentShape(.rect)
    }
    #if os(tvOS)
    .buttonStyle(.card)
    #else
    .buttonStyle(.plain)
    #endif
    .disabled(connected)
    .accessibilityLabel(Text(verbatim: provider.name))
    .accessibilityHint(connected ? Text("Source_Connected") : Text("Onboarding_Connect"))
  }

  private var finishPage: some View {
    ScrollView {
      VStack(spacing: 20) {
        VStack(spacing: 8) {
          Text("Onboarding_Finish_Title")
            .font(.title2.weight(.bold))
            .multilineTextAlignment(.center)
          if let summary = connectedSummary {
            summary
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            Text("Onboarding_Finish_NoSources")
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        #if !os(tvOS)
        Button { integrations = true } label: {
          Label("Integrations", systemImage: "link")
        }
        .buttonStyle(.glass)
        #endif
        appearancePicker
        dontShowAgainRow
        Spacer(minLength: 0)
      }
      #if !os(tvOS)
      .frame(maxWidth: 480)
      #endif
      .frame(maxWidth: .infinity)
      .padding(.horizontal, 24)
      .padding(.top, 32)
      .padding(.bottom, 12)
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  /// The connected sources as one line above «всё готово», or nil while there are none.
  private var connectedSummary: Text? {
    let names = (OnboardingCoordinator.offeredSources + [.plex, .jellyfin])
      .filter { $0.isConnected(kinoPubPhase: authState.phase) }
      .map(\.name)
    guard !names.isEmpty || !TVSourceStore.shared.sources.isEmpty else { return nil }
    if names.isEmpty { return Text("Source_Connected") }
    return Text(verbatim: "Onboarding_Finish_Connected".localized + " " + names.joined(separator: " · "))
  }

  private var appearancePicker: some View {
    VStack(spacing: 10) {
      Text("Onboarding_Appearance")
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
      HStack(spacing: 10) {
        ForEach(AppearancePreference.allCases) { preference in
          appearanceCard(preference)
        }
      }
    }
  }

  private func appearanceCard(_ preference: AppearancePreference) -> some View {
    let selected = AppearancePreference(rawValue: appearanceRaw) == preference
    return Button { appearanceRaw = preference.rawValue } label: {
      VStack(spacing: 8) {
        Image(systemName: appearanceIcon(preference))
          .font(.title3.weight(.medium))
          .foregroundStyle(.primary)
        Text(preference.titleKey)
          .font(.caption.weight(.medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .minimumScaleFactor(0.8)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 14)
      .contentShape(.rect)
    }
    #if os(tvOS)
    .buttonStyle(.card)
    #else
    .buttonStyle(.plain)
    #endif
    .background {
      selectionShape(selected: selected)
    }
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func appearanceIcon(_ preference: AppearancePreference) -> String {
    switch preference {
    case .system: "circle.lefthalf.filled"
    case .light: "sun.max"
    case .dark: "moon"
    }
  }

  private var dontShowAgainRow: some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Onboarding_DontShowAgain")
          .font(.body)
          .foregroundStyle(.primary)
        Text("Onboarding_DontShowAgain_Message")
          .font(.caption)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      Toggle("Onboarding_DontShowAgain", isOn: $dontShowAgain)
        .labelsHidden()
    }
    .padding(14)
    .background(.fill.quinary, in: .rect(cornerRadius: 16, style: .continuous))
  }

  /// A selectable card's plate: filled and ringed while chosen, quiet otherwise.
  @ViewBuilder
  private func selectionShape(selected: Bool) -> some View {
    RoundedRectangle(cornerRadius: 14, style: .continuous)
      .fill(selected ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary))
      .overlay {
        if selected {
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.3), lineWidth: 1)
        }
      }
  }

  // MARK: Bottom bar

  private var bottomBar: some View {
    VStack(spacing: 14) {
      HStack(spacing: 6) {
        ForEach(OnboardingCoordinator.Step.allCases) { step in
          Capsule()
            .fill(step == displayedStep ? AnyShapeStyle(Color.primary)
                                        : AnyShapeStyle(Color.primary.opacity(0.22)))
            .frame(width: step == displayedStep ? 18 : 6, height: 6)
        }
      }
      .animation(.smooth(duration: 0.3), value: displayedStep)
      .accessibilityHidden(true)
      HStack(spacing: 12) {
        if displayedStep != .welcome {
          Button("Back") { goTo(displayedStep == .finish ? .sources : .welcome) }
            .buttonStyle(.glass)
            .controlSize(.large)
        } else {
          Button("Onboarding_Skip") { coordinator.dismiss() }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        Spacer(minLength: 0)
        Button(action: primaryAction) {
          Text(primaryTitle)
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .tint(scheme == .dark ? Color.white : Color.black)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        #if !os(tvOS)
        .keyboardShortcut(.defaultAction)
        #endif
      }
    }
    .padding(.horizontal, 24)
    .padding(.top, 10)
    .padding(.bottom, 14)
    #if os(tvOS)
      .focusSection()
    #endif
  }

  private var primaryTitle: LocalizedStringKey {
    displayedStep == .finish ? "Onboarding_Start" : "Onboarding_Continue"
  }

  private func primaryAction() {
    switch displayedStep {
    case .welcome: goTo(.sources)
    case .sources: goTo(.finish)
    case .finish: coordinator.dismiss()
    }
  }

  private func goTo(_ step: OnboardingCoordinator.Step) {
    direction = step.rawValue >= displayedStep.rawValue ? .forward : .backward
    withAnimation(motionAnimation) {
      displayedStep = step
      coordinator.step = step
    }
  }

  // MARK: Motion

  private var motionAnimation: Animation {
    reduceMotion ? .easeInOut(duration: 0.14) : .smooth(duration: 0.45)
  }

  /// The one page motion of the first-run flows: a directional push with a slight scale,
  /// opacity under Reduce Motion.
  private var pageTransition: AnyTransition {
    guard !reduceMotion else { return .opacity }
    let entering: Edge = direction == .forward ? .trailing : .leading
    let leaving: Edge = direction == .forward ? .leading : .trailing
    return .asymmetric(
      insertion: .move(edge: entering).combined(with: .scale(scale: 0.97)),
      removal: .move(edge: leaving).combined(with: .scale(scale: 0.985))
    )
  }
}

// MARK: - Source rows

extension SourceProvider {
  /// The one line under the name in the onboarding's list — what the source gives.
  var onboardingDetail: String {
    switch self {
    case .kinopub: "Onboarding_Source_KinoPub".localized
    case .soap4me: "Onboarding_Source_Soap4Me".localized
    case .sakhtv: "Onboarding_Source_Sakhtv".localized
    case .filmix: "Onboarding_Source_Filmix".localized
    case .lampac: "Onboarding_Source_Lampac".localized
    case .plex, .jellyfin, .playlist: ""
    }
  }
}

// MARK: - Previews

#if DEBUG
private struct OnboardingStepPreview: View {
  let step: OnboardingCoordinator.Step

  var body: some View {
    OnboardingSheet(initialStep: step)
      .environmentObject(AuthState(authService: AppContext.shared.authService,
                                   accessTokenService: AppContext.shared.accessTokenService))

  }
}

#Preview("Онбординг — приветствие") {
  OnboardingStepPreview(step: .welcome)
}

#Preview("Онбординг — источники") {
  OnboardingStepPreview(step: .sources)
}

#Preview("Онбординг — готово") {
  OnboardingStepPreview(step: .finish)
}
#endif