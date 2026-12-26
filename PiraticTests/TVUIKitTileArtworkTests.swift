//
//  TVUIKitTileArtworkTests.swift
//  PiraticTests
//
//  Drawn tiles go straight into the system's focus effect (`TVPosterView`, image views
//  with `adjustsImageWhenAncestorFocused`), which reads an image as 32-bit ARGB. On
//  2026-10-02 the app died on the CI tvOS simulator with EXC_BAD_ACCESS in
//  `vImageConvert_ARGB8888toPlanar8`, under `TVPosterView(image:)`, handed the grey
//  placeholder by the poster-size probe in `TVPageCellMetrics`.
//

#if os(tvOS)
import TVUIKit
import UIKit
import XCTest
@testable import PiraticUI

@MainActor
final class TVUIKitTileArtworkTests: XCTestCase {

  private let appearances = [UITraitCollection(userInterfaceStyle: .light),
                             UITraitCollection(userInterfaceStyle: .dark)]

  func testWideArtworkIsInstalledWhenTheCellGetsItsSize() throws {
    let cell = TVUIKitMediaItemCell(frame: .zero)
    let item = TVUIKitMediaItem(id: 1, caption: "Episode", badgeText: "4K")
    cell.configure(item)
    XCTAssertNil(cell.contentConfiguration)

    let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
    attributes.frame = CGRect(x: 0, y: 0, width: 400, height: 225)
    cell.frame = attributes.frame
    cell.apply(attributes)

    let configuration = try XCTUnwrap(cell.contentConfiguration as? TVMediaItemContentConfiguration)
    XCTAssertNotNil(configuration.image)
    XCTAssertNotNil(configuration.overlayView)
    XCTAssertEqual(configuration.badgeText, "4K")
  }

  /// The light plate was black, then see-through over its own shadow (Apple TV, 2026-12-26).
  func testLightPlaceholderIsLightAndOpaque() {
    let light = UITraitCollection(userInterfaceStyle: .light)
    var white: CGFloat = 0, plateAlpha: CGFloat = 0
    XCTAssertTrue(TVUIKitTileArtwork.quietFill(traits: light).getWhite(&white, alpha: &plateAlpha))
    XCTAssertGreaterThan(white, 0.8)
    XCTAssertEqual(plateAlpha, 1)
    let plate = TVUIKitTileArtwork.placeholder(size: CGSize(width: 32, height: 18), traits: light)
    XCTAssertEqual(alpha(of: plate, x: 16, y: 9), 1, accuracy: 0.01)
    for traits in appearances {
      let episode = TVUIKitTileArtwork.episodePlate(size: CGSize(width: 32, height: 18), traits: traits)
      XCTAssertEqual(alpha(of: episode, x: 16, y: 9), 1, accuracy: 0.01)
      XCTAssertEqual(alpha(of: episode, x: 0, y: 0), 1, accuracy: 0.01)
    }
  }

  /// A picture wider than the poster's 2:3 loses its sides in the lockup: the corners are
  /// cut from the part that is shown.
  func testRoundedCornersFollowTheShownPart() throws {
    let picture = TVUIKitTileArtwork.image(tint: .systemBlue, symbol: nil,
                                           size: CGSize(width: 300, height: 390), fillAlpha: 1)
    let rounded = TVFlatLookCorners.rounded(picture, aspect: 2.0 / 3.0, radius: 14 / 264)
    XCTAssertEqual(rounded.size, CGSize(width: 260, height: 390))
    XCTAssertEqual(try XCTUnwrap(rounded.cgImage).bitsPerPixel, 32)
    XCTAssertEqual(alpha(of: rounded, x: 1, y: 1), 0, accuracy: 0.05)
    XCTAssertEqual(alpha(of: rounded, x: 130, y: 195), 1, accuracy: 0.05)
    // The same picture in a square lockup is not handed the poster's copy.
    let square = TVFlatLookCorners.rounded(picture, aspect: 1, radius: 14 / 264)
    XCTAssertEqual(square.size, CGSize(width: 300, height: 300))
  }

  /// Opacity at a point of `image`, 0…1.
  private func alpha(of image: UIImage, x: CGFloat, y: CGFloat) -> CGFloat {
    var pixel: UInt8 = 0
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                            space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
    guard let context, let cgImage = image.cgImage else { return -1 }
    let scale = image.scale
    context.draw(cgImage, in: CGRect(x: -x * scale, y: (y * scale).rounded(.down) + 1 - CGFloat(cgImage.height),
                                     width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
    return CGFloat(pixel) / 255
  }

  /// The probe's sizes and the tile sizes, on both appearances: the placeholder is black
  /// or white at a twelfth, the monogram a grey disc — content with no colour in it.
  func testArtworkIsFourBytesAPixel() throws {
    var images: [(String, UIImage)] = [
      ("flat tile", TVUIKitTileArtwork.wide(tint: .systemBlue, symbol: "film")),
      ("gradient tile", TVUIKitTileArtwork.wide(tint: TVUIKitTileArtwork.tint(for: "Drama"),
                                                symbol: "drop", style: .gradient))
    ]
    for traits in appearances {
      let style = traits.userInterfaceStyle == .dark ? "dark" : "light"
      images += [
        ("\(style) placeholder", TVUIKitTileArtwork.placeholder(size: CGSize(width: 289, height: 433), traits: traits)),
        ("\(style) rounded placeholder", TVUIKitTileArtwork.placeholder(size: CGSize(width: 333, height: 333),
                                                                          cornerRadius: 12, traits: traits)),
        ("\(style) poster plate", TVUIKitTileArtwork.posterPlate(title: "Паника", size: CGSize(width: 260, height: 390),
                                                                  cornerRadius: 14, traits: traits)),
        ("\(style) monogram", TVUIKitTileArtwork.monogram(name: "Анна Петрова", diameter: 200, traits: traits))
      ]
    }
    for (name, image) in images {
      let cgImage = try XCTUnwrap(image.cgImage, name)
      XCTAssertEqual(cgImage.bitsPerPixel, 32,
                     "\(name): \(cgImage.bitsPerPixel) bits a pixel, \(cgImage.bitsPerComponent) a component, "
                       + "bitmap info \(cgImage.bitmapInfo.rawValue), \(String(describing: cgImage.colorSpace?.name))")
      XCTAssertGreaterThanOrEqual(cgImage.bytesPerRow, cgImage.width * 4, name)
    }
  }

  /// A TV channel's 4:3 card on the 16:9 still: the picture whole and full height, its
  /// outermost columns carried to the edges (a gradient plate stays one plate), drawn
  /// four bytes a pixel like every other tile.
  func testLetterboxedLogoKeepsThePictureAndExtendsItsEdges() throws {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let logo = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 180), format: format).image { renderer in
      let context = renderer.cgContext
      context.setFillColor(UIColor.red.cgColor)
      context.fill(CGRect(x: 0, y: 0, width: 1, height: 180))
      context.setFillColor(UIColor.blue.cgColor)
      context.fill(CGRect(x: 239, y: 0, width: 1, height: 180))
      context.setFillColor(UIColor.white.cgColor)
      context.fill(CGRect(x: 1, y: 0, width: 238, height: 180))
    }
    let tile = TVUIKitTileArtwork.letterboxed(logo, aspectRatio: 16 / 9)
    XCTAssertEqual(tile.size.width, 320)
    XCTAssertEqual(tile.size.height, 180)
    let cgImage = try XCTUnwrap(tile.cgImage)
    XCTAssertEqual(cgImage.bitsPerPixel, 32)
    XCTAssertEqual(try pixel(cgImage, x: 5, y: 90), [255, 0, 0], "left edge is the logo's first column")
    XCTAssertEqual(try pixel(cgImage, x: 314, y: 90), [0, 0, 255], "right edge is the logo's last column")
    XCTAssertEqual(try pixel(cgImage, x: 160, y: 90), [255, 255, 255], "the logo itself, uncropped, centred")

    // Already wider than the tile: bars above and below instead, still no crop.
    let wide = TVUIKitTileArtwork.letterboxed(TVUIKitTileArtwork.wide(tint: .systemBlue, symbol: nil),
                                              aspectRatio: 1)
    XCTAssertEqual(wide.size.width, wide.size.height)
  }

  /// The poster stand-in is `ArtworkPlate`'s: lit at the top and settled lower down, or the
  /// cover's own colours corner by corner. Attached as pictures, with the names that are
  /// hard to set (a long one, a long word).
  func testPosterPlateMatchesTheSharedPlate() throws {
    let size = CGSize(width: 260, height: 390)
    let dark = UITraitCollection(userInterfaceStyle: .dark)
    let grey = try XCTUnwrap(TVUIKitTileArtwork.posterPlate(size: size, traits: dark).cgImage)
    let top = try pixel(grey, x: grey.width / 2, y: 6)
    let bottom = try pixel(grey, x: grey.width / 2, y: grey.height - 6)
    XCTAssertGreaterThan(top[0], bottom[0] + 30)

    let colors = try XCTUnwrap(ArtworkColors(rawValue: "c02020,20c020,2020c0,c0c020"))
    let wash = try XCTUnwrap(TVUIKitTileArtwork.posterPlate(colors: colors, size: size, traits: dark).cgImage)
    let leading = try pixel(wash, x: 8, y: 8)
    let trailing = try pixel(wash, x: wash.width - 8, y: 8)
    XCTAssertGreaterThan(leading[0], leading[1], "red corner stays top leading")
    XCTAssertGreaterThan(trailing[1], trailing[0], "green corner stays top trailing")

    let word = "Человекоподобнейший"
    let hyphenated = TVUIKitTileArtwork.softHyphenated(word)
    XCTAssertTrue(hyphenated.contains("\u{00AD}"), "a Russian word breaks with a hyphen in any system language")
    XCTAssertEqual(hyphenated.replacingOccurrences(of: "\u{00AD}", with: ""), word)

    for traits in appearances {
      for (index, title) in ["Паника", "Звёздный путь: Странные новые миры",
                             "Человекоподобнейший", "Очень длинное название фильма, которое никак не помещается даже в четыре строки"].enumerated() {
        for tint in [nil, colors] {
          let plate = TVUIKitTileArtwork.posterPlate(title: title, colors: tint, size: size, cornerRadius: 14, traits: traits)
          XCTAssertEqual(plate.size, size)
          let attachment = XCTAttachment(image: plate)
          attachment.name = "plate-\(index)-\(traits.userInterfaceStyle == .dark ? "dark" : "light")-\(tint == nil ? "grey" : "colours")"
          attachment.lifetime = .keepAlways
          add(attachment)
        }
      }
    }
  }

  /// RGB of one pixel of a premultiplied BGRA bitmap.
  private func pixel(_ image: CGImage, x: Int, y: Int) throws -> [UInt8] {
    let data = try XCTUnwrap(image.dataProvider?.data as Data?)
    let offset = y * image.bytesPerRow + x * 4
    return [data[offset + 2], data[offset + 1], data[offset]]
  }

  /// The crash path itself: a poster view built around the placeholder, sized and laid
  /// out the way `TVPageCellMetrics.measurePoster` does it.
  func testPosterViewTakesThePlaceholder() {
    for traits in appearances {
      for size in [CGSize(width: 289, height: 433), CGSize(width: 333, height: 333), CGSize(width: 640, height: 360)] {
        let poster = TVPosterView(image: TVUIKitTileArtwork.placeholder(size: size, traits: traits))
        poster.contentSize = size
        poster.title = "Ag"
        poster.frame = CGRect(origin: .zero, size: poster.intrinsicContentSize)
        poster.layoutIfNeeded()
        XCTAssertGreaterThan(poster.contentView.frame.width, 1, "\(size)")
      }
    }
  }
}
#endif
