import Foundation
import SwiftUI
import KinoPubBackend

public struct ContentItemsListView<Header: View>: View {

  @Binding public var items: [MediaItem]
  public var onLoadMoreContent: (MediaItem) -> Void
  public var navigationLinkProvider: (MediaItem) -> any Hashable
  /// Long-press / secondary-click menu. Empty array leaves the poster without one.
  public var contextMenuProvider: ((MediaItem) -> [MediaCardContextEntry])?
  /// The first page is still unknown: skeletons cover the window (`GridScreenful`), so the
  /// grid's shape is on screen before the response arrives.
  private let showsSkeleton: Bool
  private let emptyMessage: LocalizedStringKey?
  /// Under the empty state: the button that makes the page full again — «Сбросить все
  /// фильтры» when filters emptied it, as Podcasts' «No Episodes · Clear All Filters».
  private let emptyAction: (title: LocalizedStringKey, action: () -> Void)?
  /// A page past the first failed to load: the grid keeps its items and shows an
  /// inline retry where the missing page would have appeared — never a full-screen
  /// error in place of loaded content.
  /// Loading / failed / complete for the page after the last one shown.
  private let pagination: PaginationState
  private let onRetryPagination: (() -> Void)?
  private let header: Header
  /// A line under the last row (a collection's count). Shown with room to spare below it,
  /// so the end of a list reads as an end, not a cut.
  private let footer: Text?
  /// The card a list row draws, where the page holds richer cards than `MediaCard.listRow`
  /// (a TMDB-only list: its scores live on the card, not on the stand-in item).
  private let rowCard: ((MediaItem) -> MediaCard)?

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.usesTVUIKitPosters) private var usesTVUIKitPosters
  @Environment(\.mediaNavigation) private var mediaNavigation
  /// Posters grid or list/table rows, where the page offers the switch (`MediaGridLayout`).
  @Environment(\.mediaGridLayout) private var gridLayout
#if os(tvOS)
  @State private var containerWidth: CGFloat = 1920
#else
  @State private var measured: GridScreenful?
#endif

#if os(tvOS)
  @FocusState private var focusedItemID: Int?
#endif

  /// A grid has no preview above it, so the focused card is what names the item.
#if os(tvOS)
  static var cardCaption: MediaCardCaption { .onFocus }
#else
  static var cardCaption: MediaCardCaption { .always }
#endif

  private var usesListLayout: Bool { gridLayout == .list }

  private var metrics: ShelfMetrics {
#if os(tvOS)
    .posters(width: containerWidth, typeSize: dynamicTypeSize)
#else
    measured?.metrics ?? .posters(width: 1920, typeSize: dynamicTypeSize)
#endif
  }

  /// nil until the page has its size: skeletons drawn for a guessed width were laid out twice.
  private var screenful: GridScreenful? {
#if os(tvOS)
    .posters(in: CGSize(width: containerWidth, height: 1080), typeSize: dynamicTypeSize,
             captionLines: Self.captionLines)
#else
    measured
#endif
  }

  /// The next page is coming and the grid shows it with skeletons, not with a spinner.
  private var showsSkeletonTail: Bool {
    !usesListLayout && !items.isEmpty && pagination.phase == .loading
  }

  private var gridInset: CGFloat {
#if os(tvOS)
    metrics.gridInset(in: containerWidth)
#else
    metrics.inset
#endif
  }

  private var gridColumns: [GridItem] {
#if os(tvOS)
    // Pinned, not flexible: a poster is the same size in this grid as in every rail,
    // and the leftover becomes slack rather than quietly resizing the artwork per
    // screen. Flexible columns are still right everywhere else, where the card is
    // meant to track the container.
    let size = GridItem.Size.fixed(metrics.cardWidth(in: containerWidth))
#else
    let size = GridItem.Size.flexible()
#endif
    return Array(
      repeating: GridItem(size, spacing: metrics.gutter, alignment: .top),
      count: metrics.columns
    )
  }

  private var cards: [MediaCard] {
    items.map(MediaCard.init)
  }

  public init(items: Binding<[MediaItem]>,
              onLoadMoreContent: @escaping (MediaItem) -> Void,
              navigationLinkProvider: @escaping (MediaItem) -> any Hashable,
              contextMenuProvider: ((MediaItem) -> [MediaCardContextEntry])? = nil,
              showsSkeleton: Bool = false,
              emptyMessage: LocalizedStringKey? = nil,
              emptyAction: (title: LocalizedStringKey, action: () -> Void)? = nil,
              pagination: PaginationState = .idle,
              onRetryPagination: (() -> Void)? = nil,
              footer: Text? = nil,
              rowCard: ((MediaItem) -> MediaCard)? = nil,
              @ViewBuilder header: () -> Header) {
    self.rowCard = rowCard
    self._items = items
    self.onLoadMoreContent = onLoadMoreContent
    self.navigationLinkProvider = navigationLinkProvider
    self.contextMenuProvider = contextMenuProvider
    self.showsSkeleton = showsSkeleton
    self.emptyMessage = emptyMessage
    self.emptyAction = emptyAction
    self.pagination = pagination
    self.onRetryPagination = onRetryPagination
    self.header = header()
    self.footer = footer
  }

  public var body: some View {
#if os(tvOS)
    if usesTVUIKitPosters {
      tvUIKitBody
    } else {
      swiftUIBody
    }
#else
    swiftUIBody
#endif
  }

#if os(tvOS)
  private var tvUIKitBody: some View {
    VStack(alignment: .leading, spacing: 0) {
      header

      if items.isEmpty, !showsSkeleton, let emptyMessage {
        UnavailableView(title: emptyMessage, systemImage: "magnifyingglass",
                        retryTitle: emptyAction?.title, onRetry: emptyAction?.action)
          // Centred across the page. In a `.leading` stack it hugged its own words
          // and sat against the left edge with the rest of the window beside it,
          // which is not what an empty state looks like anywhere in the system.
          .frame(maxWidth: .infinity)
          .padding(.top, 40)
      } else if items.isEmpty, showsSkeleton {
        LazyVGrid(columns: gridColumns, spacing: metrics.gutter) {
          ForEach(0..<(screenful?.skeletonCount ?? 0), id: \.self) { _ in
            placeholderCard
          }
        }
        .safeAreaPadding(.horizontal, gridInset)
        .padding(.vertical, Metrics.focusPadding)
      } else {
        TVUIKitMediaCollection(
          cards: cards,
          axis: .vertical,
          containerWidth: containerWidth,
          typeSize: dynamicTypeSize,
          onSelect: { card in
            if let item = items.first(where: { $0.id == card.id }) {
              mediaNavigation?(navigationLinkProvider(item))
            }
          },
          onNearEnd: { card in
            if let item = items.first(where: { $0.id == card.id }) {
              onLoadMoreContent(item)
            }
          },
          contextMenuProvider: { card in
            guard let item = items.first(where: { $0.id == card.id }) else { return [] }
            return contextMenuProvider?(item) ?? []
          }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)

        PaginationFooter(state: pagination, onRetry: onRetryPagination)
      }
    }
    // Headers are supplied by callers; publishing the grid's own margin is what stops
    // each of them padding by a number of its own and landing off the first column.
    .environment(\.shelfGridInset, gridInset)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
  }
#endif

  private var swiftUIBody: some View {
    ScrollView {
      // Header (filters, sort) rides in the same scroll as the grid — never pinned
      // above a GeometryReader-sized remnant that steals half the screen.
      VStack(alignment: .leading, spacing: 0) {
        header

        if items.isEmpty, !showsSkeleton, let emptyMessage {
          UnavailableView(title: emptyMessage, systemImage: "magnifyingglass",
                        retryTitle: emptyAction?.title, onRetry: emptyAction?.action)
            // Centred across the page. In a `.leading` stack it hugged its own words
            // and sat against the left edge with the rest of the window beside it,
            // which is not what an empty state looks like anywhere in the system.
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else if usesListLayout {
          listBody
        } else {
          gridBody
        }
      }
    }
    .loadsPagesUntilFilled(count: items.count, pagination: pagination) {
      if let last = items.last { onLoadMoreContent(last) }
    }
#if !os(tvOS)
    .remembersScroll()
#endif

    // Headers are supplied by callers; publishing the grid's own margin is what stops
    // each of them padding by a number of its own and landing off the first column.
    .environment(\.shelfGridInset, gridInset)
#if os(tvOS)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
    // Default priority — `.userInitiated` yanked focus back to the first cell on every
    // return from a detail page.
    .defaultFocus($focusedItemID, items.first?.id)
#else
    // A vertical scroll view is as wide as its content: with none yet it would measure 0.
    .frame(maxWidth: .infinity)
    .onGeometryChange(for: GridScreenful?.self) { [dynamicTypeSize, captionLines = Self.captionLines] proxy in
      guard proxy.size.width > 0 else { return nil }
      let insets = proxy.safeAreaInsets
      return .posters(in: CGSize(width: proxy.size.width, height: proxy.size.height + insets.top + insets.bottom),
                      typeSize: dynamicTypeSize, captionLines: captionLines)
    } action: { screenful in
      if let screenful { measured = screenful }
    }
#endif
  }

  private var gridBody: some View {
    Group {
      LazyVGrid(columns: gridColumns, spacing: metrics.gutter) {
        if items.isEmpty, showsSkeleton {
          ForEach(0..<(screenful?.skeletonCount ?? 0), id: \.self) { _ in
            placeholderCard
          }
        } else {
          ForEach(items, id: \.id) { item in
            NavigationLink(value: navigationLinkProvider(item)) {
              MediaCardView(card: MediaCard.card(for: item, in: gridLayout),
                            caption: Self.cardCaption)
                .onAppear {
                  onLoadMoreContent(item)
                }
            }
#if os(tvOS)
            .buttonStyle(.borderless)
            .focused($focusedItemID, equals: item.id)
#else
            .buttonStyle(MediaCardButtonStyle())
#endif
            // The card the title page grows out of and shrinks back into, as on Home's
            // shelves (`media-{id}`). Without it the system zoom has nothing to match and
            // falls back to a see-through page from the middle of the screen and back
            // («›» of a Home shelf, genres, filters; Sasha's recording, 2026-12-14).
            .mediaZoomSource(id: "media-\(item.id)")
            .modifier(MediaCardContextMenuModifier(
              isEnabled: contextMenuProvider != nil,
              entriesProvider: { contextMenuProvider?(item) ?? [] },
              previewCard: MediaCard(item),
              previewSurface: .shelf
            ))
          }
          if showsSkeletonTail, let screenful {
            ForEach(0..<screenful.skeletonTail(loaded: items.count), id: \.self) { _ in
              placeholderCard
            }
          }
        }
      }
      .cardGridMargins(gridInset)
      .padding(.vertical, Metrics.focusPadding)

      listFooter
    }
  }

  private var listBody: some View {
    Group {
      LazyVStack(alignment: .leading, spacing: 0) {
        if items.isEmpty, showsSkeleton {
          ForEach(0..<(screenful?.listRows ?? 0), id: \.self) { _ in
            CatalogMediaRowPlaceholder()
            Divider().opacity(0.35)
          }
        } else {
          ForEach(items, id: \.id) { item in
            let card = rowCard?(item) ?? .listRow(item)
            NavigationLink(value: navigationLinkProvider(item)) {
              CatalogMediaRow(card: card)
                .onAppear { onLoadMoreContent(item) }
            }
#if os(tvOS)
            .buttonStyle(.borderless)
            .focused($focusedItemID, equals: item.id)
#else
            .buttonStyle(.plain)
#endif
            .mediaZoomSource(id: "media-\(item.id)")
            .modifier(MediaCardContextMenuModifier(
              isEnabled: contextMenuProvider != nil,
              entriesProvider: { contextMenuProvider?(item) ?? [] },
              previewCard: card,
              previewSurface: .shelf
            ))
            .catalogRowActions(card, entries: contextMenuProvider.map { provider in { provider(item) } })
            Divider().opacity(0.35)
          }
        }
      }
      .cardGridMargins(gridInset)
      .padding(.vertical, Metrics.focusPadding)

      listFooter
    }
  }

  @ViewBuilder
  private var listFooter: some View {
    if !showsSkeletonTail {
      PaginationFooter(state: pagination, onRetry: onRetryPagination)
    }

    if let footer, !items.isEmpty {
      footer
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, metrics.gutter)
        .padding(.bottom, Metrics.listFooterBottomSpace)
    }
  }

  private var placeholderCard: some View { GridSkeletonCard(aspect: .poster) }

  private static var captionLines: Int {
    MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(.poster)
  }
}

public extension ContentItemsListView where Header == EmptyView {
  init(items: Binding<[MediaItem]>,
       onLoadMoreContent: @escaping (MediaItem) -> Void,
       navigationLinkProvider: @escaping (MediaItem) -> any Hashable,
       contextMenuProvider: ((MediaItem) -> [MediaCardContextEntry])? = nil,
       showsSkeleton: Bool = false,
       emptyMessage: LocalizedStringKey? = nil,
       emptyAction: (title: LocalizedStringKey, action: () -> Void)? = nil,
       pagination: PaginationState = .idle,
       onRetryPagination: (() -> Void)? = nil) {
    self.init(items: items,
              onLoadMoreContent: onLoadMoreContent,
              navigationLinkProvider: navigationLinkProvider,
              contextMenuProvider: contextMenuProvider,
              showsSkeleton: showsSkeleton,
              emptyMessage: emptyMessage,
              emptyAction: emptyAction,
              pagination: pagination,
              onRetryPagination: onRetryPagination,
              header: { EmptyView() })
  }
}

/// Same footprint as a real card (tile + caption line), inert so focus stays on the
/// filters / search field while the page is still loading.
struct GridSkeletonCard: View {
  let aspect: CardAspect

  var body: some View {
    let lines = MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(aspect)
    VStack(alignment: .leading, spacing: Metrics.cardCaptionSpacing) {
      ArtworkPlate()
        .aspectRatio(aspect.ratio, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(MediaCardView.artworkShape)
        .piraticGlassRim(in: MediaCardView.artworkShape)

      // The caption's own lines, blank: the card that comes is exactly as tall.
      if lines > 0 {
        VStack(spacing: 4) {
          ForEach(0..<lines, id: \.self) { line in
            Text(verbatim: " ")
              .font(line == 0 ? TypeScale.cardTitle : TypeScale.cardMeta)
          }
        }
      }
    }
    .accessibilityHidden(true)
  }
}

struct ContentItemsListView_Previews: PreviewProvider {

  struct Preview: View {
    @State private var items: [MediaItem] = [MediaItem.mock()]

    var body: some View {
      ContentItemsListView(items: $items, onLoadMoreContent: { _ in

      }, navigationLinkProvider: { _ in
        return ""
      })
    }
  }

  static var previews: some View {
    NavigationStack {
      Preview()
    }
  }
}
