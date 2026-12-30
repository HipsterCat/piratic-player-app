//
//  MediaCardsListView.swift
//

import Foundation
import PiraticMedia
import SwiftUI

/// Vertical poster-column grid of `MediaCard`s — History, Watchlist, and any other
/// card-backed catalog that is not a full `MediaItem` list.
public struct MediaCardsListView: View {

  public var cards: [MediaCard]
  public var onLoadMoreContent: (MediaCard) -> Void
  public var navigationLinkProvider: (MediaCard) -> any Hashable
  /// When set, play-primary landscape cards open the player from the still.
  public var onPlay: ((MediaCard) -> Void)?
  /// A press on a series joined into one card (`MediaCard.playGroup`): opens its episodes
  /// out, or puts them back.
  public var onToggleGroup: ((MediaCard) -> Void)?
  public var contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])?
  /// Loading / failed / complete for the page after the last one shown.
  private let pagination: PaginationState
  /// Optional headed groups. Empty means one flat grid — the shape every caller had
  /// before, and still the default.
  private let sections: [MediaCardSection]
  private let onRetryPagination: (() -> Void)?
  /// Content above the grid, in the same scroll (Search's people rail). As wide as the page
  /// and given the grid's margin to apply inside, so a rail starts on the first card and
  /// scrolls to the page's edges.
  private let header: ((_ inset: CGFloat) -> AnyView)?
  /// A rail under the grid, in the same scroll: it runs to the page's edges, its first card
  /// on the grid's margin (`pageMargins`).
  private let footer: AnyView?
  /// The heading of the section whose title has scrolled up past the top, or nil while
  /// the first heading is still on screen. History puts it in the window title.
  private let onTopSectionChange: ((String?) -> Void)?
  /// The page has the posters / list switch in its toolbar: its cards become rows with it.
  /// Pages that only share the listing chrome (the calendar, local bookmarks) stay a grid:
  /// they have no switch to turn it back.
  private let offersListLayout: Bool
  /// The first page is still unknown: inert tiles of this shape cover the window
  /// (`GridScreenful`) in the grid's own columns and margins. nil: nothing is on its way.
  private let skeleton: CardAspect?
  /// Section ids whose heading is above the top edge. Plain state, written only when a
  /// heading crosses that edge.
  @State private var sectionsAboveTop: Set<String> = []

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.usesTVUIKitPosters) private var usesTVUIKitPosters
  @Environment(\.mediaNavigation) private var mediaNavigation
  @Environment(\.mediaGridLayout) private var gridLayout
  @State private var containerWidth: CGFloat = 1920
  /// Measured only while skeletons are up: nothing else here depends on the height.
  @State private var skeletonHeight: CGFloat = 0
#if !os(tvOS)
  @State private var isWidthMeasured = false
#endif
  /// What `.scenePadding` comes to on the Mac, for the header and the footer's rail.
  @State private var sceneInset: CGFloat = 20

#if os(tvOS)
  @FocusState private var focusedItemID: Int?
#endif

#if os(tvOS)
  static var cardCaption: MediaCardCaption { .onFocus }
#else
  static var cardCaption: MediaCardCaption { .always }
#endif

  /// The grid and the rail under it are built once, for the page's real width. Built first for
  /// the stand-in width, the lazy grid kept its row heights (on iPad the footer's heading ran
  /// into the captions); built anew after it, every cover was drawn twice.
  private var knowsWidth: Bool {
#if os(tvOS)
    true
#else
    isWidthMeasured
#endif
  }

  private var usesListLayout: Bool { offersListLayout && gridLayout == .list }

  /// Poster cards: the same columns as `ContentItemsListView` / Movies. A grid of
  /// landscape stills (Continue Watching, History) takes the landscape shelf's columns
  /// instead, so a card here is the size of the same card on the Home rail: two
  /// across on an iPhone, not three postage stamps (Sasha, 2026-11-28).
  private var metrics: ShelfMetrics {
    isLandscapeGrid
      ? .landscape(width: containerWidth, typeSize: dynamicTypeSize)
      : .posters(width: containerWidth, typeSize: dynamicTypeSize)
  }

  /// First card decides, as on `MediaPosterShelf`: a list is all stills or all posters,
  /// and `metrics` is read per cell, so no walk over the whole list here.
  /// iOS / iPadOS and the Mac: History's stills were postage stamps in the poster
  /// columns there too (Sasha, 2026-12-02). tvOS keeps its own grid.
  private var isLandscapeGrid: Bool {
#if os(tvOS)
    false
#else
    (cards.first ?? sections.first?.cards.first)?.isLandscape ?? (skeleton == .landscape)
#endif
  }

  /// A still grid on iOS breathes more than a poster grid: the columns read tighter
  /// than the Home rail, and the rows ran into each other (Sasha, 2026-11-28).
  /// 1.5 gutters between columns; between rows 3 gutters was too much, 30% less
  /// (2.1). Poster grids keep one gutter both ways, and so does the Mac, whose
  /// gutter is already trimmed to sit tight (`ShelfMetrics.macGutterTrim`).
  private var widensStillSpacing: Bool {
#if os(iOS) || os(visionOS)
    isLandscapeGrid
#else
    false
#endif
  }

  /// Every Mac grid sits on the window's own scene padding rather than the 40 pt shelf
  /// inset: the still grids since 2026-12-02 («такие же отступы слева справа как у ТВ»),
  /// poster grids too since 2026-12-09 («сейфареа дефолтная»).
  private var usesScenePadding: Bool {
#if os(macOS)
    true
#else
    false
#endif
  }

  /// Leading/trailing page margin for a grid or its section header.
  @ViewBuilder
  private func pageInset(_ content: some View) -> some View {
    if usesScenePadding {
      content.scenePadding(.horizontal)
    } else {
      content.safeAreaPadding(.horizontal, metrics.inset)
    }
  }

  /// Trailers keep the one gutter: their cards are then as wide as the row's, and «Цифровой
  /// релиз 25 декабря» is not cut on iPad.
  private var columnSpacing: CGFloat {
    widensStillSpacing && cards.first?.trailer == nil ? metrics.gutter * 1.5 : metrics.gutter
  }

  private var rowSpacing: CGFloat {
    if widensStillSpacing { return metrics.gutter * 2.1 }
    if isLandscapeGrid { return metrics.gutter }
    return metrics.posterRowSpacing(
      captionLines: MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(.poster))
  }

  private var gridColumns: [GridItem] {
    Array(
      repeating: GridItem(.flexible(), spacing: columnSpacing, alignment: .top),
      count: metrics.columns
    )
  }

  public init(cards: [MediaCard],
              onLoadMoreContent: @escaping (MediaCard) -> Void,
              navigationLinkProvider: @escaping (MediaCard) -> any Hashable,
              onPlay: ((MediaCard) -> Void)? = nil,
              onToggleGroup: ((MediaCard) -> Void)? = nil,
              contextMenuProvider: ((MediaCard) -> [MediaCardContextEntry])? = nil,
              sections: [MediaCardSection] = [],
              pagination: PaginationState = .idle,
              onRetryPagination: (() -> Void)? = nil,
              header: ((_ inset: CGFloat) -> AnyView)? = nil,
              footer: AnyView? = nil,
              onTopSectionChange: ((String?) -> Void)? = nil,
              offersListLayout: Bool = false,
              skeleton: CardAspect? = nil) {
    self.skeleton = skeleton
    self.cards = cards
    self.onLoadMoreContent = onLoadMoreContent
    self.navigationLinkProvider = navigationLinkProvider
    self.onPlay = onPlay
    self.onToggleGroup = onToggleGroup
    self.contextMenuProvider = contextMenuProvider
    self.sections = sections
    self.pagination = pagination
    self.onRetryPagination = onRetryPagination
    self.header = header
    self.footer = footer
    self.onTopSectionChange = onTopSectionChange
    self.offersListLayout = offersListLayout
  }

  public var body: some View {
#if os(tvOS)
    if usesTVUIKitPosters {
      tvUIKitGrid
    } else {
      swiftUIGrid
    }
#else
    swiftUIGrid
#endif
  }

#if os(tvOS)
  private var tvUIKitGrid: some View {
    VStack(spacing: 0) {
      TVUIKitMediaCollection(
        cards: cards,
        axis: .vertical,
        containerWidth: containerWidth,
        typeSize: dynamicTypeSize,
        onSelect: { card in
          if card.playGroup != nil, let onToggleGroup {
            onToggleGroup(card)
          } else if card.opensPlayerOnSelect, let onPlay {
            onPlay(card)
          } else {
            mediaNavigation?(navigationLinkProvider(card))
          }
        },
        onNearEnd: { card in
          onLoadMoreContent(card)
        },
        contextMenuProvider: contextMenuProvider
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      PaginationFooter(state: pagination, onRetry: onRetryPagination)
    }
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
  }
#endif

  private func grid(of cards: [MediaCard]) -> some View {
    LazyVGrid(columns: gridColumns, spacing: rowSpacing) {
      ForEach(cards) { card in
        cardCell(card)
          .onAppear { onLoadMoreContent(card) }
#if os(tvOS)
          .focused($focusedItemID, equals: card.id)
#endif
          .modifier(MediaCardContextMenuModifier(
            isEnabled: contextMenuProvider != nil,
            entriesProvider: { contextMenuProvider?(card) ?? [] },
            previewCard: card,
            previewSurface: .shelf
          ))
      }
      if showsSkeletonTail {
        ForEach(0..<screenful.skeletonTail(loaded: cards.count), id: \.self) { _ in
          GridSkeletonCard(aspect: skeletonAspect)
        }
      }
    }
  }

  /// The same rows as `ContentItemsListView`'s list.
  private func rows(of cards: [MediaCard]) -> some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(cards) { card in
        MediaZoomLink(value: navigationLinkProvider(card), itemID: card.itemID) {
          CatalogMediaRow(card: card)
        }
#if os(tvOS)
        .buttonStyle(.borderless)
        .focused($focusedItemID, equals: card.id)
#else
        .buttonStyle(.plain)
#endif
        .onAppear { onLoadMoreContent(card) }
        .modifier(MediaCardContextMenuModifier(
          isEnabled: contextMenuProvider != nil,
          entriesProvider: { contextMenuProvider?(card) ?? [] },
          previewCard: card,
          previewSurface: .shelf
        ))
        .catalogRowActions(card, entries: contextMenuProvider.map { provider in { provider(card) } })
        Divider().opacity(0.35)
      }
    }
  }

  @ViewBuilder
  private func titles(_ cards: [MediaCard]) -> some View {
    if usesListLayout {
      rows(of: cards)
    } else {
      grid(of: cards)
    }
  }

  @ViewBuilder
  private func cardCell(_ card: MediaCard) -> some View {
    if card.playGroup != nil, let onToggleGroup {
      Button {
        onToggleGroup(card)
      } label: {
        MediaCardView(card: card, caption: Self.cardCaption)
      }
      .mediaZoomSource(id: "media-\(card.itemID)")
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    } else if card.primaryAction == .play, card.isLandscape, let onPlay {
      MediaCardPlaySplitLink(
        card: card,
        caption: Self.cardCaption,
        detail: navigationLinkProvider(card),
        onPlay: { onPlay(card) }
      )
      .mediaZoomSource(id: "media-\(card.itemID)")
    } else if card.opensPlayerOnSelect, let onPlay {
      Button {
        onPlay(card)
      } label: {
        MediaCardView(card: card, caption: Self.cardCaption)
      }
      .mediaZoomSource(id: "media-\(card.itemID)")
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    } else {
      MediaZoomLink(value: navigationLinkProvider(card), itemID: card.itemID) {
        MediaCardView(card: card, caption: Self.cardCaption)
      }
#if os(tvOS)
      .buttonStyle(.borderless)
#else
      .buttonStyle(MediaCardButtonStyle())
#endif
    }
  }

  /// A section heading, in the flow of the page.
  ///
  /// Not pinned: what History wanted at the top was the window's own title turning into
  /// the heading that has scrolled away under it — «Недавно смотрели» → «Вчера» — as
  /// Music titles its window «Last 3 Months» (Sasha, 2026-12-07). A heading parked over
  /// the grid cut the cards under it. Each heading reports when it has gone up past the
  /// top edge; only that crossing changes anything, so scrolling stays free of updates.
  private func sectionHeader(_ section: MediaCardSection) -> some View {
    Group {
      if usesScenePadding {
        SectionHeader(title: section.title).scenePadding(.horizontal)
      } else {
        SectionHeader(title: section.title, leadingInset: metrics.inset)
      }
    }
    .onGeometryChange(for: Bool.self) { proxy in
      proxy.frame(in: .scrollView(axis: .vertical)).maxY <= 0
    } action: { isAbove in
      guard onTopSectionChange != nil else { return }
      if isAbove {
        sectionsAboveTop.insert(section.id)
      } else {
        sectionsAboveTop.remove(section.id)
      }
      onTopSectionChange?(sections.last { sectionsAboveTop.contains($0.id) }?.title)
    }
  }

  /// The Mac's grid sits on the scene padding, not the shelf inset: a rail beside it is told
  /// that margin, measured, and still runs to the page's edges.
  @ViewBuilder
  private func bleedingRail(_ rail: AnyView) -> some View {
    if usesScenePadding {
      rail
        .environment(\.pageMargins, PageMargins(leading: sceneInset, trailing: sceneInset,
                                                contentWidth: containerWidth, base: sceneInset))
        .background(alignment: .top) {
          Color.clear
            .frame(height: 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
              // An empty header (Downloads with no tip) is only its own margins wide, so this
              // reads 0; half the page as the margin then widened it, and the two took turns.
              guard width > 0 else { return }
              sceneInset = max(0, (containerWidth - width) / 2)
            }
            .scenePadding(.horizontal)
        }
    } else {
      rail
    }
  }

  private var showsSkeleton: Bool { skeleton != nil && cards.isEmpty && sections.isEmpty }

  /// The next page is coming and one flat grid shows it with skeletons, not with a spinner.
  private var showsSkeletonTail: Bool {
    !usesListLayout && sections.isEmpty && !cards.isEmpty && pagination.phase == .loading
  }

  private var skeletonAspect: CardAspect { isLandscapeGrid ? .landscape : .poster }

  private var screenful: GridScreenful {
    .filling(CGSize(width: containerWidth, height: skeletonHeight), metrics: metrics, aspect: skeletonAspect,
             captionLines: MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(skeletonAspect))
  }

  private var skeletonGrid: some View {
    LazyVGrid(columns: gridColumns, spacing: rowSpacing) {
      ForEach(0..<screenful.skeletonCount, id: \.self) { _ in
        GridSkeletonCard(aspect: skeletonAspect)
      }
    }
  }

  @ViewBuilder
  private var cardGrid: some View {
    if showsSkeleton {
      pageInset(skeletonGrid)
        .padding(.vertical, Metrics.focusPadding)
    } else if sections.isEmpty {
      pageInset(titles(cards))
        .padding(.vertical, Metrics.focusPadding)
    } else {
      // One `LazyVGrid` per section rather than pinned headers over a single grid:
      // a section header inside a grid spans one column, not the row.
      LazyVStack(alignment: .leading, spacing: metrics.gutter) {
        ForEach(sections) { section in
          sectionHeader(section)
          pageInset(titles(section.cards))
            .environment(\.mediaCardWatchedStyle, section.watchedStyle)
        }
      }
      .padding(.vertical, Metrics.focusPadding)
    }
  }

  private var swiftUIGrid: some View {
    ScrollView {
      if let header {
        // The grid's own margin: on the Mac the scene padding, not the shelf inset, which
        // put the Downloads tip 25 pt inside the first card (Sasha, 2026-12-13). Handed over,
        // not padded here: padding around Search's people rail cut its portraits at the margin
        // instead of the page's edge (Sasha, 2026-12-25).
        bleedingRail(header(usesScenePadding ? sceneInset : metrics.inset))
      }
      // No cards, no empty grid: the footer's section is then the page's first.
      if knowsWidth, !cards.isEmpty || footer == nil {
        cardGrid
      }

      if !showsSkeletonTail {
        PaginationFooter(state: pagination, onRetry: onRetryPagination)
      }

      if knowsWidth, let footer {
        // `rowSpacing` in all, as between the sections of any page: the grid's own padding
        // and the scroll view's spacing are part of that gap, not on top of it (Sasha,
        // 2026-12-23).
        bleedingRail(footer)
          .padding(.top, cards.isEmpty ? 0 : Metrics.rowSpacing - Metrics.focusPadding * 2)
          .padding(.bottom, Metrics.focusPadding)
      }
    }
    .loadsPagesUntilFilled(count: cards.count, pagination: pagination) {
      if let last = cards.last { onLoadMoreContent(last) }
    }
#if !os(tvOS)
    .remembersScroll()
    .modifier(RailTrailerTracking(cards: cards, isGrid: true))
    // A vertical scroll view is as wide as its content: with none yet (`knowsWidth`) it
    // measured 0, and the grid never came.
    .frame(maxWidth: .infinity)
#endif
    .onGeometryChange(for: CGSize.self) { [needsHeight = showsSkeleton || showsSkeletonTail] proxy in
      let insets = proxy.safeAreaInsets
      return CGSize(width: proxy.size.width,
                    height: needsHeight ? proxy.size.height + insets.top + insets.bottom : 0)
    } action: { size in
      guard size.width > 0 else { return }
      containerWidth = size.width
      skeletonHeight = size.height
#if !os(tvOS)
      isWidthMeasured = true
#endif
    }
#if os(tvOS)
    .defaultFocus($focusedItemID, cards.first?.id)
#endif
  }

}

/// One headed group in a card grid — history broken up by day or month.
///
/// The heading is a plain string, already formatted: the package has no business
/// knowing this app's date rules, the same reason `MediaCard+Episode` takes its
/// `dateLabel` pre-formatted.
public struct MediaCardSection: Identifiable {
  public let id: String
  public let title: String
  public let cards: [MediaCard]
  /// What a card's watched line still says under this heading (`mediaCardWatchedStyle`).
  public let watchedStyle: HistoryEventText.Style

  public init(id: String, title: String, cards: [MediaCard],
              watchedStyle: HistoryEventText.Style = .dayAndTime) {
    self.id = id
    self.title = title
    self.cards = cards
    self.watchedStyle = watchedStyle
  }
}
