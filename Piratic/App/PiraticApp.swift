//
//  PiraticApp.swift
//  Piratic

import SwiftUI
import KinoPubBackend
import KinoPubCards
import PiraticKit
import PiraticUI
import PiraticMetadata
import PiraticLogging
import OSLog
import QuartzCore
#if os(iOS)
import WidgetKit
#if os(iOS)
import VisionKit
#endif
#endif

#if os(macOS)
/// Drops window autosave keys named after a SwiftUI type (`NSWindow Frame
/// SwiftUI.WindowGroup<…>`, `NSSplitView Subview Frames SwiftUI.WindowGroup<…>`). They
/// came from the library `WindowGroup` before it had an id: the type name embeds a code
/// address, so every build left a new pair behind (1,871 keys, 4.5 MB of key names on
/// Sasha's Mac, past the 4 MB CFPreferences limit). Keys under a scene id are kept.
/// Runs each launch: after the first it walks a domain of a few dozen keys.
enum WindowAutosaveHygiene {
  static let typeNamedPrefixes = ["NSWindow Frame SwiftUI.", "NSSplitView Subview Frames SwiftUI."]

  static func removeTypeNamedKeys(defaults: UserDefaults = .standard,
                                  domain: String? = Bundle.main.bundleIdentifier) {
    guard let domain, let stored = defaults.persistentDomain(forName: domain) else { return }
    let stale = stored.keys.filter { key in typeNamedPrefixes.contains { key.hasPrefix($0) } }
    guard !stale.isEmpty else { return }
    stale.forEach(defaults.removeObject(forKey:))
    Logger.app.info("Removed \(stale.count) type-named window autosave keys")
  }
}
#endif

enum WindowSize {
  static let macos = CGSize(width: 960, height: 580)

  /// Opening size on launch, scaled up from `macos` (the enforced minimum) toward
  /// roughly a 1280x880 window instead of letting the system pick its own default.
  static let macosDefault = CGSize(width: macos.width * 4 / 3, height: macos.height * 4 / 3)
}

#if os(macOS)
/// The value a standalone title window carries. The known listing paints immediately;
/// only the item id participates in identity, so choosing the same title again activates
/// its existing window instead of opening another one.
struct TitleWindowRequest: Codable, Hashable {
  let itemID: Int
  let knownItem: MediaItem?

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.itemID == rhs.itemID }
  func hash(into hasher: inout Hasher) { hasher.combine(itemID) }

  var route: Route { knownItem.map { .details($0) } ?? .detailsById(itemID) }
}

@MainActor
enum TitleWindow {
  static let id = "title"
  static var opener: OpenWindowAction?

  static func open(_ request: TitleWindowRequest) {
    guard let opener else {
      Logger.app.error("Title window: no window opener yet")
      return
    }
    opener(id: id, value: request)
  }
}
#endif

@main
struct PiraticApp: App {

  static let libraryWindowID = "library"
  
  /// Shared on iOS / tvOS (one scene). On macOS each library window owns its own
  /// `NavigationState` via `MacLibraryNavigationHost` so Finder-style tabs stay
  /// independent; this instance is only a fallback for the player window when no
  /// library origin was recorded.
  @State var navigationState = NavigationState()
  @State private var errorHandler = ErrorHandler()
  @State private var appLanguage = AppLanguage.shared
  @StateObject var networkMonitor = NetworkMonitor()
  @StateObject var authState = Self.makeAuthState()
  
  
#if os(iOS) || os(visionOS) || os(tvOS)
  @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
#endif

#if os(macOS)
  @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
#endif

  /// Not written in place above: an async closure inside a property's initial value does not
  /// compile there ("both main actor-isolated and @concurrent").
  @MainActor
  private static func makeAuthState() -> AuthState {
    AuthState(authService: AppContext.shared.authService,
              accessTokenService: AppContext.shared.accessTokenService,
              handlesAppWideAuthEvents: true,
              hosts: AppContext.apiHosts,
              askKinopub: { _ = try? await AppContext.shared.userService.fetchUserData() })
  }

  init() {
    // Before anything reads a flag: the launch-time ones are pinned here for the session.
    MainActor.assumeIsolated {
      FeatureFlag.applyAtLaunch()
#if DEBUG
      FaultWitness.start()
#endif
#if os(iOS) || os(visionOS)
      // Title pages of the cards on screen, warmed when the scroll stops.
      TitlePagePrefetch.install()
#elseif os(tvOS)
      TVTitleDetailsPrefetch.install()
#endif
      // Hangs, crashes and launch times as the system measured them (MetricKit), kept on
      // the device for Settings › Advanced › Diagnostics. Launch counts to Home's content.
      DiagnosticReports.start()
      DiagnosticReports.beginLaunchToContent()
      // «Наш» Lampac for this build, from the worker (friends watch without typing it in).
      Task(priority: .utility) { await LampacAccount.shared.refreshBuiltIn() }
      Task(priority: .utility) { await NamedAccounts.forgetNamesWithoutKeys() }
      Artwork.startRememberingDisplayScale()
      // Cards draw a spinner where Play sits while their press loads a stream.
      MediaCardLaunchSpinner.install()
      // Align AppleLanguages with selectedLanguage before any string lookup.
      _ = AppLanguage.shared
      // Before the first screen reads a setting another device changed meanwhile. Not in a
      // test run: on the Mac the test host has the viewer's own preferences and iCloud, and a
      // setting a test tries («covers in English») would go to all their devices.
      if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
        SettingsCloudSync.shared.start()
        // Which network this is: a DNS that lied here before is left at once.
        EncryptedDNS.shared.start()
      }
      // Plays of earlier accounts, before the first lists ask for them.
      ImportedLibrary.load()
      // They read iCloud when made: before the first press on Play asks what they remember.
      Task.detached(priority: .userInitiated) {
        _ = VersionSourceStore.shared
        _ = TrackPreferenceStore.shared
      }
      // This device's languages, for the others' unchanged audio lists.
      DeviceLanguages.shared.publish(PlaybackLanguageList.systemLanguages)
      // Sign-ins from the viewer's other devices: iCloud Keychain does not reach an Apple TV.
      AccountRelay.shared.start()
      // Card menus read follows off the main actor (`LocalFollowStore.isFollowed`), which
      // knows nothing until the store loads: tvOS offered «Подписаться» on a followed
      // series after a relaunch, and the press unfollowed it.
      _ = LocalFollowStore.shared
      _ = TopicFollowStore.shared
      // Trailer previews report where their picture starts past a logo; kept and shared.
      TrailerIntroMemory.start { AppContext.shared.metadataService.tvoeTrailers }
    }
    // First thing: the proxy only records requests made after it is installed, and the
    // launch traffic is the whole reason it exists.
    NetworkDiagnostics.start()
    // Restore streaming if it was left on — but never turn it on by default: enabling it
    // is what triggers the local-network permission prompt.
    if UserDefaults.standard.bool(forKey: DiagnosticsSettings.remoteLoggingKey) {
      MainActor.assumeIsolated { NetworkDiagnostics.setRemoteLoggingEnabled(true) }
    }
    HLSAudioLabeler.removeLegacyTemporaryFiles()
#if os(macOS)
    MainActor.assumeIsolated { SidebarCollapseLock.install() }
    WindowAutosaveHygiene.removeTypeNamedKeys()
#endif
#if os(tvOS)
    // Rejected moves only — not the per-move hierarchy sweep.
    MainActor.assumeIsolated { FocusLog.startRejectionTrace() }
#endif
#if os(tvOS) && DEBUG
    // One observer under both SwiftUI and UIKit — see `FocusLog.startGlobalTrace`.
    MainActor.assumeIsolated { FocusLog.startGlobalTrace() }
#endif
    // Built here, on the main thread: SwiftUI's render thread reads it later.
    _ = AppContext.environmentDefault
  }

  var body: some Scene {
    // A stable id, not the default: without one AppKit names the window's frame and
    // split-view autosave keys after the scene's full SwiftUI type, which carries a code
    // address that changes with every build. Each build added two ~2 KB keys until the
    // preferences file passed 4 MB (`WindowAutosaveHygiene`, Sasha 2026-11-29).
    WindowGroup(id: Self.libraryWindowID) {
#if os(macOS)
      // One NavigationState per library window / tab so Finder-style tabs stay independent.
      MacLibraryNavigationHost { navigation in
        libraryRoot(navigation: navigation)
      }
#else
      libraryRoot(navigation: navigationState)
#endif
    }
#if os(macOS)
    .windowResizability(.contentSize)
    .defaultSize(width: WindowSize.macosDefault.width, height: WindowSize.macosDefault.height)
    // Always present the library on launch. Settings (and any other restorable
    // secondary `Window`) can reopen alone; with the default `.automatic` launch
    // behavior the primary `WindowGroup` then stays closed because "another scene
    // already presented" — closing Settings leaves a running app with no UI until
    // the Dock icon is clicked. `.presented` keeps Settings restoration and still
    // opens the main window beside it (Apple's `defaultLaunchBehavior`).
    .defaultLaunchBehavior(.presented)
    // Unified toolbar with the page's title in it, as the TV app's: large beside Back,
    // inline once the page scrolls (`toolbarTitleDisplayMode(.inlineLarge)` per page).
    .windowToolbarStyle(.unified(showsTitle: true))
    // Glyphs only, always, as Music / TV / Mail; the names stay in tooltips and VoiceOver.
    // `fixed:` also drops the toolbar's right-click «Icon and Text / Icon Only» menu: with
    // the old user-changeable binding (default `.titleAndIcon`, KP-105) a fresh install
    // came up with names under every glyph (Sasha, 2026-12-14). The fixed style also writes
    // nothing back, so no `UserDefaults` round trip as the title page restyles the toolbar.
    .windowToolbarLabelStyle(fixed: .iconOnly)
    // New Window / new tab are system-owned again (each window has its own
    // NavigationState). Open Recent stays under File, as IINA lists its files.
    .commands {
      AboutCommands()
      SettingsCommands()
#if DEBUG
      UILabCommands()
#endif
      CommandGroup(after: .newItem) { OpenRecentMenu() }
      // Keep for when `.sidebarAdaptable` returns — hide View → Hide Sidebar.
      // Harmless with classic `.tabBarOnly` (no sidebar chrome).
      CommandGroup(replacing: .sidebar) { }
      // Into the system View menu — `CommandMenu("View")` would add a second View.
      ListArrangementCommands()
      // The player window's slide-out list (`PlayerSidebar`).
      PlayerSidebarCommands()
      // The live player's controls, three ways to compare (Sasha, 2026-12-02).
      LiveControlsStyleCommands()
      // Back / Forward for the front window, Finder's Go menu.
      MacNavigationCommands()
    }
#endif

#if os(macOS)
    // Explicit «Open in New Window» on a title, as in Notes and Music. It is a detail
    // window, not another library shell: no sidebar, and external links stay with the
    // library window instead of opening one of these scenes.
    WindowGroup(id: TitleWindow.id, for: TitleWindowRequest.self) { $request in
      if let request {
        MacLibraryNavigationHost { navigation in
          titleRoot(request: request, navigation: navigation)
        }
      }
    }
    .handlesExternalEvents(matching: [])
    // A value-driven WindowGroup otherwise presents an empty scene at launch. This scene
    // exists only when a card explicitly asks for its title in a separate window.
    .defaultLaunchBehavior(.suppressed)
    // Explicit means explicit: do not resurrect title windows on the next launch.
    .restorationBehavior(.disabled)
    .commandsRemoved()
    .windowResizability(.contentSize)
    .defaultSize(width: WindowSize.macosDefault.width, height: WindowSize.macosDefault.height)
    .windowToolbarStyle(.unified(showsTitle: true))
    .windowToolbarLabelStyle(fixed: .iconOnly)

    // The player is its own window rather than a page inside the library window, the way
    // the stock TV app lifts a film out of the page it was on. That window's title bar is
    // where the film's name and the close button come from — a pushed player screen had
    // neither, and no way out once playback began.
    // Player › Customize Controls…: sliders over a playing channel.
    Window("Live Controls Tuning".localized, id: MacLiveTuningView.windowID) {
      MacLiveTuningView()
    }
    .windowResizability(.contentSize)
    .windowLevel(.floating)
    .defaultPosition(.topTrailing)
    .restorationBehavior(.disabled)

    Window("Player", id: PlaybackWindowState.windowID) {
      PlayerWindowContent(fallbackNavigation: navigationState)
        .listedInWindowMenu(disallowTabbing: true)
        .environmentObject(authState)
        .environment(errorHandler)
        .environmentObject(networkMonitor)
        // Full screen hides the title bar with the menu bar, revealed from the top edge,
        // as the TV app and QuickTime do. The playlist button (`PlayerSidebar`) made the
        // title bar a toolbar, and a toolbar stays on screen in full screen by default: a
        // grey strip with the episode name over the film (Sasha, 2026-12-07). ⌃⌘S still
        // opens the list. (A View modifier, not a Scene one.)
        .windowToolbarFullScreenVisibility(.onHover)
//        // .preferredColorScheme(.dark)
    }
    // Off the Window menu: the only way in is pressing Play. A menu item opens the scene
    // with nothing to play, which is just an empty black window.
    .commandsRemoved()
    // And don't let the system reopen it at launch for the same reason — a restored
    // player window has no film in it.
    .restorationBehavior(.disabled)
    // Free resizing: a film is worth as much of the display as the viewer wants to give it.
    .windowResizability(.automatic)
    // Open at the shape of the video, not at whatever the last window happened to be —
    // a 16:9 film in a wide short window is all black bars. Everything kino.pub serves is
    // 16:9; a different aspect just letterboxes inside a correctly-sized window instead of
    // opening wrong.
    .defaultWindowPlacement { _, context in
      // On the display of the window Play was pressed in: the system's default display
      // is the built-in one even when that window sits on another (a Sidecar iPad,
      // 2026-12-10), and the placement context offers no other display on the Mac.
      let source = MainActor.assumeIsolated { PlayerWindowScreen.sourceVisibleRect(default: context.defaultDisplay) }
      let visible = source ?? context.defaultDisplay.visibleRect
      let width = min(visible.width * 0.8, visible.height * 0.8 * (16.0 / 9.0))
      let size = CGSize(width: width, height: width * 9.0 / 16.0)
      guard source != nil else { return WindowPlacement(.center, size: size) }
      return WindowPlacement(CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2),
                             size: size)
    }

    // Custom Settings window (not SwiftUI `Settings` scene) so we own the chrome —
    // System Settings–style sidebar + toolbar. Opened via App menu / ⌘, / profile button.
    Window("Settings", id: SettingsWindow.id) {
      SettingsView()
        .listedInWindowMenu(disallowTabbing: true)
        .piraticAppearancePreference()
        .piraticScoreStyle()
        .environmentObject(authState)
        .environment(errorHandler)
//        // .preferredColorScheme(.dark)
    }
    .windowResizability(.contentSize)
    .defaultSize(width: 720, height: 520)
    .commandsRemoved()

    // Window › Activity ⌥⌘L, as the TV app on the Mac has it: what is downloading, with
    // pause and Simultaneous Downloads. The scene lists itself in the Window menu.
    Window("Activity", id: ActivityWindow.id) {
      DownloadsActivityView(center: AppContext.shared.downloadsCenter)
        .listedInWindowMenu(disallowTabbing: true)
        .piraticAppearancePreference()
    }
    .keyboardShortcut("l", modifiers: [.command, .option])
    .defaultSize(width: 420, height: 420)
    .restorationBehavior(.disabled)

    // About Piratic is AppKit's standard panel (`MacAboutPanel`); these two are what
    // other Mac apps keep beside it, opened from the Help menu.
    Window("Licenses", id: AboutWindow.licensesID) {
      MacLicensesWindowContent()
        .listedInWindowMenu(disallowTabbing: true)
        .piraticAppearancePreference()
    }
    .defaultSize(width: 520, height: 560)
    .restorationBehavior(.disabled)
    .commandsRemoved()

    Window("What's new", id: AboutWindow.whatsNewID) {
      MacWhatsNewWindowContent()
        .listedInWindowMenu(disallowTabbing: true)
        .piraticAppearancePreference()
    }
    .defaultSize(width: 520, height: 620)
    .restorationBehavior(.disabled)
    .commandsRemoved()

#if DEBUG
    // UI labs — A/B chrome (adaptable TabView vs locked NavigationSplitView).
    // Open from Window menu, Advanced Settings, or the in-lab toolbar.
    WindowGroup("UI Lab", id: UILabWindow.id, for: UILabChrome.self) { $chrome in
      UILabRoot(initialChrome: chrome ?? .adaptableSidebar)
        .frame(minWidth: 1100, minHeight: 700)
//        // .preferredColorScheme(.dark)
    }
    .defaultSize(width: 1200, height: 800)
    .windowResizability(.contentSize)
    .restorationBehavior(.disabled)
#endif
#endif
  }

  /// Environment and appearance shared by the library and standalone title windows.
  @ViewBuilder
  private func configuredRoot<Content: View>(_ content: Content,
                                             navigation: NavigationState) -> some View {
    content
      // «Продолжить с … / Смотреть сначала» for a watched video pressed in this window.
      .resumeQuestionDialog()
      .capturesPageColorScheme()
#if !os(tvOS) && !os(visionOS)
      // Monochrome accent for now (Sasha, 2026-10-30): black in light, white in dark —
      // the selected tab, list glyphs, links — instead of the system blue.
      // Not on visionOS: its window glass is always dark, so `.primary` is white and
      // fills bordered/prominent buttons and toolbar items white-on-white; the system
      // tint there is already neutral.
      .tint(.primary)
#endif
      // Hover pictures on cards come from the worker the title page uses.
      .environment(\.titleImageRoute, AppContext.shared.metadataService.images)
      .environment(\.catalogRowMarkReader, .app)
      .environment(navigation)
      .environmentObject(authState)
      .environment(errorHandler)
      .environmentObject(networkMonitor)
      .piraticLaunchColorScheme()
      .piraticAppearancePreference()
      .piraticScoreStyle()
      .piraticAppLanguage(appLanguage)
  }

  /// Shared chrome around `RootView` for every library window. `navigation` is
  /// per-window on macOS and the single app-owned instance elsewhere.
  @ViewBuilder
  private func libraryRoot(navigation: NavigationState) -> some View {
    configuredRoot(RootView(), navigation: navigation)
#if os(macOS)
      // Prefer an already-open library window for URLs and user activities. Without this
      // SwiftUI's macOS default is a fresh WindowGroup scene for every external link.
      .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
#endif
      .onAppear { ShellRemount.shared.navigation = navigation }
#if os(iOS)
      // AVFoundation's system Live Activity represents the whole download queue.
      .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in
        NotificationRoute.shared.pending = .downloads
      }
#endif
      // `-PIRATICOpenTMDB "movie/1479429:2026:Sandiwara"`: a title kino.pub does not have,
      // as a filmography TMDB-only card opens it (`ExternalTitle`). Signed out too: the
      // page needs no kino.pub account. Runs again on sign-in, as the shell may remount.
      .task(id: authState.userState) {
        // A launch argument comes decomposed («и» + breve for «й»), and the worker finds no
        // episodes by such a name.
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICOpenTMDB")?
          .precomposedStringWithCanonicalMapping else { return }
        let parts = raw.split(separator: ":", maxSplits: 2).map(String.init)
        let key = parts[0].split(separator: "/")
        guard key.count == 2, let tmdbID = Int(key[1]) else { return }
        let title = ExternalTitle(tmdbID: tmdbID, isSeries: key[0] == "tv")
        // Year 0: opened as a credit with no day is (`ExternalTitle.undatedHints`).
        if parts.count > 1, Int(parts[1]) == 0 { ExternalTitle.noteRelease(itemID: title.itemID, day: nil) }
        navigation.selectBrowseTab(.home)
        let route = Route.details(title.item(title: parts.count > 2 ? parts[2] : "",
                                             originalTitle: nil,
                                             year: parts.count > 1 ? Int(parts[1]) : nil,
                                             posterURL: nil))
        navigation.mainRoutes = [route]
        // `-PIRATICReopenAfter <seconds>`: back to Home after that long and in again two
        // seconds later, to see what a reopened page draws first (`TitlePageMemory`).
        let reopenAfter = UserDefaults.standard.double(forKey: "PIRATICReopenAfter")
        guard reopenAfter > 0 else { return }
        try? await Task.sleep(for: .seconds(reopenAfter))
        // As Back does: the page's model is let go too, else the same one is shown again.
        navigation.popToRoot(for: .home)
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        navigation.mainRoutes = [route]
      }
      // `-PIRATICOpenPerson "1454400|Ella Stiller|<photo URL>"`: a person page as a cast
      // rail opens it (TMDB id, name, the rail's face). Signed out too: TMDB and the worker
      // draw it without kino.pub.
      .task(id: authState.userState) {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICOpenPerson") else { return }
        let parts = raw.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count >= 2, let tmdbID = Int(parts[0]) else { return }
        navigation.selectBrowseTab(.home)
        navigation.mainRoutes = [.person(MediaPerson(
          name: parts[1], role: .actor,
          photoURL: parts.count > 2 ? URL(string: parts[2]) : nil,
          tmdbPersonId: tmdbID))]
      }
      // Logos and pictures chosen for studios, networks and collections.
      .task { PageArtStore.shared.start() }
      // `-PIRATICOpenHub "company|11461|Bad Robot"`: a studio's, a network's, a genre's, a
      // theme's or a country's page (`CatalogHub`), as a tag of a title page opens it. A network
      // that is a studio too: `"network|49|HBO|3268"`.
      .task(id: authState.userState) {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICOpenHub") else { return }
        let parts = raw.split(separator: "|").map(String.init)
        guard parts.count >= 3, let kind = CatalogHub.Kind(rawValue: parts[0]) else { return }
        navigation.selectBrowseTab(.home)
        navigation.mainRoutes = [.hub(CatalogHub(kind: kind, key: parts[1], name: parts[2],
                                                 studioKey: kind == .network && parts.count > 3 ? parts[3] : nil,
                                                 emoji: kind != .network && parts.count > 3 ? parts[3] : nil))]
      }
      // `-PIRATICOpenList "v1/lists/collection/10|Звёздные войны"`: a collection's page; a bare
      // number is Кинопаб's own one, which needs the account or a fixture.
      .task(id: authState.userState) {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICOpenList") else { return }
        let parts = raw.split(separator: "|").map(String.init)
        guard parts.count == 2 else { return }
        navigation.selectBrowseTab(.home)
        navigation.mainRoutes = [Int(parts[0]).map { .collection(Collection(id: $0, title: parts[1])) }
                                 ?? .tmdbList(path: parts[0], title: parts[1], coming: false)]
      }
      // `-PIRATICPerfWalk auto|<id>,<id>…|movie/<tmdb>,tv/<tmdb>…` (the last signed out too,
      // for a simulator): opens title pages one after another and logs
      // how long the main thread stalled on each (`perf walk` lines, category app). Release
      // builds too: that is where the number means something. Each title twice, the first
      // open of the run is the one that pays for first-use costs.
      .task(id: authState.userState) {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICPerfWalk"),
              authState.userState == .authorized || raw.contains("/") else { return }
        await PerfWalk.run(raw, navigation: navigation)
      }
#if os(iOS)
      // `AVPlayerViewController.init` asks VisionKit what it can recognise in a paused frame,
      // on the main thread, and the first answer in a run takes its time: 300 of the 520 ms
      // the first Play of a run hung an iPhone for (iphone_run.trace, 2027-01-01). Asked for
      // here in the background, once the first page is up, it is on hand by then.
      .task {
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled else { return }
        await Task.detached(priority: .utility) { _ = ImageAnalyzer.isSupported }.value
      }
#endif
      // `-PIRATICPerfCloud 6`: that many times, iCloud says that another device changed
      // something, and the main thread's stall is logged (`perf cloud` lines).
      .task {
        let rounds = UserDefaults.standard.integer(forKey: "PIRATICPerfCloud")
        if rounds > 0 { await PerfCloud.run(rounds: rounds) }
      }
#if os(macOS)
      // `-PIRATICPerfScroll home|collections[:<group>]`: scrolls a page and sweeps the
      // pointer over its cards, logging dropped frames (`perf scroll` lines). Signed out too.
      .task {
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICPerfScroll") else { return }
        await PerfScroll.run(raw, navigation: navigation)
      }
      // `-PIRATICPerfPress home`: presses a poster as a pointer does and logs the frames
      // missed while it is held, after it is let go and while its page opens (`perf press`).
      .task {
        guard UserDefaults.standard.string(forKey: "PIRATICPerfPress") != nil else { return }
        await PerfPress.run(navigation: navigation)
      }
#endif
      // A Spotlight result or a Siri request (`OpenTitleIntent`, `ResumeTitleIntent`).
      .onChange(of: SystemRoute.shared.pending, initial: true) { _, link in
        guard let link else { return }
        SystemRoute.shared.pending = nil
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(link, navigation: navigation)
        }
      }
      // A title page handed over from another device, or a Siri suggestion to open it.
      .onContinueUserActivity(TitleUserActivity.type) { activity in
        guard let id = TitleUserActivity.itemID(of: activity) else {
          // The other device's page closed before the system fetched what it holds.
          Logger.app.error("Handoff: a title page came without its title")
          return
        }
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(.title(id), navigation: navigation)
        }
      }
#if os(iOS) || os(visionOS)
      // A Lock Screen «Resume …» Siri Suggestion (`PlayMediaDonation`).
      .onContinueUserActivity(PlayMediaDonation.activityType) { activity in
        guard let id = PlayMediaDonation.itemID(of: activity) else { return }
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(.play(id), navigation: navigation)
        }
      }
#endif
      // Piratic OAuth redirects (`piratic://myanimelist`, `piratic://shikimori`) and
      // title links (`piratic://title/…`, `piratic://play/…`: Top Shelf, Shortcuts), and
      // shared piratic.app links (`https://piratic.app/title/…`, `/movie/…`, `/tv/…`).
      // Account token exchange is not wired yet.
      .onOpenURL { url in
        if let redirect = PiraticOAuthRedirect(url: url) {
          Logger.app.info("OAuth redirect reserved: \(String(describing: redirect))")
          return
        }
        // A shared piratic.app link (Universal Links) or `piratic://tmdb/…`: the title's page.
        if let web = PiraticWebLink(url: url) {
          let ticket = PlayerExit.ticket()
          Task {
            guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
            switch web {
            case .title(let id):
              TopShelfRouter.open(.title(id), navigation: navigation)
            case .tmdb(let title):
              navigation.selectBrowseTab(.home)
              navigation.mainRoutes = [.details(title.item(title: "", originalTitle: nil,
                                                           year: nil, posterURL: nil))]
            }
          }
          return
        }
        guard let link = TopShelfLink(url: url) else { return }
        let ticket = PlayerExit.ticket()
        Task {
          guard await PlayerExit.leave(navigation, ticket: ticket) else { return }
          TopShelfRouter.open(link, navigation: navigation)
        }
      }
#if DEBUG
      // `-PIRATICImagePickerFixture YES`: Change Images over a stand-in poster list.
      .modifier(TitleImagePickerFixtureHost())
#if os(macOS)
      // `-PIRATICSettingsCategory <pane>`: the Settings window opens on that pane.
      .modifier(SettingsCategoryLaunchHost())
#endif
      // `-PIRATICPushCycle history|unfinished|downloads|plex|…` (with `-PIRATICInitialTab library`):
      // pushes that page onto Library (Home with no tab named) and pops it, three times, so a screen recording
      // shows the push and pop transitions without a finger on the simulator.
      .task {
        let pages: [String: Route] = ["history": .history, "unfinished": .unfinished,
                                      "downloads": .downloads, "plex": .savedTitles(.plex),
                                      "jellyfin": .savedTitles(.jellyfin), "watchlist": .watchlist,
                                      "continue": .continueWatching, "bookmarks": .localBookmarks,
                                      "collections": .collections,
                                      "service": .homePlace(.streaming(StreamingService.all[5])),
                                      "section": .homePlace(.section(.onAir)),
                                      "shelf": .filteredShelf(LibraryFilter(), title: "Shelf")]
        guard let raw = UserDefaults.standard.string(forKey: "PIRATICPushCycle"),
              let route = pages[raw] else { return }
        for _ in 0..<3 {
          try? await Task.sleep(for: .seconds(2.5))
          let isHome = navigation.selectedTab == .home
          if isHome { navigation.mainRoutes = [route] } else { navigation.libraryRoutes = [route] }
          try? await Task.sleep(for: .seconds(2.5))
          if isHome { navigation.mainRoutes = [] } else { navigation.libraryRoutes = [] }
        }
      }
#if !os(tvOS)
      // `-PIRATICYouTubeEmbed <video id>`: YouTube's embedded player opens by itself
      // (`YouTubeEmbedPlayer`), for checking it without a title page or an account.
      // Always silent: the check runs on a Mac someone is working at.
      .task {
        guard let key = UserDefaults.standard.string(forKey: "PIRATICYouTubeEmbed") else { return }
        try? await Task.sleep(for: .seconds(2))
        YouTubeEmbedPlayer.open(TrailerRef(site: "YouTube", key: key, type: "Trailer", official: true,
                                           language: nil, name: "Trailer"), titleName: "", muted: true)
      }
#endif
      // `-PIRATICOpenItem <id>`: open on a title's page, for screenshots of a live
      // detail page without walking there.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let id = Int(UserDefaults.standard.string(forKey: "PIRATICOpenItem") ?? "")
        else { return }
        navigation.selectBrowseTab(.home)
        navigation.mainRoutes = [.detailsById(id)]
      }
      // `-PIRATICPlayEpisode <item>:<season>:<episode>`: straight into the player on one
      // episode, the way a Continue Watching card resolves it — for checking what the
      // player decides (the `tracks ·` log lines) without walking there.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let raw = UserDefaults.standard.string(forKey: "PIRATICPlayEpisode") else { return }
        let parts = raw.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 3 else { return }
        do {
          var item = try await AppContext.shared.contentService.fetchDetails(for: "\(parts[0])").item
          item.stampSeasons()
          AppContext.shared.localProgressStore.cacheItem(item)
          guard let season = item.seasons?.first(where: { $0.number == parts[1] }),
                let episode = season.episodes.first(where: { $0.number == parts[2] }) else { return }
          let stamped = episode.stamped(season: season.number, mediaId: item.id,
                                        seriesTitle: episode.seriesTitle)
          navigation.push(.player(stamped, token: UUID()))
        } catch {
          Logger.app.error("PIRATICPlayEpisode: \(error)")
        }
      }
      // `-PIRATICPlayCard <item>`: what Play on the title's card opens, by the card's own
      // answer (`MediaCardMenuCoordinator.resolve`): the source it was last watched from
      // included. `-PIRATICLastSource soap4me` stands in for that source.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let id = Int(UserDefaults.standard.string(forKey: "PIRATICPlayCard") ?? "") else { return }
        do {
          let service = AppContext.shared.contentService
          let item = try await service.fetchDetails(for: "\(id)").item
          let playable = try await MediaCardMenuCoordinator.resolve(MediaCard(item), using: service).playable
          navigation.push(.titlePlayer(playable, token: UUID()))
        } catch let unavailable as SourceUnavailable {
          let card = try? await MediaCard(AppContext.shared.contentService.fetchDetails(for: "\(id)").item)
          if let card { navigation.push(.player(DeferredCardPlayback(card: card, failure: unavailable), token: UUID())) }
        } catch {
          Logger.app.error("PIRATICPlayCard: \(error)")
        }
      }
      // `-PIRATICSubtitleTiming <item>`: kino.pub's subtitles against soap4.me's, in the log.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let id = Int(UserDefaults.standard.string(forKey: "PIRATICSubtitleTiming") ?? "") else { return }
        await SubtitlePool.shared.logTiming(itemID: id, using: AppContext.shared.contentService)
      }
      // `-PIRATICPlayChannel <id>`: straight into the live player on one TV channel — for
      // screenshots of the live controls without walking the TV page.
      .task(id: authState.userState) {
        guard authState.userState == .authorized,
              let id = Int(UserDefaults.standard.string(forKey: "PIRATICPlayChannel") ?? "") else { return }
        do {
          let channels = try await AppContext.shared.contentService.fetchTVChannels()
          guard let channel = channels.first(where: { $0.id == id }) else { return }
          navigation.push(.livePlayer(channel, token: UUID()))
        } catch {
          Logger.app.error("PIRATICPlayChannel: \(error)")
        }
      }
#endif
      .onChange(of: authState.usesKinopub, initial: true) { _, uses in KinoPubTwinPage.setAsksAhead(uses) }
      // Register a readable device identity + advertise HEVC/4K/HDR once per device
      // record, so the kino.pub Devices list isn't "unknown / unknown" and streams match
      // what AVPlayer can open. Launches and extra windows send nothing (see
      // DeviceProfileRegistry).
      .task(id: authState.userState) {
        guard authState.userState == .authorized else { return }
        await AppContext.shared.deviceService.syncDeviceProfile()
        // The nearest kino.pub server for the IP's country (Settings › Network «Автоматически»).
        ServerLocationAuto.applyOnLaunch()
      }
#if os(macOS)
      .sizeIndependentOfContent(minimum: WindowSize.macos)
      .listedInWindowMenu()
#endif
  }

#if os(macOS)
  private func titleRoot(request: TitleWindowRequest, navigation: NavigationState) -> some View {
    configuredRoot(RootView(titleRequest: request), navigation: navigation)
      .navigationTitle(request.knownItem?.title ?? "")
      .handlesExternalEvents(preferring: [], allowing: [])
      .sizeIndependentOfContent(minimum: WindowSize.macos)
      .listedInWindowMenu(fallbackTitle: request.knownItem?.title)
  }
#endif
}

#if os(macOS)
/// Owns one `NavigationState` per library `WindowGroup` instance (window or tab).
private struct MacLibraryNavigationHost<Content: View>: View {
  @State private var navigationState = NavigationState()
  @ViewBuilder var content: (NavigationState) -> Content

  var body: some View {
    content(navigationState)
  }
}

enum SettingsWindow {
  static let id = "settings"
}

enum AboutWindow {
  static let licensesID = "licenses"
  static let whatsNewID = "whats-new"
}

private struct AboutCommands: Commands {
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(replacing: .appInfo) {
      Button("About Piratic") { MacAboutPanel.show() }
    }
    CommandGroup(after: .help) {
      Divider()
      Button("What's new") { openWindow(id: AboutWindow.whatsNewID) }
      Button("Licenses") { openWindow(id: AboutWindow.licensesID) }
    }
  }
}

/// The View menu's list-arrangement items. Only Recently Watched has anything to
/// arrange, so they appear there and nowhere else: on Home and other multi-section
/// pages they did nothing, and Sasha wanted them gone rather than greyed (2026-12-02).
/// All are plain check items, no submenus (Sasha, 2026-12-02).
private struct ListArrangementCommands: Commands {
  @FocusedValue(\.listArrangement) private var historyKind: Binding<CatalogKind?>?

  var body: some Commands {
    // No Divider of our own: the system already closes the (empty) toolbar group with one.
    CommandGroup(after: .toolbar) {
      if let historyKind {
        HistoryArrangementItems(kind: historyKind)
      }
    }
  }
}

/// View › Live Channel Controls: how the Mac's own live controls show what is on — UHF's
/// description over the bar, the Mac player's popovers, or the iPad player's tabs. A choice
/// to switch while a channel plays and compare (Sasha, 2026-12-02).
private struct LiveControlsStyleCommands: Commands {
  @AppStorage(MacLiveControlsStyle.storageKey) private var style = MacLiveControlsStyle.standard
  @AppStorage(MacLiveControlsStyle.splitBarKey) private var splitBar = false
  @AppStorage(MacLiveControlsStyle.timeBackingKey) private var timeBacking = false
  @AppStorage(MacLiveControlsStyle.channelLogoKey) private var channelLogo = false
  @AppStorage(MacLiveInfoStyle.storageKey) private var infoStyle = MacLiveInfoStyle.standard
  @Environment(\.openWindow) private var openWindow

  /// Player: how a channel's controls look, and the window that tunes their numbers
  /// over a playing channel (Sasha, 2026-12-02).
  var body: some Commands {
    CommandMenu("Player".localized) {
      Picker("Live Channel Controls".localized, selection: $style) {
        ForEach(MacLiveControlsStyle.allCases) { Text($0.title).tag($0) }
      }
      Picker("Info_Style_Menu".localized, selection: $infoStyle) {
        ForEach(MacLiveInfoStyle.allCases) { Text($0.title).tag($0) }
      }
      Toggle("Split Bar by Programme".localized, isOn: $splitBar)
      Toggle("Backing Under Time".localized, isOn: $timeBacking)
      Toggle("Channel Logo".localized, isOn: $channelLogo)
      Divider()
      Button("Customize Controls…".localized) {
        openWindow(id: MacLiveTuningView.windowID)
      }
    }
  }
}

private struct SettingsCommands: Commands {
  @Environment(\.openWindow) private var openWindow

  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("Settings…") {
        openWindow(id: SettingsWindow.id)
      }
      .keyboardShortcut(",", modifiers: .command)
    }
  }
}

#if DEBUG
private struct UILabCommands: Commands {
  @Environment(\.openWindow) private var openWindow
  @AppStorage(HistoryCardLayout.storageKey) private var historyCardLayout: String = HistoryCardLayout.landscape.rawValue

  var body: some Commands {
    // Window menu — next to Settings / About style utility windows.
    CommandGroup(after: .windowArrangement) {
      Divider()
      Button("UI Lab — Navigation Split") {
        openWindow(id: UILabWindow.id, value: UILabChrome.navigationSplit)
      }
      Button("UI Lab — Adaptable Sidebar") {
        openWindow(id: UILabWindow.id, value: UILabChrome.adaptableSidebar)
      }
      Divider()
      // Landscape vs poster tiles in history. An experiment, not a shipped option: it
      // is named after one screen and there is no general list/cards choice behind it
      // yet, so it stays out of the View menu until there is.
      Picker("History Tiles (experiment)", selection: $historyCardLayout) {
        ForEach(HistoryCardLayout.allCases) { layout in
          Text(LocalizedStringKey(layout.titleKey)).tag(layout.rawValue)
        }
      }
      .pickerStyle(.inline)
    }
  }
}
#endif
#endif

/// Appearance at the app root.
///
/// User Theme (Settings › Appearance) is applied by `piraticAppearancePreference()`.
/// tvOS must **not** get `.preferredColorScheme(nil)` for System — that still pinned
/// Dark on the simulator (hig could not get Light); System means omitting the
/// modifier. DEBUG `-PIRATICForceColorScheme light|dark` still wins over the
/// preference (`simctl ui appearance` unsupported). What is drawn over a picture
/// forces itself dark, the way the Apple TV app does.
enum LaunchAppearance {
#if DEBUG
  static var forcedColorScheme: ColorScheme? {
    let raw = UserDefaults.standard.string(forKey: "PIRATICForceColorScheme")
      ?? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-PIRATICForceColorScheme"),
              args.index(after: i) < args.endIndex else { return nil }
        return args[args.index(after: i)]
      }()
    switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
    case "light": return .light
    case "dark": return .dark
    default: return nil
    }
  }
#endif
}

private extension View {
  @ViewBuilder
  func piraticLaunchColorScheme() -> some View {
#if DEBUG
    if let scheme = LaunchAppearance.forcedColorScheme {
      preferredColorScheme(scheme)
    } else {
      self
    }
#else
    self
#endif
  }
}

#if os(macOS)
/// A window's — or a tab's, or a split view column's — size limits are a fixed minimum,
/// never a measurement of the page.
///
/// Performance limitation (Instruments, 2026-11-28, macOS 27.3): with a scene's
/// `windowResizability` the window's `NSHostingView` recomputes its min / max size on every
/// layout pass — `NSHostingView.minSize()` from `layout()` and `updateConstraints()` — and a
/// `.frame(minWidth:minHeight:)` passes that zero-size proposal down to the whole page, scroll
/// content included. Scrolling a title page spent ~20% of the main thread there. The tabs of
/// the Mac `TabView` and the sidebar shell's detail column are hosting views of their own
/// and ask the same question (10% in a trace taken after the window root was wrapped), so
/// each of those roots carries this too.
/// This layout answers the window's size questions itself (the minimum, or whatever the
/// window offers above it) and lays the content out only at the size it really gets.
private struct SizeIndependentOfContent: Layout {
  var minimum: CGSize

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    CGSize(width: max(proposal.width ?? minimum.width, minimum.width),
           height: max(proposal.height ?? minimum.height, minimum.height))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for subview in subviews {
      subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
  }
}

extension View {
  func sizeIndependentOfContent(minimum: CGSize = .zero) -> some View {
    SizeIndependentOfContent(minimum: minimum) { self }
  }
}
#endif

/// `-PIRATICPerfWalk`: a fixed walk through title pages with the main thread's stalls
/// measured from inside the app (`MainThreadStallMeter`), so a change to the title page
/// gets a before/after number without Instruments.
@MainActor
enum PerfWalk {
  static func run(_ raw: String, navigation: NavigationState) async {
    navigation.selectBrowseTab(.home)
#if os(macOS)
    // A fixed size in the screen's corner, behind whatever the person is doing: the same
    // layout every run, and their work stays uncovered.
    if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }),
       let screen = window.screen?.visibleFrame {
      window.setFrame(NSRect(x: screen.maxX - 1200, y: screen.minY, width: 1200, height: 760),
                      display: true)
      window.orderBack(nil)
    }
#endif
    // Home's shelves land and settle first; their listings are what a card hands the page.
    try? await Task.sleep(for: .seconds(8))
    guard !Task.isCancelled else { return }
    var titles: [(label: String, route: Route)] = raw == "auto"
      ? ListedItemCache.shared.recentIDs(limit: 5).map { ("id \($0)", .detailsById($0)) }
      : raw.split(separator: ",").compactMap(title(_:))
    guard !titles.isEmpty else {
      Logger.app.error("perf walk: no titles")
      return
    }
    titles += titles
    // Pages that are not a title page first, as a yardstick: what any push into this
    // window costs (the shell, the toolbar, the transition) against what the title page adds.
    let steps: [(label: String, route: Route)] =
      [("control history", .history), ("control history", .history),
       ("control collections", .collections), ("control collections", .collections)]
      + titles
    // Measured behind the person's windows: without this App Nap coalesced the walk's
    // timers (a 6 s step took 35 s) and the stalls it saw were the nap's.
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "PIRATICPerfWalk")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    let meter = MainThreadStallMeter()
    PerfCounters.turnOn()
#if os(macOS)
    // Rows handed to SwiftUI's menus: an open «…» blinks with each (`TitleMenuHold`).
    let menuRows = NotificationCenter.default.addObserver(forName: NSMenu.didAddItemNotification, object: nil,
                                                          queue: nil) { note in
      guard let menu = note.object, "\(type(of: menu))".contains("SwiftUI") else { return }
      PerfCounters.bump("menu.rows")
    }
    defer { NotificationCenter.default.removeObserver(menuRows) }
#endif
    var totals: [Double] = []
    for (index, step) in steps.enumerated() {
      _ = PerfCounters.take()
      meter.start()
      let opened = ContinuousClock.now
      navigation.mainRoutes = [step.route]
      try? await Task.sleep(for: .seconds(4))
      let open = meter.stop()
      let counted = PerfCounters.take()
      meter.start()
      navigation.mainRoutes = []
      try? await Task.sleep(for: .seconds(2))
      let back = meter.stop()
      if step.route.detailsItemID != nil { totals.append(open.stalled) }
      Logger.app.notice("perf walk \(index, privacy: .public) \(step.label, privacy: .public) open: \(open.description, privacy: .public) · back: \(back.description, privacy: .public) · \((ContinuousClock.now - opened).description, privacy: .public) · counts: \(counted, privacy: .public)")
    }
    let sorted = totals.sorted()
    Logger.app.notice("perf walk done: stalled per open median \(sorted[sorted.count / 2], privacy: .public) ms, first \(totals[0], privacy: .public) ms, sum \(totals.reduce(0, +), privacy: .public) ms")
  }

  /// A kino.pub id, or a TMDB key (`movie/<id>`, `tv/<id>`), whose page needs no account.
  private static func title(_ raw: Substring) -> (label: String, route: Route)? {
    if let id = Int(raw) { return ("id \(id)", .detailsById(id)) }
    let key = raw.split(separator: "/")
    guard key.count == 2, let tmdbID = Int(key[1]) else { return nil }
    let external = ExternalTitle(tmdbID: tmdbID, isSeries: key[0] == "tv")
    return (String(raw), .details(external.item(title: "", originalTitle: nil, year: nil, posterURL: nil)))
  }
}

/// `-PIRATICPerfCloud <rounds>`: the system's note that iCloud changed, posted by hand, and
/// what taking it in costs the main thread. No keys named: every synced store looks.
@MainActor
enum PerfCloud {
  static func run(rounds: Int) async {
    // Launch and the first shelves land first.
    try? await Task.sleep(for: .seconds(15))
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "PIRATICPerfCloud")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    // A frame of a 120 Hz display: any longer wait is a missed one.
    let meter = MainThreadStallMeter(threshold: 8)
    for round in 1...rounds {
      for (label, posts) in [("quiet", false), ("iCloud", true)] {
        meter.start()
        if posts {
          NotificationCenter.default.post(name: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                          object: NSUbiquitousKeyValueStore.default)
        }
        // The accounts look 300 ms later, the settings on their own turn.
        try? await Task.sleep(for: .seconds(3))
        Logger.app.notice("perf cloud \(round, privacy: .public) \(label, privacy: .public): \(meter.stop().description, privacy: .public)")
      }
    }
    Logger.app.notice("perf cloud done")
  }
}

#if os(macOS)
/// `-PIRATICPerfScroll home|collections[:<group>]`: the page glides down and back up at a
/// steady speed by a trackpad's own scroll events, 8 pt a frame, then the pointer sweeps over
/// the cards on screen, and each phase logs the frames the display link saw dropped and
/// the main thread's stalls. Driven from inside the app, behind the person's windows: no
/// focus taken, their pointer untouched, no Instruments recording (whose ktrace files fill
/// the disk). `group` is a «Подборки» sidebar row (`kinopub-popular` by default).
@MainActor
enum PerfScroll {
  static func run(_ raw: String, navigation: NavigationState) async {
    let tab: NavigationTabs = raw == "home"
      ? .home
      : .collectionsGroup(raw.hasPrefix("collections:") ? String(raw.dropFirst(12)) : "kinopub-popular")
    navigation.selectBrowseTab(tab)
    // Launched with `open -g` the window comes a moment after the first task runs.
    var mainWindow: NSWindow?
    for _ in 0..<60 where mainWindow == nil {
      mainWindow = NSApp.windows.first { $0.canBecomeMain && $0.contentView != nil }
      if mainWindow == nil { try? await Task.sleep(for: .milliseconds(250)) }
    }
    guard let window = mainWindow, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else {
      Logger.app.error("perf scroll: no window")
      return
    }
    window.setFrame(NSRect(x: screen.maxX - 1200, y: screen.minY, width: 1200, height: 760),
                    display: true)
    window.orderBack(nil)
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "PIRATICPerfScroll")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    // The page and its first covers land first.
    try? await Task.sleep(for: .seconds(10))
    PerfCounters.turnOn()
    logCPUDrawnLayers(in: window)
    let meter = MainThreadStallMeter()
    for round in 1...3 {
      guard let scroll = pageScrollView(in: window) else {
        Logger.app.error("perf scroll: no page scroll view")
        return
      }
      for (label, phase) in [("down", Phase.glide(2400)), ("up", .glide(-2400)), ("hover", .sweep)] {
        _ = PerfCounters.take()
        meter.start()
        let frames = await FrameDriver(window: window, scrollView: scroll, phase: phase).run()
        let stalls = meter.stop()
        Logger.app.notice("perf scroll \(round, privacy: .public) \(label, privacy: .public): \(frames, privacy: .public) · \(stalls.description, privacy: .public) · counts: \(PerfCounters.take(), privacy: .public)")
        try? await Task.sleep(for: .seconds(1))
      }
    }
    Logger.app.notice("perf scroll done")
  }

  /// Layers the CPU paints (CoreGraphics drawing into a backing store) rather than the GPU:
  /// each one redraws on the main thread when it changes. Logged by class and size, the
  /// most common first.
  private static func logCPUDrawnLayers(in window: NSWindow) {
    var counts: [String: Int] = [:]
    var places: [String: [String]] = [:]
    let root = window.contentView?.layer
    func walk(_ layer: CALayer, depth: Int) {
      // Hidden pages (other tabs kept alive) are not what this page costs.
      guard !layer.isHidden, layer.opacity > 0 else { return }
      let name = String(describing: type(of: layer))
      if name.contains("Drawing") || name.contains("Paint") {
        let size = layer.bounds.size
        let key = "\(name) \(Int(size.width))x\(Int(size.height))"
        counts[key, default: 0] += 1
        if places[key, default: []].count < 3, let root {
          let origin = layer.convert(CGPoint.zero, to: root)
          places[key, default: []].append("\(Int(origin.x)),\(Int(origin.y))")
        }
      }
      layer.sublayers?.forEach { walk($0, depth: depth + 1) }
    }
    if let layer = window.contentView?.layer { walk(layer, depth: 0) }
    let top = counts.sorted { $0.value > $1.value }.prefix(25)
      .map { "\($0.key) ×\($0.value) at \(places[$0.key, default: []].joined(separator: " "))" }
      .joined(separator: "; ")
    Logger.app.notice("perf scroll layers: \(top, privacy: .public)")
  }

  enum Phase {
    /// Scroll by this many points over `FrameDriver.duration`.
    case glide(CGFloat)
    /// Move the pointer over the visible cards, row by row.
    case sweep
  }

  /// The page's vertical scroll view: the widest one whose content is taller than it.
  static func pageScrollView(in window: NSWindow) -> NSScrollView? {
    var found: [NSScrollView] = []
    func walk(_ view: NSView) {
      if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
         let document = scroll.documentView,
         document.frame.height > scroll.contentView.bounds.height + 200 {
        found.append(scroll)
      }
      view.subviews.forEach(walk)
    }
    if let root = window.contentView { walk(root) }
    return found.max { $0.frame.width < $1.frame.width }
  }

  /// One phase, a frame at a time on the window's display link: moves the scroll view or
  /// the pointer, and counts frames that came late.
  @MainActor
  final class FrameDriver: NSObject {
    static let duration: Double = 2.5
    private static let pointsPerStep: CGFloat = 8
    private let window: NSWindow
    private let scrollView: NSScrollView
    private let phase: Phase
    private var link: CADisplayLink?
    private var started: CFTimeInterval?
    private var last: CFTimeInterval?
    private var steps = 0
    private var frames = 0
    private var dropped = 0
    private var worst: Double = 0
    private var worstY: CGFloat = 0
    private var done: CheckedContinuation<String, Never>?

    init(window: NSWindow, scrollView: NSScrollView, phase: Phase) {
      self.window = window
      self.scrollView = scrollView
      self.phase = phase
    }

    func run() async -> String {
      await withCheckedContinuation { continuation in
        done = continuation
        let link = window.contentView?.displayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        link?.add(to: .main, forMode: .common)
      }
    }

    /// A trackpad's event, handed to the page alone. Moving the clip view instead hid that
    /// SwiftUI builds the next shelves ahead while a person scrolls: every shelf then cost one
    /// 40–70 ms frame, where a trackpad sees 16 (measured 2026-12-31).
    private func scroll(by points: CGFloat, phase: CGScrollPhase) {
      guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                wheel1: phase == .changed ? Int32(points) : 0, wheel2: 0, wheel3: 0) else { return }
      let page = scrollView.bounds
      let middle = window.convertPoint(toScreen: scrollView.convert(NSPoint(x: page.midX, y: page.midY), to: nil))
      event.location = CGPoint(x: middle.x, y: (NSScreen.screens.first?.frame.height ?? 0) - middle.y)
      event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
      event.setIntegerValueField(.scrollWheelEventScrollPhase, value: Int64(phase.rawValue))
      event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
      event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
      if let event = NSEvent(cgEvent: event) { scrollView.scrollWheel(with: event) }
    }

    @objc private func tick(_ link: CADisplayLink) {
      let now = link.timestamp
      let interval = link.targetTimestamp - link.timestamp
      if let last, interval > 0 {
        let gap = now - last
        frames += 1
        let late = Int((gap / interval).rounded()) - 1
        if late > 0 { dropped += late }
        if gap * 1000 > worst {
          worst = gap * 1000
          worstY = scrollView.contentView.bounds.origin.y
        }
      }
      last = now
      let start = started ?? now
      started = start
      var progress = min(1, (now - start) / Self.duration)
      switch phase {
      case .glide(let distance):
        steps += 1
        let count = Int(abs(distance) / Self.pointsPerStep)
        scroll(by: distance < 0 ? Self.pointsPerStep : -Self.pointsPerStep,
               phase: steps == 1 ? .began : steps < count ? .changed : .ended)
        // By steps, not by time: the same work however busy the Mac is.
        progress = steps < count ? 0 : 1
      case .sweep:
        // Three passes left to right across the visible part of the page, top to bottom.
        let visible = scrollView.convert(scrollView.contentView.frame, to: nil)
        let pass = min(2, Int(progress * 3))
        let along = progress * 3 - Double(pass)
        let point = NSPoint(x: visible.minX + 20 + (visible.width - 40) * along,
                            y: visible.maxY - visible.height * (Double(pass) + 0.5) / 3)
        // Through the window server to this process, as a real pointer move arrives:
        // events handed to the window or the hosting view directly never reached
        // SwiftUI's hover (measured 2026-12-11). The person's own pointer does not move.
        let flipped = window.convertPoint(toScreen: point)
        let screenHeight = NSScreen.screens.first?.frame.height ?? 0
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                mouseCursorPosition: CGPoint(x: flipped.x, y: screenHeight - flipped.y),
                mouseButton: .left)?
          .postToPid(ProcessInfo.processInfo.processIdentifier)
      }
      guard progress >= 1 else { return }
      link.invalidate()
      self.link = nil
      done?.resume(returning: String(format: "frames %d, dropped %d, worst %.0f ms at %.0f pt",
                                     frames, dropped, worst, worstY))
      done = nil
    }
  }
}
#endif

#if os(macOS)
/// `-PIRATICPerfPress home`: presses posters on Home the way a pointer does (down, held
/// 120 ms, up), and logs how the card answered while held and once let go: frames missed, and
/// each wait over 40 ms as `<when it began>:<how long>`. One that begins right after the
/// button is let go is the card standing still at its pressed size. Behind the person's
/// windows, no focus taken.
@MainActor
enum PerfPress {
  static func run(navigation: NavigationState) async {
    navigation.selectBrowseTab(.home)
    var mainWindow: NSWindow?
    for _ in 0..<60 where mainWindow == nil {
      mainWindow = NSApp.windows.first { $0.canBecomeMain && $0.contentView != nil }
      if mainWindow == nil { try? await Task.sleep(for: .milliseconds(250)) }
    }
    guard let window = mainWindow, let screen = (window.screen ?? NSScreen.main)?.visibleFrame else {
      Logger.app.error("perf press: no window")
      return
    }
    window.setFrame(NSRect(x: screen.maxX - 1200, y: screen.minY, width: 1200, height: 760), display: true)
    window.orderBack(nil)
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .latencyCritical], reason: "PIRATICPerfPress")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    try? await Task.sleep(for: .seconds(10))
    // Past the banner, so that a row of posters is whole in the window.
    if let page = PerfScroll.pageScrollView(in: window) {
      page.contentView.scroll(to: NSPoint(x: page.contentView.bounds.origin.x, y: 700))
      page.reflectScrolledClipView(page.contentView)
    }
    try? await Task.sleep(for: .seconds(3))
    for round in 1...10 {
      // The same five posters twice: the first press of the run pays for first use.
      guard let point = posterPoint(in: window, index: (round - 1) % 5) else {
        Logger.app.error("perf press: no poster on screen")
        return
      }
      let frames = PressFrames(window: window)
      frames.start()
      try? await Task.sleep(for: .milliseconds(300))
      frames.mark()
      send(.leftMouseDown, at: point, to: window)
      try? await Task.sleep(for: .milliseconds(120))
      let held = frames.mark()
      send(.leftMouseUp, at: point, to: window)
      try? await Task.sleep(for: .milliseconds(1500))
      let opened = frames.mark()
      frames.stop()
      let didOpen = !navigation.mainRoutes.isEmpty
      Logger.app.notice("perf press \(round, privacy: .public) opened \(didOpen, privacy: .public) · held: \(held, privacy: .public) · let go: \(opened, privacy: .public) · app active \(NSApp.isActive, privacy: .public)")
      try? await Task.sleep(for: .seconds(1))
      navigation.mainRoutes = []
      try? await Task.sleep(for: .seconds(2))
    }
    Logger.app.notice("perf press done")
  }

  private static func send(_ type: NSEvent.EventType, at point: NSPoint, to window: NSWindow) {
    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil,
                                         eventNumber: 0, clickCount: 1,
                                         pressure: type == .leftMouseDown ? 1 : 0) else { return }
    // Through the app's own queue, with the window key inside this app: a press sent to the
    // window directly, or posted with `CGEvent`, never reached a card of a background app.
    window.makeKey()
    NSApp.postEvent(event, atStart: false)
  }

  /// The middle of the picture of a poster in the first row of posters whole on screen. A
  /// row of stills is lower: a press there would play. The rail runs under the sidebar.
  private static func posterPoint(in window: NSWindow, index: Int) -> NSPoint? {
    guard let root = window.contentView else { return nil }
    let page = root.convert(root.bounds, to: nil)
    var rails: [NSRect] = []
    func walk(_ view: NSView) {
      if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
         let document = scroll.documentView, document.frame.width > scroll.frame.width + 40,
         scroll.frame.height > 260, scroll.frame.height < 480 {
        let frame = scroll.convert(scroll.bounds, to: nil)
        if frame.minY > page.minY + 20, frame.maxY < page.maxY - 60 { rails.append(frame) }
      }
      view.subviews.forEach(walk)
    }
    walk(root)
    guard let rail = rails.max(by: { $0.maxY < $1.maxY }) else { return nil }
    return NSPoint(x: rail.minX + 300 + CGFloat(index) * 170, y: rail.maxY - 120)
  }

  /// Frames as the window's display link sees them between two marks.
  @MainActor
  private final class PressFrames: NSObject {
    private let window: NSWindow
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private var marked = CACurrentMediaTime()
    /// Waits over 40 ms: how long after the mark each began, and how long it was.
    private var gaps: [String] = []
    private var dropped = 0
    private var worst: Double = 0

    init(window: NSWindow) { self.window = window }

    func start() {
      link = window.contentView?.displayLink(target: self, selector: #selector(tick(_:)))
      link?.add(to: .main, forMode: .common)
    }

    func stop() { link?.invalidate() }

    /// What was seen since the last mark, and a new count from here.
    @discardableResult
    func mark() -> String {
      let seen = String(format: "dropped %d, worst %.0f ms", dropped, worst)
        + (gaps.isEmpty ? "" : ", stood still \(gaps.joined(separator: " "))")
      marked = CACurrentMediaTime()
      gaps = []
      dropped = 0
      worst = 0
      return seen
    }

    @objc private func tick(_ link: CADisplayLink) {
      let now = CACurrentMediaTime()
      let interval = link.targetTimestamp - link.timestamp
      if let last, interval > 0 {
        let gap = now - last
        dropped += max(0, Int((gap / interval).rounded()) - 1)
        worst = max(worst, gap * 1000)
        if gap > 0.04 { gaps.append(String(format: "%+.0f:%.0f", (last - marked) * 1000, gap * 1000)) }
      }
      last = now
    }
  }
}
#endif

#if DEBUG && os(macOS)
/// `-PIRATICSettingsCategory <pane>` (e.g. `downloads`): opens the Settings window at
/// launch; `SettingsRootView` starts on that pane.
private struct SettingsCategoryLaunchHost: ViewModifier {
  @Environment(\.openWindow) private var openWindow

  func body(content: Content) -> some View {
    content.task {
      guard UserDefaults.standard.string(forKey: "PIRATICSettingsCategory") != nil else { return }
      openWindow(id: SettingsWindow.id)
    }
  }
}
#endif
