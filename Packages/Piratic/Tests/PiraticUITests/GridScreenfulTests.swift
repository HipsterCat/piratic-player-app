import SwiftUI
import Testing
@testable import PiraticUI

/// Skeletons cover the window; a page is what it shows, not «50 everywhere»
/// (Sasha, 2026-12-27).
struct GridScreenfulTests {
#if !os(tvOS)
  /// Content areas: iPhone portrait and landscape, iPad with and without the sidebar,
  /// Mac windows from the smallest to a 4K display.
  private static let windows: [CGSize] = [
    CGSize(width: 375, height: 667), CGSize(width: 402, height: 874), CGSize(width: 440, height: 956),
    CGSize(width: 750, height: 402), CGSize(width: 704, height: 1032), CGSize(width: 1024, height: 1366),
    CGSize(width: 1376, height: 1032), CGSize(width: 600, height: 500), CGSize(width: 740, height: 960),
    CGSize(width: 1500, height: 950), CGSize(width: 2300, height: 1300)
  ]

  @Test(arguments: windows, [0, 1, 3])
  func skeletonsReachTheBottomInWholeRows(_ size: CGSize, _ captionLines: Int) {
    let screenful = GridScreenful.posters(in: size, typeSize: .large, captionLines: captionLines)
    let metrics = screenful.metrics
    let row = metrics.cardWidth(in: size.width) * 1.5 + metrics.posterRowSpacing(captionLines: captionLines) + (captionLines > 0 ? Metrics.cardCaptionSpacing + CGFloat(captionLines) * 16 : 0)
    #expect(screenful.skeletonCount % metrics.columns == 0)
    #expect(CGFloat(screenful.rows) * row >= size.height)
    #expect(CGFloat(screenful.rows - 1) * row < size.height)
  }

  @Test(arguments: windows)
  func aPageIsTheWindowAndOneRow(_ size: CGSize) {
    let screenful = GridScreenful.posters(in: size, typeSize: .large)
    #expect(screenful.pageSize % screenful.metrics.columns == 0)
    #expect(screenful.pageSize <= GridScreenful.largestPage)
    #expect(screenful.pageSize <= max(screenful.skeletonCount + screenful.metrics.columns,
                                      GridScreenful.smallestPage + screenful.metrics.columns))
  }

  /// The window of Sasha's screenshot: five columns, twelve skeletons, half of it empty.
  @Test func theWindowThatWasHalfEmpty() {
    let screenful = GridScreenful.posters(in: CGSize(width: 740, height: 960), typeSize: .large)
    #expect(screenful.metrics.columns == 5)
    #expect(screenful.skeletonCount == 25)
    #expect(screenful.pageSize == 30)
  }

  /// A phone never asks for more than it did when its page was a fixed 20.
  @Test(arguments: windows.prefix(4))
  func aPhonePageStaysSmall(_ size: CGSize) {
    #expect(GridScreenful.posters(in: size, typeSize: .large).pageSize <= 20)
  }

  @Test func theTailEndsOnAWholeRow() {
    let screenful = GridScreenful.posters(in: CGSize(width: 740, height: 960), typeSize: .large)
    #expect(screenful.skeletonTail(loaded: 60) == 5)
    #expect(screenful.skeletonTail(loaded: 58) == 7)
    // Cards that end above the bottom edge: down to it.
    #expect(screenful.skeletonTail(loaded: 12) == 13)
  }

  @MainActor @Test func theViewportAnswersWithItsWindow() async {
    let viewport = GridViewport()
    #expect(await viewport.pageSize() == GridScreenful.unmeasuredPage)
    viewport.report(.zero, typeSize: .large)
    #expect(await viewport.pageSize() == GridScreenful.unmeasuredPage)
    viewport.report(CGSize(width: 740, height: 960), typeSize: .large)
    // Four rows with the settings' captions and two gutters between them, and one below.
    #expect(await viewport.pageSize() >= 25)
    // 7 rows of a list, but never fewer than a dozen.
    #expect(await viewport.pageSize(for: .list) == GridScreenful.smallestPage)
  }
#endif
}
