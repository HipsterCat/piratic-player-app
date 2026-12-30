# Accepted adapters

Allowed to exist, one place each, the limitation in the type's doc comment. Rule: [AGENTS.md › Constraints are not requirements](../../AGENTS.md#constraints-are-not-requirements). An adapter that stops being needed gets deleted, not kept "in case"; re-probe each one on the next SDK or package major.

- **`Date.isOnOrAfter` / `isOnOrBefore`** — `Date.>=` and `Date.<=` are weak-linked to a
  Foundation overlay the compiler calls on any OS that reports 27.2. iPad OS 27.2 seed
  24B5089g has no such symbol: the stub is null and the call lands at address 0
  (launch crash in `ContinueWatchingOrder.lastSeenByItemID`, 2026-10-26). Ordering uses
  the reference interval, which is the compiler's own fallback. Re-probe on the next SDK.
- **`TVUIKitMediaItemMetrics`** — `orthogonalLayoutSectionForMediaItems()` exposes neither its group
  nor its item, so it cannot be resized. We measure what it produces per width and rebuild an
  equivalent section at our scale; Apple keeps owning the proportions.
- **The progress bar in the media-item overlay** — `configuration.playbackProgress` only paints on
  the *focused* tile, and "started, not finished" is what an idle rail has to say.
- **`NetworkLogPane` on the Mac** — `PulseUI.ConsoleView` does not exist on macOS in Pulse 5.2.3
  (the module ships `ConsoleView-ios/-tvos/-watchos`, and its public init is fenced
  `#if !os(macOS)`), and the Pulse app asks for a subscription to read a file. The Mac has our own
  list and request page over `NetworkLogReader`. Re-probe on the next Pulse major.
- **Auto-connect in `setRemoteLoggingEnabled`** — Pulse keeps `RemoteLoggerSettingsView` internal,
  so there is no server picker to present. "First server found, then remembered" is the only
  selection model its public API offers. Re-probe if that view goes public.
- **`URLSessionResumeGuard`** — Pulse 5.2.3's resume swizzle reads `currentRequest` on every
  `URLSessionTask`. `AVAggregateAssetDownloadTask` and `AVAssetDownloadTask` mark that property
  (and `originalRequest`) `NS_UNAVAILABLE`; the getter throws `NSGenericException` (headers,
  iOS 27 / macOS 27). The HLS download resumes
  `__NSCFBackgroundAVAggregateAssetDownloadTaskNoChildTask`, which is not an
  `AVAssetDownloadTask`, so Pulse's `logTaskCreated` early return misses it. The guard calls
  the pre-Pulse `resume` for those classes and does not enter the swizzle. Re-probe on the
  next Pulse version.

- **`SelectableText`** (iPhone, iPad; a popup's name and description) — `Text.textSelection(.enabled)`
  selects a range only from iOS 27 and only in an app linked with its SDK. TestFlight is built with
  Xcode 26, and there a long press copies the whole text. A read-only `UITextView` draws it instead.
  Delete it once TestFlight is built with Xcode 27.
- **`PadSidebarDividers`** (iPad sidebar) — a `TabSection` without a title loses the drag handles in
  Edit, and its title is also what the closed top bar prints, so SwiftUI has no way to draw a line in
  the sidebar only. The adapter stands in front of SwiftUI's `UITabBarController.Sidebar.Delegate`
  (public API), forwards every call, and gives section rows a `Divider`. If SwiftUI takes the
  delegate back, the names are drawn. iPadOS 27.3; re-probe on the next SDK.
- **`SidebarEditCheckmarkContrast`** (iPad sidebar Edit) — UIKit draws a shown row's circle
  as `checkmark.circle.fill` with the palette `[accessoryTintColor ?? white, accessoryBackgroundColor ?? tint]`
  (`UITableConstants_IOS defaultMultiSelectSelectedImage…`, iOS 27.3). Under our monochrome
  `.tint(.primary)` that is a white check on a white circle in Dark. No public way in: SwiftUI
  has no hook, `UICellAccessory.MultiselectOptions` from the sidebar delegate is ignored for the
  system edit accessory, and `UITabBarController.isEditing` stays false. The adapter swizzles
  the private `-[_UICollectionViewListAccessoryControl _updateImageViewIfNeeded]` and, only for
  a selected type-2 (multiselect) control inside a `_UITabSidebarCell`, sets its private
  `accessoryTintColor` = `.systemBackground` (the check) and `accessoryBackgroundColor` =
  `.label` (the circle). That is Music's look in Light, Dark and Increase Contrast. Unselected
  rings and every other list keep UIKit's drawing. Setters run only on a change, because each
  one schedules another update. If a class or selector is missing, `install()` returns and the
  circles stay as UIKit draws them. Re-probe on the next SDK.
- **`UISearchController+GridKeyboard.swift`** (tvOS Search) — the grid keyboard (Settings →
  General → Keyboard) hides while focus is in the results and the results take the full width,
  through UIKit's private `_shouldHideGridKeyboardUnfocused` (NO by default, no public switch;
  probed on tvOS 26.5 and 27.2). Guarded by `responds(to:)`: without it the keyboard just stays.
  `TVSearchChrome.prewarm()` parks the stack in a hidden scene window at launch so
  the search views are loaded before the tab is selected. The window stays hidden
  and out of the accessibility tree — a visible / off-screen window leaked a
  second search UI into XCTest and the focus graph (results over the keyboard,
  field under the tab bar). After the tab takes the stack, later `prewarm()`
  calls do not build another. Parking is deferred a turn so Search as the
  selected tab never moves the host between windows. The keyboard still presents
  in the real tab: presenting it unfocused in the parking window and moving it
  left the grid keyboard gone. First Search body is chips so that presentation
  is not behind a poster grid.
  Since 2026-11-20 only with «Grid keyboard always visible» off (`TVSearchChrome.keepsGridKeyboardVisible`);
  on, the private switch is not touched at all — the keyboard stays and the container keeps the
  tab bar, field and suggestions in place by itself. The results then scroll beneath that
  chrome, so the page fades out at that line and at its two sides (`staysBesideGridKeyboard`,
  `PaneEdgeFade`, one mask layer), and is laid out in whole columns beside the keys (four
  posters, 2026-12-26). UIKit's suggestion row gets the same fade at its ends: its clipping
  parent is found by shape (`fadeSuggestionRowEnds`), and not found, nothing changes. The
  scopes are a pull-down in the filter row there, because the scope bar moved the page.
  Focus going Left to the keys keeps the results' place (`TVPageCollectionView.keepsPlace`).
  A focus scroll ends with the focused card, and its row's title, below that fade
  (`clearOfTopFade`). Right from the letters goes back to the card focus left (`returnGuide`,
  on only while the keys have focus).
  Widening the results used to hang the main thread (the collection growing to the window
  fought the search container; losing focus on the rebuild showed the keyboard again).
  The page extends vertically only, and remembers the focused poster while results have it.
  With the switch off, the column count stays the full screen's: the keyboard shifts the collection and the
  last column clips, instead of the pane's width wrapping posters onto the next row.
  While the keyboard narrows the host below a full row, the collection stays that
  wide so the column past the edge remains a cell; the screen clips it. A mask on
  the host clipped the rails short of the screen as well. Pinning the collection to
  the window hung, above. The collection stays the scroll view the search chrome
  follows the whole time: clearing it while the keyboard was up left the keyboard
  on screen after focus moved into the results, and left the suggestions parked in
  the posters, jumping sideways on each swipe.
  On tvOS 26.x, focus coming back to the field's half scrolls that collection to
  `-safeAreaInsets.top`, without the 157 pt window extension's content inset; the tab
  bar and the field follow the offset, so the bar stayed hidden above the screen.
  `TVPageCollectionView` lands that one target on the adjusted top (27.2 already asks
  for it). Re-probe on the next SDK.
  Checked by `TVSearchLayoutUITests` (`-PIRATICSearchFixture -ForceGridKeyboard YES`).

- **`SidebarSelectionContrast`** (iPad sidebar selected row, same file) — the sidebar fills
  the selected row with the tint and `UICollectionViewListCell`'s update writes a fixed white
  into its text and icon; under `.tint(.primary)` that is white on white in Dark. SwiftUI owns
  the sidebar delegate and UIKit asks `tabBarController(_:sidebar:updateItem:)` only for
  section rows (iOS 27.3). The adapter adds `updateConfiguration(using:)` to the private
  `_UITabSidebarCell` only, calls UIKit's first, and for a selected row on the tint fill
  (nil background, so not Edit's grey ticked rows) sets text + icon to the background colour:
  elevated in Dark, since the Liquid Glass sidebar lightens pure black. Deselected rows get
  `defaultContentConfiguration()`'s colours back. iOS only (visionOS keeps the system tint).

- **`HeroFlight.swift`** (iPhone / iPad, Home banner → title page) — a system navigation
  transition pairs one source view with the whole page: `.zoom` cannot take a logo to a logo,
  `matchedGeometryEffect` does not cross a push, custom `NavigationTransition`s are not allowed
  (iOS 27). The whole banner is the zoom's source, the part of its picture under the status
  bar included, so the picture stands still and the page opens downwards. The logo and the
  caption fly over both pages on a view in the window (`HeroFlightStage`: copies of the
  words in hosting controllers, moved by `CASpringAnimation`s added in the page's first
  layout, so they are in the zoom's own commit); the pages' own copies are hidden meanwhile.
  Not from the main thread: the first page after a launch holds it for 0.2–0.4 s at a time
  (its rows, then its details) as the zoom sets off, and a flight stepped by a
  `CADisplayLink` started 0.28–0.64 s late (Release, simulator, 2026-12-24).
  Probed on 27.3 and not used: `.navigationTransition(.crossFade)` and UIKit's
  `preferredTransition = .crossDissolve` are ignored by a `NavigationStack` push and pop (the
  page slides in); a SwiftUI animation of the flight drops the `offset` during the system's
  transition (the logo jumps). In a zoom pop the page is off `viewControllers` while
  `isMovingFromParent` is still false. iOS 26 keeps the plain push. Re-probe on the next SDK.
  The page's `.containerBackground(for: .navigation)` must stay a view: without it the zoom of
  a banner or a poster can end on empty frames (iPad landscape, 27.3: the system drops the
  page's picture and leaves the zoom's backing, white in Light). The colour form of the same
  modifier only turns those frames black. Counted 2026-12-24 over fresh launches: 33 of 40
  without it, 0 of 40 with it. Why UIKit drops the picture is not known.
  **Known and left alone:** Back while the opening zoom still runs (up to about 0.9 s) can show
  1–3 frames of the dimmed (grey) page underneath, with the opened page gone or shifted. It is
  UIKit's: a bare `NavigationStack` with `.navigationTransition(.zoom)` and nothing of ours does
  it in most pops from a poster (from 7 of 11 to 12 of 12 a run), and in 0 of 4 once the zoom
  had ended (27.3, simulator, 2026-12-24). No help: popping by the path or
  `setViewControllers`, no container background, a source with its own background and clip shape.

- **`TVNavigationZoom.swift`** (tvOS push and pop) — tvOS has no public page transition but
  the crossfade: `UIViewController.Transition.zoom` and `.navigationTransition(.zoom)` have no
  effect there (Apple's docs; probed push and present on 27.2). The scale in/out of TVML apps
  lived in TVMLKit's private `_TVNavigationZoomAnimator`; driving that under SwiftUI's
  `UIHostingController` made it insert `_UIReplicantView` into the hosting view (runtime
  fault). The look is now our own scale/fade of a `UIImageView` bitmap on the navigation
  controller's view (common superview above every hosting controller), through a proxy in
  front of SwiftUI's navigation delegate (it also hides UIKit's private
  `animatorForOperation:` question). The tab bar's hide and show are a slide up and back
  down alongside (`TabBarSlide`). `-PIRATICSystemNavigationTransition YES`: system crossfade.
  Re-probe on the next SDK.
- **`TVSettingKit.swift`** (tvOS Settings) — Settings runs on Apple's private `TVSettingKit`
  (`_TSKSplitViewController`, `TSKViewController`, `TSKSettingItem`, `TSKPreviewViewController`):
  the still preview column, the list-only slide-and-crossfade on push, Apple's cells and value
  pickers have no public API, and a hand-built copy was rejected. Only that file touches private
  API; classes and selectors are checked once (`TVSettingKit.isAvailable`) and the SwiftUI
  `TVProfileSettingsView` is the fallback. Rows bind by KVC through `TSKValueStore` onto the
  existing `@AppStorage` keys and models. Full-screen tools are presented over it, each in its
  own `NavigationStack`, with the environment forwarded. Re-probe every tvOS.
  **Editable lists** (`TSKEditing`: languages, tab and section order) are Settings › Apple TV
  Languages' pattern — *Edit* in the bar, the table's own trash and ≡, *Cancel* / *Done* — on
  public `UITableView` editing, since `TSKViewController` is a `UITableViewController`. Traps
  (tvOS 27.2): the table's data source is TVSettingKit's diffable one, which answers no editing
  call and cannot be swapped out (UIKit asserts it on every snapshot apply), so that instance
  is moved to a runtime subclass adding can-edit / can-move / commit / move; no reload after a
  move (it takes focus off the ≡); `primaryAction` bar items never fire, target–action does;
  system Edit/Done/Cancel items draw as ✓/✕, so the buttons are titled. On the simulator a
  lifted row needs two Down presses per row — Apple's own page does the same.
  **Back and focus:** a reload makes every item anew, so the table forgets its focused row, and
  pages under the open one are reloaded too. The page keeps the row and answers
  `indexPathForPreferredFocusedView` (`addFocusMemory`); `restoresFocusAfterTransition` is off, or
  UIKit goes back to the old cell, which after two reloads is on another row.
  Focus enters a row on its ≡ (the cell's `preferredFocusEnvironments`), the trash one Left away.
  With the sidebar the list is edited in a full-screen page: `.sidebarAdaptable` opens on a failed
  Up from a tab's first level, a lifted row's Up is one, and `.onMoveCommand` does not stop it (tvOS 27.3).

- **`PlayerChromeMonitor`** (iOS and macOS skip chip) — `playerViewController(_:willTransitionToVisibilityOfTransportBar:)` is tvOS-only (`API_UNAVAILABLE` on iOS and macOS; headers, iOS 27 / macOS 27). There is no public “controls are visible” callback on the platforms that draw the chip. macOS `AVPlayerView` publishes the private KVO keys `controlsHidden` and `showsControlsPane`, and `setCanHideControls:` keeps the chrome up (probed on the macOS 27.2 SDK: pinning leaves the pane up, unpinning lets it hide; `setValue` for `controlsHidden` throws). iOS has neither key, so the chrome view is found by class name and its public `alpha` / `isHidden` are what we watch. A subtitle, audio, or speed menu pins the chrome so it cannot hide out from under the menu. Re-probe on the next SDK.

- **tvOS Skip / transport bar** — AVKit presents `contextualActions` only while the transport bar is hidden (Apple docs). Skip is one system button (the same «Пропустить» as iOS / macOS, no extra X): it sits in AVKit's own row and leaves when the transport bar comes up. Style and delay from Settings apply; default `.apple` does not auto-skip. Auto-Skip uses the same public delegate (`willTransitionToVisibilityOfTransportBar`) plus a view-tree poll for Speed / Subtitles / Audio menus (`TVPlayerChrome` / `PlayerTransportMenu`), and clears `contextualActions` while suspended so the countdown cannot fire with nothing on screen to cancel it. A pause or seek cancels an armed countdown (Skip stays). iOS / macOS keep the inverse rule (chip follows chrome) in `PlayerChromeMonitor`.

- **`RenditionNames`** (`PlayerManager.swift`) — `AVMetadataItem.stringValue` is deprecated
  (16) for the async `load(.stringValue)`, while `AudioRenditions` reads a rendition's `NAME=`
  synchronously and is tested with no asset. The player awaits the names right after each
  `loadMediaSelectionGroup`; the rules keep their shape. `displayName` is never a substitute —
  it reads «Russian» for every Russian dub.

- **`AppLanguage` / `ShellRemount`** (`Services/Configuration/`) — Foundation pins
  `Bundle.main.preferredLocalizations` / `Locale.current` for the process; writing
  `AppleLanguages` alone does not refresh them. The app owns the interface locale:
  SwiftUI `\.locale`, `String.localized` via `String(localized:locale:)`,
  `selectedLanguage` for artwork / metadata. `ShellRemount` is the shared blocking
  loader + root remount used by language change and launch-time feature flags
  (`FeatureFlag.applyPending`). Re-probe if a future SDK exposes a public
  process-locale refresh.
- **`AppLanguage.locale(for:)` hands SwiftUI `Locale.current`** whenever it already speaks the
  chosen language. Any other `\.locale` (a pinned `ru_RU` on a `ru_US` Mac was enough) sends
  every `Text(LocalizedStringKey)` through `CFBundle`'s explicit-localization lookup, which
  re-reads and re-parses the whole `Localizable.strings` per label, uncached: ~1.4 ms a label
  in a `swiftc` probe, 14% of the main thread scrolling a title page (Instruments,
  2026-11-28, macOS 27.3). Right after an in-app switch the slow path is back until the
  next launch. Re-probe on the next SDK.
- **`SizeIndependentOfContent`** (macOS library window, each Mac tab, the sidebar shell's
  detail column — each is a hosting view of its own) — a scene's
  `windowResizability` makes the window's `NSHostingView` ask the content for its min / max
  size on every layout pass; `.frame(minWidth:minHeight:)` passed that question down to the
  whole page, scroll content included (~20% of the main thread scrolling a title page,
  2026-11-28). The layout answers with the fixed minimum itself. Re-probe on the next SDK.

- **`TVTabBarAccessory`** (tvOS) — SwiftUI's `TabView` has no API for UIKit's
  `UITabBar.leadingAccessoryView` / `trailingAccessoryView` (tvOS 13+), the tab bar's place
  for an app's own buttons. The representable reaches the hosting `UITabBarController`
  through `tabBarController` and adds its pull-down buttons to the read-only container view
  while its page is on screen. Used by the TV page (sort, add channels). Up from the page
  lands on the selected tab, and Right from there passes Settings, which selects its page
  and takes the buttons away, so a `UIFocusGuide` in the strip under the buttons hands Up
  from the page's top-right column to them (off while focus is in the bar). Measured on
  tvOS 27.3, 2026-12-18. Re-probe when SwiftUI's tvOS `TabView` gains accessories.
- **`NavigationState.arrivingTab` / `refusedPops` (macOS)** — `NavigationSplitView` pops the
  detail column's `NavigationStack` whenever the sidebar's selection changes
  (`NavigationColumnState.popAllForSelectionChange`), after the column already holds the new
  place's stack, so a title handed over with the switch lost its page ~0.2 s later. An empty
  path is refused until a page of the new place has been on screen, and the stack is remade
  from its path. Call stack read on macOS 27, 2026-12-25. Re-probe with each SDK.
- **`choiceAlert`** (PiraticUI, macOS) — SwiftUI's `alert` and `confirmationDialog` show three
  buttons on the Mac and drop the rest, Cancel among them («Only the first three actions will
  be shown», macOS 27, 2026-12-25). It runs `NSAlert` as a sheet there and the SwiftUI ones
  elsewhere. Any question that can have more than three buttons goes through it. Re-probe on
  the next SDK.
- **`MacRowMenuRing.swift`** (macOS, `EpisodeBlockList`) — a `List` row's `.contextMenu` is
  opened by `NSTableView.menuForEvent:`, which draws its ring round the whole `rect(ofRow:)`,
  so a row drawn in from the table's sides or with a gap over it got a ring outside its plate.
  `contentShape` (`.interaction`, `.focusEffect`) and where the menu is attached change
  nothing; `.contextMenuPreview` is unavailable on macOS. A clear view the size of the drawn
  row opens the same menu (`NSView.menu` of the hosting cell) and strokes the row's shape; the gap and the sides take no menu click.
  Probed on macOS 27.4, SDK 27.3, 2026-12-25. Re-probe with each SDK.
- **`InstalledAppLauncher`** (`WatchServiceApp.swift`, tvOS) — private
  `LSApplicationWorkspace.openApplicationWithBundleID:`. Wink, Иви, Flex, KION and Амедиатека
  register no URL scheme on Apple TV and take none of their site's links there (read off a real
  Apple TV, 2026-12-25), so nothing public opens them (Flex started from another app this way there).
  Without the selector the App Store's page opens instead. Distribution as for `TVSettingKit`:
  internal TestFlight, no App Review; if an upload is ever refused over the selector, drop the
  adapter and the ladder still ends at the App Store's page. `TVServiceApp` holds the ids,
  schemes and which apps take links; `SKStoreProductViewController` does not exist on tvOS.
  Re-probe with each SDK.
- **`TVFlatLookCorners`** (tvOS, with `DevicePower.drawsFlatLook`) — tvOS 26 keeps the look
  without Liquid Glass on Apple TV HD (`AppleTV5,3`) and the first Apple TV 4K (`AppleTV6,2`).
  There `TVPosterView` rounds a poster by 6 pt instead of 20, and a wide still can lose its
  corners when focus leaves it; no API sets the radius or tells which look is drawn. So on
  those two models the corners are cut into the picture itself, and the system's shadow follows
  them. To see that look in the simulator, build with `UIDesignRequiresCompatibility` = YES in
  Info.plist (never commit it) and run the first Apple TV 4K model; a plain build draws glass.
  A picture with clear corners makes the system mask the focus highlight by it, and it builds
  that mask before the art has its final size: `TVUIKitDeferredPosterView` turns
  `adjustsImageWhenAncestorFocused` off and on once it has, or the highlight's edge shows
  inside the card. Setting the layer's `cornerRadius` does nothing; with `masksToBounds` the
  card no longer lifts.
  Measured on tvOS 26.5, 2026-12-26. Drop it with the last tvOS those models run.
- **`MacSearchDropDown`** (macOS, the sidebar's search field) — `.searchSuggestions` puts its
  list in the sidebar's column, and `NavigationSplitView` takes each row highlighted there, by
  the mouse too, for a new choice in the sidebar and pops the page's stack
  (`popAllForSelectionChange`, macOS 26.7 and 27): hovering closed an open title. Tried first:
  refusing the empty path (the page is already gone), an empty middle column (hides the sidebar
  on macOS 26), `.searchable` on the page's column (no field at all). So the list is the app's
  own child panel, a hosting view outside the split view. `usesSystemList = true` brings the
  system's back. Re-probe with each SDK.
- **`MacDarkToolbarGlass`** (macOS, the title page and every page with the hero banner) — AppKit
  picks light or dark for each capsule of toolbar glass from the page under it only while the
  toolbar has its background. The hero hides that background so its picture runs to the top edge,
  and the glass falls back to the window's: white capsules over a black picture in Light until the
  rows scrolled under them (Sasha, 2026-12-26). Tried first: the background left `.automatic` (dark
  glass, but a band with a hairline across the picture, scroll edge hidden or not), that with
  `toolbarColorScheme(.dark)` (an opaque white strip), a clear `toolbarBackground` (light glass,
  with or without the scheme). So the `NSGlassEffectView` round each of the page's own toolbar
  items gets the appearance AppKit gives it past the hero (`.vibrantDark`), when the item is put in
  it (`NSToolbarItem.isVisible`, KVO), and loses it when the page leaves the window or its hero
  goes under the toolbar. The page says so with `MacToolbarOverDarkPageKey`, by which Back /
  Forward and the Settings gear draw their glyphs. AppKit writes one view higher
  (`NSToolbarPlatterView`), so the two do not meet. With no such view the look is the system's.
  Probed on macOS 27.4, SDK 27.3. Re-probe with each SDK.
- **`macSolidToolbar`** (macOS, every page with a title in the window toolbar) — the toolbar's
  background is hidden, and the page draws an opaque strip of its own colour in the toolbar's place:
  nothing shows through, no blur, no line (Sasha, 2026-12-30; a masked blur stood there from
  2026-12-27). Always there, so at rest it is not seen: the page gets the same colour
  behind it (Home and Search had none, and Dark tints the bare window with the wallpaper, so the strip
  showed). Bare over a picture (Home's banner, a studio's
  header) until the title comes in. A page that sets its title itself calls it: without it that page
  keeps the system's strip with a line under it. A page of two columns has a strip on each
  (`InnerSidebarSplit`, `hasColumns` on its title), so the line between them runs through the toolbar.
  Search's source pills have the same fill behind them. The title page has no strip: past the hero its
  rows are clipped at the toolbar's lower edge (`MacRowsEndAtToolbar`), and the toolbar stands on the
  page's own backdrop, blurred picture or colours.
  Why not the system's: `toolbarBackground(_:for: .windowToolbar)` with a colour, visible, is opaque
  and has no line, but fills the toolbar of the whole window, the sidebar's part too, and Back /
  Forward vanished from it. What was tried for an edge, on macOS 27.4, SDK 27.3, in a sample app:

  | Variant | Line below | Title over a row's header |
  | --- | --- | --- |
  | Background `.automatic`, edge `.hard` or `.soft`, outside or on the scroll view, or none set | yes | readable (`.hard`), smudged (`.soft`) |
  | The same with `titlebarSeparatorStyle = .none`, or the `NSTitlebarBackgroundView` hidden | yes | smudged |
  | `safeAreaBar(edge: .top)`, background `.automatic` | yes | smudged |
  | Background `.hidden` or `.clear`, `titlebarAppearsTransparent`, `safeAreaBar` with it hidden | no edge at all | unreadable |
  | `NSTitlebarAccessoryViewController`, `.softStyle` | yes; none and no edge with the background hidden | smudged; unreadable |
  | `NSSplitViewItemAccessoryViewController`, `.softStyle`, background hidden | no, a real soft fade | unreadable: the fade has no blur |
  | The same accessory `.hardStyle` or `.automaticStyle` | yes | readable |
  | `ProgressiveBlur` over the page | yes: on the Mac it draws its whole material | readable |
  | `NSVisualEffectView` with a mask (`MacToolbarBacking`, removed) | no | readable |

  With the background hidden AppKit no longer turns the glass or the title dark over a dark page;
  `MacDarkToolbarGlass` does it for the title page.
- **`ContextMenuPreviewTap`** (iPhone, iPad) — `contextMenu(menuItems:preview:)` has no action for a
  tap on the enlarged preview, which only closes the menu (no such parameter in the SDK 27.3
  interface). UIKit's `contextMenuInteraction(_:willPerformPreviewActionForMenuWith:animator:)` has,
  and SwiftUI's delegate, `SwiftUI.ContextMenuBridge`, implements it. The adapter wraps that method on
  that class: SwiftUI's runs first, then the action the open preview set. It also wraps
  `configurationForMenuAt`, where each new menu starts with no action, so a menu without our preview
  never opens the last card. With no such class or method the tap closes the menu, as before.
  Same class and methods on iOS 26.5 and 27.3 (simulators, 2026-12-30). `CardPreviewTapUITests`
  fails when a system drops them. Re-probe with each SDK.
- **`TVPagePlatter.round`** (tvOS, the page's cards) — `TVCardView` rounds itself by 20 pt on tvOS 27
  with no public property for it. Rounding the layers that clip the content view leaves the white
  platter and the rim at 20 under focus. So the view that draws the card (`_UIFloatingContentView`,
  found by its `cornerRadius` setter) is given ours, 28. The system puts its own back with every
  focus change, so each cell asks for layout with it. With no such setter the corners are the
  system's. Measured on tvOS 27, 2026-12-26; not probed on 26. Re-probe with each SDK.
