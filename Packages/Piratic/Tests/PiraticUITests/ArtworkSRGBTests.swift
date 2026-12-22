import CoreGraphics
import Nuke
import XCTest
@testable import PiraticUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class ArtworkSRGBTests: XCTestCase {

  func testEveryArtworkRequestConvertsToSRGB8() throws {
    let url = try XCTUnwrap(URL(string: "https://example.com/poster.jpg"))
    let full = Artwork.request(url)
    XCTAssertTrue(full.processors.contains { $0.identifier == ArtworkSRGB.identifier },
                  "full-resolution decode still converts HDR/P3")
    let poster = Artwork.request(url, size: CGSize(width: 260, height: 390), mode: .fit)
    XCTAssertTrue(poster.processors.contains { $0.identifier == ArtworkSRGB.identifier })
    let logo = Artwork.request(url, size: Artwork.logoDecodeSize, mode: .logo)
    XCTAssertTrue(logo.processors.contains { $0.identifier == ArtworkSRGB.identifier })
    let fill = Artwork.request(url, size: CGSize(width: 1920, height: 1080), mode: .fillTop)
    XCTAssertTrue(fill.processors.contains { $0.identifier == ArtworkSRGB.identifier })
  }

  func testDisplayP3ImageBecomes8BitSRGB() throws {
    let source = try XCTUnwrap(p3Image(width: 8, height: 4, bitsPerComponent: 8, transparentRight: false))
    XCTAssertTrue(ArtworkSRGB.needsConvert(source))
    let converted = try XCTUnwrap(ArtworkSRGB.cgImage(of: Artwork.srgb8(platformImage(source))))
    XCTAssertEqual(converted.bitsPerComponent, 8)
    XCTAssertEqual(converted.colorSpace?.name, CGColorSpace.sRGB)
    XCTAssertFalse(ArtworkSRGB.needsConvert(converted))
  }

  func testSixteenBitHDRImageBecomes8BitSRGB() throws {
    let source = try XCTUnwrap(p3Image(width: 8, height: 4, bitsPerComponent: 16, transparentRight: false))
    XCTAssertGreaterThan(source.bitsPerComponent, 8)
    let converted = try XCTUnwrap(ArtworkSRGB.cgImage(of: Artwork.srgb8(platformImage(source))))
    XCTAssertEqual(converted.bitsPerComponent, 8)
    XCTAssertEqual(converted.colorSpace?.name, CGColorSpace.sRGB)
  }

  func testTransparentLogoKeepsAlpha() throws {
    let source = try XCTUnwrap(p3Image(width: 8, height: 4, bitsPerComponent: 16, transparentRight: true))
    XCTAssertTrue(ArtworkSRGB.hasAlpha(source))
    let converted = try XCTUnwrap(ArtworkSRGB.cgImage(of: Artwork.srgb8(platformImage(source))))
    XCTAssertEqual(converted.bitsPerComponent, 8)
    XCTAssertEqual(converted.colorSpace?.name, CGColorSpace.sRGB)
    XCTAssertTrue(ArtworkSRGB.hasAlpha(converted))
    let pixels = rgba8(converted)
    // Left column is opaque red; right column was never filled — alpha 0.
    XCTAssertGreaterThan(pixels[3], 200, "opaque logo lettering keeps alpha")
    let right = (4 * 4)
    XCTAssertLessThan(pixels[right + 3], 20, "cut-out stays transparent")
  }

  func testAlreadySRGB8IsLeftAlone() throws {
    let source = try XCTUnwrap(srgb8Image(width: 4, height: 2, alpha: false))
    XCTAssertFalse(ArtworkSRGB.needsConvert(source))
    let converted = try XCTUnwrap(ArtworkSRGB.cgImage(of: Artwork.srgb8(platformImage(source))))
    XCTAssertEqual(converted.bitsPerComponent, 8)
    XCTAssertEqual(converted.colorSpace?.name, CGColorSpace.sRGB)
  }

  // MARK: - Fixtures

  private func platformImage(_ cgImage: CGImage) -> PlatformImage {
#if os(macOS)
    NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
#else
    UIImage(cgImage: cgImage, scale: 1, orientation: .up)
#endif
  }

  private func p3Image(width: Int, height: Int, bitsPerComponent: Int,
                       transparentRight: Bool) -> CGImage? {
    let space = CGColorSpace(name: CGColorSpace.displayP3)!
    let alpha: CGImageAlphaInfo = transparentRight ? .premultipliedLast : .noneSkipLast
    let order: CGBitmapInfo = bitsPerComponent == 16 ? .byteOrder16Little : .byteOrder32Big
    let bitmapInfo = alpha.rawValue | order.rawValue
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent,
      bytesPerRow: 0, space: space, bitmapInfo: bitmapInfo
    ) else { return nil }
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    let filled = transparentRight ? width / 2 : width
    context.fill(CGRect(x: 0, y: 0, width: filled, height: height))
    return context.makeImage()
  }

  private func srgb8Image(width: Int, height: Int, alpha: Bool) -> CGImage? {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let alphaInfo: CGImageAlphaInfo = alpha ? .premultipliedLast : .noneSkipLast
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: space, bitmapInfo: alphaInfo.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else { return nil }
    context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  private func rgba8(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    out.withUnsafeMutableBytes { buffer in
      let context = CGContext(
        data: buffer.baseAddress, width: image.width, height: image.height,
        bitsPerComponent: 8, bytesPerRow: image.width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
      )
      context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return out
  }
}
