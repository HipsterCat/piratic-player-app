import XCTest
@testable import PiraticUI

/// The banner's words on their way to the title page (`HeroFlight`).
final class HeroFlightPathTests: XCTestCase {
  private let banner = CGRect(x: 320, y: 300, width: 250, height: 40)
  private let page = CGRect(x: 320, y: 100, width: 350, height: 56)

  /// Where a rectangle is drawn by a path, scaled about its top at `anchorX`.
  private func drawn(_ rest: CGRect, _ path: HeroFlightPath, anchorX: CGFloat) -> CGRect {
    let width = rest.width * path.scale
    return CGRect(x: rest.minX + (rest.width - width) * anchorX + path.offset.width,
                  y: rest.minY + path.offset.height, width: width, height: rest.height * path.scale)
  }

  private func assertEqual(_ a: CGRect, _ b: CGRect, line: UInt = #line) {
    XCTAssertEqual(a.minX, b.minX, accuracy: 0.01, line: line)
    XCTAssertEqual(a.minY, b.minY, accuracy: 0.01, line: line)
    XCTAssertEqual(a.width, b.width, accuracy: 0.01, line: line)
    XCTAssertEqual(a.height, b.height, accuracy: 0.01, line: line)
  }

  func testBothCopiesOfTheLogoAreAtOnePlaceAllTheWay() {
    for anchorX: CGFloat in [0, 0.5] {
      let out = HeroFlightPath(from: banner, to: page, anchorX: anchorX, scales: true)
      let back = HeroFlightPath(from: page, to: banner, anchorX: anchorX, scales: true)
      for progress: CGFloat in [0, 0.3, 0.7, 1] {
        assertEqual(drawn(banner, out.at(progress), anchorX: anchorX),
                    drawn(page, back.at(1 - progress), anchorX: anchorX))
      }
    }
  }

  func testWordsOfOtherProportionsMoveWithoutScaling() {
    let wrapped = CGRect(x: 320, y: 100, width: 300, height: 100)
    let path = HeroFlightPath(from: banner, to: wrapped, anchorX: 0, scales: true)
    XCTAssertEqual(path.scale, 1)
    XCTAssertEqual(path.offset, CGSize(width: 0, height: -200))
  }

  func testNothingMovesWithoutAPlaceToGo() {
    XCTAssertEqual(HeroFlightPath(from: banner, to: .zero, anchorX: 0, scales: true), HeroFlightPath())
  }
}
