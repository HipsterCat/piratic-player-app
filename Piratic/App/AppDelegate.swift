//
//  AppDelegate.swift
//  Piratic

import Foundation
import PiraticKit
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
    // `-PIRATICBackgroundCopy YES`: a test copy run beside Sasha's app takes no Dock icon,
    // so a sheet it opens by itself (What's New, `-PIRATICOpenVersionPicker`) doesn't bounce
    // one at him (2026-12-14: «иконка скачет… раздражает»). Its windows still draw. Set
    // before launch finishes: from didFinishLaunching the icon still flashed for a moment.
    // Release builds too: those are the ones measured.
    if BackgroundCopy.isOn {
      NSApp.setActivationPolicy(.accessory)
    }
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

  /// Quit while something downloads asks first, as the TV app does (Sasha, 2027-01-01).
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    // Log out, restart, shut down: the event says so, and nothing here may hold them up.
    let isSystemQuit = NSAppleEventManager.shared().currentAppleEvent?
      .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
    guard !isSystemQuit, !BackgroundCopy.isOn, !DownloadsReadOnly.isOn else { return .terminateNow }
    let running = AppContext.shared.downloadsCenter.activities.filter { $0.isActive || $0.phase == .preparing }
    guard !running.isEmpty else { return .terminateNow }
    let episodes = running.filter { $0.meta.metadata.season != nil }.count
    let alert = NSAlert()
    alert.messageText = (episodes == running.count ? "Quit_DownloadingSeries"
                         : episodes == 0 ? "Quit_DownloadingMovies" : "Quit_Downloading").localized
    alert.addButton(withTitle: "Quit_Confirm".localized)
    alert.addButton(withTitle: "Quit_Stay".localized).keyEquivalent = "\u{1b}"
    return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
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
