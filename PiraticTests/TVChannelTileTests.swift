//
//  TVChannelTileTests.swift
//  PiraticTests
//
//  How the TV page draws a channel, and what the player makes of one. The list and the guide
//  behind them are tested in `FeatureLiveTVCoreTests`.
//

import FeatureLiveTVCore
import KinoPubBackend
#if os(tvOS)
import PiraticUI
#endif
import XCTest
@testable import Piratic

@MainActor
final class TVChannelTileTests: XCTestCase {
#if os(tvOS)
  func testBundledLogosAreTheTiles() {
    let cbs = TVChannelCatalog.channels.first { $0.id == 80 }!
    XCTAssertEqual(TVChannelsView.logo(for: cbs), .bundled("cbs-sports"))
    // Mark+focus-BG remains a supported logo kind even though no channel uses it now.
    XCTAssertEqual(TVPageLogo.bundledMark(logo: "cbs-sports_logo", focusBackground: "cbs-sports_bg"),
                   .bundledMark(logo: "cbs-sports_logo", focusBackground: "cbs-sports_bg"))
  }

  /// Caption stays the programme when focused (no channel-name / logo swap under the tile).
  func testChannelTileKeepsProgramWhenFocused() {
    let channel = TVChannel(id: 27, title: "ESPN 1",
                            logo: "https://example/espn.png", stream: "https://example/live.m3u8")
    let onAir = EPGProgram(title: "LIVE: COLLEGE BASKETBALL",
                           start: Date().addingTimeInterval(-600),
                           stop: Date().addingTimeInterval(600))
    let withProgram = TVChannelsView.tile(for: channel, onAir: onAir)
    // The «LIVE:» mark becomes the system live badge; the title is the programme alone.
    XCTAssertEqual(withProgram.title, "COLLEGE BASKETBALL")
    XCTAssertNotNil(withProgram.broadcast?.liveText)
    XCTAssertEqual(withProgram.broadcast?.elapsed ?? 0, 0.5, accuracy: 0.01)
    XCTAssertTrue(withProgram.plays)
    XCTAssertNil(withProgram.focusedTitle)
    XCTAssertNil(withProgram.subtitle)
    XCTAssertFalse(withProgram.subtitleOnFocus)

    let idle = TVChannelsView.tile(for: channel, onAir: nil)
    XCTAssertEqual(idle.title, "ESPN 1")
    XCTAssertNil(idle.broadcast)
    XCTAssertNil(idle.focusedTitle)
    XCTAssertNil(idle.subtitle)
    XCTAssertFalse(idle.subtitleOnFocus)
  }

  /// The page's tile is the Mac's: the programme's picture over the logo, the programme and
  /// the channel under it.
  func testGridTileShowsTheProgrammesPictureAndTheChannel() {
    let channel = TVChannel(id: 27, title: "ESPN 1", logo: "https://example/espn.png", stream: "")
    let now = Date()
    let picture = URL(string: "https://example/frame.jpg")!
    let onAir = EPGProgram(title: "Basketball", start: now.addingTimeInterval(-600),
                           stop: now.addingTimeInterval(600), picture: picture)
    let tile = TVChannelsView.gridTile(for: channel, onAir: onAir, at: now)
    XCTAssertEqual(tile.title, "Basketball")
    XCTAssertEqual(tile.subtitle, "ESPN 1")
    XCTAssertEqual(tile.picture, picture)
    XCTAssertNotNil(tile.logo)
    XCTAssertNil(tile.broadcast?.liveText, "a recording is not live")
    XCTAssertFalse(tile.plays, "nothing to play without a stream")

    let idle = TVChannelsView.gridTile(for: channel, onAir: nil, at: now)
    XCTAssertEqual(idle.title, "ESPN 1")
    XCTAssertNil(idle.subtitle)
    XCTAssertNil(idle.picture)
  }
#endif

  /// Live playback reports nothing, and has no Up Next or episodes: every gate in the
  /// player reads `watchMode == .media`, so `.live` must stay a mode of its own.
  func testLiveIsNotMediaPlayback() {
    XCTAssertNotEqual(WatchMode.live, WatchMode.media)
    let channel = TVChannel(id: 7, title: "Channel 7", stream: "https://cdn.example/live.m3u8")
    let route = Route.livePlayer(channel, token: UUID())
    XCTAssertTrue(route.isPlayerRoute)
    XCTAssertNotEqual(route, Route.livePlayer(channel, token: UUID()), "a fresh Select is a fresh request")
  }
}
