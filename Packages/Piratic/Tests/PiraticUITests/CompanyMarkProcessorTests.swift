import CoreGraphics
import XCTest
@testable import PiraticUI

final class CompanyMarkProcessorTests: XCTestCase {
  private typealias Canvas = CompanyMarkProcessor.Canvas
  private typealias Color = (r: UInt8, g: UInt8, b: UInt8, a: UInt8)

  private func picture(_ width: Int, _ height: Int, _ color: (Int, Int) -> Color) throws -> CGImage {
    var pixels: [UInt8] = []
    for y in 0..<height {
      for x in 0..<width {
        let one = color(x, y)
        pixels += [one.r, one.g, one.b, one.a]
      }
    }
    return try XCTUnwrap(Canvas(width: width, height: height, pixels: pixels).image())
  }

  private func mark(_ image: CGImage) throws -> (canvas: Canvas, isStencil: Bool) {
    let mark = try XCTUnwrap(CompanyMarkProcessor.mark(image))
    return (mark, CompanyMarkProcessor.isStencil(try XCTUnwrap(mark.image())))
  }

  private func alpha(_ canvas: Canvas, _ x: Int, _ y: Int) -> UInt8 {
    canvas.pixels[(y * canvas.width + x) * 4 + 3]
  }

  func testMarginIsCutOffAndColourBecomesInk() throws {
    // A red ring in the middle of a clear field.
    let mark = try mark(picture(100, 60) { x, y in
      let inRing = (40..<60).contains(x) && (20..<40).contains(y)
        && !((45..<55).contains(x) && (25..<35).contains(y))
      return inRing ? (220, 20, 30, 255) : (0, 0, 0, 0)
    })
    XCTAssertEqual([mark.canvas.width, mark.canvas.height], [20, 20])
    XCTAssertTrue(mark.isStencil)
    XCTAssertEqual(alpha(mark.canvas, 1, 1), 255)
    XCTAssertEqual(alpha(mark.canvas, 10, 10), 0)
  }

  func testWhitePaperGoesAndGreyLetteringIsFullInk() throws {
    let mark = try mark(picture(100, 60) { x, y in
      (30..<70).contains(x) && (20..<30).contains(y) && x % 10 < 5 ? (120, 120, 120, 255) : (255, 255, 255, 255)
    })
    XCTAssertEqual(mark.canvas.height, 10)
    XCTAssertTrue(mark.isStencil)
    XCTAssertEqual(alpha(mark.canvas, 2, 5), 255)
    XCTAssertEqual(alpha(mark.canvas, 7, 5), 0)
  }

  func testLetteringInsideABadgeBecomesHoles() throws {
    // A blue disc with white bars on it, as DC's.
    let mark = try mark(picture(80, 80) { x, y in
      guard (x - 40) * (x - 40) + (y - 40) * (y - 40) < 1500 else { return (0, 0, 0, 0) }
      return (20..<60).contains(x) && (30..<50).contains(y) && x % 10 < 4 ? (255, 255, 255, 255) : (0, 60, 160, 255)
    })
    XCTAssertTrue(mark.isStencil)
    let middle = mark.canvas.height / 2
    let row = (0..<mark.canvas.width).map { alpha(mark.canvas, $0, middle) }
    XCTAssertTrue(row.contains(0))
    XCTAssertTrue(row.contains(255))
  }

  func testPhotographStaysAPicture() throws {
    let mark = try mark(picture(64, 40) { x, y in (UInt8(x * 4), UInt8(y * 6), 90, 255) })
    XCTAssertEqual([mark.canvas.width, mark.canvas.height], [64, 40])
    XCTAssertFalse(mark.isStencil)
  }

  func testPhotographWithRoundedCornersStaysAPicture() throws {
    let mark = try mark(picture(64, 40) { x, y in
      min(x, 63 - x) + min(y, 39 - y) < 4 ? (0, 0, 0, 0) : (90, 70, 50, 255)
    })
    XCTAssertFalse(mark.isStencil)
  }

  func testThinLineStaysWholeWhenMadeSmall() throws {
    // A 3 px line across a 500 px file, drawn 70 px wide: faint, but in every column.
    let source = try XCTUnwrap(Canvas(picture(500, 400) { _, y in
      (200..<203).contains(y) ? (0, 0, 0, 255) : (0, 0, 0, 0)
    }))
    let small = source.reduced(width: 70, height: 56)
    XCTAssertEqual([small.width, small.height], [70, 56])
    for x in 0..<70 {
      let ink = (0..<56).reduce(0) { $0 + Int(alpha(small, x, $1)) }
      XCTAssertEqual(ink, 255 * 3 * 56 / 400, accuracy: 3)
    }
  }

  func testMarkIsDrawnPixelForPixel() throws {
    let source = try picture(500, 400) { x, y in (x / 20 + y / 20) % 2 == 0 ? (0, 0, 0, 255) : (0, 0, 0, 0) }
    let mark = try XCTUnwrap(CompanyMarkProcessor.mark(source))
      .reduced(toFit: CGSize(width: 96, height: 34), scale: 3)
    XCTAssertEqual(mark.height, 102)
    XCTAssertLessThanOrEqual(mark.width, 288)
  }

  func testBalancedMarksStayInTheBoxAndSolidOnesAreSmaller() {
    let box = CGSize(width: 240, height: 100)
    for aspect in [0.4, 1, 3, 5, 12] as [CGFloat] {
      let thin = CompanyMarkProcessor.balancedSize(aspectRatio: aspect, coverage: 0.2, in: box)
      let solid = CompanyMarkProcessor.balancedSize(aspectRatio: aspect, coverage: 0.9, in: box)
      for size in [thin, solid] {
        XCTAssertEqual(size.width / size.height, aspect, accuracy: 0.001)
        XCTAssertLessThanOrEqual(size.width, box.width + 0.001)
        XCTAssertLessThanOrEqual(size.height, box.height + 0.001)
      }
      XCTAssertLessThanOrEqual(solid.height, thin.height)
    }
  }

  func testCoverageIsTheInkedShare() throws {
    let half = try picture(40, 20) { x, _ in x < 20 ? (0, 0, 0, 255) : (0, 0, 0, 0) }
    XCTAssertEqual(CompanyMarkProcessor.coverage(half), 0.5, accuracy: 0.02)
  }

  func testMarksOfAnyShapeKeepTheirShapeInsideTheBox() {
    let box = CGSize(width: 96, height: 30)
    for aspect in [0.4, 1, 1.24, 3, 10] as [CGFloat] {
      let size = CompanyMarkProcessor.size(aspectRatio: aspect, in: box)
      XCTAssertEqual(size.width / size.height, aspect, accuracy: 0.001)
      XCTAssertLessThanOrEqual(size.width, box.width + 0.001)
      XCTAssertLessThanOrEqual(size.height, box.height + 0.001)
    }
  }
}
