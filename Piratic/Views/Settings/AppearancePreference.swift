//
//  AppearancePreference.swift
//  Piratic
//
//  Settings › Appearance › Theme. Default System; Light / Dark override the
//  window. DEBUG `-PIRATICForceColorScheme` still wins at launch.
//

import PiraticUI
import SwiftUI

/// App-wide light / dark choice. Stored as a string in UserDefaults so
/// `@AppStorage`, tvOS TVSettingKit bindings, and the root color-scheme
/// modifier share one key.
enum AppearancePreference: String, CaseIterable, Identifiable, Sendable {
  case system
  case light
  case dark

  static let storageKey = "appearancePreference"

  var id: String { rawValue }

  var titleKey: LocalizedStringKey {
    switch self {
    case .system: return "Theme_System"
    case .light: return "Light"
    case .dark: return "Dark"
    }
  }

  /// Localized label for non-SwiftUI chrome (TVSettingKit formatters).
  var localizedTitle: String {
    switch self {
    case .system: return String(localized: "Theme_System")
    case .light: return String(localized: "Light")
    case .dark: return String(localized: "Dark")
    }
  }

  /// `nil` means follow the system. On tvOS that means **omit** `.preferredColorScheme`
  /// entirely (passing `nil` still pinned Dark there).
  var preferredColorScheme: ColorScheme? {
    switch self {
    case .system: return nil
    case .light: return .light
    case .dark: return .dark
    }
  }

  static var current: AppearancePreference {
    let raw = UserDefaults.standard.string(forKey: storageKey) ?? system.rawValue
    return AppearancePreference(rawValue: raw) ?? .system
  }
}

/// tvOS Settings › Вкладки и Главная › Навигация: the classic top tab bar (default), or
/// the system sidebar the Apple TV app has (`TabView` `.sidebarAdaptable`) with the
/// places ticked in «Боковое меню» (Sasha, 2026-12-01, as Plozz offers both). Read once
/// per change by the root shell; the switch applies at once.
enum TVNavigationStyle: String, CaseIterable, Identifiable, Sendable {
  case tabBar
  case sidebar

  static let storageKey = "tvNavigationStyle"

  var id: String { rawValue }

  var localizedTitle: String {
    switch self {
    case .tabBar: return "Вкладки сверху"
    case .sidebar: return "Боковое меню"
    }
  }

  static var current: TVNavigationStyle {
    UserDefaults.standard.string(forKey: storageKey).flatMap(TVNavigationStyle.init(rawValue:)) ?? .tabBar
  }
}

/// Settings › Appearance › «Размытый фон детальной страницы» (Sasha,
/// 2026-11-30, from another app's title page): the hero's picture fades out into a
/// blurred, darkened copy of itself that stays behind the whole page, and the page is
/// dark over it. On by default since 2026-12-03 (Sasha): the page opens on a blurred copy
/// of the tapped card's poster instead of black while the backdrop loads. Began as a
/// Diagnostics switch; a value set there or here still wins.
enum TitlePageBackdropPreference {
  static let storageKey = "titlePage.blurredBackdrop"
  private static let diagnosticsKey = "featureFlag.titleBlurredBackdrop"

  /// What the viewer chose, on every platform.
  static var isChosen: Bool {
    let defaults = UserDefaults.standard
    return defaults.object(forKey: storageKey) as? Bool
      ?? defaults.object(forKey: diagnosticsKey) as? Bool
      ?? true
  }

  /// Whether the page itself draws the blurred backdrop and goes dark over it. Never on
  /// tvOS: there the picture and its blurred copy are the app's `PageBackdrop`.
  static var isBlurred: Bool {
#if os(tvOS)
    false
#else
    isChosen
#endif
  }
}

/// Settings › Appearance: blurred backgrounds (the title page's backdrop and the poster
/// wash under its hero) drawn instead as a mesh of the picture's four quadrant colours,
/// which the worker sends with every poster, backdrop and cover (`ArtworkColors`, Sasha
/// 2026-12-03, Plex UltraBlur). Off by default: an experiment next to the blur, which
/// stays as it is.
enum ArtworkColorBackdropPreference {
  static let storageKey = "artwork.colorBackdrop"

  static var isOn: Bool {
    UserDefaults.standard.object(forKey: storageKey) as? Bool ?? false
  }
}

/// Settings › Appearance › «Фон детальной страницы»: one picker over the two switches
/// above (`TitlePageBackdropPreference`, `ArtworkColorBackdropPreference`).
enum TitlePageBackgroundStyle: String, CaseIterable, Identifiable, Sendable {
  case blurred
  case colors
  case none

  var id: String { rawValue }

  init(blurred: Bool, colors: Bool) {
    self = !blurred ? .none : colors ? .colors : .blurred
  }

  /// Stored as the two switches; the tvOS settings read and write it here.
  static var current: TitlePageBackgroundStyle {
    get {
      TitlePageBackgroundStyle(blurred: TitlePageBackdropPreference.isChosen,
                               colors: ArtworkColorBackdropPreference.isOn)
    }
    set {
      UserDefaults.standard.set(newValue != .none, forKey: TitlePageBackdropPreference.storageKey)
      UserDefaults.standard.set(newValue == .colors, forKey: ArtworkColorBackdropPreference.storageKey)
    }
  }

  var titleKey: LocalizedStringKey {
    switch self {
    case .blurred: return "TitlePageBackground_Blurred"
    case .colors: return "TitlePageBackground_Colors"
    case .none: return "TitlePageBackground_None"
    }
  }

  /// Short label for the tvOS settings: a row there fits its title and one word.
  var shortTitle: String {
    switch self {
    case .blurred: return String(localized: "TitlePageBackground_Blurred_Short")
    case .colors: return String(localized: "TitlePageBackground_Colors_Short")
    case .none: return String(localized: "TitlePageBackground_None")
    }
  }
}

extension View {
  /// Applies the user's Appearance preference, after DEBUG launch force.
  func piraticAppearancePreference() -> some View {
    modifier(PiraticAppearancePreferenceModifier())
  }
}

#if os(iOS) || os(visionOS)
extension View {
  /// Settings over the page, in the theme picked in it.
  func settingsSheet(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> some View) -> some View {
    modifier(SettingsSheetModifier(isPresented: isPresented, settings: content))
  }
}

/// An open sheet does not follow the root's theme from Dark to Light, and a `nil` scheme of
/// its own does not bring it back to the system's (iOS 27.3). So it is told the scheme by
/// name: under System the one the page below has, which does follow.
private struct SettingsSheetModifier<Settings: View>: ViewModifier {
  @Binding var isPresented: Bool
  @ViewBuilder let settings: () -> Settings
  @Environment(\.colorScheme) private var pageScheme

  func body(content: Content) -> some View {
    content.sheet(isPresented: $isPresented) {
      settings()
        .environment(\.isSettingsSheet, true)
        .modifier(PiraticAppearancePreferenceModifier(systemScheme: pageScheme))
    }
  }
}
#endif

extension View {
  /// Settings › Ratings › Style and Plates, for every score mark below.
  func piraticScoreStyle() -> some View {
    modifier(PiraticScoreStyleModifier())
  }
}

private struct PiraticScoreStyleModifier: ViewModifier {
  @AppStorage(MediaScoreStyle.storageKey) private var style = MediaScoreStyle.color
  @AppStorage(MediaScorePlates.storageKey) private var plates = false

  func body(content: Content) -> some View {
    content
      .environment(\.mediaScoreStyle, style)
      .environment(\.mediaScorePlates, plates)
  }
}

private struct PiraticAppearancePreferenceModifier: ViewModifier {
  @AppStorage(AppearancePreference.storageKey)
  private var rawValue = AppearancePreference.system.rawValue
  /// What System means here; `nil` leaves it to the system.
  var systemScheme: ColorScheme?

  init(systemScheme: ColorScheme? = nil) {
    self.systemScheme = systemScheme
  }

  func body(content: Content) -> some View {
#if DEBUG
    if let forced = LaunchAppearance.forcedColorScheme {
      force(forced, on: content)
    } else {
      apply(content)
    }
#else
    apply(content)
#endif
  }

#if os(tvOS)
  /// On tvOS even `nil` pinned Dark, so System leaves the modifier out.
  @ViewBuilder
  private func apply(_ content: Content) -> some View {
    let preference = AppearancePreference(rawValue: rawValue) ?? .system
    if let scheme = preference.preferredColorScheme {
      force(scheme, on: content)
    } else {
      content
    }
  }
#else
  /// One view for every choice: with an `if` here, going from System to Light or Dark made
  /// the whole window anew, and Settings closed under the finger that picked the theme.
  private func apply(_ content: Content) -> some View {
    force((AppearancePreference(rawValue: rawValue) ?? .system).preferredColorScheme ?? systemScheme, on: content)
  }
#endif

  private func force(_ scheme: ColorScheme?, on content: Content) -> some View {
    content
#if os(iOS)
      .modifier(StatusBarOverDarkPage(isLight: scheme == .light))
#endif
      .preferredColorScheme(scheme)
  }
}

#if os(iOS)
/// The page on screen is dark under the status bar while the app may be light (the title
/// page, `PhoneTitlePageBar`). Set by that page, read at the app root.
struct StatusBarOverDarkKey: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

/// Light clock and icons over a dark page with Theme > Light. The root's
/// `preferredColorScheme` answers for the status bar itself and never asks the page's
/// navigation bar, as it does with System, so they were black on black (2026-12-25).
/// Said by the page's own `toolbarColorScheme` it had no effect: only above the navigation
/// stack. The placement is iOS 27 only; on iOS 26 they stay black.
private struct StatusBarOverDarkPage: ViewModifier {
  /// Theme > Light. Under Dark they are light already.
  let isLight: Bool
  @State private var isOverDark = false

  func body(content: Content) -> some View {
#if compiler(>=6.4)
    // Fixed for the life of the process, so the root keeps its identity.
    if #available(iOS 27.0, *) {
      content
        .toolbarColorScheme(isLight && isOverDark ? .dark : nil, for: .statusBar)
        .onPreferenceChange(StatusBarOverDarkKey.self) { isOverDark = $0 }
    } else {
      content
    }
#else
    content
#endif
  }
}
#endif
