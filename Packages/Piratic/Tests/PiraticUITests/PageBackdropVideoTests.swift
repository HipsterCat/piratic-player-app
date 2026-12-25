//
//  PageBackdropVideoTests.swift
//
//  When the Apple TV title page's poster gives way to the trailer behind it, and when a
//  changed backdrop still has to load its picture.
//

#if os(tvOS)
import AVFoundation
import SwiftUI
import XCTest
@testable import PiraticUI

@MainActor
final class PageBackdropVideoTests: XCTestCase {

  private func stage(front key: String) -> PageBackdropStage {
    let stage = PageBackdropStage()
    stage.setFront(key)
    stage.publish(PageBackdrop(id: key, imageURLs: []))
    return stage
  }

  func testShowsOnlyFromTheFirstFrameUntilTheTrailerEnds() {
    let stage = stage(front: "a")
    stage.setVideo(AVPlayer(), for: "a")
    XCTAssertFalse(stage.isVideoShowing(for: "a"))
    stage.noteVideo(showing: true, for: "a")
    XCTAssertTrue(stage.isVideoShowing(for: "a"))
    stage.setVideo(nil, for: "a")
    XCTAssertFalse(stage.isVideoShowing(for: "a"))
  }

  func testAPageThatComesBackWaitsForItsNewLayer() {
    let stage = stage(front: "a")
    stage.setVideo(AVPlayer(), for: "a")
    stage.noteVideo(showing: true, for: "a")
    stage.setFront("b")
    stage.publish(PageBackdrop(id: "b", imageURLs: []))
    XCTAssertFalse(stage.isVideoShowing(for: "a"))
    stage.noteVideo(showing: true, for: "a")
    XCTAssertFalse(stage.isVideoShowing(for: "a"), "a layer fading out does not count")
    stage.setFront("a")
    stage.noteVideo(showing: true, for: "a")
    XCTAssertTrue(stage.isVideoShowing(for: "a"))
  }

  /// A first visit: the poster's address arrives while the picture is still downloading.
  func testANewPlaceholderDoesNotStandInForThePictureStillLoading() throws {
    let picture = try XCTUnwrap(URL(string: "https://example.com/wide.jpg"))
    let poster = try XCTUnwrap(URL(string: "https://example.com/poster.jpg"))
    let first = PageBackdrop(id: "a", imageURLs: [picture])
    let withPoster = PageBackdrop(id: "a", imageURLs: [picture], placeholderURLs: [poster])

    var shown = PageBackdropHost.Shown(backdrop: first, image: nil, wash: nil)
    XCTAssertFalse(shown.hasPicture(of: withPoster), "the picture has to be asked for again")
    shown.image = Image(systemName: "photo")
    XCTAssertTrue(shown.hasPicture(of: withPoster))
    XCTAssertFalse(shown.hasPicture(of: PageBackdrop(id: "a", imageURLs: [poster])))
    XCTAssertFalse(shown.hasPicture(of: PageBackdrop(id: "b", imageURLs: [picture])))
  }

  /// The picture decides light or dark, and the text over either reads.
  func testTheMeshIsAsLightAsItsPicture() throws {
    for (name, color, isLight) in [("sky", UIColor(red: 0.5, green: 0.75, blue: 0.95, alpha: 1), true),
                                   ("night", UIColor(red: 0.05, green: 0.06, blue: 0.2, alpha: 1), false),
                                   ("red", UIColor(red: 0.8, green: 0.1, blue: 0.1, alpha: 1), false)] {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 36), format: format).image {
        color.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 64, height: 36))
      }
      let mesh = try XCTUnwrap(ArtworkMesh(image: XCTUnwrap(image.cgImage)))
      XCTAssertEqual(mesh.isLight, isLight, name)
      XCTAssertEqual(mesh.cells.count, 9)
      for cell in mesh.toned(light: true) { XCTAssertGreaterThan(cell.luminance, 0.65, name) }
      for cell in mesh.toned(light: false) { XCTAssertLessThan(cell.contrastLuminance, 0.065, name) }
    }
  }

  /// «Без фона» and a page with no picture leave the scheme to the appearance; a light
  /// picture turns the page light only once it is in.
  func testThePageSchemeFollowsTheBackdrop() {
    let pale = ArtworkColors(rawValue: "ddeeff,ddeeff,ddeeff,ddeeff")
    let colors = PageBackdrop(id: "a", imageURLs: [], usesColors: true, meshColors: pale)
    XCTAssertEqual(PageBackdropHost.Shown(backdrop: colors).pageScheme, .dark)
    XCTAssertEqual(PageBackdropHost.Shown(backdrop: colors, isSettled: true).pageScheme, .light)
    XCTAssertNil(PageBackdropHost.Shown(backdrop: PageBackdrop(id: "a", imageURLs: []), isSettled: true).pageScheme)
    var plain = colors
    plain.plainDetails = true
    XCTAssertNil(PageBackdropHost.Shown(backdrop: plain, isSettled: true).pageScheme)
  }
}
#endif
