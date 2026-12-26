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

  @Observable final class Rail { var height: CGFloat = 82 }

  private struct GrowingRail: View {
    let rail: Rail
    var body: some View { Color.clear.frame(height: rail.height) }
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

  /// Shelves added at the end take a short way in: the page must come out as if given whole.
  func testShelvesAddedAtTheEndLayOutAsThePageWhole() throws {
    func shelves(_ count: Int, firstTitle: String = "0") -> [TVPageSection] {
      (0..<count).map { row in
        .posters(id: "row-\(row)", title: row == 0 ? firstTitle : "\(row)", flow: .rail,
                 cards: (1...12).map { MediaCard(id: row * 100 + $0, posterURL: "", title: "T") })
      }
    }
    let (page, collection) = try page()
    page.apply(sections: shelves(24), status: .content, animated: false)
    settle(collection)
    let whole = collection.contentSize.height
    page.apply(sections: shelves(14), status: .content, animated: false)
    settle(collection)
    scroll(collection, to: 1500)
    page.apply(sections: shelves(18), status: .content, animated: false)
    page.apply(sections: shelves(24), status: .content, animated: false)
    settle(collection)
    XCTAssertEqual(collection.numberOfSections, 24)
    XCTAssertEqual(collection.contentSize.height, whole, accuracy: 0.5)
    XCTAssertEqual(collection.contentOffset.y, 1500, accuracy: 0.5)
    scroll(collection, to: whole - 1080)
    XCTAssertNotNil(collection.cellForItem(at: IndexPath(item: 0, section: 23)))
    // A row that changed together with new ones below goes the long way.
    page.apply(sections: shelves(26, firstTitle: "new"), status: .content, animated: false)
    settle(collection)
    XCTAssertEqual(collection.numberOfSections, 26)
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

  /// Trailers and scores arrive one by one above the card the viewer stands on. The card
  /// stays where it is on screen, also when the new row is measured taller than its estimate
  /// or grows later (Sasha, 2026-12-25: «фокус из стороны в сторону скачет»).
  func testRowsArrivingAboveTheFocusedCardDoNotMoveIt() throws {
    let (page, collection) = try page()
    let late = sections()
    let early = late.filter { $0.id != "trailers" && $0.id != "seasons" }
    page.apply(sections: early, status: .content, animated: false)
    settle(collection)
    scroll(collection, to: 700)
    let id = early[1].itemID(at: 0)
    page.focusedPath = IndexPath(item: 0, section: 1)
    page.lastFocusedItemID = id
    collection.setNeedsLayout()
    settle(collection)
    func onScreen(_ section: Int) throws -> CGFloat {
      try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: section))).frame.minY
        - collection.contentOffset.y
    }
    let place = try onScreen(1)

    page.apply(sections: late.filter { $0.id != "seasons" }, status: .content, animated: false)
    settle(collection)
    XCTAssertEqual(try onScreen(2), place, accuracy: 1, "a row arrived")

    page.apply(sections: late, status: .content, animated: false)
    settle(collection)
    XCTAssertEqual(try onScreen(3), place, accuracy: 1, "a second row arrived")

    page.apply(sections: early, status: .content, animated: false)
    settle(collection)
    XCTAssertEqual(try onScreen(1), place, accuracy: 1, "both rows went")
  }

  /// The episodes arrive after the trailers the viewer already stands on, and the rail grows
  /// from its first line to its cards by itself, with nothing else changing on the page. Its
  /// cell kept the first height, and the cards were drawn over the hero's buttons and the
  /// trailers until the next press (2026-12-25).
  func testARailThatGrowsAfterItArrivedCoversNothing() throws {
    let (page, collection) = try page()
    let late = sections()
    page.apply(sections: late.filter { $0.id != "seasons" }, status: .content, animated: false)
    settle(collection)
    scroll(collection, to: 645)
    page.focusedPath = IndexPath(item: 0, section: 1)
    page.lastFocusedItemID = late[2].itemID(at: 0)
    collection.setNeedsLayout()
    settle(collection)
    func frame(_ section: Int) throws -> CGRect {
      let path = IndexPath(item: 0, section: section)
      let cell = try XCTUnwrap(collection.cellForItem(at: path))
      XCTAssertEqual(cell.frame, collection.layoutAttributesForItem(at: path)?.frame)
      return cell.frame
    }
    let place = try frame(1).minY - collection.contentOffset.y

    let rail = Rail()
    page.hostedContent["seasons"] = AnyView(GrowingRail(rail: rail))
    page.apply(sections: late, status: .content, animated: true)
    settle(collection)
    XCTAssertEqual(try frame(1).height, 82, accuracy: 1)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 1))  // the row's own fade is over
    rail.height = 451
    // As drawn, animations included: the rows and the page have to move together.
    var furthest: CGFloat = 0
    let end = Date(timeIntervalSinceNow: 1)
    while Date() < end {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
      let cell = try XCTUnwrap(collection.cellForItem(at: IndexPath(item: 0, section: 2)))
      guard let drawn = cell.layer.presentation(), let page = collection.layer.presentation() else { continue }
      furthest = max(furthest, abs(drawn.frame.minY - page.bounds.minY - place))
    }
    XCTAssertLessThan(furthest, 4, "the focused card left its place on screen")

    XCTAssertEqual(try frame(1).height, 451, accuracy: 1)
    XCTAssertGreaterThanOrEqual(try frame(1).minY, try frame(0).maxY - 1)
    XCTAssertGreaterThanOrEqual(try frame(2).minY, try frame(1).maxY - 1)
    XCTAssertEqual(try frame(2).minY - collection.contentOffset.y, place, accuracy: 1)
  }

  /// The rows under the card go (a filter, a shorter list): the page ends sooner and stands at
  /// its new end, not past it with the card held where it was.
  func testRowsLeavingUnderTheFocusedCardDoNotLeaveThePagePastItsEnd() throws {
    let (page, collection) = try page()
    let long = sections()
    walkDownAndBack(collection)
    let trailers = try XCTUnwrap(collection.layoutAttributesForItem(at: IndexPath(item: 0, section: 2)))
    scroll(collection, to: trailers.frame.minY - 100)
    page.focusedPath = IndexPath(item: 0, section: 2)
    page.lastFocusedItemID = long[2].itemID(at: 0)
    collection.setNeedsLayout()
    settle(collection)

    page.apply(sections: Array(long.prefix(3)), status: .content, animated: false)
    settle(collection)

    let bottom = collection.contentSize.height - collection.bounds.height + collection.adjustedContentInset.bottom
    XCTAssertGreaterThan(bottom, 0)
    XCTAssertLessThanOrEqual(collection.contentOffset.y, bottom + 0.5)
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
