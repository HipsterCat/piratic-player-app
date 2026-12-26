import XCTest
@testable import PiraticUI

final class BrandPlateTests: XCTestCase {
  private let plate = BrandPlate(mark: "ivi", light: .init(0xFFFFFF, 0), dark: .init(0, 0))
  private let size = CGSize(width: 320, height: 180)

  func testCoversStayOnTheCardAndOffTheMark() {
    for count in 1...8 {
      let layout = plate.layout(in: size, covers: count)
      XCTAssertEqual(layout.covers.count, [1, 2, 3, 4, 4, 6, 6, 6][count - 1])
      for cover in layout.covers {
        XCTAssertTrue(CGRect(origin: .zero, size: size).contains(cover), "\(count)")
        XCTAssertFalse(layout.mark.intersects(cover), "\(count)")
      }
      XCTAssertGreaterThan(layout.mark.minX, 0)
    }
  }

  func testMarkAloneStandsInTheMiddle() {
    let layout = plate.layout(in: size, covers: 0)
    XCTAssertTrue(layout.covers.isEmpty)
    XCTAssertEqual(layout.mark.midX, size.width / 2, accuracy: 0.5)
    XCTAssertEqual(layout.mark.midY, size.height / 2, accuracy: 0.5)
  }
}
