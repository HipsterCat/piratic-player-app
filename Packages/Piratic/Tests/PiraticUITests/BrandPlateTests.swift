import XCTest
@testable import PiraticUI

final class BrandPlateTests: XCTestCase {
  func testMarkIsWholeAndStandsInTheMiddle() {
    let size = CGSize(width: 320, height: 180)
    for scale: CGFloat in [0.8, 1, 1.35] {
      let plate = BrandPlate(mark: "ivi", markScale: scale, light: .init(0xFFFFFF, 0), dark: .init(0, 0))
      let mark = plate.markFrame(in: size)
      XCTAssertTrue(CGRect(origin: .zero, size: size).contains(mark))
      XCTAssertEqual(mark.midX, size.width / 2, accuracy: 0.5)
      XCTAssertEqual(mark.midY, size.height / 2, accuracy: 0.5)
    }
  }
}
