//
//  PausedHeroVideoTests.swift
//
//  A trailer paused because the banner scrolled away keeps its view: making a new
//  `AVPlayerView` was most of a 70 ms frame each time Home came back to its top.
//

#if os(macOS)
import AVFoundation
import SwiftUI
import XCTest
@testable import PiraticUI

@MainActor
final class PausedHeroVideoTests: XCTestCase {
  private let player = AVPlayer()

  private func firstBox(in view: NSView) -> TrailerCropHostView? {
    if let box = view as? TrailerCropHostView { return box }
    return view.subviews.lazy.compactMap { self.firstBox(in: $0) }.first
  }

  func testTheSameVideoViewComesBack() throws {
    let host = NSHostingView(rootView: TrailerVideoLayer(player: player, isShown: true))
    host.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
    host.layoutSubtreeIfNeeded()
    let box = try XCTUnwrap(firstBox(in: host))
    let video = box.video

    host.rootView = TrailerVideoLayer(player: player, isShown: false)
    host.layoutSubtreeIfNeeded()
    XCTAssertFalse(box.isVideoShown)
    XCTAssertTrue(box.video.isResting, "nothing is read from a video out of sight")

    host.rootView = TrailerVideoLayer(player: player, isShown: true)
    host.layoutSubtreeIfNeeded()
    XCTAssertTrue(firstBox(in: host) === box)
    XCTAssertTrue(box.video === video)
    XCTAssertTrue(video.player === player)
    XCTAssertTrue(box.isVideoShown)
    XCTAssertFalse(box.video.isResting)
  }

  func testAVideoPutInOutOfSightStartsHidden() {
    let box = TrailerCropHostView(video: TrailerLayerHostView(player: player, gravity: .resizeAspectFill),
                                  player: player, gravity: .resizeAspectFill, isVideoShown: false)
    XCTAssertTrue(box.video.isResting)
    box.layoutSubtreeIfNeeded()
    XCTAssertEqual(box.alphaValue, 0)
  }
}
#endif
