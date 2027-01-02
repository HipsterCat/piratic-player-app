//
//  FillsScreenByPages.swift
//  PiraticUI
//

import SwiftUI

public extension View {
  /// Goes on the scroll view of a paged list. While the list's end is on screen the next page
  /// is asked for, until the cards run past the edge.
  ///
  /// The last card's `onAppear` is not enough: it comes once. When the whole page fits the
  /// window there is nothing to scroll, so after a page that added no card (a film's 3D copy,
  /// a filter), a page cancelled by a refresh, or a window made larger, nothing would ever ask
  /// again (Sasha, 2026-12-27).
  ///
  /// - `count`: the cards on screen, after filters.
  /// - `pagination`: `.idle` is what lets it ask; loading, a failure and the end stop it.
  func loadsPagesUntilFilled(axis: Axis = .vertical, count: Int, pagination: PaginationState,
                             loadMore: (() -> Void)?) -> some View {
    modifier(FillsScreenByPages(axis: axis, count: count, phase: pagination.phase, loadMore: loadMore))
  }
}

/// When a list may ask for one more page by itself.
struct PageFill: Equatable {
  /// Pages in a row that added no card before it stops: a filter that matches one title in
  /// thousands must not walk the whole list.
  static let barrenLimit = 5
  /// The end this near the edge counts as on screen. Less than a row on purpose: a page is a
  /// row more than the window (`GridScreenful.pageSize`), so opening costs one request.
  static let margin: CGFloat = 40

  private(set) var barren = 0
  private var askedAt: Int?

  static func showsEnd(contentEnd: CGFloat, visibleEnd: CGFloat) -> Bool {
    contentEnd > 0 && contentEnd - visibleEnd < margin
  }

  /// Whether to ask now, and counts the ask.
  mutating func ask(count: Int, phase: PaginationState.Phase, showsEnd: Bool) -> Bool {
    guard showsEnd, phase == .idle, count > 0 else { return false }
    barren = askedAt == count ? barren + 1 : 0
    askedAt = count
    return barren < Self.barrenLimit
  }

  /// The end went off screen: whatever brings it back (a scroll, a larger window) starts over.
  mutating func reset() { self = PageFill() }
}

private struct FillsScreenByPages: ViewModifier {
  let axis: Axis
  let count: Int
  let phase: PaginationState.Phase
  let loadMore: (() -> Void)?

  @State private var showsEnd = false
  @State private var fill = PageFill()

  private struct Key: Equatable {
    let showsEnd: Bool
    let count: Int
    let phase: PaginationState.Phase
  }

  func body(content: Content) -> some View {
    content
      // Settled: in search the grid is laid out several times a frame, the end on screen and off
      // (true → false → true → false on an iPhone, 2027-01-02).
      .onSettledScroll(for: Bool.self) { [axis] geometry in
        axis == .vertical
          ? PageFill.showsEnd(contentEnd: geometry.contentSize.height, visibleEnd: geometry.visibleRect.maxY)
          : PageFill.showsEnd(contentEnd: geometry.contentSize.width, visibleEnd: geometry.visibleRect.maxX)
      } action: { shows in
        showsEnd = shows
        // The skeletons of the page on its way push the end off too: that is not a new start.
        if !shows, phase != .loading { fill.reset() }
      }
      .task(id: Key(showsEnd: showsEnd, count: count, phase: phase)) {
        guard showsEnd, phase == .idle, count > 0, let loadMore else { return }
        // The cards that just came are laid out first: they may have pushed the end away,
        // and the last one's `onAppear` may have asked already.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled, fill.ask(count: count, phase: phase, showsEnd: showsEnd) else { return }
        loadMore()
      }
  }
}
