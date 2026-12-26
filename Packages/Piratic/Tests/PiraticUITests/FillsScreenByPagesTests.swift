import SwiftUI
import Testing
@testable import PiraticUI

/// A list whose page fits the window has nothing to scroll, so it asks for the next one
/// itself (Sasha, 2026-12-27).
struct PageFillTests {
  @Test func asksOnlyWhileTheEndShowsAndNothingIsInTheWay() {
    func asks(_ count: Int, _ phase: PaginationState.Phase, _ showsEnd: Bool) -> Bool {
      var fill = PageFill()
      return fill.ask(count: count, phase: phase, showsEnd: showsEnd)
    }
    #expect(asks(12, .idle, true))
    #expect(!asks(12, .idle, false))
    #expect(!asks(12, .loading, true))
    #expect(!asks(12, .failed, true))
    #expect(!asks(12, .complete, true))
    #expect(!asks(0, .idle, true))
  }

  @Test func pagesThatAddNothingStopIt() {
    var fill = PageFill()
    var asked = 0
    while fill.ask(count: 12, phase: .idle, showsEnd: true) { asked += 1 }
    #expect(asked == PageFill.barrenLimit)
    let goesOn = fill.ask(count: 13, phase: .idle, showsEnd: true)
    #expect(goesOn, "a card came")
  }

  @Test func aRowBelowTheEdgeIsEnough() {
    #expect(PageFill.showsEnd(contentEnd: 500, visibleEnd: 900))
    #expect(!PageFill.showsEnd(contentEnd: 1100, visibleEnd: 900))
    #expect(!PageFill.showsEnd(contentEnd: 0, visibleEnd: 900))
  }
}

#if os(macOS)
/// The same in a real window: a list of 100 pt rows, five to a page.
@MainActor
@Suite(.serialized)
struct FillsScreenByPagesWindowTests {
  @MainActor @Observable final class Pages {
    var count = 5
    var phase = PaginationState.Phase.idle
    var asked = 0
    var total = 100
    var failsAt: Int?
    /// Pages that bring no card, as when a filter hides them all.
    var barren = 0

    func loadMore() {
      guard phase == .idle else { return }
      asked += 1
      phase = .loading
      Task {
        try? await Task.sleep(for: .milliseconds(20))
        if asked == failsAt { phase = .failed; return }
        if barren > 0 { barren -= 1 } else { count = min(count + 5, total) }
        phase = count == total ? .complete : .idle
      }
    }
  }

  struct Page: View {
    let pages: Pages
    var body: some View {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(0..<pages.count, id: \.self) { _ in Color.gray.frame(height: 100) }
        }
      }
      .loadsPagesUntilFilled(count: pages.count, pagination: PaginationState(phase: pages.phase)) { pages.loadMore() }
    }
  }

  /// The grid the pages of the app are made of, and a shelf's rail.
  struct Grid: View {
    let pages: Pages
    let isRail: Bool
    private var cards: [MediaCard] { (0..<pages.count).map { MediaCard(id: $0 + 1, posterURL: "", title: "\($0)") } }
    private var state: PaginationState { PaginationState(phase: pages.phase, loadedCount: pages.count) }
    var body: some View {
      NavigationStack {
        if isRail {
          MediaPosterShelf<Int>(title: "Rail", cards: cards, navigationLinkProvider: { $0.id },
                                onNearEnd: { _ in pages.loadMore() }, pagination: state)
        } else {
          MediaCardsListView(cards: cards, onLoadMoreContent: { card in
            if card.id == cards.last?.id { pages.loadMore() }
          }, navigationLinkProvider: { $0.id }, pagination: state)
        }
      }
    }
  }

  private func window(_ pages: Pages, height: CGFloat) -> NSWindow {
    window(Page(pages: pages), width: 400, height: height)
  }

  private func window(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: width, height: height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity))
    window.orderBack(nil)
    return window
  }

  /// Waits for `count` cards, then long enough for one ask too many to show.
  private func settle(_ pages: Pages, count: Int) async throws {
    for _ in 0..<100 where pages.count < count { try await Task.sleep(for: .milliseconds(50)) }
    try await Task.sleep(for: .milliseconds(600))
  }

  @Test func fillsATallWindowAndStops() async throws {
    let pages = Pages()
    let window = window(pages, height: 1200)
    defer { window.close() }
    try await settle(pages, count: 15)
    #expect(pages.count == 15)
    #expect(pages.asked == 2)

    window.setContentSize(CGSize(width: 400, height: 1900))
    try await settle(pages, count: 20)
    #expect(pages.count == 20, "a larger window asks again")
  }

  @Test func aFilledWindowAsksForNothing() async throws {
    let pages = Pages()
    let window = window(pages, height: 300)
    defer { window.close() }
    try await settle(pages, count: 5)
    #expect(pages.asked == 0)
  }

  @Test func goesPastPagesThatAddNothing() async throws {
    let pages = Pages()
    pages.barren = 2
    let window = window(pages, height: 800)
    defer { window.close() }
    try await settle(pages, count: 10)
    #expect(pages.count == 10)
    #expect(pages.asked == 3)
  }

  /// The first pages add nothing, so the last card is the same one and appears only once.
  @Test(arguments: [false, true])
  func theGridAndTheRailFillAWideWindow(isRail: Bool) async throws {
    let pages = Pages()
    pages.barren = 2
    let window = window(Grid(pages: pages, isRail: isRail), width: 2000, height: 1200)
    defer { window.close() }
    let filled = isRail ? 10 : 30
    try await settle(pages, count: filled)
    #expect(pages.count >= filled)
    #expect(pages.count < 100, "it stops once the window is full")
  }

  @Test func theEndAndAFailureStopIt() async throws {
    let short = Pages()
    short.total = 7
    let first = window(short, height: 1500)
    defer { first.close() }
    try await settle(short, count: 7)
    #expect(short.asked == 1)

    let failing = Pages()
    failing.failsAt = 1
    let second = window(failing, height: 1500)
    defer { second.close() }
    try await settle(failing, count: 5)
    #expect(failing.asked == 1)
    #expect(failing.phase == .failed)
  }
}
#endif
