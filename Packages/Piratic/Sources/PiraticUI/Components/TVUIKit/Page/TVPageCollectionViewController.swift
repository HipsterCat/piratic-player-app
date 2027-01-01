#if os(tvOS)
//
//  TVPageCollectionViewController.swift
//  PiraticUI
//
//  One `UICollectionView` for one page region. Sections are data (`TVPageSection`),
//  the layout is a section provider (`TVPageLayout`), cells are the three system cell
//  families plus a chip, and identity is a diffable data source — so a row that gains
//  a page of items, a card whose progress moved, or a skeleton row that fills in is an
//  `apply(snapshot)`, not a rebuilt view tree.
//
//  Why one collection and not one bridged rail per row (what `MediaRowsView` does on
//  tvOS today): every bridged rail is its own view controller, its own focus owner, its
//  own reload cycle and its own copy of the width → metrics → item-size chain, run
//  once with SwiftUI's default width and again with the measured one. That second run
//  is the "posters grow on first draw" a tab switch shows. Here the width is read from
//  the layout environment at the moment cells are sized, so the first size is final.
//

import SwiftUI
import TVUIKit
import UIKit
import PiraticLogging
import PiraticMetadata

/// TVUIKit gives wide cells a focused frame and poster lockups a focused
/// envelope. Only the title above that horizontal span follows the lift.
@MainActor
enum TVShelfTitle {
  /// Called inside the focus coordinator. Retarget the in-flight spring on a
  /// reversal, and leave it running between cards under the same title.
  static func move(_ view: UIView, to target: CGAffineTransform) {
    guard view.transform != target else { return }
    guard !UIAccessibility.isReduceMotionEnabled else {
      UIView.performWithoutAnimation { view.transform = .identity }
      return
    }
    let rising = target.ty < view.transform.ty
    UIView.animate(springDuration: rising ? 0.145 : 0.535, bounce: rising ? 0.12 : 0.1,
                   options: [.beginFromCurrentState, .allowUserInteraction,
                             .overrideInheritedDuration, .overrideInheritedCurve]) {
      view.transform = target
    }
  }

  static func transform(title: UIView, span: CGRect? = nil, cell: UICollectionViewCell,
                        topInset: CGFloat = 0) -> CGAffineTransform {
    let span = span ?? title.bounds
    guard !span.isEmpty, !UIAccessibility.isReduceMotionEnabled else { return .identity }
    let guide = (cell.contentView as? TVMediaItemContentView)?.focusedFrameGuide.layoutFrame
      ?? (cell.contentView as? TVMonogramContentView)?.focusedFrameGuide.layoutFrame
    let frame: CGRect
    let lift: CGFloat
    if let guide, !guide.isEmpty {
      frame = cell.contentView.convert(guide, to: title)
      lift = max(0, -guide.minY)
    } else {
      frame = cell.convert(cell.bounds, to: title)
      lift = topInset
    }
    guard frame.maxX > span.minX, frame.minX < span.maxX else { return .identity }
    return CGAffineTransform(translationX: 0, y: -lift)
  }
}

/// What the page says about itself while it has nothing (or nothing yet) to show.
public enum TVPageStatus: Equatable {
  case content
  /// Contextual — "Loading Movies", never a bare "Loading".
  case loading(String)
  case failed(message: String, retryTitle: String)
  /// Nothing to show and nothing to retry — "No Results". Focus stays with whatever
  /// sits beside the page (the keyboard, a sidebar).
  case message(String)
  /// `UnavailableView`: symbol, title, one line. Without `actionTitle` there is no
  /// button, so focus stays on the page's own chrome (a header chip, the sidebar); with
  /// one, a capsule under the text that calls `onRetry` — the page's first step («Add
  /// Playlist» on an empty TV page) — and takes focus. `title` is a localization key;
  /// `message` and `actionTitle` are already localized.
  /// With `actionOptions` the button is a pull-down of them; the picked one reaches
  /// `onChipOption` as (`TVPageStatus.actionChipID`, option id).
  case unavailable(title: String, systemImage: String, message: String, actionTitle: String? = nil,
                   actionOptions: [TVPageStatusOption] = [])

  /// The chip id an empty state's pull-down reports its pick under.
  public static let actionChipID = "piratic.status.action"
}

/// One row of an empty state's pull-down button.
public struct TVPageStatusOption: Equatable, Sendable {
  public let id: String
  public let title: String
  public let systemImage: String?

  public init(id: String, title: String, systemImage: String? = nil) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
  }
}

@MainActor
public final class TVPageCollectionViewController: UIViewController {
  public static var onCardFocusSettled: (@MainActor (MediaCard) async -> Void)?
  private var settlingCard: TVPageItemID?
  private var cardDwell: Task<Void, Never>?

  public var onSelect: ((TVPageSection, TVPageItem) -> Void)?
  /// A pull-down chip's option was picked: (chip id, option id).
  public var onChipOption: ((String, String) -> Void)?
  /// A multi-select pull-down closed with a new selection: (chip id, option ids).
  public var onChipSelection: ((String, Set<String>) -> Void)?
  /// A row's title was pressed (`TVPageSection.opensWhole`).
  public var onTitleSelect: ((TVPageSection) -> Void)?
  /// The section's last loaded item came on screen; the owner decides if there is more.
  public var onNearEnd: ((TVPageSection) -> Void)?
  /// One of the last few sections came on screen (`TVPage.onNearBottom`).
  public var onNearBottom: (() -> Void)?
  /// Two rows are on screen, and a held Down passes three a second: the next ones are asked for
  /// well before the remote gets there.
  private static let sectionsNearBottom = 7
  public var contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  /// The hosted rail's card whose menu is open through this page (`hostedMenuConfiguration`).
  private var hostedMenuCard: HostedMenuCard?
  /// The menu of a `.media` still, by its id.
  public var mediaMenuProvider: ((Int) -> [MediaCardContextEntry])?
  /// The menu of a `.tile`, by its id.
  public var tileMenuProvider: ((String) -> [MediaCardContextEntry])?
  /// Worker image route for focused episode stills (same as macOS hover).
  public var titleImageRoute = TitleImageRoute(baseURL: nil)
  /// The hero's Play. Details is `onSelect` with the fronted title as a `.feature`.
  public var onPlay: ((MediaCard) -> Void)?
  /// What the hero's Bookmark button lists for a title — the app's bookmark entries.
  public var heroBookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])?
  public var onRetry: (() -> Void)?
  /// Menu below the top row returns there; at the top it passes through. `nil`: a stack's
  /// root does so (the tab bar is above it), a pushed page goes straight back (Sasha,
  /// 2026-12-26). Set for Search's results and the title page, whose top row is its hero.
  /// See `StagedMenuBack`.
  public var returnsToTopOnMenu: Bool?
  /// While set, Menu below the top row does this instead (`TVPage.onMenu`).
  public var onMenu: (() -> Void)?
  /// Focus landed on the last card it can reach, and the page goes on under it in words
  /// only: the page scrolls to its end. Set on the pages that end in words.
  public var onReachesLastFocusTarget: (() -> Void)?
  /// SwiftUI roots for `.hosted` items, keyed by the item id.
  public var hostedContent: [String: AnyView] = [:]
  /// SwiftUI `.onExitCommand` is attached only while this is true, so at the top
  /// row the modifier is `nil` and the tab bar keeps the system default.
  public var onBelowTopRowChange: ((Bool) -> Void)?
  /// `piratic.page.<name>` — how a UI test tells this page's cells from another tab's.
  public var accessibilityID: String? {
    didSet { if isViewLoaded { collectionView.accessibilityIdentifier = accessibilityID } }
  }

  private(set) var sections: [TVPageSection] = []
  /// Per section, the length it had when it last asked for more.
  private var nearEndReported: [String: Int] = [:]
  private var sectionsByID: [String: TVPageSection] = [:]
  private var itemsByID: [TVPageItemID: TVPageItem] = [:]
  private var status: TVPageStatus = .content
  private let sideInset: CGFloat
  /// DEBUG `-PIRATICFocusFirstPoster`: land on the first poster of the first poster
  /// section instead of wherever the engine would go.
  private let prefersFirstPosterFocus: Bool

  private var dataSource: UICollectionViewDiffableDataSource<String, TVPageItemID>!
  /// One registration per hosted item, made before the snapshot that brings the item in.
  /// A hosted cell holds live SwiftUI state (the hero's trailer and entry claim, the season
  /// rail's place), so it is never handed to another section: one shared pool rebuilt the
  /// hero in the episodes' old cell while focus stood below it (Sasha, 2026-12-25).
  private var hostedRegistrations: [String: UICollectionView.CellRegistration<TVPageHostedCell, TVPageItemID>] = [:]
  /// What each hosted cell last measured. The layout starts from it: every invalidation
  /// forgets measured sizes, and going back to the 240 pt estimate threw the page 211 pt
  /// up and down under the focused card each time data arrived (Sasha, 2026-12-25).
  private var hostedHeights: [String: CGFloat] = [:]

  /// `TVPage.pageScheme`. On the collection, not on the controller: SwiftUI writes the
  /// environment's scheme over a represented controller's own override.
  var pageStyle: UIUserInterfaceStyle = .unspecified {
    didSet {
      guard isViewLoaded, pageStyle != oldValue else { return }
      pageStyleChange?.cancel()
      pageStyleChange = nil
      guard collectionView.window != nil else {
        collectionView.overrideUserInterfaceStyle = pageStyle
        return
      }
      // Partway through the background's own fade: at once, a picture that came in while the
      // viewer was down in the rows turned the text black on a page still dark. At the top
      // too: focus may leave the hero, whose words then take this style, before the fade ends.
      pageStyleChange = Task { [weak self] in
        // In steps: the rows' data often lands with the picture and holds the main thread, and
        // the fade starts on screen only after that. A stall costs one step, not the delay.
        for _ in 0..<10 {
          try? await Task.sleep(for: PageBackdropHost.styleSwitchDelay / 10)
          guard !Task.isCancelled else { return }
        }
        guard let self else { return }
        collectionView.overrideUserInterfaceStyle = pageStyle
      }
    }
  }
  private var pageStyleChange: Task<Void, Never>?

  private lazy var collectionView: UICollectionView = {
    let layout = TVPageLayout.makeLayout(
      sideInset: { [weak self] in self?.sectionSideInset() ?? TVHIGGrid.sideInset },
      trailingBleed: { [weak self] in self?.trailingBleed ?? 0 },
      stripScrolled: { [weak self] section, shifts in self?.stripTitlesMoved(section: section, shifts: shifts) },
      heroHeight: { [weak self] in self?.heroHeight ?? 0 },
      hostedHeight: { [weak self] in self?.hostedHeights[$0] },
      screenContentWidth: { [weak self] in self?.spanningContentWidth() },
      sections: { [weak self] in self?.sections ?? [] }
    )
    let view = TVPageCollectionView(frame: .zero, collectionViewLayout: layout)
    // Search, the one page that spans the screen: set before its view loads.
    view.staysAtTopUnderGrowingChrome = spansScreenWidth
    view.keepsPlace = { [weak self] in self.map { $0.isBesideGridKeyboard && !$0.ownsFocus } ?? false }
    view.onContentLaidOut = { [weak self] in self?.holdFocusedCard(offsetBefore: $0) }
    view.onLayout = { [weak self] in
      // A sort or a filter picked from a pill swaps the cards under it.
      guard let self, self.focusedPillSection != nil else { return }
      self.updateHeaderFocusGuides()
    }
    // The collection gets its safe area after `viewSafeAreaInsetsDidChange`. Until then
    // `applyContentInsets` adds the overscan itself; left in place, that 60 pt stood on top
    // of the tab bar's region until the first real data came, and then the hero's words
    // jumped up and slid back down (2026-12-25). A layout pass drops it before the first frame.
    view.onSafeAreaChange = { [weak self] in self?.view.setNeedsLayout() }
    view.backgroundColor = .clear
    view.clipsToBounds = false
    view.showsVerticalScrollIndicator = false
    view.remembersLastFocusedIndexPath = true  // see `remembersFocus`
    // The safe area (the tab bar's region on top) is applied by the system: the tab bar
    // controller hides and reveals the bar from the *adjusted* insets of the scroll view
    // it observes, and opting out of the adjustment left the bar pinned. Horizontal
    // safe area is zero on a tab page but 80 inside the search container; the layout
    // subtracts it (`adjustedLeading`), so the side inset is 80 from the edge either way.
    view.contentInsetAdjustmentBehavior = .automatic
    view.delegate = self
    view.prefetchDataSource = self
    return view
  }()

  private let statusView = TVPageStatusView()
  /// Adjusted so empty/error status sits *below* masthead + filter chips, not over them.
  private var statusCenterY: NSLayoutConstraint!
  /// The hero's state and its picture, which live behind the collection — see `TVPageHero`.
  private let heroCarousel = TVPageHeroCarousel()
  private let heroBackdrop = TVPageHeroBackdropView()
  /// The hero's trailer (`HeroVideoSource`), from the page's environment; nil = pictures only.
  public var heroVideo: (any HeroVideoSource)? {
    get { heroCarousel.video }
    set { if newValue !== heroCarousel.video { heroCarousel.video = newValue } }
  }

  /// Plays the focused tile's trailer over its still (`MediaCard.trailer`); nil = stills only.
  public var railVideo: (any HeroVideoSource)? {
    didSet {
      guard railVideo !== oldValue else { return }
      oldValue?.want(nil)
      railWantedID = nil
      railWantedItem = nil
      updateRailVideo()
    }
  }
  /// The pictures a poster opens out to after a rest under focus, the best first
  /// (`TVPage.posterOpening`); nil: posters stay posters and play nothing.
  public var posterOpening: ((MediaCard) -> [URL])? {
    didSet { if (posterOpening == nil) != (oldValue == nil) { updateRailVideo() } }
  }
  /// The tile that plays or is about to: a title can stand in two rows.
  private var railWantedItem: TVPageItemID?
  private var railWantedID: Int?
  private var railSettle: Task<Void, Never>?
  private weak var railVideoCell: UICollectionViewCell?
  /// The poster standing open, and its row.
  private weak var openedPoster: TVPageLockupPosterCell?

  /// Focus moved, or the page came or went: the tile left behind stops at once, the new one
  /// starts after `RailTrailers.settle`.
  private func updateRailVideo() {
    guard railVideo != nil || posterOpening != nil || openedPoster != nil, dataSource != nil else { return }
    var wanted: (item: TVPageItemID, card: MediaCard, opens: Bool)?
    if heroCarousel.isPageVisible, let focusedPath, let id = dataSource.itemIdentifier(for: focusedPath),
       case .card(let card)? = itemsByID[id] {
      let opens = posterOpening != nil && sectionsByID[id.section].map { $0.kind == .poster && $0.flow == .rail } == true
        && !card.opensCollection
      if opens || (railVideo != nil && card.trailer != nil) { wanted = (id, card, opens) }
    }
    guard wanted?.item != railWantedItem else { return }
    railWantedItem = wanted?.item
    railWantedID = wanted?.card.id
    railSettle?.cancel()
    showTrailer(nil, in: railVideoCell)
    railVideoCell = nil
    closePoster()
    railVideo?.want(nil)
    guard let wanted else { return }
    railSettle = Task { [weak self] in
      try? await Task.sleep(for: RailTrailers.settle)
      guard !Task.isCancelled, let self, self.railWantedItem == wanted.item else { return }
      if !wanted.opens || UIAccessibility.isVideoAutoplayEnabled {
        self.railVideo?.want(wanted.card.id)
      }
      if wanted.opens {
        await self.openPoster(wanted.card, item: wanted.item)
        guard !Task.isCancelled, self.railWantedItem == wanted.item else { return }
      }
      self.showRailVideo()
    }
  }

  /// The source's `playing` moved while a tile waits for it.
  private func showRailVideo() {
    guard let railVideo, let wanted = railWantedID else { return }
    let playing = withObservationTracking {
      railVideo.playing
    } onChange: { [weak self] in
      Task { @MainActor in self?.showRailVideo() }
    }
    guard let playing, playing.cardID == wanted, let focusedPath,
          let cell = collectionView.cellForItem(at: focusedPath), cell is TVUIKitMediaItemCell || cell === openedPoster else {
      showTrailer(nil, in: railVideoCell)
      railVideoCell = nil
      return
    }
    if railVideoCell !== cell { showTrailer(nil, in: railVideoCell) }
    railVideoCell = cell
    showTrailer(playing, in: cell)
  }

  private func showTrailer(_ playback: HeroVideoPlayback?, in cell: UICollectionViewCell?) {
    (cell as? TVUIKitMediaItemCell)?.showTrailer(playback)
    (cell as? TVPageLockupPosterCell)?.showTrailer(playback)
  }

  // MARK: Opened poster

  /// The focused poster opens out to 16:9 and its row makes room. Only what is drawn moves: the
  /// layout is not asked again, so focus, the row's scroll and the page stay where they are.
  private func openPoster(_ card: MediaCard, item: TVPageItemID) async {
    guard let path = dataSource.indexPath(for: item),
          let resting = (collectionView.cellForItem(at: path) as? TVPageLockupPosterCell)?.openingArt else { return }
    let recipe = TVPageCellMetrics.openedCover(height: resting.height)
    var wide: UIImage?
    for url in posterOpening?(card) ?? [] {
      wide = await TVUIKitRemoteImage.load(url: url, size: recipe.posterContentSize, mode: .fill)
      guard !Task.isCancelled else { return }
      if wide != nil { break }
    }
    // The row may have changed while the picture was on its way.
    guard let wide, railWantedItem == item, let path = dataSource.indexPath(for: item), path == focusedPath,
          let cell = collectionView.cellForItem(at: path) as? TVPageLockupPosterCell, cell.isFocused,
          let art = cell.openingArt else { return }
    let grows = recipe.artSize.width - art.width
    let leading = cell.convert(art.origin, to: collectionView).x - collectionView.contentOffset.x
    let edge = collectionView.bounds.width - sectionSideInset()
    // Out to the right, where the row goes on; near the edge of the screen to the left as well.
    let leftward = min(max(leading + recipe.artSize.width - edge, 0), grows)
    openedPoster = cell
    cell.open(wide, recipe: recipe, leftward: leftward)
    for neighbour in collectionView.indexPathsForVisibleItems where neighbour.section == path.section && neighbour != path {
      (collectionView.cellForItem(at: neighbour) as? TVPageLockupPosterCell)?
        .shiftInRow(by: neighbour.item < path.item ? -leftward : grows - leftward, animated: true)
    }
  }

  private func closePoster() {
    guard let openedPoster else { return }
    self.openedPoster = nil
    let animated = heroCarousel.isPageVisible
    openedPoster.close(animated: animated)
    for case let cell as TVPageLockupPosterCell in collectionView.visibleCells {
      cell.shiftInRow(by: 0, animated: animated)
    }
  }

  public init(sideInset: CGFloat = TVHIGGrid.sideInset, prefersFirstPosterFocus: Bool = false) {
    self.sideInset = sideInset
    self.prefersFirstPosterFocus = prefersFirstPosterFocus
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  public override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    view.clipsToBounds = false

    // Sections can arrive before the view loads (`updateHero` skips then): the hero's
    // picture follows them here, or a page that never changes again kept it hidden.
    heroBackdrop.isHidden = !(sections.first?.kind == .hero)
    heroBackdrop.pageIsDark = traitCollection.userInterfaceStyle != .light
    heroCarousel.backdrop = heroBackdrop
    heroCarousel.onRecede = { [weak self] in self?.updateHeadersOverPicture() }
    heroBackdrop.onPictureChange = { [weak self] in
      self?.updateHeadersOverPicture()
      self?.heroCarousel.updateInk(animated: true)
    }
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.accessibilityIdentifier = accessibilityID
    collectionView.overrideUserInterfaceStyle = pageStyle
    view.addSubview(collectionView)
    statusView.translatesAutoresizingMaskIntoConstraints = false
    statusView.onRetry = { [weak self] in self?.onRetry?() }
    statusView.onOption = { [weak self] id in self?.onChipOption?(TVPageStatus.actionChipID, id) }
    statusView.hostParent = self
    view.addSubview(statusView)
    let edges = [
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      view.trailingAnchor.constraint(equalTo: collectionView.trailingAnchor),
      view.bottomAnchor.constraint(equalTo: collectionView.bottomAnchor)
    ]
    windowExtension = edges
    statusCenterY = statusView.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor)
    NSLayoutConstraint.activate(edges + [
      statusView.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
      statusCenterY
    ])

    if DebugLaunch.layoutDebug {
      // The page's own view red, the collection's frame blue; sections paint themselves
      // (`TVPageDebugSectionBackground`), cells and headers yellow / green.
      view.backgroundColor = UIColor.systemRed.withAlphaComponent(0.15)
      collectionView.backgroundColor = UIColor.systemBlue.withAlphaComponent(0.12)
      collectionView.layer.borderColor = UIColor.systemBlue.cgColor
      collectionView.layer.borderWidth = 3
    }

    if prefersFirstPosterFocus {
      view.addLayoutGuide(gridEntry)
      NSLayoutConstraint.activate([
        gridEntry.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        gridEntry.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        gridEntry.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        gridEntry.heightAnchor.constraint(equalToConstant: 12)
      ])
    }
    // A catalog that wants its first stop on a poster must not remember the sort
    // chip the engine touches while the grid is still a skeleton.
    collectionView.remembersLastFocusedIndexPath = remembersFocusNow && !prefersFirstPosterFocus
    // Dynamic Type: captions and card text change height, so every recipe is re-measured.
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: Self, _) in
      self.scheduleLayoutWork { [weak self] in
        self?.collectionView.collectionViewLayout.invalidateLayout()
      }
    }
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
      self.heroBackdrop.pageIsDark = self.traitCollection.userInterfaceStyle != .light
      self.updateHeadersOverPicture()
      self.heroCarousel.updateInk(animated: true)
    }
    // A poster width asked for during a keyboard slide is estimated first. When the
    // width settles, the real envelope replaces it and the grid needs a new pass.
    metricsMeasuredObserver = NotificationCenter.default.addObserver(
      forName: TVPageCellMetrics.didMeasureNotification, object: nil, queue: .main
    ) { [weak self] _ in
      // `queue: .main` runs the block on the main thread, but the block itself is
      // `@Sendable` and nonisolated: say so instead of hopping through a Task.
      MainActor.assumeIsolated {
        self?.scheduleLayoutWork {
          guard let self else { return }
          self.collectionView.collectionViewLayout.invalidateLayout()
          for cell in self.collectionView.visibleCells {
            (cell as? TVPageLockupPosterCell)?.refreshRecipe()
          }
        }
      }
    }
    coverObserver = NotificationCenter.default.addObserver(
      forName: CoverArtworkPreferences.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reloadVisibleCovers() }
    }
    posterLookObserver = NotificationCenter.default.addObserver(
      forName: TVPosterLook.didChange, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.reconfigurePosters() }
    }
    titleArtworkObserver = NotificationCenter.default.addObserver(
      forName: CoverArtwork.didRefreshTitle, object: nil, queue: .main
    ) { [weak self] notice in
      // The id leaves the non-Sendable `Notification` before the hop.
      guard let id = notice.object as? Int else { return }
      MainActor.assumeIsolated { self?.reloadVisibleCovers(titleID: id) }
    }
    pictureObserver = NotificationCenter.default.addObserver(
      forName: Artwork.pictureDidChange, object: nil, queue: .main
    ) { [weak self] notice in
      guard let id = notice.userInfo?["titleID"] as? Int else { return }
      MainActor.assumeIsolated { self?.reloadVisibleCovers(titleID: id) }
    }

    configureDataSource()
    applySnapshot(animated: false)
    applyStatus()
    updateContentInsets()
    // Report the scroll view from the start. A controller *presented* by a search
    // controller need not get `viewDidAppear`, and the search screen uses this scroll
    // view to collapse its keyboard over the results and bring it back at the top.
    setContentScrollView(collectionView, for: .top)
  }

  public override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    updateContentInsets()
    let insets = collectionView.safeAreaInsets
    let moved = abs(insets.left - lastSafeArea.left) > 0.5
      || abs(insets.right - lastSafeArea.right) > 0.5
      || abs(insets.top - lastSafeArea.top) > 0.5
      || abs(insets.bottom - lastSafeArea.bottom) > 0.5
    lastSafeArea = insets
    guard moved else { return }
    // Not from inside this callback: a search keyboard hide changes the results'
    // safe area and width together, and a synchronous invalidateLayout here
    // rebuilt the grid until the main thread hung. A screen-spanning page's column
    // width does not follow that safe area — invalidating here faded the column
    // the keyboard was sliding past.
    guard !spansScreenWidth else { return }
    scheduleLayoutWork { [weak self] in
      self?.collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    nestedLayoutCount += 1
    defer { nestedLayoutCount -= 1 }
    // Constraint updates in `extendToWindow` can re-enter. Stop before a loop.
    if nestedLayoutCount > 4 { return }
    extendToWindow()
    // Drops the stand-in top inset once the collection has its own safe area.
    updateContentInsets()
    let bounds = collectionView.bounds
    let boundsChanged = lastCollectionBounds.isNull
      || abs(lastCollectionBounds.width - bounds.width) > 0.5
      || abs(lastCollectionBounds.height - bounds.height) > 0.5
    lastCollectionBounds = bounds
    // The section provider reads `currentLeading()` live. Invalidate only when the
    // side inset that leading produces actually changes. The keyboard slide moves
    // the leading every frame; invalidating for that faded the column past the edge.
    updateAdjustedLeading(invalidate: true)
    if boundsChanged {
      scheduleLayoutWork { [weak self] in self?.refreshLoadingTails() }
    }
    publishHeroBackdropGeometry()
    if !statusView.isHidden {
      updateStatusPlacementBelowChrome()
    }
    if DebugLaunch.layoutDebug {
      NSLog("PAGEPROBE %@ view=%@ collection=%@ adjusted=%@ safe=%@", accessibilityID ?? "-",
            NSCoder.string(for: view.convert(view.bounds, to: nil)),
            NSCoder.string(for: collectionView.convert(collectionView.bounds, to: nil)),
            NSCoder.string(for: collectionView.adjustedContentInset),
            NSCoder.string(for: collectionView.safeAreaInsets))
    }
  }

  /// Nested `viewDidLayoutSubviews` from our own constraint / inset changes.
  private var nestedLayoutCount = 0
  private var metricsMeasuredObserver: NSObjectProtocol?
  private var coverObserver: NSObjectProtocol?
  private var posterLookObserver: NSObjectProtocol?
  private var titleArtworkObserver: NSObjectProtocol?
  /// A title picture on disk gave way to a newer one (`ArtworkKeptCopy`).
  private var pictureObserver: NSObjectProtocol?

  deinit {
    // A view controller is destroyed on the main thread. `deinit` itself is
    // nonisolated, and the observer tokens are not `Sendable`.
    MainActor.assumeIsolated {
      if let metricsMeasuredObserver {
        NotificationCenter.default.removeObserver(metricsMeasuredObserver)
      }
      if let posterLookObserver {
        NotificationCenter.default.removeObserver(posterLookObserver)
      }
      if let coverObserver {
        NotificationCenter.default.removeObserver(coverObserver)
      }
      if let titleArtworkObserver {
        NotificationCenter.default.removeObserver(titleArtworkObserver)
      }
      if let pictureObserver {
        NotificationCenter.default.removeObserver(pictureObserver)
      }
    }
  }
  private var lastCollectionBounds: CGRect = .null
  private var lastSafeArea: UIEdgeInsets = .zero
  private var layoutWorkQueued = false
  private var pendingLayoutWork: [() -> Void] = []

  /// Coalesce work that would invalidate or rebuild the grid so it cannot run
  /// re-entrantly from `viewDidLayoutSubviews`.
  private func scheduleLayoutWork(_ work: @escaping () -> Void) {
    pendingLayoutWork.append(work)
    guard !layoutWorkQueued else { return }
    layoutWorkQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.layoutWorkQueued = false
      let jobs = self.pendingLayoutWork
      self.pendingLayoutWork = []
      jobs.forEach { $0() }
    }
  }

  /// top, leading, trailing, bottom — the collection's edges against the page's view.
  private var windowExtension: [NSLayoutConstraint] = []
  /// Search: the collection's width, the full row, while the grid keyboard has narrowed
  /// the host below that. Inactive when the host already fits the row — the trailing
  /// edge stays on the host, and the screen clips whatever paints past it.
  private var spanningWidthConstraint: NSLayoutConstraint?

  /// The page is laid out inside a narrower box (the search container's safe area):
  /// `currentLeading()` counts the HIG side inset from the screen edge, not from the
  /// box. While the grid keyboard narrows the host below a full row, the collection
  /// stays that wide so the last column is still a cell (`pinSpanningWidth`); the
  /// screen clips it. A mask on the host clipped every rail there too, short of the
  /// screen, so the next card's peek — and the one-column focus shift — disappeared.
  /// Off for a page that shares the width with something beside it — the Library's
  /// section list, which still reflows. Do not pin the collection to the window: that
  /// hung the main thread when the grid keyboard hid (2026-10-20).
  public var spansScreenWidth = false {
    didSet { if isViewLoaded { view.setNeedsLayout() } }
  }

  /// Search whose grid keyboard stays on screen (`TVSearchChrome.keepsGridKeyboardVisible`).
  /// While the keyboard narrows the host, the page is laid out in the pane beside it: whole
  /// columns only (four posters), so nothing scrolls sideways under the keys and Left from
  /// the first column always reaches them (Sasha, 2026-12-26). The search container keeps the
  /// tab bar, the field and the suggestion row where they are, so what scrolls — the page up,
  /// a rail to either side — fades out at the pane's edges (`updateEdgeFade`).
  public var staysBesideGridKeyboard = false {
    didSet { if isViewLoaded { view.setNeedsLayout() } }
  }
  /// `isBesideGridKeyboard` changed: the keyboard's style is known only once it is laid out.
  var onGridKeyboardPaneChange: (() -> Void)?
  private var wasBesideGridKeyboard = false
  var isBesideGridKeyboard: Bool {
    guard staysBesideGridKeyboard, spansScreenWidth, let window = viewIfLoaded?.window else { return false }
    return view.bounds.width > 1
      && view.bounds.width + 1 < TVHIGGrid.spanningContentWidth(screenWidth: window.bounds.width)
  }
  /// From the pane's edge to the first card: room for its lift beside the keys.
  private static let paneInset: CGFloat = 20
  /// The pane ends at the page's side inset. The search container gives its results the
  /// overscan too when SwiftUI ignores the side safe area (590…1920 in the app, 590…1840
  /// without), so the end is counted from the screen, not from the host.
  private var paneWidth: CGFloat {
    guard let window = viewIfLoaded?.window else { return 0 }
    return window.bounds.maxX - TVHIGGrid.sideInset - view.convert(view.bounds, to: window).minX
  }
  /// How far the collection runs past the pane, to the screen's edge, so a rail's next card
  /// is there to fade out.
  private var trailingBleed: CGFloat { isBesideGridKeyboard ? TVHIGGrid.sideInset : 0 }
  private var edgeFade: CALayer?

  /// The collection covers the whole window even when its controller does not. A
  /// collection view keeps a cell only while it is inside its *bounds*; the search
  /// container lays its results out from y = 157 (under the field), so a card scrolling
  /// up was dropped there — still in plain sight, since nothing clips — and the band
  /// above went blank (2026-09-26). Out to the window edges, cells live exactly as long
  /// as they are on screen. The same amount goes back in as content inset (the automatic
  /// one did not grow — measured: the filter row landed on the suggestion row), so the
  /// content stays where it was.
  private func extendToWindow() {
    guard let window = view.window, windowExtension.count == 4 else { return }
    let frame = view.convert(view.bounds, to: window)
    // How far each edge sits inside the window. Every constraint takes the negative:
    // top / leading are collection→view, trailing / bottom view→collection, so a
    // negative constant moves each edge outward.
    // Vertical only. Pinning the horizontal edges to the window while the grid
    // keyboard hid fought the search container and hung (`testGridKeyboardHidesWhileResultsHaveFocus`).
    // A narrowed host keeps the collection a full row wide; the screen clips the rest.
    let pinned = pinSpanningWidth()
    let trailing = pinned ? windowExtension[2].constant
      : isBesideGridKeyboard ? -max(window.bounds.maxX - frame.maxX, 0) : 0
    // Under a hosted hero, a screen tall, the next section starts below the screen: without
    // a cell there is no rail for the first Down, or for «+ ещё N», to land on.
    let below = startsWithScreenTallHero ? (window.bounds.height / 2).rounded() : 0
    let wanted = [-max(frame.minY, 0), CGFloat(0), trailing,
                  -max(window.bounds.maxY - frame.maxY, 0) - below]
    var changed = false
    for (constraint, constant) in zip(windowExtension, wanted) where abs(constraint.constant - constant) > 0.5 {
      constraint.constant = constant
      changed = true
    }
    if changed { updateContentInsets() }
    updateEdgeFade()
    if isBesideGridKeyboard != wasBesideGridKeyboard {
      wasBesideGridKeyboard = isBesideGridKeyboard
      // Not from inside a layout pass: the owner applies other sections.
      scheduleLayoutWork { [weak self] in self?.onGridKeyboardPaneChange?() }
    }
  }

  /// `staysBesideGridKeyboard`: a mask on the page's own view (it does not scroll). The left
  /// edge fades in the gap before the keys, the right one at the screen's edge, both clear of
  /// the grid. The top edge fades above the line where the content starts at rest, right under
  /// the suggestion row, so it touches neither a page at its top nor the focused card, which
  /// stops at that line (`clearOfTopFade`).
  private func updateEdgeFade() {
    guard isBesideGridKeyboard else {
      if edgeFade != nil {
        view.layer.mask = nil
        edgeFade = nil
      }
      return
    }
    let fade = edgeFade ?? PaneEdgeFade.makeLayer()
    if edgeFade == nil {
      edgeFade = fade
      view.layer.mask = fade
    }
    let inset = collectionView.adjustedContentInset.top
    // The constraint, not the collection's frame: this runs before the layout pass that moves the
    // collection up, and that pass need not come back here (Search opened again from another tab,
    // measured on 26.5 and 27.3). The line then stayed 398 pt too low, over the first posters.
    let top = (windowExtension.first?.constant ?? 0) + inset - PaneEdgeFade.top
    let leading = -PaneEdgeFade.leadingReach
    let frame = CGRect(x: leading, y: top, width: paneWidth + trailingBleed - leading,
                       height: max(view.bounds.height - top, 0) + 200)
    guard fade.frame != frame else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fade.frame = frame
    CATransaction.commit()
  }

  /// Where a focus scroll to `target` ends beside the grid keyboard. The engine puts a poster
  /// 28 pt above the line where the content starts, into the fade (measured, 27.3): the scroll
  /// ends with the focused card, and the title of its row, at that line instead.
  private func clearOfTopFade(_ target: CGFloat) -> CGFloat {
    guard isBesideGridKeyboard, let path = focusedPath,
          let card = collectionView.layoutAttributesForItem(at: path)?.frame else { return target }
    var top = card.minY
    if let first = collectionView.layoutAttributesForItem(at: IndexPath(item: 0, section: path.section)),
       first.frame.minY == top, sections.indices.contains(path.section), sections[path.section].title != nil,
       let header = collectionView.layoutAttributesForSupplementaryElement(
         ofKind: TVPageLayout.headerKind, at: IndexPath(item: 0, section: path.section)) {
      // Include the lift only for a card under the title.
      top = min(top, header.frame.minY + headerDodge(for: path).ty)
    }
    let inset = collectionView.adjustedContentInset.top
    return max(min(target, top - inset), -inset)
  }

  /// Keeps the collection as wide as the full row while the host is narrower than
  /// that — the grid keyboard. Returns whether the trailing pin to the host is off.
  /// A host that already fits the row is not widened and not masked: a rail's next
  /// card paints past the collection (`clipsToBounds` is off) and the screen clips
  /// it, and focus shifts one column, the same as Home.
  private func pinSpanningWidth() -> Bool {
    guard !isBesideGridKeyboard, let width = spanningContentWidth(), windowExtension.count == 4,
          view.bounds.width + 1 < width else {
      spanningWidthConstraint?.isActive = false
      if windowExtension.count == 4 { windowExtension[2].isActive = true }
      return false
    }
    let constraint = spanningWidthConstraint
      ?? collectionView.widthAnchor.constraint(equalToConstant: width)
    if spanningWidthConstraint == nil { spanningWidthConstraint = constraint }
    if abs(constraint.constant - width) > 0.5 { constraint.constant = width }
    if !constraint.isActive {
      windowExtension[2].isActive = false
      constraint.isActive = true
    }
    return true
  }

  /// How far the collection's content already starts from the screen's leading edge:
  /// its own frame in the window (the search container lays its results controller out
  /// inside the overscan safe area — measured x = 80, width 1760 on a 1920 display)
  /// plus the scroll view's adjusted inset. A tab page is full screen with neither.
  private func updateAdjustedLeading(invalidate: Bool) {
    guard view.window != nil else { return }
    let leading = currentLeading()
    let inset = sectionSideInset()
    let leadingMoved = abs(leading - adjustedLeading) > 0.5
    let insetMoved = abs(inset - appliedSectionInset) > 0.5
    guard leadingMoved || insetMoved else { return }
    adjustedLeading = leading
    appliedSectionInset = inset
    guard invalidate, insetMoved else { return }
    scheduleLayoutWork { [weak self] in
      self?.collectionView.collectionViewLayout.invalidateLayout()
    }
  }

  /// The last leading `updateAdjustedLeading` saw — only to tell when it moved.
  private var adjustedLeading: CGFloat = 0
  /// The side inset that leading produced. The keyboard moves the leading without
  /// changing this, and that move must not invalidate the grid.
  private var appliedSectionInset: CGFloat = -1

  /// What a section adds before its first card. The live safe area of a row that sticks out
  /// past the screen grows with the overflow, so Search counts the HIG 80 instead, less what
  /// `currentLeading()` already gives.
  private func sectionSideInset() -> CGFloat {
    if isBesideGridKeyboard { return Self.paneInset }
    return max((spansScreenWidth ? TVHIGGrid.sideInset : resolvedSideInset) - currentLeading(), 0)
  }

  /// The leading edge as the collection sits *now*. The layout reads this for the side
  /// inset, never the value cached in `viewDidLayoutSubviews`: the search container
  /// re-lays its results out while the keyboard collapses. A screen-spanning page's
  /// column count does not follow that width — it is `spanningContentWidth()`.
  private func currentLeading() -> CGFloat {
    // Beside a sidebar the inset counts from the page's own edge.
    guard spansScreenWidth else { return 0 }
    guard collectionView.window != nil else { return adjustedLeading }
    return collectionView.convert(collectionView.bounds.origin, to: nil).x - collectionView.contentOffset.x
      + collectionView.adjustedContentInset.left
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    observeTabBar()
    resetStrandedFocusAppearance()
    heroCarousel.isPageVisible = true
    updateRailVideo()
  }

  public override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    settleCardFocus(nil)
    heroCarousel.isPageVisible = false
    updateRailVideo()
    resetStrandedFocusAppearance()
  }

  /// Observe where UIKit put focus. Each uninterrupted stay on a card can warm it once.
  private func settleCardFocus(_ id: TVPageItemID?) {
    guard id != settlingCard else { return }
    settlingCard = id
    cardDwell?.cancel()
    cardDwell = nil
    guard let id, let warm = Self.onCardFocusSettled, let card = itemsByID[id]?.card,
          ShownCards.names(card), card.playGroup == nil else { return }
    cardDwell = Task(priority: .utility) { [weak self] in
      do { try await Task.sleep(for: .seconds(5)) } catch { return }
      guard let self, self.settlingCard == id,
            let path = self.dataSource.indexPath(for: id),
            let cell = self.collectionView.cellForItem(at: path),
            let leaf = UIFocusSystem.focusSystem(for: cell)?.focusedItem as? UIView,
            leaf === cell || leaf.isDescendant(of: cell),
            let current = self.itemsByID[id]?.card else { return }
      await warm(current)
    }
  }

  /// A tab switched away mid focus animation can leave a whole row's lockups lifted and
  /// captioned (the system's unfocus animation never ran). Undo it whenever the page
  /// comes or goes, and after every focus move — see `TVPageLockupPosterCell`.
  private func resetStrandedFocusAppearance() {
    for cell in collectionView.visibleCells where !cell.isFocused {
      (cell as? TVPageLockupPosterCell)?.resetStaleFocusAppearance()
      (cell as? TVUIKitMediaItemCell)?.resetStaleFocusAppearance()
    }
  }

  // MARK: - Row title dodge

  /// Section holding focus while the first real posters arrive.
  private var focusedSectionIndex: Int?

  /// Live overscan inset. Hosts that already sit inside the safe area report 0 here
  /// and `adjustedLeading` removes the remaining gap, so Search is not cut twice.
  /// Full-bleed catalog pages (collection / person) read the real overscan instead of
  /// a hardcoded 80 pt / 1920 canvas.
  private var resolvedSideInset: CGFloat {
    guard isViewLoaded else { return sideInset }
    let local = max(collectionView.safeAreaInsets.left, collectionView.safeAreaInsets.right)
    if local > 1 { return local }
    // Host `ignoresSafeArea` can zero the collection's insets while the window
    // still reports the sidebar / overscan. Count only the part this view covers.
    let covered = windowCoveredSafeArea
    let side = max(covered.left, covered.right)
    return side > 1 ? max(side, sideInset) : sideInset
  }

  /// Window safe area this view still draws under (0 once the host already inset it).
  private var windowCoveredSafeArea: UIEdgeInsets {
    guard let window = view.window else { return view.safeAreaInsets }
    let frame = view.convert(view.bounds, to: window)
    let safe = window.safeAreaInsets
    return UIEdgeInsets(
      top: max(0, safe.top - frame.minY),
      left: max(0, safe.left - frame.minX),
      bottom: max(0, safe.bottom - (window.bounds.maxY - frame.maxY)),
      right: max(0, safe.right - (window.bounds.maxX - frame.maxX))
    )
  }

  private func header(at section: Int) -> UICollectionReusableView? {
    collectionView.supplementaryView(forElementKind: TVPageLayout.headerKind,
                                     at: IndexPath(item: 0, section: section))
  }

  /// Compare in the title's coordinates: orthogonal scrolling changes which card
  /// sits under the text. The trailing controls stay in their original focus frames.
  private func headerDodge(for path: IndexPath) -> CGAffineTransform {
    guard sections.indices.contains(path.section),
          let header = header(at: path.section) as? TVPageHeaderView,
          let cell = collectionView.cellForItem(at: path) else { return .identity }
    let target = sections[path.section]
    guard target.flow == .rail, path.item % max(target.rows, 1) == 0 else { return .identity }
    switch target.kind {
    case .poster, .square, .still, .person, .card: break
    // Cards straight under the row's title. Groups with titles of their own lift those
    // (`stripTitleDodge`).
    case .strip where target.groups.allSatisfy { $0.title == nil && !$0.stacked }: break
    default: return .identity
    }
    let inset: CGFloat
    if let poster = cell as? TVPageLockupPosterCell {
      inset = poster.focusLift
    } else if cell is TVPageCompanyCell {
      inset = TVPageCompanyCell.insets().top
    } else if cell is TVPageScoreSummaryCell {
      inset = 0 // It does not grow.
    } else {
      inset = target.kind == .card || target.kind == .strip
        ? TVPageCellMetrics.cardRecipe(itemSize: cell.bounds.size).artInsets.top : 0
    }
    return TVShelfTitle.transform(title: header.titles, span: header.titleSpan, cell: cell, topInset: inset)
  }

  /// Where each strip's group titles stand, by section index and item: a row that has
  /// scrolled keeps the title of the group still on screen at the page's side inset
  /// (`TVPageStripPlan.stickyShifts`). Kept so a title cell dequeued mid-scroll starts
  /// where it belongs.
  private var stickyShifts: [Int: [Int: CGFloat]] = [:]

  /// A strip scrolled: put its titles where they stand now.
  private func stripTitlesMoved(section: Int, shifts: [Int: CGFloat]) {
    guard stickyShifts[section] != shifts else { return }
    stickyShifts[section] = shifts
    for (item, shift) in shifts {
      let cell = collectionView.cellForItem(at: IndexPath(item: item, section: section))
      (cell as? TVPageGroupTitleCell)?.setStickyShift(shift)
    }
  }

  /// Every title cell of the strip `path` is in — all of them, not only the focused card's
  /// own: the titles of one row share a baseline, and one lifting alone reads as misplaced.
  private func stripTitleCells(over path: IndexPath) -> [UICollectionViewCell] {
    guard sections.indices.contains(path.section), sections[path.section].kind == .strip else { return [] }
    let section = sections[path.section]
    return section.items.indices.compactMap { index in
      guard case .groupTitle = section.items[index] else { return nil }
      return collectionView.cellForItem(at: IndexPath(item: index, section: path.section))
    }
  }

  /// The titles over a strip's groups lift by one amount for every card (`stripTitleLift`), so
  /// the same nesting looks the same in every strip — never by the focused card's own growth.
  private func stripTitleDodge() -> CGAffineTransform {
    CGAffineTransform(translationX: 0, y: -TVPageLayout.stripTitleLift)
  }

  /// The system chrome above a page — the tab bar, a search field — hides and reveals
  /// itself from the scroll view the view controller reports for its top edge
  /// (`setContentScrollView(_:for:)`, the tvOS 15+ replacement for the deprecated
  /// `tabBarObservedScrollView` / `searchControllerObservedScrollView`). The chrome asks
  /// the view controller it holds — for a tab that is SwiftUI's hosting controller, not
  /// this one — so the scroll view is reported on every ancestor up to the container.
  private func observeTabBar() {
    var controller: UIViewController? = self
    // Stop at a search controller: it owns the scroll that carries its keyboard and
    // suggestions over the results. Handing it our collection instead cut the keyboard
    // off the focus graph — Up from the results could never reach it again.
    // Do not clear this while the grid keyboard is up. The search controller uses the
    // same scroll view to hide that keyboard when focus moves into the results and to
    // take the suggestion row with the scroll. Unreporting it left the keyboard on
    // screen, parked the suggestions in the posters, and jumped them on every swipe.
    while let current = controller, !(current is UITabBarController) {
      if current is UISearchController { break }
      if current.contentScrollView(for: .top) !== collectionView {
        current.setContentScrollView(collectionView, for: .top)
      }
      controller = current.parent
    }
  }

  /// The page's first section counts from the screen's own top edge, with no inset for the bar's
  /// region: a hosted hero, and a page's header, which keeps the side margin above it.
  private var startsAtScreenTop: Bool { startsWithScreenTallHero || startsWithHeader }

  private var startsWithHeader: Bool { sections.first?.isHeader == true }

  /// A hosted hero is a whole screen tall and starts at the screen's own top edge, its
  /// buttons near the bottom one: any top inset pushes them off the screen.
  private var startsWithScreenTallHero: Bool {
    guard case .hosted(_, let height)? = sections.first?.items.first else { return false }
    return height > 0
  }

  /// The page runs under the tab bar (the host ignores the safe area); the bar's region
  /// arrives as the adjusted top inset, so the first row starts right under it and
  /// scrolls beneath it. Ours is only the HIG 60 pt bottom page inset.
  private func updateContentInsets() {
    let behavior: UIScrollView.ContentInsetAdjustmentBehavior = startsAtScreenTop ? .never : .automatic
    if collectionView.contentInsetAdjustmentBehavior != behavior {
      let wasAtTop = collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
      collectionView.contentInsetAdjustmentBehavior = behavior
      applyContentInsets()
      if wasAtTop { collectionView.contentOffset.y = -collectionView.adjustedContentInset.top }
    } else {
      applyContentInsets()
    }
  }

  /// A place that opens with a header stands under the sidebar's collapsed button (or the tab
  /// bar), which the host's safe area counts in: the header's own margin from the screen's top
  /// is short of it. A pushed page has neither over it.
  private var headerRoom: CGFloat {
    guard !isPushed, let window = view.window else { return 0 }
    let top = view.convert(view.bounds, to: window).minY
    return top > TVHIGGrid.sideInset ? top + TVHIGGrid.headerToItems - TVHIGGrid.sideInset : 0
  }

  private func applyContentInsets() {
    // The window extension comes back as content inset, so the first row starts where
    // the page's own view starts — the extension only keeps cells alive past it.
    let extended = windowExtension.map { -$0.constant }
    // A page with a header is laid out under the bar's region, and its header counts from the screen.
    var top = startsWithHeader ? 0 : extended.first ?? 0
    // When the host ignored the safe area and automatic adjustment did not pick
    // the tab bar up, keep the first title below the chrome.
    if !startsAtScreenTop, collectionView.safeAreaInsets.top < 1 {
      top = max(top, windowCoveredSafeArea.top)
    }
    let headerTop = startsWithHeader ? headerRoom : 0
    top = max(top, headerTop)
    let bottom = extended.count == 4 ? extended[3] : 0
    let insets = UIEdgeInsets(top: top, left: 0, bottom: TVHIGGrid.verticalInset + bottom, right: 0)
    guard collectionView.contentInset != insets else { return }
    // The page is in its place before its top grows: it stays at the top, not under the bar.
    let wasAtTop = headerTop > 0 && collectionView.contentOffset.y <= -collectionView.adjustedContentInset.top + 1
    collectionView.contentInset = insets
    if wasAtTop { collectionView.contentOffset.y = -collectionView.adjustedContentInset.top }
    publishHeroBackdropGeometry()
  }

  /// The hero picture is a screen tall from the page's top, including the tab bar's
  /// region, and as wide as the screen even when the host keeps the side safe area (Home
  /// with the sidebar): the words stay inside it, the picture never does. The cell gets
  /// all of it from here so it never reads the scroll view.
  private func publishHeroBackdropGeometry() {
    guard isViewLoaded, sections.first?.kind == .hero else { return }
    for cell in collectionView.visibleCells {
      if let hero = cell as? TVPageHeroCell { applyBackdropGeometry(to: hero) }
    }
  }

  private func applyBackdropGeometry(to hero: TVPageHeroCell) {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
    if let window = view.window {
      let page = view.convert(view.bounds, to: window)
      leading = max(page.minX, 0)
      trailing = max(window.bounds.maxX - page.maxX, 0)
    }
    let bounds = collectionView.bounds
    hero.applyBackdropGeometry(pageSize: CGSize(width: bounds.width + leading + trailing, height: bounds.height),
                               topInset: collectionView.adjustedContentInset.top,
                               leading: leading)
  }

  // MARK: - Data source

  private func configureDataSource() {
    let poster = UICollectionView.CellRegistration<TVPageLockupPosterCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, let section = self.sectionsByID[id.section] else { return }
      let width = self.collectionView.layoutAttributesForItem(at: indexPath)?.size.width
        ?? cell.bounds.width
      // A group of a strip can be drawn as posters — the rails' lockup, named on focus like theirs.
      let isStripPoster = section.kind == .strip
      let kind = isStripPoster ? TVPageCellKind.poster : section.kind
      let isTile = if case .tile? = self.itemsByID[id] { true } else { false }
      let caption = isStripPoster ? (isTile ? TVPageCaption.always : .onFocus) : section.caption
      let rail = !isStripPoster && section.flow == .rail
      let recipe = rail
        ? TVPageCellMetrics.recipe(kind: kind, artWidth: width, caption: caption)
        : TVPageCellMetrics.recipe(kind: kind, itemWidth: width, caption: caption)
      cell.usesArtWidth = rail
      cell.kind = kind
      switch self.itemsByID[id] {
      case .card(let card)?:
        cell.configure(card: card, recipe: recipe, caption: caption, showsRating: section.showsRating,
                       omittingGenreIDs: section.omittedCaptionGenreIDs)
      case .tile(let tile)?:
        cell.configure(tile: tile, recipe: recipe, caption: caption)
      default:
        cell.configurePlaceholder(recipe: recipe)
      }
    }

    let still = UICollectionView.CellRegistration<TVUIKitMediaItemCell, TVPageItemID> {
      [weak self] cell, _, id in
      guard let self else { return }
      let section = self.sectionsByID[id.section]
      let captionOnFocus = section?.caption == .onFocus
      // Continue Watching's own page and «История» (`overlayOnFocus`): one line, and the bar
      // or the runtime under focus.
      let stacked = section?.flow == .grid && section?.overlayOnFocus != true
      switch self.itemsByID[id] {
      case .card(let card)?:
        var item = TVUIKitMediaItem(card: card, stackedCaption: stacked)
          .focusingStill(of: card, images: self.titleImageRoute)
        if section?.caption == .alwaysWithPart {
          item.drawsOwnCaption = true
          item.captionDetail = TVPageLockupPosterCell.posterSubtitle(for: card, caption: .always)
        }
        // On that page the line is ours as in Home's row, so a long episode's name runs under
        // focus; the system's ends in an ellipsis there. The section keeps the system's room.
        let ownLine = section?.caption == .always && !stacked && item.captionStandsAtRest
        cell.configure(item,
                       captionOnFocus: captionOnFocus || ownLine,
                       overlayOnFocus: section?.overlayOnFocus ?? false)
      case .tile(let tile)?:
        // A programme's bar and time left come with focus, as they do under the Mac's pointer.
        cell.configure(TVUIKitMediaItem(tile: tile), captionOnFocus: captionOnFocus,
                       overlayOnFocus: tile.broadcast != nil)
      case .media(let item)?:
        cell.configure(item, captionOnFocus: captionOnFocus, overlayOnFocus: section?.overlayOnFocus ?? false)
      default:
        cell.configureSkeleton()
      }
    }

    let person = UICollectionView.CellRegistration<TVUIKitPersonCell, TVPageItemID> {
      [weak self] cell, _, id in
      guard let self, case .person(let person)? = self.itemsByID[id] else { return }
      cell.configure(person: person)
    }

    let chip = UICollectionView.CellRegistration<TVPageChipCell, TVPageItemID> {
      [weak self] cell, _, id in
      guard let self, case .chip(let chip)? = self.itemsByID[id] else { return }
      cell.configure(chip: chip)
      // A pull-down's Select opens its menu; the pick is the action, not the press.
      cell.onSelect = chip.menu != nil ? nil : { [weak self] in
        guard let self, let section = self.sectionsByID[id.section] else { return }
        if chip.revealsSections { self.sectionsBeforeReveal = Set(self.sections.map(\.id)) }
        self.onSelect?(section, .chip(chip))
      }
      cell.onOption = { [weak self] option in
        self?.onChipOption?(chip.id, option)
      }
      cell.onSelection = { [weak self] selection in
        self?.onChipSelection?(chip.id, selection)
      }
    }

    let card = UICollectionView.CellRegistration<TVPageWideCardCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self else { return }
      let width = self.collectionView.layoutAttributesForItem(at: indexPath)?.size.width
        ?? cell.bounds.width
      let rail = self.sectionsByID[id.section]?.flow == .rail
      let recipe = rail
        ? TVPageCellMetrics.recipe(kind: .card, artWidth: width, caption: .always)
        : TVPageCellMetrics.recipe(kind: .card, itemWidth: width, caption: .always)
      cell.apply(recipe: recipe, usesArtWidth: rail)
      switch self.itemsByID[id] {
      case .card(let item)?:
        cell.configure(card: item, match: self.sectionsByID[id.section]?.match,
                       omittingGenreIDs: self.sectionsByID[id.section]?.omittedCaptionGenreIDs ?? [])
      case .person(let person)?: cell.configure(person: person)
      default: cell.configurePlaceholder()
      }
    }

    let titleRow = UICollectionView.CellRegistration<TVPageTitleRowCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self else { return }
      let width = self.collectionView.layoutAttributesForItem(at: indexPath)?.size.width
        ?? cell.bounds.width
      cell.apply(recipe: TVPageCellMetrics.recipe(kind: .titleRow, itemWidth: width, caption: .always))
      if case .card(let card)? = self.itemsByID[id] {
        cell.configure(card: card)
      } else {
        cell.configurePlaceholder()
      }
    }

    let banner = UICollectionView.CellRegistration<TVPageBannerCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self else { return }
      let width = self.collectionView.layoutAttributesForItem(at: indexPath)?.size.width
        ?? cell.bounds.width
      cell.apply(recipe: TVPageCellMetrics.recipe(kind: .banner, itemWidth: width, caption: .always))
      guard case .feature(let feature)? = self.itemsByID[id] else { return }
      cell.configure(feature: feature)
    }

    let hero = UICollectionView.CellRegistration<TVPageHeroCell, TVPageItemID> {
      [weak self] cell, _, _ in
      guard let self else { return }
      cell.onPlay = { [weak self] feature in self?.onPlay?(feature.card) }
      cell.onDetails = { [weak self] feature in
        guard let self, let section = self.sections.first, section.kind == .hero else { return }
        self.onSelect?(section, .feature(feature))
      }
      cell.bookmarkEntries = self.heroBookmarkEntries.map { entries in { entries($0.card) } }
      cell.configure(carousel: self.heroCarousel, sideInset: self.resolvedSideInset)
      cell.host(backdrop: self.heroBackdrop)
      self.applyBackdropGeometry(to: cell)
    }

    let masthead = UICollectionView.CellRegistration<TVPageMastheadCell, TVPageItemID> {
      [weak self] cell, _, id in
      guard let self, case .masthead(let header)? = self.itemsByID[id] else { return }
      cell.onAction = { [weak self] chip in
        guard let self, let section = self.sectionsByID[id.section] else { return }
        self.onSelect?(section, .chip(chip))
      }
      cell.onBiography = { [weak self] in
        guard let self, let section = self.sectionsByID[id.section], let item = self.itemsByID[id] else { return }
        self.onSelect?(section, item)
      }
      cell.controlBelow = { [weak self] in
        guard let self, let top = self.topIndexPath else { return nil }
        return self.collectionView.cellForItem(at: top)
      }
      cell.configure(header)
    }

    let groupTitle = UICollectionView.CellRegistration<TVPageGroupTitleCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .groupTitle(_, let text)? = self.itemsByID[id] else { return }
      // Under a heading of the strip's own, a group's title is a subheading.
      var subheading = false
      if self.sections.indices.contains(indexPath.section),
         let (group, _) = self.sections[indexPath.section].stripGroup(ofItem: indexPath.item) {
        subheading = self.sections[indexPath.section].groups[group].isSubheading
      }
      cell.configure(text: text, subheading: subheading)
      cell.setStickyShift(self.stickyShifts[indexPath.section]?[indexPath.item] ?? 0)
    }

    // The info cards: one registration per content, one platter recipe per envelope size.
    let rating = UICollectionView.CellRegistration<TVPageRatingCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.rating(let rating))? = self.itemsByID[id] else { return }
      cell.apply(recipe: self.infoRecipe(at: indexPath, cell: cell))
      cell.configure(rating)
    }
    let reviews = UICollectionView.CellRegistration<TVPageReviewsCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.reviews(let reviews))? = self.itemsByID[id] else { return }
      cell.apply(recipe: self.infoRecipe(at: indexPath, cell: cell))
      cell.configure(reviews)
    }
    let review = UICollectionView.CellRegistration<TVPageReviewCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.review(let review))? = self.itemsByID[id] else { return }
      cell.apply(recipe: self.infoRecipe(at: indexPath, cell: cell))
      cell.configure(review)
    }
    let fact = UICollectionView.CellRegistration<TVPageFactCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.fact(let fact))? = self.itemsByID[id] else { return }
      cell.apply(recipe: self.infoRecipe(at: indexPath, cell: cell))
      cell.configure(fact)
    }
    let gallery = UICollectionView.CellRegistration<TVPageGalleryCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.gallery(let gallery))? = self.itemsByID[id] else { return }
      let recipe = self.infoRecipe(at: indexPath, cell: cell)
      cell.apply(recipe: recipe)
      cell.configure(gallery, artSize: recipe.artSize)
    }
    let spec = UICollectionView.CellRegistration<TVPageSpecCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.spec(let spec))? = self.itemsByID[id] else { return }
      cell.configure(spec)
    }
    let scoreSummary = UICollectionView.CellRegistration<TVPageScoreSummaryCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.scoreSummary(let summary))? = self.itemsByID[id] else { return }
      cell.configure(summary)
    }
    let track = UICollectionView.CellRegistration<TVPageTrackCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.track(let track))? = self.itemsByID[id] else { return }
      cell.apply(recipe: self.infoRecipe(at: indexPath, cell: cell))
      cell.configure(track)
    }
    let company = UICollectionView.CellRegistration<TVPageCompanyCell, TVPageItemID> {
      [weak self] cell, indexPath, id in
      guard let self, case .info(.company(let company))? = self.itemsByID[id] else { return }
      cell.configure(company)
    }

    let header = UICollectionView.SupplementaryRegistration<TVPageHeaderView>(
      elementKind: TVPageLayout.headerKind
    ) { [weak self] view, _, indexPath in
      guard let self, self.sections.indices.contains(indexPath.section) else { return }
      let section = self.sections[indexPath.section]
      self.configure(view, for: section)
      view.onChipOption = { [weak self] chip, option in self?.onChipOption?(chip, option) }
      view.onChipSelection = { [weak self] chip, selection in self?.onChipSelection?(chip, selection) }
      if DebugLaunch.layoutDebug { view.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.3) }
      view.titles.transform = .identity
      self.updateFocusGuides(of: view, section: indexPath.section)
    }

    // Registrations live for the page's life — created once here, never per `apply`
    // (a hosted item's once too, when its id first appears: `registerHostedCells`).
    // Dequeue is a function of `id.registration` so reconfigure cannot pick another class.
    dataSource = UICollectionViewDiffableDataSource<String, TVPageItemID>(
      collectionView: collectionView
    ) { [weak self] collectionView, indexPath, id in
      switch id.registration {
      case .poster:
        return collectionView.dequeueConfiguredReusableCell(using: poster, for: indexPath, item: id)
      case .still:
        return collectionView.dequeueConfiguredReusableCell(using: still, for: indexPath, item: id)
      case .person:
        return collectionView.dequeueConfiguredReusableCell(using: person, for: indexPath, item: id)
      case .chip:
        return collectionView.dequeueConfiguredReusableCell(using: chip, for: indexPath, item: id)
      case .card:
        return collectionView.dequeueConfiguredReusableCell(using: card, for: indexPath, item: id)
      case .titleRow:
        return collectionView.dequeueConfiguredReusableCell(using: titleRow, for: indexPath, item: id)
      case .banner:
        return collectionView.dequeueConfiguredReusableCell(using: banner, for: indexPath, item: id)
      case .hero:
        return collectionView.dequeueConfiguredReusableCell(using: hero, for: indexPath, item: id)
      case .masthead:
        return collectionView.dequeueConfiguredReusableCell(using: masthead, for: indexPath, item: id)
      case .hosted:
        guard let hosted = self?.hostedRegistrations[id.item] else { return nil }
        return collectionView.dequeueConfiguredReusableCell(using: hosted, for: indexPath, item: id)
      case .groupTitle:
        return collectionView.dequeueConfiguredReusableCell(using: groupTitle, for: indexPath, item: id)
      case .rating:
        return collectionView.dequeueConfiguredReusableCell(using: rating, for: indexPath, item: id)
      case .reviews:
        return collectionView.dequeueConfiguredReusableCell(using: reviews, for: indexPath, item: id)
      case .review:
        return collectionView.dequeueConfiguredReusableCell(using: review, for: indexPath, item: id)
      case .fact:
        return collectionView.dequeueConfiguredReusableCell(using: fact, for: indexPath, item: id)
      case .gallery:
        return collectionView.dequeueConfiguredReusableCell(using: gallery, for: indexPath, item: id)
      case .spec:
        return collectionView.dequeueConfiguredReusableCell(using: spec, for: indexPath, item: id)
      case .track:
        return collectionView.dequeueConfiguredReusableCell(using: track, for: indexPath, item: id)
      case .company:
        return collectionView.dequeueConfiguredReusableCell(using: company, for: indexPath, item: id)
      case .scoreSummary:
        return collectionView.dequeueConfiguredReusableCell(using: scoreSummary, for: indexPath, item: id)
      }
    }
    let loadingFooter = UICollectionView.SupplementaryRegistration<TVPageLoadingFooterView>(
      elementKind: TVPageLayout.loadingFooterKind
    ) { _, _, _ in }

    dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
      kind == TVPageLayout.loadingFooterKind
        ? collectionView.dequeueConfiguredReusableSupplementary(using: loadingFooter, for: indexPath)
        : collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
    }
  }

  /// The platter recipe for the card at `indexPath`: the cell only knows the envelope the
  /// layout gave it, so look the recipe up by that. Every one the layout hands out is
  /// cached first, so this is a hit for any cell on screen.
  private func infoRecipe(at indexPath: IndexPath, cell: UICollectionViewCell) -> TVPageCellRecipe {
    let size = collectionView.layoutAttributesForItem(at: indexPath)?.size ?? cell.bounds.size
    return TVPageCellMetrics.cardRecipe(itemSize: size)
  }

  // MARK: - Input

  public func apply(sections newSections: [TVPageSection], status: TVPageStatus, animated: Bool) {
    if !startsAtTop, status == self.status, appendSections(newSections) { return }
    givenSections = newSections
    applyGivenSections(status: status, animated: animated)
    if startsAtTop {
      startsAtTop = false
      resetToTop()
    }
  }

  /// What the page is showing. A new identity is another list in the same collection — the
  /// Library's sidebar switching sections — and it starts at its own top: scrolled up, and
  /// focus coming in lands on its first card. Without it the collection kept the offset and
  /// the remembered index path of the list it showed before: switching from a History
  /// scrolled far down opened the folder just as far down, where the end of its first page
  /// was on screen, so it paged in, and in again (Sasha, 2026-10-17). `nil` keeps today's
  /// behaviour for pages that never swap their list.
  public var contentIdentity: String? {
    didSet {
      guard contentIdentity != oldValue, oldValue != nil else { return }
      startsAtTop = true
      guard !standsOnFilters else { return }
      didPlacePosterFocus = false
      didRequestPosterFocus = false
    }
  }

  /// The remote is on a filter over the cards, or in that filter's menu: another order picked
  /// there keeps it there, on a page that otherwise starts on its first card.
  private var standsOnFilters: Bool {
    guard prefersFirstPosterFocus, let id = lastFocusedItemID, case .chip? = itemsByID[id] else { return false }
    return true
  }

  private var startsAtTop = false

  private func scrollToTopIfNeeded(animated: Bool) {
    let top = -collectionView.adjustedContentInset.top
    guard abs(collectionView.contentOffset.y - top) > 0.5 else { return }
    collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: top), animated: animated)
  }

  /// The card focus left for the keys, while it is still on screen.
  var cardToReturnTo: UIView? {
    guard isViewLoaded, let id = lastFocusedItemID, let path = dataSource?.indexPath(for: id) else { return nil }
    return collectionView.cellForItem(at: path)
  }

  /// Another list from its own top: a letter typed beside results that kept their place.
  func startOver() {
    guard isViewLoaded, !ownsFocus,
          collectionView.contentOffset.y > -collectionView.adjustedContentInset.top + 0.5 else { return }
    resetToTop()
  }

  private func resetToTop() {
    guard isViewLoaded else { return }
    nearEndReported = [:]
    if standsOnFilters {
      (collectionView as? TVPageCollectionView)?.jumpToTop()
      return
    }
    // Another list: nothing of the last one is coming back.
    handoffPath = nil
    selectedTitleID = nil
    lastFocusedPath = nil
    lastFocusedItemID = nil
    (collectionView as? TVPageCollectionView)?.jumpToTop()
    guard !ownsFocus else { return }
    // One-shot, the Menu-to-top mechanism: the next focus into the collection asks
    // `indexPathForPreferredFocusedView`, which answers the top row, and memory resumes.
    wantsTopFocus = true
    collectionView.remembersLastFocusedIndexPath = false
  }

  /// The sections as the owner gave them; `sections` is these plus each grid's loading
  /// tail (`withLoadingTail`).
  private var givenSections: [TVPageSection] = []
  /// The column count each loading tail was padded for, to re-pad when it changes.
  private var tailColumns: [String: Int] = [:]

  private static let longPage = 12

  /// Shelves added under the last one, as an endless page adds them, cost what they are, not what
  /// the page has grown to: at 130 shelves the whole of it took 40 ms a batch (2026-12-26).
  /// False when anything else changed too, or the page is short: there the first content may still
  /// bring focus, the status and the layout with it.
  private func appendSections(_ newSections: [TVPageSection]) -> Bool {
    let shown = givenSections.count
    guard isViewLoaded, dataSource != nil, hasAppliedOnce, shown >= Self.longPage, newSections.count > shown,
          newSections.starts(with: givenSections) else { return false }
    let added = newSections[shown...].map { withLoadingTail($0).uniquedItems() }
    var ids = Set<String>()
    guard added.allSatisfy({ sectionsByID[$0.id] == nil && ids.insert($0.id).inserted }) else { return false }
    // As in `applyGivenSections`: the passes already asked for are for the sections as they were.
    if collectionView.window != nil {
      collectionView.layoutIfNeeded()
      heldCard = focusedCard()
    }
    givenSections = newSections
    sections += added
    var snapshot = dataSource.snapshot()
    snapshot.appendSections(added.map(\.id))
    for section in added {
      sectionsByID[section.id] = section
      let items = section.items.indices.map(section.itemID(at:))
      for (index, id) in items.enumerated() { itemsByID[id] = section.items[index] }
      snapshot.appendItems(items, toSection: section.id)
    }
    registerHostedCells()
    holdingFocusedCard { dataSource.apply(snapshot, animatingDifferences: false) }
    return true
  }

  private func applyGivenSections(status: TVPageStatus, animated: Bool) {
    tailColumns = [:]
    let newSections = givenSections.map { withLoadingTail($0).uniquedItems() }
    if TVPageSection.onlyHeroContentChanged(from: sections, to: newSections) {
      // A logo, tint or Play label on the banner must not rebuild every Home row.
      replaceItems(with: newSections)
      updateHero()
      if status != self.status {
        self.status = status
        applyStatus()
      }
      focusFirstPosterIfNeeded()
      return
    }
    let sectionsChanged = newSections != sections
    if sectionsChanged {
      // The scores row is the one diff worth animating: a source arrives after the
      // page (TMDB, or a first kino.pub vote) and the cards have to change places.
      // Everything else stays put — animating the whole page made posters hop while
      // enrichment landed row by row.
      let previousRatings = sections.first { $0.id == "ratings" }
      // Items whose content changed under the same id (progress moved, watched
      // flipped) are reconfigured in place; the diff only moves what moved.
      var nextItems: [TVPageItemID: TVPageItem] = [:]
      nextItems.reserveCapacity(newSections.reduce(0) { $0 + $1.items.count })
      var changed: [TVPageItemID] = []
      for section in newSections {
        for (index, item) in section.items.enumerated() {
          let id = section.itemID(at: index)
          nextItems[id] = item
          if let previous = itemsByID[id], previous != item { changed.append(id) }
        }
      }
      let handoff = focusHandoff(to: newSections)
      // Whatever still waits for a layout pass gets it with the rows it was asked for: the
      // section provider goes by index, and from here on `sections` are the new ones. Only on
      // screen: a page still being put together (Search) kept the offset of that early pass, 6 pt off.
      if collectionView.window != nil, hasAppliedOnce {
        collectionView.layoutIfNeeded()
        // Focus that came just now had no pass of its own yet, and nothing held its card.
        heldCard = focusedCard()
      }
      let movesFocusedCard = rowsAboveFocusedCardChange(to: newSections)
      let layoutAffecting = newSections.map(Self.layoutSignature) != sections.map(Self.layoutSignature)
      // A snapshot reconfigures items, never a section's header: a section that kept its
      // id but changed its title or count («0 unwatched episodes» while it was empty)
      // would keep the header it was first drawn with.
      let previousByID = sectionsByID
      let headersChanged = newSections.filter { section in
        guard let previous = previousByID[section.id] else { return false }
        return previous.title != section.title || previous.count != section.count
          || previous.headerActions != section.headerActions || previous.opensWhole != section.opensWhole
          || previous.mark != section.mark
      }.map(\.id)
      sections = newSections
      sectionsByID = Dictionary(uniqueKeysWithValues: newSections.map { ($0.id, $0) })
      itemsByID = nextItems
      updateHero()
      // Section indexes may mean other strips now; the next scroll says where titles stand.
      stickyShifts = [:]
      pendingReconfigure = changed
      let nextRatings = newSections.first { $0.id == "ratings" }
      if let previousRatings, let nextRatings, hasAppliedOnce,
         Self.groupItemIDs(previousRatings) != Self.groupItemIDs(nextRatings) {
        // Old order, new content, no animation — then the sorted order, animated,
        // so only these cards slide. The rest of the page already matches.
        let settled = sections
        sections = Self.stagingRatings(in: newSections, like: previousRatings)
        applySnapshot(animated: false, relayout: layoutAffecting)
        sections = settled
        applySnapshot(animated: true, relayout: layoutAffecting)
      } else {
        applySnapshot(animated: animated && !movesFocusedCard, relayout: layoutAffecting)
      }
      reconfigureHeaders(headersChanged)
      if let handoff { handFocus(to: handoff, now: ownsFocus) }
    }
    if status != self.status || sectionsChanged {
      self.status = status
      applyStatus()
    }
    focusFirstPosterIfNeeded()
  }

  /// Swap the page's item table without a snapshot. Used when only the hero cell
  /// changed: `updateHero()` redraws it, and a snapshot would rebuild every Home row.
  private func replaceItems(with newSections: [TVPageSection]) {
    var nextItems: [TVPageItemID: TVPageItem] = [:]
    nextItems.reserveCapacity(newSections.reduce(0) { $0 + $1.items.count })
    for section in newSections {
      for (index, item) in section.items.enumerated() {
        nextItems[section.itemID(at: index)] = item
      }
    }
    sections = newSections
    sectionsByID = Dictionary(uniqueKeysWithValues: newSections.map { ($0.id, $0) })
    itemsByID = nextItems
  }

  /// The card that holds focus and its top edge in the content, as of the last layout pass.
  private var heldCard: (id: TVPageItemID, minY: CGFloat)?
  private var isApplyingSnapshot = false
  /// Where on screen the focus scroll under way leaves the card it goes to.
  private var focusScrollEnd: (id: TVPageItemID, place: CGFloat)?
  /// That scroll was sent on to a moved card (`movePage`) and has not ended.
  private var continuesFocusScroll = false

  /// Nil where the page stands at its top, whatever arrives: the hero, and the row under a header,
  /// which grows when a studio's logo comes in.
  private func focusedCard() -> (id: TVPageItemID, minY: CGFloat)? {
    guard focusedPath != nil, let id = lastFocusedItemID, let path = dataSource?.indexPath(for: id), path.section > 0,
          !standsAtTop(path), let minY = collectionView.layoutAttributesForItem(at: path)?.frame.minY else { return nil }
    return (id, minY)
  }

  /// Rows that arrive or grow above the focused card move the content, not the card: the page
  /// goes with them in the same layout pass. Without it the card left the screen (421 pt for a
  /// trailers row) and the engine scrolled back to it, once per answer (Sasha, 2026-12-25).
  private func holdFocusedCard(offsetBefore: CGFloat) {
    guard !isApplyingSnapshot else { return }
    let held = heldCard
    heldCard = focusedCard()
    guard let held, let heldCard, held.id == heldCard.id, held.minY != heldCard.minY else { return }
    movePage(toShow: heldCard.minY, at: held.minY - offsetBefore)
  }

  /// Such an update is not animated: the page's offset goes to the card's new place at once, and
  /// cells still on their way from the old one flew in from above the screen, over the new rows.
  private func rowsAboveFocusedCardChange(to newSections: [TVPageSection]) -> Bool {
    guard let id = focusedCard()?.id,
          let old = sections.firstIndex(where: { $0.id == id.section }),
          let new = newSections.firstIndex(where: { $0.id == id.section }) else { return false }
    return sections[..<old].map(Self.layoutSignature) != newSections[..<new].map(Self.layoutSignature)
  }

  /// `update`, with the focused card where it was on screen. The collection view moves its
  /// offset by itself while it takes a snapshot, by less or more than the rows' height.
  private func holdingFocusedCard(_ update: () -> Void) {
    // Where the last layout pass put it: the layout may be invalidated already.
    guard let held = heldCard, held.id == lastFocusedItemID, focusedPath != nil else { return update() }
    let place = held.minY - collectionView.contentOffset.y
    isApplyingSnapshot = true
    update()
    collectionView.layoutIfNeeded()
    isApplyingSnapshot = false
    heldCard = focusedCard()
    if let heldCard, heldCard.id == held.id { movePage(toShow: heldCard.minY, at: place) }
  }

  private func movePage(toShow minY: CGFloat, at place: CGFloat) {
    let top = -collectionView.adjustedContentInset.top
    let bottom = max(collectionView.contentSize.height - collectionView.bounds.height
      + collectionView.adjustedContentInset.bottom, top)
    // Rows under the card may have gone: never further past the end than the page stands.
    let y = max(min(minY - place, max(bottom, collectionView.contentOffset.y)), top)
    guard abs(collectionView.contentOffset.y - y) > 0.5 else { return }
    // The engine is still scrolling to the card: its scroll would end where the card was, one
    // row off. The same scroll goes on from here, to where the card is now.
    if collectionView.isDecelerating || continuesFocusScroll, let end = focusScrollEnd, end.id == lastFocusedItemID {
      let target = max(min(minY - end.place, bottom), top)
      collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
      continuesFocusScroll = abs(target - y) > 0.5
      guard continuesFocusScroll else { return }
      collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: target), animated: true)
      return
    }
    collectionView.contentOffset.y = y
  }

  /// The engine scrolled the page for the focus move under way (it reported a target).
  private var engineScrolledForFocus = false
  /// The focus move under way lands on a hero button.
  var focusHeadsIntoHero = false

  /// Whether nothing below `path` can take focus: no card lower on the page than its bottom
  /// edge that is a control. Words-only cards (a spec without a popup), group titles and
  /// placeholders are not.
  private func isLastFocusTarget(_ path: IndexPath) -> Bool {
    guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return false }
    let below = CGRect(x: 0, y: frame.maxY + 1, width: collectionView.contentSize.width,
                       height: max(collectionView.contentSize.height - frame.maxY, 0))
    guard below.height > 1 else { return false }
    let attributes = collectionView.collectionViewLayout.layoutAttributesForElements(in: below) ?? []
    return !attributes.contains { attribute in
      guard attribute.representedElementCategory == .cell, attribute.frame.minY > frame.maxY,
            let id = dataSource.itemIdentifier(for: attribute.indexPath),
            let item = itemsByID[id] else { return false }
      return Self.takesFocus(item)
    }
  }

  private static func takesFocus(_ item: TVPageItem) -> Bool {
    switch item {
    case .groupTitle, .placeholder, .hosted: return false
    case .info(.spec(let spec)): return spec.opensInPopup
    default: return true
    }
  }

  /// The hero's recede follows the page, not which row has focus: the engine alone
  /// scrolls it, and a row reached from below can leave the hero anywhere. Read per
  /// frame, so the parallax rides the engine's own curve and stops when it stops. It
  /// completes over the scroll that Down from the hero takes (the row under it comes
  /// up by about 12% of the screen).
  private func updateHeroStageFromScroll() {
    guard sections.first?.kind == .hero else { return }
    // Sidebar / sheet: inset and offset jitter is not a scroll. Freeze recede so the
    // trailer is not washed as if the user had moved down the page.
    if TVAmbientFocus.isOverlayActive { return }
    let down = max(0, collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
    heroCarousel.scrollOffset = down
    let span = collectionView.bounds.height * 0.12
    heroCarousel.setRecede(span > 0 ? down / span : 0)
  }

  /// Row titles standing on the hero's picture are drawn for dark, the rest for the page.
  /// Read from where the picture ends, so it holds with Reduce Motion (no parallax) too.
  private func updateHeadersOverPicture(animated: Bool = true) {
    guard isViewLoaded else { return }
    let foot = heroBackdrop.opaqueFoot(in: collectionView)
    for case let view as TVPageHeaderView in
      collectionView.visibleSupplementaryViews(ofKind: TVPageLayout.headerKind) {
      setOverPicture(view, foot: foot, animated: animated)
    }
  }

  /// `center`, not `frame`: the title's dodge over a focused card is a transform.
  private func setOverPicture(_ view: TVPageHeaderView, foot: CGFloat?, animated: Bool) {
    view.setOverPicture(foot.map { view.center.y < $0 } ?? false, animated: animated)
  }

  public func collectionView(_ collectionView: UICollectionView, willDisplaySupplementaryView view: UICollectionReusableView,
                             forElementKind elementKind: String, at indexPath: IndexPath) {
    guard let header = view as? TVPageHeaderView else { return }
    if let path = focusedPath, path.section == indexPath.section {
      header.layoutIfNeeded()
      header.titles.transform = headerDodge(for: path)
    }
    setOverPicture(header, foot: heroBackdrop.opaqueFoot(in: collectionView), animated: false)
  }

  func logHeroScroll(_ event: String) {
    guard DebugLaunch.heroScrollLog, sections.first?.kind == .hero else { return }
    NSLog("HERO-SCROLL %@ | offset %.1f inset %.1f hero %.1f section %@", event,
          collectionView.contentOffset.y, collectionView.adjustedContentInset.top, heroHeight,
          focusedPath.map { "\($0.section)" } ?? "-")
  }

  /// The hero leads the page or is not there at all; its picture shows with it.
  private func updateHero() {
    var hero: TVPageHero?
    if let first = sections.first, first.kind == .hero, case .hero(let value)? = first.items.first {
      hero = value
    }
    heroCarousel.update(hero)
    let shows = hero != nil
    if isViewLoaded {
      heroBackdrop.isHidden = !shows
      updateHeadersOverPicture()
      collectionView.remembersLastFocusedIndexPath = remembersFocusNow
      updateContentInsets()
    }
  }

  /// The hero is the screen down to the fold; the row under it shows its title and the
  /// top of its cards there, as the Apple TV app's does. The collection's adjusted top
  /// inset is the tab bar's region: the hero starts under it, the picture behind it
  /// does not.
  private static let heroFold: CGFloat = 0.87

  private var heroHeight: CGFloat {
    guard isViewLoaded else { return 0 }
    // The screen's height, not the collection's: with the sidebar the host keeps the safe
    // area and the collection reaches the window's edges only after `extendToWindow`. A
    // hero sized from the first, shorter pass was drawn 157 pt too high, then moved down.
    let screen = view.window?.bounds.height ?? sceneScreenHeight ?? collectionView.bounds.height
    return max((screen * Self.heroFold).rounded() - collectionView.adjustedContentInset.top, 1)
  }

  /// The screen's height for a layout pass that runs before the page is in a window.
  private var sceneScreenHeight: CGFloat? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    return scene?.screen.bounds.height
  }

  /// Entry focus is a poster, once the grid has real cells. A sort chip is the first
  /// focusable view while the page is still a header and skeletons. Remembering that
  /// index path makes `indexPathForPreferredFocusedView` lose, so the chip stays
  /// focused after the posters arrive.
  private var didPlacePosterFocus = false
  /// The row whose title stayed lifted while a card's menu held focus; whatever focus goes to
  /// next, it settles that title as if focus had come straight from the card.
  private var menuHeldSection: Int?
  /// One request only — retrying after the remote moves Up into the masthead yanks
  /// focus back to the poster.
  private var didRequestPosterFocus = false
  private let gridEntry = UIFocusGuide()

  private func focusFirstPosterIfNeeded() {
    guard prefersFirstPosterFocus, !didPlacePosterFocus, isViewLoaded else { return }
    guard firstPosterIndexPath != nil else { return }
    if let index = focusedSectionIndex,
       sections.indices.contains(index),
       sections[index].kind == .poster || sections[index].kind == .still,
       !sections[index].isPlaceholder {
      didPlacePosterFocus = true
      collectionView.remembersLastFocusedIndexPath = remembersFocusNow
      return
    }
    // Masthead / chips may hold focus while posters are still skeletons. Once a
    // real poster exists, ask once — then stop. Fighting the remote after Up into
    // the header is how focus "jumps" after init.
    // Focus not in the page yet: ask for it, and keep the one request for when it is.
    guard ownsFocus else {
      setNeedsFocusUpdate()
      return
    }
    guard !didRequestPosterFocus else { return }
    didRequestPosterFocus = true
    collectionView.remembersLastFocusedIndexPath = false
    // Focus already in the page (on the masthead, over the skeletons): only the collection asks,
    // as in `returnToTopRow`. The controller's request would win and name nothing of its own
    // (`preferredFocusEnvironments`), and focus stayed on the masthead.
    collectionView.setNeedsFocusUpdate()
    Task { @MainActor [weak self] in
      guard let self else { return }
      self.collectionView.updateFocusIfNeeded()
      self.didPlacePosterFocus = true
      self.collectionView.remembersLastFocusedIndexPath = self.remembersFocusNow
    }
  }

  /// Where focus goes when the card holding it leaves the list under it — a series whose
  /// last new episode was just watched leaves Subscriptions as the Library comes back from
  /// the player (Sasha, 2026-10-17). The card that took its place: the next one, or the
  /// last when it was the last; the top of the page when its section is gone.
  private enum FocusHandoff {
    case item(IndexPath)
    case top
  }

  /// The page's sections when a `revealsSections` chip was last pressed.
  private var sectionsBeforeReveal: Set<String> = []

  ///
  /// With focus elsewhere — the page under a pushed title or the player, or the remote in the
  /// sidebar — the card is the one focus comes back to, so the answer waits for that return.
  private func focusHandoff(to newSections: [TVPageSection]) -> FocusHandoff? {
    // By identity first: rows that came in above moved the card without a focus update, and
    // its last index path is another row's now.
    guard isViewLoaded, let path = rememberedIndexPath() ?? (ownsFocus ? focusedPath : lastFocusedPath),
          sections.indices.contains(path.section),
          sections[path.section].items.indices.contains(path.item) else { return nil }
    let old = sections[path.section]
    let focusedID = old.itemID(at: path.item)
    let stillThere = newSections.contains { section in
      section.items.indices.contains { section.itemID(at: $0) == focusedID }
    }
    guard !stillThere else { return nil }
    // The button that showed the last of the page's rows goes with them: on to the first
    // of those rows, where the engine would pick one above that was there all along.
    if case .chip(let chip) = old.items[path.item], chip.revealsSections,
       let revealed = newSections.firstRevealed(since: sectionsBeforeReveal) {
      return .item(IndexPath(item: 0, section: revealed))
    }
    guard let index = newSections.firstIndex(where: { $0.id == old.id }) else {
      // A button under a list («Попробовать снова») went once the list had grown: on to the
      // first of the new cards.
      if case .chip = old.items[path.item], path.section > 0 {
        let list = sections[path.section - 1]
        if let above = newSections.firstIndex(where: { $0.id == list.id }),
           newSections[above].items.count > list.items.count {
          return .item(IndexPath(item: list.items.count, section: above))
        }
      }
      return .top
    }
    let real = newSections[index].items.indices.filter { item in
      if case .placeholder = newSections[index].items[item] { return false }
      return true
    }
    guard let last = real.last else { return .top }
    return .item(IndexPath(item: real.first { $0 >= path.item } ?? last, section: index))
  }

  /// The cell the engine last reported inside the collection; unlike `focusedPath` it
  /// survives focus leaving, so a change made meanwhile knows what focus will come back to.
  private var lastFocusedPath: IndexPath?
  /// The same cell by identity. A snapshot while the page is covered moves indexes
  /// (a loading tail, a row arriving), and the old index path then answers a different
  /// card — or nothing, and the engine lands on the first visible title.
  var lastFocusedItemID: TVPageItemID?

  private func rememberedIndexPath() -> IndexPath? {
    guard isViewLoaded, dataSource != nil, let id = lastFocusedItemID else { return nil }
    return dataSource.indexPath(for: id)
  }

  /// The next time focus enters this collection, land on the card it left. Hero pages
  /// answer that from `indexPathForPreferredFocusedView` themselves; a handoff here
  /// would also catch Down from the tab bar. `leaving` is set from `didUpdateFocus`,
  /// where the focus system can still report the cell this collection is giving up.
  private func parkReturnFocus(leaving: Bool = false) {
    guard remembersFocus, leaving || !ownsFocus,
          sections.first?.kind != .hero, sections.first?.kind != .hosted,
          let path = rememberedIndexPath() else { return }
    if prefersFirstPosterFocus, !didPlacePosterFocus { return }
    handoffPath = path
    lastFocusedPath = path
    collectionView.remembersLastFocusedIndexPath = false
  }

  /// One-shot, as `wantsTopFocus`: the next focus update asks
  /// `indexPathForPreferredFocusedView`, which answers this, and memory resumes.
  private var handoffPath: IndexPath?

  // Keep the selected button reachable during the push so UIKit can restore it
  // directly. A reused header must still represent the same section.
  private var selectedTitleID: String?

  private var selectedTitle: UIView? {
    guard let selectedTitleID, let index = sections.firstIndex(where: { $0.id == selectedTitleID }),
          let header = header(at: index) as? TVPageHeaderView else { return nil }
    return header.focusableTitle
  }

  /// Focus asked for from outside the page: the hero's «+ ещё N» goes to the versions rail.
  public var focusRequest: TVPageFocusRequest? {
    didSet {
      guard let focusRequest, focusRequest != oldValue else { return }
      // A turn later: the section's new content (the card to land on) is drawn first.
      DispatchQueue.main.async { [weak self] in self?.moveFocus(toSection: focusRequest.sectionID) }
    }
  }

  private func moveFocus(toSection id: String) {
    guard isViewLoaded, ownsFocus, let index = sections.firstIndex(where: { $0.id == id }),
          !sections[index].items.isEmpty else { return }
    handFocus(to: .item(IndexPath(item: 0, section: index)), now: true)
  }

  private func handFocus(to handoff: FocusHandoff, now: Bool) {
    switch handoff {
    case .item(let path): handoffPath = path
    case .top: handoffPath = topIndexPath
    }
    guard let target = handoffPath else { return }
    collectionView.remembersLastFocusedIndexPath = false
    lastFocusedPath = target
    guard now else { return }
    setNeedsFocusUpdate()
    collectionView.setNeedsFocusUpdate()
    collectionView.updateFocusIfNeeded()
    // With the focused cell gone, the collection takes the nearest one to it without asking
    // `indexPathForPreferredFocusedView`. From a cell that is there, it asks.
    guard focusedPath != target else { return }
    handoffPath = target
    lastFocusedPath = target
    collectionView.remembersLastFocusedIndexPath = false
    collectionView.setNeedsFocusUpdate()
    collectionView.updateFocusIfNeeded()
  }

  private var pendingReconfigure: [TVPageItemID] = []
  private var hasAppliedOnce = false

  /// A grid with more pages coming ends on a full row: its last row is topped up with
  /// skeleton tiles (a full row of them when it is already full), and the layout puts a
  /// spinner under it. A ragged last row with the next section right under it read as
  /// the end of the list. Complete lists (collections) keep their short last row — the
  /// layout sizes every cell at the measured envelope, so a short row no longer grows.
  private func withLoadingTail(_ section: TVPageSection) -> TVPageSection {
    guard section.loadsMore, section.flow == .grid, !section.items.isEmpty, !section.isPlaceholder
    else { return section }
    let columns = gridColumns(for: section)
    tailColumns[section.id] = columns
    let remainder = section.items.count % columns
    return section.appendingPlaceholders(remainder == 0 ? columns : columns - remainder)
  }

  /// The width a screen-spanning page resolves columns against. Nil on a page that
  /// shares its width (the Library sidebar): that one still fits the pane. Before the
  /// window exists, the HIG 1920 box, so the first pass is already the full-screen count.
  private func spanningContentWidth() -> CGFloat? {
    guard spansScreenWidth else { return nil }
    if isBesideGridKeyboard { return max(paneWidth - 2 * Self.paneInset, 1) }
    guard let screen = viewIfLoaded?.window?.bounds.width, screen > 1 else {
      return TVHIGGrid.referenceContentWidth
    }
    // The constant HIG inset, not the live safe area. Beside the keyboard the
    // collection sticks out past the screen and the safe area grows with it; following
    // that would narrow the row the clip is there to keep still.
    return TVHIGGrid.spanningContentWidth(screenWidth: screen, sideInset: TVHIGGrid.sideInset)
  }

  /// How many columns the layout gives a grid — the same width `TVPageLayout.grid` uses.
  private func gridColumns(for section: TVPageSection) -> Int {
    let contentWidth: CGFloat
    if let spanning = spanningContentWidth() {
      contentWidth = spanning
    } else {
      let width = isViewLoaded ? collectionView.bounds.width : 0
      guard width > 0 else { return max(section.columns, 1) }
      let inset = sectionSideInset()
      contentWidth = max(width - inset * 2, 1)
    }
    return TVHIGGrid.resolve(columns: section.columns, contentWidth: contentWidth).columns
  }

  /// The width moved and a tail was padded for another column count: pad again.
  private func refreshLoadingTails() {
    let stale = givenSections.contains { section in
      guard let used = tailColumns[section.id] else { return false }
      return used != gridColumns(for: section)
    }
    if stale { applyGivenSections(status: status, animated: false) }
  }

  /// The visible headers of these sections, drawn again from the current sections.
  /// Off-screen ones are dequeued with the new values when they scroll in.
  private func reconfigureHeaders(_ ids: [String]) {
    guard isViewLoaded else { return }
    for id in ids {
      guard let index = sections.firstIndex(where: { $0.id == id }),
            let view = header(at: index) as? TVPageHeaderView else { continue }
      let section = sections[index]
      configure(view, for: section)
      updateFocusGuides(of: view, section: index)
    }
  }

  private func configure(_ view: TVPageHeaderView, for section: TVPageSection) {
    view.configure(id: section.id, title: section.title ?? "", count: section.count,
                   actions: section.headerActions, opensWhole: section.opensWhole, mark: section.mark)
    view.onTitleSelect = { [weak self, id = section.id] in
      guard let self, let section = self.sectionsByID[id] else { return }
      self.selectedTitleID = id
      self.onTitleSelect?(section)
    }
  }

  // MARK: Header pills and focus

  private func updateHeaderFocusGuides() {
    for path in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: TVPageLayout.headerKind) {
      guard let view = header(at: path.section) as? TVPageHeaderView else { continue }
      updateFocusGuides(of: view, section: path.section)
    }
  }

  private func updateFocusGuides(of view: TVPageHeaderView, section: Int) {
    let pillFocused = focusedPillSection == section
    let returning = sections.indices.contains(section) && sections[section].id == selectedTitleID
    view.updateFocusGuides(cardsFocused: !pillFocused && focusedPath?.section == section,
                           headerFocused: pillFocused, returningToTitle: returning,
                           returnCard: pillFocused ? firstRowCard(in: section) : nil)
  }

  /// Down from a header pill: the first-row card focus left for it, else that row's last,
  /// the one nearest the pills. In a rail, the card focus left for the title.
  private func firstRowCard(in section: Int) -> UIView? {
    guard sections.indices.contains(section) else { return nil }
    guard sections[section].flow == .grid else {
      return rememberedIndexPath().flatMap { $0.section == section ? collectionView.cellForItem(at: $0) : nil }
    }
    let count = min(sections[section].loadedCount, gridColumns(for: sections[section]))
    guard count > 0 else { return nil }
    let left = lastFocusedPath.flatMap { $0.section == section && $0.item < count ? $0.item : nil }
    return collectionView.cellForItem(at: IndexPath(item: left ?? count - 1, section: section))
  }

  /// The section whose header pill `view` is in.
  private func pillSection(of view: UIView?) -> Int? {
    guard let view, view.isDescendant(of: collectionView) else { return nil }
    return collectionView.indexPathsForVisibleSupplementaryElements(ofKind: TVPageLayout.headerKind)
      .first { path in header(at: path.section).map(view.isDescendant(of:)) ?? false }?.section
  }

  /// Cover language changed under a page that is still on screen. Reconfigure what
  /// is visible so the new poster URL is the one the cell asks for; off-screen cells
  /// pick it up when they are dequeued.
  private func reloadVisibleCovers(titleID: Int? = nil) {
    guard isViewLoaded, dataSource != nil else { return }
    let ids = collectionView.indexPathsForVisibleItems.compactMap { dataSource.itemIdentifier(for: $0) }
      .filter { id in
        guard let titleID else { return true }
        guard case .card(let card)? = itemsByID[id] else { return false }
        return card.itemID == titleID
      }
    guard !ids.isEmpty else { return }
    for id in ids {
      guard let path = dataSource.indexPath(for: id) else { continue }
      (collectionView.cellForItem(at: path) as? TVPageLockupPosterCell)?.coverMayHaveChanged()
    }
    pendingReconfigure = ids
    applySnapshot(animated: false)
  }

  /// The viewer changed what posters say. Every poster the page holds, not the visible ones:
  /// cells prepared ahead of the scroll would come in with the old line. Only cells that
  /// exist are configured again.
  private func reconfigurePosters() {
    guard isViewLoaded, dataSource != nil else { return }
    let ids = dataSource.snapshot().itemIdentifiers.filter { id in
      guard case .card? = itemsByID[id], let kind = sectionsByID[id.section]?.kind else { return false }
      return kind.isLockup || kind == .strip || kind == .titleRow
    }
    guard !ids.isEmpty else { return }
    pendingReconfigure = ids
    applySnapshot(animated: false)
  }

  private func registerHostedCells() {
    for section in sections where section.kind == .hosted {
      for index in section.items.indices {
        let key = section.itemID(at: index).item
        guard hostedRegistrations[key] == nil else { continue }
        hostedRegistrations[key] = .init { [weak self] cell, _, id in
          guard let self, case .hosted(let hostedID, _)? = self.itemsByID[id] else { return }
          cell.onMeasure = { [weak self] in self?.hostedHeights[hostedID] = $0 }
          cell.show(self.hostedContent[hostedID], parent: self)
        }
      }
    }
  }

  /// `relayout`: column count / kind / flow moved, so the section provider must run again. A
  /// grid growing by a page of items does not need it: repeating row groups pick the new count
  /// up from the snapshot. Only once the snapshot is in: a layout invalidated before it was
  /// solved for the old rows with the new sections, so with a row arriving over them the score
  /// cards started from another row's frames and stretched across the page (2026-12-26).
  private func applySnapshot(animated: Bool, relayout: Bool = false) {
    guard isViewLoaded, dataSource != nil else { return }
    registerHostedCells()
    var snapshot = NSDiffableDataSourceSnapshot<String, TVPageItemID>()
    snapshot.appendSections(sections.map(\.id))
    for section in sections {
      var seen = Set<TVPageItemID>()
      let ids = section.items.indices.map(section.itemID(at:)).filter { seen.insert($0).inserted }
      snapshot.appendItems(ids, toSection: section.id)
    }
    let present = Set(snapshot.itemIdentifiers)
    let reconfigure = pendingReconfigure.filter { present.contains($0) }
    if !reconfigure.isEmpty {
      snapshot.reconfigureItems(reconfigure)
    }
    pendingReconfigure = []
    holdingFocusedCard {
      dataSource.apply(snapshot, animatingDifferences: animated && hasAppliedOnce)
      if relayout { collectionView.collectionViewLayout.invalidateLayout() }
    }
    hasAppliedOnce = true
    parkReturnFocus()
  }

  /// Item ids per group, so a scores row can be told apart from the same cards resorted.
  private static func groupItemIDs(_ section: TVPageSection) -> [[String]] {
    section.groups.map { $0.items.map(\.localID) }
  }

  /// `sections`, with the ratings row's cards put back in `like`'s order. Cards that
  /// were not there yet are left out, so the animated apply is the one that inserts them.
  private static func stagingRatings(in sections: [TVPageSection], like previous: TVPageSection) -> [TVPageSection] {
    let previousIDs = Dictionary(uniqueKeysWithValues: previous.groups.map { ($0.id, $0.items.map(\.localID)) })
    return sections.map { section in
      guard section.id == "ratings" else { return section }
      let groups = section.groups.map { group in
        let order = previousIDs[group.id] ?? []
        let byID = Dictionary(uniqueKeysWithValues: group.items.map { ($0.localID, $0) })
        let items = order.compactMap { byID[$0] }
        return TVPageGroup(id: group.id, title: group.title, columns: group.columns,
                           subheading: group.isSubheading, cell: group.cell,
                           stacked: group.stacked, gridGap: group.gridGap, items: items)
      }
      return .strip(id: section.id, title: section.title, count: section.count, groups: groups)
        .openingWhole(section.opensWhole).marked(section.mark)
    }
  }

  /// Redraw hosted cells whose SwiftUI root changed under the same item id.
  func refreshHostedCells() {
    guard isViewLoaded else { return }
    for cell in collectionView.visibleCells {
      guard let hosted = cell as? TVPageHostedCell,
            let path = collectionView.indexPath(for: cell),
            let id = dataSource.itemIdentifier(for: path),
            case .hosted(let hostedID, _)? = itemsByID[id] else { continue }
      hosted.show(hostedContent[hostedID], parent: self)
    }
  }

  /// Everything the layout reads from a section — not its items, except a chip row's
  /// titles (a filter row places each pill at its measured width).
  /// A filter row's pills are laid out at their measured widths, so a title change
  /// ("Жанр" → "Драма +2") is a layout change.
  private static func chipSignature(_ section: TVPageSection) -> String {
    section.items.map { item in
      if case .chip(let chip) = item { return chip.title } else { return "?" }
    }.joined(separator: "|")
  }

  private static func layoutSignature(_ section: TVPageSection) -> String {
    var signature = "\(section.id)|\(section.kind)|\(section.flow)|\(section.columns)|\(section.caption)|\(section.title != nil)|\(section.rows)|\(section.loadsMore)|\(section.kind == .chip ? chipSignature(section) : "")|\(section.headerActions.map(\.title).joined(separator: ","))"
    // Repeating grid rows take their height from the item count the snapshot
    // already applied. Masthead rest geometry is fixed per style; detail / bio /
    // stats text must not invalidate (that jump stole focus off the first poster).
    if case .masthead(let header) = section.items.first {
      signature += "|\(header.style)|\(header.companyLogoURL == nil ? 0 : 1)"
    }
    if case .hosted(_, let height) = section.items.first {
      signature += "|\(height)"
    }
    // A strip places every cell by hand from what the cards are: a column of specs is as
    // tall as its rows, a pill as wide as its title, a group as wide as its heading.
    if section.kind == .strip {
      signature += "|" + section.groups.map { group in
        let items = group.items.map { item -> String in
          switch item {
          case .info(let card): return card.layoutToken
          case .chip(let chip): return chip.title
          default: return "item"
          }
        }.joined(separator: ",")
        return "\(group.id):\(group.columns):\(group.stacked):\(group.cell.map { "\($0)" } ?? ""):\(group.title ?? ""):\(items)"
      }.joined(separator: ";")
    }
    return signature
  }

  /// The status shows when the page has nothing but chrome: no sections, or only chip
  /// rows. A filter row stays on screen above "No Results" / "Try Again" — a filter or
  /// sort that emptied the page has to be undoable from where it was set.
  ///
  /// An empty grid with a header (the Library's "0 unwatched episodes" and its chips)
  /// is the same hole: `.unavailable` and `.failed` draw over it. The header stays,
  /// because those chips are how the empty page is changed. Status is pinned below that
  /// chrome so the chips are not covered (person filmography offline error).
  private func applyStatus() {
    guard isViewLoaded else { return }
    let onlyChrome = sections.allSatisfy { $0.kind == .chip || $0.kind == .masthead }
    let noGridItems = !sections.contains { section in
      section.kind != .chip && section.kind != .masthead && !section.items.isEmpty
    }
    let showsOverEmptyGrid: Bool = {
      switch status {
      case .unavailable, .failed: return noGridItems
      default: return false
      }
    }()
    let showsStatus = showsOverEmptyGrid || (onlyChrome && status != .content)
    statusView.isHidden = !showsStatus
    collectionView.isHidden = showsStatus && sections.isEmpty
    statusView.apply(status)
    if showsStatus {
      updateStatusPlacementBelowChrome()
      setNeedsFocusUpdate()
    } else {
      statusCenterY.constant = 0
    }
  }

  /// True when a chrome row is on the page but the layout has not produced its
  /// attributes yet — the one case status placement still needs a layout pass.
  private func chromeLayoutAttributesMissing() -> Bool {
    for (index, section) in sections.enumerated()
    where section.kind == .chip || section.kind == .masthead {
      guard !section.items.isEmpty else { continue }
      let last = IndexPath(item: section.items.count - 1, section: index)
      if collectionView.layoutAttributesForItem(at: last) == nil { return true }
    }
    return false
  }

  /// Center the status in the space under masthead + chip rows when those stay visible.
  private func updateStatusPlacementBelowChrome() {
    if chromeLayoutAttributesMissing() {
      collectionView.layoutIfNeeded()
    }
    var chromeBottomInView: CGFloat = view.safeAreaInsets.top
    for (index, section) in sections.enumerated()
    where section.kind == .chip || section.kind == .masthead {
      guard !section.items.isEmpty else { continue }
      let last = IndexPath(item: section.items.count - 1, section: index)
      if let attrs = collectionView.layoutAttributesForItem(at: last) {
        let frame = collectionView.convert(attrs.frame, to: view)
        chromeBottomInView = max(chromeBottomInView, frame.maxY)
      }
      if let header = collectionView.collectionViewLayout.layoutAttributesForSupplementaryView(
        ofKind: UICollectionView.elementKindSectionHeader,
        at: IndexPath(item: 0, section: index)
      ) {
        let frame = collectionView.convert(header.frame, to: view)
        chromeBottomInView = max(chromeBottomInView, frame.maxY)
      }
    }
    let safeMidY = view.safeAreaLayoutGuide.layoutFrame.midY
    let availableTop = chromeBottomInView + 24
    let availableBottom = view.bounds.maxY - view.safeAreaInsets.bottom
    guard availableBottom > availableTop + 80 else {
      statusCenterY.constant = 0
      return
    }
    let targetY = (availableTop + availableBottom) / 2
    statusCenterY.constant = targetY - safeMidY
  }

  // MARK: - Focus

  /// `false` when the page is not the thing focus should land on first — the search
  /// results under the keyboard: preferring the collection there pulled Down from the
  /// tab bar straight into the first poster, past the keyboard, suggestions and scope.
  public var claimsInitialFocus = true

  /// Coming back into the page lands on the card it was left from — what a tab page
  /// wants from the tab bar. Off for search: its filter row lives in the same
  /// collection, and Down from the keyboard jumped past the filters straight to the
  /// last card scrolled to (2026-09-26); there focus should go to what is below.
  public var remembersFocus = true {
    didSet { if isViewLoaded { collectionView.remembersLastFocusedIndexPath = remembersFocusNow } }
  }

  /// `remembersFocus`, except under a hero: there Down from the tab bar lands on the
  /// hero (its focus guide names the button), not on the row card focus last left.
  /// Coming back to the page without the tab bar — out of a pushed page, the player —
  /// still lands on that card: `indexPathForPreferredFocusedView` answers it.
  private var remembersFocusNow: Bool {
    remembersFocus && sections.first?.kind != .hero && sections.first?.kind != .hosted
  }

  public override func loadView() {
    let root = TVPageRootView()
    root.entry = { [weak self] in self?.entryCard }
    view = root
  }

  /// The guide leads into the page only. With no card named it leads to what the page prefers,
  /// so over an empty page, whose own button has the focus, it gave Up that same button.
  public override func didUpdateFocus(in context: UIFocusUpdateContext,
                                      with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    gridEntry.isEnabled = !(context.nextFocusedItem.map { view.contains($0) } ?? false)
  }

  public override var preferredFocusEnvironments: [UIFocusEnvironment] {
    guard claimsInitialFocus else { return super.preferredFocusEnvironments }
    // A retry button is the landing spot. An empty state with no button is not —
    // the header chips (or the sidebar) keep the remote.
    if !statusView.isHidden, statusView.claimsFocus { return [statusView] }
    // While this page already owns focus, do not keep preferring the collection —
    // that trapped Up from the Home hero into a reject instead of the tab bar.
    if ownsFocus { return super.preferredFocusEnvironments }
    if let selectedTitle { return [selectedTitle] }
    if remembersFocus, !wantsTopFocus, let path = handoffPath, path == rememberedIndexPath(),
       let card = collectionView.cellForItem(at: path) {
      return [card]
    }
    return [collectionView]
  }

  private var firstPosterIndexPath: IndexPath? {
    guard let index = sections.firstIndex(where: {
      ($0.kind == .poster || $0.kind == .still) && !$0.isPlaceholder && !$0.items.isEmpty
    }) else { return nil }
    let item = sections[index].items.firstIndex { item in
      if case .placeholder = item { return false }
      return true
    }
    guard let item else { return nil }
    return IndexPath(item: item, section: index)
  }

  // MARK: - Staged Menu back

  /// The cell the engine last reported. `nil` when focus has left the collection
  /// (tab bar, a pushed page).
  var focusedPath: IndexPath? {
    didSet { if focusedPath != oldValue { updateRailVideo() } }
  }
  /// The section whose header has focus: a pill or the title.
  private var focusedPillSection: Int?
  /// One-shot: `indexPathForPreferredFocusedView` answers the top row, then
  /// `didUpdateFocus` clears it. Same shape as `didRequestPosterFocus`.
  private var wantsTopFocus = false
  /// Centred paging (`TVPageBannerChrome.row == .centered`) starts on the middle
  /// title so a neighbour shows on either side. A leading rail does not — it starts
  /// on the first title, like the other sections. After that one answer,
  /// `remembersLastFocusedIndexPath` owns return from the tab bar.
  private var hasPickedInitialBannerFocus = false
  private var hasPickedInitialHeroFocus = false
  /// Pair a Menu `.began` we consumed with its `.ended` / `.cancelled` so the
  /// tab bar does not see a half press. Scoped to this controller's responder
  /// methods — not `UIWindow.sendEvent`.
  private var consumedMenuPress = false
  private var lastPublishedBelowTop = false

  /// True when this collection currently owns focus and that focus is below
  /// the first row. Used to arm `.onExitCommand` only then.
  public var isBelowTopRow: Bool {
    guard returnsToTopOnMenu ?? !isPushed, ownsFocus else { return false }
    guard let top = topSectionIndex else { return false }
    return StagedMenuBack.shouldReturnToTop(
      // A title deep in the page is below the top as its row is.
      focusedSection: focusedPath?.section ?? focusedPillSection,
      focusedItem: focusedPath.flatMap { nestedItemIndex(at: $0) },
      topSection: top,
      firstRowItemCount: topSectionFirstRowItemCount
    )
  }

  /// This page stands on another one of its navigation stack.
  private var isPushed: Bool {
    guard let stack = navigationController else { return false }
    var page: UIViewController = self
    while let parent = page.parent, parent !== stack { page = parent }
    return stack.viewControllers.first !== page
  }

  /// Scrolls and focuses the top row. Returns `true` when the press should be
  /// consumed; `false` passes through to the tab bar.
  @discardableResult
  public func returnToTopRow() -> Bool {
    guard isBelowTopRow, let top = topIndexPath else { return false }
    if let onMenu {
      onMenu()
      return true
    }
    wantsTopFocus = true
    handoffPath = nil
    collectionView.remembersLastFocusedIndexPath = false
    lastPublishedBelowTop = false
    onBelowTopRowChange?(false)
    // The collection holds focus and its delegate names the top row. Not this controller:
    // an ancestor's request wins over the collection's, and where the controller does not
    // claim focus (Search) it falls through to its view, so the engine picked the nearest
    // visible card — one row up per press (2026-10-25). The focus engine scrolls — no
    // hand `contentOffset` settle (banner/hero rule).
    collectionView.setNeedsFocusUpdate()
    collectionView.updateFocusIfNeeded()
    // Caption lit without tile scale: the engine sometimes parks on the collection
    // itself. One async retry (no hand scroll) is enough for the cell to own focus.
    if focusedPath != top || !cellOwnsFocus(at: top) {
      DispatchQueue.main.async { [weak self] in
        guard let self, self.wantsTopFocus || self.focusedPath != top else { return }
        self.wantsTopFocus = true
        self.collectionView.setNeedsFocusUpdate()
        self.collectionView.updateFocusIfNeeded()
      }
    }
    return true
  }

  /// True when the focus leaf is the cell at `path` (not the collection wrapping it).
  private func cellOwnsFocus(at path: IndexPath) -> Bool {
    guard let cell = collectionView.cellForItem(at: path),
          let item = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem
    else { return false }
    return item === cell || cell.contains(item)
  }

  public override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if presses.contains(where: { $0.type == .menu }), returnToTopRow() {
      consumedMenuPress = true
      return
    }
    super.pressesBegan(presses, with: event)
  }

  public override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if consumedMenuPress, presses.contains(where: { $0.type == .menu }) {
      consumedMenuPress = false
      return
    }
    super.pressesEnded(presses, with: event)
  }

  public override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if consumedMenuPress, presses.contains(where: { $0.type == .menu }) {
      consumedMenuPress = false
      return
    }
    super.pressesCancelled(presses, with: event)
  }

  private var ownsFocus: Bool {
    guard let item = UIFocusSystem.focusSystem(for: collectionView)?.focusedItem else { return false }
    // Not a `UIView` test: a SwiftUI button in a hosted section is a focus item only.
    return item === collectionView || collectionView.contains(item)
  }

  /// Where the page starts for the remote: the first card on a page that opens on it, with the
  /// filters above it one Up away; the first thing that takes focus everywhere else.
  private var topSectionIndex: Int? {
    if prefersFirstPosterFocus, !startsWithHeader, let first = firstPosterIndexPath { return first.section }
    return sections.firstIndex { $0.items.contains(where: \.takesFocus) }
  }

  /// The filters lead the page and focus starts on the card under them. The engine scrolls only
  /// as far as that card needs, which left them half under the sidebar's button.
  private var startsWithFilters: Bool {
    prefersFirstPosterFocus && sections.first?.kind == .chip
  }

  /// The card focus enters such a page on: its first, then the one it left. `nil` leaves the
  /// choice to UIKit: the last stop was a filter, or the card is off screen.
  private var entryCard: UICollectionViewCell? {
    guard startsWithFilters, !ownsFocus else { return nil }
    let path = wantsTopFocus ? topIndexPath : didPlacePosterFocus ? rememberedIndexPath() : firstPosterIndexPath
    guard let path, sections.indices.contains(path.section), sections[path.section].kind != .chip,
          let cell = collectionView.cellForItem(at: path),
          cell.frame.intersects(collectionView.bounds) else { return nil }
    return cell
  }

  /// The page stands at its top while focus is here: the hero, or the header and the row right
  /// under it, the filters or a list's first cards.
  private func standsAtTop(_ path: IndexPath?) -> Bool {
    guard let path, let first = sections.first else { return false }
    if first.kind == .hero || first.kind == .hosted { return path.section == 0 }
    guard startsWithHeader || startsWithFilters else { return false }
    let top = topSectionIndex ?? 0
    return path.section < top || (path.section == top && path.item < topSectionFirstRowItemCount)
  }

  private var topIndexPath: IndexPath? {
    guard let section = topSectionIndex else { return nil }
    guard let item = sections[section].items.firstIndex(where: \.takesFocus) else { return nil }
    return IndexPath(item: item, section: section)
  }

  private var topSectionFirstRowItemCount: Int {
    guard let section = topSectionIndex else { return 1 }
    let page = sections[section]
    let loaded = page.items.filter { item in
      if case .placeholder = item { return false }
      return true
    }.count
    return StagedMenuBack.firstRowItemCount(
      flowIsGrid: page.flow == .grid,
      columns: page.columns,
      itemCount: loaded
    )
  }

  private func nestedItemIndex(at path: IndexPath) -> Int? {
    path.item
  }

  private func resolveFocusedPath(from context: UICollectionViewFocusUpdateContext) -> IndexPath? {
    if let path = context.nextFocusedIndexPath { return path }
    var node: UIView? = context.nextFocusedView
    while let view = node {
      if view === collectionView { return nil }
      if let cell = view as? UICollectionViewCell,
         let path = collectionView.indexPath(for: cell) {
        return path
      }
      node = view.superview
    }
    return nil
  }

  private func publishBelowTopIfNeeded() {
    let next = isBelowTopRow
    guard next != lastPublishedBelowTop else { return }
    lastPublishedBelowTop = next
    onBelowTopRowChange?(next)
  }
}

// MARK: - Delegate

extension TVPageCollectionViewController: UICollectionViewDelegate {
  public func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard scrollView === collectionView else { return }
    // Begin on the first move. End on settle (`didEndDecelerating` /
    // `didEndScrollingAnimation` / drag-end without deceleration). Focus-driven
    // moves skip dragging; `noteHomeScroll`'s short idle is the fallback so
    // each remote press is its own interval. No-op unless a recording is on.
    PerfSignpost.noteHomeScroll("scroll")
    updateHeroStageFromScroll()
  }

  public func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                        targetContentOffset: UnsafeMutablePointer<CGPoint>) {
    guard scrollView === collectionView else { return }
    engineScrolledForFocus = true
    continuesFocusScroll = false
    logHeroScroll("willEndDragging target \(targetContentOffset.pointee.y)")
    // Focus is going up into the hero: the engine scrolls only far enough to show the
    // button (the minimal scroll), which can leave the hero part-way up — with Next
    // it did, with Details it happened to reach the top (Sasha, 2026-10-25). The hero
    // is whole only at the top, so its scroll ends there. The engine reports every
    // focus-driven scroll through this delegate method (measured, HERO-SCROLL log);
    // moving its target keeps the engine's one animation, only the end changes.
    if focusHeadsIntoHero {
      targetContentOffset.pointee.y = -scrollView.adjustedContentInset.top
      logHeroScroll("target set to the top")
    }
    targetContentOffset.pointee.y = clearOfTopFade(targetContentOffset.pointee.y)
    focusScrollEnd = focusedCard().map { ($0.id, $0.minY - targetContentOffset.pointee.y) }
  }

  public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
    guard scrollView === collectionView else { return }
    PerfSignpost.endHomeScroll("animation")
    continuesFocusScroll = false
    logHeroScroll("scroll animation ended")
    finishScrollIntoHero()
  }

  /// A row above that is measured for the first time while the page scrolls past it grows,
  /// and the collection moves its offset by as much: the engine's scroll then ends that far
  /// short of the top, with the hero cut (Sasha, 2026-12-25). Asked once the scroll is over,
  /// so it is never a second scroll on top of the engine's.
  private func finishScrollIntoHero() {
    guard focusHeadsIntoHero, standsAtTop(focusedPath) else { return }
    scrollToTopIfNeeded(animated: true)
  }

  public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    guard scrollView === collectionView else { return }
    PerfSignpost.endHomeScroll("decelerate")
    finishScrollIntoHero()
  }

  public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    guard scrollView === collectionView, !decelerate else { return }
    PerfSignpost.endHomeScroll("drag")
  }

  public func scrollViewDidChangeAdjustedContentInset(_ scrollView: UIScrollView) {
    guard scrollView === collectionView else { return }
    logHeroScroll("adjusted inset changed")
    if edgeFade != nil { updateEdgeFade() }
  }

  public func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    guard let id = dataSource.itemIdentifier(for: indexPath),
          let section = sectionsByID[id.section],
          let item = itemsByID[id] else { return }
    if case .placeholder = item { return }
    onSelect?(section, item)
  }

  public func collectionView(_ collectionView: UICollectionView,
                             willDisplay cell: UICollectionViewCell,
                             forItemAt indexPath: IndexPath) {
    if DebugLaunch.layoutDebug { cell.contentView.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.25) }
    guard sections.indices.contains(indexPath.section) else { return }
    let section = sections[indexPath.section]
    // Down from the tab bar goes past the filters. Once inside, Up reaches them. A page of cards
    // alone needs the guide too: the nearest card is the one under the tab, in mid-row.
    if prefersFirstPosterFocus, indexPath == firstPosterIndexPath,
       sections.first?.kind == .chip || (indexPath.section == 0 && section.headerActions.isEmpty) {
      gridEntry.preferredFocusEnvironments = [cell]
      gridEntry.isEnabled = !ownsFocus
    }
    if indexPath.section >= sections.count - Self.sectionsNearBottom { onNearBottom?() }
    // A chip row or the banner has no pages, and skeleton tiles are not data.
    guard section.kind != .chip, section.kind != .masthead, section.kind != .banner,
          section.kind != .hero, section.kind != .strip, section.kind != .infoCard,
          !section.isPlaceholder else { return }
    let loaded = section.loadedCount
    guard indexPath.item >= loaded - 1 else { return }
    // Once per length: re-displaying the same last card (a snapshot rebuild, a relayout)
    // asks for nothing. The next ask needs the section to have grown, or its end to
    // have gone off screen and come back — see `didEndDisplaying`. Before this, every
    // rebuild of a short section asked for another page: a one-letter filter over the
    // search listing ran it to page 44 in a couple of seconds (2026-09-27).
    guard nearEndReported[section.id] != loaded else { return }
    nearEndReported[section.id] = loaded
    onNearEnd?(section)
  }

  public func collectionView(_ collectionView: UICollectionView,
                             didEndDisplaying cell: UICollectionViewCell,
                             forItemAt indexPath: IndexPath) {
    if gridEntry.preferredFocusEnvironments.first === cell {
      gridEntry.preferredFocusEnvironments = []
    }
    guard sections.indices.contains(indexPath.section) else { return }
    let section = sections[indexPath.section]
    guard indexPath.item >= section.loadedCount - 1 else { return }
    // The end scrolled away; coming back to it may ask again (a failed page retries).
    nearEndReported[section.id] = nil
  }

  public func collectionView(_ collectionView: UICollectionView, canFocusItemAt indexPath: IndexPath) -> Bool {
    // Skeleton tiles are not destinations. An empty grid keeps its escape on the sort chip.
    guard let id = dataSource.itemIdentifier(for: indexPath), let item = itemsByID[id] else { return false }
    // Another list, focus still outside it: the only way in is its first card. Focus
    // re-entering through a SwiftUI `focusSection` (Right from the Library sidebar, Down
    // from the tab bar) goes to the item that section remembers, without asking
    // `indexPathForPreferredFocusedView` — after a list swap a cell of the old list,
    // reused deep in the new one (focus landed on the old row and scrolled the page and
    // the tab bar away), or gone, and then the engine focused the collection view itself.
    if wantsTopFocus, let top = topIndexPath, indexPath != top, !ownsFocus { return false }
    switch item {
    // The hero's buttons take focus, not its cell.
    case .placeholder, .groupTitle, .hero, .hosted: return false
    // Nor the header: its buttons do. Only while the page has nothing else to hold focus (a list
    // without filters on its way, or empty) does the header hold it, unseen, so Menu still leads out.
    case .masthead: return topIndexPath == nil
    default: return true
    }
  }

  public func indexPathForPreferredFocusedView(in collectionView: UICollectionView) -> IndexPath? {
    if let handoffPath { return handoffPath }
    if wantsTopFocus { return topIndexPath }
    if prefersFirstPosterFocus {
      if didPlacePosterFocus, remembersFocus, let path = rememberedIndexPath() { return path }
      return firstPosterIndexPath
    }
    // A page that opens with focus in it (no tab bar above) starts on the hero — the
    // cell names the button. Once: after that the engine's own geometry decides.
    if sections.first?.kind == .hero || sections.first?.kind == .hosted || startsWithHeader,
       focusedPath == nil, !hasPickedInitialHeroFocus {
      hasPickedInitialHeroFocus = true
      // Under a header: the first filter, the order (Sasha, 2026-12-25).
      return startsWithHeader ? topIndexPath : IndexPath(item: 0, section: 0)
    }
    // The page asked for focus again — back out of a page or the player over it, when
    // UIKit has no view of its own to restore (the trailer's player took the window's
    // focus): the card focus last left, not the hero at the top (Sasha, 2026-10-23).
    if sections.first?.kind == .hero || sections.first?.kind == .hosted {
      if let path = rememberedIndexPath() { return path }
      guard let last = lastFocusedPath, sections.indices.contains(last.section),
            dataSource.itemIdentifier(for: last) != nil else { return IndexPath(item: 0, section: 0) }
      return last
    }
    // Centred paging only, and only once: answering the middle on every move pins
    // focus and the row stops paging. A leading rail returns nil and starts on its
    // first title. Coming back from the tab bar must not reset to the middle either.
    guard TVPageBannerChrome.current.row == .centered,
          !hasPickedInitialBannerFocus, focusedPath == nil,
          let first = sections.first, first.kind == .banner, !first.items.isEmpty else { return nil }
    hasPickedInitialBannerFocus = true
    return IndexPath(item: (first.items.count - 1) / 2, section: 0)
  }

  public func collectionView(_ collectionView: UICollectionView,
                             didUpdateFocusIn context: UICollectionViewFocusUpdateContext,
                             with coordinator: UIFocusAnimationCoordinator) {
    // Out of the page into the tab bar: the bar follows this scroll view and is whole
    // only at its top. The engine scrolls only as far as the cell it leaves needed, so a
    // page left short of the top — an interrupted focus scroll, a list swapped under it —
    // kept the bar cut off at the top edge while it had focus (Sasha, 2026-11-17).
    if let bar = tabBarController?.tabBar, let next = context.nextFocusedView,
       next.isDescendant(of: bar), context.previouslyFocusedView?.isDescendant(of: collectionView) == true {
      coordinator.addCoordinatedAnimations({ [weak self] in self?.scrollToTopIfNeeded(animated: false) })
    }
    let previousSection = context.previouslyFocusedIndexPath?.section ?? menuHeldSection
    let resolved = resolveFocusedPath(from: context)
    settleCardFocus(resolved.flatMap { dataSource.itemIdentifier(for: $0) })
    if prefersFirstPosterFocus, !didPlacePosterFocus, firstPosterIndexPath != nil, resolved != nil,
       context.previouslyFocusedView?.isDescendant(of: collectionView) != true {
      if context.previouslyFocusedView == nil, context.focusHeading.isEmpty {
        // The page opened and the engine took the masthead: ask for the first card.
        DispatchQueue.main.async { [weak self] in self?.focusFirstPosterIfNeeded() }
      } else {
        // The remote came in from outside; where it landed stands.
        didPlacePosterFocus = true
        collectionView.remembersLastFocusedIndexPath = remembersFocusNow
      }
    }
    if context.nextFocusedView?.isDescendant(of: collectionView) == true || !context.focusHeading.isEmpty {
      selectedTitleID = nil
    }
    focusedPath = resolved
    if let resolved {
      lastFocusedPath = resolved
      lastFocusedItemID = dataSource.itemIdentifier(for: resolved)
    } else {
      parkReturnFocus(leaving: true)
    }
    focusedPillSection = resolved == nil ? pillSection(of: context.nextFocusedView) : nil
    updateHeaderFocusGuides()
    let nextSection = resolved?.section ?? context.nextFocusedIndexPath?.section
    focusedSectionIndex = nextSection
    if wantsTopFocus, context.nextFocusedView != nil {
      wantsTopFocus = false
      collectionView.remembersLastFocusedIndexPath = remembersFocusNow
    }
    if handoffPath != nil, context.nextFocusedView != nil {
      handoffPath = nil
      collectionView.remembersLastFocusedIndexPath = remembersFocusNow
    }
    publishBelowTopIfNeeded()
    if sections.first?.kind == .hero || sections.first?.kind == .hosted || startsWithHeader || startsWithFilters,
       let next = context.nextFocusedView, next.isDescendant(of: collectionView) {
      let section = resolved?.section
      engineScrolledForFocus = false
      focusHeadsIntoHero = standsAtTop(resolved)
      logHeroScroll("focus \(previousSection.map(String.init) ?? "-")->\(section.map(String.init) ?? "-")")
      coordinator.addCoordinatedAnimations(nil) { [weak self] in
        guard let self, self.standsAtTop(resolved),
              self.standsAtTop(self.focusedPath) else { return }
        self.logHeroScroll("focus animation done")
        // The one scroll the page asks for itself (AGENTS.md; Plozz's `onFocusGained`):
        // back to the top when a hero button takes focus. Only when the engine did not
        // move the page — with the hero's buttons already on screen it has no reason to;
        // when it does move, it goes to the top on its own. Never a second scroll on top
        // of the engine's: that was the jolt (2026-10-24).
        let top = -self.collectionView.adjustedContentInset.top
        guard !self.engineScrolledForFocus, self.collectionView.contentOffset.y > top + 1 else { return }
        self.logHeroScroll("to the top")
        self.collectionView.setContentOffset(CGPoint(x: self.collectionView.contentOffset.x, y: top), animated: true)
      }
    }
    // The last thing focus can reach, with words under it (the Information column's box
    // office) that no focus move can ever bring on screen: the host scrolls to its end
    // (Sasha, 2026-12-16: «не проскроллить к боксофису»).
    if let onReachesLastFocusTarget, let resolved,
       !((sections.first?.kind == .hero || sections.first?.kind == .hosted) && resolved.section == 0),
       let next = context.nextFocusedView, next.isDescendant(of: collectionView),
       context.previouslyFocusedView?.isDescendant(of: collectionView) == true,
       !context.focusHeading.contains(.up), isLastFocusTarget(resolved) {
      // After the engine's own scroll to the card, never on top of it.
      coordinator.addCoordinatedAnimations(nil) { [weak self] in
        guard let self, self.focusedPath == resolved else { return }
        onReachesLastFocusTarget()
        let bottom = self.collectionView.contentSize.height - self.collectionView.bounds.height
          + self.collectionView.adjustedContentInset.bottom
        let top = -self.collectionView.adjustedContentInset.top
        let y = max(bottom, top)
        guard self.collectionView.contentOffset.y < y - 1 else { return }
        self.collectionView.setContentOffset(CGPoint(x: 0, y: y), animated: true)
      }
    }
    if prefersFirstPosterFocus, !didPlacePosterFocus,
       let nextSection,
       sections.indices.contains(nextSection),
       sections[nextSection].kind == .poster || sections[nextSection].kind == .still,
       !sections[nextSection].isPlaceholder {
      didPlacePosterFocus = true
      collectionView.remembersLastFocusedIndexPath = remembersFocusNow
    }
    // Focus going to a card's context menu: the card stays drawn focused under the menu
    // (`TVUIKitContextMenuBuilder.highlightPreview`), so its row's title stays out of its way.
    let menuOverRow = nextSection == nil && TVUIKitContextMenuBuilder.hasLiftedCard(in: collectionView)
    menuHeldSection = menuOverRow ? previousSection : nil
    coordinator.addCoordinatedAnimations({ [weak self] in
      guard let self, !menuOverRow else { return }
      if let previousSection, previousSection != nextSection,
         let header = self.header(at: previousSection) as? TVPageHeaderView {
        TVShelfTitle.move(header.titles, to: .identity)
      }
      if let nextSection, let header = self.header(at: nextSection) as? TVPageHeaderView {
        TVShelfTitle.move(header.titles, to: resolved.map { self.headerDodge(for: $0) } ?? .identity)
      }
      // A strip's titles are cells, one per group: the group holding focus lifts its own.
      if let previous = context.previouslyFocusedIndexPath, previous.section != resolved?.section {
        self.stripTitleCells(over: previous).forEach { TVShelfTitle.move($0, to: .identity) }
      }
      if let resolved {
        let dodge = self.stripTitleDodge()
        self.stripTitleCells(over: resolved).forEach { TVShelfTitle.move($0, to: dodge) }
      }
    }, completion: { [weak self] in
      self?.resetStrandedFocusAppearance()
    })

    guard FocusLog.isEnabled else { return }
    let name: (IndexPath?) -> String? = { [weak self] path in
      guard let self, let path, let id = self.dataSource.itemIdentifier(for: path) else { return nil }
      return self.itemsByID[id]?.card?.title ?? id.item
    }
    let sectionName = context.nextFocusedIndexPath.flatMap { path -> String? in
      sections.indices.contains(path.section) ? sections[path.section].id : nil
    } ?? "page"
    FocusLog.engine(section: sectionName,
                    from: name(context.previouslyFocusedIndexPath),
                    to: name(context.nextFocusedIndexPath))
  }

  /// A long press on a card of a hosted rail (episodes, trailers): two collections, one inside the
  /// other, each with a context menu interaction of its own, and UIKit does not say which is asked.
  /// Mostly the rail; when it was the page, its nil ended the press and no menu opened (4 of 24
  /// presses, tvOS 27.3, 2026-12-27). So the page passes the whole menu on to the rail.
  private func hostedMenuConfiguration(in page: UICollectionView,
                                       at indexPath: IndexPath) -> UIContextMenuConfiguration? {
    guard let hosted = page.cellForItem(at: indexPath),
          let card = HostedMenuCard(focused: PosterContextMenuLog.focusedView(in: page), in: hosted),
          let rail = card.rail, let cell = rail.cellForItem(at: card.path),
          let configuration = rail.delegate?.collectionView?(
            rail, contextMenuConfigurationForItemsAt: [card.path], point: cell.center) ?? nil
    else { return nil }
    PosterContextMenuLog.log("collection menu → hosted rail's card at \(card.path.section):\(card.path.item)")
    hostedMenuCard = card
    return configuration
  }

  // tvOS routes long-press-Select to the focused view's responder chain; the
  // collection's own delegate hook is the one UIKit wires to the focus engine, and
  // only the `…ForItemsAt indexPaths:` variant exists on tvOS.
  //
  // Stills and vertical posters both focus the *cell* (poster lockup subtree is
  // non-interactive). UIKit then fills `indexPaths`. One menu path: this collection
  // delegate — the cell does not install a second `UIContextMenuInteraction`.
  public func collectionView(_ collectionView: UICollectionView,
                             contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                             point: CGPoint) -> UIContextMenuConfiguration? {
    PosterContextMenuLog.log(
      "collection request indexPaths=\(indexPaths.map { "\($0.section):\($0.item)" }) point=\(Int(point.x)),\(Int(point.y)) focused=\(PosterContextMenuLog.focusedChainDescription(startingFrom: PosterContextMenuLog.focusedView(in: collectionView)))"
    )
    guard let indexPath = TVUIKitContextMenuIndexPath.resolve(
            in: collectionView, indexPaths: indexPaths, point: point) else {
      PosterContextMenuLog.log("collection menu → nil (no indexPath)")
      return nil
    }
    guard let id = dataSource.itemIdentifier(for: indexPath) else {
      PosterContextMenuLog.log("collection menu → nil (no item id at \(indexPath.section):\(indexPath.item))")
      return nil
    }
    hostedMenuCard = nil
    if case .hosted? = itemsByID[id] { return hostedMenuConfiguration(in: collectionView, at: indexPath) }
    if case .media(let item)? = itemsByID[id] {
      let entries = mediaMenuProvider?(item.id) ?? []
      guard !entries.isEmpty else { return nil }
      return TVUIKitContextMenuBuilder.configuration(identifier: indexPath as NSIndexPath, entries: entries)
    }
    if case .tile(let tile)? = itemsByID[id] {
      let entries = tileMenuProvider?(tile.id) ?? []
      guard !entries.isEmpty else { return nil }
      return TVUIKitContextMenuBuilder.configuration(identifier: indexPath as NSIndexPath, entries: entries)
    }
    guard let card = itemsByID[id]?.card else {
      PosterContextMenuLog.log("collection menu → nil (no card for \(id.item) section=\(id.section))")
      return nil
    }
    let entries = contextMenuProvider?(card) ?? []
    PosterContextMenuLog.log(
      "collection resolved \(indexPath.section):\(indexPath.item) title=\(card.title) id=\(card.id) entries=\(entries.count)"
    )
    guard !entries.isEmpty else {
      PosterContextMenuLog.log("collection menu → nil (empty entries)")
      return nil
    }
    PosterContextMenuLog.log("collection menu → UIContextMenuConfiguration")
    return TVUIKitContextMenuBuilder.configuration(
      identifier: indexPath as NSIndexPath,
      entries: entries
    )
  }

  public func collectionView(_ collectionView: UICollectionView,
                             contextMenuConfiguration configuration: UIContextMenuConfiguration,
                             highlightPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
    if let card = hostedMenuCard, let rail = card.rail {
      return rail.delegate?.collectionView?(rail, contextMenuConfiguration: configuration,
                                            highlightPreviewForItemAt: card.path) ?? card.preview
    }
    return TVUIKitContextMenuBuilder.highlightPreview(in: collectionView, at: indexPath)
  }

  public func collectionView(_ collectionView: UICollectionView,
                             contextMenuConfiguration configuration: UIContextMenuConfiguration,
                             dismissalPreviewForItemAt indexPath: IndexPath) -> UITargetedPreview? {
    if let card = hostedMenuCard, let rail = card.rail {
      return rail.delegate?.collectionView?(rail, contextMenuConfiguration: configuration,
                                            dismissalPreviewForItemAt: card.path) ?? card.preview
    }
    return TVUIKitContextMenuBuilder.dismissalPreview(in: collectionView, at: indexPath)
  }

  public func collectionView(
    _ collectionView: UICollectionView,
    willEndContextMenuInteraction configuration: UIContextMenuConfiguration,
    animator: (any UIContextMenuInteractionAnimating)?
  ) {
    if let card = hostedMenuCard {
      hostedMenuCard = nil
      if let rail = card.rail {
        rail.delegate?.collectionView?(rail, willEndContextMenuInteraction: configuration, animator: animator)
        return
      }
    }
    TVContextMenuHandoff.menuWillEnd(animator: animator, in: collectionView)
    let reset: () -> Void = { [weak self] in self?.resetStrandedFocusAppearance() }
    if let animator {
      animator.addCompletion(reset)
    } else {
      reset()
    }
  }
}

/// A focused card of a collection inside a page's hosted cell.
@MainActor
private struct HostedMenuCard {
  weak var rail: UICollectionView?
  let path: IndexPath

  init?(focused: UIView?, in hosted: UIView) {
    var cell: UICollectionViewCell?
    var view = focused
    while let current = view, current !== hosted {
      if let rail = current as? UICollectionView {
        guard let path = cell.flatMap(rail.indexPath(for:)), current.isDescendant(of: hosted) else { return nil }
        self.rail = rail
        self.path = path
        return
      }
      if cell == nil { cell = current as? UICollectionViewCell }
      view = current.superview
    }
    return nil
  }

  /// What the rail itself would lift: a nil from the page's delegate lifts the whole section.
  var preview: UITargetedPreview? {
    guard let cell = rail?.cellForItem(at: path), cell.window != nil else { return nil }
    return UITargetedPreview(view: cell)
  }
}

// MARK: - Prefetch

extension TVPageCollectionViewController: UICollectionViewDataSourcePrefetching {
  private func artworkURL(at indexPath: IndexPath) -> URL? {
    guard sections.indices.contains(indexPath.section) else { return nil }
    let section = sections[indexPath.section]
    guard section.items.indices.contains(indexPath.item) else { return nil }
    switch section.items[indexPath.item] {
    case .card(let card):
      let string = section.kind == .still
        ? (card.landscapeArtworkURL ?? card.backdropURL ?? card.posterURL)
        : card.coverURL
      return URL(string: string)
    case .person(let person):
      return person.characterArt ?? person.photoURL
    case .feature(let feature):
      return feature.backdropCandidates.first
    case .masthead(let header):
      return header.portraits.first?.url
    case .info(.gallery(let gallery)):
      return gallery.images.first
    case .media(let item):
      return item.imageURL
    case .chip, .tile, .placeholder, .info, .groupTitle, .hero, .hosted:
      return nil
    }
  }

  public func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
    TVUIKitRemoteImage.prefetch(indexPaths.map(artworkURL(at:)))
  }

  public func collectionView(_ collectionView: UICollectionView,
                             cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
    TVUIKitRemoteImage.cancelPrefetch(indexPaths.map(artworkURL(at:)))
  }
}

// MARK: - Loading footer

/// Under a grid with more pages coming: the system spinner, centred. The skeleton row
/// above it already says what is loading, so it carries no label.
@MainActor
final class TVPageLoadingFooterView: UICollectionReusableView {
  private let spinner = UIActivityIndicatorView(style: .large)

  override init(frame: CGRect) {
    super.init(frame: frame)
    spinner.translatesAutoresizingMaskIntoConstraints = false
    addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: centerYAnchor)
    ])
    spinner.startAnimating()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    spinner.startAnimating()
  }
}

// MARK: - Status

/// "What are we waiting for", or "it failed, try again". The activity indicator always
/// carries a contextual label (HIG: never a bare spinner), and the failure state is a
/// focusable control — a page with nothing focusable is a dead end on a remote.
@MainActor
final class TVPageStatusView: UIView {
  var onRetry: (() -> Void)?
  /// An empty state's pull-down row was picked.
  var onOption: ((String) -> Void)?
  /// Owns the hosted `UnavailableView`. Set before the first `apply`.
  weak var hostParent: UIViewController?

  /// True when the status should own the remote — retry, or a loading spinner with
  /// nothing else on the page to land on.
  var claimsFocus: Bool { loadingClaimsFocus || !retryButton.isHidden }

  private var loadingClaimsFocus = false

  private let spinner = UIActivityIndicatorView(style: .large)
  private let label = UILabel()
  private let retryButton = UIButton(configuration: .gray())
  private var restingFill: TVRestingFill?
  private let stack = UIStackView()
  private var unavailableHost: UIHostingController<UnavailableView>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = .preferredFont(forTextStyle: .headline)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.textAlignment = .center
    label.numberOfLines = 2
    retryButton.configuration?.cornerStyle = .capsule
    restingFill = TVRestingFill(retryButton)
    retryButton.addAction(UIAction { [weak self] _ in self?.onRetry?() }, for: .primaryActionTriggered)

    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 24
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(spinner)
    stack.addArrangedSubview(label)
    stack.addArrangedSubview(retryButton)
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthAnchor.constraint(lessThanOrEqualToConstant: 900)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func apply(_ status: TVPageStatus) {
    unavailableHost?.view.isHidden = true
    setMenu([])
    switch status {
    case .content:
      loadingClaimsFocus = false
      spinner.stopAnimating()
      label.text = nil
      retryButton.isHidden = true
    case .loading(let text):
      loadingClaimsFocus = true
      spinner.startAnimating()
      label.text = text
      retryButton.isHidden = true
    case .failed(let message, let retryTitle):
      loadingClaimsFocus = false
      spinner.stopAnimating()
      label.text = message
      retryButton.configuration?.title = retryTitle
      retryButton.isHidden = false
    case .message(let text):
      loadingClaimsFocus = false
      spinner.stopAnimating()
      label.text = text
      retryButton.isHidden = true
    case .unavailable(let title, let symbol, let message, let actionTitle, let options):
      loadingClaimsFocus = false
      spinner.stopAnimating()
      label.text = nil
      retryButton.configuration?.title = actionTitle
      retryButton.isHidden = actionTitle == nil
      setMenu(options)
      showUnavailable(title: title, systemImage: symbol, message: message)
    }
  }

  /// Options make the button a pull-down (as a page chip is); none, a plain button.
  private func setMenu(_ options: [TVPageStatusOption]) {
    guard !options.isEmpty else {
      retryButton.menu = nil
      retryButton.showsMenuAsPrimaryAction = false
      return
    }
    retryButton.menu = UIMenu(children: options.map { option in
      UIAction(title: option.title, image: option.systemImage.flatMap { UIImage(systemName: $0) }) { [weak self] _ in
        self?.onOption?(option.id)
      }
    })
    retryButton.showsMenuAsPrimaryAction = true
  }

  /// `title` is a catalog key. `message` is already localized — `UnavailableView`
  /// prints it as written.
  private func showUnavailable(title: String, systemImage: String, message: String) {
    let root = UnavailableView(title: LocalizedStringKey(stringLiteral: title),
                               systemImage: systemImage,
                               message: message)
    if let unavailableHost {
      unavailableHost.rootView = root
      unavailableHost.view.isHidden = false
      return
    }
    let host = UIHostingController(rootView: root)
    host.view.backgroundColor = .clear
    host.safeAreaRegions = []
    host.sizingOptions = .intrinsicContentSize
    // No control here. Leaving the host in the focus search put the remote on the
    // empty state and off the header chips.
    host.view.isUserInteractionEnabled = false
    host.view.translatesAutoresizingMaskIntoConstraints = false
    if let hostParent {
      hostParent.addChild(host)
    }
    // Above the button: an empty state's action sits under its text.
    stack.insertArrangedSubview(host.view, at: stack.arrangedSubviews.firstIndex(of: retryButton) ?? stack.arrangedSubviews.count)
    host.view.widthAnchor.constraint(equalToConstant: 840).isActive = true
    host.didMove(toParent: hostParent)
    unavailableHost = host
  }

  /// Only the spinner's own stand-in: with a button the view is the button's container,
  /// not a focus target. A focusable container around it sits above the button, so Up
  /// from the button found the container, which resolved back to the button — Up never
  /// reached the tab bar (empty TV page, «Добавить плейлист»; measured tvOS 27.3).
  override var canBecomeFocused: Bool { loadingClaimsFocus && retryButton.isHidden }

  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    if !retryButton.isHidden { return [retryButton] }
    if loadingClaimsFocus { return [self] }
    return []
  }
}

/// Out of the open sidebar SwiftUI asks the page's view where to go, not its controller, and
/// with no answer took the first thing on screen: the filters (focus log, tvOS 26.5).
private final class TVPageRootView: UIView {
  var entry: (() -> UIView?)?

  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    if let card = entry?() { return [card] }
    return super.preferredFocusEnvironments
  }
}

/// The page's collection. One correction to what the system asks of it: on tvOS 26.x,
/// focus coming back to the search field or keyboard (`_UISearchControllerATVSearchBarAnimator
/// didFocusSearchBarForController:`) scrolls the results to `-safeAreaInsets.top`, leaving
/// out the content inset — and Search's collection carries 157 pt of it, the window
/// extension (`extendToWindow`). The tab bar and the field follow this offset, so the bar
/// stayed hidden above the screen with the field pinned under the top edge, and Up then
/// focused a bar that was not there (measured, 26.5; 27.2 asks for the adjusted top).
/// That target means "the top", so it lands at the real top. Within a point: the animator
/// rounds its target, and asked for -241.5 against a 242 pt safe area (measured, 26.5,
/// 2026-10-25), half a point outside the exact match this first checked.
final class TVPageCollectionView: UICollectionView {
  // When a list changes, only its descendants are valid focus destinations.
  override var canBecomeFocused: Bool { false }

  override func setContentOffset(_ contentOffset: CGPoint, animated: Bool) {
    var target = contentOffset
    if contentInset.top > 0.5, abs(target.y + safeAreaInsets.top) <= 1 {
      target.y = -adjustedContentInset.top
    }
    // The same animator, beside a grid keyboard that never leaves: the field and the bar
    // stand still there, so going Left to the keys has no reason to lose the viewer's row
    // (Sasha, 2026-12-26).
    if abs(target.y + adjustedContentInset.top) <= 1, contentOffset.y > target.y + 1, keepsPlace?() == true { return }
    super.setContentOffset(target, animated: animated)
  }

  /// Asked when something outside sends the page to its top: true leaves it where it is.
  var keepsPlace: (() -> Bool)?

  /// The page's own way to the top, past `keepsPlace`.
  func jumpToTop() {
    super.setContentOffset(CGPoint(x: 0, y: -adjustedContentInset.top), animated: false)
  }

  /// Search only: chrome that grows over a page standing at its top takes the page down with
  /// it. The scope bar arrives with the first query, after the results are laid out, and the
  /// system leaves the offset where it was — the first row stayed cut off under the bar
  /// (grid keyboard, measured 26.5 and 27.3, 2026-12-23).
  var staysAtTopUnderGrowingChrome = false

  /// After every layout pass: the cells are the current list's.
  var onLayout: (() -> Void)?

  /// The same, told where the page stood before the pass.
  var onContentLaidOut: ((_ offsetBefore: CGFloat) -> Void)?

  override func layoutSubviews() {
    let offset = contentOffset.y
    super.layoutSubviews()
    onContentLaidOut?(offset)
    onLayout?()
  }

  /// This view's own safe area moved.
  var onSafeAreaChange: (() -> Void)?

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    onSafeAreaChange?()
  }

  private var lastAdjustedTop: CGFloat = 0

  override func adjustedContentInsetDidChange() {
    super.adjustedContentInsetDidChange()
    let top = adjustedContentInset.top
    let old = lastAdjustedTop
    lastAdjustedTop = top
    guard staysAtTopUnderGrowingChrome, top > old + 0.5, abs(contentOffset.y + old) <= 1 else { return }
    super.setContentOffset(CGPoint(x: contentOffset.x, y: -top), animated: false)
  }
}

/// The mask of a page beside the grid keyboard: one stretched image, clear at the leading,
/// top and trailing edges, solid inside. One layer, moved and never redrawn on scroll.
@MainActor
enum PaneEdgeFade {
  static let leading: CGFloat = 44
  static let trailing: CGFloat = 60
  /// From the line under the suggestion row (368) to the first row (398.5).
  static let top: CGFloat = 30
  /// The fade starts this far before the pane, short of the keys (78 pt away).
  static let leadingReach: CGFloat = 56

  static func makeLayer() -> CALayer {
    let layer = CALayer()
    layer.contents = image
    layer.contentsScale = 1
    let size = CGSize(width: leading + trailing + 1, height: top + 1)
    layer.contentsCenter = CGRect(x: leading / size.width, y: top / size.height,
                                  width: 1 / size.width, height: 1 / size.height)
    return layer
  }

  private static let image: CGImage? = {
    let width = Int(leading + trailing) + 1, height = Int(top) + 1
    func ease(_ distance: Int, _ length: CGFloat) -> Double {
      let t = min(max((Double(distance) + 0.5) / Double(length), 0), 1)
      return t * t * (3 - 2 * t)
    }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let alpha = ease(x, leading) * ease(width - 1 - x, trailing) * ease(y, top)
        // Black, premultiplied: only the alpha is not zero.
        pixels[(y * width + x) * 4 + 3] = UInt8((alpha * 255).rounded())
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                   bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
  }()
}
#endif
