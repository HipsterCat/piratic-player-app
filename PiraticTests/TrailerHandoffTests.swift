//
//  TrailerHandoffTests.swift
//  PiraticTests
//
//  The one trailer player moves from the Home banner to a title page only for the same
//  title (`TrailerPreviewModel`); another title gets its own trailer.
//

import AVFoundation
import PiraticMetadata
import XCTest
@testable import Piratic

@MainActor
final class TrailerHandoffTests: XCTestCase {

  private let film = URL(string: "https://trailers.invalid/film.m3u8")!
  private let series = URL(string: "https://trailers.invalid/series.m3u8")!
  private var home: TrailerPreviewModel!
  private var details: TrailerPreviewModel!

  override func setUp() async throws {
    TrailerPreviewModel.isSessionSoundOn = false
    home = TrailerPreviewModel()
    home.surface = .home
    details = TrailerPreviewModel()
    home.start(url: film, itemID: 1)
    try XCTSkipIf(home.player == nil, "Autoplay is held on this machine")
  }

  override func tearDown() async throws {
    TrailerPreviewModel.isSessionSoundOn = false
    details?.stop()
    home?.stop()
    details = nil
    home = nil
  }

  func testSameTitleTakesTheLivePlayer() {
    let live = home.player
    XCTAssertTrue(details.adoptLiveIfPossible(itemID: 1))
    XCTAssertTrue(details.player === live)
    XCTAssertEqual(details.currentURL, film)
  }

  /// «Король гольфа» opened after the Spider-Man banner played Spider-Man's trailer.
  func testAnotherTitlePlaysItsOwnTrailer() {
    let live = home.player
    XCTAssertFalse(details.adoptLiveIfPossible(itemID: 2))
    XCTAssertFalse(details.adoptLiveIfPossible(itemID: 2, url: series))
    details.start(url: series, itemID: 2)
    XCTAssertNotNil(details.player)
    XCTAssertFalse(details.player === live)
    XCTAssertEqual(details.currentURL, series)
    XCTAssertNil(home.player)
  }

  func testBannerTakesItsOwnTrailerBack() {
    details.start(url: series, itemID: 2)
    let other = details.player
    home.cancelHoldAndResume()
    XCTAssertNotNil(home.player)
    XCTAssertFalse(home.player === other)
    XCTAssertEqual(home.currentURL, film)
    XCTAssertNil(details.player)
  }

  /// The banner turning to its next title while the last one's frame is still held.
  func testNextTitleOnTheSameSurfaceReplacesTheTrailer() {
    let first = home.player
    home.pauseAndHold()
    home.start(url: series, itemID: 2)
    XCTAssertFalse(home.player === first)
    XCTAssertEqual(home.currentURL, series)
  }

  /// Sound turned on in the bar was off again after full screen (Sasha, 2027-01-01).
  func testFullScreenGivesTheSoundBackAsItWas() throws {
    let player = try XCTUnwrap(home.player)
    // Never touched in the hero: heard in full screen only.
    home.setFullScreen(true)
    XCTAssertFalse(player.isMuted)
    home.setFullScreen(false)
    XCTAssertTrue(player.isMuted)
    XCTAssertTrue(home.isMuted)
    // Turned on in the hero: still on.
    home.chooseSound(on: true)
    home.setFullScreen(true)
    home.setFullScreen(false)
    XCTAssertFalse(player.isMuted)
    XCTAssertFalse(home.isMuted)
    // Muted by the full-screen player's own control: stays muted.
    home.setFullScreen(true)
    player.isMuted = true
    home.setFullScreen(false)
    XCTAssertTrue(player.isMuted)
    XCTAssertTrue(home.isMuted)
  }

  /// The speaker's choice is for every trailer, but one still loading behind the picture is
  /// not heard yet, and muting in full screen takes the choice back (Sasha, 2027-01-01).
  func testSoundChoiceOutlivesTheTrailer() throws {
    home.chooseSound(on: true)
    XCTAssertFalse(home.isMuted)
    details.start(url: series, itemID: 2)
    XCTAssertTrue(TrailerPreviewModel.isSessionSoundOn)
    let next = try XCTUnwrap(details.player)
    XCTAssertTrue(next.isMuted, "Not on screen yet")
    details.setFullScreen(true)
    details.setFullScreen(false)
    XCTAssertFalse(next.isMuted)
    details.setFullScreen(true)
    next.isMuted = true
    details.setFullScreen(false)
    XCTAssertFalse(TrailerPreviewModel.isSessionSoundOn)
  }

  func testSoundChoiceSkipsTheTrailersRow() throws {
    home.chooseSound(on: true)
    details.followsSessionSound = false
    details.start(url: series, itemID: 2)
    details.setFullScreen(true)
    details.setFullScreen(false)
    XCTAssertTrue(details.isMuted)
  }

  /// The bar's speaker stood over a plain still (Sasha, 2026-12-25): a trailer
  /// counts as showing only with a frame on screen.
  func testReadyWithoutAFrameIsNotShowing() throws {
    let player = try XCTUnwrap(home.player)
    XCTAssertFalse(home.isShowing)
    home.noteFrameShown(true, of: AVPlayer())
    XCTAssertFalse(home.isFrameShown, "Another player's frame")
    home.noteFrameShown(true, of: player)
    XCTAssertTrue(home.isFrameShown)
    XCTAssertFalse(home.isShowing, "The item is not ready yet")
    home.stop()
    XCTAssertFalse(home.isFrameShown)
  }

  /// Opened from the banner and watched to its end on the title page: neither page keeps it.
  func testEndedTrailerLeavesBothSurfaces() async throws {
    XCTAssertTrue(details.adoptLiveIfPossible(itemID: 1))
    XCTAssertNotNil(home.player)
    let item = try XCTUnwrap(details.player?.currentItem)
    NotificationCenter.default.post(name: .AVPlayerItemDidPlayToEndTime, object: item)
    for _ in 0..<50 where details.player != nil { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertNil(details.player)
    XCTAssertNil(home.player)
  }

  /// TVOE's logo is always the first seconds: no start lands on it, whatever address the
  /// stream comes from and whatever start came with it (Sasha, 2026-12-25).
  func testTVOENeverStartsOnItsLogo() throws {
    let video = "6b2d1dca24f17d94de7f9c5e"
    for link in ["https://hls.cdn.tvoe.live/videos/\(video)/hls/0/master.m3u8",
                 "https://api.piratic.app/v1/trailers/hls/\(video)/0/master.m3u8"] {
      let url = try XCTUnwrap(URL(string: link))
      for given in [nil, 0, 3, 7] as [Double?] {
        let start = HeroTrailerSource.start(for: url, from: given.map { CMTime(seconds: $0, preferredTimescale: 600) })
        XCTAssertEqual(start?.seconds ?? 0, HeroTrailerSource.tvoeIntro, accuracy: 0.01, "\(link) from \(String(describing: given))")
      }
      let later = HeroTrailerSource.start(for: url, from: CMTime(seconds: 9, preferredTimescale: 600))
      XCTAssertEqual(later?.seconds ?? 0, 9, accuracy: 0.01)
    }
    XCTAssertNil(HeroTrailerSource.start(for: film, from: nil))
  }

  /// Given away before it was ready, a trailer comes back at its source's start, and one
  /// taken over by the title page keeps the seek it was waiting for.
  func testStartIsKeptAcrossHandoffs() {
    let start = CMTime(seconds: 4, preferredTimescale: 600)
    home.stop()
    home.start(url: series, itemID: 2, resumeAt: start)
    XCTAssertEqual(home.pendingStart, start)
    details.start(url: film, itemID: 1)
    XCTAssertNil(home.player)
    home.cancelHoldAndResume()
    XCTAssertEqual(home.currentURL, series)
    XCTAssertEqual(home.pendingStart, start)
    XCTAssertTrue(details.adoptLiveIfPossible(itemID: 2))
    XCTAssertEqual(details.pendingStart, start)
    XCTAssertNil(home.pendingStart)
  }

  /// A server that does not deliver gives way to the title's next trailer on another one,
  /// and is not asked again (ivi dropped every request, Sasha, 2026-12-26).
  func testDeadSourceGivesWayToTheNext() async throws {
    home.stop()
    let dead = URL(string: "http://127.0.0.1:9/dead.mp4")!
    let sameServer = HeroTrailerStream(url: URL(string: "http://127.0.0.1:9/other.mp4")!)
    let next = HeroTrailerStream(url: series, hasSound: false)
    home.start(url: dead, itemID: 3, hasSound: true, alternatives: [sameServer, next])
    XCTAssertEqual(home.currentURL, dead)
    for _ in 0..<250 where home.currentURL == dead { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(home.currentURL, series)
    XCTAssertFalse(home.hasSound)
    home.stop()
    home.start(url: dead, itemID: 3, alternatives: [])
    XCTAssertNil(home.player, "Given up on a moment ago")
  }

  /// The bar's spinner is for a trailer that stopped while watched, not for the first loading.
  func testFirstLoadingHasNoSpinner() {
    XCTAssertTrue(home.isPreparing)
    XCTAssertFalse(home.isReloading)
    home.stop()
    XCTAssertFalse(home.isPreparing)
  }

  /// ivi's silent background cut leads, as the worker lists it; the others are its fallback.
  func testWorkersOrderIsKept() throws {
    let silent = HeroTrailerRef(source: "ivi", url: film, hasSound: false, startSeconds: 0, expires: nil, language: "ru")
    let sounded = HeroTrailerRef(source: "start", url: series, hasSound: true, startSeconds: 3, expires: nil, language: "ru")
    func pick(_ play: [HeroTrailerRef]) -> HeroTrailerStream? {
      HeroTrailerSource.pick(TrailerOptions(play: play, all: play, choice: .automatic))
    }
    XCTAssertEqual(pick([silent, sounded])?.url, film)
    XCTAssertEqual(pick([silent, sounded])?.alternatives.map(\.url), [series])
    XCTAssertEqual(pick([silent])?.url, film)
    XCTAssertNil(pick([]))
  }

  /// The rail's cards of the services' trailers: whose each is, no file numbers, no namesakes.
  func testRailNamesTheServicesTrailers() throws {
    func trailer(_ source: String, _ file: String, _ name: String?) throws -> HeroTrailerRef {
      HeroTrailerRef(source: source, url: try XCTUnwrap(URL(string: "https://example.com/\(file)")), hasSound: true,
                     startSeconds: 0, expires: nil, language: "ru", name: name)
    }
    let list = [try trailer("start", "a.m3u8", nil), try trailer("start", "b.m3u8", nil),
                try trailer("filmru", "c", "19487757109862"), try trailer("ivi", "d.mp4", "Тизер")]
    let cards = MediaItemModel.railVideos(list, of: list)
    let word = "Trailer".localized
    XCTAssertEqual(cards.map(\.name), [word, "\(word) 2", word, "Тизер"])
    XCTAssertEqual(cards.map(\.site), ["START", "START", "Film.ru", "Иви"])
    XCTAssertEqual(cards.map(\.isHLS), [true, true, false, false])
    XCTAssertEqual(Set(cards.map(\.key)).count, 4)
    XCTAssertEqual(MediaItemModel.railVideos([list[1]], of: list).first?.key, cards[1].key, "A key is the same on every ask")
    let timed = MediaItemModel.railVideos(list, of: list, lengths: [list[3].url: 42])
    XCTAssertEqual(timed.map(\.seconds), [nil, nil, nil, 42])
  }

  /// Two asks at once: the later one had ivi's clip in time, the earlier still waited for it.
  func testALateClipIsNotShownTwice() throws {
    func trailer(_ source: String) throws -> HeroTrailerRef {
      HeroTrailerRef(source: source, url: try XCTUnwrap(URL(string: "https://example.com/\(source).mp4")), hasSound: true,
                     startSeconds: 0, expires: nil, language: "ru")
    }
    let list = [try trailer("ivi"), try trailer("filmru")]
    let shown = MediaItemModel.railVideos([list[0]], of: list)
    let late = MediaItemModel.lateVideos(MediaItemModel.railVideos(list, of: list), besides: shown)
    XCTAssertEqual((shown + late).map(\.key), ["ivi-0", "filmru-0"])
  }
}
