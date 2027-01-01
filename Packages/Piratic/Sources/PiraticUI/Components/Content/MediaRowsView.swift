//
//  MediaRowsView.swift
//
//

import Foundation
import SwiftUI
import PiraticLogging
import PiraticMetadata

/// One titled, horizontally scrolling row of cards.
public struct MediaRow: Identifiable, Equatable {
  /// What stands in the row in place of titles: ways into other parts of the app.
  public enum Places: Equatable {
    /// A line of capsules, each opening a page.
    case capsules([MediaCapsuleRow.Capsule])
    /// Drawn by the page that made the row (`MediaRowsView.placesProvider`).
    case drawnByPage
  }

  public let id: String
  public let title: String
  /// Before the title of a row that is a service's.
  public let mark: ServiceMark?
  /// Sits beside the title in secondary type — how many items the row stands for.
  public let count: String?
  public private(set) var cards: [MediaCard]
  /// Where the title leads: the same content as a full screen. Nil leaves the title
  /// as plain text, for rows that have no page of their own.
  public let destination: (any Hashable)?
  /// A "see all" that is not a push. Set this *or* `destination`, never both.
  public let onOpen: (() -> Void)?
  /// The row's header before its cards: a page that knows its shelves draws them at
  /// once, skeleton tiles under each title, instead of an empty page under the hero
  /// (Sasha, 2026-12-04).
  public private(set) var isPlaceholder: Bool
  /// The skeleton tiles are of wide stills, not of posters.
  public let isWide: Bool
  /// Nil: a row of titles (`cards`).
  public let places: Places?

  /// Closures are rebuilt every assemble; identity is the row's cards and title.
  public static func == (lhs: MediaRow, rhs: MediaRow) -> Bool {
    lhs.id == rhs.id
      && lhs.title == rhs.title
      && lhs.mark == rhs.mark
      && lhs.count == rhs.count
      && lhs.cards == rhs.cards
      && lhs.isPlaceholder == rhs.isPlaceholder
      && lhs.isWide == rhs.isWide
      && lhs.places == rhs.places
  }

  public init(id: String,
              title: String,
              mark: ServiceMark? = nil,
              count: String? = nil,
              cards: [MediaCard],
              destination: (any Hashable)? = nil,
              onOpen: (() -> Void)? = nil,
              isPlaceholder: Bool = false,
              isWide: Bool = false,
              places: Places? = nil) {
    self.isPlaceholder = isPlaceholder
    self.isWide = isWide
    self.places = places
    self.id = id
    self.title = title
    self.mark = mark
    self.count = count
    self.cards = cards
    self.destination = destination
    self.onOpen = onOpen
  }

  /// The same row with a "see all" that runs `action`. Lets a view attach navigation to
  /// a row a store built — the store has no business knowing about tabs.
  public func opening(_ action: @escaping () -> Void) -> MediaRow {
    MediaRow(id: id, title: title, mark: mark, count: count, cards: cards,
             destination: destination, onOpen: action, isPlaceholder: isPlaceholder, isWide: isWide, places: places)
  }

  /// The same row with other cards: a page more of them, or without the repeated ones.
  public func holding(_ cards: [MediaCard]) -> MediaRow {
    var row = self
    row.cards = cards
    return row
  }

  /// The same row while its page is still being put together: drawn as it is, not counted as
  /// loaded.
  public func awaited() -> MediaRow {
    var row = self
    row.isPlaceholder = true
    return row
  }
}

/// Capsules among the shelves, each opening a page: «Все», then the genres.
public struct MediaCapsuleRow {
  public struct Capsule: Identifiable, Equatable {
    public static func == (lhs: Capsule, rhs: Capsule) -> Bool {
      lhs.id == rhs.id && lhs.title == rhs.title
    }

    public let id: String
    public let title: String
    /// A colour picture before the name, drawn as tall as a line of it. Nil: the name
    /// alone (a tag's begins with its emoji).
    public let image: Image?
    public let destination: any Hashable

    public init(id: String, title: String, image: Image?, destination: any Hashable) {
      self.id = id
      self.title = title
      self.image = image
      self.destination = destination
    }
  }

  public let capsules: [Capsule]
  /// The row it stands under; first on the page while that row is not there.
  public let afterRow: String

  public init(capsules: [Capsule], afterRow: String) {
    self.capsules = capsules
    self.afterRow = afterRow
  }
}

#if !os(tvOS)
/// `MediaCapsuleRow` as the App Store's row of categories: white capsules, each with a
/// colour picture and as wide as its name (Sasha, 2026-12-26). In two lines that scroll as
/// one, three on a wide page when there are many: one line of such small things went
/// unnoticed (Sasha, 2026-12-27).
private struct MediaCapsuleShelf: View {
  let row: MediaCapsuleRow
  let inset: CGFloat

  var body: some View {
    BlockRail(inset: inset, spacing: 10, isCapsules: true) {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(lines) { line in
          HStack(spacing: 10) {
            ForEach(line.capsules) { MediaCapsuleLink(capsule: $0) }
          }
        }
      }
    }
  }

  private struct Line: Identifiable {
    let id: Int
    var capsules: [MediaCapsuleRow.Capsule] = []
    /// About how wide it is, in letters.
    var length = 0
  }

  private var lineCount: Int {
    if row.capsules.count < 10 { return 1 }
#if os(macOS)
    return row.capsules.count < 24 ? 2 : 3
#else
    return 2
#endif
  }

  /// Each next capsule goes to the shortest line, so the lines end about together and the
  /// first ones stay at the page's margin.
  private var lines: [Line] {
    var lines = (0..<lineCount).map { Line(id: $0) }
    for capsule in row.capsules {
      let shortest = lines.indices.min { lines[$0].length < lines[$1].length } ?? 0
      lines[shortest].capsules.append(capsule)
      // The picture, the sides and the gap are about seven letters.
      lines[shortest].length += capsule.title.count + (capsule.image == nil ? 4 : 7)
    }
    return lines
  }
}

/// One capsule, in the row or in the lines of a page that shows them all; the shadow at rest
/// is thrown by what holds them (`capsuleShadow`). A plain raised surface, not glass: glass
/// capsules read as filter toggles, these are links (Sasha, 2026-12-26).
///
/// Under the pointer (or the keyboard) it rises: a deeper shadow of its own and the cards'
/// wash; held down it shrinks and darkens as every card does (`CardPressStyle`).
public struct MediaCapsuleLink: View {
  private let capsule: MediaCapsuleRow.Capsule

  @State private var isHovered = false
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast

#if os(macOS)
  @ScaledMetric(relativeTo: .body) private var pictureHeight: CGFloat = 18
#else
  @ScaledMetric(relativeTo: .body) private var pictureHeight: CGFloat = 21
#endif

  public init(capsule: MediaCapsuleRow.Capsule) {
    self.capsule = capsule
  }

  public var body: some View {
    NavigationLink(value: capsule.destination) {
      CardPressReader { isPressed in
        CardFocusReader { isFocused in
          label.background { surface(isEngaged: isHovered || isFocused, isPressed: isPressed) }
        }
      }
    }
    .railCardInnerControl()
    .buttonStyle(CardPressStyle())
    .onHover { inside in
      withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
    }
    .keyboardFocusCard(capsule.id) { mediaNavigation?(capsule.destination) }
    // Its own shadow falls behind the capsules beside it, never on them.
    .zIndex(isHovered ? -1 : 0)
  }

  /// The padding is inside, so the whole capsule takes the click.
  private var label: some View {
    HStack(spacing: 8) {
      capsule.image?
        .resizable()
        .scaledToFit()
        .frame(height: pictureHeight)
        .accessibilityHidden(true)
      Text(verbatim: capsule.title)
    }
    // As tall with an emoji as with a picture, which is taller than the line of text.
    .frame(minHeight: pictureHeight)
    // Its own width in a rail; wrapped where a page's line is narrower (large text).
    .fixedSize(horizontal: false, vertical: true)
    .font(.body.weight(.semibold))
    .foregroundStyle(.primary)
#if os(macOS)
    .padding(.horizontal, 13)
    .padding(.vertical, 8)
#else
    .padding(.horizontal, 14)
    .padding(.vertical, 9)
#endif
    .contentShape(.capsule)
  }

  private func surface(isEngaged: Bool, isPressed: Bool) -> some View {
    // Pressed, it goes back down to the page.
    let isRaised = isEngaged && !isPressed
    let isDark = colorScheme == .dark
    return Capsule()
      .fill(Color.Piratic.raisedCapsule(colorScheme))
      .shadow(color: .black.opacity(isRaised ? (isDark ? 0.7 : 0.34) : 0), radius: isRaised ? 11 : 4, y: isRaised ? 5 : 1)
      .overlay {
        Capsule().fill(Color.primary.opacity(CardPressStyle.wash(hovered: isEngaged, pressed: isPressed)))
      }
      .overlay {
        if contrast == .increased { Capsule().strokeBorder(.secondary) }
      }
  }
}
#endif

/// The home layout: optional contained banner shelf, then stacked rows of artwork.
public struct MediaRowsView: View {

  private let rows: [MediaRow]
  /// Contained 16:9 featured cards shown above the catalog rows (Home). Empty elsewhere.
  private let bannerCards: [MediaCard]
  /// The same titles as one full-width carousel (`HomeHeroCarousel`), in the banner's
  /// place. iOS / iPadOS / macOS; tvOS draws its hero in the page collection.
  private let hero: HomeHero?
  private let onHeroPlay: ((MediaCard) -> Void)?
  private let onHeroWarmPlay: ((MediaCard) -> Void)?
  private let onHeroDetails: ((MediaCard) -> Void)?
  private let heroBookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])?
  /// The hero's second button in Bookmarks' place while no source is connected: its
  /// words and what it opens.
  private let heroConnect: (label: String, action: () -> Void)?
  private let heroIsActive: Bool
  /// iOS: the button at the bar's trailing end over the hero (Settings), its
  /// accessibility name and action.
  private let heroProfile: (label: String, action: () -> Void)?
  private let heroIndex: Binding<Int>
  /// The hero's picture went under the bar (`true`) or out from under it — for a page
  /// title owned outside this view (the Mac's Home names itself only past the hero).
  private let onHeroUnderBarChange: ((Bool) -> Void)?
  private let navigationLinkProvider: (MediaCard) -> any Hashable
  /// When a card's `primaryAction` is `.play`, Select/click runs this instead of navigating.
  private let onPlay: ((MediaCard) -> Void)?
  private let onRowAppear: ((MediaRow) -> Void)?
  /// A shelf was scrolled to its last loaded card. The row is named so the owner knows
  /// which one to page; the card is the edge it stopped at.
  private let onLoadMore: ((MediaRow, MediaCard) -> Void)?
  /// Per-row paging state. A closure rather than a field on `MediaRow` because the row
  /// is a value the catalog rebuilds on every assemble, while this changes underneath
  /// it mid-scroll.
  private let paginationProvider: ((MediaRow) -> PaginationState)?
  private let onRetryPagination: ((MediaRow) -> Void)?
  /// More titled shelves exist below the ones on screen. Nil when the page has them all.
  private let onLoadMoreSections: (() -> Void)?
  /// iOS / macOS: the lazy foot under the last shelf came into view (true) or left it.
  /// The catalog keeps loading shelves while it is in view.
  private let onSectionsFootVisible: ((Bool) -> Void)?
  /// The page began to scroll or came to rest (iPhone, iPad).
  private let onPageMoves: ((Bool) -> Void)?
  /// Long-press menu for a card. Return an empty array to leave the card without one.
  /// `surface` distinguishes shelf lockups from featured banners (artwork URL, etc.).
  private let contextMenuProvider: ((MediaCard, MediaCardContextSurface) -> [MediaCardContextEntry])?
  /// Drawn on the page margin between the hero (or banner) and the first row: Home's
  /// «connect a source» card while no source is.
  private let header: AnyView?
  /// A service page's «Все» and genres, after its Continue Watching.
  private let capsules: MediaCapsuleRow?
  /// Draws a row of `MediaRow.Places.drawnByPage`, header included. Its view observes what it
  /// shows: the row is not redrawn while the row itself stays the same.
  private let placesProvider: ((MediaRow) -> AnyView)?

  /// Identifies one card in one row. The same item can sit in two rows — Continue
  /// Watching and Hot Series both — so the card's own id is not unique enough to
  /// track focus by.
  private struct CardKey: Hashable {
    let row: String
    let card: Int
  }

  private struct PageFrame: Equatable {
    var size: CGSize
    var insets: EdgeInsets
  }

  private static let bannerRowID = "__banner__"

  @FocusState private var focusedCard: CardKey?
  @Environment(\.dynamicTypeSize) private var typeSize
#if !os(tvOS)
  @Environment(\.scrollMemory) private var scrollMemory
#endif
  /// Where the skeleton rows stand, for one that leaves from above what is looked at.
  @State private var skeletonFrames = SkeletonFrames()
  @State private var containerWidth: CGFloat = 1920
  @State private var containerHeight: CGFloat = 0
  /// The bars' insets over the page: the hero's picture runs on under the top one.
  @State private var barInsets = EdgeInsets()
#if os(macOS)
  /// The page has been measured in its window. Before that AppKit sizes the hosting view
  /// at 100 × 100 pt with no insets: the hero was built 100 pt wide, then laid out again
  /// ten times as wide with the scroll still at its old offset, and its geometry observer
  /// ran several times in that frame (`OnScrollGeometryChange tried to update multiple
  /// times per frame`, 2026-11-24). In a window the toolbar or the sidebar insets it.
  @State private var isPlaced = false
#endif
  /// The page's side margins where it bleeds (`PageMargins`).
  @Environment(\.pageMargins) private var pageMargins
  /// The hero is still under the navigation bar / window toolbar: its titles and
  /// buttons go light over the picture.
  @State private var heroUnderBar = true
#if os(iOS)
  /// Light picture under the clock; read by `HeroUnderChrome` alone.
  @State private var heroTopShade = HeroTopShade()
#endif
#if os(macOS)
  /// The rubber band at the page's top, for the hero's picture to fill.
  @State private var heroStretch = HeroStretch()
#endif
#if os(iOS) || os(visionOS)
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

  public init(rows: [MediaRow],
              bannerCards: [MediaCard] = [],
              hero: HomeHero? = nil,
              onHeroPlay: ((MediaCard) -> Void)? = nil,
              onHeroWarmPlay: ((MediaCard) -> Void)? = nil,
              onHeroDetails: ((MediaCard) -> Void)? = nil,
              heroBookmarkEntries: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              heroConnect: (label: String, action: () -> Void)? = nil,
              heroIsActive: Bool = true,
              heroProfile: (label: String, action: () -> Void)? = nil,
              heroIndex: Binding<Int> = .constant(0),
              onHeroUnderBarChange: ((Bool) -> Void)? = nil,
              navigationLinkProvider: @escaping (MediaCard) -> any Hashable,
              onPlay: ((MediaCard) -> Void)? = nil,
              onRowAppear: ((MediaRow) -> Void)? = nil,
              onLoadMore: ((MediaRow, MediaCard) -> Void)? = nil,
              paginationProvider: ((MediaRow) -> PaginationState)? = nil,
              onRetryPagination: ((MediaRow) -> Void)? = nil,
              onLoadMoreSections: (() -> Void)? = nil,
              onSectionsFootVisible: ((Bool) -> Void)? = nil,
              onPageMoves: ((Bool) -> Void)? = nil,
              contextMenuProvider: ((MediaCard, MediaCardContextSurface) -> [MediaCardContextEntry])? = nil,
              header: AnyView? = nil,
              capsules: MediaCapsuleRow? = nil,
              placesProvider: ((MediaRow) -> AnyView)? = nil) {
    self.rows = rows
    self.bannerCards = bannerCards
    self.hero = hero
    self.onHeroPlay = onHeroPlay
    self.onHeroWarmPlay = onHeroWarmPlay
    self.onHeroDetails = onHeroDetails
    self.heroBookmarkEntries = heroBookmarkEntries
    self.heroConnect = heroConnect
    self.heroIsActive = heroIsActive
    self.heroProfile = heroProfile
    self.heroIndex = heroIndex
    self.onHeroUnderBarChange = onHeroUnderBarChange
    self.navigationLinkProvider = navigationLinkProvider
    self.onPlay = onPlay
    self.onRowAppear = onRowAppear
    self.onLoadMore = onLoadMore
    self.paginationProvider = paginationProvider
    self.onRetryPagination = onRetryPagination
    self.onLoadMoreSections = onLoadMoreSections
    self.onSectionsFootVisible = onSectionsFootVisible
    self.onPageMoves = onPageMoves
    self.contextMenuProvider = contextMenuProvider
    self.header = header
    self.capsules = capsules
    self.placesProvider = placesProvider
  }

  public var body: some View {
#if os(tvOS)
    tvOSBody
      .onGeometryChange(for: CGFloat.self) { proxy in
        proxy.size.width
      } action: { width in
        if width > 0 { containerWidth = width }
      }
#else
    scroll
      .environment(\.pageWidth, containerWidth)
      // Size and insets as one value: the hero is sized from both.
      .onGeometryChange(for: PageFrame.self) { proxy in
        PageFrame(size: proxy.size, insets: proxy.safeAreaInsets)
      } action: { frame in
        let size = frame.size
        if size.width > 0 { containerWidth = size.width }
        if size.height > 0 { containerHeight = size.height }
        barInsets = frame.insets
#if os(macOS)
        if size.width > 0, size.height > 0, frame.insets != EdgeInsets() { isPlaced = true }
#endif
        if size.width > 0, size.height > 0 { PerfSignpost.notePageResize(size) }
      }
#endif
  }

#if os(tvOS)
  @ViewBuilder
  private var tvOSBody: some View {
    // SwiftUI `Section(title) { rail }` (CURRENT.md). One page-wide UIKit
    // collection with boundary headers was a second title system. VStack keeps
    // off-screen rails in the focus graph (`LazyVStack` jumps to the tab bar).
    // SwiftUI `defaultFocus` binds `@FocusState` CardKeys that only exist on the
    // SwiftUI rail. TVUIKit cells never see it — and with `-PIRATICFocusFirstPoster`
    // an unbound defaultFocus leaves the Watch Now tab pill as preferred.
    if DebugLaunch.focusFirstPoster {
      scroll
    } else {
      scroll.defaultFocus($focusedCard, firstCardKey)
    }
  }
#endif

  private var scroll: some View {
#if os(tvOS)
    ScrollViewReader { proxy in
      verticalScroll
        .task(id: firstPosterRow?.id) {
          guard DebugLaunch.focusFirstPoster, let id = firstPosterRow?.id else { return }
          // Parks Hot Movies on screen for the caption shot. This does **not**
          // move focus — the TVUIKit rail claims the first cell via
          // `UIFocusSystem.requestFocusUpdate`. Repeat after layout so we do
          // not scrollTo a row that is not in the tree yet.
          for _ in 0..<12 {
            if Task.isCancelled { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
              proxy.scrollTo(id, anchor: .center)
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
          }
        }
    }
#else
    verticalScroll
#endif
  }

  private var verticalScroll: some View {
    ScrollView(.vertical) {
      stack
        .padding(.top, showsHero ? 0 : Self.pageVerticalInset)
        .padding(.bottom, Self.pageVerticalInset)
        .coordinateSpace(.named(SkeletonFrames.space))
    }
#if !os(tvOS)
    .remembersScroll()
    .onChange(of: skeletonIDs) { old, new in
      let gone = old.filter { id in !new.contains(id) && !rows.contains { $0.id == id } }
      guard let scrollMemory,
            let y = skeletonFrames.offset(after: gone, from: scrollMemory.y, spacing: Self.rowSpacing) else { return }
      scrollMemory.move?(y)
    }
#endif
#if os(iOS) || os(visionOS)
    .onScrollPhaseChange { _, phase in
      onPageMoves?(phase != .idle)
      if phase == .idle {
        PerfSignpost.endHomeScroll("idle")
      } else {
        PerfSignpost.beginHomeScroll("phase")
      }
    }
#endif
#if os(macOS)
    // Zero except while the page is pulled down past its top, so this reports only
    // during that rubber band, and only the hero's picture reads it.
    .onScrollReading(for: CGFloat.self) { geometry in
      max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
    } action: { _, overscroll in
      guard showsHero || heroStretch.overscroll != 0 else { return }
      heroStretch.overscroll = showsHero ? overscroll : 0
    }
    .environment(\.heroStretch, heroStretch)
    // Whether the hero's picture is under the toolbar, from the scroll's offset and not the
    // hero's own frame: a page that goes past the hero in one jump (back to where it was
    // left, End) drops the hero from the lazy stack before its frame is reported, and the
    // toolbar stayed as over the picture, nameless and with dark glass on the rows.
    .onScrollReading(for: Bool.self) { [heroFoot = heroSize.height] geometry in
      heroFoot - (geometry.contentOffset.y + geometry.contentInsets.top) > 1
    } action: { _, under in
      heroUnderBar = under
      onHeroUnderBarChange?(under)
    }
#endif
#if os(tvOS)
    .scrollClipDisabled()
#else
    .modifier(HeroUnderChrome(isActive: showsHero, heroUnderBar: heroUnderBar,
                              profile: heroProfile))
#if os(iOS)
    .environment(\.heroTopShade, heroTopShade)
#endif
#endif
  }

  @ViewBuilder
  private var stack: some View {
#if os(tvOS)
    // Bounded Watch Now / Movies / Series (typically ≤8 titled rows). TVUIKit
    // collections recycle cells. `LazyVStack` drops off-screen rails from the
    // focus graph — focus then jumps to the tab bar (swift-focusengine-pro).
    // The 1GB decode was SwiftUI `MediaCardView` in an eager stack, not this path.
    VStack(alignment: .leading, spacing: Self.rowSpacing) {
      scrollContent
      pageFoot
    }
#elseif os(iOS)
    if #available(iOS 27, *) {
      lazyStack
    } else {
      // Not lazy: on iOS 26.5 a `LazyVStack` of these rails sometimes never finished laying
      // itself out, and the page froze mid-scroll (2026-12-24). The rails are lazy inside.
      VStack(alignment: .leading, spacing: Self.rowSpacing) {
        scrollContent
        pageFoot
      }
    }
#else
    lazyStack
#endif
  }

#if !os(tvOS)
  private var lazyStack: some View {
    LazyVStack(alignment: .leading, spacing: Self.rowSpacing) {
      scrollContent
      pageFoot
    }
  }
#endif

  @ViewBuilder
  private var scrollContent: some View {
#if !os(tvOS)
    if showsHero, let hero {
      Group {
        if hero.features.isEmpty {
          HomeHeroSkeleton(
            hero: hero,
            size: heroSize,
            topBleed: barInsets.top,
            sideInset: ShelfMetrics.posters(width: containerWidth, typeSize: typeSize).inset,
            isCompact: heroIsCompact,
            logoBasis: heroLogoBasis,
            connect: heroConnect,
            showsBookmarks: heroBookmarkEntries != nil
          )
        } else {
          HomeHeroCarousel(
            hero: hero,
            size: heroSize,
            topBleed: barInsets.top,
            sideInset: ShelfMetrics.posters(width: containerWidth, typeSize: typeSize).inset,
            isCompact: heroIsCompact,
            logoBasis: heroLogoBasis,
            showsWholePicture: heroShowsWholePicture,
            onPlay: { onHeroPlay?($0) },
            onWarmPlay: onHeroWarmPlay,
            onDetails: { onHeroDetails?($0) },
            bookmarkEntries: heroBookmarkEntries,
            connect: heroConnect,
            isActive: heroIsActive,
            shownIndex: heroIndex
          )
        }
      }
#if !os(macOS)
      // The picture is under the bar while its foot is below the bar's.
      // `barTop` is a value: the geometry closure is `@Sendable` and must not
      // read the main-actor inset itself. The body runs again when the inset changes.
      .onGeometryChange(for: Bool.self) { [barTop = barInsets.top] proxy in
        proxy.frame(in: .global).maxY > barTop + 1
      } action: { under in
        heroUnderBar = under
        onHeroUnderBarChange?(under)
      }
#endif
    } else if !bannerCards.isEmpty {
      bannerSection
    }
#else
    if !bannerCards.isEmpty {
      bannerSection
    }
#endif

    if let header {
      header
        .pageMarginPadding(fallback: ShelfMetrics.posters(width: containerWidth, typeSize: typeSize).inset)
    }

    // The capsules split the shelves in two runs, so each run keeps one view per row.
    let split = capsules.map { capsules in
      (rows.firstIndex { $0.id == capsules.afterRow }).map { $0 + 1 } ?? 0
    } ?? 0
    ForEach(rows.prefix(split)) { row in
      isolatedRow(row)
        .equatable()
    }
#if !os(tvOS)
    if let capsules {
      MediaCapsuleShelf(row: capsules, inset: ShelfMetrics.posters(width: containerWidth, typeSize: typeSize).inset)
    }
#endif
    ForEach(rows.dropFirst(split)) { row in
      isolatedRow(row)
        .equatable()
    }
  }

  /// Under the last shelf. The next shelves load as the page scrolls to it, instead of
  /// behind a button (Sasha, 2026-12-01). It reports being in view and out of it, and the
  /// catalog keeps loading while it is in view — an appear per batch alone missed one and
  /// left the spinner spinning. Not under the hero's skeleton on an empty page: there are no
  /// sections yet.
  @ViewBuilder
  private var pageFoot: some View {
    if onLoadMoreSections != nil || onSectionsFootVisible != nil, hasLoadedRows {
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .modifier(FootInView { isVisible in
          if let onSectionsFootVisible {
            onSectionsFootVisible(isVisible)
          } else if isVisible {
            onLoadMoreSections?()
          }
        })
    }
  }

#if os(tvOS)
  private var firstCardKey: CardKey? {
    if let card = bannerCards.first {
      return CardKey(row: Self.bannerRowID, card: card.id)
    }
    guard let row = rows.first, let card = row.cards.first else { return nil }
    return CardKey(row: row.id, card: card.id)
  }

  /// First 2:3 poster row. Watch Now’s Continue Watching rail is landscape; the
  /// next titled row is Hot Movies (`hot-movie`) — the hig caption-clearance shot.
  /// SwiftUI `CardKey` is not used: TVUIKit cells never bind `@FocusState`.
  private var firstPosterRow: MediaRow? {
    rows.first(where: { $0.id == "hot-movie" })
      ?? rows.first(where: { $0.cards.first?.isLandscape != true })
  }
#endif

  // MARK: - Hero

  /// Almost always empty: rows wait for their cards for a few seconds at a time.
  private var skeletonIDs: [String] {
    rows.lazy.filter(\.isPlaceholder).map(\.id)
  }

  /// Shelves with their cards in, not only the headers drawn ahead of them.
  private var hasLoadedRows: Bool {
    rows.contains { !$0.isPlaceholder }
  }

  private var showsHero: Bool {
#if os(tvOS)
    false
#else
    // A hero with no features is its skeleton (`HomeHeroSkeleton`): shown too.
    guard hero != nil, containerHeight > 0 else { return false }
#if os(macOS)
    return isPlaced
#else
    return true
#endif
#endif
  }

  /// The phone's centred column: a compact width class (iOS), never on a Mac.
  private var heroIsCompact: Bool {
#if os(iOS) || os(visionOS)
    horizontalSizeClass == .compact
#else
    false
#endif
  }

  /// The hero takes the page's width and a share of the screen's height, the bars'
  /// strip above it included (the picture runs on under them), and the rows below peek
  /// in under it as they do under the Apple TV app's (`HomeHeroCarousel.height`). The
  /// returned height is the part below the bars. When an iPad sidebar overlays the
  /// leading edge, it is 16:9 of the column the sidebar leaves.
  private var heroSize: CGSize {
#if os(tvOS)
    CGSize(width: containerWidth, height: 0)
#else
    let screen = containerHeight + barInsets.top + barInsets.bottom
    // Beside the Mac's sidebar, not under it (Sasha, 2026-11-04): the page's own width.
    let width = containerWidth
    // The column the banner is seen in: the page less what covers its sides. Not
    // `pageMargins.contentWidth` — measured outside the page's `ignoresSafeArea`, that is
    // the safe width less the insets a second time (650 pt beside a 280 pt sidebar on a
    // 1210 pt iPad, not 930), and the banner came out 366 pt tall instead of 523.
    let column = pageMargins.map { width - $0.coveredLeading - $0.coveredTrailing }
    return CGSize(width: width,
                  height: HomeHeroCarousel.height(width: width, topBleed: barInsets.top,
                                                  screen: screen, isCompact: heroIsCompact,
                                                  contentWidth: column))
#endif
  }

  /// The window's shorter side, which the iPad banner sizes its logo by
  /// (`HomeHeroCarousel.markBox`); nil elsewhere.
  private var heroLogoBasis: CGFloat? {
#if os(iOS) || os(visionOS)
    guard !heroIsCompact, containerHeight > 0, containerWidth > 0 else { return nil }
    let screen = containerHeight + barInsets.top + barInsets.bottom
    return min(containerWidth, screen)
#else
    nil
#endif
  }

  /// An iPad in portrait, by the title page's own rule (`padPortraitHero`): both draw the
  /// picture whole there, so it stands still as the banner opens.
  private var heroShowsWholePicture: Bool {
#if os(iOS)
    !heroIsCompact && containerHeight + barInsets.top + barInsets.bottom > containerWidth
#else
    false
#endif
  }

  // MARK: - Banner

  @ViewBuilder
  private var bannerSection: some View {
    let metrics = ShelfMetrics.banner(width: containerWidth, typeSize: typeSize)
    ScrollView(.horizontal, showsIndicators: false) {
      LazyHStack(alignment: .top, spacing: metrics.gutter) {
        ForEach(bannerCards) { card in
          NavigationLink(value: navigationLinkProvider(card)) {
            HomeBannerCardView(card: card)
          }
          .mediaZoomSource(id: "media-\(card.itemID)")
          .containerRelativeFrame(.horizontal,
                                  count: metrics.columns,
                                  span: 1,
                                  spacing: metrics.gutter)
#if !os(tvOS)
          .buttonStyle(MediaCardButtonStyle())
#endif
          .focused($focusedCard, equals: CardKey(row: Self.bannerRowID, card: card.id))
          .modifier(MediaCardContextMenuModifier(
            isEnabled: contextMenuProvider != nil,
            entriesProvider: { contextMenuProvider?(card, .banner) ?? [] },
            previewCard: card,
            previewSurface: .banner
          ))
        }
      }
      .scrollTargetLayout()
      // Clear of whatever covers the sides on a bleeding page (`PageMargins`).
      .safeAreaPadding(.leading, metrics.inset + (pageMargins?.coveredLeading ?? 0))
      .safeAreaPadding(.trailing, metrics.inset + (pageMargins?.coveredTrailing ?? 0))
      .padding(.vertical, Metrics.focusPadding)
    }
    .horizontalPagingArrows()
    // `.never`: the default limit brakes an iPhone flick to one card.
    .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
#if os(tvOS)
    .buttonStyle(.borderless)
    .scrollClipDisabled()
     .focusSection()
#else
    .modifier(ContextMenuLiftRoom())
#endif
  }

  // MARK: - Catalog rows

  /// Hero artwork / tint / carousel index re-run this page's body. The shelf is its
  /// own equatable view so those updates do not rebuild every Home row.
  private func isolatedRow(_ row: MediaRow) -> IsolatedHomeRow {
#if os(tvOS)
    let allowsFocus = !(DebugLaunch.focusFirstPoster
      && (row.id == "continue-watching" || row.cards.first?.isLandscape == true))
    let prefersInitialFocus = DebugLaunch.focusFirstPoster && row.id == firstPosterRow?.id
#else
    let allowsFocus = true
    let prefersInitialFocus = false
#endif
    return IsolatedHomeRow(
      row: row,
      pagination: paginationProvider?(row) ?? .idle,
      containerWidth: containerWidth,
      typeSize: typeSize,
      focusedCardValue: focusedCard,
      focusedCard: $focusedCard,
      allowsFocus: allowsFocus,
      prefersInitialFocus: prefersInitialFocus,
      navigationLinkProvider: navigationLinkProvider,
      onPlay: onPlay,
      contextMenuProvider: contextMenuProvider,
      onLoadMore: onLoadMore,
      onRetryPagination: onRetryPagination,
      onRowAppear: onRowAppear,
      placesProvider: placesProvider,
      skeletonFrames: skeletonFrames
    )
  }

  /// One Home shelf. Equatable so a hero artwork / tint / carousel turn — which
  /// re-runs `MediaRowsView.body` — does not rebuild every rail below it.
  // `@MainActor Equatable`: `MediaRow` holds closures, so it is not Sendable and its
  // `row` can't be read from a nonisolated `==` (Xcode 27 flags that).
  private struct IsolatedHomeRow: View, @MainActor Equatable {
    let row: MediaRow
    let pagination: PaginationState
    let containerWidth: CGFloat
    let typeSize: DynamicTypeSize
    let focusedCardValue: CardKey?
    @FocusState.Binding var focusedCard: CardKey?
    let allowsFocus: Bool
    let prefersInitialFocus: Bool
    let navigationLinkProvider: (MediaCard) -> any Hashable
    let onPlay: ((MediaCard) -> Void)?
    let contextMenuProvider: ((MediaCard, MediaCardContextSurface) -> [MediaCardContextEntry])?
    let onLoadMore: ((MediaRow, MediaCard) -> Void)?
    let onRetryPagination: ((MediaRow) -> Void)?
    let onRowAppear: ((MediaRow) -> Void)?
    let placesProvider: ((MediaRow) -> AnyView)?
    let skeletonFrames: SkeletonFrames

    static func == (lhs: IsolatedHomeRow, rhs: IsolatedHomeRow) -> Bool {
      lhs.row == rhs.row
        && lhs.pagination == rhs.pagination
        && lhs.containerWidth == rhs.containerWidth
        && lhs.typeSize == rhs.typeSize
        && lhs.focusedCardValue == rhs.focusedCardValue
        && lhs.allowsFocus == rhs.allowsFocus
        && lhs.prefersInitialFocus == rhs.prefersInitialFocus
    }

    var body: some View {
      content
        // Behind the row, so that the row itself stays the same view once its cards are in.
        .background {
          if row.isPlaceholder {
            Color.clear.onGeometryChange(for: CGRect.self) {
              $0.frame(in: .named(SkeletonFrames.space))
            } action: { [skeletonFrames, id = row.id] in
              skeletonFrames.note($0, of: id)
            }
          }
        }
        .id(row.id)
        .onAppear { if !row.isPlaceholder { onRowAppear?(row) } }
        // The skeleton's row turned into this one in place: it has appeared already.
        .onChange(of: row.isPlaceholder) { _, isPlaceholder in
          if !isPlaceholder { onRowAppear?(row) }
        }
    }

    @ViewBuilder
    private var content: some View {
      switch row.places {
      case nil:
        shelf
      case .capsules(let capsules):
#if os(tvOS)
        EmptyView() // The page's own chips (`TVPageSection.chips`).
#else
        let inset = ShelfMetrics.posters(width: containerWidth, typeSize: typeSize).inset
        VStack(alignment: .leading, spacing: Metrics.sectionHeaderSpacing) {
          Group {
            if let destination = row.destination {
              NavigationLink(value: destination) { SectionHeader(title: row.title, showsChevron: true) }
                .buttonStyle(RowHeaderButtonStyle())
            } else {
              SectionHeader(title: row.title)
            }
          }
          .pageMarginPadding(fallback: inset)
          MediaCapsuleShelf(row: MediaCapsuleRow(capsules: capsules, afterRow: row.id), inset: inset)
        }
#endif
      case .drawnByPage:
        placesProvider?(row)
      }
    }

    private var shelf: some View {
      MediaPosterShelf(
        title: row.title,
        mark: row.mark,
        count: row.count,
        cards: row.cards,
        destination: row.destination,
        onOpen: row.onOpen,
        navigationLinkProvider: navigationLinkProvider,
        onPlay: onPlay,
        contextMenuProvider: { card in
          contextMenuProvider?(card, .shelf) ?? []
        },
        caption: MediaRowsView.cardCaption,
        focusedCard: $focusedCard,
        focusKey: { CardKey(row: row.id, card: $0.id) },
        onNearEnd: onLoadMore.map { report in { card in report(row, card) } },
        pagination: pagination,
        onRetryPagination: onRetryPagination.map { retry in { retry(row) } },
        allowsFocus: allowsFocus,
        prefersInitialFocus: prefersInitialFocus,
        isPlaceholder: row.isPlaceholder && row.cards.isEmpty,
        placeholderIsWide: row.isWide
      )
    }
  }

  // MARK: - Metrics

#if os(tvOS)
  /// The focused card names itself in one line underneath. Only on focus, over
  /// space kept reserved so the row doesn't reflow.
  static let cardCaption: MediaCardCaption = .onFocus

  static let rowSpacing: CGFloat = ShelfMetrics.tvTitledRowSpacing
  static let pageVerticalInset: CGFloat = ShelfMetrics.tvPageVerticalInset
#else
  /// No focus off TV — the cards have to name themselves.
  static let cardCaption: MediaCardCaption = .always

  static let rowSpacing: CGFloat = Metrics.rowSpacing
  static let pageVerticalInset: CGFloat = Metrics.rowSpacing
#endif
}

#if !os(tvOS)
/// With the hero on top, its picture fills the strip under the navigation bar (Mac: the
/// window toolbar) — behind the large title and the tabs, as the Apple TV app's does —
/// while the page keeps its safe area, so the bars keep their scroll-edge effect over
/// whatever scrolls under them. The bar's titles and controls go light while the
/// picture is under them, and back to the system's appearance once the rows are.
private struct HeroUnderChrome: ViewModifier {
  let isActive: Bool
  let heroUnderBar: Bool
  let profile: (label: String, action: () -> Void)?
#if os(iOS)
  /// On screen, not under a pushed page or in a tab not chosen.
  @State private var isShown = false
  @Environment(\.heroTopShade) private var topShade
#endif

  func body(content: Content) -> some View {
    // Keep the scroll view and its shelves mounted when the hero arrives. The skeleton
    // counts as the picture: it is as dark as the banner (Sasha, 2026-12-04).
    let showsArtworkUnderBar = isActive && heroUnderBar
#if os(iOS) || os(visionOS)
    content
#if os(iOS)
      .preference(key: StatusBarOverDarkKey.self, value: isShown && showsArtworkUnderBar && topShade?.isBright != true)
      .onAppear { isShown = true }
      .onDisappear { isShown = false }
#endif
      .toolbar {
        if isActive, let profile {
          SettingsGearToolbarItem(label: profile.label, action: profile.action)
        }
      }
      // No bar backing of our own, ever: the bar's glass buttons float over the page, and
      // once rows are under them only the system's soft scroll edge sits there, as in
      // Apple's own apps. A `.bar` backing drew a hard grey band across the top of Home
      // and, under a title page being swiped back, across both (Sasha, 2026-12-01).
      // Over the picture not even the edge.
#if !os(visionOS)
      // visionOS has no scroll edge effect.
      .scrollEdgeEffectHidden(showsArtworkUnderBar, for: .top)
#endif
      // No scheme of our own either: the glass picks light or dark glyphs from what is
      // under it, as on the Mac. A dark bar scheme over the picture stuck once the rows
      // came under the bar (with no bar backing it is never re-applied), leaving the
      // «Главная ⌄» menu white on white until a relaunch (Sasha, 2026-12-01).
#else
    // No `toolbarColorScheme` over the picture: it drew the Settings gear white on light
    // glass, where it could not be seen (Sasha, 2026-11-29). With the toolbar's background
    // hidden the glass does not pick its look from the picture either; the app darkens
    // the glass itself (`MacDarkToolbarGlass`). That background is hidden by the page's title
    // (`macSolidToolbar`).
    content
      .scrollEdgeEffectHidden(showsArtworkUnderBar, for: .top)
#endif
  }
}
#endif

/// Where the rows that wait for their cards stand on the page. Not observable: it is read once,
/// when one of them turns out to have nothing and goes.
@MainActor
final class SkeletonFrames {
  nonisolated static let space = "media-rows"
  private var frames: [String: CGRect] = [:]

  func note(_ frame: CGRect, of id: String) { frames[id] = frame }

  /// The offset that keeps what is looked at in its place once the rows `gone` are out of the
  /// page; nil when none of them stood above it.
  func offset(after gone: [String], from y: CGFloat, spacing: CGFloat) -> CGFloat? {
    let above = gone.reduce(CGFloat.zero) { sum, id in
      guard let frame = frames.removeValue(forKey: id) else { return sum }
      return sum + min(max(y - frame.minY, 0), frame.height + spacing)
    }
    return above > 0.5 ? y - above : nil
  }
}

/// Tells when the page's foot comes into view and leaves it. A lazy stack makes the foot
/// only near the viewport, so appearing is enough there; the iOS 26 and tvOS stacks are not lazy
/// (`MediaRowsView.stack`), and the scroll view is asked instead.
private struct FootInView: ViewModifier {
  let report: (Bool) -> Void

  init(_ report: @escaping (Bool) -> Void) {
    self.report = report
  }

  func body(content: Content) -> some View {
#if os(tvOS)
    content.onScrollVisibilityChange(threshold: 0.01) { report($0) }
#elseif os(iOS)
    if #available(iOS 27, *) {
      lazy(content)
    } else {
      content.onScrollVisibilityChange(threshold: 0.01) { report($0) }
    }
#else
    lazy(content)
#endif
  }

  private func lazy(_ content: Content) -> some View {
    content
      .onAppear { report(true) }
      .onDisappear { report(false) }
  }
}

/// Lifts the row title on focus. The stock tvOS button styles would wrap it in a filled
/// card, which is not how a section header reads.
public struct RowHeaderButtonStyle: ButtonStyle {
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    Header(configuration: configuration)
  }

  private struct Header: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isFocused) private var isFocused

    var body: some View {
      configuration.label
        .environment(\.cardFocused, isFocused)
        .scaleEffect(isFocused ? 1.18 : 1.0, anchor: .leading)
        .opacity(configuration.isPressed ? 0.6 : 1)
        .animation(.easeOut(duration: 0.18), value: isFocused)
    }
  }
}

/// The off-tvOS card style: a press scale, no focus (there is none on iOS/macOS). On tvOS
/// the cards use the native `.borderless` style instead, which brings the real system
/// parallax — so nothing here is tvOS-specific any more.
public struct MediaCardButtonStyle {
  public init() {}
}

#if os(macOS)
extension MediaCardButtonStyle: PrimitiveButtonStyle {
  public func makeBody(configuration: Configuration) -> some View {
    ReleasesBeforeOpening(configuration: configuration, press: MediaCardPressLook())
  }
}
#else
extension MediaCardButtonStyle: ButtonStyle {
  public func makeBody(configuration: Configuration) -> some View {
    MediaCardPressLook().makeBody(configuration: configuration)
  }
}
#endif

private struct MediaCardPressLook: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
      .modifier(ZoomSourcePressReporter(isPressed: configuration.isPressed))
  }
}

/// Applies a long-press context menu when there is something to offer; a no-op otherwise
/// so catalog posters without actions stay clean.
///
/// Entries are built **inside** `DeferredMenuContent`, so providers run when the menu opens,
/// not for every visible card on every body pass: `contextMenu`'s own builder closure runs
/// eagerly (that path once stormed `get-item-folders` and froze macOS, and in 2026-11 still
/// built every card's entries on each scrolled update).
///
/// On iOS / macOS, `previewSpec` paints the Apple-style enlarged artwork preview
/// (underlay + loading). tvOS has no sneak peek: the focused card is the preview.
public struct MediaCardContextMenuModifier: ViewModifier {
  private let isEnabled: Bool
  private let entriesProvider: () -> [MediaCardContextEntry]
  private let previewSpecProvider: (() -> MediaCardContextPreviewSpec?)?
  private let previewCard: MediaCard?
  private let previewSurface: MediaCardContextSurface
  @Environment(\.titleImageRoute) private var titleImageRoute

  public init(entries: [MediaCardContextEntry],
              previewSpec: MediaCardContextPreviewSpec? = nil) {
    self.isEnabled = !entries.isEmpty
    self.entriesProvider = { entries }
    self.previewSpecProvider = previewSpec.map { spec in { spec } }
    self.previewCard = nil
    self.previewSurface = .shelf
  }

  public init(isEnabled: Bool,
              entriesProvider: @escaping () -> [MediaCardContextEntry],
              previewSpecProvider: (() -> MediaCardContextPreviewSpec?)? = nil) {
    self.isEnabled = isEnabled
    self.entriesProvider = entriesProvider
    self.previewSpecProvider = previewSpecProvider
    self.previewCard = nil
    self.previewSurface = .shelf
  }

  /// Builds the peek from the card + `titleImageRoute` so episode stills match hover.
  public init(isEnabled: Bool,
              entriesProvider: @escaping () -> [MediaCardContextEntry],
              previewCard: MediaCard,
              previewSurface: MediaCardContextSurface) {
    self.isEnabled = isEnabled
    self.entriesProvider = entriesProvider
    self.previewSpecProvider = nil
    self.previewCard = previewCard
    self.previewSurface = previewSurface
  }

  @ViewBuilder
  public func body(content: Content) -> some View {
    if isEnabled {
#if os(iOS) || os(visionOS) || os(macOS)
      if previewCard != nil || previewSpecProvider != nil {
        content.contextMenu {
          DeferredMenuContent { menuBody }
        } preview: {
          DeferredMenuContent {
            if let spec = resolvedPreviewSpec {
              MediaCardContextPreview(spec: spec)
                .onContextMenuPreviewTap {
                  MediaCardContextEntry.opening(in: entriesProvider())?.handler()
                }
            }
          }
        }
      } else {
        content.contextMenu { DeferredMenuContent { menuBody } }
      }
#else
      content.contextMenu { DeferredMenuContent { menuBody } }
#endif
    } else {
      content
    }
  }

  private var resolvedPreviewSpec: MediaCardContextPreviewSpec? {
    if let previewCard {
      return .from(card: previewCard, surface: previewSurface, images: titleImageRoute)
    }
    return previewSpecProvider?()
  }

  @ViewBuilder
  private var menuBody: some View {
    MediaCardContextMenuItems(entries: entriesProvider())
  }
}

/// A card menu's items, for a context menu or a «⋯» `Menu` (the Downloads rows' own
/// button opens the same list as their right-click).
public struct MediaCardContextMenuItems: View {
  private let entries: [MediaCardContextEntry]

  public init(entries: [MediaCardContextEntry]) {
    self.entries = entries
  }

  public var body: some View {
    ForEach(entries) { entry in
      entryView(entry)
    }
    // macOS 26+/27 hide SF Symbol menu icons unless we ask for title+icon.
    .labelStyle(.titleAndIcon)
  }

  @ViewBuilder
  private func entryView(_ entry: MediaCardContextEntry) -> some View {
    switch entry {
    case .action(let action):
      contextControl(action)
    case .submenu(_, let title, let systemImage, let children, let footer):
      Menu {
        ForEach(children) { child in
          contextControl(child)
        }
        if !children.isEmpty, !footer.isEmpty { Divider() }
        ForEach(footer) { item in
          contextControl(item)
        }
      } label: {
        Label(title, systemImage: systemImage)
      }
      .labelStyle(.titleAndIcon)
    case .divider:
      Divider()
    case .section(_, let title, let actions):
      Section {
        ForEach(actions) { action in
          contextControl(action)
        }
      } header: {
        Text(verbatim: title)
      }
    case .quickRow(_, let actions):
#if os(iOS) || os(visionOS)
      // The system's row of icon-over-word buttons at the top of a menu (Apple Podcasts:
      // Download · Save · Share). The automatic style is UIKit's `.medium` row, word under
      // each icon; `.compactMenu` is the `.small` one, icons alone (seen 2026-12-18).
      ControlGroup {
        ForEach(actions) { action in
          contextControl(action)
        }
      }
#else
      ForEach(actions) { action in
        contextControl(action)
      }
#endif
    }
  }

  @ViewBuilder
  private func contextControl(_ action: MediaCardContextAction) -> some View {
#if !os(tvOS)
    if let url = action.shareURL {
      ShareLink(item: url) {
        action.label
      }
      .labelStyle(.titleAndIcon)
    } else {
      plainControl(action)
    }
#else
    plainControl(action)
#endif
  }

  @ViewBuilder
  private func plainControl(_ action: MediaCardContextAction) -> some View {
    if action.isSelection {
      Toggle(isOn: Binding(
        get: { action.isOn },
        set: { _ in action.handler() }
      )) {
        action.label
      }
      .labelStyle(.titleAndIcon)
    } else {
      Button(role: action.role, action: action.handler) {
#if os(macOS)
        action.menuLabel
#else
        action.label
#endif
      }
      .labelStyle(.titleAndIcon)
      .systemDestructiveTint(action.role)
    }
  }
}

#if DEBUG
#Preview("Home page") { NavigationStack { PreviewHomePage() } }
#endif

#if DEBUG && os(tvOS)
#Preview("Poster shelves · HIG 6@260") {
  NavigationStack {
    MediaRowsView(rows: Array(PreviewSample.homeRows.dropFirst()), navigationLinkProvider: { $0.id })
  }
  .environment(\.usesTVUIKitPosters, true)
}
#endif

/// Lets a long-pressed card in a horizontal rail lift past the rail's bounds.
///
/// UIKit grows the pressed view in place before the context menu's preview takes over,
/// and a horizontal `ScrollView` clips its content to its own frame: the rail's vertical
/// lift padding is narrower than that growth, so the card's top was cut flat (Sasha,
/// 2026-12-13, iPad Home). The rails already run edge to edge with content margins, so
/// dropping the clip shows nothing more at rest. tvOS has its own `scrollClipDisabled`
/// for the focus lift; the Mac has no press lift (a right-click menu has no preview).
public struct ContextMenuLiftRoom: ViewModifier {
  public init() {}

  public func body(content: Content) -> some View {
#if os(iOS) || os(visionOS)
    content.scrollClipDisabled()
#else
    content
#endif
  }
}
