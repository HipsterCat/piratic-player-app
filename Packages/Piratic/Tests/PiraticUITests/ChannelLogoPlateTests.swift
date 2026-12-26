import CoreGraphics
import XCTest
@testable import PiraticUI

final class ChannelLogoPlateTests: XCTestCase {
  /// A 200×100 logo: transparent unless `opaque`, with `marks` filled in.
  private func logo(opaque: Bool = false, marks: [(CGRect, (CGFloat, CGFloat, CGFloat))]) throws -> CGImage {
    let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    if opaque {
      context.setFillColor(red: 0, green: 0, blue: 0.5, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    }
    for (rect, color) in marks {
      context.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
      context.fill(rect)
    }
    return try XCTUnwrap(context.makeImage())
  }

  func testOpaqueLogoKeepsItsOwnPlate() throws {
    XCTAssertNil(ChannelLogoPlate.plate(for: try logo(opaque: true, marks: [])))
  }

  func testDarkMarkGetsLightPlate() throws {
    let plate = try XCTUnwrap(ChannelLogoPlate.plate(for: try logo(marks: [(CGRect(x: 40, y: 20, width: 120, height: 60), (0.05, 0.05, 0.05))])))
    XCTAssertGreaterThan(plate.red, 0.8)
  }

  func testColourfulMidToneMarkGetsLightPlate() throws {
    let plate = try XCTUnwrap(ChannelLogoPlate.plate(for: try logo(marks: [(CGRect(x: 40, y: 20, width: 120, height: 60), (0.9, 0.1, 0.1))])))
    XCTAssertGreaterThan(plate.green, 0.8)
  }

  func testWhiteAndRedMarkGetsDeepRedPlate() throws {
    let plate = try XCTUnwrap(ChannelLogoPlate.plate(for: try logo(marks: [
      (CGRect(x: 40, y: 20, width: 120, height: 45), (1, 1, 1)),
      (CGRect(x: 40, y: 65, width: 120, height: 15), (0.9, 0.1, 0.1))
    ])))
    XCTAssertGreaterThan(plate.red, plate.green * 3)
    XCTAssertLessThan(plate.red, 0.5)
  }

  /// «555»: red digits inside thin white rings. The rings are the outline, so the plate is
  /// dark, but a deep red one swallowed the red digits (Sasha 2026-12-17, iptv-org Россия).
  func testRedBodyInWhiteRingGetsNeutralDarkPlate() throws {
    let plate = try XCTUnwrap(ChannelLogoPlate.plate(for: try logo(marks: [
      (CGRect(x: 40, y: 20, width: 120, height: 60), (1, 1, 1)),
      (CGRect(x: 44, y: 24, width: 112, height: 52), (0.85, 0.15, 0.15))
    ])))
    XCTAssertLessThan(plate.red, 0.3)
    XCTAssertEqual(plate.red, plate.green, accuracy: 0.02)
  }

  func testWhiteMarkGetsDarkNeutralPlate() throws {
    let plate = try XCTUnwrap(ChannelLogoPlate.plate(for: try logo(marks: [(CGRect(x: 40, y: 20, width: 120, height: 60), (1, 1, 1))])))
    XCTAssertLessThan(plate.red, 0.3)
    XCTAssertEqual(plate.red, plate.green, accuracy: 0.02)
  }

  func testHalfPaleHalfDeepMarkGetsMidPlate() throws {
    let plate = try XCTUnwrap(ChannelLogoPlate.plate(for: try logo(marks: [
      (CGRect(x: 40, y: 20, width: 60, height: 60), (0.95, 0.9, 0.6)),
      (CGRect(x: 100, y: 20, width: 60, height: 60), (0.2, 0.1, 0.05))
    ])))
    XCTAssertEqual(plate.red, ChannelLogoPlate.Color.mid.red, accuracy: 0.01)
  }

  func testSmoothEdgeIsStretchedNoisyEdgeIsFlat() throws {
    XCTAssertNil(ChannelLogoPlate.flatEdge(of: try logo(opaque: true, marks: []), columns: true))
    var stripes: [(CGRect, (CGFloat, CGFloat, CGFloat))] = []
    for row in stride(from: 0, to: 100, by: 4) {
      stripes.append((CGRect(x: 0, y: row, width: 200, height: 2), (0.4, 0.5, 0.9)))
    }
    let flat = try XCTUnwrap(ChannelLogoPlate.flatEdge(of: try logo(opaque: true, marks: stripes), columns: true))
    XCTAssertGreaterThan(flat.blue, flat.red)
  }

  /// The guide's pictures are 4:3. A trophy as tall as its white picture stands whole on
  /// white; one the crop leaves whole, and a photograph, still fill the tile.
  func testOnlyALogoTheCropWouldCutKeepsItsGround() throws {
    func picture(_ marks: [CGRect], sides: CGFloat = 1) throws -> CGImage {
      let context = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
      context.setFillColor(red: sides, green: sides, blue: sides, alpha: 1)
      context.fill(CGRect(x: 0, y: 0, width: 60, height: 150))
      context.setFillColor(red: 0, green: 0, blue: 0.5, alpha: 1)
      marks.forEach { context.fill($0) }
      return try XCTUnwrap(context.makeImage())
    }
    let tall = CGRect(x: 150, y: 15, width: 100, height: 270)
    let short = CGRect(x: 100, y: 60, width: 200, height: 180)
    let ground = try XCTUnwrap(ChannelLogoPlate.groundOfCutMark(in: try picture([tall]), aspectRatio: 16 / 9))
    XCTAssertGreaterThan(ground.red, 0.98)
    XCTAssertNil(ChannelLogoPlate.groundOfCutMark(in: try picture([short]), aspectRatio: 16 / 9))
    XCTAssertNil(ChannelLogoPlate.groundOfCutMark(in: try picture([tall], sides: 0.4), aspectRatio: 16 / 9))
    XCTAssertNil(ChannelLogoPlate.groundOfCutMark(in: try picture([tall]), aspectRatio: 4 / 3))
  }
}
