//
//  GridScreenful.swift
//  PiraticUI
//

import SwiftUI

/// How many posters a full-page grid needs to cover its container: what its skeleton draws
/// and what its pages ask the server for. Both come from the window, never from a number in
/// a call site (Sasha, 2026-12-27: «адаптивно загружать страницы и рисовать скелетоны»):
/// twelve skeletons left a tall Mac window half empty, and fifty cards on every open are
/// what a fixed page size turns into sooner or later (`tools/ci-guards.py` checks).
public struct GridScreenful: Equatable, Sendable {
  public let metrics: ShelfMetrics
  /// Rows it takes to reach the bottom edge, the one it cuts included.
  public let rows: Int
  /// The same for the list look (`CatalogMediaRow`).
  public let listRows: Int

  /// Never more than this in one request, however large the window: the next page follows.
  public static let largestPage = 50
  public static let smallestPage = 12
  /// The page of a listing whose window is not known: the size every phone had.
  public static let unmeasuredPage = 20

  public static func posters(in size: CGSize, typeSize: DynamicTypeSize,
                             captionLines: Int = 1) -> GridScreenful {
    filling(size, metrics: .posters(width: size.width, typeSize: typeSize),
            aspect: .poster, captionLines: captionLines)
  }

  static func filling(_ size: CGSize, metrics: ShelfMetrics, aspect: CardAspect,
                      captionLines: Int) -> GridScreenful {
    let caption = captionLines > 0 ? Metrics.cardCaptionSpacing + CGFloat(captionLines) * captionLine : 0
    let spacing = aspect == .poster ? metrics.posterRowSpacing(captionLines: captionLines) : metrics.gutter
    let row = metrics.cardWidth(in: size.width) / aspect.ratio + caption + spacing
    let listRow = CatalogMediaRow.rowHeight
    return GridScreenful(metrics: metrics,
                         rows: max(1, Int((size.height / row).rounded(.up))),
                         listRows: max(1, Int((size.height / listRow).rounded(.up))))
  }

  /// Whole rows over the whole container.
  public var skeletonCount: Int { metrics.columns * rows }

  /// The visible rows and one below the edge: with the last card on screen from the start,
  /// the grid would ask for page two before anyone scrolled. Always whole rows.
  public var pageSize: Int {
    let columns = metrics.columns
    let smallest = (Self.smallestPage + columns - 1) / columns
    return columns * max(1, min(max(rows + 1, smallest), Self.largestPage / columns))
  }

  /// The same for the list look: its rows are few to a window.
  public var listPageSize: Int { min(max(listRows + 1, Self.smallestPage), Self.largestPage) }

  /// Skeletons under `loaded` cards while the next page is on its way: the rest of the last
  /// row and a row more, or down to the bottom edge when the cards end above it.
  public func skeletonTail(loaded: Int) -> Int {
    let columns = metrics.columns
    return max((columns - loaded % columns) % columns + columns, skeletonCount - loaded)
  }

  /// One caption line at the default text size. Real captions are taller at larger sizes,
  /// so a page can only come out a row longer than needed, never short.
  private static let captionLine: CGFloat = 16
}

/// The space the app's pages have in the window, for models that ask the server before their
/// grid is on screen. The tab's stack reports it (`reportsGridViewport`), so every page
/// pushed on it knows the size before its first request.
///
/// Not observable on purpose: a resize must not redraw or refetch anything; the next listing
/// reads the new size. With several windows it is the last one laid out.
@MainActor
public final class GridViewport {
  public static let shared = GridViewport()

  private var size: CGSize?
  private var typeSize: DynamicTypeSize = .large

  public init() {}

  public func report(_ size: CGSize, typeSize: DynamicTypeSize) {
    guard size.width > 0, size.height > 0 else { return }
    self.size = size
    self.typeSize = typeSize
  }

  /// How many titles one page of a poster grid asks for. A listing takes it once, with its
  /// first page, and keeps it: the server counts pages by it.
  ///
  /// A tab restored at launch may ask before its first layout, so a moment is given to it.
  public func pageSize(for layout: MediaGridLayout = .posters) async -> Int {
    for _ in 0..<10 where size == nil && !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(10))
    }
    guard let size else { return GridScreenful.unmeasuredPage }
    let screenful = GridScreenful.posters(in: size, typeSize: typeSize,
                                          captionLines: MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(.poster))
    return layout == .list ? screenful.listPageSize : screenful.pageSize
  }
}

public extension MediaCardDisplaySettings.Snapshot {
  /// How many caption lines every card of a grid keeps under its cover
  /// (`MediaCardView.reservedCaptionLines`), so the skeleton's rows sit where the cards'
  /// will and nothing moves as they come. None with title, year, genre, country and
  /// scores all off.
  @MainActor func gridCaptionLines(_ aspect: CardAspect) -> Int {
    let showsMetaLine = showYear || showGenre || showCountry
#if os(tvOS)
    // Its cells measure themselves; one line is enough to count rows by.
    return showTitle || showsMetaLine ? 1 : 0
#else
    if aspect == .landscape { return MediaCardView.landscapeReservedCaptionLines }
    let placement = MediaCardChromePlacement(rawValue: ratingPlacementRaw)
      ?? MediaCardDisplayPreferences.defaultRatingPlacement
    let visibility = MediaCardRatingVisibility(rawValue: ratingVisibilityRaw)
      ?? MediaCardDisplayPreferences.defaultRatingVisibility
#if os(macOS)
    let scoresStay = visibility == .always
#else
    let scoresStay = visibility != .hotOnly
#endif
    return MediaCardView.posterReservedCaptionLines(
      showTitle: showTitle,
      showsMetaLine: showsMetaLine,
      reservesScoresLine: (showIMDbRating || showKinopoiskRating) && scoresStay
        && (placement == .inCaption || !RatingFeature.combinedEnabled)
    )
#endif
  }
}

public extension View {
  /// Tells `GridViewport` how much room the pages in this stack have.
  func reportsGridViewport() -> some View { modifier(GridViewportReporter()) }
}

private struct GridViewportReporter: ViewModifier {
  @Environment(\.dynamicTypeSize) private var typeSize

  func body(content: Content) -> some View {
    content.onGeometryChange(for: CGSize.self) { proxy in
      var size = proxy.size
      // Grids run under the bars; on Apple TV they run into the side margins too.
      size.height += proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
#if os(tvOS)
      size.width += proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing
#endif
      return size
    } action: { size in
      GridViewport.shared.report(size, typeSize: typeSize)
    }
  }
}
