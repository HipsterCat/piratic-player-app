#if os(macOS)
import SwiftUI
import Testing
@testable import PiraticUI

/// A shelf is built ahead of sight, before it can measure itself. Built for a guessed width it
/// is built again in the frame that shows it: 16–25 ms instead of 9–10
/// (docs/engineering/performance.md, 2026-12-31). Counted, not timed.
@MainActor
@Suite(.serialized)
struct ShelfBuiltAheadTests {
  final class Links { var made: [Int: Int] = [:] }

  @MainActor @Observable final class Page { var rows = [ShelfBuiltAheadTests.row(1)] }

  struct Home: View {
    let page: Page
    let links: Links
    var body: some View {
      NavigationStack {
        MediaRowsView(rows: page.rows, navigationLinkProvider: { links.made[$0.id, default: 0] += 1; return $0.id })
      }
    }
  }

  static func row(_ row: Int) -> MediaRow {
    MediaRow(id: "row\(row)", title: "Shelf \(row)", cards: (0..<20).map {
      MediaCard(id: row * 100 + $0, posterURL: "", title: "Title \($0)")
    })
  }

  private func window(_ view: some View, width: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: CGRect(x: -5000, y: -5000, width: width, height: 900),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity))
    window.orderBack(nil)
    return window
  }

  private func settle(_ links: Links) async throws {
    for _ in 0..<100 where links.made.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    try await Task.sleep(for: .milliseconds(300))
  }

  /// How often a shelf on its own makes its most made card, told the page's width or left to guess.
  private func made(pageWidth: CGFloat?, in width: CGFloat) async throws -> Int {
    let links = Links()
    let shelf = NavigationStack {
      ScrollView {
        MediaPosterShelf<Int>(title: "Shelf", cards: Self.row(2).cards,
                              navigationLinkProvider: { links.made[$0.id, default: 0] += 1; return $0.id })
          .environment(\.pageWidth, pageWidth)
      }
    }
    let window = window(shelf, width: width)
    defer { window.close() }
    try await settle(links)
    return try #require(links.made.values.max())
  }

  /// SwiftUI asks for a card's link more than once whatever the width is, so the counts are compared.
  @Test func aShelfTakesThePagesWidth() async throws {
    let told = try await made(pageWidth: 1000, in: 1000), guessed = try await made(pageWidth: nil, in: 1000)
    #expect(told < guessed, "told the width it makes a card \(told) times, guessing \(guessed)")
  }

  @Test func thePageTellsAShelfThatComesLater() async throws {
    let told = try await made(pageWidth: 1000, in: 1000)
    let page = Page(), links = Links()
    let window = window(Home(page: page, links: links), width: 1000)
    defer { window.close() }
    try await settle(links)
    links.made = [:]
    page.rows.append(Self.row(2))
    try await settle(links)
    let later = links.made.filter { $0.key >= 200 }.map(\.value)
    #expect(later.count > 3)
    #expect(later.allSatisfy { $0 <= told }, "cards made \(later) times, with the width known \(told)")
  }
}
#endif
