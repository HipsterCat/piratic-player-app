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
    let host = NSHostingView(rootView: TrailerVideoLayer(player: player, isResting: false))
    host.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
    host.layoutSubtreeIfNeeded()
    let box = try XCTUnwrap(firstBox(in: host))
    let video = box.video
    let shown = box.alphaValue

    host.rootView = TrailerVideoLayer(player: player, isResting: true)
    host.layoutSubtreeIfNeeded()
    XCTAssertTrue(box.video.isResting)
    XCTAssertEqual(box.alphaValue, shown, "a paused trailer keeps its frame over the still")

    host.rootView = TrailerVideoLayer(player: player, isResting: false)
    host.layoutSubtreeIfNeeded()
    XCTAssertTrue(firstBox(in: host) === box)
    XCTAssertTrue(box.video === video)
    XCTAssertTrue(video.player === player)
    XCTAssertFalse(box.video.isResting)
  }

  func testASeenTrailerComesBackWithoutAFade() {
    func box(isResting: Bool) -> TrailerCropHostView {
      TrailerCropHostView(video: TrailerLayerHostView(player: player, gravity: .resizeAspectFill),
                          player: player, gravity: .resizeAspectFill, isResting: isResting)
    }
    XCTAssertFalse(box(isResting: true).video.fadesIn)
    XCTAssertTrue(box(isResting: false).video.fadesIn)
  }
}
#endif
