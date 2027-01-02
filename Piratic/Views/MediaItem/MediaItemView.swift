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

  @Environment(\.heldTitlePage) private var heldPage
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(NavigationState.self) var navigationState
#if os(macOS)
  @Environment(\.openWindow) private var openWindowForSoap4me
#endif
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) private var appContext
  /// The admin's title editor, while open.
  @State private var editorTarget: TitleImagePickerTarget?
  /// «Оценить» was pressed: what for.
  @State private var ratingTarget: RatingTarget?
  /// The viewer's server gave no stream, and another player here can open its file.
  @State private var serverFailure: ServerPlayFailure?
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
  @State private var menuHold = TitleMenuHold()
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
        if takeLiveTrailer() { return }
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
        // The Home banner is playing this title's trailer: the page takes the live player
        // as it appears, before its first frame, so the bar has the trailer's button from
        // the start of the push. Waiting for the details (the task above) left the bar
        // with «…» alone for half a second (Sasha, 2026-12-30).
        if FeatureFlags.heroAmbientTrailerEnabled {
          trailer.surface = .details
          trailer.displayTitle = itemModel.hero.mediaItem.title
          takeLiveTrailer()
        }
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
#if os(macOS)
      .modifier(MacRowsEndAtToolbar(phase: itemModel.heroPhase))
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
#if os(macOS)
      .background {
        MacTitleToolbarItems(model: itemModel, hold: menuHold, actions: menuActions).equatable()
      }
      .background {
        TitleMenuFeed(hold: menuHold) { menuState }
      }
#endif
#if os(iOS) || os(visionOS)
      .toolbar {
        // A title kino.pub does not have has no library to follow it in or mark it with: its
        // «…» only goes to the title's pages elsewhere (Sasha, 2026-11-30).
        if itemModel.isExternal {
          // A series is followed on the device, no account (Sasha, 2026-12-18): the bell
          // stands where a kino.pub series has it, beside «…». A TMDB page knows from its
          // id that it is a series, so the item is there from the first frame.
          if TitleBellButton.isShown(itemModel) {
            ToolbarItem(placement: .primaryAction) {
              TitleBellButton(model: itemModel)
            }
          }
          // Once a source is known to have the title. Hidden in place until then, as the
          // bell is on a Кинопаб page: the bar keeps one set of items, so Download coming
          // in does not hand UIKit new buttons (and close an open «…»).
#if compiler(>=6.4)
          if barCarriesDownload {
            HeroDownloadToolbarItem(phase: itemModel.heroPhase, isMissing: itemModel.downloadPhase == nil) {
              downloadToolbarButton
            }
          }
#else
          if barCarriesDownload, itemModel.downloadPhase != nil {
            HeroDownloadToolbarItem(phase: itemModel.heroPhase) { downloadToolbarButton }
          }
#endif
          ToolbarItem(placement: .primaryAction) {
            overflowMenu
          }
        } else {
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
          TitleBellButton(model: itemModel)
        }
        .hidden(!TitleBellButton.isShown(itemModel))
#else
        if TitleBellButton.isShown(itemModel) {
          ToolbarItem(placement: .primaryAction) {
            TitleBellButton(model: itemModel)
          }
        }
#endif
        if barCarriesDownload {
          HeroDownloadToolbarItem(phase: itemModel.heroPhase) { downloadToolbarButton }
        }
        ToolbarItem(placement: .primaryAction) {
          overflowMenu
        }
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
      .modifier(HeroTrailerToolbar(trailer: trailer, phase: itemModel.heroPhase))
#elseif os(macOS)
      .modifier(HeroTrailerToolbar(trailer: trailer, phase: itemModel.heroPhase))
#endif
  }

  /// `body`'s second part: sheets, loading and the page's appear/disappear work.
  private var pageWithSheets: some View {
    pageScaffold
      .titleEditor(item: $editorTarget) { target in
        TitleEditorModel(target: target,
                         images: appContext.metadataService.images,
                         ids: TitleIDsModel(
                          target: target,
                          images: appContext.metadataService.images,
                          knownIDs: knownTitleIDs,
                          knownKind: (itemModel.external?.isSeries ?? itemModel.hero.mediaItem.isSeries) ? "show" : "movie",
                          findCandidates: { await itemModel.titleIDCandidates() }),
                         onSaved: { await itemModel.resetLocalCache() })
      }
#if !os(tvOS)
      .sheet(isPresented: $showsDownloadSheet) {
        DownloadEpisodesSheet(model: itemModel,
                              initialSeason: itemModel.hero.mediaItem.primaryEpisode?.0.number)
      }
#endif
      .sheet(item: $ratingTarget) { ratingSheet($0) }
#if DEBUG
      // `-PIRATICOpenItem <id> -PIRATICOpenImagePicker logo|backdrop|ids|details`: screenshots
      // of the title editor's section with the live worker's answers.
      .onChange(of: itemModel.hero.itemLoaded, initial: true) { _, loaded in
        guard loaded, editorTarget == nil, ratingTarget == nil else { return }
        // `-PIRATICOpenRating title` (`season`, `episode`: the rail's own): its screenshots.
        if UserDefaults.standard.string(forKey: "PIRATICOpenRating") == "title" { rateAction?() }
        // `-PIRATICOpenDownloadSheet YES`: a series' Download sheet, for its screenshots.
        if UserDefaults.standard.bool(forKey: "PIRATICOpenDownloadSheet") {
          Self.downloadPressed(itemModel, showsSheet: $showsDownloadSheet)
        } else if let section = TitleEditorSection.launch {
          imageAdminActions?.onEdit(section)
        }
      }
#endif
      .task {
        // A model kept for this route (`MediaItemModelCache`) is already loaded: the page
        // comes back as it was instead of fetching again from nothing.
        guard !itemModel.hero.itemLoaded, !itemModel.isHeld else { return }
        itemModel.fetchData()
      }
      // Back from the player: the page never unmounted, so repaint the rail and the hero
      // from what the player just wrote locally. No-op until the payload has loaded.
      .onAppear {
        itemModel.repaintFromLocalProgress()
        itemModel.noteOpened()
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
          itemModel.noteOpened()
          PerfSignpost.endTitleOpen(reason: "painted", id: "\(itemModel.mediaItemId)")
        }
      }
      .onDisappear {
        // Its TMDB id is known by now.
        itemModel.noteOpened()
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
          Task { playResolved(await PlaybackSources.of(kind.rawValue).openCard(in: itemModel.resolver)) }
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

  /// The title editor and the worker's maintenance actions, for an admin with a token.
  private var imageAdminActions: TitleImageAdminActions? {
    guard paintsPage else { return nil }
    let item = itemModel.hero.mediaItem
    let target = TitleImagePickerTarget(kinopubID: item.id, imdb: item.imdb,
                                        title: item.displayTitle, kinopoisk: item.kinopoisk,
                                        overview: item.id > 0 ? itemModel.handTexts.source(of: item).plot : nil)
    return imageAdminActions(target: target, kinopoisk: item.kinopoisk, trailers: trailerOptions)
  }

  private func imageAdminActions(target: TitleImagePickerTarget, kinopoisk: Int?,
                                 trailers: TrailerOptions?) -> TitleImageAdminActions? {
    TitleImageAdminActions.make(
      target: target,
      kinopoisk: kinopoisk,
      images: appContext.metadataService.images,
      onEdit: { section in
        var target = target
        target.section = section
        editorTarget = target
      },
      onArtworkChanged: { await itemModel.resetLocalCache() },
      report: { itemModel.hero.hudToast = $0 },
      trailers: trailers,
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

  /// The player of this title's trailer, from the banner or the row it plays in. A TMDB card's
  /// plays under the card's own id while the page is Кинопаб's.
  @discardableResult
  private func takeLiveTrailer() -> Bool {
    let id = itemModel.hero.mediaItem.id
    if trailer.adoptLiveIfPossible(itemID: id) { return true }
    guard let card = itemModel.knownTrailer?.itemID, card != id else { return false }
    return trailer.adoptLiveIfPossible(itemID: card)
  }

  /// A trailer was chosen in «Trailer ›»: forget the kept answer, drop the playing one, ask again.
  private func trailerChosen() async {
    let id = itemModel.mediaItemId
    await appContext.metadataService.tvoeTrailers?.forgetTrailers(
      kinopub: id > 0 ? id : nil, tmdb: ExternalTitle(itemID: id)?.tmdbKey)
    itemModel.forgetKnownTrailer()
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
  /// What «…» lists now (`TitleMenuState`).
  private var menuState: TitleMenuState {
    let hero = itemModel.hero
    let item = hero.mediaItem
    var state = TitleMenuState()
    state.isExternal = itemModel.isExternal
    state.canRate = rateAction != nil
    state.ownScore = ownScore
#if os(macOS)
    let showsLinks = true
#else
    // iPhone: its row has no «…» of its own, so the title's pages elsewhere are here.
    let showsLinks = barCarriesActions || itemModel.isExternal
#endif
    if showsLinks { state.links = menuLinks }
    if let admin = imageAdminActions {
      state.admin = .init(target: admin.target, kinopoisk: admin.kinopoisk, trailers: admin.trailers)
    }
    guard !itemModel.isExternal else { return state }
    // The marks need the details (a series' episode, a film's video), a series' rating too:
    // until they come the rest of the menu works and these rows wait, grey.
    let isWaiting = !hero.itemLoaded && !hero.loadFailed
    state.rateWaits = isWaiting && !state.canRate && !hero.isUnreleased
    if !hero.isWatched, hero.itemLoaded {
      state.mark = item.primaryEpisode.map {
        .episode(season: $0.0.number, number: $0.1.number, seasonCount: item.seasons?.count ?? 1,
                 wider: item.widerWatchedMarks)
      } ?? .film
    } else if !hero.isWatched, isWaiting {
      state.mark = .waiting
    }
#if !os(macOS)
    if itemModel.downloadPhase != nil, item.isSeries, !(item.seasons ?? []).isEmpty {
      state.autoDownloadID = itemModel.mediaItemId
    }
#endif
    state.isSeries = item.isSeries
    state.isWatched = hero.isWatched
    state.isBookmarked = itemModel.isBookmarked
    state.isInHistory = itemModel.isInWatchHistory
    state.folders = hero.folders.map {
      .init(id: $0.id, title: $0.title, isOn: hero.folderIDsContainingItem.contains($0.id))
    }
    state.shareURL = piraticWebURL(itemID: item.id)
    state.title = item.title
    return state
  }

  /// «Перейти в ›»: kino.pub, TMDB, IMDb and the rest, as the sources name them.
  private var menuLinks: [SeasonLinks.Link] {
    let item = itemModel.hero.mediaItem
    let metadata = itemModel.hero.externalMetadata
    var links: [SeasonLinks.Link]
    if let external = itemModel.external {
      // The stand-in has no seasons: its kind is the TMDB one (Shakedown went to /movie/, 404).
      links = TitleLinks.links(metadata: metadata, isSeries: external.isSeries, imdbID: item.imdb)
      if !links.contains(where: { $0.name == "TMDB" }), let url = external.tmdbPageURL {
        links.insert(SeasonLinks.Link(name: "TMDB", url: url), at: 0)
      }
    } else {
      links = TitleLinks.links(metadata: metadata, isSeries: item.isEpisodic, imdbID: item.imdb, kinopubID: item.id)
    }
    return links + (itemModel.extras.concertMusic?.links ?? []).map { SeasonLinks.Link(name: $0.name, url: $0.url) }
  }

  private var menuActions: TitleMenuActions {
    TitleMenuActions(
      rate: { rateAction?() },
      toggleFolder: { id in
        guard let folder = itemModel.hero.folders.first(where: { $0.id == id }) else { return }
        itemModel.toggleFolder(folder)
      },
      newFolder: {
        newFolderName = ""
        showsNewFolderPrompt = true
      },
      browseWatchlist: { Self.openWatchlist(navigationState) },
      admin: { imageAdminActions(target: $0.target, kinopoisk: $0.kinopoisk, trailers: $0.trailers) }
    )
  }
#endif

  /// The same list for the arrow in «Информация»; Apple TV has no browser to open it in.
  private var infoPopupLinks: [InfoPopupLink] {
#if os(tvOS)
    []
#else
    menuLinks.map { InfoPopupLink(name: $0.name, url: $0.url) }
#endif
  }

#if os(iOS) || os(visionOS)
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
      }
    } else {
      // The hidden item's content while no source is known: a bar item that starts empty
      // stays empty once shown.
      Button {} label: {
        ToolbarDownloadLabel(phase: .idle, mediaItem: itemModel.hero.mediaItem)
      }
      .disabled(true)
    }
  }

#endif

#if os(iOS) || os(visionOS)
  /// The page's secondary actions, in the one place a platform with a toolbar puts them. Never
  /// greyed out while the details load: what it holds works from the card's copy, and what
  /// needs the details waits for them inside (Sasha, 2026-12-01).
  private var overflowMenu: some View {
    Menu {
      DeferredMenuContent { TitleMenuItems(state: menuState, model: itemModel, actions: menuActions) }
    } label: {
      Label("More", systemImage: "ellipsis")
        .accessibilityIdentifier("piratic.title.more")
    }
  }
#endif

  /// The hero's Trailer where kino.pub has none to play: TMDB's first on the title page, for a
  /// title kino.pub does not have; on any page the one it was opened from (`KnownTrailers`).
  private var externalTrailer: TrailerRef? {
    let known = itemModel.knownTrailer?.video
    guard itemModel.isExternal else { return known }
    return titlePageVideos.first { $0.type.caseInsensitiveCompare("Trailer") == .orderedSame }
      ?? titlePageVideos.first ?? known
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

          BelowHeroRows(builtAtOnce: itemModel.scrollMemory.y > 1 || heldPage != nil) {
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
          let plexLogoProbe = itemModel.plexHeroPictureProbe(.logo)
          let plexBackdropProbe = itemModel.plexHeroPictureProbe(.backdrop)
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
                            // Weak: the Mac keeps an opened menu, and the button it is on, for good.
                            onFolderToggle: { [weak model = itemModel] in model?.toggleFolder($0) },
                            onCreateFolder: { itemModel.createFolderAndAdd(named: $0) },
                            onBookmarkTap: { [weak model = itemModel] in model?.toggleBookmark() },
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
                            onDownload: { [weak model = itemModel, $showsDownloadSheet] in
                              guard let model else { return }
                              Self.downloadPressed(model, showsSheet: $showsDownloadSheet)
                            },
                            onPauseDownload: { [weak model = itemModel, $showsDownloadSheet] in
                              guard let model else { return }
                              if Self.opensDownloadSheet(model) { $showsDownloadSheet.wrappedValue = true }
                              else { model.pauseCurrentDownload() }
                            },
                            onDeleteDownload: { itemModel.deleteCurrentDownload() },
                            onAskDeleteDownload: { confirmsDownloadDeletion = true },
                            onDownloadSeason: { [weak model = itemModel] in model?.downloadSeason($0) },
                            onDownloadUnwatchedInSeason: { [weak model = itemModel] in model?.downloadUnwatchedInSeason($0) },
                            onDownloadAllEpisodes: { [weak model = itemModel] in model?.downloadAllEpisodes() },
                            onMarkUnwatchedInSeason: { itemModel.markUnwatchedInSeason($0) },
                            onMarkAllEpisodesWatched: { itemModel.markAllEpisodesWatched() },
                            onMarkWatched: { itemModel.markWatched($0) },
                            onRemoveWatched: { itemModel.removeWatched() },
                            titleLogoURL: itemModel.heroLogoURL,
                            titleLogoRequestKind: itemModel.heroLogoRequestKind,
                            titlePartnerLine: itemModel.heroTitlePartnerLine,
                            preferredBackdropURL: itemModel.heroBackdropURL,
                            openingBackdropURLs: openingBackdropURLs,
                            openingPosterURL: itemModel.openingPosterURL,
                            openingColors: itemModel.openingColors,
                            opensFromList: itemModel.opensFromList,
                            logoBlursIn: !fromBanner && !itemModel.opensOnKnownPage && !itemModel.opensFromList,
                            bannerItemID: bannerItemID,
                            localCacheEpoch: itemModel.hero.localCacheEpoch,
                            ageRating: itemModel.hero.externalMetadata.ageRating,
                            externalMetadata: itemModel.hero.externalMetadata,
                            popupLinks: infoPopupLinks,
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
                            // A film on the viewer's own server plays, whatever its dates say.
                            isUnreleasedTitle: itemModel.hero.isUnreleased
                              && (connected == nil || itemModel.hero.mediaItem.isEpisodic || itemModel.resolver.serverTitles.isEmpty),
                            upcomingReleaseText: itemModel.upcomingReleaseText,
                            waiting: itemModel.hero.waiting,
                            isRatedBeforeRelease: itemModel.isRatedBeforeRelease,
                            externalTrailer: externalTrailer,
                            playExternalTrailer: { await playExternalTrailer() },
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
      .task(id: plexLogoProbe) {
        await itemModel.checkPlexHeroPictureFallback(.logo, probe: plexLogoProbe)
      }
      .task(id: plexBackdropProbe) {
        await itemModel.checkPlexHeroPictureFallback(.backdrop, probe: plexBackdropProbe)
      }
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
      .task(id: opensSoap4meFilm) {
        if opensSoap4meFilm { itemModel.resolver.probeSoap4meFilm() }
      }
#else
      .task(id: whereToWatchRowProbe) {
        guard let probe = whereToWatchRowProbe else { return }
        let season = probe.episode?.season, episode = probe.episode?.episode
        itemModel.resolver.probeServers(season: season, episode: episode)
        itemModel.resolver.probeAddons(season: season, episode: episode)
        itemModel.resolver.probeSoap4me()
        itemModel.resolver.probeSoap4meFilm()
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
    guard showsRatings else { return 0 }
    return RatingSources.summaries(for: itemModel.hero.mediaItem,
                                   metadata: itemModel.hero.externalMetadata,
                                   likeCount: itemModel.hero.likeCount,
                                   dislikeCount: itemModel.hero.dislikeCount).total
#endif
  }

  /// Nobody has rated a title not out yet, unless a festival showed it.
  private var showsRatings: Bool { !itemModel.hero.isUnreleased || itemModel.isRatedBeforeRelease }

  /// The phone hero's scores line opens the whole ratings page.
  private var openRatingsPageAction: (() -> Void)? {
#if os(tvOS)
    nil
#else
    !showsRatings ? nil : { [navigationState, itemModel] in
      navigationState.push(.ratingsAndReviews(itemModel.ratingsPayload()))
    }
#endif
  }

  /// The hero's «323K» scrolls down to «Оценки и рецензии» (Sasha, 2026-12-01).
  private var showRatingsAction: (() -> Void)? {
#if os(tvOS)
    nil
#else
    !showsRatings ? nil : { scrollRequest = Self.ratingsAnchor }
#endif
  }

  private var opensDownloadSheet: Bool { Self.opensDownloadSheet(itemModel) }

  private static func opensDownloadSheet(_ model: MediaItemModel) -> Bool {
    model.hero.mediaItem.isSeriesTitle && !model.downloadSeasons.isEmpty
  }

  /// The hero's Download: a series opens the seasons and episodes sheet, a film starts.
  private static func downloadPressed(_ model: MediaItemModel, showsSheet: Binding<Bool>) {
    if opensDownloadSheet(model) {
      showsSheet.wrappedValue = true
    } else {
      model.startCurrentDownload()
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
    let limit = MediaActionCatalog.versionPillLimit(showsTrailer: itemModel.hero.mediaItem.trailerURL != nil
      || externalTrailer != nil)
    return variants.indices.contains(limit) ? variants[limit].id : nil
  }

  /// Real seasons, or — under `FeatureFlags.fakeSeasonsOnMovies` — a fabricated one for
  /// titles that have none. **Temporary diagnostic, delete with the flag.**
  private var seasonsForDisplay: [Season]? {
    let known = itemModel.seasons.externalSeasons
    if let real = itemModel.hero.mediaItem.seasons, !real.isEmpty {
      guard !itemModel.isExternal, let known,
            let last = real.map({ $0.titleSeasonNumber ?? $0.number }).max() else { return real }
      // A notification can already know the next numbered season while the provider's
      // title payload still has just the preceding ones.
      return real + known.filter { $0.number > last }
    }
    if let known { return known }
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

  /// The place of the videos rail. A page that takes over from the card's (`heldTitlePage`)
  /// keeps what stood there until it knows itself: the rows went for up to a second.
  private var videosPlace: TitleVideosPlace {
    let own = itemModel.playback.videosPlace
    return own == .unknown ? heldPage?.playback.videosPlace ?? own : own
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
#if os(tvOS)
    { [weak model = itemModel, $whereToWatchEpisode] season, episode in
      guard let model else { return }
      $whereToWatchEpisode.wrappedValue = EpisodeNumbers(season: season, episode: episode)
      Self.askSources(of: model, season: season, episode: episode)
    }
#else
    { [weak model = itemModel, $whereToWatchEpisode, $episodeWhereToWatchRequest] season, episode in
      guard let model else { return }
      $whereToWatchEpisode.wrappedValue = EpisodeNumbers(season: season, episode: episode)
      Self.askSources(of: model, season: season, episode: episode)
      $episodeWhereToWatchRequest.wrappedValue = true
    }
#endif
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
    let numbers = EpisodeText(season: episode.season, number: episode.episode, seasonCount: seasonCount,
                              noun: itemModel.hero.mediaItem.episodeNoun)
    return "\(title) · \(numbers.formatted(.long))"
  }

  /// The sources of the magnifying glass's episode that play here. A connected one without
  /// the episode says so: the viewer looks for it by name.
  private func episodeSources(_ numbers: EpisodeNumbers) -> [VersionSource] {
    var sources = versionSources(for: (numbers.season, numbers.episode), onExternalPage: true)
      .filter { !$0.opensOutside }
    for source in PlaybackSources.services where !sources.contains(where: { $0.id == source.id })
      && source.saysItLacks(season: numbers.season, episode: numbers.episode, in: itemModel.resolver) {
      sources.append(VersionSource(id: source.id, name: source.name,
                                   detail: "VersionPicker_NoEpisode".localized(itemModel.hero.mediaItem.episodeNoun), status: .missing))
    }
    if let kinoPub = kinoPubCopySource(numbers) { sources.insert(kinoPub, at: 0) }
    return sources
  }

  /// Кинопаб's row on a page opened without it: the episode itself, or that it is not there.
  private func kinoPubCopySource(_ numbers: EpisodeNumbers) -> VersionSource? {
    guard authState.userState == .authorized,
          let answer = itemModel.kinoPubCopyEpisode(season: numbers.season, episode: numbers.episode) else { return nil }
    var row = VersionSource(id: VersionSourceMemory.kinoPub, name: String(localized: "VersionPicker_KinoPub"))
    switch answer {
    case .checking:
      row.status = .checking
    case .found(let episode):
      row.facts = kinoPubFacts(of: episode)
      row.resolve = { .play(episode, .media) }
    case .missing:
      row.status = .missing
      row.detail = "VersionPicker_NoEpisode".localized(itemModel.hero.mediaItem.episodeNoun)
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
    for offer in itemModel.tvWatchOffers ?? [] where !listed.contains(offer.provider.id) && !offer.isComing {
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
    { [weak model = itemModel] list in model.map { AnyView(list.downloadPrompts($0)) } ?? list }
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
    rail.seasonCompany = { [weak model = itemModel] info, open in
      guard let model else { return nil }
      return SeasonPopupCompany(info: info, item: model.hero.mediaItem, titleCast: model.castSection,
                                originalLanguage: model.hero.externalMetadata.originalLanguage,
                                linkProvider: model.linkProvider, open: open).map { AnyView($0) }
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

  /// The rail's actions never take `self` and hold the model weakly: its menus' actions take
  /// the whole rail, and the Mac keeps an opened menu for good.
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
                    onUnavailableSelected: { [weak model = itemModel] message, systemImage in
                      model?.hero.hudToast = HudToast(systemImage: systemImage, title: message)
                    },
                    isFollowing: itemModel.hero.isInWatchlist,
                    // A TMDB series is followed on the device (`LocalFollowStore`).
                    onToggleFollow: itemModel.hero.itemLoaded
                      ? { [weak model = itemModel] in model?.toggleWatchlist() } : nil,
                    onFindElsewhere: findElsewhereAction,
                    isCatalogOnly: itemModel.isExternal,
                    onHide: { [weak model = itemModel] episode, season in
                      model?.hide(episode: episode, season: season)
                    },
                    onToggleWatched: { [weak model = itemModel] episode, season in
                      model?.toggleWatched(episode: episode, season: season)
                    },
                    onMarkWatchedUpTo: { [weak model = itemModel] episode, season in
                      model?.markWatched(upTo: episode, in: season)
                    },
                    onMarkMissing: { [weak model = itemModel] numbers, watched in
                      model?.setWatched(watched, missingEpisodes: numbers)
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
                    onToggleSeasonWatched: itemModel.isExternal ? nil : { [weak model = itemModel] season in
                      model?.toggleWatched(season: season)
                    },
                    onDownloadSeason: itemModel.isExternal ? nil : { [weak model = itemModel] season in
                      model?.downloadSeason(season)
                    },
                    itemID: itemModel.mediaItemId,
                    onRate: { [$ratingTarget] in $ratingTarget.wrappedValue = $0 },
                    onDownloadEpisode: itemModel.isExternal ? nil : { [weak model = itemModel] episode, season in
                      model?.downloadEpisode(episode, in: season)
                    },
                    seasonPosters: { [weak model = itemModel] number in
                      await model?.seasonPosters(number) ?? []
                    },
                    myShowsEpisode: { [weak model = itemModel] season, episode in
                      await model?.myShowsEpisode(season: season, episode: episode)
                    },
                    soap4meEpisode: { [weak model = itemModel] season, episode in
                      await model?.soap4meEpisode(season: season, episode: episode)
                    },
                    connectedEpisodes: connectedEpisodes,
                    playFromSource: { [weak model = itemModel] sourceID, season, episode in
                      guard let model else { return .failed(String(localized: "VersionPicker_NoAnswer")) }
                      if sourceID == VersionSourceMemory.kinoPub {
                        guard case .found(let own)? = model.kinoPubCopyEpisode(season: season, episode: episode)
                        else { return .failed("VersionPicker_NoEpisode".localized(model.hero.mediaItem.episodeNoun)) }
                        return .play(own, .media)
                      }
                      return await PlaybackSources.of(sourceID).open(season: season, episode: episode, in: model.resolver)
                    },
                    onServerFailure: { [errorHandler, $serverFailure] in
                      Self.showServerFailure($0, errorHandler: errorHandler, picker: $serverFailure)
                    },
                    episodeStills: { [weak model = itemModel] season, episode in
                      await model?.episodeStills(season: season, episode: episode) ?? []
                    },
                    episodeSiteRatings: { [weak model = itemModel] season, episode in
                      await model?.episodeSiteRatings(season: season, episode: episode)
                    },
                    seasonDetails: { [weak model = itemModel] number in
                      await model?.seasonDetails(number)
                    },
                    seriesInfo: SeriesInfoPopupContent.Model(
                      title: itemModel.hero.mediaItem.displayTitle,
                      originalTitle: itemModel.hero.mediaItem.originalTitle != itemModel.hero.mediaItem.displayTitle
                        ? itemModel.hero.mediaItem.originalTitle : nil,
                      summary: MediaItemSynopsisSummary(mediaItem: itemModel.hero.mediaItem,
                                                        metadata: itemModel.hero.externalMetadata,
                                                        connected: connectedSource.map(opening(of:)))),
                    imdbID: itemModel.hero.mediaItem.imdb,
                    seriesEpisodeScores: { [weak model = itemModel] in await model?.seriesEpisodeScores() ?? [:] },
                    seriesServiceScores: { [weak model = itemModel] in await model?.seriesServiceScores() ?? [:] },
                    loadSpecials: { [weak model = itemModel] in await model?.specialEpisodes() ?? [] },
                    episodeListChrome: episodeListChrome,
                    onSeasonVisible: { [weak model = itemModel] seasonNumber in
                      model?.trackPageTask { await $0.ensureSeasonSchedule(seasonNumber) }
                    },
                    onOfficialSeasonVisible: { [weak model = itemModel] seasonNumber in
                      model?.trackPageTask { await $0.ensureOfficialSeasonSchedule(seasonNumber) }
                    })
  }

#if !os(tvOS)
  @ViewBuilder
  private var contentSections: some View {
    VersionsArrival(hasVersions: !itemModel.hero.mediaItem.playbackVariants.isEmpty) { showsVersions in
    VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
      if let seasons = seasonsForDisplay, !seasons.isEmpty {
        seasonsRail(seasons)
      }
      if seasonsForDisplay?.isEmpty ?? true, itemModel.kinopubEpisodesPending, !itemModel.hero.loadFailed,
         itemModel.hero.mediaItem.isEpisodic {
        SeasonsRailView.Placeholder(metadata: itemModel.hero.externalMetadata, noun: itemModel.hero.mediaItem.episodeNoun)
      }

      // Versions of one film sit under the episodes (Sasha, 2026-11-04: seasons/episodes,
      // versions, trailers and videos, ratings), so for a film they are the first row under
      // the hero — "what can I play right now" is the cheapest thing to reach on a remote.
      // Empty for everything with one video, which is almost every film.
      if showsVersions {
        versionsRail
          .modifier(VersionsScrollAnchor(phase: itemModel.heroPhase, id: Self.versionsAnchor))
          // Once the rows under it have moved out of its place, or both are read at once.
          .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.15)),
                                  removal: .opacity))
      }

      // Trailers, teasers and the rest: kino.pub's trailer, then TMDB's videos on YouTube.
      // Empty cards until the first video is ready, so nothing under them moves.
      if !trailerEntriesEmpty || videosPlace.isHeld {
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
        .modifier(HeldUntilVideosKnown(isHeld: videosPlace == .unknown))
        .onAppear { itemModel.videosRowsAppeared() }
    }
    .modifier(VideosPlaceClosing(place: videosPlace))
    }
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
      if showsRatings {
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
                                   lacksEpisode: { lacksRowEpisode($0) },
                                   episodeNoun: itemModel.hero.mediaItem.episodeNoun,
                                   kinoPub: itemModel.kinoPubWatchEntry,
                                   kinoPubCatalogID: itemModel.playback.kinoPubCatalogID,
                                   servers: itemModel.resolver.serverRows.map { .server($0) },
                                   filmix: itemModel.resolver.filmixRowFiles.isEmpty ? nil : {
                                     playResolved(await FilmixPlaybackSource().openCard(in: itemModel.resolver))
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
                                    relatedItem: { [weak model = itemModel] in model?.relatedItem(forCardID: $0) },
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
    return MediaItemBlurredBackdrop(urls: urls, placeholder: poster,
                                    cardColors: cardPictureColors ?? itemModel.openingColors)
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
    if let backdrop = itemModel.heroBackdropURL, let colors = Artwork.colors(for: backdrop) {
      return colors
    }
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
#if DEBUG
    // `-PIRATICFixtureSource soap4me -PIRATICFixtureSourceStream <url>`: that source has it.
    if let id = DebugLaunch.fixtureSource, DebugLaunch.fixtureSourceStream != nil {
      return [pressable(VersionSource(id: id, name: id, resolve: { [itemModel] in
        .init(await itemModel.playCopy(from: id, season: numbers?.season, episode: numbers?.episode), orFailed: id)
      }))]
    }
#endif
    var sources = itemModel.resolver.versionSources(SourceQuery(
      season: numbers?.season, episode: numbers?.episode, countsSeries: countsSeries)).map(pressable)
    if numbers == nil, itemModel.isConcert { sources += concertSources(besides: Set(sources.map(\.id))) }
    // Then the services «Где смотреть» knows (Иви, Кинопоиск, Okko…): each opens in its own
    // app or site (Sasha 2026-12-14: «наш сервер отвечает за где смотреть… в конец можно их
    // вставлять»). Searches by name (Rutube, VK) are not a copy of this episode: left out.
    let listed = Set(sources.map(\.id))
    let playedHere = Set(PlaybackSources.services.filter { !$0.isFoundByName }.map(\.id))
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
      guard !listed.contains(id), id != VersionSourceMemory.kinoPub, !playedHere.contains(id),
            !offer.kinds.contains(.search) || offer.kinds.count > 1,
            !offer.isSearchLink, !offer.isComing, let url = offer.url else { continue }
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

  /// A source's row as the page opens it where nothing else resolves it (the hero's Play): the
  /// player, or a toast when the source gives nothing.
  private func pressable(_ source: VersionSource) -> VersionSource {
    guard let resolve = source.resolveAloud ?? source.resolve else { return source }
    var source = source
    source.play = { Task { @MainActor in playResolved(await resolve()) } }
    return source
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
      .filter { !$0.element.opensOutside && $0.element.status != .missing
        && !ServerSourceID.isRemembered($0.element.id, as: failedSource, titleID: itemModel.hero.mediaItem.id) }
      .sorted { lhs, rhs in
        let left = (lhs.element.status == .ready ? 0 : 1, -TitlePlaybackFacts.rank(lhs.element.facts), lhs.offset)
        let right = (rhs.element.status == .ready ? 0 : 1, -TitlePlaybackFacts.rank(rhs.element.facts), rhs.offset)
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
      if let module { return VersionSourceMemory.lampacServiceID(module) }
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
    guard let source = VersionSource.remembered(sourceID, titleID: titleID, in: sources), let resolve = source.resolve else {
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
    guard let source = VersionSource.remembered(id, titleID: itemModel.hero.mediaItem.id,
                                                in: versionSources(for: (season, episode), onExternalPage: true)),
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

  /// Another player here can open the file: offers it, else says what went wrong.
  private static func showServerFailure(_ failure: ServerPlayFailure, errorHandler: ErrorHandler,
                                        picker: Binding<ServerPlayFailure?>) {
    if failure.players.isEmpty { errorHandler.setMessage(failure.text) } else { picker.wrappedValue = failure }
  }

  /// A «Где смотреть» card on the page: it spins until its video is ready, a toast when the
  /// source gives nothing. The popup's rows load in place instead (`WhereToWatchSheet`).
  private func playResolved(_ outcome: PlaybackAlternatives.Outcome) {
    switch outcome {
    case .failed(let text): errorHandler.setMessage(text)
    case .serverFailed(let failure):
      Self.showServerFailure(failure, errorHandler: errorHandler, picker: $serverFailure)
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
      errorHandler.setMessage(String(format: "MediaItem_ServerNoEpisode".localized(itemModel.hero.mediaItem.episodeNoun),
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
    let next = isSeries ? externalEpisodeToPlay : nil
    func lead(_ source: any PlaybackSource, server: MediaServerTitle? = nil) -> ConnectedSource? {
      source.lead(next: next, in: itemModel.resolver).map { lead in
        ConnectedSource(id: source.id, episode: lead.episode, server: server, play: { playResolved(await lead.resolve()) })
      }
    }
    sources += itemModel.resolver.serverTitles.compactMap { lead(PlaybackSources.of($0.source.kind.rawValue), server: $0) }
    if authState.userState == .authorized {
      if !isSeries, case .found(let film)? = itemModel.playback.kinoPubCopy, film.videos?.isEmpty == false {
        sources.append(ConnectedSource(id: VersionSourceMemory.kinoPub, play: { playResolved(.play(film, .media)) }))
      } else if isSeries, let next = itemModel.kinoPubCopyNext {
        sources.append(ConnectedSource(id: VersionSourceMemory.kinoPub,
                                       episode: EpisodeNumbers(season: next.season, episode: next.episode),
                                       play: { playResolved(.play(next.item, .media)) }))
      }
    }
    sources += PlaybackSources.services.compactMap { lead($0) }
    sources += itemModel.resolver.addonProviders.compactMap { lead(PlaybackSources.of($0.id.rawValue)) }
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
  /// Play opens soap4.me's film, or may: the line above the button names its file. On the other
  /// platforms «Где смотреть»'s row asks for every film.
  private var opensSoap4meFilm: Bool {
    let item = itemModel.hero.mediaItem
    guard !item.isSeriesTitle, itemModel.isExternal || VersionSourceMemory.last(for: item.id) == "soap4me"
    else { return false }
    return (itemModel.playback.watchOffers ?? []).contains { itemModel.resolver.playsSoap4meInApp($0) }
  }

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
  /// The service has the series but not the episode its card would open, and says so.
  private func lacksRowEpisode(_ offer: WatchOffer) -> Bool {
    guard itemModel.hero.mediaItem.isSeriesTitle, let next = whereToWatchRowEpisode else { return false }
    return PlaybackSources.of(offer.provider.id)
      .saysItLacks(season: next.season, episode: next.episode, in: itemModel.resolver)
  }

  /// «Где смотреть»'s sources, the page's cards and the popup's rows alike: what each has of
  /// what Play opens.
  private var whereToWatchRowSources: [VersionSource] {
    // Not out yet: what a source lists under its name is another title.
    guard !itemModel.hero.isUnreleased else { return [] }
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
    guard !itemModel.hero.isUnreleased,
          itemModel.playback.watchOffers != nil || !itemModel.resolver.serverTitles.isEmpty else { return nil }
    let episode = whereToWatchRowEpisode
    if itemModel.hero.mediaItem.isSeriesTitle, episode == nil { return nil }
    return WhereToWatchRowProbe(episode: episode, kinoPubID: itemModel.playback.kinoPubCatalogID,
                                servers: itemModel.resolver.serverRows.map(\.title),
                                modules: itemModel.resolver.lampacBalancers.map(\.id),
                                addons: itemModel.resolver.addonProviders.map(\.id.rawValue),
                                soap4me: itemModel.resolver.canPlayFromSoap4me ? itemModel.resolver.soap4meID : nil,
                                soap4meFilm: (itemModel.playback.watchOffers ?? []).contains { itemModel.resolver.playsSoap4meInApp($0) })
  }

  private struct WhereToWatchRowProbe: Hashable {
    let episode: EpisodeNumbers?
    let kinoPubID: Int?
    let servers: [MediaServerTitle]
    let modules: [String]
    let addons: [String]
    /// soap4.me's series, where this device plays from it.
    let soap4me: Int?
    /// Its film plays here: the services' first answer can come without it.
    let soap4meFilm: Bool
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
    return KinoPubCopyPlay(facts: kinoPubCopyFacts, lacksEpisode: lacksEpisode, noun: itemModel.hero.mediaItem.episodeNoun,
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
      return .failed("VersionPicker_NoEpisode".localized(itemModel.hero.mediaItem.episodeNoun))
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
    if source.id == VersionSourceMemory.kinoPub {
      if let own = kinoPubCopyFacts { facts = own }
      if case .found(let copy)? = itemModel.playback.kinoPubCopy, let seasons = copy.seasons, !seasons.isEmpty {
        volume = .init(seasons: seasons.count, episodes: seasons[0].episodes.count)
      }
    } else {
      let origin = PlaybackSources.of(source.id)
      if let own = origin.opening(season: season, episode: episode, in: resolver) { facts = own }
      if let season, let seasons = origin.extent(season: season, in: resolver)?.seasons.filter({ $0 > 0 }),
         let first = origin.extent(season: seasons.first ?? season, in: resolver) {
        volume = .init(seasons: seasons.count, episodes: first.episodes)
      }
    }
    if facts.runtime == nil, let season, let episode {
      facts.runtime = TitlePlaybackFacts.runtimeText(itemModel.officialEpisodes
        .first { $0.seasonNumber == season && $0.episodeNumber == episode }?
        .runtime.map { TimeInterval($0 * 60) })
    }
    return ConnectedOpening(playback: facts, volume: volume)
  }

  /// What a service's card or «Где смотреть» row plays here: the video Lampac found for it, else
  /// the source's own film or episode.
  private func resolveServiceInApp(_ offer: WatchOffer) async -> PlaybackAlternatives.Outcome {
    let resolver = itemModel.resolver
    if offer.provider.id == WatchOffer.filmix.provider.id {
      // The popup's voice row says which; the row and the card play the remembered one.
      let pick = itemModel.whereToWatchFeed.filmixPick
      itemModel.whereToWatchFeed.filmixPick = nil
      return await FilmixPlaybackSource().openCard(voice: pick, in: resolver)
    }
    if let found = resolver.lampacOffers[offer.provider.id] {
      return .init(await resolver.lampacPlay(offer: found), orFailed: String(localized: "MediaItem_LampacPlayFailed"))
    }
#if os(tvOS)
    if PlaybackResolver.isLampacSite(offer) {
      let next = itemModel.hero.mediaItem.isSeriesTitle ? whereToWatchRowEpisode : nil
      return .init(await resolver.lampacSitePlay(offer, season: next?.season, episode: next?.episode),
                   orFailed: String(localized: "MediaItem_LampacPlayFailed"))
    }
#endif
    return await PlaybackSources.of(offer.provider.id).openCard(in: resolver)
  }

  /// The hero's Trailer on a title kino.pub does not have, played in our own player
  /// (Sasha, 2026-12-16: «че тут плей на кнопке трейлера а открывается ютуб»): the worker's
  /// best trailer with sound (TVOE, ivi, START, Kinopoisk, Apple — Russian first), else
  /// TMDB's video when it has a stream of its own, else that YouTube video resolved on the
  /// device. The YouTube app (the web elsewhere) only when none of them plays.
  private func playExternalTrailer() async {
    let item = itemModel.hero.mediaItem
    if let best = await bestTrailer(itemID: item.id) {
      return showExternalPlayer(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                                              name: nil, streamURL: best.url, userAgent: nil,
                                              sourceKey: best.url.absoluteString,
                                              isHLS: best.isHLS))
    }
    guard let video = externalTrailer else { return }
    if let stream = video.streamURL {
      return showExternalPlayer(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                                              name: video.name, streamURL: stream, userAgent: nil,
                                              sourceKey: video.key, isHLS: video.isHLS, pageURL: video.webURL))
    }
    var answer = YouTubeStreamResolver.Answer.nothing
    if FeatureFlags.youTubeInAppPlayerEnabled, video.isYouTube {
      answer = await YouTubeStreamResolver.shared.answer(for: video.key, within: TrailersRailView.resolveDeadline)
    }
    if case .stream(let stream) = answer {
      return showExternalPlayer(ExternalVideo(titleID: item.id, titleName: item.localizedTitle,
                                              name: video.name, streamURL: stream.masterURL,
                                              userAgent: stream.userAgent, sourceKey: video.key,
                                              isHLS: stream.isHLS, pageURL: video.webURL))
    }
#if os(tvOS)
    await WatchServiceApp.openYouTube(video)
#else
    // No stream of ours: YouTube's embedded player, still inside the app, unless YouTube
    // wants a sign-in, which that player cannot get past either.
    if video.isYouTube, answer != .signIn {
      YouTubeEmbedPlayer.open(video, titleName: item.localizedTitle)
    } else if let url = video.webURL {
      openURL(url)
    }
#endif
  }

  /// The worker's best trailer with sound; else that of the season whose card opened the page.
  private func bestTrailer(itemID: Int) async -> HeroTrailerRef? {
    guard let client = appContext.metadataService.tvoeTrailers else { return nil }
    let own = if let external = ExternalTitle(itemID: itemID) {
      await client.heroTrailers(tmdb: external.tmdbKey)
    } else {
      await client.heroTrailers(kinopub: itemID)
    }
    if let best = own.first(where: \.hasSound) { return best }
    guard let known = itemModel.knownTrailer, let key = known.tmdbKey else { return nil }
    return await client.heroTrailers(tmdb: key, season: known.season).first(where: \.hasSound)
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
  /// The colours the page opened with, for a poster not here yet.
  var seed: ArtworkColors? = nil
  /// Settings › «Фон детальной страницы» › «Цвета картинки»: the poster's colours as a mesh,
  /// not the poster itself (Sasha, 2026-12-04: «цвета постера а не постер сам»), and no blur
  /// drawn under it, not even until the colours are known (Sasha, 2026-12-30).
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn

  var body: some View {
    if colorBackdrop {
      ArtworkColorBackdrop(urls: [url].compactMap(\.self), seed: seed, onOutcome: onOutcome) { Color.clear }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    } else {
      blurredPoster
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
  /// (`ArtworkColorBackdropPreference`); a calm slate until the colours are known, never the blur.
  @AppStorage(ArtworkColorBackdropPreference.storageKey)
  private var colorBackdrop = ArtworkColorBackdropPreference.isOn

  var body: some View {
    if colorBackdrop {
      ArtworkColorBackdrop(urls: placeholder.map { urls + [$0] } ?? urls, seed: cardColors) {
        ArtworkColorMesh(colors: .unknownPicture)
      }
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
          ArtworkColorMesh(colors: placeholder.flatMap(Artwork.colors(for:)) ?? cardColors ?? .unknownPicture,
                           brightness: ArtworkColorMesh.placeholderBrightness)
          if let placeholder, Artwork.standIn(for: placeholder) == nil,
             let small = Artwork.smallestURL(for: placeholder) {
            FallbackRemoteImage(urls: [small], contentMode: .fill, size: Self.buffer)
          }
          if let placeholder, urls.first != placeholder {
            FallbackRemoteImage(urls: [placeholder], contentMode: .fill, size: Self.buffer,
                                paintsFromMemory: true, paintsAnySize: true, fadesInFetched: true)
          }
          // Over the poster, a fetched picture fades in rather than cutting (the colour
          // jump was visible on the 2026-12-03 recording).
          FallbackRemoteImage(urls: urls, contentMode: .fill, size: Self.buffer,
                              paintsFromMemory: true, fadesInFetched: true)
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
  /// The page drawn from the card, which this one takes the place of (`TitlePageWaiting`).
  @Entry var heldTitlePage: MediaItemModel? = nil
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

/// Hands «…» what it lists. A view of its own, so that a change to the list redraws nothing else.
private struct TitleMenuFeed: View {
  let hold: TitleMenuHold
  let state: () -> TitleMenuState

  var body: some View {
    // Filed here, not in `onChange`: the links come in three portions one after another, and
    // SwiftUI dropped the last («onChange(of: TitleMenuState) action tried to update multiple
    // times per frame»): «…» kept 23 links of 25 (2027-01-01). Nothing observed is written:
    // the hold keeps the newest list and hands it over later.
    let state = state()
    let _ = hold.update(state)
    Color.clear
      .accessibilityHidden(true)
      .onAppear { hold.start(state) }
  }
}

/// A toolbar Menu's label on the title page (both «…»: Кинопаб's and a title it lacks). A
/// Menu's glyph does not follow the glass under it as a plain button's (or a Menu grouped
/// with one) does: «…» stayed black on the dark glass beside the gear's white (Sasha,
/// 2026-12-05). On the label only: on the whole Menu it went faint grey. Reads the phase
/// itself, so the page does not re-run.
struct LoneMenuLabel<Content: View>: View {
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

/// Past the hero the title page's rows end at the toolbar's lower edge, so the toolbar stands on
/// the page's own backdrop, whatever its colours: solid, with no strip of another colour
/// (Sasha, 2026-12-30). Over the hero the picture runs to the window's top. Reads the phase
/// itself, as `MacTitlePageToolbar`.
private struct MacRowsEndAtToolbar: ViewModifier {
  let phase: MediaItemHeroPhase

  func body(content: Content) -> some View {
    content.clipShape(Below(top: phase.isHeroPastToolbar ? phase.topChromeInset : 0))
  }

  private struct Below: Shape {
    let top: CGFloat

    func path(in rect: CGRect) -> Path {
      Path(CGRect(x: rect.minX, y: rect.minY + top, width: rect.width, height: max(rect.height - top, 0)))
    }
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
    // The name for the window's Back / Forward menus. Filed here, not in
    // `onChange`: reopening a title settled the name more than twice in one
    // frame, and SwiftUI dropped that change («onChange(of: String)», Mac,
    // 2027-01-02). `remember` writes a dictionary nothing observes.
    let _ = navigationState.macHistory.remember(title: title, for: itemID)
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
      // No strip here: past the picture the rows end at the toolbar (`MacRowsEndAtToolbar`).
      .macSolidToolbar(isBare: true)
      // Dark glass from the first frame, not only once the rows are under the toolbar
      // (Sasha, 2026-12-26). The window's Back / Forward draw for it by the key; this
      // page's own items read the phase.
      .preference(key: MacToolbarOverDarkPageKey.self, value: isGlassDark)
      .background {
        MacDarkToolbarGlass(isOn: isGlassDark) { phase.toolbarGlassStaysSystem = true }
          .accessibilityHidden(true)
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
      // On leaving for a light page SwiftUI may log «glassEffect() tried to update multiple times
      // per frame»: its own, two plain pages do it too (docs/engineering/troubleshooting.md).
      .tracesGlass(isBarDark ? "bar dark" : "bar light")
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

/// A film's versions are known only from Кинопаб's details, and stand above the videos: the
/// rows already drawn make room for them in one motion instead of jumping down. In an update of
/// its own: the details are laid in with animations off, for the hero's words
/// (`MediaItemModel`), and that held the rows as well.
private struct VersionsArrival<Content: View>: View {
  private let hasVersions: Bool
  private let content: (Bool) -> Content
  @State private var shown: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  init(hasVersions: Bool, @ViewBuilder content: @escaping (_ showsVersions: Bool) -> Content) {
    self.hasVersions = hasVersions
    self.content = content
    _shown = State(initialValue: hasVersions)
  }

  var body: some View {
    content(shown && hasVersions)
      .onChange(of: hasVersions) { _, has in
        var transaction = Transaction(animation: reduceMotion ? nil : .smooth(duration: 0.35))
        transaction.disablesAnimations = false
        withTransaction(transaction) { shown = has }
      }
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
  /// Nothing to download is known yet (a title Кинопаб lacks, before a source answers).
  var isMissing = false
  @ViewBuilder let control: () -> Control

  var body: some ToolbarContent {
#if compiler(>=6.4)
    ToolbarItem(placement: .primaryAction) { control() }
      .hidden(phase.downloadInRow || isMissing)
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

