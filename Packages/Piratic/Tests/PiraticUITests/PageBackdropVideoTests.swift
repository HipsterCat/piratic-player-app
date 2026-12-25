//
//  PageBackdropVideoTests.swift
//
//  When the Apple TV title page's poster gives way to the trailer behind it.
//

#if os(tvOS)
import AVFoundation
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
}
#endif
