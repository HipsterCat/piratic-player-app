#if os(tvOS)
import SwiftUI
import XCTest
@testable import PiraticUI

/// The title page's hosted sections: the hero, the season rail, the trailers, the footer.
@MainActor
final class TVPageHostedCellTests: XCTestCase {
  /// Counts how many times SwiftUI builds a section's view from nothing.
  private final class Builds { var count: [String: Int] = [:] }

  private struct Probe: UIViewRepresentable {
    let id: String
    let height: CGFloat
    let builds: Builds
    func makeUIView(context: Context) -> UIView {
      builds.count[id, default: 0] += 1
      return UIView()
    }
    func updateUIView(_ view: UIView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
      CGSize(width: proposal.width ?? 1920, height: height)
    }
  }

  private let heights: [String: CGFloat] = ["hero": 1080, "seasons": 451, "trailers": 421, "footer": 104]
  private let builds = Builds()
  private var window: UIWindow!

  override func tearDown() async throws {
    window = nil
  }

  private func posters(title: String?) -> TVPageSection {
    .posters(id: "similar", title: title, flow: .grid,
             cards: (1...24).map { MediaCard(id: $0, posterURL: "", title: "T") })
  }

  private func sections(title: String? = nil) -> [TVPageSection] {
    [.hosted(id: "hero", height: 1080), .hosted(id: "seasons"), .hosted(id: "trailers"),
     posters(title: title), .hosted(id: "footer")]
  }

  private func page() throws -> (TVPageCollectionViewController, UICollectionView) {
    let page = TVPageCollectionViewController()
    page.hostedContent = heights.reduce(into: [:]) { content, entry in
      content[entry.key] = AnyView(Probe(id: entry.key, height: entry.value, builds: builds))
    }
    window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    window.rootViewController = page
    window.isHidden = false
    page.apply(sections: sections(), status: .content, animated: false)
    let collection = try XCTUnwrap(page.view.subviews.compactMap { $0 as? UICollectionView }.first)
    settle(collection)
    return (page, collection)
  }

  private func settle(_ collection: UICollectionView) {
    window.layoutIfNeeded()
    collection.layoutIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    collection.layoutIfNeeded()
  }

  private func scroll(_ collection: UICollectionView, to y: CGFloat) {
    collection.setContentOffset(CGPoint(x: 0, y: y), animated: false)
    settle(collection)
  }

  private func walkDownAndBack(_ collection: UICollectionView) {
    let bottom = collection.contentSize.height - 1080
    for y in stride(from: 0, through: bottom, by: 300) { scroll(collection, to: y) }
    scroll(collection, to: bottom)
    for y in stride(from: bottom, through: 0, by: -300) { scroll(collection, to: y) }
    scroll(collection, to: 0)
  }

  /// One pool of cells for all of them put the hero into the footer's cell on the way back
  /// up: a new hero, which claimed focus again and started over (Sasha, 2026-12-25).
  func testAHostedSectionIsBuiltOnceHoweverFarThePageScrolls() throws {
    let (_, collection) = try page()
    walkDownAndBack(collection)
    walkDownAndBack(collection)
    XCTAssertEqual(builds.count, ["hero": 1, "seasons": 1, "trailers": 1, "footer": 1])
  }

  /// Data arriving forgets every measured size. Going back to the estimate moved the page
  /// by the difference, and a scroll up to the hero then stopped short of the top.
  func testARelayoutBelowTheRailsKeepsTheirHeight() throws {
    let (page, collection) = try page()
    walkDownAndBack(collection)
    let bottom = collection.contentSize.height - 1080
    scroll(collection, to: bottom)
    page.apply(sections: sections(title: "More"), status: .content, animated: false)
    settle(collection)
    let posters = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 3)))
    let trailers = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 2)))
    let seasons = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 1)))
    XCTAssertEqual(seasons.frame.height, 451, accuracy: 1)
    XCTAssertEqual(trailers.frame.height, 421, accuracy: 1)
    XCTAssertGreaterThan(posters.frame.minY, trailers.frame.maxY - 1)
  }

  /// A rail first measured while the page scrolls past it moves the end of that scroll.
  func testTheScrollIntoTheHeroEndsAtTheTop() throws {
    let (page, collection) = try page()
    scroll(collection, to: 369)
    page.focusedPath = IndexPath(item: 0, section: 0)
    page.focusHeadsIntoHero = true
    page.scrollViewDidEndDecelerating(collection)
    let end = Date(timeIntervalSinceNow: 3)
    while collection.contentOffset.y > 0.5, Date() < end { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
    XCTAssertEqual(collection.contentOffset.y, -collection.adjustedContentInset.top, accuracy: 0.5)
  }

  func testAScrollThatEndsOnACardStaysThere() throws {
    let (page, collection) = try page()
    scroll(collection, to: 369)
    page.focusedPath = IndexPath(item: 0, section: 1)
    page.focusHeadsIntoHero = false
    page.scrollViewDidEndDecelerating(collection)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    XCTAssertEqual(collection.contentOffset.y, 369, accuracy: 0.5)
  }
}
#endif
