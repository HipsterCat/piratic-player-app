import XCTest
@testable import PiraticUI

final class BrandPlateTests: XCTestCase {
  private let plate = BrandPlate(mark: "ivi", light: .init(0xFFFFFF, 0), dark: .init(0, 0))
  private let size = CGSize(width: 320, height: 180)

  func testWallRepeatsNoCoverWhileItIsShortOfThem() {
    for count in 1...12 {
      let layout = plate.layout(in: size, covers: count)
      XCTAssertEqual(layout.covers.count, count < 6 ? count : BrandPlate.coverCount)
      XCTAssertTrue(layout.covers.allSatisfy { $0.index < count })
      if count < 6 || count >= BrandPlate.coverCount {
        XCTAssertEqual(Set(layout.covers.map(\.index)).count, layout.covers.count, "\(count)")
      }
    }
  }

  func testMarkIsWholeAndTheCoversDoNotOverlap() {
    let layout = plate.layout(in: size, covers: BrandPlate.coverCount)
    XCTAssertTrue(CGRect(origin: .zero, size: size).contains(layout.mark))
    for (index, cover) in layout.covers.enumerated() {
      for other in layout.covers.dropFirst(index + 1) {
        XCTAssertFalse(cover.frame.intersects(other.frame))
      }
    }
  }

  func testMarkAloneStandsInTheMiddle() {
    let layout = plate.layout(in: size, covers: 0)
    XCTAssertTrue(layout.covers.isEmpty)
    XCTAssertEqual(layout.mark.midX, size.width / 2, accuracy: 0.5)
    XCTAssertEqual(layout.mark.midY, size.height / 2, accuracy: 0.5)
  }
}
