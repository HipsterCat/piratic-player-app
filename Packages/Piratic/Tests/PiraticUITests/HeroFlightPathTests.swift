import XCTest
@testable import PiraticUI

/// The banner's words on their way to the title page (`HeroFlight`).
final class HeroFlightPathTests: XCTestCase {
  private let banner = CGRect(x: 320, y: 300, width: 250, height: 40)
  private let page = CGRect(x: 320, y: 100, width: 350, height: 56)

  /// Where words resting at a rectangle are drawn by a path.
  private func drawn(_ rest: CGRect, _ path: HeroFlightPath, anchorX: CGFloat) -> CGRect {
    let anchor = HeroFlightPath.anchor(of: rest, anchorX)
    return HeroFlightPath.place(of: rest.size,
                                anchor: CGPoint(x: anchor.x + path.offset.width, y: anchor.y + path.offset.height),
                                anchorX: anchorX, scale: path.scale)
  }

  private func assertEqual(_ a: CGRect, _ b: CGRect, line: UInt = #line) {
    XCTAssertEqual(a.minX, b.minX, accuracy: 0.01, line: line)
    XCTAssertEqual(a.minY, b.minY, accuracy: 0.01, line: line)
    XCTAssertEqual(a.width, b.width, accuracy: 0.01, line: line)
    XCTAssertEqual(a.height, b.height, accuracy: 0.01, line: line)
  }

  func testTheArrivingLogoSetsOffFromTheLeavingOnesPlace() {
    for anchorX: CGFloat in [0, 0.5] {
      assertEqual(drawn(page, HeroFlightPath(from: page, to: banner, anchorX: anchorX, scales: true),
                        anchorX: anchorX), banner)
      assertEqual(drawn(banner, HeroFlightPath(from: banner, to: page, anchorX: anchorX, scales: true),
                        anchorX: anchorX), page)
    }
  }

  func testWordsOfOtherProportionsMoveWithoutScaling() {
    let wrapped = CGRect(x: 320, y: 100, width: 300, height: 100)
    let path = HeroFlightPath(from: banner, to: wrapped, anchorX: 0, scales: true)
    XCTAssertEqual(path.scale, 1)
    XCTAssertEqual(path.offset, CGSize(width: 0, height: -200))
    XCTAssertFalse(HeroFlightPath.isSameShape(banner, wrapped))
  }

  func testNothingMovesWithoutAPlaceToGo() {
    XCTAssertEqual(HeroFlightPath(from: banner, to: .zero, anchorX: 0, scales: true), HeroFlightPath())
    XCTAssertFalse(HeroFlightPath.isSameShape(banner, .zero))
  }

  func testALineOnlyThePageHasKeepsItsPlaceUnderTheLogo() {
    let caption = CGRect(x: 320, y: page.maxY + 12, width: 200, height: 18)
    let onBanner = HeroFlightPath.captionUnderLogo(caption, logo: page, ownLogo: banner)
    assertEqual(onBanner, CGRect(x: banner.minX, y: banner.maxY + 12, width: 200, height: 18))
  }

  func testAFlightTurnedBackHalfWayStartsWhereItIs() {
    for anchorX: CGFloat in [0, 0.5] {
      let half = HeroFlightPath.place(of: page.size, anchor: CGPoint(x: 400, y: 200), anchorX: anchorX, scale: 0.8)
      let back = HeroFlightPath(from: banner, to: half, anchorX: anchorX, scales: true)
      assertEqual(drawn(banner, back, anchorX: anchorX), half)
    }
  }
}
