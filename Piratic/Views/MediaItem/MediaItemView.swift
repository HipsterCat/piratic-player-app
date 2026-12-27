import CoreMediaServers
import CoreModels
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import PiraticUI
import KinoPubBackend
import PiraticKit
import PiraticLogging
import PiraticMetadata
import PiraticMedia
import ProviderAddon
import ProviderLampac

/// Focus targets owned by the hero. One case per button — SIX of them used to share
/// `heroOther`, which is why tvOS focus froze dead on Play: with multiple sibling
/// views bound to the same `@FocusState` equals-value, the engine has no way to
/// resolve which one is actually focused, and directional moves in and out of the
/// group (including Right into the row, and Down past it) simply stop resolving.
enum MediaItemFocusTarget: Hashable {
  case play
  /// A film's second version, as its own play pill beside Play.
  case playAlternate
  /// The third, when no Trailer pill takes its place.
  case playThird
  /// «+ ещё N» — into the versions rail.
  case moreVersions
  case watchlist
  case bookmark
  case watched
  case trailer
  case more
  case download
  case shuffle
  case plot

  /// Hero action-row controls (not the synopsis).
  var isActionControl: Bool {
    switch self {
    case .play, .playAlternate, .playThird, .moreVersions, .watchlist, .bookmark, .watched,
         .trailer, .more, .download, .shuffle:
      return true
    case .plot:
      return false
    }
  }

  /// Controls that push the player over the page.
  var opensPlayer: Bool {
    switch self {
    case .play, .playAlternate, .playThird, .shuffle, .trailer:
      return true
    case .moreVersions, .watchlist, .bookmark, .watched, .more,
         .download, .plot:
      return false
    }
  }

  /// The target of a button of the row.
  init(action: MediaActionID) {
    switch action {
    case .play: self = .play
    case .playAlternate: self = .playAlternate
    case .playThird: self = .playThird
    case .moreVersions: self = .moreVersions
    case .markWatched: self = .watched
    case .trailer: self = .trailer
    case .bookmark: self = .bookmark
    case .follow: self = .watchlist
    case .download: self = .download
    case .shuffle: self = .shuffle
    case .more: self = .more
    }
  }

  /// The row's main control: labelled Follow when it leads, else Play — whatever Play
  /// reads, Replay included. Focus lands here on opening the page and on coming back
  /// to it (Sasha, 2026-10-03).
  static func entry(promotesFollow: Bool) -> MediaItemFocusTarget {
    promotesFollow ? .watchlist : .play
  }
}

/// tvOS Details hero: when the plot may take focus. The row above whose arrival it once
/// stole focus from keeps it by itself now (`TVHeroActionRowView.shouldUpdateFocus`).
enum MediaItemHeroFocusPolicy {
  /// Plot is in the chain once Play (or Follow-primary) has landed, so Up reaches it.
  static func plotAllowsFocus(entryLanded: Bool) -> Bool {
    entryLanded
  }

  /// Trailer readiness, ratings and plot text are not part of the action-row identity.
  static func actionIDs(_ ids: [MediaActionID], insertingTrailer: Bool) -> [MediaActionID] {
    guard insertingTrailer, !ids.contains(.trailer) else { return ids }
    if let play = ids.firstIndex(of: .play) {
      var next = ids
      next.insert(.trailer, at: play + 1)
      return next
    }
    return ids + [.trailer]
  }
}

#if os(tvOS)
/// The focus engine's own answer to "is anything focused?". SwiftUI's `@FocusState`
/// only knows the controls bound to it, so `nil` there can mean "a rail card below has
/// focus" as easily as "nothing does" — the hero must not take focus back from the
/// first, and it must not read a menu, alert or cover as the sections either.
enum TVFocusProbe {
  @MainActor static var nothingFocused: Bool {
    focusedItem == nil
  }

  /// Focus sits in a menu, context menu, alert, sheet, cover or the tvOS sidebar.
  /// Those take `@FocusState` off the hero without moving into the sections, and the
  /// backdrop fades when that is read as the details (Sasha, 2026-10-25).
  @MainActor static var focusedItemIsOverlay: Bool {
    TVAmbientFocus.isOverlayActive
  }

  @MainActor private static var focusedItem: UIFocusItem? {
    guard let window = keyWindow, let system = UIFocusSystem.focusSystem(for: window) else { return nil }
    return system.focusedItem
  }

  @MainActor private static var keyWindow: UIWindow? {
    let windows = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows)
    return windows.first(where: \.isKeyWindow) ?? windows.first
  }

  /// A presentation over the page, not a card in it. Two shapes show up here: the
  /// system's menu and alert live outside the root controller's view (a transition
  /// view on the window), and an over-full-screen cover is inside that view but its
  /// controller is presented. A rail cell is neither.
  @MainActor private static func isOverlay(_ item: UIFocusItem) -> Bool {
    guard let view = hostView(of: item), let window = view.window else { return false }
    if let root = window.rootViewController?.view, !view.isDescendant(of: root) {
      return true
    }
    var responder: UIResponder? = view
    while let current = responder {
      if let controller = current as? UIViewController, controllerIsPresented(controller) {
        return true
      }
      if let candidate = current as? UIView, classNameIsOverlay(candidate) {
        return true
      }
      responder = current.next
    }
    return false
  }

  /// The view a focus item lives in. A SwiftUI control hands the focus system a responder
  /// item of its own (`UIKitFocusableViewResponderItem`), not a view: read as no view, a
  /// button in «Где смотреть» or the version picker was not an overlay, and the picture
  /// faded behind the card a moment after it opened (Sasha, 2026-12-21). Its parent
  /// environment is the hosting view that draws it.
  @MainActor private static func hostView(of item: UIFocusItem) -> UIView? {
    var environment: (any UIFocusEnvironment)? = item
    while let current = environment {
      if let view = current as? UIView { return view }
      if let controller = current as? UIViewController { return controller.viewIfLoaded }
      environment = current.parentFocusEnvironment
    }
    return nil
  }

  @MainActor private static func controllerIsPresented(_ controller: UIViewController) -> Bool {
    if controller is UIAlertController { return true }
    var cursor: UIViewController? = controller
    while let current = cursor {
      if current.presentingViewController != nil { return true }
      cursor = current.parent
    }
    return false
  }

  /// Private menu and keyboard containers that stay inside the root view. A focused
  /// key is the New Folder alert's keyboard, never a section.
  private static func classNameIsOverlay(_ view: UIView) -> Bool {
    let name = NSStringFromClass(type(of: view))
    return name.contains("ContextMenu") || name.contains("AlertController")
      || name.contains("Keyboard") || name.contains("UIKB")
      || name.contains("MenuContainer") || name.contains("UIFocusableMenu")
      || name.contains("_UIHostedMenu") || name.contains("PlatterMenu")
  }
}
#endif


/// Whether a hero action control may accept input.
///
/// Never applied as `.disabled` — that dimmed the glass and was rejected on
/// device (Sasha, 2026-10-02). Loading is a no-op in the handler instead.
/// Focus must **never** feed this. Steering Down-from-plot by `.disabled`-ing
/// Trailer / Bookmark / More left those controls dim forever whenever
/// `@FocusState` lagged the visual focus, and a disabled `Menu` cannot open
/// bookmarks (Sasha, 2026-10-01). Down → Play is `focusSection` + `defaultFocus`.
enum MediaItemHeroActionAvailability {
  static func isInteractable(isLoading: Bool = false) -> Bool {
    !isLoading
  }
}


/// Whether the hero is on screen, measured by the hero's own frame on iOS and macOS and
/// used for one thing: pausing the ambient trailer once it has scrolled away. An
/// `@Observable` held by reference so the write lands in `MediaItemHeroView` alone and
/// never re-runs this page's body. tvOS does not use it: there the artwork is the stack's
/// backdrop and never scrolls away, so there is no page-wide state to keep.
@Observable
final class MediaItemHeroPhase {
  var isHeroOnScreen = true
  /// What became of the backdrop candidates, keyed by them (`MediaItemHeroView`).
  var backdropOutcome: (key: String, loaded: Bool)?
  /// The candidates that failed only for now, whose place the hero keeps.
  var heldBackdropKey: String?
  /// What became of the blurred poster behind a poster hero, keyed by its URL.
  var washOutcome: (key: String, loaded: Bool)?
  /// What the shared title slot drew, and the logo language it got.
  var titleLogoMark: TitleLogoMark = .empty
  var deliveredLogoLanguage: WorkerArtworkLanguageTag?
  /// How far the window's bars (toolbar, status bar) reach down over the hero. The page
  /// ignores the top safe area so the picture runs under them; the hero's title must not.
  var topChromeInset: CGFloat = 0
  /// iOS: where the page's safe area ends at the bottom, in the window — the
  /// top of the floating tab bar. The hero compares its own bottom edge with it.
  var bottomChromeEdge: CGFloat = .infinity
  /// iOS: the hero's picture runs on under the floating tab bar (a phone on its
  /// side, before the page has scrolled). The tab bar goes dark over it, so its selected
  /// tab is white rather than the monochrome tint's black (Sasha, 2026-12-17,
  /// `TabBarTintOverPicture`). Written by
  /// the hero once per crossing.
  var isHeroUnderTabBar = false
  /// iOS: the hero puts the title's logo in the bar's middle itself (a landscape trial
  /// hero, `PhoneLandscapeHeroVariant.logoInBar`); the page's own principal item steps aside.
  var heroOwnsPrincipal = false
  /// iPhone: Download stands in the hero's row, left of Play (a poster hero with no
  /// Trailer), so the bar leaves it out (`HeroDownloadToolbarItem`). Written by the hero
  /// once per change.
  var downloadInRow = false
  /// The hero has a picture behind its chrome (it loaded), so the toolbar over it goes
  /// dark. Written by the hero once per change.
  var showsPicture = false
  /// Mac: the hero has gone up under the window toolbar, which then names the title,
  /// as Apple Music's artist page does. Written by the hero once per crossing.
  var isHeroPastToolbar = false
#if os(macOS)
  /// The toolbar has no glass of the kind `MacDarkToolbarGlass` darkens: it stays the
  /// system's, and so do the glyphs on it.
  var toolbarGlassStaysSystem = false
  /// The toolbar's buttons stand on dark glass: over the dark page's rows by the system's
  /// own choice, over the picture by `MacDarkToolbarGlass`.
  var isToolbarGlassDark: Bool {
    isHeroPastToolbar ? TitlePageBackdropPreference.isBlurred
      : !toolbarGlassStaysSystem && (TitlePageBackdropPreference.isBlurred || showsPicture)
  }
#endif
  /// The details payload has been on screen for at least one update: from then on the
  /// hero morphs what changes (caption, facts line, button row). The update that brings
  /// the payload snaps — morphing the card's hero into the title's drew both facts lines
  /// and both button rows over each other (2026-11-30). Set by the model.
  var detailsSettled = false
}

struct MediaItemView: View {
#if DEBUG && !os(tvOS)
  @MainActor private static var debugOpenedRatings = false
  @MainActor private static var debugPlayedFilmix = false
#endif

  @Environment(ErrorHandler.self) var errorHandler
  @Environment(NavigationState.self) var navigationState
#if os(macOS)
  @Environment(\.openWindow) private var openWindowForSoap4me
#endif
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) private var appContext
  /// The Change Images sheet, while open.
  @State private var imagePickerTarget: TitleImagePickerTarget?
  /// The Title IDs form, while open.
  /// «Оценить» was pressed: what for.
  @State private var ratingTarget: RatingTarget?
  /// The viewer's server gave no stream, and another player here can open its file.
  @State private var serverFailure: ServerPlayFailure?
  @State private var idsTarget: TitleImagePickerTarget?
  /// The title's trailers and the hand choice, for the admin «Trailer ›» menu.
  @State private var trailerOptions: TrailerOptions?
  /// Bumped after a trailer was chosen: the hero asks the worker again.
  @State private var trailerRevision = 0
  /// A series' Download: the seasons → episodes sheet (`DownloadEpisodesSheet`).
  @State private var showsDownloadSheet = false
  /// The downloaded film's circle in the iPhone hero was pressed: delete it?
  @State private var confirmsDownloadDeletion = false
  /// «Новая папка» from the «…» menu's «Добавить в папку…».
  @State private var showsNewFolderPrompt = false
  @State private var newFolderName = ""
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  /// iPhone: the hero is a centred column with Play and Trailer alone; Bookmarks, the
  /// bell and Download are in the navigation bar and Mark as Watched in «…» (Sasha,
  /// 2026-11-10). The hero reads the same size class (`phoneHeroGrows`).
  private var barCarriesActions: Bool { horizontalSizeClass == .compact }
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  /// Download is in the bar on every iPhone, on its side too: a Pro Max in landscape is
  /// regular width and gets the iPad's row, where Download wrapped onto a line of its own
  /// under Play (Sasha, 2026-12-09).
  ///
  /// iPad too since 2026-12-13 (Sasha picked «наверх, как на iPhone»): the bell and
  /// Download sit in the bar beside «…» on every iPhone and iPad, not in the hero's row.
  private var barCarriesDownload: Bool { true }
#endif
  /// The hero leaves Download out when the bar has it (iPhone only).
  private var heroDownloadInBar: Bool {
#if os(iOS) || os(visionOS)
    barCarriesDownload
#else
    false
#endif
  }
  @State private var modelStorage: LazyModel<MediaItemModel>
  private var itemModel: MediaItemModel { modelStorage.value }
  /// Shared with the hero (Up → fullscreen, the ambient preview behind the artwork).
  private var trailer: TrailerPreviewModel { itemModel.trailer }
  @Environment(\.openURL) private var openURL
  /// Set by the hero's «+ ещё N»: the versions rail parks on, and focus lands on, the
  /// first version that had no pill.
  @State private var versionsEntry: Int?
  /// Bound by the hero's controls and read by nothing in this body. `.defaultFocus`
  /// takes the binding, not the value, so hero focus moves re-render the hero alone.
  @FocusState private var focus: MediaItemFocusTarget?
  /// A section the page is asked to scroll to: «Где смотреть», from the magnifying glass
  /// on an episode kino.pub does not have. Cleared once the scroll has run.
  @State private var scrollRequest: String?
#if os(tvOS)
  /// «+ ещё N» asks the page to put focus on the versions rail.
  @State private var focusRequest: TVPageFocusRequest?
#endif
#if !os(tvOS)
  /// An aired episode's magnifying glass pressed: «Где смотреть» opens (`WhereToWatchPopup`).
  @State private var episodeWhereToWatchRequest = false
#endif
  /// The episode whose magnifying glass opened «Где смотреть» (TMDB / TVmaze numbering).
  @State private var whereToWatchEpisode: EpisodeNumbers?
#if !os(tvOS)
  /// Its sources, asked live as the popup opens (the rows of «Выберите версию»). `@State`,
  /// not observed: only the popup's list draws it (`VersionSourceList` observes it), and
  /// observed here every answer rebuilt the page and its hero.
  @State private var episodeSourcesFeed = VersionPickerFeed()
#endif
  /// The page's visible height (non-tvOS).
  @State private var pageHeight: CGFloat = 0
#if os(iOS)
  @State private var pageBottomInset: CGFloat = 0
#endif
#if os(macOS)
  /// The toolbar's «…» gets its links, Filmix, image and folder items once the page has
  /// settled. AppKit builds a toolbar menu's items together with the window's toolbar
  /// (`updateMenuFormRepresentation`), so a full menu was ~half of the longest stall of
  /// every open (sum of longest stalls over 5 opens 1.9 s → 1.0 s without them; filled
  /// 1.5 s later it is one 50–110 ms stall instead; `-PIRATICPerfWalk`, 2026-12-09).
  /// The watched marks and Remove from Recently Watched are there from the start.
  @State private var overflowMenuFilled = false
  private var fillsOverflowMenu: Bool { overflowMenuFilled }
#else
  private var fillsOverflowMenu: Bool { true }
#endif
#if os(tvOS)
  // Only Menu on tvOS uses it. Its value changes as a page is pushed, and reading it
  // elsewhere rebuilt the page and its hero twice per opening for nothing (2026-12-24).
  @Environment(\.dismiss) private var dismiss
#endif
#if os(macOS)
  /// `.key` when this page's window is the key window again — back from the player
  /// window (paused, still open) or from another app.
  @Environment(\.controlActiveState) private var controlActiveState
#endif
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""
#if os(tvOS)
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var tvColorBackdrop = ArtworkColorBackdropPreference.isOn
  @AppStorage(TitlePageBackdropPreference.storageKey)
  private var tvBackdropChosen = TitlePageBackdropPreference.isChosen
#endif
  /// Owns folder state + context-menu wiring for the related-item rows (Similar /
  /// More from Director / More with Actor) as ONE coordinator shared across all of
  /// them — see `MediaItemRelatedRowsSection`. Previously each of those three
  /// shelves created and bound its own `MediaCardMenuCoordinator` independently.
  @StateObject private var relatedRowsMenu = MediaCardMenuCoordinator()
  private let openingBackdropURLs: [URL]
  /// Opened from the Home banner, whose logo was just on screen: the hero shows it as
  /// it is, without the blur-in a card opening gets (Sasha, 2026-12-01).
  private var fromBanner: Bool { bannerItemID != nil }
  /// The banner's own id for the title: a signed-out page may stand on another.
  private let bannerItemID: Int?

  init(openingBackdropURLs: [URL] = [], bannerItemID: Int? = nil,
       model: @autoclosure @escaping () -> MediaItemModel) {
    self.openingBackdropURLs = openingBackdropURLs
    self.bannerItemID = bannerItemID
    _modelStorage = State(wrappedValue: LazyModel(model))
  }

  // The page's modifiers in three parts: one chain this long ran past the Swift 6.3
  // type checker's time limit (Xcode 26.6, CI and TestFlight).
  var body: some View {
    let _ = PerfCounters.bump("page.body")
    @Bindable var errorHandler = errorHandler
    let _ = itemModel.libraryRevision
    pageWithSheets
      // Ambient muted trailer behind the hero, behind `FeatureFlags.heroAmbientTrailerEnabled`
      // (the guard below is what keeps an off flag from building the player at all):
      // - iPhone / iPad: on by default (Sasha, 2026-11-29); `AmbientVideoPolicy` holds it
      //   for Low Power Mode, Auto-Play Video Previews off, Reduce Motion and Low Data /
      //   cellular.
      // - macOS: off by default — it hitched there.
      // - tvOS: on since 2026-12-16 (Sasha: «че где трейлеры автопроигрываемые на тв?»),
      //   drawn by the app's one backdrop over the picture, under its legibility shading
      //   (`PageBackdropStage.setVideo`, from the hero), paused while focus is below the
      //   hero. Muted: Apple TV has no speaker button on the hero.
      // TVOE's HLS first (Sasha, 2026-12-02), kino.pub's own trailer when TVOE has none
      // (`HeroTrailerSource`).
      .task(id: itemModel.pageContentReady ? "\(itemModel.mediaItemId)-\(trailerRevision)" : nil) {
        guard FeatureFlags.heroAmbientTrailerEnabled, itemModel.pageContentReady else { return }
        let item = itemModel.hero.mediaItem
        trailer.surface = .details
        trailer.displayTitle = item.title
        // Same title already playing on the Home banner: take the live player now,
        // skip the lead-in, no restart (Apple TV banner → Details).
        if trailer.adoptLiveIfPossible(itemID: item.id) { return }
        let start = ContinuousClock.now
#if os(iOS) || os(visionOS)
        // Autoplay held (Low Power, previews off, Low Data): no TVOE lookup for a preview
        // that may not play — wait for the hold to end, then resolve.
        if !AmbientVideoPolicy.shared.allowsAutoplay {
          for await allowed in AmbientVideoPolicy.shared.$allowsAutoplay.values where allowed { break }
          guard !Task.isCancelled else { return }
        }
#endif
        // A guest's TMDB-only page (stand-in id < 0) asks by its TMDB id.
        let resolved: HeroTrailerStream?
        if let external = ExternalTitle(itemID: item.id) {
          resolved = await HeroTrailerSource.stream(tmdbKey: external.tmdbKey, metadata: appContext.metadataService)
        } else {
          resolved = await HeroTrailerSource.stream(kinopubID: item.id, kinopubTrailer: item.trailerURL,
                                                    metadata: appContext.metadataService)
        }
        if let resolved, trailer.adoptLiveIfPossible(itemID: item.id, url: resolved.url) { return }
        try? await Task.sleep(until: start + .seconds(MediaItemHeroView.trailerLeadIn))
        guard let resolved, !Task.isCancelled else { return }
        if AmbientTrailerURL.isExpired(resolved.url) { return }
        trailer.start(url: resolved.url, itemID: item.id, hasSound: resolved.hasSound, resumeAt: resolved.startAt,
                      alternatives: resolved.alternatives)
      }
      .task(id: itemModel.pageContentReady ? "\(itemModel.mediaItemId)-\(trailerRevision)" : nil) {
        guard itemModel.pageContentReady else { return }
        await loadTrailerOptions()
      }
      // `trailer.setActive` lives on `MediaItemHeroView`'s own `onChange` — see
      // `MediaItemHeroPhase` — so this page never reads `heroPhase.isHeroOnScreen`.
      .onAppear {
        trailer.setSuspended(false)
      }
      .onDisappear {
        trailer.setSuspended(true)
      }
#if os(iOS) || os(visionOS)
      // SwiftUI's onDisappear comes only once a swipe Back has finished: the trailer
      // kept playing under the finger (Sasha, 2026-11-30). UIKit's appearance calls
      // come as the swipe starts, and again if it is called off.
      .background {
        AppearanceTransitionProbe(onWillAppear: { trailer.setSuspended(false) },
                                  onWillDisappear: { trailer.setSuspended(true) })
      }
#endif
      // A pick made on another device (or before the cached file): the hero asks again
      // with the title's new edit token (`CoverArtwork.syncWorkerEdits`).
      .onReceive(NotificationCenter.default.publisher(for: CoverArtwork.didRefreshTitle)) { notice in
        guard notice.object as? Int == itemModel.mediaItemId else { return }
        itemModel.refreshArtwork()
      }
      .serverFailureAlert($serverFailure)
      .handleError(state: $errorHandler.state)
      .hudToast(Binding(get: { itemModel.hero.hudToast }, set: { itemModel.hero.hudToast = $0 }))
      .overlay(alignment: .bottom) {
        MediaItemObservationHost(model: itemModel) {
          if let message = itemModel.resolver.lampacStatus {
            StatusToastView(systemImage: "play.tv", message: message)
              .padding().allowsHitTesting(false)
          }
        }
      }
      .bookmarkAddedBanner(Binding(get: { itemModel.hero.bookmarkBanner },
                                   set: { itemModel.hero.bookmarkBanner = $0 })) { errorHandler.setError($0) }
      .modifier(VoteChoicePresentation(
        isPresented: Binding(get: { itemModel.hero.showsVoteChoice },
                             set: { itemModel.hero.showsVoteChoice = $0 }),
        isLocked: Binding(get: { itemModel.hero.showsVoteLockedNotice },
                          set: { itemModel.hero.showsVoteLockedNotice = $0 }),
        onVote: { itemModel.vote(up: $0) }))
      .alert("MediaItem_VoteChoice".localized,
             isPresented: Binding(get: { itemModel.hero.showsVoteConfirm },
                                  set: { itemModel.hero.showsVoteConfirm = $0 })) {
        Button(itemModel.hero.pendingVoteUp ? "Like".localized : "Dislike".localized) {
          itemModel.confirmPendingVote()
        }
        Button("Cancel".localized, role: .cancel) {}
      } message: {
        Text("MediaItem_VoteLocked".localized)
      }
#if !os(tvOS)
      .downloadPrompts(itemModel)
#endif
#if os(iOS) || os(visionOS)
      .modifier(DeleteDownloadAlert(isPresented: $confirmsDownloadDeletion,
                                    title: itemModel.hero.mediaItem.displayTitle,
                                    onDelete: { itemModel.deleteCurrentDownload() }))
#endif
  }

  private func ratingSheet(_ target: RatingTarget) -> some View {
    RatingSheet(target: target,
                saved: UserRatingStore.shared.score(itemID: target.itemID, season: target.season, episode: target.episode),
                onSubmit: { itemModel.submitRating(target, score: $0, watched: $1) },
                onRemove: { itemModel.removeRating(target) })
  }

  /// `body`'s first part: the page, its background, safe area and bars.
  private var pageScaffold: some View {
    details
#if !os(tvOS)
      // Over the blurred picture the page is dark, as everything drawn over a title's
      // picture is (`TitlePageBackdropPreference`).
      .modifier(ForcedDarkScheme(isOn: usesBlurredBackdrop))
      // …and its secondary lines (trailer dates, vote counts) look as the hero's
      // «1ч 48 мин» does (Sasha, 2026-12-06).
      .environment(\.secondaryLabelsOverArt, usesBlurredBackdrop)
#endif
      .background(pageBackground)
#if os(iOS)
      // A view, not a colour: at the end of the zoom (iPad in landscape, iOS 27.3) the system
      // dropped the page's picture for up to half a second and showed the zoom's own
      // backing, white in light. With the colour form the same frames went black; with a
      // view here the picture stays (`docs/engineering/adapters.md`, HeroFlight).
      // The placement does not exist on visionOS.
      .containerBackground(for: .navigation) { usesBlurredBackdrop ? Color.black : Color.Piratic.background }
#endif
      // Siri and Apple Intelligence see which title is on screen; Siri Suggestions learn
      // which pages the viewer returns to.
      .titleUserActivity(itemID: itemModel.mediaItemId, name: itemModel.hero.mediaItem.displayTitle)
#if os(tvOS)
      // Behind the page, not in it: the stack's one backdrop shows this title's
      // picture while the hero and the sections scroll over it.
      .pageBackdrop(tvBackdrop)
#endif
      .overlay {
        // Full-page error only when there is nothing to paint. Under a hero drawn from
        // the card the failure sits where the details would be (`detailsFailure`).
        if itemModel.hero.loadFailed && !paintsPage {
          UnavailableView(loadError: itemModel.hero.loadError, isRetrying: itemModel.hero.isRetrying,
                          onRetry: { itemModel.retry() },
                          onSignIn: { authState.requestReauthentication(reason: "title details") })
#if !os(tvOS)
            // Over the blurred picture, as the page itself: its dark text sat unreadable on
            // a light backdrop (Sasha, 2026-12-13).
            .modifier(ForcedDarkScheme(isOn: usesBlurredBackdrop))
#endif
        } else if !itemModel.hero.itemLoaded && !itemModel.hasPaintedItem {
#if !os(tvOS)
          // Black on the black page in the light theme otherwise.
          LoadingIndicatorView(delay: .milliseconds(700), isOverDark: usesBlurredBackdrop)
#endif
        }
      }
      // Top only: on macOS, ignoring horizontal safe area draws under the sidebar and
      // the first episode/poster gets clipped. tvOS/iOS still bleed the hero edge-to-edge.
#if os(macOS)
      .ignoresSafeArea(edges: .top)
      // The synopsis popup as the TV app's panel over the page: the page stays live, a
      // click outside closes it (Sasha, 2026-10-30).
      .hostsInfoPopups()
#elseif os(iOS) || os(visionOS)
      // Edge to edge: the picture runs under the iPad's open sidebar and past the
      // iPhone's notch, the words and the first cards keep clear of both by the page
      // margins measured here (`PageMargins`, Sasha 2026-11-16). Ignoring only the
      // vertical safe area kept the words clear but left them flush against the sidebar,
      // 20 pt where the same page has 40 without it.
      // Not the bottom: the scroll still runs under the tab bar, but it ends above it.
      // Ignoring it too left the scroll no bottom inset, and the footer stayed under the
      // floating tab bar for good (Sasha, 2026-11-29).
      .ignoresSafeArea(edges: [.top, .horizontal])
      .providesPageMargins()
#else
      .ignoresSafeArea()
#endif
#if !os(tvOS)
      // Measured on the full-window frame, which overlaps the bars by exactly this much.
      // Written into `heroPhase`, so only the hero re-reads it.
      .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.top }) { inset in
        itemModel.heroPhase.topChromeInset = inset
      }
#endif
#if os(iOS)
      // The bottom safe area is not ignored, so this frame ends where the tab bar begins.
      .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .global).maxY }) { edge in
        itemModel.heroPhase.bottomChromeEdge = edge
      }
#endif
      // Tabs stay visible over the detail page for now (2026-08-09): the hide-on-enter
      // here plus the system's own tab-bar minimize timing was reading as "tabs fade in
      // and out in random places." Revisit properly later; until then, always-on beats
      // unpredictable. See `docs/archive/plans/detail-page-choreography.md`.
      // No navigation bar on this page, on either platform: the artwork runs to the
      // top edge and the title is already spelled out in 100pt over it. What stays is
      // the toolbar itself — Back and the overflow float over the picture.
#if os(iOS) || os(visionOS)
      // One back control. Otherwise the bar draws the chevron and the previous
      // screen's name as two pills over the picture.
      .toolbarRole(.editor)
      // Bare over the picture — no title, no edge effect, no bar — and the system's own
      // bar with the title once the hero has gone under it, as on Mac.
      .modifier(PhoneTitlePageBar(phase: itemModel.heroPhase,
                                  title: itemModel.hero.mediaItem.displayTitle,
                                  forcesDark: usesBlurredBackdrop))
#endif
#if os(macOS)
      // No title over the hero — it spells the name out itself; once the hero has gone
      // under the toolbar, the toolbar takes the name (and the original one under it).
      .modifier(MacTitlePageToolbar(phase: itemModel.heroPhase,
                                    itemID: itemModel.hero.mediaItem.id,
                                    title: itemModel.hero.mediaItem.displayTitle,
                                    subtitle: macToolbarSubtitle))
#endif
#if os(iOS) || os(visionOS) || os(macOS)
      .toolbar {
#if os(macOS)
        // At the trailing edge, as the TV app's title page has its actions, not beside
        // Back where the split view puts a primary action.
        ToolbarSpacer(.flexible)
#endif
        // A title kino.pub does not have has no library to follow it in or mark it with: its
        // «…» only goes to the title's pages elsewhere (Sasha, 2026-11-30).
        if itemModel.isExternal {
          // A series is followed on the device, no account (Sasha, 2026-12-18): the bell
          // stands where a kino.pub series has it, beside «…». A TMDB page knows from its
          // id that it is a series, so the item is there from the first frame.
#if os(macOS)
          ToolbarItemGroup(placement: .primaryAction) {
            followToolbarButton
            externalOverflowMenu
          }
#else
          if showsToolbarBell {
            ToolbarItem(placement: .primaryAction) {
              bellToolbarButton
            }
          }
          // Once a source is known to have the title: a bar item that starts empty stays empty.
          if barCarriesDownload, itemModel.downloadPhase != nil {
            HeroDownloadToolbarItem(phase: itemModel.heroPhase) { downloadToolbarButton }
          }
          ToolbarItem(placement: .primaryAction) {
            externalOverflowMenu
          }
#endif
        } else {
#if os(macOS)
        ToolbarItemGroup(placement: .primaryAction) {
          // One glass group, the way Notes pairs Share with its «…»: the bell and More,
          // as the iPhone's bar has them; Bookmarks are in the hero's row on both
          // (Sasha, 2026-11-23: the Mac had them the other way round).
          followToolbarButton
          overflowMenu
        }
#else
        // iPhone: the bell and Download beside «…», in one glass group the way Podcasts
        // and the TV app have them (Sasha, 2026-12-06: Download was only inside «…»);
        // Bookmarks are in the hero's row as on the Home banner.
        //
        // The same items from the first frame to the last: a bar whose set of items
        // changes hands UIKit new buttons and closes an open «…» — the bell leaving when
        // TMDB made Follow the hero's lead closed it under the finger (Sasha, 2026-12-13;
        // `DetailOverflowMenuUITests`). The bell is hidden in place instead, and a
        // label or glyph changing inside an item leaves the menu open.
        //
        // `ToolbarContent.hidden(_:)` is in the iOS 27 SDK only (Xcode 27, Swift 6.4); the
        // Xcode 26.6 builds (CI, TestFlight) add and drop the bell as before #449.
#if compiler(>=6.4)
        ToolbarItem(placement: .primaryAction) {
          bellToolbarButton
        }
        .hidden(!showsToolbarBell)
#else
        if showsToolbarBell {
          ToolbarItem(placement: .primaryAction) {
            bellToolbarButton
          }
        }
#endif
        if barCarriesDownload {
          HeroDownloadToolbarItem(phase: itemModel.heroPhase) { downloadToolbarButton }
        }
        ToolbarItem(placement: .primaryAction) {
          overflowMenu
        }
#endif
        }
      }
#endif
#if os(iOS) || os(visionOS) || os(macOS)
      .newBookmarkFolderPrompt(isPresented: $showsNewFolderPrompt, name: $newFolderName) {
        itemModel.createFolderAndAdd(named: $0)
      }
#endif
#if os(iOS) || os(visionOS)
      // Before the page's own group, so it sits to the left of the bell and «…».
      .modifier(HeroTrailerToolbar(trailer: trailer, phase: itemModel.heroPhase,
                                   showsSound: !barCarriesActions))
#elseif os(macOS)
      .modifier(HeroTrailerToolbar(trailer: trailer, phase: itemModel.heroPhase, showsSound: true))
#endif
  }

  /// `body`'s second part: sheets, loading and the page's appear/disappear work.
  private var pageWithSheets: some View {
    pageScaffold
      .sheet(item: $imagePickerTarget) { target in
        TitleImagePickerSheet(target: target,
                              images: appContext.metadataService.images,
                              onSaved: { await itemModel.resetLocalCache() },
                              initialKind: TitleImagePickerSheet.launchKind ?? .logo)
      }
#if !os(tvOS)
      .sheet(isPresented: $showsDownloadSheet) {
        DownloadEpisodesSheet(model: itemModel,
                              initialSeason: itemModel.hero.mediaItem.primaryEpisode?.0.number)
      }
#endif
      .sheet(item: $ratingTarget) { ratingSheet($0) }
      .sheet(item: $idsTarget) { target in
        TitleIDsSheet(target: target,
                      images: appContext.metadataService.images,
                      knownIDs: knownTitleIDs,
                      knownKind: (itemModel.external?.isSeries ?? itemModel.hero.mediaItem.isSeries) ? "show" : "movie",
                      findCandidates: { await itemModel.titleIDCandidates() },
                      onSaved: { await itemModel.resetLocalCache() })
      }
#if DEBUG
      // `-PIRATICOpenItem <id> -PIRATICOpenImagePicker logo|backdrop|ids`: screenshots of
      // the Change Images sheet with the live worker catalog, or of the Title IDs form.
      .onChange(of: itemModel.hero.itemLoaded, initial: true) { _, loaded in
        guard loaded, imagePickerTarget == nil, idsTarget == nil, ratingTarget == nil else { return }
        // `-PIRATICOpenRating title` (`season`, `episode`: the rail's own): its screenshots.
        if UserDefaults.standard.string(forKey: "PIRATICOpenRating") == "title" { rateAction?() }
        // `-PIRATICOpenDownloadSheet YES`: a series' Download sheet, for its screenshots.
        if UserDefaults.standard.bool(forKey: "PIRATICOpenDownloadSheet") {
          downloadPressed()
        } else if UserDefaults.standard.string(forKey: "PIRATICOpenImagePicker") == "ids" {
          imageAdminActions?.onEditIDs()
        } else if TitleImagePickerSheet.launchKind != nil {
          imageAdminActions?.onChangeImages()
        }
      }
#endif
      .task {
        // A model kept for this route (`MediaItemModelCache`) is already loaded: the page
        // comes back as it was instead of fetching again from nothing.
        guard !itemModel.hero.itemLoaded else { return }
        itemModel.fetchData()
      }
      // Back from the player: the page never unmounted, so repaint the rail and the hero
      // from what the player just wrote locally. No-op until the payload has loaded.
      .onAppear {
        itemModel.repaintFromLocalProgress()
        // Navigation already began `page.title`. End on first paint. A
        // re-appear (back from the player) with no open interval is a no-op —
        // it must not stash a leftover that would swallow the next push.
        if itemModel.hasPaintedItem {
          PerfSignpost.endTitleOpen(reason: "painted", id: "\(itemModel.mediaItemId)")
        } else {
          PerfSignpost.beginTitleOpen(id: "\(itemModel.mediaItemId)")
        }
      }
#if os(macOS)
      // The page sits beside the player window and never re-appears; focusing its window
      // is the return. Repaints from local progress only — no request, no-op if unchanged.
      .onChange(of: controlActiveState) { _, state in
        if state == .key { itemModel.repaintFromLocalProgress() }
      }
#endif
      .onChange(of: itemModel.hasPaintedItem) { _, painted in
        if painted {
          PerfSignpost.endTitleOpen(reason: "painted", id: "\(itemModel.mediaItemId)")
        }
      }
      .onDisappear {
        PerfSignpost.cancelTitleOpen(id: "\(itemModel.mediaItemId)")
      }
#if DEBUG && !os(tvOS)
      // `-PIRATICOpenRatings viewers|critics|all` (with `-PIRATICOpenTMDB …` or
      // `-PIRATICOpenItem …`): the ratings page opens by itself once the scores are in,
      // for screenshots without a tap.
      .task {
        guard !Self.debugOpenedRatings,
              let raw = UserDefaults.standard.string(forKey: "PIRATICOpenRatings"),
              let tab = RatingsTab(rawValue: raw) else { return }
        Self.debugOpenedRatings = true
        try? await Task.sleep(for: .seconds(6))
        navigationState.push(.ratingsAndReviews(itemModel.ratingsPayload(tab: tab)))
      }
      // `-PIRATICOpenEpisodeScores YES`, likewise: «Оценки серий».
      .task {
        guard UserDefaults.standard.bool(forKey: "PIRATICOpenEpisodeScores"), !Self.debugOpenedRatings else { return }
        Self.debugOpenedRatings = true
        try? await Task.sleep(for: .seconds(6))
        if let scores = itemModel.episodeScores { navigationState.push(.episodeScores(scores)) }
      }
      // `-PIRATICPlayFilmix YES` (with `-PIRATICOpenTMDB …`): Filmix's copy plays by itself
      // once found. It needs no account, so another source's subtitles can be checked signed out.
      .task(id: itemModel.resolver.filmixPost?.id) {
        guard UserDefaults.standard.bool(forKey: "PIRATICPlayFilmix"), !Self.debugPlayedFilmix,
              itemModel.resolver.filmixPost != nil, !itemModel.hero.mediaItem.isSeries else { return }
        Self.debugPlayedFilmix = true
        guard let video = await itemModel.resolver.filmixPlay(translation: nil).video else { return }
        showExternalPlayer(video)
      }
      // `-PIRATICPlayServer YES`, likewise: the copy on the viewer's own server, with the log
      // naming what came of it (`jellyfin`, `plex`, `emby`: that server's).
      // `fail`: the alert of a file the server could not convert. `dead`: the player on a link that
      // never opens, or on `-PIRATICFixtureSourceStream` (a slow server of one's own).
      .task(id: itemModel.resolver.serverTitles.map(\.source.id)) {
        guard let mode = UserDefaults.standard.string(forKey: "PIRATICPlayServer"), !Self.debugPlayedFilmix,
              let kind = (itemModel.resolver.serverTitles.first { $0.source.kind.rawValue == mode }
                          ?? itemModel.resolver.serverTitles.first)?.source.kind,
              TVSource.Kind(rawValue: mode).map({ $0 == kind }) ?? true else { return }
        Self.debugPlayedFilmix = true
        if mode == "fail", let url = URL(string: "https://server.example/file.mkv") {
          playResolved(.serverFailed(ServerPlayFailure(source: kind.title, reason: .conversionFailed(500),
                                                       file: .init(url: url, format: "MKV, H.264"))))
        } else if mode == "dead", let dead = URL(string: "https://127.0.0.1:9/dead.m3u8") {
          let url = DebugLaunch.fixtureSourceStream ?? dead
          showExternalPlayer(ExternalVideo(titleID: itemModel.mediaItemId, titleName: kind.title, name: kind.title,
                                           streamURL: url, userAgent: nil, sourceKey: "dead", content: .title(season: nil, episode: nil),
                                           session: ExternalVideo.Session { _, _, _ in }))
        } else {
          // Its own task: the next server found restarts this one.
          Task { playResolved(await resolveFromServer(.server(kind))) }
        }
      }
#endif
      // A Plex or Jellyfin server connected while the page is open: ask it now.
      .onChange(of: TVSourceStore.shared.servers.map(\.id)) { itemModel.resolver.serversChanged() }
      .task {
        relatedRowsMenu.bind(errorHandler: errorHandler)
        await relatedRowsMenu.refreshFolders()
      }
      // The player's failure alert offers this page's other sources (`PlaybackAlternatives`).
      .task(id: itemModel.hero.mediaItem.id) {
        SubtitlePool.shared.attach(itemModel.resolver)
        PlaybackAlternatives.shared.register(titleID: itemModel.hero.mediaItem.id) { failed in
          playbackAlternatives(for: failed)
        }
        PlaybackAlternatives.shared.registerContinuation(titleID: itemModel.hero.mediaItem.id) { finished in
          await nextEpisodeFromRememberedSource(after: finished)
        }
        PlaybackAlternatives.shared.registerSeries(titleID: itemModel.hero.mediaItem.id, .init(title: itemModel) {
          await episodeFromSource(of: $0, season: $1, episode: $2)
        })
      }
      .mediaCardNewFolderAlert(relatedRowsMenu)
  }

  /// The ids this page already has, for the Title IDs form: kino.pub's IMDb and
  /// Kinopoisk, and the TMDB id the metadata came with.
  private var knownTitleIDs: [String: String] {
    let item = itemModel.hero.mediaItem
    var ids: [String: String] = [:]
    if let imdb = item.imdb, imdb > 0 { ids["imdb"] = TMDBIDFormatter.imdbString(from: imdb) }
    if let kinopoisk = item.kinopoisk, kinopoisk > 0 { ids["kinopoisk"] = String(kinopoisk) }
    if let tmdb = itemModel.hero.externalMetadata.tmdbId {
      ids["tmdb"] = "\(item.isSeries ? "tv" : "movie")/\(tmdb)"
    }
    let metadata = itemModel.hero.externalMetadata
    if let myShows = metadata.myShowsID { ids["myshows"] = String(myShows) }
    if let mal = metadata.malID { ids["mal"] = String(mal) }
    if let wikidata = metadata.wikidataID, !wikidata.isEmpty { ids["wikidata"] = wikidata }
    if let tvmaze = metadata.tvmaze?.id { ids["tvmaze"] = String(tvmaze) }
    if let plex = metadata.plexID, !plex.isEmpty { ids["plex"] = plex }
    if let plexSlug = metadata.plexSlug, !plexSlug.isEmpty { ids["plex_slug"] = plexSlug }
    if let trakt = metadata.traktID, trakt > 0 { ids["trakt"] = String(trakt) }
    if let traktSlug = metadata.traktSlug, !traktSlug.isEmpty { ids["trakt_slug"] = traktSlug }
    // Must and Yandex ids the page's own asks found, before the worker has them in D1.
    if let must = metadata.mustID { ids["must"] = String(must) }
    if let yandex = metadata.yandexObjectID, !yandex.isEmpty { ids["yandex"] = yandex }
    // Simkl and WeTrakr are matched by the title's own ids: their page is this title's.
    for rating in metadata.externalRatings where rating.kind == .simkl || rating.kind == .wetrakr {
      guard let url = rating.url, let found = ServiceCatalog.shared.parse(url.absoluteString) else { continue }
      ids[found.source] = found.value
    }
    // What only the Wikidata item knows (a film's TheTVDB id comes from nowhere else).
    return ids.merging(metadata.wikidataExternalIDs) { known, _ in known }
  }

  /// Change Images and the worker's maintenance actions, for an admin with a token.
  private var imageAdminActions: TitleImageAdminActions? {
    guard paintsPage else { return nil }
    let item = itemModel.hero.mediaItem
    let target = TitleImagePickerTarget(kinopubID: item.id, imdb: item.imdb,
                                        title: item.displayTitle, kinopoisk: item.kinopoisk)
    return TitleImageAdminActions.make(
      target: target,
      kinopoisk: item.kinopoisk,
      images: appContext.metadataService.images,
      onChangeImages: { imagePickerTarget = target },
      onEditIDs: { idsTarget = target },
      onArtworkChanged: { await itemModel.resetLocalCache() },
      report: { itemModel.hero.hudToast = $0 },
      trailers: trailerOptions,
      onTrailerChanged: { await trailerChosen() }
    )
  }

  /// The admin menu's trailers: the same answer the hero's own ask keeps (one request).
  private func loadTrailerOptions() async {
    guard WorkerImageAdminTokenStore.isConfigured, let client = appContext.metadataService.tvoeTrailers else { return }
    let id = itemModel.mediaItemId
    let options = if let external = ExternalTitle(itemID: id) {
      await client.trailerOptions(tmdb: external.tmdbKey)
    } else {
      await client.trailerOptions(kinopub: id)
    }
    guard !Task.isCancelled, id == itemModel.mediaItemId else { return }
    trailerOptions = options
    // The same list as «Трейлеры и видео»: without repeats and what does not open here.
    guard let options else { return }
    let chosen: URL? = if case .trailer(let url, _) = options.choice { url } else { nil }
    let listed = await TitleTrailerStreams.listed(options.all, keeping: chosen)
    guard !Task.isCancelled, id == itemModel.mediaItemId, listed.contains(where: \.hasSound) else { return }
    trailerOptions = TrailerOptions(play: options.play, all: listed, choice: options.choice)
  }

  /// A trailer was chosen in «Trailer ›»: forget the kept answer, drop the playing one, ask again.
  private func trailerChosen() async {
    let id = itemModel.mediaItemId
    await appContext.metadataService.tvoeTrailers?.forgetTrailers(
      kinopub: id > 0 ? id : nil, tmdb: ExternalTitle(itemID: id)?.tmdbKey)
    trailer.stop()
    trailerRevision += 1
  }

  /// «Оценить» of the film or the whole series. Nil: not out yet, or a series whose
  /// episodes, which its watched mark needs, have not come yet.
  private var rateAction: (() -> Void)? {
    guard !itemModel.hero.isUnreleased, itemModel.hero.itemLoaded || !itemModel.hero.mediaItem.isEpisodic else { return nil }
    return { ratingTarget = itemModel.titleRatingTarget }
  }

  private var ownScore: Int? { UserRatingStore.shared.score(itemID: itemModel.mediaItemId) }

#if !os(tvOS)
  @ViewBuilder
  private var rateMenuItem: some View {
    if let rateAction {
      Button(action: rateAction) { RateLabel(score: ownScore) }
    }
  }

  /// Mark as Watched, as items of More: the plain mark, and for a series the hero's
  /// per-episode and per-season choices beside it.
  @ViewBuilder
  private var watchedMenuItems: some View {
    // The marks need the details (a series' episode, a film's video): until they come
    // the rest of the menu works and this part waits.
    if !itemModel.hero.isWatched, itemModel.hero.itemLoaded {
      if let (season, episode) = itemModel.hero.mediaItem.primaryEpisode {
        // One «Отметить просмотр ›» opening the episode, the season and the rest, the way
        // Download is (Sasha, 2026-11-16); words from his menu glossary (2026-12-06): what
        // it is about is the subtitle, not the title.
        let episodeLabel = EpisodeText(season: season.number, number: episode.number).text(for: .contextMenu)
        Menu {
          Button {
            itemModel.toggleWatched()
          } label: {
            Label("Menu_ThisEpisode", systemImage: "checkmark")
            Text(verbatim: episodeLabel)
          }
          Button {
            itemModel.toggleWatched(season: season)
          } label: {
            Label(String(format: "Menu_WholeSeason".localized, season.number),
                  systemImage: "checkmark.circle")
          }
          Button {
            itemModel.markWatched(upTo: episode, in: season)
          } label: {
            Label("Menu_UpToHere", systemImage: "checkmark.circle")
            Text(verbatim: episodeLabel)
          }
          Button {
            itemModel.markAllEpisodesWatched()
          } label: {
            Label("Menu_EntireShow", systemImage: "checkmark.circle.fill")
          }
        } label: {
          Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark.circle")
        }
      } else {
        Button {
          itemModel.toggleWatched()
        } label: {
          Label("MediaAction_MarkWatchedMenu", systemImage: "checkmark.circle")
        }
      }
      Divider()
    }
  }

#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// The bell, for a series that can be followed — not while labelled Follow leads the
  /// hero's row (nothing left to play), where it would be said twice.
  @ViewBuilder
  private var followToolbarButton: some View {
    if showsToolbarBell {
      bellToolbarButton
    }
  }

  /// From the first frame: the listing names the type, and the library knows whether it
  /// is followed (Sasha, 2026-12-01: the bell came with the details and pushed «…» over).
  private var showsToolbarBell: Bool {
    let item = itemModel.hero.mediaItem
    return item.isEpisodic
      && !MediaItemHeroView.promotesFollow(mediaItem: item,
                                           awaitedEpisodeAirDate: itemModel.awaitedEpisodeAirDate,
                                           canFollow: true)
  }

  private var bellToolbarButton: some View {
    let _ = PerfCounters.bump("page.toolbar")
    return Button {
        itemModel.toggleWatchlist()
      } label: {
        Label(MediaActionCopy.followTitle(isFollowing: itemModel.hero.isInWatchlist),
              systemImage: itemModel.hero.isInWatchlist ? "bell.fill" : "bell")
      }
      .accessibilityIdentifier("piratic.title.bell")
#if os(macOS)
      .help(MediaActionCopy.followTitle(isFollowing: itemModel.hero.isInWatchlist))
#endif
  }

#endif

#if os(iOS) || os(visionOS)
  /// A series' «Download New Episodes» switch in «…»: Download itself is the bar's own
  /// button beside it (`downloadToolbarButton`), not said twice.
  @ViewBuilder
  private var downloadMenuItems: some View {
    if itemModel.downloadPhase != nil, itemModel.hero.mediaItem.isSeries,
       !(itemModel.hero.mediaItem.seasons ?? []).isEmpty {
      Toggle(isOn: AutoDownloads.shared.binding(for: itemModel.mediaItemId)) {
        Label("Download New Episodes", systemImage: "arrow.down.circle.dotted")
      }
      Divider()
    }
  }

  /// iPhone's Download in the bar, left of «…»: a series opens the seasons and episodes
  /// sheet, as the hero's Download does on iPad and the Mac; a film starts, pauses or
  /// continues, and once on the device offers to delete it. From the first frame, so the
  /// group does not grow under the finger when the details arrive.
  @ViewBuilder
  private var downloadToolbarButton: some View {
    if let phase = itemModel.downloadPhase {
      let isSeries = opensDownloadSheet
      if phase == .downloaded, !isSeries {
        Menu {
          Button(role: .destructive) {
            itemModel.deleteCurrentDownload()
          } label: {
            Label("Delete Download", systemImage: "trash")
          }
          .systemDestructiveTint()
        } label: {
          ToolbarDownloadLabel(phase: phase, mediaItem: itemModel.hero.mediaItem)
        }
      } else {
        Button {
          if isSeries {
            showsDownloadSheet = true
          } else if case .downloading = phase {
            itemModel.pauseCurrentDownload()  // pauses, or continues a paused one
          } else if phase != .preparing {
            itemModel.startCurrentDownload()
          }
        } label: {
          ToolbarDownloadLabel(phase: phase, mediaItem: itemModel.hero.mediaItem)
        }
        .contextMenu {
          if !isSeries, phase == .idle {
            DownloadFromMenu(model: itemModel) { itemModel.startCurrentDownload(from: $0) }
          }
        }
      }
    }
  }

#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// The page's secondary actions, in the one place a platform with a toolbar puts
  /// them. Same list the tvOS hero shows in its overflow circle.
  private var overflowMenu: some View {
    Menu { DeferredMenuContent {
      rateMenuItem
#if os(macOS)
      watchedMenuItems
      // The Mac's row has no «…» of its own either: the title's pages elsewhere — Кинопаб,
      // TMDB, IMDb and the rest — are here, as on the phone and on a title Кинопаб lacks.
      if fillsOverflowMenu {
        MediaItemTitleLinksMenu(model: itemModel)
      }
#elseif os(iOS) || os(visionOS)
      // iPad: the Mac's «…» — Mark as Watched here, Download in the hero's row (Sasha,
      // 2026-11-16: the menu differed). iPhone adds Download, its row has no room.
      watchedMenuItems
      if barCarriesDownload {
        downloadMenuItems
      }
#endif
#if os(iOS) || os(visionOS)
      // The phone's row has no «…» of its own: the title's pages elsewhere, kino.pub's
      // first, are here — from the first frame, the listing has the ids (Sasha, 2026-12-01).
      if barCarriesActions {
        MediaItemTitleLinksMenu(model: itemModel)
      }
#endif
      if fillsOverflowMenu {
        // No «Смотреть на Filmix» or «Смотреть через Lampac» in «…»: their sources are in
        // «Где смотреть» and «Выберите версию», each by name (Sasha 2026-12-22, 2026-12-23:
        // «а это тут нафига если кнопка смотреть и так должна искать?»).
        if let imageAdminActions {
          TitleImageAdminMenuItems(actions: imageAdminActions)
          Divider()
        }
      }
      MediaItemOverflowMenu(isSeries: itemModel.hero.mediaItem.isSeries,
                            isWatched: itemModel.hero.isWatched,
                            isBookmarked: itemModel.isBookmarked,
                            onWatchedToggle: { itemModel.toggleWatched() },
                            onClearFromContinueWatching: { itemModel.clearFromContinueWatching() },
                            onBrowseWatchlist: { Self.openWatchlist(navigationState) },
                            showsRemoveFromHistory: itemModel.isInWatchHistory)
      if !itemModel.isExternal, fillsOverflowMenu {
        addBookmarkToMenu
      }
      // The title's Piratic link (Sasha 2026-12-18: «делиться ссылками на пиратик апп»):
      // the app opens it on this page, a browser shows piratic.app's.
      if let link = piraticWebURL(itemID: itemModel.hero.mediaItem.id) {
        Divider()
        ShareLink(item: link, subject: Text(verbatim: itemModel.hero.mediaItem.title)) {
          Label("Menu_Share".localized, systemImage: "square.and.arrow.up")
        }
      }
    }} label: {
#if os(macOS)
      // A film has no bell beside it, so this «…» stands alone in its glass as the
      // external one does, and stayed black over the dark page beside white Back /
      // Forward (Sasha, 2026-12-10). Beside the bell the label is white either way.
      LoneMenuLabel(phase: itemModel.heroPhase) {
        Label("More", systemImage: "ellipsis")
      }
#else
      Label("More", systemImage: "ellipsis")
        .accessibilityIdentifier("piratic.title.more")
#endif
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("More")
    .task {
      guard !overflowMenuFilled else { return }
      try? await Task.sleep(for: .seconds(1.5))
      overflowMenuFilled = true
    }
#endif
    // Never greyed out while the details load: what it holds works from the card's copy,
    // and what needs the details waits for them inside (Sasha, 2026-12-01).
  }
#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// Safari's «Add Bookmark to…»: the folders the hero's Bookmarks no longer opens on a
  /// press (it adds to «Закладки» at once), checkmarked, then «Новая папка».
  private var addBookmarkToMenu: some View {
    Menu {
      Section {
        if itemModel.hero.folders.isEmpty {
          Text("No bookmark folders yet")
        } else {
          ForEach(itemModel.hero.folders, id: \.id) { folder in
            Toggle(isOn: Binding(
              get: { itemModel.hero.folderIDsContainingItem.contains(folder.id) },
              set: { _ in itemModel.toggleFolder(folder) }
            )) {
              Text(folder.title)
            }
          }
        }
      } header: {
        Text("Bookmarks")
      }
      Button {
        newFolderName = ""
        showsNewFolderPrompt = true
      } label: {
        Label("New Folder", systemImage: "folder.badge.plus")
      }
    } label: {
      Label("Add Bookmark to…", systemImage: "folder.badge.plus")
    }
  }
#endif

#if os(iOS) || os(visionOS) || os(macOS)
  /// «…» on a title kino.pub does not have: «Перейти в» — TMDB from the start, IMDb, Trakt,
  /// Кинопоиск and the rest as the sources name them.
  private var externalOverflowMenu: some View {
    Menu {
      rateMenuItem
      // A submenu like «Ещё», not a section: with every id of the title the list is long
      // (Sasha 2026-12-06).
      MediaItemExternalGoToMenu(model: itemModel)
      // Change Images, Title IDs and the worker's actions work by the page's stand-in id: the
      // worker keeps this title's picks by it (Sasha, 2026-12-04: «куда пропали кнопки сменить
      // изображение»). Nothing without an admin token.
      if let imageAdminActions {
        Divider()
        TitleImageAdminMenuItems(actions: imageAdminActions)
      }
    } label: {
#if os(macOS)
      LoneMenuLabel(phase: itemModel.heroPhase) {
        Label("More", systemImage: "ellipsis")
      }
#else
      Label("More", systemImage: "ellipsis")
#endif
    }
#if os(macOS)
    .menuIndicator(.hidden)
    .help("More")
#endif
  }

#endif

  /// TMDB's first trailer on the title page, for the hero's Trailer on a title kino.pub does
  /// not have (no kino.pub trailer to play there).
  private var externalTrailer: TrailerRef? {
    titlePageVideos.first { $0.type.caseInsensitiveCompare("Trailer") == .orderedSame } ?? titlePageVideos.first
  }

  /// The page draws from the card's copy of the title at once — the banner or the
  /// poster it was opened from already has the title, the plot, the logo and the
  /// backdrop at the same URLs — and fills in what only the details call knows (seasons,
  /// the episode on Play, the trailer) in place. It used to wait for that call behind a
  /// loader and then fade the whole page in (tvOS, Sasha 2026-11-05). iOS and macOS
  /// waited until 2026-11-08, and a failed details call left them an empty page.
  private var paintsPage: Bool {
    itemModel.hero.itemLoaded || itemModel.hasPaintedItem
  }

  @ViewBuilder
  private var details: some View {
    if paintsPage {
#if os(tvOS)
      tvDetailPage
#else
      scrollDetails
        .defaultFocus($focus, entryFocus, priority: .userInitiated)
#endif
    } else {
#if os(tvOS)
      // The failure is drawn over this (the overlay above); a spinner under it showed
      // through the error text.
      if itemModel.hero.loadFailed {
        Color.clear
      } else {
        LoadingIndicatorView(delay: .milliseconds(700))
      }
#else
      Color.clear
#endif
    }
  }

  private var entryFocus: MediaItemFocusTarget {
    .entry(promotesFollow: MediaItemHeroView.promotesFollow(
      mediaItem: itemModel.hero.mediaItem,
      awaitedEpisodeAirDate: itemModel.awaitedEpisodeAirDate,
      canFollow: true
    ))
  }

  /// One native vertical scroll: the hero and the sections below are one view and focus
  /// graph, and the focus engine scrolls it. The only scroll this page
  /// asks for itself is back to the top whenever a hero control takes focus: the hero's
  /// controls sit at its bottom edge, and left alone the engine nudges the page just far
  /// enough to frame whichever one was focused (the same drift Plozz corrects the same
  /// way). Below the hero there is nothing to correct and nothing is written.
  ///
  /// On tvOS the artwork is not in this scroll at all: it is the navigation stack's one
  /// backdrop (`pageBackdrop`), screen-sized and still at any depth. On iOS and macOS it
  /// is the hero's own `.background` and scrolls away with it. Either way the page keeps
  /// no fold state, no scroll target behaviour and no scroll-driven layer, which is what
  /// used to re-render every shelf on each hero↔section move.
#if os(tvOS)
  /// The title page is one `TVPage`: the hero and the rails are hosted sections, the
  /// rows under them are the same collection Home uses.
  private var tvDetailPage: some View {
    GeometryReader { geo in
      let heroHeight = (geo.size.height * MediaItemLayout.heroFraction).rounded()
      MediaItemTVPage(
        model: itemModel,
        cardMenu: relatedRowsMenu,
        heroHeight: heroHeight,
        hero: AnyView(tvHostedHero(height: heroHeight)),
        failure: itemModel.hero.loadFailed ? AnyView(detailsFailure) : nil,
        seasons: {
          guard let seasons = seasonsForDisplay, !seasons.isEmpty else { return nil }
          return AnyView(MediaItemObservationHost(model: itemModel) { seasonsRail(seasons) })
        }(),
        versions: itemModel.hero.mediaItem.playbackVariants.isEmpty ? nil : AnyView(versionsRail),
        trailers: trailerEntriesEmpty ? nil : AnyView(
          TrailersRailView(item: itemModel.hero.mediaItem,
                           videos: titlePageVideos,
                           linkProvider: itemModel.linkProvider,
                           stillURLs: trailerStillURLs,
                           showsChrome: true,
                           totalCount: itemModel.playback.titlePageVideosTotal,
                           pendingVideos: itemModel.titlePageVideosPending,
                           onCardShown: { [weak model = itemModel] index in model?.titlePageVideoShown(index) })
        ),
        fallbackInfo: FeatureFlags.tvDetailSections ? nil : AnyView(infoSections),
        focusRequest: focusRequest,
        playService: { offer in await playServiceInApp(offer) },
        kinoPubCopy: { kinoPubCopyPlay }
      )
      .modifier(EpisodeWhereToWatchTV(episode: $whereToWatchEpisode, model: itemModel,
                                      rows: { tvEpisodeRows($0, signIn: $1) }))
#if DEBUG
      .task { await debugOpenEpisodeWhereToWatch() }
#endif
    }
    .ignoresSafeArea()
  }

  private func tvHostedHero(height: CGFloat) -> some View {
    TVDetailHeroHost { focus in
      MediaItemObservationHost(model: itemModel) {
        detailHero(focus: focus, onFocusEntered: nil)
          .frame(height: height)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
#endif

#if !os(tvOS)
  private var scrollDetails: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical) {
        VStack(alignment: .leading, spacing: MediaItemLayout.pageSpacing) {
          MediaItemObservationHost(model: itemModel) {
            detailHero(focus: $focus, onFocusEntered: {
              withAnimation(.easeInOut(duration: 0.4)) {
                proxy.scrollTo(Self.heroAnchor, anchor: .top)
              }
            })
          }

          if itemModel.hero.loadFailed {
            detailsFailure
          }

          BelowHeroRows(builtAtOnce: itemModel.scrollMemory.y > 1) {
            MediaItemObservationHost(model: itemModel) {
              contentSections
            }
          }
        }
#if os(iOS)
        // The width the scroll view is offered, not its last size: `containerRelativeFrame`
        // read the scroll view as it was, so a page laid out once before the iPad's
        // sidebar inset was known (1376 pt) kept that width when offered 1096 beside the
        // sidebar. The page then overflowed the column by 280 pt, was centred on it, and
        // measured only half the sidebar as its margin (140 pt): the hero's words sat under
        // the sidebar and its scores ran off the right edge (Sasha, 2026-12-16).
        .modifier(ProposedWidth())
#endif
        .onChange(of: scrollRequest) { _, anchor in
          guard let anchor else { return }
          withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(anchor, anchor: .top) }
          scrollRequest = nil
        }
      }
      // Clear over the blurred picture, which then stays put behind the scrolling page.
      .background(usesBlurredBackdrop ? Color.clear : Color.Piratic.background)
      .coordinateSpace(name: MediaItemLayout.scrollSpace)
      // The window's height, for the hero's synopsis lines (`pageHeight`).
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded() }) { pageHeight = $0 }
#if os(iOS)
      // What the tab bar and the home indicator cover under it: a phone on its side
      // fills the screen with its hero and keeps the words above them.
      .onGeometryChange(for: CGFloat.self, of: { $0.safeAreaInsets.bottom.rounded() }) { pageBottomInset = $0 }
#endif
      // Where the page was, kept by its model: coming back to the section finds it
      // there (`MediaItemModelCache`).
      .environment(\.scrollMemory, itemModel.scrollMemory)
      .environment(\.scoresDrawnSettled, itemModel.wasReopened)
      .remembersScroll()
    }
  }
#endif

  /// The title hero. `onFocusEntered` scrolls the SwiftUI page back to it; the tvOS
  /// collection does that itself when the hero takes focus.
  private func detailHero(focus: FocusState<MediaItemFocusTarget?>.Binding,
                          onFocusEntered: (() -> Void)?) -> some View {
          let connected = connectedSource
          return MediaItemHeroView(mediaItem: itemModel.hero.mediaItem,
                            focus: focus,
                            trailer: trailer,
                            phase: itemModel.heroPhase,
                            linkProvider: itemModel.linkProvider,
                            isWatched: itemModel.hero.isWatched,
                            isBookmarked: itemModel.isBookmarked,
                            folders: itemModel.hero.folders,
                            folderIDsContainingItem: itemModel.hero.folderIDsContainingItem,
                            onWatchedToggle: { itemModel.toggleWatched() },
                            onSeasonWatchedToggle: { itemModel.toggleWatched(season: $0) },
                            onFolderToggle: { itemModel.toggleFolder($0) },
                            onCreateFolder: { itemModel.createFolderAndAdd(named: $0) },
                            onBookmarkTap: { itemModel.toggleBookmark() },
                            onClearFromContinueWatching: { itemModel.clearFromContinueWatching() },
                            onBrowseWatchlist: { Self.openWatchlist(navigationState) },
                            isInWatchHistory: itemModel.isInWatchHistory,
                            ownScore: ownScore,
                            onRate: rateAction,
                            isInWatchlist: itemModel.hero.isInWatchlist,
                            onToggleWatchlist: { itemModel.toggleWatchlist() },
                            awaitedEpisodeAirDate: itemModel.awaitedEpisodeAirDate,
                            playAwaitsDetails: itemModel.playAwaitsDetails,
                            primaryEpisodeSchedule: itemModel.primaryEpisodeSchedule,
                            seasonLabels: itemModel.seasons.seasonLabels,
                            downloadPhase: itemModel.downloadPhase,
                            downloadInBar: heroDownloadInBar,
                            // A series asks which episodes, as the TV app does; a film
                            // starts at once.
                            onDownload: { downloadPressed() },
                            onPauseDownload: {
                              if opensDownloadSheet { showsDownloadSheet = true }
                              else { itemModel.pauseCurrentDownload() }
                            },
                            onDeleteDownload: { itemModel.deleteCurrentDownload() },
                            onAskDeleteDownload: { confirmsDownloadDeletion = true },
                            onDownloadSeason: { itemModel.downloadSeason($0) },
                            onDownloadUnwatchedInSeason: { itemModel.downloadUnwatchedInSeason($0) },
                            onDownloadAllEpisodes: { itemModel.downloadAllEpisodes() },
                            downloadSources: itemModel.downloadSources,
                            onDownloadFrom: { itemModel.startCurrentDownload(from: $0) },
                            onMarkUnwatchedInSeason: { itemModel.markUnwatchedInSeason($0) },
                            onMarkAllEpisodesWatched: { itemModel.markAllEpisodesWatched() },
                            titleLogoURL: itemModel.heroLogoURL,
                            titleLogoRequestKind: itemModel.heroLogoRequestKind,
                            titlePartnerLine: itemModel.heroTitlePartnerLine,
                            preferredBackdropURL: itemModel.heroBackdropURL,
                            openingBackdropURLs: openingBackdropURLs,
                            logoBlursIn: !fromBanner && !itemModel.opensOnKnownPage,
                            bannerItemID: bannerItemID,
                            localCacheEpoch: itemModel.hero.localCacheEpoch,
                            ageRating: itemModel.hero.externalMetadata.ageRating,
                            externalMetadata: itemModel.hero.externalMetadata,
                            externalCastNames: itemModel.externalCastNames,
                            externalMetadataLoaded: itemModel.heroLogoResolved,
                            onShowMoreVersions: { showMoreVersions() },
                            onFocusEntered: onFocusEntered,
                            ensureBookmarkFoldersLoaded: {
                              await itemModel.ensureBookmarkFoldersLoaded()
                            },
                            imageAdmin: imageAdminActions,
                            onEpisodeInfo: itemModel.hero.mediaItem.seasons?.isEmpty == false
                              ? { [itemModel] id in itemModel.seasonsRail.episodeInfoRequest = id }
                              : nil,
                            awaitsSynopsis: itemModel.awaitsSynopsis,
                            isExternalTitle: itemModel.isExternal,
                            watchOffers: heroWatchOffers,
                            watchCountry: itemModel.playback.watchCountry,
                            kinoPubCatalogID: itemModel.playback.kinoPubCatalogID,
                            kinoPubConnected: authState.userState == .authorized,
                            whereToWatchFeed: itemModel.whereToWatchFeed,
                            prepareWhereToWatch: { [itemModel] in itemModel.prepareWhereToWatch() },
                            whereToWatchPlaysInApp: { [itemModel] in itemModel.resolver.playsInPiratic($0) },
                            whereToWatchPlayInApp: { offer in await playServiceInApp(offer) },
                            whereToWatchSignIn: whereToWatchSignIn,
                            whereToWatchResolveInApp: { offer in await resolveServiceInApp(offer) },
                            whereToWatchSources: heroWhereToWatchSources,
                            whereToWatchSourcesSearching: { [itemModel] in itemModel.resolver.lampacSearching },
                            playFromConnectedSource: connected?.play,
                            connectedOpening: connected.map(opening(of:)),
                            openKinoPub: openKinoPub,
                            kinoPubCopy: { kinoPubCopyPlay },
                            isUnreleasedTitle: itemModel.hero.isUnreleased,
                            upcomingReleaseText: itemModel.upcomingReleaseText,
                            externalTrailer: itemModel.isExternal ? externalTrailer : nil,
                            playExternalTrailer: itemModel.isExternal ? { await playExternalTrailer() } : nil,
                            versionSources: versionSources,
                            onVersionPickerOpen: probeVersionSources,
                            versionSourcesSearching: itemModel.resolver.lampacSearching,
                            ratingsTotal: heroRatingsTotal,
                            onShowRatings: showRatingsAction,
                            onOpenRatingsPage: openRatingsPageAction,
                            episodeExtras: itemModel.hero.heroEpisodeScores?.extras(for: itemModel.primaryEpisodeSchedule) ?? [],
                            pageHeight: pageHeight,
                            pageBottomInset: heroPageBottomInset)
      .id(Self.heroAnchor)
      .task(id: heroEpisodeKey) { await loadHeroEpisodeExtras() }
      // The file Play opens from the viewer's own server, named above the button.
      .task(id: connected?.probe) {
        guard let connected, connected.server != nil else { return }
        itemModel.resolver.probeServers(season: connected.episode?.season, episode: connected.episode?.episode,
                                        only: connected.id)
      }
      .task(id: rememberedSourceProbe) {
        guard let probe = rememberedSourceProbe else { return }
        let season = probe.episode?.season, episode = probe.episode?.episode
        if !probe.servers.isEmpty {
          itemModel.resolver.probeServers(season: season, episode: episode, only: probe.source)
        }
        if !probe.modules.isEmpty {
          itemModel.resolver.probeLampac(season: season, episode: episode, only: probe.source)
        }
        if !probe.addons.isEmpty { itemModel.resolver.probeAddons(season: season, episode: episode, only: probe.source) }
      }
#if os(tvOS)
      // A page without Кинопаб plays from a plugin that has it (`connectedSource`).
      .task(id: externalAddonProbe) {
        guard let probe = externalAddonProbe else { return }
        itemModel.resolver.probeAddons(season: probe.episode?.season, episode: probe.episode?.episode)
      }
#else
      .task(id: whereToWatchRowProbe) {
        guard let probe = whereToWatchRowProbe else { return }
        let season = probe.episode?.season, episode = probe.episode?.episode
        itemModel.resolver.probeServers(season: season, episode: episode)
        itemModel.resolver.probeAddons(season: season, episode: episode)
        itemModel.loadKinoPubCopy()
        // A film's are asked as they come in (`probeLampacFilm`).
        if episode != nil { itemModel.resolver.probeLampac(season: season, episode: episode, opensPicker: false) }
      }
#endif
  }

  /// The details call failed under a hero painted from the card: what went wrong and
  /// Try Again (or Sign In when the session is dead), where the seasons and the rest
  /// would be. Its own focus section, so the remote can always reach the button from
  /// the hero.
  private var detailsFailure: some View {
    UnavailableView(loadError: itemModel.hero.loadError, isRetrying: itemModel.hero.isRetrying,
                    onRetry: { itemModel.retry() },
                    onSignIn: { authState.requestReauthentication(reason: "title details") })
    .frame(maxWidth: .infinity)
#if os(tvOS)
    .focusSection()
#endif
  }

  /// The page's bottom safe area for the hero (`MediaItemHeroView.pageBottomInset`).
  private var heroPageBottomInset: CGFloat {
#if os(iOS)
    pageBottomInset
#else
    0
#endif
  }

#if os(iOS)
  /// Lays its content out at exactly the width it is offered and reports that width,
  /// whatever the content asks for: a vertical scroll's content that never widens it.
  private struct ProposedWidth: ViewModifier {
    func body(content: Content) -> some View {
      ProposedWidthLayout { content }
    }
  }

  private struct ProposedWidthLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
      let natural = subviews.first?.sizeThatFits(proposal) ?? .zero
      return CGSize(width: proposal.width ?? natural.width, height: natural.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews,
                       cache: inout ()) {
      subviews.first?.place(at: bounds.origin,
                            proposal: ProposedViewSize(width: bounds.width, height: proposal.height))
    }

    // Lines up with nothing by its contents (as `HeroBandLayout`): the default merges the
    // page's guides, laying the whole page out again for each one asked about.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
  }
#endif

  private static let heroAnchor = "media-item-hero"
  private static let whereToWatchAnchor = "media-item-where-to-watch"
  private static let versionsAnchor = "media-item-versions"
  private static let ratingsAnchor = "media-item-ratings"
  private static let ratingsAnchorMargin: CGFloat = 96

  /// The hero's episode and whether the title's ids are in: its MyShows' and soap4.me's
  /// scores are asked for again when either changes.
  private var heroEpisodeKey: String {
    guard let schedule = itemModel.primaryEpisodeSchedule else { return "" }
    return "\(schedule.seasonNumber)x\(schedule.episodeNumber)-\(itemModel.heroLogoResolved)"
  }

  /// MyShows' and soap4.me's scores of the hero's episode, as its Info shows them
  /// (Sasha, 2026-12-02). Kept by the model with the rest of the page, so a series opened
  /// again has them on its first frame.
  private func loadHeroEpisodeExtras() async {
    guard let schedule = itemModel.primaryEpisodeSchedule else { return }
    async let myShows = itemModel.myShowsEpisode(season: schedule.seasonNumber, episode: schedule.episodeNumber)
    async let soap = itemModel.soap4meEpisode(season: schedule.seasonNumber, episode: schedule.episodeNumber)
    var extras: [MediaScores.Extra] = []
    if let info = await myShows, let rating = info.rating, rating > 0 {
      extras.append(.init(source: .myShows, score: rating * 2, votes: info.votes))
    }
    if let info = await soap, let rating = info.rating, rating > 0 {
      extras.append(.init(source: .soap4me, score: rating, votes: info.votes))
    }
    guard !Task.isCancelled else { return }
    itemModel.noteHeroEpisodeScores(extras, of: schedule)
  }

  private var ratingsSection: some View {
    MediaItemRatingsSection(mediaItem: itemModel.hero.mediaItem,
                            externalMetadata: itemModel.hero.externalMetadata,
                            likeCount: itemModel.hero.likeCount,
                            dislikeCount: itemModel.hero.dislikeCount,
                            myVote: itemModel.hero.myVote,
                            onVote: { itemModel.askToConfirmVote(up: $0) },
                            ownScore: ownScore,
                            onRate: rateAction,
                            showsHeader: true)
  }

  /// The «Оценки и рецензии» header's count, for the hero's badge after the scores.
  private var heroRatingsTotal: Int {
#if os(tvOS)
    0
#else
    guard !itemModel.hero.isUnreleased else { return 0 }
    return RatingSources.summaries(for: itemModel.hero.mediaItem,
                                   metadata: itemModel.hero.externalMetadata,
                                   likeCount: itemModel.hero.likeCount,
                                   dislikeCount: itemModel.hero.dislikeCount).total
#endif
  }

  /// The phone hero's scores line opens the whole ratings page.
  private var openRatingsPageAction: (() -> Void)? {
#if os(tvOS)
    nil
#else
    itemModel.hero.isUnreleased ? nil : { [navigationState, itemModel] in
      navigationState.push(.ratingsAndReviews(itemModel.ratingsPayload()))
    }
#endif
  }

  /// The hero's «323K» scrolls down to «Оценки и рецензии» (Sasha, 2026-12-01).
  private var showRatingsAction: (() -> Void)? {
#if os(tvOS)
    nil
#else
    itemModel.hero.isUnreleased ? nil : { scrollRequest = Self.ratingsAnchor }
#endif
  }

  private var opensDownloadSheet: Bool {
    itemModel.hero.mediaItem.isSeriesTitle && !itemModel.downloadSeasons.isEmpty
  }

  /// The hero's Download: a series opens the seasons and episodes sheet, a film starts.
  private func downloadPressed() {
    if opensDownloadSheet {
      showsDownloadSheet = true
    } else {
      itemModel.startCurrentDownload()
    }
  }

  /// «+ ещё N»: park the rail on the first version without a pill, then hand it focus —
  /// a turn later, so the rail has its entry before the engine asks for it.
  /// Off tvOS the rail is no focus target (the binding is tvOS-only), so the press did
  /// nothing on the Mac (Sasha, 2026-12-09): the page scrolls to the rail instead.
  private func showMoreVersions() {
    versionsEntry = firstVersionWithoutPill
#if os(tvOS)
    focusRequest = TVPageFocusRequest(sectionID: "versions", number: (focusRequest?.number ?? 0) + 1)
#else
    scrollRequest = Self.versionsAnchor
#endif
  }

  /// The film's versions / the concert's videos, the first row under the hero.
  private var versionsRail: some View {
    VersionsRailView(variants: itemModel.hero.mediaItem.playbackVariants,
                     linkProvider: itemModel.linkProvider,
                     stillURL: itemModel.hero.mediaItem.wideCoverURL ?? verticalCover(itemModel.hero.mediaItem.posters.medium),
                     showsChrome: true,
                     titleKey: itemModel.hero.mediaItem.presentation.videosRailTitleKey,
                     entryVariantID: versionsEntry)
  }

  /// Where «+ ещё N» lands: the first version the hero had no pill for.
  private var firstVersionWithoutPill: Int? {
    let variants = itemModel.hero.mediaItem.playChoices
    let limit = MediaActionCatalog.versionPillLimit(showsTrailer: itemModel.hero.mediaItem.trailerURL != nil)
    return variants.indices.contains(limit) ? variants[limit].id : nil
  }

  /// Real seasons, or — under `FeatureFlags.fakeSeasonsOnMovies` — a fabricated one for
  /// titles that have none. **Temporary diagnostic, delete with the flag.**
  private var seasonsForDisplay: [Season]? {
    if let real = itemModel.hero.mediaItem.seasons, !real.isEmpty { return real }
    if let external = itemModel.seasons.externalSeasons { return external }
    guard FeatureFlags.fakeSeasonsOnMovies, itemModel.hero.itemLoaded else { return nil }
    return Self.probeSeason(for: itemModel.hero.mediaItem).map { [$0] }
  }

  /// One season of six unplayable episodes reusing the title's own artwork, so the rail
  /// renders at realistic size. **Temporary diagnostic, delete with the flag.**
  ///
  /// `EpisodeWatching` / `SeasonWatching` are `Codable` structs whose memberwise init is
  /// internal to `KinoPubBackend`, so they are decoded from literals here rather than
  /// widening those models' API for a throwaway probe.
  private static func probeSeason(for item: MediaItem) -> Season? {
    func decoded<T: Decodable>(_ json: String) -> T? {
      try? JSONDecoder().decode(T.self, from: Data(json.utf8))
    }
    guard let seasonWatching: SeasonWatching = decoded(#"{"status":-1}"#) else { return nil }

    let still = item.posters.wideURL ?? CoverArtwork.resolve(
      url: item.posters.medium, kinopoiskID: item.kinopoisk)
    let episodes: [Episode] = (1...6).compactMap { number in
      // Two watched, one mid-progress, rest fresh — enough states to see the rail's chrome.
      let status = number <= 2 ? 1 : -1
      let time = number == 3 ? 600 : 0
      guard let watching: EpisodeWatching = decoded(#"{"status":\#(status),"time":\#(time)}"#)
      else { return nil }
      return Episode(id: item.id * 1000 + number,
                     title: "Probe episode \(number)",
                     thumbnail: still,
                     duration: 60 * 42,
                     tracks: 1,
                     number: number,
                     ac3: 0,
                     audios: [],
                     watched: number <= 2 ? 1 : 0,
                     watching: watching,
                     subtitles: [],
                     files: [])
    }
    guard !episodes.isEmpty else { return nil }
    return Season(id: item.id * 1000,
                  title: "Probe season",
                  number: 1,
                  watching: seasonWatching,
                  episodes: episodes)
  }

  /// TMDB's videos for the rail: the app's language, English, the original — in that
  /// order, the removed ones dropped (`MediaItemModel.titlePageVideos`).
  private var titlePageVideos: [TrailerRef] { itemModel.playback.titlePageVideos }

  private var trailerEntriesEmpty: Bool {
    !itemModel.pageContentReady
      || TrailersRailView.entries(item: itemModel.hero.mediaItem, videos: titlePageVideos).isEmpty
  }

  /// The magnifying glass on an aired episode kino.pub does not have opens the hero's
  /// «Где смотреть» popup with its countries' switch (Sasha, 2026-12-07: it scrolled down to
  /// the section). On top, the sources this app plays, asked live for that episode, each
  /// row's status coming in as its source answers (Sasha, 2026-12-11: «наличие каждой
  /// серии»). On tvOS the same sources are rows of the version picker's menu
  /// (`EpisodeWhereToWatchTV`): the card had a lock and a toast there (Sasha, 2026-12-26).
  private var findElsewhereAction: ((Int, Int) -> Void)? {
    { [itemModel] season, episode in
      whereToWatchEpisode = EpisodeNumbers(season: season, episode: episode)
      Self.askSources(of: itemModel, season: season, episode: episode)
#if !os(tvOS)
      episodeWhereToWatchRequest = true
#endif
    }
  }

  private static func askSources(of itemModel: MediaItemModel, season: Int, episode: Int) {
    itemModel.resolver.probeLampac(season: season, episode: episode)
    itemModel.resolver.probeServers(season: season, episode: episode)
    itemModel.resolver.probeAddons(season: season, episode: episode)
    itemModel.loadKinoPubCopy()
  }

#if DEBUG
  /// `-PIRATICOpenTMDB "tv/296244:2026:Frisco King" -PIRATICOpenEpisodeWhereToWatchAt 1x3`:
  /// that episode's «Где смотреть», as if its magnifying glass were pressed.
  private func debugOpenEpisodeWhereToWatch() async {
    let numbers = (UserDefaults.standard.string(forKey: "PIRATICOpenEpisodeWhereToWatchAt") ?? "")
      .split(separator: "x").compactMap { Int($0) }
    guard numbers.count == 2 else { return }
    try? await Task.sleep(for: .seconds(6))
    guard !Task.isCancelled else { return }
    findElsewhereAction?(numbers[0], numbers[1])
  }
#endif

  /// «Кит во тьме глубин · 2 сезон, 5 серия» under an episode's «Где смотреть».
  private var whereToWatchSubtitle: String {
    let title = itemModel.hero.mediaItem.displayTitle
    guard let episode = whereToWatchEpisode else { return title }
    let seasonCount = max(itemModel.mediaItem.seasons?.count ?? 0,
                          SeasonsRailView.knownSeasonCount(tabs: [], metadata: itemModel.externalMetadata))
    let numbers = EpisodeText(season: episode.season, number: episode.episode, seasonCount: seasonCount)
    return "\(title) · \(numbers.formatted(.long))"
  }

  /// The sources of the magnifying glass's episode that play here. A connected one without
  /// the episode says so: the viewer looks for it by name.
  private func episodeSources(_ numbers: EpisodeNumbers) -> [VersionSource] {
    var sources = versionSources(for: (numbers.season, numbers.episode), onExternalPage: true)
      .filter { !$0.opensOutside }
    if itemModel.resolver.canPlayFromSoap4me, !itemModel.resolver.soap4meFiles.isEmpty,
       !sources.contains(where: { $0.id == "soap4me" }) {
      sources.append(VersionSource(id: "soap4me", name: "soap4.me",
                                   detail: String(localized: "VersionPicker_NoEpisode"), status: .missing, play: {}))
    }
    if let kinoPub = kinoPubCopySource(numbers) { sources.insert(kinoPub, at: 0) }
    return sources
  }

  /// Кинопаб's row on a page opened without it: the episode itself, or that it is not there.
  private func kinoPubCopySource(_ numbers: EpisodeNumbers) -> VersionSource? {
    guard authState.userState == .authorized,
          let answer = itemModel.kinoPubCopyEpisode(season: numbers.season, episode: numbers.episode) else { return nil }
    var row = VersionSource(id: VersionSourceMemory.kinoPub, name: String(localized: "VersionPicker_KinoPub"), play: {})
    switch answer {
    case .checking:
      row.status = .checking
    case .found(let episode):
      row.facts = kinoPubFacts(of: episode)
      row.resolve = { .play(episode, .media) }
    case .missing:
      row.status = .missing
      row.detail = String(localized: "VersionPicker_NoEpisode")
    case .noAnswer:
      row.status = .missing
      row.detail = String(localized: "VersionPicker_NoAnswer")
    }
    return row
  }

#if os(tvOS)
  /// The episode's own sources, then the services that have the series, each in its own app:
  /// what the other platforms' popup lists, as one menu. A service with no app on Apple TV is
  /// left out, and so is the series' row of one that plays here: the rows above it already say
  /// whether it has this episode.
  private func tvEpisodeRows(_ numbers: EpisodeNumbers,
                             signIn: @escaping @MainActor (WatchSignIn) -> Void) -> [VersionSource] {
    var rows = episodeSources(numbers)
    let resolver = itemModel.resolver
    var listed = Set(rows.map(\.id))
    for offer in itemModel.tvWatchOffers ?? [] where !listed.contains(offer.provider.id) {
      let id = offer.provider.id
      if let service = resolver.watchSignIn(for: offer) {
        // As in the popup elsewhere: a page opened without Кинопаб offers the accounts too.
        guard itemModel.isExternal else { continue }
        rows.append(VersionSource(id: id, name: offer.provider.name, detail: "WatchOffer_SignInNeeded".localized,
                                  logo: offer.provider.logo, play: { signIn(service) }))
      } else {
        guard offer.kinds != [.site], !resolver.playsInPiratic(offer),
              !WhereToWatchPreferences.onlineProviders.contains(id), WatchServiceApp.leads(offer) else { continue }
        rows.append(VersionSource(
          id: id, name: offer.provider.name,
          detail: WatchOfferText.line(offer, country: itemModel.playback.watchCountry),
          opensOutside: true, logo: offer.provider.logo,
          play: { [itemModel, errorHandler] in
            Task { @MainActor in
              guard await !WatchServiceApp.open(offer, kinopoisk: itemModel.kinopoiskPageID) else { return }
              errorHandler.setMessage(String(format: String(localized: "WhereToWatch_AppNotOpened"), offer.provider.name))
            }
          }))
      }
      listed.insert(id)
    }
    return rows
  }
#endif

#if !os(tvOS)
  /// kino.pub's own copy of that episode, when «Где смотреть» was opened from the Info of an
  /// episode it has: the list then names every source, not only the others.
  private var whereToWatchEpisodeOnKinoPub: EpisodeOnKinoPub? {
    var signedIn = authState.userState == .authorized
#if DEBUG
    // The fixture pages stand for a signed-in viewer.
    signedIn = signedIn || DetailFixture.isActive
#endif
    guard let numbers = whereToWatchEpisode, signedIn,
          let episode = itemModel.kinoPubEpisode(season: numbers.season, episode: numbers.episode),
          EpisodePlayability.onService(fileCount: episode.files.count, durationSeconds: episode.duration)
    else { return nil }
    return EpisodeOnKinoPub(item: episode, facts: kinoPubFacts(of: episode), titleID: itemModel.hero.mediaItem.id)
  }
#endif

  /// What Кинопаб's own copy of an episode opens with: quality, voice, captions. No
  /// length: it is the same in every source (Sasha, 2026-12-25: «время там не надо»).
  private func kinoPubFacts(of episode: Episode) -> TitlePlaybackFacts {
    let badges = EpisodePlaybackBadges(episode: episode, languages: itemModel.hero.externalMetadata.titleLanguages)
    var facts = TitlePlaybackFacts(sourceQuality: nil, captions: badges.captions)
    facts.quality = badges.quality
    facts.languages = badges.languages
    facts.studio = badges.studio
    facts.voicing = badges.voicing
    return facts
  }

  /// kino.pub's row in «Где смотреть»: its page signed in, the sign-in otherwise.
  private var openKinoPub: (Int) -> Void {
    { [navigationState, authState] id in
      if authState.userState == .authorized {
        navigationState.push(Route.detailsById(id))
      } else {
        SourceConnection.shared.connectKinoPub()
      }
    }
  }

  /// The episode list's own copy of the page's download questions: the page's sit under it.
  private var episodeListChrome: ((AnyView) -> AnyView)? {
#if os(tvOS)
    nil
#else
    { [itemModel] list in AnyView(list.downloadPrompts(itemModel)) }
#endif
  }

  private func seasonsRail(_ seasons: [Season]) -> some View {
    // The seasons kino.pub lacks before the announced one, each as a season of its own.
    let all = seasons + SeasonsRailView.gapSeasons(after: seasons, metadata: itemModel.hero.externalMetadata)
#if os(tvOS)
    var rail = seasonsRailView(all)
    rail.onOpenAll = { navigationState.push(.allEpisodes(allEpisodes)) }
    return rail
#else
    var rail = seasonsRailView(all)
    rail.seasonCompany = { [itemModel] info, open in
      SeasonPopupCompany(info: info, item: itemModel.hero.mediaItem, titleCast: itemModel.castSection,
                         originalLanguage: itemModel.hero.externalMetadata.originalLanguage,
                         linkProvider: itemModel.linkProvider, open: open).map { AnyView($0) }
    }
    return rail
    .modifier(WhereToWatchPopup(request: $episodeWhereToWatchRequest,
                                title: whereToWatchSubtitle,
                                feed: itemModel.whereToWatchFeed,
                                // Signed in, Кинопаб is among the episode's own sources.
                                kinoPubCatalogID: authState.userState == .authorized
                                  ? nil : itemModel.playback.kinoPubCatalogID,
                                openKinoPub: openKinoPub,
                                episodeFeed: whereToWatchEpisode == nil ? nil : episodeSourcesFeed,
                                episodeOnKinoPub: whereToWatchEpisodeOnKinoPub,
                                offersSignIn: itemModel.isExternal,
                                willOpen: { [itemModel] in itemModel.prepareWhereToWatch() }))
    // The popup's list follows the page, as «Выберите версию»'s does.
    .onChange(of: VersionSource.key(whereToWatchEpisode.map(episodeSources) ?? []), initial: true) { _, _ in
      episodeSourcesFeed.titleID = itemModel.hero.mediaItem.id
      episodeSourcesFeed.sources = whereToWatchEpisode.map(episodeSources) ?? []
    }
    .onChange(of: itemModel.resolver.lampacSearching, initial: true) { _, searching in
      episodeSourcesFeed.searching = searching
    }
    // The catalogue's answer came with the popup already up.
    .onChange(of: itemModel.playback.kinoPubCatalogID) { _, _ in
      if whereToWatchEpisode != nil { itemModel.loadKinoPubCopy() }
    }
    .onChange(of: episodeWhereToWatchRequest) { _, open in
      guard !open else { return }
      whereToWatchEpisode = nil
      episodeSourcesFeed.reset()
    }
#if DEBUG
    .task { await debugOpenEpisodeWhereToWatch() }
#endif
#endif
  }

  private var connectedEpisodes: ConnectedEpisodes {
    var connected = itemModel.resolver.connectedEpisodes
    if itemModel.isExternal, authState.userState == .authorized { connected.kinoPub = itemModel.kinoPubCopyEpisodeKeys }
    return connected
  }

#if os(tvOS)
  private var allEpisodes: AllEpisodes {
    AllEpisodes(itemID: itemModel.mediaItemId) {
      AnyView(AllEpisodesTVPage(model: itemModel, ratingSheet: ratingSheet,
                                askSources: { Self.askSources(of: itemModel, season: $0, episode: $1) },
                                sources: { tvEpisodeRows($0, signIn: $1) }) {
        let seasons = seasonsForDisplay ?? []
        var rail = seasonsRailView(
          seasons + SeasonsRailView.gapSeasons(after: seasons, metadata: itemModel.hero.externalMetadata))
        rail.isWholePage = true
        return rail
      })
    }
  }
#endif

  private func seasonsRailView(_ shown: [Season]) -> SeasonsRailView {
    SeasonsRailView(seasons: shown,
                    memory: itemModel.seasonsRail,
                    linkProvider: itemModel.linkProvider,
                    seriesTitle: itemModel.hero.mediaItem.displayTitle,
                    showsChrome: true,
                    openingEpisodeID: itemModel.hero.mediaItem.primaryEpisode?.episode.id,
                    awaitsNextEpisode: itemModel.awaitedEpisodeAirDate != nil,
                    // A finished series has every episode it will have.
                    awaitsEpisodeGrid: !itemModel.seasons.episodeGridSettled && !itemModel.hero.mediaItem.finished,
                    onUnavailableSelected: { message, systemImage in
                      itemModel.hero.hudToast = HudToast(systemImage: systemImage, title: message)
                    },
                    isFollowing: itemModel.hero.isInWatchlist,
                    // A TMDB series is followed on the device (`LocalFollowStore`).
                    onToggleFollow: itemModel.hero.itemLoaded
                      ? { itemModel.toggleWatchlist() } : nil,
                    onFindElsewhere: findElsewhereAction,
                    isCatalogOnly: itemModel.isExternal,
                    onHide: { episode, season in
                      itemModel.hide(episode: episode, season: season)
                    },
                    onToggleWatched: { episode, season in
                      itemModel.toggleWatched(episode: episode, season: season)
                    },
                    onMarkWatchedUpTo: { episode, season in
                      itemModel.markWatched(upTo: episode, in: season)
                    },
                    onMarkMissing: { numbers, watched in
                      itemModel.setWatched(watched, missingEpisodes: numbers)
                    },
                    seasonSchedules: itemModel.seasons.seasonSchedules,
                    officialEpisodes: itemModel.seasons.officialEpisodes,
                    externalMetadata: itemModel.hero.externalMetadata,
                    seriesBackdropURLs: episodeStandInURLs,
                    seasonPosterURL: { [images = appContext.metadataService.images,
                                        item = itemModel.hero.mediaItem] season, pixels in
                      images.seasonPoster(itemID: item.id, imdb: item.imdb, width: pixels, season: season)
                    },
                    episodeStillURL: { [images = appContext.metadataService.images,
                                        item = itemModel.hero.mediaItem] season, episode, pixels, thumb, tmdbStill in
                      images.episodeStill(kinopubID: item.id, imdb: item.imdb,
                                          season: season, episode: episode,
                                          pixelWidth: pixels, kinopubThumb: thumb, tmdbStill: tmdbStill)
                    },
                    // Kinopub's own season actions. A page built from TMDB marks a season by
                    // its episodes (`onMarkMissing`) and has nothing of Kinopub's to download.
                    onToggleSeasonWatched: itemModel.isExternal ? nil : { season in
                      itemModel.toggleWatched(season: season)
                    },
                    onDownloadSeason: itemModel.isExternal ? nil : { season in
                      itemModel.downloadSeason(season)
                    },
                    itemID: itemModel.mediaItemId,
                    onRate: { ratingTarget = $0 },
                    onDownloadEpisode: itemModel.isExternal ? nil : { episode, season in
                      itemModel.downloadEpisode(episode, in: season)
                    },
                    downloadSources: itemModel.downloadSources,
                    onDownloadEpisodeFrom: { itemModel.downloadEpisode($0, in: $1, from: $2) },
                    seasonPosters: { [itemModel] number in
                      await itemModel.seasonPosters(number)
                    },
                    myShowsEpisode: { [itemModel] season, episode in
                      await itemModel.myShowsEpisode(season: season, episode: episode)
                    },
                    soap4meEpisode: { [itemModel] season, episode in
                      await itemModel.soap4meEpisode(season: season, episode: episode)
                    },
                    connectedEpisodes: connectedEpisodes,
                    playFromSource: { [itemModel] sourceID, season, episode in
                      if sourceID == VersionSourceMemory.kinoPub {
                        guard case .found(let own)? = itemModel.kinoPubCopyEpisode(season: season, episode: episode)
                        else { return .failed(String(localized: "VersionPicker_NoEpisode")) }
                        return .play(own, .media)
                      }
                      if MediaServers.sourceIDs.contains(sourceID) {
                        return await itemModel.resolver.serverPlay(sourceID, season: season, episode: episode).alternative
                      }
                      return await Self.resolver(failure: String(localized: "MediaItem_Soap4mePlayFailed")) {
                        await itemModel.resolver.playCopy(from: sourceID, season: season, episode: episode)
                      }()
                    },
                    onServerFailure: { playResolved(.serverFailed($0)) },
                    episodeStills: { [itemModel] season, episode in
                      await itemModel.episodeStills(season: season, episode: episode)
                    },
                    episodeSiteRatings: { [itemModel] season, episode in
                      await itemModel.episodeSiteRatings(season: season, episode: episode)
                    },
                    seasonDetails: { [itemModel] number in
                      await itemModel.seasonDetails(number)
                    },
                    seriesInfo: SeriesInfoPopupContent.Model(
                      title: itemModel.hero.mediaItem.displayTitle,
                      originalTitle: itemModel.hero.mediaItem.originalTitle != itemModel.hero.mediaItem.displayTitle
                        ? itemModel.hero.mediaItem.originalTitle : nil,
                      summary: MediaItemSynopsisSummary(mediaItem: itemModel.hero.mediaItem,
                                                        metadata: itemModel.hero.externalMetadata,
                                                        connected: connectedSource.map(opening(of:)))),
                    imdbID: itemModel.hero.mediaItem.imdb,
                    seriesEpisodeScores: { [itemModel] in await itemModel.seriesEpisodeScores() },
                    seriesServiceScores: { [itemModel] in await itemModel.seriesServiceScores() },
                    loadSpecials: { [itemModel] in await itemModel.specialEpisodes() },
                    episodeListChrome: episodeListChrome,
                    onSeasonVisible: { seasonNumber in
                      itemModel.trackPageTask { await itemModel.ensureSeasonSchedule(seasonNumber) }
                    },
                    onOfficialSeasonVisible: { seasonNumber in
                      itemModel.trackPageTask { await itemModel.ensureOfficialSeasonSchedule(seasonNumber) }
                    })
  }

#if !os(tvOS)
  @ViewBuilder
  private var contentSections: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
      if let seasons = seasonsForDisplay, !seasons.isEmpty {
        seasonsRail(seasons)
      }
      if seasonsForDisplay?.isEmpty ?? true, itemModel.kinopubEpisodesPending, !itemModel.hero.loadFailed,
         itemModel.hero.mediaItem.isEpisodic {
        SeasonsRailView.Placeholder(metadata: itemModel.hero.externalMetadata)
      }

      // Versions of one film sit under the episodes (Sasha, 2026-11-04: seasons/episodes,
      // versions, trailers and videos, ratings), so for a film they are the first row under
      // the hero — "what can I play right now" is the cheapest thing to reach on a remote.
      // Empty for everything with one video, which is almost every film.
      if !itemModel.hero.mediaItem.playbackVariants.isEmpty {
        versionsRail
          .modifier(VersionsScrollAnchor(phase: itemModel.heroPhase, id: Self.versionsAnchor))
      }

      // Trailers, teasers and the rest: kino.pub's trailer, then TMDB's videos on YouTube.
      // Empty cards until the first video is ready, so nothing under them moves.
      if !trailerEntriesEmpty || itemModel.playback.videosPlace.isHeld {
        TrailersRailView(item: itemModel.hero.mediaItem,
                         videos: titlePageVideos,
                         linkProvider: itemModel.linkProvider,
                         stillURLs: trailerStillURLs,
                         showsChrome: true,
                         isPlaceholder: trailerEntriesEmpty,
                         totalCount: itemModel.playback.titlePageVideosTotal,
                         pendingVideos: itemModel.titlePageVideosPending,
                         onCardShown: { [weak model = itemModel] index in model?.titlePageVideoShown(index) })
          .transition(.opacity)
      }

      infoSections
        .modifier(HeldUntilVideosKnown(isHeld: itemModel.playback.videosPlace == .unknown))
        .onAppear { itemModel.videosRowsAppeared() }
    }
    .modifier(VideosPlaceClosing(place: itemModel.playback.videosPlace))
  }
#endif

  /// Everything under the playable rails as the SwiftUI stack it has always been. On
  /// tvOS it is the fallback behind `FeatureFlags.tvDetailSections`; elsewhere it is the page.
  @ViewBuilder
  private var infoSections: some View {
    // Each block is built in its own body pass (`DetailStackBreak`), not inside the
    // page's body: in a Debug build these builder closures take hundreds of KB of stack
    // each, and nested under scrollDetails/contentSections they overflowed the main
    // thread on a real iPad (EXC_BAD_ACCESS in the runtime, 2026-12-09). The simulator
    // runs with the Mac's larger stack and never showed it.
    DetailStackBreak {
    VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
      // ScrollViewReader cannot jump to an id inside an unrealized LazyVStack. Keep
      // both hero destinations eager; defer only the tail below them.
      DetailStackBreak {
      VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
#if !os(tvOS)
      // A concert's songs, first under its videos, as on tvOS (`MediaItemTVSections.make`).
      let setlist = SetlistTrack.tracks(of: itemModel.hero.mediaItem, music: itemModel.extras.concertMusic)
      MediaItemSetlistSection(
        tracks: setlist,
        // A cover slot while the covers are asked for, and for good once any song has one.
        showsArtwork: (!itemModel.extras.concertMusicSettled && itemModel.extras.concertMusic == nil
                       && DetailsEnrichmentPreferences.metadataFetchingEnabled)
          || setlist.contains { $0.song?.artwork != nil }
      ) { track in
        track.play(in: itemModel.hero.mediaItem) { navigationState.push(.player($0, token: UUID())) }
      }
      MediaItemPerformersSection(performers: ConcertPerformer.performers(itemModel.extras.concertMusic),
                                 isGroup: itemModel.extras.concertMusic?.artist?.kind == .group,
                                 mediaItemID: itemModel.hero.mediaItem.id,
                                 linkProvider: itemModel.linkProvider)
      MediaItemRecordSection(release: itemModel.extras.concertMusic?.release)
#endif
      // A title not out yet has nothing to rate (Sasha, 2026-11-30).
      if !itemModel.hero.isUnreleased {
        // The shipped ratings row, on every platform. It is the validated one; the
        // block experiment below runs beside it, not instead of it.
#if !os(tvOS)
        // The hero's «323K» lands on this header — the scores', not the reviews' — with
        // room above it, under the bar (Sasha, 2026-12-01). The anchor is a real box laid
        // out above the header and pulled back over the section before it, so it moves
        // nothing; a box in a background was not found where it was drawn.
        VStack(alignment: .leading, spacing: 0) {
          Color.clear
            .frame(height: Self.ratingsAnchorMargin)
            .accessibilityHidden(true)
            .id(Self.ratingsAnchor)
          ratingsSection
        }
        .padding(.top, -Self.ratingsAnchorMargin)
#else
        ratingsSection
#endif
#if !os(tvOS)
        // Experiment: scores and opinions as one block section.
        MediaItemRatingsAndReviewsSection(mediaItem: itemModel.hero.mediaItem,
                                          externalMetadata: itemModel.hero.externalMetadata,
                                          summary: itemModel.hero.externalMetadata.reviewsSummary,
                                          likeCount: itemModel.hero.likeCount,
                                          dislikeCount: itemModel.hero.dislikeCount,
                                          destination: ratingsAndReviewsDestination,
                                          tabDestination: { ratingsAndReviewsDestination(tab: $0) },
                                          episodeScores: itemModel.episodeScores,
                                          criticReviews: itemModel.extras.criticReviews.reviews,
                                          loadCriticReviews: { [itemModel, pager = appContext.reviewPager] in
                                            await itemModel.loadCriticReviews(from: pager)
                                          })
#endif
      }
#if !os(tvOS)
      // Where else it streams, rents and sells, in the country Settings names.
      MediaItemWhereToWatchSection(offers: itemModel.watchOffersWithLampac, country: itemModel.playback.watchCountry,
                                   keepsEmpty: itemModel.playback.watchCountryChanged,
                                   countryChanged: { itemModel.storedWatchCountryChanged() },
                                   playsInApp: { itemModel.resolver.playsSoap4meInApp($0) || itemModel.resolver.lampacOffers[$0.provider.id] != nil },
                                   playInApp: { offer in await playServiceInApp(offer) },
                                   lacksEpisode: { $0.provider.id == "soap4me" && soap4meLacksRowEpisode },
                                   kinoPub: itemModel.kinoPubWatchEntry,
                                   kinoPubCatalogID: itemModel.playback.kinoPubCatalogID,
                                   servers: itemModel.resolver.serverTitles.map { .server($0.source.kind) },
                                   filmix: itemModel.resolver.filmixRowFiles.isEmpty ? nil : {
                                     playResolved(await resolveFilmix(translation: nil))
                                   },
                                   sources: { whereToWatchRowSources },
                                   sourcesSearching: { itemModel.resolver.lampacSearching },
                                   playSource: { source in
                                     if let resolve = source.resolve { playResolved(await resolve()) }
                                   },
                                   kinoPubFacts: whereToWatchRowKinoPubFacts,
                                   kinoPubCopy: kinoPubCopyPlay,
                                   titleID: itemModel.hero.mediaItem.id,
                                   feed: itemModel.whereToWatchFeed)
        .id(Self.whereToWatchAnchor)
#if os(iOS)
      if MediaItemPhoneSections.isOn {
        MediaItemTagsAndFranchise(tags: TitleTag.tags(item: itemModel.hero.mediaItem, metadata: itemModel.hero.externalMetadata,
                                                      isGuest: authState.phase != .signedIn),
                                  metadata: itemModel.hero.externalMetadata, isSeries: itemModel.hero.mediaItem.isEpisodic)
      }
#endif
#else
      // tvOS fallback SwiftUI stack: thumbs live on the TVUIKit card when that flag is on.
      MediaItemCommunityVoteSection(likeCount: itemModel.hero.likeCount,
                                    dislikeCount: itemModel.hero.dislikeCount,
                                    myVote: itemModel.hero.myVote,
                                    onVote: { _ in itemModel.askToVote() })
        .detailFocusSection()
#endif
      }
      }
      MediaItemVerticalStack(spacing: MediaItemLayout.sectionSpacing) {
        if itemModel.hero.mediaItem.presentation.showsCastPortraits {
          MediaItemCastSection(mediaItem: itemModel.hero.mediaItem,
                               linkProvider: itemModel.linkProvider,
                               cast: itemModel.castSection,
                               destination: castAndCrewDestination)
            .detailFocusSection()
        }
#if !os(tvOS)
        if itemModel.hero.mediaItem.presentation.showsCharacters {
          MediaItemCharactersSection(characters: itemModel.extras.characters,
                                     mediaItemID: itemModel.hero.mediaItem.id,
                                     linkProvider: itemModel.linkProvider)
        }
        MediaItemCompaniesSection(companies: TitleCompany.companies(itemModel.hero.externalMetadata,
                                                                    isSeries: itemModel.hero.mediaItem.isEpisodic))
#endif
        MediaItemAwardsSection(awards: itemModel.awards,
                               destination: itemModel.awards.isEmpty ? nil
                                 : itemModel.linkProvider.awards(TitleAwards(item: itemModel.hero.mediaItem,
                                                                             awards: itemModel.awards)))
          .detailFocusSection()
        // Where to go next comes before the reading matter: the shelves are the page's
        // recommendations, and stills and trivia are the tail you reach only if you are
        // still here. Everything about *this* title (ratings and reviews, vote, cast,
        // awards) stays above them. Reviews used to be in this tail; they moved up into
        // the ratings block on the pointer platforms.
        MediaItemRelatedRowsSection(rows: itemModel.relatedRows,
                                    relatedItem: { itemModel.relatedItem(forCardID: $0) },
                                    linkProvider: itemModel.linkProvider,
                                    cardMenu: relatedRowsMenu,
                                    pendingShelves: itemModel.pendingRelatedShelfTitles)
          .detailFocusSection()
        MediaItemPhotosSection(stills: itemModel.hero.externalMetadata.stills,
                               title: itemModel.hero.mediaItem.displayTitle)
          .detailFocusSection()
#if !os(tvOS)
        MediaItemFactsSection(facts: itemModel.hero.externalMetadata.facts)
        // Both variants are on the page while the block experiment runs: the merged
        // Ratings and Reviews block above, and the standalone Reviews section here,
        // where it shipped. Comparing them needs both visible; one of them goes with
        // this comment.
        MediaItemReviewsSection(mediaItem: itemModel.hero.mediaItem,
                                reviews: itemModel.hero.externalMetadata.reviews,
                                summary: itemModel.hero.externalMetadata.reviewsSummary,
                                destination: ratingsAndReviewsDestination)
        // Same rail shape as Facts/Reviews, for the two things worth a glance before
        // the table below: what this release technically is, and whether it's OK for
        // the room. `InfoFooter` (Uploaded / Last Update / source credit), inside
        // `MediaItemInfoColumns`, is untouched.
        MediaItemBadgeCardsSection(mediaItem: itemModel.hero.mediaItem,
                                  externalMetadata: itemModel.hero.externalMetadata,
                                  skipPreview: itemModel.playback.skipPreview)
#endif
        MediaItemInfoColumns(mediaItem: itemModel.hero.mediaItem,
                             externalMetadata: itemModel.hero.externalMetadata,
                             metadataPath: MetadataPathSwitch(model: itemModel),
                             musicLinks: itemModel.extras.concertMusic?.links ?? [],
                             lists: itemModel.titleListsPage)
          .detailFocusSection()
      }
    }
    }
  }

  private var castAndCrewDestination: (any Hashable)? {
#if os(tvOS)
    nil
#else
    let cast = itemModel.castSection
    return itemModel.linkProvider.castAndCrew(CastAndCrew(item: itemModel.hero.mediaItem, cast: cast.members, crew: cast.crew))
#endif
  }

  /// Always present. The block's header and every card in it lead to the same page,
  /// and that has to be true before the reviews arrive as well as after — a chevron
  /// that appears halfway through enrichment is a control the user watched grow.
  private var ratingsAndReviewsDestination: any Hashable {
    ratingsAndReviewsDestination(tab: .all)
  }

  private func ratingsAndReviewsDestination(tab: RatingsTab) -> any Hashable {
    itemModel.linkProvider.ratingsAndReviews(itemModel.ratingsPayload(tab: tab))
  }

  /// The ratings page's payload, with the way on to «Оценки серий».
  /// tvOS: the plain page — it draws nothing behind itself; the stack's backdrop is
  /// what shows through (`tvBackdrop`). iOS / macOS keep the optional blurred-poster
  /// wash behind the whole page.
  @ViewBuilder
  private var pageBackground: some View {
#if os(tvOS)
       Color.clear
#else
    if usesBlurredBackdrop {
      blurredBackdrop
    } else if FeatureFlags.detailAmbientBackdropEnabled,
       itemModel.hero.mediaItem.posters.hasSpecifiedWide {
      ambientBackground
    } else {
      genericBackground
    }
#endif
  }

  /// Settings › Appearance (`TitlePageBackdropPreference`): the page on a blurred,
  /// darkened copy of the hero's picture (the poster when there is none), fixed behind
  /// the scroll.
  private var usesBlurredBackdrop: Bool {
    TitlePageBackdropPreference.isBlurred
  }

#if !os(tvOS)
  private var blurredBackdrop: some View {
    let item = itemModel.hero.mediaItem
    var urls = MediaItemHeroView.backdropCandidates(for: item, preferredBackdropURL: itemModel.heroBackdropURL)
    let poster = item.posters.medium.isEmpty ? nil
      : URL(string: CoverArtwork.resolve(url: item.posters.medium, kinopoiskID: item.kinopoisk))
    if let poster, !urls.contains(poster) {
      urls.append(poster)
    }
    return MediaItemBlurredBackdrop(urls: urls, placeholder: poster, cardColors: cardPictureColors)
#if os(macOS)
      .ignoresSafeArea(edges: .top)
#else
      .ignoresSafeArea()
#endif
  }
#endif

  /// The colours the card brought, for the picture the page draws first (backdrop, then a
  /// cover, then the poster): the mesh paints before any picture is fetched.
  /// Not the cover's when the hero turned the cover down.
  private var cardPictureColors: ArtworkColors? {
    let kinds = MediaItemHeroView.hasUnfitWide(itemModel.hero.mediaItem)
      ? ["backdrop", "poster"] : ["backdrop", "cover", "poster"]
    return itemModel.hero.externalMetadata
      .pictureColors(kinds: kinds, languages: ["und", "ru", "en"])
      .flatMap(ArtworkColors.init(rawValue:))
  }

  /// What the page sits on with `detailAmbientBackdropEnabled` off: the app background
  /// and nothing else — no still, no blur buffer, nothing decoded for it.
  private var genericBackground: some View {
    Color.Piratic.background
#if os(macOS)
      // Same reason as `ambientBackground`: ignoring horizontally paints under the
      // sidebar and makes every rail look clipped.
      .ignoresSafeArea(edges: .top)
#else
      .ignoresSafeArea()
#endif
  }

  private var ambientBackground: some View {
    ZStack {
      Color.Piratic.background
/// TODO IT MUST BE SAME IDENTICAL PICTURE - WIDE ONE. TVOS, IOS, MACOS, etc
      MediaItemPosterWash(url: URL(string: verticalCover(itemModel.hero.mediaItem.posters.medium)))
        .opacity(0.55)

      Color.Piratic.background.opacity(0.55)
    }
    .clipped()
#if os(macOS)
    // Horizontal ignore paints the wash under the sidebar and makes every rail
    // look clipped; keep the bleed on tvOS/iOS only.
    .ignoresSafeArea(edges: .top)
#else
    .ignoresSafeArea()
#endif
  }

#if os(tvOS)
  /// This title's picture for the stack's backdrop. The id is the title, so a payload
  /// that only adds a palette later animates in place rather than crossfading.
  /// Published even with no candidates: an unpublished key keeps the previous page's
  /// picture up, and an empty backdrop is what says "system background".
  private var tvBackdrop: PageBackdrop? {
    _ = coverLanguage
    let style = TitlePageBackgroundStyle(blurred: tvBackdropChosen, colors: tvColorBackdrop)
    return PageBackdrop(id: Route.backdropKey(itemID: itemModel.mediaItemId),
                        imageURLs: tvBackdropURLs,
                        placeholderURLs: backdropPlaceholders,
                        usesColors: style == .colors,
                        meshColors: style == .colors ? tvSeedColors : nil,
                        plainDetails: style == .none)
  }

  private var tvBackdropURLs: [URL] {
    MediaItemHeroView.backdropCandidates(for: itemModel.hero.mediaItem,
                                         preferredBackdropURL: itemModel.heroBackdropURL)
  }

  /// Colours for the page until the poster or the picture is in and gives its own
  /// (`ArtworkMesh`): remembered from an earlier download, else the card's.
  private var tvSeedColors: ArtworkColors? {
    (tvBackdropURLs + backdropPlaceholders).lazy.compactMap(Artwork.colors(for:)).first
      ?? cardPictureColors
  }

  /// The art the card that opened this page drew — its cover in the viewer's cover
  /// language, either size, then kino.pub's own — blurred under the hero until the
  /// backdrop is in. Nothing to fetch in the usual case: the card decoded it already.
  private var backdropPlaceholders: [URL] {
    let posters = itemModel.hero.mediaItem.posters
    guard itemModel.hasPaintedItem else { return [] }
    var seen = Set<String>()
    return [verticalCover(posters.medium), verticalCover(posters.big), posters.medium, posters.big]
      .filter { !$0.isEmpty && seen.insert($0).inserted }
      .compactMap(URL.init(string:))
  }
#endif

  /// The series' own pictures for an episode with no still: its backdrop, then kino.pub's wide
  /// cover as it is (the hero's limits on size and lettering are not a card's).
  private var episodeStandInURLs: [URL] {
    let item = itemModel.hero.mediaItem
    let wide = item.posters.wideURL.flatMap {
      URL(string: CoverArtwork.resolve(url: $0, kinopoiskID: item.kinopoisk))
    }
    guard let backdrop = itemModel.heroBackdropURL else { return [wide].compactMap(\.self) }
    return [backdrop, wide == backdrop ? nil : wide].compactMap(\.self)
  }

  /// kino.pub's trailer card: the hero's own backdrop first (the same URL, so a cache
  /// hit), then kino.pub's `wide` or its guess from the poster path.
  private var trailerStillURLs: [URL] {
    let item = itemModel.hero.mediaItem
    var urls = MediaItemHeroView.backdropCandidates(for: item, preferredBackdropURL: itemModel.heroBackdropURL)
    if let wide = item.posters.wideURL,
       let url = URL(string: CoverArtwork.resolve(url: wide, kinopoiskID: item.kinopoisk)),
       !urls.contains(url) {
      urls.append(url)
    }
    return urls
  }

  /// A vertical cover (`medium` / `big` / `small`) in the viewer's cover language.
  /// Wide art is left alone: this only runs when the caller already chose a poster size.
  private func verticalCover(_ url: String) -> String {
    _ = coverLanguage
    return CoverArtwork.resolve(url: url, kinopoiskID: itemModel.hero.mediaItem.kinopoisk)
  }


  /// soap4.me's film in our player («Где смотреть»'s soap4.me card), or a toast when it gives
  /// nothing.
  private func playSoap4meMovie() {
    Task { @MainActor in
      guard let video = await itemModel.resolver.soap4mePlayMovie() else {
        errorHandler.setMessage(String(localized: "MediaItem_Soap4mePlayFailed"))
        return
      }
#if os(macOS)
      PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
      openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
      navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
    }
  }

  /// The video a «Где смотреть» card found through Lampac (Rutube, VK Видео), or a toast.
  private func playLampacOffer(_ offer: LampacOffer) {
    Task { @MainActor in
      guard let video = await itemModel.resolver.lampacPlay(offer: offer) else {
        errorHandler.setMessage(String(localized: "MediaItem_LampacPlayFailed"))
        return
      }
#if os(macOS)
      PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
      openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
      navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
    }
  }

  // MARK: Other sources as versions

  /// The other sources of what Play opens — the film, or the episode Play would start —
  /// as rows of «Выберите версию» after kino.pub's (Sasha, 2026-12-13, card: «Выбор версии
  /// на каждом „Смотреть“», films and series alike). Each is listed only when it has it:
  /// soap4.me's files for the episode (its film: the «Где смотреть» offer), Filmix's voices,
  /// the sources the viewer's Lampac server found.
  private var versionSources: [VersionSource] {
    guard !itemModel.isExternal else { return [] }
    if itemModel.hero.mediaItem.isSeries {
      guard let schedule = itemModel.primaryEpisodeSchedule else { return [] }
      return versionSources(for: (schedule.seasonNumber, schedule.episodeNumber),
                            countsSeries: !itemModel.hero.mediaItem.isSeriesUnderWay)
    }
    return versionSources(for: nil)
  }

  /// The other sources of a film (nil) or of one episode (TMDB / TVmaze numbering): what
  /// «Выберите версию» lists for what Play opens, an episode's magnifying glass for that
  /// episode, and the player's failure alert for what failed. `countsSeries`: the page speaks
  /// of the series, so a row says how much of it the source has («10 серий»); where it speaks
  /// of an episode the row holds that episode's facts alone (Sasha 2026-12-23: «я же выбираю
  /// серию… надо по одной ней данные показывать»). `onExternalPage`: also on a page opened
  /// without Кинопаб, whose Play has no version list but whose episodes have their own sources.
  private func versionSources(for numbers: (season: Int, episode: Int)?,
                              countsSeries: Bool = false, onExternalPage: Bool = false) -> [VersionSource] {
    guard onExternalPage || !itemModel.isExternal else { return [] }
    var sources: [VersionSource] = []
#if DEBUG
    // `-PIRATICFixtureSource soap4me -PIRATICFixtureSourceStream <url>`: that source has it.
    if let id = DebugLaunch.fixtureSource, DebugLaunch.fixtureSourceStream != nil {
      return [VersionSource(id: id, name: id, play: { [itemModel] in
        playSource(failure: id) {
          await itemModel.playCopy(from: id, season: numbers?.season, episode: numbers?.episode)
        }
      }, resolve: Self.resolver(failure: id) { [itemModel] in
        await itemModel.playCopy(from: id, season: numbers?.season, episode: numbers?.episode)
      })]
    }
#endif
    let servers = serverSources(for: numbers, countsSeries: countsSeries)
    sources += servers.filter { $0.status != .missing }
    if let numbers {
      if let file = itemModel.resolver.soap4meDefaultFile(season: numbers.season, episode: numbers.episode) {
        // What the episode has on soap4.me (Sasha 2026-12-14: «по соап4ме озвучки не
        // пишешь»): its best quality, voice-over and/or original, subtitles; and the seasons.
        let files = itemModel.resolver.soap4meFiles[Soap4meSource.episodeKey(season: numbers.season, episode: numbers.episode)] ?? [file]
        let facts = soap4meFacts(files, opening: file)
        let extent = itemModel.resolver.soap4meExtent(season: numbers.season)
        var counted = LampacSourceFacts(state: .found)
        counted.seasons = extent.seasons
        counted.episodes = extent.episodes
        sources.append(VersionSource(
          id: "soap4me", name: "soap4.me",
          facts: facts, opening: soap4meFacts([file], opening: file),
          extent: countsSeries ? Self.lampacExtent(counted) : nil,
          play: { [itemModel] in
            playSource(failure: String(localized: "MediaItem_Soap4mePlayFailed")) {
              await itemModel.resolver.soap4mePlay(season: numbers.season, episode: numbers.episode)
            }
          },
          resolve: Self.resolver(failure: String(localized: "MediaItem_Soap4mePlayFailed")) { [itemModel] in
            await itemModel.resolver.soap4mePlay(season: numbers.season, episode: numbers.episode)
          }))
      }
    } else if let offer = itemModel.playback.watchOffers?.first(where: { $0.provider.id == "soap4me" }),
              itemModel.resolver.playsSoap4meInApp(offer) {
      sources.append(VersionSource(
        id: "soap4me", name: "soap4.me", play: { playSoap4meMovie() },
        resolve: Self.resolver(failure: String(localized: "MediaItem_Soap4mePlayFailed")) { [itemModel] in
          await itemModel.resolver.soap4mePlayMovie()
        }))
    }
    let filmixOpening = itemModel.resolver.filmixOpening(season: numbers?.season, episode: numbers?.episode)
    let filmixFiles = PlaybackResolver.filmixWithinReach(
      itemModel.resolver.filmixFiles(season: numbers?.season, episode: numbers?.episode))
    if let file = filmixOpening?.file ?? filmixFiles.first {
      var facts = TitlePlaybackFacts(sourceQuality: filmixOpening.map { TitlePlaybackFacts.mark(lines: $0.quality) },
                                     captions: false)
      facts.say(OpeningVoice(label: file.displayName, language: file.isUkrainian ? "uk" : nil))
      var extent: String?
      if let numbers, countsSeries {
        let found = itemModel.resolver.filmixExtent(season: numbers.season)
        var counted = LampacSourceFacts(state: .found)
        counted.seasons = found.seasons
        counted.episodes = found.episodes
        extent = Self.lampacExtent(counted)
      }
      sources.append(VersionSource(
        id: "filmix", name: "Filmix",
        facts: facts,
        detail: file.displayName,
        voices: filmixFiles.count,
        extent: extent,
        play: { [itemModel] in
          playFilmix { await itemModel.resolver.filmixPlay(season: numbers?.season, episode: numbers?.episode) }
        },
        resolve: { [itemModel] in
          let outcome = await itemModel.resolver.filmixPlay(season: numbers?.season, episode: numbers?.episode)
          if let video = outcome.video { return .play(video, .trailer) }
          return .failed(outcome.failure ?? String(localized: "MediaItem_FilmixPlayFailed"))
        }))
    }
    // Lampac is a server, not a source: each source it found is its own row, under that
    // service's name and mark (Sasha, 2026-12-13: «это независимые кнопки должны быть»).
    let itemID = itemModel.hero.mediaItem.id
    let factsOf = { (balancer: LampacBalancer) in
      itemModel.resolver.lampacFacts[balancer.playbackKey(itemID, season: numbers?.season, episode: numbers?.episode)]
    }
    let balancers = Self.oneAllohaRow(numbers == nil ? itemModel.resolver.lampacFilmBalancers : itemModel.resolver.lampacBalancers,
                                      facts: factsOf)
    var lampacMissing = servers.filter { $0.status == .missing }
    for balancer in balancers {
      let service = Self.lampacServiceID(balancer.id)
      // Rutube and VK search by name: a row only when a video named as the film turned up.
      if let offerID = Self.lampacSearchServices[balancer.id] {
        guard numbers == nil, let offer = itemModel.resolver.lampacOffers[offerID] else { continue }
        sources.append(VersionSource(
          id: service, name: balancer.name, play: { playLampacOffer(offer) },
          resolve: Self.resolver(failure: String(localized: "MediaItem_LampacPlayFailed")) { [itemModel] in
            await itemModel.resolver.lampacPlay(offer: offer)
          }))
        continue
      }
      // Filmix with its own row already: one «Filmix», the better of the two — Lampac's
      // when its check says more than our account gets (its 4K beside our guest SD).
      let found = itemModel.resolver.lampacFacts[balancer.playbackKey(itemID, season: numbers?.season, episode: numbers?.episode)]
      if let own = sources.firstIndex(where: { $0.id == service }) {
        // Only once Lampac's copy really has it: a quality it hasn't shown is no reason
        // (Sasha 2026-12-14: «не нашелся же а обман получается»).
        guard found?.state == .found,
              Self.qualityRank(found?.quality.map(Self.qualityMark)) > Self.qualityRank(sources[own].facts?.quality.first)
        else { continue }
        sources.remove(at: own)
      }
      // The row's name is always the service, a dub's studio is in its line (Sasha 2026-12-23:
      // «колдфилм это студия озвучки как раз а vibix видимо сервис»).
      let row = VersionSource(
        id: service, name: Self.lampacRowName(balancer),
        facts: Self.lampacRowFacts(balancer, found, voice: found.flatMap { itemModel.resolver.lampacOpeningVoice($0) },
                                   originalLanguage: itemModel.hero.externalMetadata.titleLanguages.originalKey),
        detail: Self.lampacRowDetail(found, isEpisode: numbers != nil),
        voices: found?.voices ?? 0,
        status: found == nil || found?.state == .checking ? .checking
          : (found?.state == .missing || found?.state == .noAnswer) ? .missing : .ready,
        extent: countsSeries ? found.flatMap(Self.lampacExtent) : nil,
        play: { [itemModel] in
          playSource(failure: String(localized: "MediaItem_LampacPlayFailed")) {
            await itemModel.resolver.lampacPlay(balancer: balancer, season: numbers?.season, episode: numbers?.episode)
          }
        },
        resolve: Self.resolver(failure: String(localized: "MediaItem_LampacPlayFailed")) { [itemModel] in
          // The list's row spins and says what went wrong: no toast under it.
          await itemModel.resolver.lampacPlay(balancer: balancer, season: numbers?.season, episode: numbers?.episode,
                                     announces: false)
        })
      // A source without the episode, or silent, goes below the ones that have it.
      if found?.state == .missing || found?.state == .noAnswer { lampacMissing.append(row) } else { sources.append(row) }
    }
    // VK Видео and Rutube, from the series' playlists (Sasha 2026-12-14). Their streams are
    // asked for by this device on play; both answer Russian addresses.
    if let numbers, let online = itemModel.resolver.onlineEpisodes {
      let services: [(id: String, name: String, seasons: [(Int, Int)])?] = [
        PlaybackResolver.playsVKVideo ? ("vkvideo", "VK Видео", online.vk.map { ($0.season, $0.episode) }) : nil,
        ("rutube", "Rutube", online.rutube.map { ($0.season, $0.episode) }),
      ]
      for case let service? in services where !service.seasons.isEmpty && !sources.contains(where: { $0.id == service.id }) {
        let has = service.seasons.contains { $0.0 == numbers.season && $0.1 == numbers.episode }
        var counted = LampacSourceFacts(state: has ? .found : .missing)
        counted.seasons = Array(Set(service.seasons.map(\.0))).sorted()
        counted.episodes = service.seasons.filter { $0.0 == numbers.season }.count
        let row = VersionSource(
          id: service.id, name: service.name,
          detail: has ? nil : String(localized: "VersionPicker_NoEpisode"),
          status: has ? .ready : .missing,
          extent: countsSeries ? Self.lampacExtent(counted) : nil,
          play: { [itemModel] in
            playSource(failure: String(localized: "MediaItem_OnlinePlayFailed")) {
              await itemModel.resolver.onlinePlay(service: service.id, season: numbers.season, episode: numbers.episode)
            }
          },
          resolve: Self.resolver(failure: String(localized: "MediaItem_OnlinePlayFailed")) { [itemModel] in
            await itemModel.resolver.onlinePlay(service: service.id, season: numbers.season, episode: numbers.episode)
          })
        if has { sources.append(row) } else { lampacMissing.append(row) }
      }
    }
    let addons = addonSources(for: numbers)
    sources += addons.filter { $0.status != .missing }
    lampacMissing += addons.filter { $0.status == .missing }
    // Several Lampac modules are one service (three of them HDRezka): the row that has it, or
    // is still asking, stands for the ones that don't.
    sources = VersionSource.onePerService(sources + lampacMissing)
    if numbers == nil, itemModel.isConcert { sources += concertSources(besides: Set(sources.map(\.id))) }
    // Then the services «Где смотреть» knows (Иви, Кинопоиск, Okko…): each opens in its own
    // app or site (Sasha 2026-12-14: «наш сервер отвечает за где смотреть… в конец можно их
    // вставлять»). Searches by name (Rutube, VK) are not a copy of this episode: left out.
    let listed = Set(sources.map(\.id))
    // One row per service: Paramount+ comes as seven channels and plans.
    var families = Set<String>()
    // Russian services first (Иви, Кинопоиск, Okko, Кион…), then the ones abroad; each
    // group keeps the worker's order.
    let offers = itemModel.playback.watchOffers ?? []
    let russianFirst = offers.filter { $0.countries.contains("RU") } + offers.filter { !$0.countries.contains("RU") }
    for offer in russianFirst {
      let id = offer.provider.id
      let family = String(offer.provider.name.lowercased().prefix { $0 != " " }.filter(\.isLetter))
      guard families.insert(family.isEmpty ? id : family).inserted else { continue }
      guard !listed.contains(id), !["kinopub", "soap4me", "filmix"].contains(id),
            !offer.kinds.contains(.search) || offer.kinds.count > 1,
            !offer.isSearchLink, let url = offer.url else { continue }
      sources.append(VersionSource(
        id: id, name: offer.provider.name,
        detail: WatchOfferText.line(offer),
        opensOutside: true,
        logo: offer.provider.logo,
        play: { openURL(url) }))
    }
    return sources
  }

  /// A concert's VK Видео, Rutube and Яндекс (Sasha 2026-12-23: «не думаю что концерты где-то
  /// еще будут кроме ВК видео рутуба и Яндекса … их карточки можно не убирать если не
  /// нашлось»): the upload the live search found, else the service's own search; always there.
  private func concertSources(besides listed: Set<String>) -> [VersionSource] {
    let offers = itemModel.playback.watchOffers ?? []
    let online = itemModel.whereToWatchFeed.online.keepingSavedPages(of: offers)
    var rows: [VersionSource] = []
    for id in WhereToWatchPreferences.onlineProviders where !listed.contains(id) {
      guard let offer = offers.first(where: { $0.provider.id == id }) else { continue }
      var detail: String?
      var status = VersionSourceStatus.ready
      var url = offer.url
      switch online[id] {
      case .found(let found, let page)?:
        detail = found
        url = page ?? url
      case .checking?:
        status = .checking
      default:
        break
      }
      guard let url else { continue }
      rows.append(VersionSource(id: id, name: offer.provider.name, detail: detail, status: status,
                                opensOutside: true, logo: offer.provider.logo, play: { openURL(url) }))
    }
    if let yandex = offers.first(where: { WhereToWatchPreferences.isYandex($0) }), !listed.contains(yandex.provider.id),
       let url = yandex.url {
      rows.append(VersionSource(id: yandex.provider.id, name: yandex.provider.name, detail: WatchOfferText.line(yandex),
                                opensOutside: true, logo: yandex.provider.logo, play: { openURL(url) }))
    }
    return rows
  }

  /// Quality (Lampac's check, else the source's files), the voice it opens with, CC.
  private static func lampacRowFacts(_ balancer: LampacBalancer, _ found: LampacSourceFacts?, voice: String?,
                                     originalLanguage: String?) -> TitlePlaybackFacts? {
    // No quality before the source has shown it has the film or episode.
    guard let found, found.state == .found else { return nil }
    var facts = TitlePlaybackFacts(sourceQuality: found.quality.map(Self.qualityMark), captions: found.subtitles)
    facts.say(voice.flatMap { lampacVoice($0, balancer: balancer, originalLanguage: originalLanguage) })
    return facts.isEmpty ? nil : facts
  }

  /// The voice as Кинопаб's row says it. The source's own name is no studio.
  static func lampacVoice(_ label: String, balancer: LampacBalancer, originalLanguage: String? = nil) -> OpeningVoice? {
    OpeningVoice(label: label, titleOriginal: originalLanguage, besides: [balancer.name, lampacRowName(balancer)])
  }

  /// Phantom, Aladin, Spectre and Mirage are four ways into one catalogue, Alloha's
  /// (api.apbugall.org in Lampac's modules): one row «Alloha» with the best of them.
  private static let allohaModules: Set<String> = ["alloha", "phantom", "aladin", "spectre", "mirage"]

  static func lampacRowName(_ balancer: LampacBalancer) -> String {
    allohaModules.contains(balancer.id) ? "Alloha" : balancer.name
  }

  /// Keeps one Alloha module, at the first one's place: the one that found the most (found,
  /// then its quality), else one still checking, else the first.
  static func oneAllohaRow(_ balancers: [LampacBalancer], facts: (LampacBalancer) -> LampacSourceFacts?) -> [LampacBalancer] {
    let family = balancers.filter { allohaModules.contains($0.id) }
    guard family.count > 1 else { return balancers }
    func score(_ balancer: LampacBalancer) -> Int {
      let found = facts(balancer)
      switch found?.state {
      case .found: return 100 + qualityRank(found?.quality.map(qualityMark))
      case .checking, nil: return 50
      case .missing, .noAnswer: return 0
      }
    }
    var best = family[0]
    for candidate in family.dropFirst() where score(candidate) > score(best) { best = candidate }
    var placed = false
    return balancers.compactMap { balancer in
      guard allohaModules.contains(balancer.id) else { return balancer }
      guard !placed else { return nil }
      placed = true
      return best
    }
  }

  /// «Сезоны 1–2» where the source has several seasons, «7 серий» for one.
  private static func lampacExtent(_ found: LampacSourceFacts) -> String? {
    guard found.state == .found || !found.seasons.isEmpty else { return nil }
    if found.seasons.count > 1, let first = found.seasons.first, let last = found.seasons.last {
      return String(format: String(localized: "VersionPicker_Seasons"), first, last)
    }
    guard found.episodes > 0 else { return nil }
    return String(format: String(localized: "VersionPicker_EpisodeCount"), found.episodes)
  }

  private static func lampacRowDetail(_ found: LampacSourceFacts?, isEpisode: Bool) -> String? {
    switch found?.state {
    case .checking: String(localized: "VersionPicker_Checking")
    case .missing: String(localized: isEpisode ? "VersionPicker_NoEpisode" : "VersionPicker_NoFilm")
    case .noAnswer: String(localized: "VersionPicker_NoAnswer")
    case .found, nil: nil
    }
  }

  /// Lampac's module ids that search by name and answer with a «Где смотреть» offer.
  private static let lampacSearchServices = ["rutubemovie": "rutube", "vkmovie": "vkvideo"]

  /// A Lampac module as the service whose mark it shows (PiraticUI watch/{id}); any other
  /// module's mark is watch/{module id} (phantom, collaps, veoveo…), its initial until drawn.
  private static func lampacServiceID(_ module: String) -> String {
    VersionSourceMemory.lampacServiceID(module)
  }

  /// The viewer's Plex and Jellyfin servers: a row each, in the shape of Кинопаб's — quality,
  /// the voice, CC — once its file is known.
  private func serverSources(for numbers: (season: Int, episode: Int)?, countsSeries: Bool) -> [VersionSource] {
    itemModel.resolver.serverTitles.map { title in
      let id = title.source.kind.rawValue
      let key = PlaybackResolver.ServerFileKey(sourceID: id, season: numbers?.season, episode: numbers?.episode)
      let has = itemModel.resolver.serverHas(id, season: numbers?.season, episode: numbers?.episode)
      let file = itemModel.resolver.serverFiles[key]
      var facts: TitlePlaybackFacts?
      var files: [VersionSourceFile] = []
      var detail: String?
      var status = VersionSourceStatus.ready
      switch file {
      case _ where !has, .missing:
        detail = String(localized: numbers == nil ? "VersionPicker_NoFilm" : "VersionPicker_NoEpisode")
        status = .missing
      case .noAnswer:
        detail = String(localized: "VersionPicker_NoAnswer")
        status = .missing
      case .checking:
        detail = String(localized: "VersionPicker_Checking")
        status = .checking
      case .found(let copies):
        guard let best = MediaServerCopy.best(copies) else { break }
        facts = Self.serverFacts(best, titleID: itemModel.hero.mediaItem.id, quality: best.qualityMark)
        guard copies.count > 1 else { break }
        files = zip(copies, MediaServerCopy.notes(copies, voices: false)).map { copy, note in
          // «HD» is said of 1080 and 720 lines alike: beside other files the smaller says its own.
          var facts = Self.serverFacts(copy, titleID: itemModel.hero.mediaItem.id,
                                       quality: copy.lines == 720 ? TitlePlaybackItems.typedQuality : copy.qualityMark)
          facts.note = note
          return VersionSourceFile(id: copy.id, edition: copy.edition, facts: facts,
                            resolve: { [itemModel] in
            await itemModel.resolver.serverPlay(id, season: numbers?.season, episode: numbers?.episode, file: copy).alternative
          })
        }
      case nil:
        break
      }
      var extent: String?
      if let numbers, countsSeries {
        let found = itemModel.resolver.serverExtent(id, season: numbers.season)
        var counted = LampacSourceFacts(state: .found)
        counted.seasons = found.seasons
        counted.episodes = found.episodes
        extent = Self.lampacExtent(counted)
      }
      return VersionSource(
        id: id, name: title.source.kind.title, facts: facts,
        opening: serverOpeningFacts(id, season: numbers?.season, episode: numbers?.episode), detail: detail, status: status, extent: extent,
        files: files,
        play: { [itemModel] in
          Task { @MainActor in
            playResolved(await itemModel.resolver.serverPlay(id, season: numbers?.season, episode: numbers?.episode).alternative)
          }
        },
        resolve: { [itemModel] in
          await itemModel.resolver.serverPlay(id, season: numbers?.season, episode: numbers?.episode).alternative
        })
    }
  }

  /// The plugins added by a link, a row each; one with several streams has a row for every one,
  /// in the plugin's own words.
  private func addonSources(for numbers: (season: Int, episode: Int)?) -> [VersionSource] {
    let resolver = itemModel.resolver
    return resolver.addonProviders.map { provider in
      let id = provider.id.rawValue
      let answer = resolver.addonAnswer(id, season: numbers?.season, episode: numbers?.episode)
      let streams = answer?.streams ?? []
      var detail: String?
      var status = VersionSourceStatus.ready
      switch answer {
      case .checking, nil:
        detail = String(localized: "VersionPicker_Checking")
        status = .checking
      case .missing:
        detail = String(localized: numbers == nil ? "VersionPicker_NoFilm" : "VersionPicker_NoEpisode")
        status = .missing
      case .noAnswer:
        detail = String(localized: "VersionPicker_NoAnswer")
        status = .missing
      case .found:
        detail = streams.first.flatMap(provider.words)
      }
      let resolve = { @MainActor [itemModel] (stream: PlaybackStream?) async -> PlaybackAlternatives.Outcome in
        await Self.addonOutcome(itemModel.resolver, id, season: numbers?.season, episode: numbers?.episode, stream: stream)
      }
      let remembered = VersionSourceMemory.voice(for: itemModel.hero.mediaItem.id)
      return VersionSource(
        id: id, name: provider.displayName,
        facts: streams.max { ($0.quality ?? .sd) < ($1.quality ?? .sd) }.flatMap(Self.addonFacts),
        opening: AddonProvider.choice(from: streams, remembered: remembered).flatMap(Self.addonFacts),
        detail: detail, status: status,
        files: streams.count < 2 ? [] : streams.map { stream in
          VersionSourceFile(id: stream.key, edition: provider.words(for: stream),
                            facts: Self.addonFacts(stream) ?? TitlePlaybackFacts(sourceQuality: nil, captions: false),
                            resolve: { await resolve(stream) })
        },
        logo: provider.addon.manifest.logo,
        play: { Task { @MainActor in playResolved(await resolve(nil)) } },
        resolve: { await resolve(nil) })
    }
  }

  private static func addonOutcome(_ resolver: PlaybackResolver, _ id: String, season: Int?, episode: Int?,
                                   stream: PlaybackStream? = nil) async -> PlaybackAlternatives.Outcome {
    if let video = await resolver.addonPlay(id, season: season, episode: episode, stream: stream) {
      return .play(video, .trailer)
    }
    let isSilent = resolver.addonAnswer(id, season: season, episode: episode) == .noAnswer
    return .failed(isSilent ? RememberedSourcePlayback.noAnswer(id) : RememberedSourcePlayback.noVideo(id))
  }

  /// What a plugin's stream says of itself as marks; nil when it says nothing.
  private static func addonFacts(_ stream: PlaybackStream) -> TitlePlaybackFacts? {
    let quality: String? = switch stream.quality {
    case .uhd: "4K"
    case .fullHD, .hd: "HD"
    case .sd: "SD"
    case nil: nil
    }
    var facts = TitlePlaybackFacts(sourceQuality: quality, captions: !stream.subtitles.isEmpty)
    if let size = stream.size, size > 0 { facts.note = ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    return facts.isEmpty ? nil : facts
  }

  /// soap4.me's line: the best quality and the subtitles of `files`, the voice of the one that
  /// opens. Written like Кинопаб's (Sasha: «DUB Рус»): soap4.me's voice-over is a Russian dub,
  /// «Рус · DUB»; the original sound by its own short name («Eng»), or «Ориг».
  private func soap4meFacts(_ files: [Soap4mePlayback.File], opening file: Soap4mePlayback.File) -> TitlePlaybackFacts {
    var facts = TitlePlaybackFacts(sourceQuality: Self.soap4meQualityMark(files.map(\.quality).max() ?? file.quality),
                                   captions: files.contains { $0.translate == 2 || $0.translate == 3 })
    let voiced = file.translate == 3 || file.translate == 4
    facts.say(voiced ? OpeningVoice(language: OpeningVoice.shortLanguage("ru"), voicing: "DUB")
                : OpeningVoice(language: itemModel.hero.externalMetadata.titleLanguages.originalKey
                                 .flatMap(OpeningVoice.shortLanguage) ?? AudioTracks.originalLanguageShortName))
    return facts
  }

  /// What the server opens without a pick: the very file and picture, with its length. Nil
  /// until it has answered (`probeServers`).
  private func serverOpeningFacts(_ id: String, season: Int?, episode: Int?) -> TitlePlaybackFacts? {
    guard let (copy, quality) = itemModel.resolver.serverOpening(id, season: season, episode: episode) else { return nil }
    var facts = Self.serverFacts(copy, titleID: itemModel.hero.mediaItem.id,
                                 quality: quality.map { TitlePlaybackFacts.mark(lines: $0.lines) } ?? copy.qualityMark)
    // A picture the server makes smaller loses its HDR.
    if quality != nil { facts.range = nil }
    facts.runtime = Self.runtimeText(copy.duration)
    return facts
  }

  private static func runtimeText(_ seconds: TimeInterval?) -> String? {
    guard let seconds, seconds > 0 else { return nil }
    return RuntimeText(seconds: seconds).formatted(MediaItemHeroView.runtimeLength)
  }

  /// A server's file as marks: its quality and HDR, the voice it opens with, CC.
  private static func serverFacts(_ copy: MediaServerCopy, titleID: Int, quality: String?) -> TitlePlaybackFacts {
    var line = TitlePlaybackFacts(sourceQuality: quality, captions: copy.hasSubtitles)
    line.range = copy.range
    // The voice `MediaServers.video` asks for.
    let voice = copy.voice(picked: VersionSourceMemory.voice(for: titleID), languages: PlaybackLanguageList.languages(.audio))
    line.say(copy.openingVoice(voice))
    return line
  }

  /// «Выберите версию» opened: ask each Lampac source what it has for what Play opens.
  private func probeVersionSources() {
    if itemModel.hero.mediaItem.isSeries {
      guard let schedule = itemModel.primaryEpisodeSchedule else { return }
      itemModel.resolver.probeLampac(season: schedule.seasonNumber, episode: schedule.episodeNumber)
      itemModel.resolver.probeServers(season: schedule.seasonNumber, episode: schedule.episodeNumber)
      itemModel.resolver.probeAddons(season: schedule.seasonNumber, episode: schedule.episodeNumber)
    } else {
      itemModel.resolver.probeLampac(season: nil, episode: nil)
      itemModel.resolver.probeServers(season: nil, episode: nil)
      itemModel.resolver.probeAddons(season: nil, episode: nil)
    }
  }

  /// Another source's video for the player's failure alert, or the source's «не отдал».
  private static func resolver(failure: String, _ resolve: @escaping @MainActor () async -> ExternalVideo?)
    -> @MainActor () async -> PlaybackAlternatives.Outcome {
    {
      guard let video = await resolve() else { return .failed(failure) }
      return .play(video, .trailer)
    }
  }

  /// The player's failure alert for this page's title: the other sources that have the film
  /// or episode that failed (the rows of «Выберите версию» that play here and haven't said
  /// they lack it), best first, and kino.pub's own when another source failed.
  private func playbackAlternatives(for failed: any PlayableItem) -> [PlaybackAlternatives.Alternative] {
    let found = PlaybackAlternatives.numbers(of: failed)
    guard found.isTitle else { return [] }
    let external = failed as? ExternalVideo
    var numbers = found.season.flatMap { season in found.episode.map { (season: season, episode: $0) } }
    // kino.pub's own episode carries its season block's numbers; the other sources want the
    // official ones (a block «1» can be season 14).
    if external == nil, let kino = numbers {
      guard let official = itemModel.officialNumbers(kinoSeason: kino.season, episode: kino.episode) else { return [] }
      numbers = official
    }
    let failedSource = external.flatMap(sourceID(of:))
    // Found ones first, best quality first, as «Выберите версию» orders them; then the ones
    // still being asked.
    let candidates = versionSources(for: numbers).enumerated()
      .filter { !$0.element.opensOutside && $0.element.status != .missing && $0.element.id != failedSource }
      .sorted { lhs, rhs in
        let left = (lhs.element.status == .ready ? 0 : 1, -Self.qualityRank(lhs.element.facts?.quality.first), lhs.offset)
        let right = (rhs.element.status == .ready ? 0 : 1, -Self.qualityRank(rhs.element.facts?.quality.first), rhs.offset)
        return left < right
      }
      .map(\.element)
    var list: [PlaybackAlternatives.Alternative] = []
    if external != nil, let kinoPub = kinoPubPlayable(numbers) {
      list.append(PlaybackAlternatives.Alternative(id: VersionSourceMemory.kinoPub,
                                                   title: String(localized: "Player_FailurePlayOnKinoPub")) {
        .play(kinoPub, .media)
      })
    }
    for source in candidates {
      guard let resolve = source.resolve else { continue }
      list.append(PlaybackAlternatives.Alternative(
        id: source.id, title: String(format: String(localized: "Player_FailurePlayOn"), source.name), resolve: resolve))
    }
    return list
  }

  /// The «Выберите версию» row id of the source another source's video came from, by its
  /// `sourceKey` (`filmix-…`, `soap4me…`, `lampac-{module}-…`, `online-vk-…`, `online-rutube-…`).
  private func sourceID(of video: ExternalVideo) -> String? {
    let key = video.sourceKey
    if key.hasPrefix("lampac-") {
      let module = itemModel.resolver.lampacBalancers.map(\.id).filter { key.hasPrefix("lampac-\($0)-") }.max { $0.count < $1.count }
      if let module { return Self.lampacServiceID(module) }
    }
    return VersionSourceMemory.id(forSourceKey: key)
  }

  /// Next official episode in the source last picked (and its voice), for auto-play.
  private func nextEpisodeFromRememberedSource(after item: any PlayableItem) async -> PlaybackAlternatives.Outcome? {
    let found = PlaybackAlternatives.numbers(of: item)
    guard found.isTitle, let season = found.season, let episode = found.episode else { return nil }
    let official: (season: Int, episode: Int)
    if item is ExternalVideo {
      official = (season, episode)
    } else {
      guard let mapped = itemModel.officialNumbers(kinoSeason: season, episode: episode) else { return nil }
      official = mapped
    }
    guard let next = OfficialEpisodeAdvance.next(
      afterSeason: official.season, episode: official.episode,
      schedule: itemModel.seasons.officialEpisodes,
      policy: PlaybackPreferences.policy
    ) else { return nil }
    let titleID = itemModel.hero.mediaItem.id
    let sourceID = VersionSourceMemory.last(for: titleID)
    if sourceID == nil || sourceID == VersionSourceMemory.kinoPub {
      guard let kinoPub = itemModel.kinoPubEpisode(season: next.season, episode: next.episode) else { return nil }
      return .play(kinoPub, .media)
    }
    let sources = versionSources(for: (next.season, next.episode), onExternalPage: true)
    guard let source = sources.first(where: { $0.id == sourceID }), let resolve = source.resolve else {
      return nil
    }
    return await resolve()
  }

  /// An episode picked in the player's own list, from the source that plays there now.
  private func episodeFromSource(of playing: ExternalVideo, season: Int,
                                 episode: Int) async -> PlaybackAlternatives.Outcome {
    // Its name and Кинопаб's place for it come with the season.
    await itemModel.ensureOfficialSeasonSchedule(season)
    let id = sourceID(of: playing)
    guard let source = versionSources(for: (season, episode), onExternalPage: true).first(where: { $0.id == id }),
          let resolve = source.resolve else {
      return .failed(String(format: String(localized: "SourceUnavailable_NoVideo"),
                            id.map(VersionSourceMemory.name) ?? playing.name ?? ""))
    }
    return await resolve()
  }

  /// kino.pub's own film or episode (official numbering), when this page has it to play.
  private func kinoPubPlayable(_ numbers: (season: Int, episode: Int)?) -> (any PlayableItem)? {
    guard !itemModel.isExternal else { return nil }
    let item = itemModel.hero.mediaItem
    guard let numbers else {
      return item.isSeries || (item.videos ?? []).isEmpty ? nil : item
    }
    return itemModel.kinoPubEpisode(season: numbers.season, episode: numbers.episode)
  }

  /// «2160p» / «1080p» / «480p» as the badges the hero draws: 4K, HD, SD (`badges/`).
  private static func qualityMark(_ label: String) -> String {
    let lower = label.lowercased()
    if lower.hasPrefix("4k") || lower.contains("2160") { return "4K" }
    let lines = Int(lower.prefix { $0.isNumber }) ?? 0
    return lines >= 720 ? "HD" : "SD"
  }

  private static func qualityRank(_ mark: String?) -> Int {
    switch mark { case "4K": 3; case "HD", "720p": 2; case "SD", "480p": 1; default: 0 }
  }

  /// soap4.me's quality number as the hero's quality mark.
  private static func soap4meQualityMark(_ quality: Int) -> String? {
    switch quality {
    case 4: "4K"
    case 2, 3: "HD"
    case 1: "SD"
    default: nil
    }
  }

  /// Another source's stream in our player, or a toast when it gives none.
  private func playSource(failure: String, _ resolve: @escaping @MainActor () async -> ExternalVideo?) {
    Task { @MainActor in
      guard let video = await resolve() else {
        errorHandler.setMessage(failure)
        return
      }
      showExternalPlayer(video)
    }
  }

  private func playFilmix(_ resolve: @escaping @MainActor () async -> PlaybackResolver.FilmixPlayOutcome) {
    Task { @MainActor in
      let outcome = await resolve()
      guard let video = outcome.video else {
        errorHandler.setMessage(outcome.failure ?? String(localized: "MediaItem_FilmixPlayFailed"))
        return
      }
      showExternalPlayer(video)
    }
  }

  /// A «Где смотреть» card on the page: it spins until its video is ready, a toast when the
  /// source gives nothing. The popup's rows load in place instead (`WhereToWatchSheet`).
  private func playResolved(_ outcome: PlaybackAlternatives.Outcome) {
    switch outcome {
    case .failed(let text): errorHandler.setMessage(text)
    case .serverFailed(let failure):
      if failure.players.isEmpty { errorHandler.setMessage(failure.text) } else { serverFailure = failure }
    case .play(let item, _):
      guard let video = item as? ExternalVideo else {
        navigationState.push(.player(item, token: UUID()))
        return
      }
      showExternalPlayer(video)
    }
  }

  /// The account a service of the hero's «Где смотреть» needs first; the popup elsewhere
  /// knows it itself.
  private var whereToWatchSignIn: ((WatchOffer) -> WatchSignIn?)? {
#if os(tvOS)
    { [itemModel] in itemModel.resolver.watchSignIn(for: $0) }
#else
    nil
#endif
  }

  /// The popup's sources that play here: the page's own row's, read inside the popup (Sasha
  /// 2026-12-26: a series' popup had none of the Lampac sources its row showed).
  private var heroWhereToWatchSources: () -> [VersionSource] {
#if os(tvOS)
    { [] }
#else
    { whereToWatchRowSources }
#endif
  }

  /// What the hero's «Где смотреть» lists: on Apple TV the row's own list.
  private var heroWatchOffers: [WatchOffer]? {
#if os(tvOS)
    itemModel.tvWatchOffers
#else
    itemModel.playback.watchOffers
#endif
  }

#if os(tvOS)
  private func playOnline(_ offer: WatchOffer) async {
    var page = offer.url
    var failure = String(localized: "MediaItem_OnlinePlayFailed")
    await itemModel.resolver.ensureOnlineEpisodes()
    guard !Task.isCancelled else { return }
    switch itemModel.resolver.onlineChoice(offer) {
    case .noEpisode(let season, let episode):
      errorHandler.setMessage(String(format: String(localized: "MediaItem_ServerNoEpisode"),
                                     offer.provider.name, season, episode))
      return
    case .pick(let pick):
      let video = await itemModel.resolver.onlinePlay(pick)
      guard !Task.isCancelled else { return }
      if let video { return showExternalPlayer(video) }
      page = pick.video.page
      // This build never asked VK for a stream, so VK refused nothing: only its app was missing.
      if case .vk = pick.video, !PlaybackResolver.playsVKVideo {
        failure = String(format: String(localized: "WhereToWatch_AppNotOpened"), offer.provider.name)
      }
    case .pageOnly:
      failure = String(format: String(localized: "WhereToWatch_AppNotOpened"), offer.provider.name)
    }
    if let page, await WatchServiceApp.open(page) { return }
    errorHandler.setMessage(failure)
  }
#endif

  private func playServiceInApp(_ offer: WatchOffer) async {
#if os(tvOS)
    // VK Видео and Rutube play in our player; refused here (abroad), their own app opens the
    // video where it is installed (Sasha 2026-12-25: «хотя бы ин апп ссылками»).
    if WhereToWatchPreferences.onlineProviders.contains(offer.provider.id),
       itemModel.resolver.lampacOffers[offer.provider.id] == nil {
      return await playOnline(offer)
    }
#endif
    let outcome = await resolveServiceInApp(offer)
    // Menu, or another card, called it off.
    guard !Task.isCancelled else { return }
    playResolved(outcome)
  }

  /// Play on a page opened without Кинопаб (Sasha, 2026-12-25, card «Сразу включать, значок ▶»):
  /// the film, or the episode to go on with, from a connected source that has it. The source
  /// last picked for the title goes first. Nil when none has it.
  private var connectedSource: ConnectedSource? {
    guard itemModel.isExternal, !itemModel.hero.isUnreleased else { return nil }
    // Read so that a closed player's new place, voice or file is named here at once.
    _ = ExternalPlaybackChanges.shared.revision
    var sources: [ConnectedSource] = []
    let isSeries = itemModel.hero.mediaItem.isSeriesTitle
    let kept = itemModel.downloadedVideos
    // A film on the device plays from it, whether its source answers or not.
    if !isSeries, let film = kept.first, let id = VersionSourceMemory.id(forSourceKey: film.sourceKey) {
      return ConnectedSource(id: id, play: { showExternalPlayer(film) })
    }
    for title in itemModel.resolver.serverTitles {
      let offer = WatchOffer.server(title.source.kind)
      let id = offer.provider.id
      var numbers: EpisodeNumbers?
      if isSeries {
        guard let next = itemModel.resolver.serverEpisodeToPlay(id),
              itemModel.resolver.serverHas(id, season: next.season, episode: next.episode) else { continue }
        numbers = EpisodeNumbers(season: next.season, episode: next.episode)
      }
      sources.append(ConnectedSource(id: id, episode: numbers, server: title,
                                     play: { playResolved(await resolveFromServer(offer)) }))
    }
    if authState.userState == .authorized {
      if !isSeries, case .found(let film)? = itemModel.playback.kinoPubCopy, film.videos?.isEmpty == false {
        sources.append(ConnectedSource(id: VersionSourceMemory.kinoPub, play: { playResolved(.play(film, .media)) }))
      } else if isSeries, let next = itemModel.kinoPubCopyNext {
        sources.append(ConnectedSource(id: VersionSourceMemory.kinoPub,
                                       episode: EpisodeNumbers(season: next.season, episode: next.episode),
                                       play: { playResolved(.play(next.item, .media)) }))
      }
    }
    if isSeries {
      if itemModel.resolver.canPlayFromSoap4me, itemModel.resolver.soap4meFiles.contains(where: { !$0.value.isEmpty }) {
        let next = itemModel.resolver.soap4meNextEpisode
        sources.append(ConnectedSource(id: "soap4me",
                                       episode: next.map { EpisodeNumbers(season: $0.season, episode: $0.episode) },
                                       play: { playResolved(await resolveSoap4meSeries()) }))
      }
    } else if let offer = itemModel.playback.watchOffers?.first(where: { $0.provider.id == "soap4me" }),
              itemModel.resolver.playsSoap4meInApp(offer) {
      sources.append(ConnectedSource(id: "soap4me", play: { playResolved(await resolveServiceInApp(offer)) }))
    }
    let addonNumbers = isSeries ? externalEpisodeToPlay : nil
    if !isSeries || addonNumbers != nil {
      for provider in itemModel.resolver.addonProviders {
        let id = provider.id.rawValue
        guard case .found? = itemModel.resolver.addonAnswer(id, season: addonNumbers?.season, episode: addonNumbers?.episode)
        else { continue }
        sources.append(ConnectedSource(id: id, episode: addonNumbers, play: { [itemModel] in
          playResolved(await Self.addonOutcome(itemModel.resolver, id, season: addonNumbers?.season,
                                               episode: addonNumbers?.episode))
        }))
      }
    }
    // No source answers: what of the series is on the device.
    if isSeries, sources.isEmpty {
      let videos = Dictionary(kept.compactMap { video in
        video.officialEpisode.map { (Soap4meSource.episodeKey(season: $0.season, episode: $0.episode), video) }
      }, uniquingKeysWith: { first, _ in first })
      let last = ExternalTitleProgress.last(titleID: itemModel.hero.mediaItem.id)
      if let next = PlaybackResolver.episodeToPlay(in: Array(videos.keys), last: last),
         let video = videos[Soap4meSource.episodeKey(season: next.season, episode: next.episode)],
         let id = VersionSourceMemory.id(forSourceKey: video.sourceKey) {
        return ConnectedSource(id: id, episode: EpisodeNumbers(season: next.season, episode: next.episode),
                               play: { showExternalPlayer(video) })
      }
    }
    let last = VersionSourceMemory.last(for: itemModel.hero.mediaItem.id)
    return sources.first { $0.id == last } ?? sources.first
  }

  /// The source «Продолжить» goes on in on a page with Кинопаб, where it is asked about the
  /// episode only on demand (a server, Lampac's): the line above the button names its file.
  private var rememberedSourceProbe: RememberedSourceProbe? {
    let item = itemModel.hero.mediaItem
    guard !itemModel.isExternal, case .resume = item.playbackButtonContent,
          let last = VersionSourceMemory.last(for: item.id), last != VersionSourceMemory.kinoPub else { return nil }
    var numbers: EpisodeNumbers?
    if item.isSeries {
      guard let schedule = itemModel.primaryEpisodeSchedule else { return nil }
      numbers = EpisodeNumbers(season: schedule.seasonNumber, episode: schedule.episodeNumber)
    }
    let resolver = itemModel.resolver
    return RememberedSourceProbe(
      source: last, episode: numbers, servers: resolver.serverTitles.filter { $0.source.kind.rawValue == last },
      modules: resolver.lampacBalancers.map(\.id).filter { VersionSourceMemory.lampacServiceID($0) == last },
      addons: resolver.addonProviders.map(\.id.rawValue).filter { $0 == last })
  }

  private struct RememberedSourceProbe: Hashable {
    let source: String
    let episode: EpisodeNumbers?
    let servers: [MediaServerTitle]
    let modules: [String]
    let addons: [String]
  }

  /// The episode the page's «Где смотреть» speaks of: the one Play opens. Nil for a film, and
  /// for a series while it is not known.
  private var whereToWatchRowEpisode: EpisodeNumbers? {
    if let next = itemModel.primaryEpisodeNumbers { return EpisodeNumbers(season: next.season, episode: next.episode) }
    guard itemModel.isExternal else { return nil }
    return connectedSource?.episode ?? externalEpisodeToPlay
  }

  /// The episode to go on with on a page without Кинопаб, by the official list and the place
  /// kept here, whatever source has it.
  private var externalEpisodeToPlay: EpisodeNumbers? {
    guard let next = itemModel.resolver.filmixEpisodeToPlay ?? PlaybackResolver.episodeToPlay(
      in: itemModel.officialEpisodes.map { "\($0.seasonNumber)x\($0.episodeNumber)" },
      last: ExternalTitleProgress.last(titleID: itemModel.hero.mediaItem.id)) else { return nil }
    return EpisodeNumbers(season: next.season, episode: next.episode)
  }

#if os(tvOS)
  private struct ExternalAddonProbe: Hashable {
    let episode: EpisodeNumbers?
    let addons: [String]
  }

  private var externalAddonProbe: ExternalAddonProbe? {
    let addons = itemModel.resolver.addonProviders.map(\.id.rawValue)
    guard itemModel.isExternal, !addons.isEmpty else { return nil }
    let episode = itemModel.hero.mediaItem.isSeriesTitle ? externalEpisodeToPlay : nil
    if itemModel.hero.mediaItem.isSeriesTitle, episode == nil { return nil }
    return ExternalAddonProbe(episode: episode, addons: addons)
  }
#endif

#if !os(tvOS)
  /// soap4.me has the series but not the episode its card would open.
  private var soap4meLacksRowEpisode: Bool {
    let resolver = itemModel.resolver
    guard itemModel.hero.mediaItem.isSeriesTitle, resolver.canPlayFromSoap4me, !resolver.soap4meFiles.isEmpty,
          let next = whereToWatchRowEpisode else { return false }
    return resolver.soap4meDefaultFile(season: next.season, episode: next.episode) == nil
  }

  /// «Где смотреть»'s sources, the page's cards and the popup's rows alike: what each has of
  /// what Play opens.
  private var whereToWatchRowSources: [VersionSource] {
    guard itemModel.hero.mediaItem.isSeriesTitle else { return versionSources(for: nil, onExternalPage: true) }
    guard let next = whereToWatchRowEpisode else { return [] }
    return versionSources(for: (next.season, next.episode), onExternalPage: true)
  }

  private var whereToWatchRowKinoPubFacts: TitlePlaybackFacts? {
    if itemModel.isExternal { return kinoPubCopyFacts }
    if let (_, episode) = itemModel.hero.mediaItem.primaryEpisode { return kinoPubFacts(of: episode) }
    guard !itemModel.hero.mediaItem.isSeriesTitle else { return nil }
    return TitlePlaybackFacts(mediaItem: itemModel.hero.mediaItem, metadata: itemModel.hero.externalMetadata,
                              runtime: nil, ratings: [])
  }

  /// Whom to ask for those cards; again as another source or episode comes in. Not before the
  /// services answered: the row is not there yet.
  private var whereToWatchRowProbe: WhereToWatchRowProbe? {
    guard itemModel.playback.watchOffers != nil || !itemModel.resolver.serverTitles.isEmpty else { return nil }
    let episode = whereToWatchRowEpisode
    if itemModel.hero.mediaItem.isSeriesTitle, episode == nil { return nil }
    return WhereToWatchRowProbe(episode: episode, kinoPubID: itemModel.playback.kinoPubCatalogID,
                                servers: itemModel.resolver.serverTitles,
                                modules: itemModel.resolver.lampacBalancers.map(\.id),
                                addons: itemModel.resolver.addonProviders.map(\.id.rawValue))
  }

  private struct WhereToWatchRowProbe: Hashable {
    let episode: EpisodeNumbers?
    let kinoPubID: Int?
    let servers: [MediaServerTitle]
    let modules: [String]
    let addons: [String]
  }
#endif

  /// What Кинопаб has of the episode Play opens, on a page opened without it.
  private var kinoPubCopyAnswer: MediaItemModel.KinoPubEpisodeAnswer? {
    let next = itemModel.kinoPubCopyNext
    guard let row = whereToWatchRowEpisode else { return next.map { .found($0.item) } }
    // The season's official list may not be here yet to match it by.
    if let next, next.season == row.season, next.episode == row.episode { return .found(next.item) }
    return itemModel.kinoPubCopyEpisode(season: row.season, episode: row.episode)
  }

  /// The same as its card's line. Nil until Кинопаб has answered (`loadKinoPubCopy`).
  private var kinoPubCopyFacts: TitlePlaybackFacts? {
    if itemModel.hero.mediaItem.isSeriesTitle {
      guard case .found(let episode)? = kinoPubCopyAnswer else { return nil }
      return kinoPubFacts(of: episode)
    }
    guard case .found(let film)? = itemModel.playback.kinoPubCopy else { return nil }
    return TitlePlaybackFacts(mediaItem: film, metadata: itemModel.hero.externalMetadata, runtime: nil, ratings: [])
  }

  /// Кинопаб in «Где смотреть» of a page opened without it, signed in: it plays right here. It
  /// led to Кинопаб's own page, a second one of the same title (Sasha, 2026-12-26). Nil signed
  /// out, where its row signs in, and on Кинопаб's own pages.
  private var kinoPubCopyPlay: KinoPubCopyPlay? {
    guard itemModel.isExternal, authState.userState == .authorized,
          itemModel.playback.kinoPubCatalogID != nil else { return nil }
    var lacksEpisode = false
    if itemModel.hero.mediaItem.isSeriesTitle, case .missing? = kinoPubCopyAnswer { lacksEpisode = true }
    return KinoPubCopyPlay(facts: kinoPubCopyFacts, lacksEpisode: lacksEpisode,
                           resolve: { await resolveKinoPubCopy() }, play: { playResolved($0) })
  }

  private func resolveKinoPubCopy() async -> PlaybackAlternatives.Outcome {
    guard let copy = await itemModel.readKinoPubCopy() else {
      return .failed(String(localized: "VersionPicker_NoAnswer"))
    }
    guard itemModel.hero.mediaItem.isSeriesTitle else {
      return copy.videos?.isEmpty == false ? .play(copy, .media)
        : .failed("No playable link for this item".localized)
    }
    guard case .found(let episode)? = kinoPubCopyAnswer else {
      return .failed(String(localized: "VersionPicker_NoEpisode"))
    }
    return .play(episode, .media)
  }

  /// The connected source Play opens on a page without Кинопаб.
  private struct ConnectedSource {
    let id: String
    /// The episode it opens; nil for a film.
    var episode: EpisodeNumbers?
    /// The title on the viewer's own server, when it is one.
    var server: MediaServerTitle?
    let play: () async -> Void

    /// What the server is asked about; asked again when its answer about the title changes.
    var probe: Probe? { server.map { Probe(server: $0, episode: episode) } }

    struct Probe: Hashable {
      let server: MediaServerTitle
      let episode: EpisodeNumbers?
    }
  }

  /// What that source's Play opens, for the lines above the button: the very file, as Кинопаб's
  /// line names its own, and how much of the series the source has.
  private func opening(of source: ConnectedSource) -> ConnectedOpening {
    let resolver = itemModel.resolver
    let season = source.episode?.season, episode = source.episode?.episode
    var facts = TitlePlaybackFacts(sourceQuality: nil, captions: false)
    var volume: TitleInfoStripFacts.Volume?
    func count(_ extent: (Int) -> (seasons: [Int], episodes: Int)) {
      guard let season else { return }
      let seasons = extent(season).seasons.filter { $0 > 0 }
      volume = .init(seasons: seasons.count, episodes: extent(seasons.first ?? season).episodes)
    }
    if source.server != nil {
      if let own = serverOpeningFacts(source.id, season: season, episode: episode) { facts = own }
      count { resolver.serverExtent(source.id, season: $0) }
    } else if source.id == VersionSourceMemory.kinoPub {
      if let own = kinoPubCopyFacts { facts = own }
      if case .found(let copy)? = itemModel.playback.kinoPubCopy, let seasons = copy.seasons, !seasons.isEmpty {
        volume = .init(seasons: seasons.count, episodes: seasons[0].episodes.count)
      }
    } else if VersionSourceMemory.isAddon(source.id) {
      let streams = resolver.addonAnswer(source.id, season: season, episode: episode)?.streams ?? []
      let remembered = VersionSourceMemory.voice(for: itemModel.hero.mediaItem.id)
      if let own = AddonProvider.choice(from: streams, remembered: remembered).flatMap(Self.addonFacts) { facts = own }
    } else if let season, let episode {
      if let file = resolver.soap4meDefaultFile(season: season, episode: episode) {
        facts = soap4meFacts([file], opening: file)
      }
      count { resolver.soap4meExtent(season: $0) }
    }
    if facts.runtime == nil, let season, let episode {
      facts.runtime = Self.runtimeText(itemModel.officialEpisodes
        .first { $0.seasonNumber == season && $0.episodeNumber == episode }?
        .runtime.map { TimeInterval($0 * 60) })
    }
    return ConnectedOpening(playback: facts, volume: volume)
  }

  private func resolveFilmix(translation: String?) async -> PlaybackAlternatives.Outcome {
    // A series: the episode Play opens, never another one.
    let numbers = itemModel.resolver.filmixEpisodeToPlay
    if let numbers, itemModel.resolver.filmixFiles(season: numbers.season, episode: numbers.episode).isEmpty {
      return .failed(String(format: String(localized: "MediaItem_ServerNoEpisode"),
                            WatchOffer.filmix.provider.name, numbers.season, numbers.episode))
    }
    let outcome = await itemModel.resolver.filmixPlay(season: numbers?.season, episode: numbers?.episode,
                                                      translation: translation)
    guard let video = outcome.video else {
      return .failed(outcome.failure ?? String(localized: "MediaItem_FilmixPlayFailed"))
    }
    return .play(video, .trailer)
  }

  /// What a service's card or «Где смотреть» row plays here: a Lampac source, else
  /// soap4.me's series or film.
  private func resolveServiceInApp(_ offer: WatchOffer) async -> PlaybackAlternatives.Outcome {
    if offer.provider.id == WatchOffer.filmix.provider.id {
      // The popup's voice row says which; the row and the card play the remembered one.
      let pick = itemModel.whereToWatchFeed.filmixPick
      itemModel.whereToWatchFeed.filmixPick = nil
      return await resolveFilmix(translation: pick)
    }
    if MediaServers.sourceIDs.contains(offer.provider.id) {
      return await resolveFromServer(offer)
    }
    if let found = itemModel.resolver.lampacOffers[offer.provider.id] {
      return await Self.resolver(failure: String(localized: "MediaItem_LampacPlayFailed")) {
        await itemModel.resolver.lampacPlay(offer: found)
      }()
    }
#if os(tvOS)
    if PlaybackResolver.isLampacSite(offer) {
      let next = itemModel.hero.mediaItem.isSeriesTitle ? whereToWatchRowEpisode : nil
      return await Self.resolver(failure: String(localized: "MediaItem_LampacPlayFailed")) {
        await itemModel.resolver.lampacSitePlay(offer, season: next?.season, episode: next?.episode)
      }()
    }
#endif
    if itemModel.hero.mediaItem.isSeriesTitle {
      return await resolveSoap4meSeries()
    }
    return await Self.resolver(failure: String(localized: "MediaItem_Soap4mePlayFailed")) {
      await itemModel.resolver.soap4mePlayMovie()
    }()
  }

  /// The viewer's Plex or Jellyfin server: the film, or the episode Play would open.
  private func resolveFromServer(_ offer: WatchOffer) async -> PlaybackAlternatives.Outcome {
    let id = offer.provider.id
    let failure = String(format: String(localized: "MediaItem_ServerPlayFailed"), offer.provider.name)
    var numbers: (season: Int, episode: Int)?
    if itemModel.hero.mediaItem.isSeriesTitle {
      numbers = itemModel.resolver.serverEpisodeToPlay(id)
      guard numbers != nil else { return .failed(failure) }
    }
    if let numbers, !itemModel.resolver.serverHas(id, season: numbers.season, episode: numbers.episode) {
      return .failed(String(format: String(localized: "MediaItem_ServerNoEpisode"),
                            offer.provider.name, numbers.season, numbers.episode))
    }
    return await itemModel.resolver.serverPlay(id, season: numbers?.season, episode: numbers?.episode).alternative
  }

  /// «Где смотреть»'s soap4.me card on a series: the episode Play opens, from soap4.me —
  /// only when soap4.me has that episode; else its number is named, never another episode
  /// (Sasha 2026-12-15: «посмотреть не могу»; soap4.me lists Stick 2x01–2x06 only).
  private func resolveSoap4meSeries() async -> PlaybackAlternatives.Outcome {
    await itemModel.resolver.soap4meFilesLoad?.value
    // The list never came, or the viewer signed in on this page: asked now.
    if itemModel.resolver.soap4meFiles.isEmpty { await itemModel.resolver.findSoap4meFiles() }
    guard let (season, episode) = await itemModel.resolver.soap4meEpisodeToPlay() else {
      return .failed(String(localized: "MediaItem_Soap4mePlayFailed"))
    }
    guard !itemModel.resolver.soap4meFiles.isEmpty else {
      return .failed(String(localized: "MediaItem_Soap4mePlayFailed"))
    }
    guard itemModel.resolver.soap4meDefaultFile(season: season, episode: episode) != nil else {
      return .failed(String(format: String(localized: "MediaItem_Soap4meNoEpisode"), season, episode))
    }
    return await Self.resolver(failure: String(localized: "MediaItem_Soap4mePlayFailed")) {
      await itemModel.resolver.soap4mePlay(season: season, episode: episode)
    }()
  }

  /// The hero's Trailer on a title kino.pub does not have, played in our own player
  /// (Sasha, 2026-12-16: «че тут плей на кнопке трейлера а открывается ютуб»): the worker's
  /// best trailer with sound (TVOE, ivi, START, Kinopoisk, Apple — Russian first), else
  /// TMDB's video when it has a stream of its own, else that YouTube video resolved on the
  /// device. The YouTube app (the web elsewhere) only when none of them plays.
  private func playExternalTrailer() async {
    let item = itemModel.hero.mediaItem
    if let external = ExternalTitle(itemID: item.id),
       let client = appContext.metadataService.tvoeTrailers,
       let best = await client.heroTrailers(tmdb: external.tmdbKey).first(where: \.hasSound) {
      return showExternalPlayer(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                                              name: nil, streamURL: best.url, userAgent: nil,
                                              sourceKey: best.url.absoluteString,
                                              isHLS: best.isHLS))
    }
    guard let video = externalTrailer else { return }
    if let stream = video.streamURL {
      return showExternalPlayer(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                                              name: video.name, streamURL: stream, userAgent: nil,
                                              sourceKey: video.key, pageURL: video.webURL))
    }
    if FeatureFlags.youTubeInAppPlayerEnabled, video.isYouTube,
       let stream = await TrailersRailView.resolve(video.key, within: TrailersRailView.resolveDeadline) {
      return showExternalPlayer(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                                              name: video.name, streamURL: stream.masterURL,
                                              userAgent: stream.userAgent, sourceKey: video.key,
                                              isHLS: stream.isHLS, pageURL: video.webURL))
    }
#if os(tvOS)
    await WatchServiceApp.openYouTube(video)
#else
    if let url = video.webURL { openURL(url) }
#endif
  }

  private func showExternalPlayer(_ video: ExternalVideo) {
#if os(macOS)
    PlaybackWindowState.shared.show(item: video, mode: .trailer, from: navigationState)
    openWindowForSoap4me(id: PlaybackWindowState.windowID)
#else
    navigationState.push(.trailerPlayer(video, token: UUID()))
#endif
  }

  private static func openWatchlist(_ navigationState: NavigationState) {
#if os(macOS)
    navigationState.selectedTab = .watchlist
#else
    navigationState.selectedTab = SectionVisibilityStore.shared.isTabVisible(.watchlist) ? .watchlist : .library
#endif
  }
}

extension View {
  /// One focus section per detail-page content section, so Up/Down travels
  /// section-to-section instead of creeping element-by-element, and a section holds
  /// focus internally while you move across it. The hero is the same shape one level up.
  ///
  /// Only applied to sections that do not already declare their own: the ratings row
  /// and `SeasonsRailView` build theirs internally, and nesting would fight them.
  @ViewBuilder
  func detailFocusSection() -> some View {
#if os(tvOS)
    focusSection()
#else
    self
#endif
  }
}

/// The vote chooser. tvOS's system dialog drops the image on a button, so the thumbs
/// are drawn here. Everywhere else the system dialog keeps them. With it, the reminder that
/// a thumb already cast stays. The title page's, and Apple TV's ratings page's.
struct VoteChoicePresentation: ViewModifier {
  @Binding var isPresented: Bool
  @Binding var isLocked: Bool
  var onVote: (Bool) -> Void

  func body(content: Content) -> some View {
    chooser(content)
      .alert("MediaItem_VoteCastTitle".localized, isPresented: $isLocked) {
        Button("OK".localized, role: .cancel) {}
      } message: {
        Text("MediaItem_VoteCastBody".localized)
      }
  }

  @ViewBuilder
  private func chooser(_ content: Content) -> some View {
#if os(tvOS)
    content.fullScreenCover(isPresented: $isPresented) {
      VoteChoiceDialog(onUp: { choose(true) },
                       onDown: { choose(false) },
                       onCancel: { isPresented = false })
        .presentationBackground(.clear)
    }
#else
    content.confirmationDialog("MediaItem_VoteChoice".localized,
                               isPresented: $isPresented,
                               titleVisibility: .visible) {
      Button("Like".localized, systemImage: "hand.thumbsup") { onVote(true) }
      Button("Dislike".localized, systemImage: "hand.thumbsdown") { onVote(false) }
      Button("Cancel".localized, role: .cancel) {}
    } message: {
      Text("MediaItem_VoteLocked".localized)
    }
#endif
  }

  private func choose(_ up: Bool) {
    isPresented = false
    onVote(up)
  }
}

#if os(tvOS)
private struct VoteChoiceDialog: View {
  var onUp: () -> Void
  var onDown: () -> Void
  var onCancel: () -> Void

  var body: some View {
    ZStack {
      Color.black.opacity(0.55).ignoresSafeArea()
      VStack(spacing: 28) {
        Text("MediaItem_VoteChoice")
          .font(.title2.weight(.semibold))
        Text("MediaItem_VoteLocked")
          .font(.body)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: 560)
        VStack(spacing: 16) {
          choice("Like", systemImage: "hand.thumbsup", action: onUp)
          choice("Dislike", systemImage: "hand.thumbsdown", action: onDown)
          Button("Cancel".localized, role: .cancel, action: onCancel)
            .buttonStyle(.bordered)
        }
        .frame(width: 520)
      }
      .padding(48)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
    }
    .onExitCommand(perform: onCancel)
  }

  private func choice(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Label(title.localized, systemImage: systemImage)
        .frame(maxWidth: .infinity)
    }
    .buttonStyle(.bordered)
  }
}
#endif

struct MediaItemView_Previews: PreviewProvider {
  struct Preview: View {
    var body: some View {
      MediaItemView(model: MediaItemModel(mediaItemId: MediaItem.mock().id,
                                          itemsService: VideoContentServiceMock(),
                                          downloadManager: DownloadManager<DownloadMeta>(fileSaver: FileSaver(),
                                                                                      database: DownloadedFilesDatabase<DownloadMeta>(fileSaver: FileSaver())),
                                          linkProvider: AppRoutesLinkProvider(),
                                          errorHandler: ErrorHandler()))
    }
  }
  static var previews: some View {
    NavigationStack {
      Preview()
    }
  }
}

/// The title's vertical poster as a wash of its colours: decoded into a tiny buffer,
/// blurred opaque there and scaled up, so the blur costs a 160×90 pass, not a
/// screen-sized one. Behind the page (`ambientBackground`) and under the hero's picture
/// until it arrives — or when it never does (`MediaItemHeroView.scrollingBackdrop`).
///
/// No `drawingGroup()`: compositing the blur into a Metal offscreen buffer asked for
/// RGBA on iPhone Duo and crashed with `CVPixelBufferCreate … -6680` when opening a
/// title from the Home banner (Sasha, 2026-11-26). GPU scales the small blurred still.
struct MediaItemPosterWash: View {
  let url: URL?
  /// Whether the poster drew: the hero dims it and darkens its chrome only once it has —
  /// a dim over a poster still loading, or one that failed, was a flat grey band with
  /// white text on the light page (2026-11-09).
  var onOutcome: ((Bool) -> Void)? = nil
  /// Settings › «Фон детальной страницы» › «Цвета картинки»: the poster's colours as a mesh
  /// over its blur, not the poster itself (Sasha, 2026-12-04: «цвета постера а не постер
  /// сам»). The blur stays under it until the colours are known.
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn

  var body: some View {
    blurredPoster
      .overlay {
        if colorBackdrop, let url {
          ArtworkColorBackdrop(urls: [url]) { Color.clear }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }

  private var blurredPoster: some View {
    Color.clear
      .overlay {
        // On the first frame from memory, at whatever size the card decoded it: a grey band
        // stood over the page's colours until its own decode came (Mac, 2026-12-26).
        FallbackRemoteImage(urls: url.map { [$0] } ?? [], contentMode: .fill,
                            size: Self.buffer, paintsFromMemory: true, paintsAnySize: true,
                            fadesInFetched: true,
                            onLoaded: { onOutcome?(true) },
                            onFailed: { onOutcome?(false) })
          .frame(width: Self.buffer.width, height: Self.buffer.height)
          .clipped()
          .blur(radius: Self.blur, opaque: true)
          // The poster's own colours: boosted 1.6×, a red and yellow poster stood in for
          // the picture as an acid smear on opening (Sasha, 2026-12-09, «Бунт»).
          .scaleEffect(Self.scale)
      }
      .clipped()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }

  private static let buffer = CGSize(width: 160, height: 90)
  private static let blur: CGFloat = 10
  private static let scale: CGFloat = 14
}

#if !os(tvOS)
/// The title page's blurred backdrop (`TitlePageBackdropPreference`): the first of `urls`
/// that loads, decoded into a 160×90 buffer, blurred opaque there and scaled up to fill
/// the page — the blur costs a tiny pass once, not a live material over the scroll
/// (`MediaItemPosterWash`'s recipe, sized to whatever it fills instead of a fixed scale).
/// Darkened under the page's dark text colours; more so with Increase Contrast.
struct MediaItemBlurredBackdrop: View {
  let urls: [URL]
  /// Painted under the picture while it loads: the poster the card just showed, from the
  /// image cache. A title opened from a card waited ~1.5 s on black for the backdrop
  /// (guest Home, 2026-12-03 trace); the picture covers it when it lands.
  var placeholder: URL? = nil
  /// The picture's colours from the title's card (`TitleMetadata.pictureColors`), for the
  /// colour background before the picture itself has said them.
  var cardColors: ArtworkColors? = nil
  @Environment(\.colorSchemeContrast) private var contrast
  /// Settings › Appearance: the picture's colour mesh instead of the blur
  /// (`ArtworkColorBackdropPreference`); the blur stays until the colours are known.
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn

  var body: some View {
    if colorBackdrop {
      ArtworkColorBackdrop(urls: placeholder.map { urls + [$0] } ?? urls, seed: cardColors) { blurred }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    } else {
      blurred
    }
  }

  private var blurred: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let scale = max(size.width / Self.buffer.width, size.height / Self.buffer.height)
      ZStack {
        Color.black
        ZStack {
          // A card whose picture had not come yet opened a black page: the colours it is known
          // by, then its smallest copy, which a slow line brings long before the poster.
          if let colors = placeholder.flatMap(Artwork.colors(for:)) ?? cardColors {
            ArtworkColorMesh(colors: colors, brightness: ArtworkColorMesh.placeholderBrightness)
          }
          if let placeholder, Artwork.anyCachedImage(for: placeholder) == nil,
             let small = Artwork.smallestURL(for: placeholder) {
            FallbackRemoteImage(urls: [small], contentMode: .fill, size: Self.buffer)
          }
          if let placeholder, urls.first != placeholder {
            FallbackRemoteImage(urls: [placeholder], contentMode: .fill, size: Self.buffer,
                                paintsFromMemory: true, paintsAnySize: true)
          }
          // Over the poster, a fetched picture fades in rather than cutting (the colour
          // jump was visible on the 2026-12-03 recording).
          FallbackRemoteImage(urls: urls, contentMode: .fill, size: Self.buffer,
                              paintsFromMemory: true, fadesInFetched: placeholder != nil)
        }
          .frame(width: Self.buffer.width, height: Self.buffer.height)
          .clipped()
          .blur(radius: Self.blur, opaque: true)
          .saturation(1.3)
          .scaleEffect(max(scale, 1))
          .frame(width: size.width, height: size.height)
        Color.black.opacity(contrast == .increased ? Self.dimIncreasedContrast : Self.dim)
      }
      .frame(width: size.width, height: size.height)
    }
    .clipped()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private static let buffer = CGSize(width: 160, height: 90)
  private static let blur: CGFloat = 6
  private static let dim: Double = 0.45
  private static let dimIncreasedContrast: Double = 0.7
}

/// `.dark` for what it wraps when on; nothing at all when off. Keeps the scheme it
/// replaced as `unforcedColorScheme`, for sheets opened from inside (`unforcingColorScheme`).
struct ForcedDarkScheme: ViewModifier {
  let isOn: Bool
  @Environment(\.colorScheme) private var outer

  func body(content: Content) -> some View {
    if isOn {
      content
        .environment(\.colorScheme, .dark)
        .environment(\.unforcedColorScheme, outer)
    } else {
      content
    }
  }
}
#endif

extension EnvironmentValues {
  /// The window's scheme under a `ForcedDarkScheme`; `nil` when nothing forced it.
  @Entry var unforcedColorScheme: ColorScheme? = nil
}

/// A sheet presented from inside the dark title page (a card's «…» in its rows) inherits
/// the forced `.dark`, while its system background follows the window: white text on a
/// light sheet in Light (Change Images, 2026-12-13). This gives the sheet the window's.
private struct UnforcingColorScheme: ViewModifier {
  @Environment(\.unforcedColorScheme) private var unforced

  func body(content: Content) -> some View {
    if let unforced {
      content
        .environment(\.colorScheme, unforced)
        .environment(\.unforcedColorScheme, nil)
    } else {
      content
    }
  }
}

extension View {
  /// Sheet content: back to the window's scheme if a `ForcedDarkScheme` above forced dark.
  func unforcingColorScheme() -> some View {
    modifier(UnforcingColorScheme())
  }
}

#if os(iOS) || os(visionOS)
/// UIKit's view-controller appearance calls for a SwiftUI page: `viewWillDisappear`
/// arrives as an interactive pop starts, `viewWillAppear` again if it is cancelled.
/// A hidden child controller, so the page's hosting controller forwards them to it.
struct AppearanceTransitionProbe: UIViewControllerRepresentable {
  var onWillAppear: () -> Void
  var onWillDisappear: () -> Void

  func makeUIViewController(context: Context) -> Controller { Controller() }

  func updateUIViewController(_ controller: Controller, context: Context) {
    controller.onWillAppear = onWillAppear
    controller.onWillDisappear = onWillDisappear
  }

  final class Controller: UIViewController {
    var onWillAppear: (() -> Void)?
    var onWillDisappear: (() -> Void)?

    override func loadView() {
      view = UIView()
      view.isHidden = true
      view.isUserInteractionEnabled = false
    }

    override func viewWillAppear(_ animated: Bool) {
      super.viewWillAppear(animated)
      onWillAppear?()
    }

    override func viewWillDisappear(_ animated: Bool) {
      super.viewWillDisappear(animated)
      onWillDisappear?()
    }
  }
}
#endif

#if os(macOS)
extension MediaItemView {
  /// The original name under the toolbar title when it is not the same words.
  fileprivate var macToolbarSubtitle: String {
    let item = itemModel.hero.mediaItem
    return item.originalTitle != item.displayTitle ? item.originalTitle : ""
  }
}

/// A toolbar Menu's label on the title page (both «…»: Кинопаб's and a title it lacks). A
/// Menu's glyph does not follow the glass under it as a plain button's (or a Menu grouped
/// with one) does: «…» stayed black on the dark glass beside the gear's white (Sasha,
/// 2026-12-05). On the label only: on the whole Menu it went faint grey. Reads the phase
/// itself, so the page does not re-run.
private struct LoneMenuLabel<Content: View>: View {
  let phase: MediaItemHeroPhase
  @ViewBuilder let content: Content

  var body: some View {
    content.modifier(MacGlassGlyph(isDark: phase.isToolbarGlassDark))
  }
}

/// A toolbar label drawn for dark glass, or for the window's.
struct MacGlassGlyph: ViewModifier {
  let isDark: Bool
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
    content.environment(\.colorScheme, isDark ? .dark : colorScheme)
  }
}

/// The title page's toolbar: dark glass over the picture, nameless while the hero is on screen,
/// the system's own once the hero has gone under it. Reads the phase itself, so only
/// this modifier — not the page — re-runs when the hero crosses.
private struct MacTitlePageToolbar: ViewModifier {
  let phase: MediaItemHeroPhase
  let itemID: Int
  let title: String
  let subtitle: String
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    let past = phase.isHeroPastToolbar
    let isGlassDark = phase.isToolbarGlassDark
    content
      // No `toolbarColorScheme`: it draws white glyphs and leaves the glass light,
      // unreadable (Sasha, 2026-11-29), and its flip rebuilt the toolbar's items (~25 ms).
      // The glass itself goes dark below (`MacDarkToolbarGlass`), the glyphs with it.
      .navigationTitle(past ? title : "")
      .preference(key: MacWindowMenuTitleKey.self, value: title)
      .navigationSubtitle(past ? subtitle : "")
      // The system's soft edge under the toolbar arrives with the title and leaves with
      // it: over the picture the toolbar floats bare.
      .scrollEdgeEffectStyle(.soft, for: .top)
      .scrollEdgeEffectHidden(!past, for: .top)
      // Bare over the picture, a blur that thins out once the rows are under the toolbar.
      // The system's own background draws a band with a hairline.
      // Dark with the glass: the page over its blurred picture is, in a light window too.
      .modifier(MacToolbarBacking(isBare: !past, forcesDark: isGlassDark))
      // Dark glass from the first frame, not only once the rows are under the toolbar
      // (Sasha, 2026-12-26). The window's Back / Forward draw for it by the key; this
      // page's own items read the phase.
      .preference(key: MacToolbarOverDarkPageKey.self, value: isGlassDark)
      .background {
        MacDarkToolbarGlass(isOn: isGlassDark) { phase.toolbarGlassStaysSystem = true }
          .accessibilityHidden(true)
      }
      // The name for the window's Back / Forward menus.
      .onChange(of: title, initial: true) {
        navigationState.macHistory.remember(title: title, for: itemID)
      }
  }
}
#endif

#if os(iOS) || os(visionOS)
/// The title page's navigation bar on iPhone and iPad. Over the hero: no title (the hero
/// spells it out; a blank key drew a lone «.» there), a clear bar and no scroll-edge
/// effect, so the picture runs to the top edge unbroken as the Home banner's does — the
/// soft edge had drawn a blurred strip across the picture (Sasha, 2026-11-10). Light
/// controls while a picture is under them. Once the hero has gone under the bar, the
/// system's bar, its edge effect and the title. Reads the phase itself, so only this
/// modifier re-runs when the hero crosses.
private struct PhoneTitlePageBar: ViewModifier {
  let phase: MediaItemHeroPhase
  let title: String
  /// The page is dark over its blurred picture (`TitlePageBackdropPreference`): so is the bar.
  var forcesDark = false
  @Environment(\.colorScheme) private var colorScheme
  /// On screen, not under a pushed page or in a tab not chosen: only then does it speak
  /// for the tab bar.
  @State private var isShown = false

  func body(content: Content) -> some View {
    let past = phase.isHeroPastToolbar
    let underTabBar = phase.isHeroUnderTabBar && phase.showsPicture
    let isBarDark = forcesDark || (!past && phase.showsPicture)
    content
#if os(iOS)
      // The bar's tint goes white over the picture, and over the page's own blurred one
      // (the bar is dark there too); this page keeps the monochrome one.
      .keepsMonochromeTint()
      .preference(key: TabBarOverPictureKey.self, value: isShown && (underTabBar || forcesDark))
      .preference(key: StatusBarOverDarkKey.self, value: isShown && isBarDark)
      .onAppear { isShown = true }
      .onDisappear { isShown = false }
#endif
      // The page's name is always the title, so the Back button's long-press history lists
      // it (Sasha, 2026-11-30: empty rows there); the bar draws it only once the hero is
      // under it, as the principal item, which stands in for the title in the bar alone.
      .navigationTitle(Text(verbatim: title))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !phase.heroOwnsPrincipal {
          ToolbarItem(placement: .principal) {
            Text(verbatim: title)
              .font(.headline)
              .lineLimit(1)
              .opacity(past ? 1 : 0)
              .accessibilityHidden(!past)
          }
        }
      }
      // No bar backing of our own: past the hero the system's soft scroll edge is all
      // there is under the bar's glass, as on Home. A `.bar` backing here (and Home's)
      // was a grey band across the top that slid with the page on a swipe back
      // (Sasha, 2026-12-01).
      .toolbarColorScheme(isBarDark ? .dark : colorScheme, for: .navigationBar)
      // The tab bar too: light glass with dark labels under a dark page read as a hole
      // in it. Only while the page asks for it; otherwise the bar is left alone.
      // Dark too while the hero's picture is under it, with the white selected tab
      // (`TabBarTintOverPicture`).
#if os(iOS)
      // Only while on screen: from under a pushed page it still won over that page's own.
      .toolbarColorScheme(isShown && (forcesDark || underTabBar) ? .dark : nil, for: .tabBar)
#else
      .toolbarColorScheme(forcesDark || underTabBar ? .dark : nil, for: .tabBar)
#endif
      // Soft, said outright: left to `.automatic` the page got the hard edge, an opaque
      // band with a hairline under the bar (2026-12-01, iOS 27.3 simulator).
#if !os(visionOS)
      // visionOS has no scroll edge effect.
      .scrollEdgeEffectStyle(.soft, for: .top)
      .scrollEdgeEffectHidden(!past, for: .top)
#endif
  }
}
#endif

/// The title page mounts only the sections near the viewport on iOS/macOS. An eager stack
/// built every cast member, shelf and footer before the hero could settle. tvOS keeps its
/// established eager wrapper around the separate TVUIKit collection and its focus graph.
/// The content closure runs in this view's own body, not in its parent's (see `DetailStackBreak`).
private struct MediaItemVerticalStack<Content: View>: View {
  let spacing: CGFloat
  let content: () -> Content

  init(spacing: CGFloat, @ViewBuilder content: @escaping () -> Content) {
    self.spacing = spacing
    self.content = content
  }

  @ViewBuilder
  var body: some View {
#if os(tvOS)
    VStack(alignment: .leading, spacing: spacing) { content() }
#else
    LazyVStack(alignment: .leading, spacing: spacing) { content() }
#endif
  }
}

/// Builds its content in its own body pass instead of inside the parent's body, so a large
/// `@ViewBuilder` closure starts on a fresh stack from the attribute graph rather than on
/// top of the whole page's builder frames. Layout and identity are unchanged: it draws
/// exactly its content.
struct DetailStackBreak<Content: View>: View {
  let content: () -> Content

  init(@ViewBuilder content: @escaping () -> Content) {
    self.content = content
  }

  var body: some View { content() }
}

#if !os(tvOS)
/// The rows under «Трейлеры и видео» while it is not known whether that rail comes: laid
/// out, so the page can scroll to them, but not drawn, or the rail would push them down.
private struct HeldUntilVideosKnown: ViewModifier {
  let isHeld: Bool

  func body(content: Content) -> some View {
    content
      // The opacity alone: animated with the rail landing above, the rows would slide.
      .animation(.easeOut(duration: 0.25)) { $0.opacity(isHeld ? 0 : 1) }
      .allowsHitTesting(!isHeld)
      .accessibilityHidden(isHeld)
  }
}

/// A place held for videos that turned out not to exist closes in one motion.
private struct VideosPlaceClosing: ViewModifier {
  let place: TitleVideosPlace
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content.animation(place == .absent && !reduceMotion ? .smooth(duration: 0.35) : nil, value: place)
  }
}

/// The rows under the hero, joining one frame after it. Built in the same pass as the
/// hero they made one stall of 0.5–1 s on the Mac (the season rail ~190 ms, the ratings
/// ~150, the trailers ~100; `-PIRATICPerfWalk`, 2026-12-09); in two the hero shows and
/// the window answers between them. A page coming back scrolled down builds them at
/// once, so its place can be found. The switch is kept here, not on the page: there it
/// rebuilt the hero as well.
private struct BelowHeroRows<Content: View>: View {
  private let content: () -> Content
  @State private var isBuilt: Bool

  init(builtAtOnce: Bool, @ViewBuilder content: @escaping () -> Content) {
    self.content = content
    _isBuilt = State(initialValue: builtAtOnce)
  }

  var body: some View {
    if isBuilt {
      content()
    } else {
      Color.clear
        .frame(height: 0)
        .task {
          // After the hero's first frame is on screen, not in the same transaction.
          await Task.yield()
          try? await Task.sleep(for: .milliseconds(16))
          isBuilt = true
        }
    }
  }
}
#endif

#if os(iOS) || os(visionOS)
/// «Удалить загрузку» for the downloaded film's circle in the hero's row. On the page, over
/// its forced dark scheme, so the alert's buttons take the system's own appearance.
private struct DeleteDownloadAlert: ViewModifier {
  @Binding var isPresented: Bool
  let title: String
  let onDelete: () -> Void

  func body(content: Content) -> some View {
    content.alert(Text(verbatim: title), isPresented: $isPresented) {
      Button("Delete Download", role: .destructive, action: onDelete)
      Button("Cancel", role: .cancel) {}
    }
  }
}

/// The bar's Download, left out while the hero's row has it. Reads the hero phase itself,
/// so the move re-runs this and not the page; hidden in place, as the bell is.
private struct HeroDownloadToolbarItem<Control: View>: ToolbarContent {
  let phase: MediaItemHeroPhase
  @ViewBuilder let control: () -> Control

  var body: some ToolbarContent {
#if compiler(>=6.4)
    ToolbarItem(placement: .primaryAction) { control() }
      .hidden(phase.downloadInRow)
#else
    if !phase.downloadInRow {
      ToolbarItem(placement: .primaryAction) { control() }
    }
#endif
  }
}

/// The bar's Download glyph: an arrow, a spinner while the links are fetched, the App
/// Store ring with a small pause (an arrow when paused) while it runs, and the filled
/// disc the cards show once it is on the device. Observes `DownloadsCenter` itself, as
/// `HeroDownloadLabel` does: the library store does not republish mp4 progress ticks.
private struct ToolbarDownloadLabel: View {
  let phase: MediaActionDownloadPhase
  let mediaItem: MediaItem
  @ObservedObject private var center = AppContext.shared.downloadsCenter

  var body: some View {
    Label {
      Text(title)
    } icon: {
      icon
    }
    .accessibilityLabel(Text(title))
  }

  @ViewBuilder
  private var icon: some View {
    switch phase {
    case .idle:
      Image(systemName: "arrow.down.to.line")
    case .preparing:
      // The circle the ring will fill holds the place, so the group keeps its width.
      Image(systemName: "circle")
        .hidden()
        .overlay { ProgressView().controlSize(.small) }
    case .downloading(let progress):
      let live = activity
      Image(systemName: "circle")
        .hidden()
        .overlay {
          CircularProgressRing(progress: live?.progress ?? progress,
                               lineWidth: MediaActionMetrics.downloadRingWidth)
            .animation(.linear(duration: 0.25), value: live?.progress ?? progress)
        }
        .overlay {
          Image(systemName: live?.isActive == false ? "arrow.down" : "pause.fill")
            .scaleEffect(0.5)
            .contentTransition(.symbolEffect(.replace))
        }
    case .downloaded:
      Image(systemName: "arrow.down.circle.fill")
    }
  }

  private var title: String {
    switch phase {
    case .idle, .preparing: String(localized: "Download")
    case .downloading: activity?.isActive == false ? String(localized: "Resume Download")
                                                   : String(localized: "Pause Download")
    case .downloaded: String(localized: "Delete Download")
    }
  }

  private var activity: DownloadActivity? {
    guard case .downloading = phase else { return nil }
    let video: Int?
    let season: Int?
    if let (s, e) = mediaItem.primaryEpisode {
      video = e.number
      season = s.number
    } else {
      video = mediaItem.primaryVideo?.number
      season = nil
    }
    return center.activities.first {
      $0.meta.id == mediaItem.id && $0.meta.metadata.video == video && $0.meta.metadata.season == season
    }
  }
}
#endif

#if !os(tvOS)
/// Where «+ ещё N» scrolls the page: a box above the versions rail, so the hero ends
/// exactly under the toolbar. The bar takes over (title, background) once the hero's
/// bottom is under it (`barTakesOver`), and the rail's heading sits right below the bar
/// (Sasha's Mac, 2026-12-09: a fixed margin left the hero's buttons bare under a nameless
/// bar). In the stack, not a background: `scrollTo` did not find a box drawn in a
/// background (`ratingsAnchor`). Reads the phase itself, so the page does not re-run.
private struct VersionsScrollAnchor: ViewModifier {
  let phase: MediaItemHeroPhase
  let id: String

  func body(content: Content) -> some View {
    // The rail is the page's first row under the hero, one page gap below it. A point
    // less, so the hero's bottom lands just past the bar's edge, not on it.
    let height = max(phase.topChromeInset + MediaItemLayout.pageSpacing - 1, 1)
    VStack(alignment: .leading, spacing: 0) {
      Color.clear
        .frame(height: height)
        .accessibilityHidden(true)
        .id(id)
      content
    }
    .padding(.top, -height)
  }
}
#endif

/// A season and an episode, TMDB / TVmaze numbering.
private struct EpisodeNumbers: Hashable, Identifiable {
  let season: Int
  let episode: Int
  var id: Self { self }
}

#if os(tvOS)
/// The page behind «Все серии». What the rail asks of its page is shown here: the title page's
/// own sheets and toasts are under this one.
private struct AllEpisodesTVPage<Rating: View>: View {
  let model: MediaItemModel
  let ratingSheet: (RatingTarget) -> Rating
  let askSources: (_ season: Int, _ episode: Int) -> Void
  let sources: (EpisodeNumbers, @escaping @MainActor (WatchSignIn) -> Void) -> [VersionSource]
  let rail: () -> SeasonsRailView
  @State private var ratingTarget: RatingTarget?
  @State private var whereToWatchEpisode: EpisodeNumbers?
  @Environment(ErrorHandler.self) private var errorHandler

  private var page: SeasonsRailView {
    var page = rail()
    page.onRate = { ratingTarget = $0 }
    page.onFindElsewhere = { season, episode in
      whereToWatchEpisode = EpisodeNumbers(season: season, episode: episode)
      askSources(season, episode)
    }
    page.onServerFailure = { errorHandler.setMessage($0.text) }
    return page
  }

  var body: some View {
    page
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
      .sheet(item: $ratingTarget) { ratingSheet($0) }
      .modifier(EpisodeWhereToWatchTV(episode: $whereToWatchEpisode, model: model, rows: sources))
      .hudToast(Binding(get: { model.hero.hudToast }, set: { model.hero.hudToast = $0 }))
  }
}

/// «Где смотреть» for an aired episode Кинопаб does not have, in the version picker's menu:
/// a row's video loads on the row, then its player goes up once the menu is gone.
private struct EpisodeWhereToWatchTV: ViewModifier {
  @Binding var episode: EpisodeNumbers?
  let model: MediaItemModel
  let rows: (EpisodeNumbers, @escaping @MainActor (WatchSignIn) -> Void) -> [VersionSource]

  /// The sign-in row pressed; its form goes up once the menu has left the screen.
  @State private var pickedSignIn: WatchSignIn?
  @State private var signIn: WatchSignIn?

  func body(content: Content) -> some View {
    content
      .fullScreenCover(item: $episode, onDismiss: {
        signIn = pickedSignIn
        pickedSignIn = nil
      }) { numbers in
        Sheet(model: model, rows: { rows(numbers) { pickedSignIn = $0 } })
          .presentationBackground(.clear)
          .pageColorScheme()
      }
      .tvFullScreenForm(item: $signIn) { WatchSignInForm(service: $0) }
  }

  /// Reads the sources itself: an answer redraws the menu, not the page under it.
  private struct Sheet: View {
    let model: MediaItemModel
    let rows: () -> [VersionSource]

    var body: some View {
      VersionPickerSheet(variants: [], fallbackStillURL: nil, sources: rows(),
                         titleID: model.hero.mediaItem.id,
                         searching: model.resolver.lampacSearching
                           || (model.tvWatchOffers == nil && (WhereToWatchPreferences.isEnabled || model.isExternal)),
                         heading: Text("MediaItem_WhereToWatch"))
        // The catalogue's answer came with the menu already up.
        .onChange(of: model.playback.kinoPubCatalogID) { _, _ in model.loadKinoPubCopy() }
    }
  }
}
#endif

/// Observation boundary: properties read while building `content` invalidate this
/// host, not the whole title page. `content` is a child body, so a Similar write
/// does not rebuild the hero, and an episode-grid write does not rebuild reviews.
private struct MediaItemObservationHost<Content: View>: View {
  let model: MediaItemModel
  @ViewBuilder var content: () -> Content

  var body: some View {
    let _ = model.mediaItemId
    content()
  }
}

#if os(iOS) || os(visionOS) || os(macOS)
/// «Перейти в ›»: kino.pub, TMDB, IMDb and the rest, as the hero's own «…» has it.
/// Reads extras in this body so a concert-music write does not rebuild the page.
private struct MediaItemTitleLinksMenu: View {
  let model: MediaItemModel
  @Environment(\.openURL) private var openURL

  var body: some View {
    let item = model.hero.mediaItem
    let links = TitleLinks.links(metadata: model.hero.externalMetadata, isSeries: item.isEpisodic,
                                 imdbID: item.imdb, kinopubID: item.id)
      + (model.extras.concertMusic?.links ?? []).map { SeasonLinks.Link(name: $0.name, url: $0.url) }
    if !links.isEmpty {
      Menu {
        ForEach(links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward")
      }
      Divider()
    }
  }
}

/// «Перейти в» on a title kino.pub does not have.
private struct MediaItemExternalGoToMenu: View {
  let model: MediaItemModel
  @Environment(\.openURL) private var openURL

  var body: some View {
    let links = Self.links(for: model)
    if !links.isEmpty {
      Menu {
        ForEach(links) { link in
          Button(link.name) { openURL(link.url) }
        }
      } label: {
        Label("Go To", systemImage: "arrow.up.forward")
      }
    }
  }

  private static func links(for model: MediaItemModel) -> [SeasonLinks.Link] {
    let item = model.hero.mediaItem
    var links = TitleLinks.links(metadata: model.hero.externalMetadata,
                                 // The stand-in has no seasons: its kind is the TMDB one (Shakedown went to /movie/, 404).
                                 isSeries: model.external?.isSeries ?? item.isEpisodic, imdbID: item.imdb)
    if !links.contains(where: { $0.name == "TMDB" }), let url = model.external?.tmdbPageURL {
      links.insert(SeasonLinks.Link(name: "TMDB", url: url), at: 0)
    }
    links += (model.extras.concertMusic?.links ?? []).map { SeasonLinks.Link(name: $0.name, url: $0.url) }
    return links
  }
}
#endif
