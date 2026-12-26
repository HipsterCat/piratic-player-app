import SwiftUI
import Testing
@testable import PiraticUI

/// A list whose page fits the window has nothing to scroll, so it asks for the next one
/// itself (Sasha, 2026-12-27).
struct PageFillTests {
  @Test func asksOnlyWhileTheEndShowsAndNothingIsInTheWay() {
    var fill = PageFill()
    #expect(!fill.ask(count: 12, phase: .idle, showsEnd: false))
    #expect(!fill.ask(count: 12, phase: .loading, showsEnd: true))
    #expect(!fill.ask(count: 12, phase: .failed, showsEnd: true))
    #expect(!fill.ask(count: 12, phase: .complete, showsEnd: true))
    #expect(!fill.ask(count: 0, phase: .idle, showsEnd: true))
    #expect(fill.ask(count: 12, phase: .idle, showsEnd: true))
  }

  @Test func pagesThatAddNothingStopIt() {
    var fill = PageFill()
    var asked = 0
    while fill.ask(count: 12, phase: .idle, showsEnd: true) { asked += 1 }
    #expect(asked == PageFill.barrenLimit)
    #expect(fill.ask(count: 13, phase: .idle, showsEnd: true), "a card came: on it goes")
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
  @Observable final class Pages {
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

  private func window(_ pages: Pages, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: 400, height: height),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: Page(pages: pages).frame(maxWidth: .infinity, maxHeight: .infinity))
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
