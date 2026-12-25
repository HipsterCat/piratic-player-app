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
}
#endif
