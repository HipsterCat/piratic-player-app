//
//  SettingsMacChrome.swift
//  Piratic
//
//  System Settings–style detail chrome for our custom Settings window (not the
//  SwiftUI Settings scene): the title, and Back / Forward that walk the window's
//  history — across sidebar panes too, as System Settings' do (Sasha, 2026-11-09).
//  Public API only — no swizzling.
//

import SwiftUI

#if os(macOS)
/// A section of Settings asked for from elsewhere in the app (the «Где смотреть» header's
/// «Настроить…»). Kept until the window takes it: open, it hears the notification; opening,
/// it takes it in its first task.
@MainActor
enum SettingsDeepLink {
  static let notification = Notification.Name("PiraticSettingsDeepLink")
  private(set) static var pending: SettingsLocation?

  static func open(_ location: SettingsLocation) {
    pending = location
    NotificationCenter.default.post(name: notification, object: nil)
  }

  static func take() -> SettingsLocation? {
    defer { pending = nil }
    return pending
  }
}

/// Where the Settings window is: a sidebar pane and what was pushed inside it.
struct SettingsLocation: Hashable {
  var category: SettingsCategory
  var path: [SettingsDetailRoute] = []
}

/// The Settings window's Back / Forward history. Every pane picked in the sidebar and
/// every page pushed is a step; Back and Forward move along them like a browser's.
@Observable
@MainActor
final class SettingsHistory {
  private(set) var current: SettingsLocation
  private var backStack: [SettingsLocation] = []
  private var forwardStack: [SettingsLocation] = []
  /// For the rest of the main-queue turn in which a jump changed the pane. With a page open and
  /// its root changed under it, the stack writes an empty path over the page it was just given:
  /// a link to another pane's page landed on that pane's root (2027-01-02). A stack per pane
  /// (`.id`) did the same as it was made; the page set one turn later showed the root first.
  @ObservationIgnored private var hasJustChangedPane = false

  init(_ start: SettingsLocation) {
    current = start
  }

  var canGoBack: Bool { !backStack.isEmpty }
  var canGoForward: Bool { !forwardStack.isEmpty }

  /// What the detail `NavigationStack` is bound to, by key path (`$history.path`). A
  /// `Binding(get:set:)` is a new one on every pass of the window's body, and SwiftUI took
  /// each for a changed path: «Update NavigationAuthority bound path tried to update multiple
  /// times per frame» when the window came back at launch, and a link to a page of another
  /// pane landed on that pane's root (2027-01-01).
  var path: [SettingsDetailRoute] {
    get { current.path }
    set { stackDidChange(to: newValue) }
  }

  func visit(_ location: SettingsLocation) {
    guard location != current else { return }
    backStack.append(current)
    forwardStack.removeAll()
    move(to: location)
  }

  private func move(to location: SettingsLocation) {
    if location.category != current.category {
      hasJustChangedPane = true
      DispatchQueue.main.async { [self] in hasJustChangedPane = false }
    }
    current = location
  }

  func goBack() {
    guard let previous = backStack.popLast() else { return }
    forwardStack.append(current)
    move(to: previous)
  }

  func goForward() {
    guard let next = forwardStack.popLast() else { return }
    backStack.append(current)
    move(to: next)
  }

  /// Moves without leaving a step (the first pane, chosen once the catalog is known).
  func replace(with location: SettingsLocation) {
    current = location
  }

  /// A path the detail `NavigationStack` wrote: a `NavigationLink(value:)` pushed, or the
  /// stack popped on its own. A pop to where Back would go is Back.
  func stackDidChange(to path: [SettingsDetailRoute]) {
    if hasJustChangedPane, path.isEmpty { return }
    let next = SettingsLocation(category: current.category, path: path)
    guard next != current else { return }
    if backStack.last == next {
      goBack()
    } else {
      visit(next)
    }
  }
}

extension View {
  /// Every Settings page, root or pushed: its title and the window's Back / Forward.
  /// The stack's own back button is hidden — Back here is the one way back.
  func settingsMacChrome(title: LocalizedStringKey, isRoot: Bool = true) -> some View {
    modifier(SettingsMacChromeModifier(title: title))
  }
}

private struct SettingsMacChromeModifier: ViewModifier {
  let title: LocalizedStringKey
  @Environment(SettingsHistory.self) private var history: SettingsHistory?

  func body(content: Content) -> some View {
    content
      .navigationTitle(title)
      .navigationBarBackButtonHidden(true)
      .toolbar {
        ToolbarItem(placement: .navigation) {
          // The system's Back / Forward pair (Finder's): one capsule, a hairline between.
          ControlGroup {
            Button("Back", systemImage: "chevron.left") { history?.goBack() }
              .disabled(history?.canGoBack != true)
              .keyboardShortcut("[", modifiers: .command)
              .help("Back")
            Button("Forward", systemImage: "chevron.right") { history?.goForward() }
              .disabled(history?.canGoForward != true)
              .keyboardShortcut("]", modifiers: .command)
              .help("Forward")
          }
          .controlGroupStyle(.navigation)
        }
      }
  }
}
#endif
