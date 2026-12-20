//
//  AppDelegate.swift
//  Piratic

import Foundation
import SwiftUI
#if os(iOS) || os(visionOS)
import Intents
#endif
#if os(tvOS)
import PiraticUI
#endif

#if os(iOS) || os(visionOS)
class AppDelegate: NSObject, UIApplicationDelegate {

  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    MenuTypeSelectSuppression.install()
    SidebarEditCheckmarkContrast.install()
#if os(iOS)
    // visionOS keeps the system tint, so its selected sidebar row is already readable.
    SidebarSelectionContrast.install()
#endif
    // Must be registered before launch ends, or the system drops the task.
    NewEpisodesBackgroundRefresh.register()
    MainActor.assumeIsolated {
      DownloadsTips.configure()
      AutoContinueDownloads.install()
    }
    return true
  }

  /// A tapped Lock Screen «Resume …» Siri Suggestion (`PlayMediaDonation`). In-app intent
  /// handling: the intent is listed under `INIntentsSupported` in Info.plist.
  func application(_ application: UIApplication, handlerFor intent: INIntent) -> Any? {
    intent is INPlayMediaIntent ? PlayMediaIntentHandler() : nil
  }

  /// Woken (or relaunched) in the background for a download session's events. The handler
  /// goes to the session it names, and that session is reconnected so the events are
  /// delivered at all: both are created lazily, and a session nobody creates hears
  /// nothing — the HLS one never got its handler, and a finished film went unrecorded.
  func application(_ application: UIApplication,
                   handleEventsForBackgroundURLSession identifier: String,
                   completionHandler: @escaping () -> Void) {
    let context = AppContext.shared
    if identifier == HLSAssetDownloadManager.sessionIdentifier {
      context.hlsDownloadManager.backgroundCompletionHandler = completionHandler
      context.hlsDownloadManager.connect()
    } else {
      context.downloadManager.backgroundCompletionHandler = completionHandler
      _ = context.downloadManager.session
    }
  }
}
#endif

#if os(tvOS)
class AppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    // After the first scene is up: Search's stack is loaded before the tab is
    // opened. No-op if the tab already took it, or a later `TVSearchTabModel`
    // already pre-warmed.
    Task { @MainActor in
      TVSearchChrome.prewarm()
    }
    return true
  }
}
#endif

#if os(macOS)
class AppDelegate: NSObject, NSApplicationDelegate {

  var window: NSWindow?

  func applicationWillFinishLaunching(_ notification: Notification) {
#if DEBUG
    // `-PIRATICBackgroundCopy YES`: a test copy run beside Sasha's app takes no Dock icon,
    // so a sheet it opens by itself (What's New, `-PIRATICOpenVersionPicker`) doesn't bounce
    // one at him (2026-12-14: «иконка скачет… раздражает»). Its windows still draw. Set
    // before launch finishes: from didFinishLaunching the icon still flashed for a moment.
    if UserDefaults.standard.bool(forKey: "PIRATICBackgroundCopy") {
      NSApp.setActivationPolicy(.accessory)
    }
#endif
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    // No window tabs: Sasha didn't want View → Show Tab Bar / Show All Tabs (2026-12-02).
    // Those items, File → New Tab and the Window menu's tab items all come from this
    // switch. Player, Settings, About and Activity still set `tabbingMode = .disallowed`.
    NSWindow.allowsAutomaticWindowTabbing = false
    NewEpisodesBackgroundRefresh.register()
    // The muted trailer's speaker route, before the first title page plays one.
    MutedPreviewAudioRoute.warm()
    // A sheet stops ⌘Q, the Dock's Quit and logout by default
    // (`preventsApplicationTerminationWhenModal`): with kino.pub's activation sheet up
    // Quit came back cancelled and the app stayed (Sasha, 2026-12-06). Nothing in a
    // sheet here needs saving, so every window lets Quit through — set as it comes on
    // screen (occlusion, also in the background) or becomes key.
    for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification] {
      // Every window, read on the main actor: nothing non-Sendable crosses into the
      // closure (NSWindow is Sendable in the 27 SDK, not in Xcode 26.6's).
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        }
      }
    }
    MainActor.assumeIsolated {
      DownloadsTips.configure()
      AutoContinueDownloads.install()
    }
  }

  /// Recently played titles above the Dock menu's window list, as IINA has them.
  @MainActor
  func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
    RecentPlaybacks.shared.dockMenu()
  }
}
#endif

#if os(macOS)
import AppKit
import ObjectiveC

/// No sidebar in the app collapses, as none of System Settings' does: Sasha dragged the
/// Settings window's sidebar to zero and could not get it back (2026-11-08). SwiftUI has
/// no switch for it — `navigationSplitViewColumnWidth` is a hint the divider can be
/// dragged past, `.toolbar(removing: .sidebarToggle)` only hides the button, and View ›
/// Hide Sidebar still works. AppKit asks `NSSplitViewItem.canCollapse` for every drag
/// and toggle, and SwiftUI sets it back on its own items, so the getter answers `false`
/// for sidebar items — the same swizzle `system-settings` (Sasha's reference app) installs
/// at launch. Other items (inspectors, content columns) keep their own answer.
///
/// The widths are `MacFixedSidebar`'s (`TabsNavigationView.swift`).
@MainActor
enum SidebarCollapseLock {
  private static var installed = false

  /// Once, from `App.init`, before the first window's split view exists.
  static func install() {
    guard !installed else { return }
    installed = true
    guard let method = class_getInstanceMethod(NSSplitViewItem.self,
                                               #selector(getter: NSSplitViewItem.canCollapse)) else {
      return
    }
    let original = method_getImplementation(method)
    let block: @convention(block) (NSSplitViewItem) -> Bool = { item in
      if item.behavior == .sidebar { return false }
      typealias Fn = @convention(c) (NSSplitViewItem, Selector) -> Bool
      return unsafeBitCast(original, to: Fn.self)(item, #selector(getter: NSSplitViewItem.canCollapse))
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
  }
}
#endif

#if os(macOS) && DEBUG
/// A background test copy (`-PIRATICBackgroundCopy YES`, launched with `open -g`) never
/// becomes active — it must not take Sasha's focus — so AppKit drew every window of it
/// inactive: grey sidebar, flat toolbar glass, dimmed controls. Screenshots of it showed
/// no Liquid Glass at all (Sasha 2026-12-20: «у тебя оно всегда неактивно на скринах»).
/// SwiftUI's `.environment(\.appearsActive, true)` only flips SwiftUI's own labels; the
/// glass and vibrancy follow the window's key/main appearance and the app's active
/// state, which AppKit reads from the getters below. They answer YES here, so the copy
/// draws as the frontmost window while the app stays inactive and never takes focus.
/// Plozz learned the same in its hero tests (450d5632: «forcing SwiftUI's active
/// appearance does not activate the window's glass»); its tests make a real key panel,
/// which a copy beside Sasha's work can't.
///
/// Only appearance getters: `isKeyWindow`, `NSApp.keyWindow`, `NSApp.isActive`, event
/// routing and activation stay AppKit's own. `-PIRATICAppearActive NO` turns it off; `-PIRATICAppearActiveSelectors
/// "a,b"` swaps the list (for probing a new macOS).
@MainActor
enum BackgroundCopyActiveLook {
  /// Measured against a real frontmost Piratic on macOS 27 (2026-12-20). The window's
  /// own `_hasActiveAppearance` family only lit the traffic lights and toolbar; the
  /// sidebar (icons, text), «Смотреть» and the rest read the app's `_isActiveApp` (the
  /// public `isActive` isn't consulted). The sidebar's accent selection pill is the row
  /// view's emphasis. Key-window getters change nothing here and stay untouched.
  /// Caveat: every table in the copy draws its selection emphasized, as only the
  /// focused one does in a real window.
  private static let defaultSelectors = [
    "NSApplication._isActiveApp",
    "NSTableRowView.isEmphasized",
  ]
  private(set) static var installed: [String] = []

  static func installIfBackgroundCopy() {
    let defaults = UserDefaults.standard
    guard installed.isEmpty, defaults.bool(forKey: "PIRATICBackgroundCopy"),
          defaults.object(forKey: "PIRATICAppearActive") == nil || defaults.bool(forKey: "PIRATICAppearActive")
    else { return }
    let list = defaults.string(forKey: "PIRATICAppearActiveSelectors")?
      .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? defaultSelectors
    // Entry: `selector` (NSWindow), `Class.selector`, either with `=N` for an integer
    // getter (e.g. `NSVisualEffectView.state=1`); plain entries answer YES.
    for entry in list {
      var spec = entry, value: Int?
      if let eq = spec.firstIndex(of: "=") {
        value = Int(spec[spec.index(after: eq)...]); spec = String(spec[..<eq])
      }
      var owner: AnyClass = NSWindow.self, name = spec
      if let dot = spec.firstIndex(of: "."), let cls = NSClassFromString(String(spec[..<dot])) {
        owner = cls; name = String(spec[spec.index(after: dot)...])
      } else if spec.hasPrefix("app.") {
        owner = NSApplication.self; name = String(spec.dropFirst(4))
      }
      guard let method = class_getInstanceMethod(owner, NSSelectorFromString(name)),
            let encoding = method_getTypeEncoding(method).map({ String(cString: $0) }) else {
        NSLog("PIRATICAppearActive: no getter %@ on %@", name, NSStringFromClass(owner))
        continue
      }
      if let value, encoding.hasPrefix("q") || encoding.hasPrefix("Q") {
        let fixed: @convention(block) (AnyObject) -> Int = { _ in value }
        method_setImplementation(method, imp_implementationWithBlock(fixed))
      } else if value == nil, encoding.hasPrefix("c") || encoding.hasPrefix("B") {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        method_setImplementation(method, imp_implementationWithBlock(yes))
      } else {
        NSLog("PIRATICAppearActive: %@ has type %@", entry, encoding)
        continue
      }
      installed.append(entry)
    }
    NSLog("PIRATICAppearActive: %@", installed.joined(separator: ", "))
  }
}
#endif
