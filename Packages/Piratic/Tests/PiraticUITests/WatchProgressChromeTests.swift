import XCTest
@testable import PiraticUI
import KinoPubBackend
import PiraticMedia

final class LandscapeTimeBadgeTests: XCTestCase {

  func testWatchedFlagBeatsAHighFraction() {
    let badge = LandscapeTimeBadge(durationSeconds: 7200, progress: 0.5, isWatched: true)
    guard case .watched = badge?.kind else {
      return XCTFail("expected watched, got \(String(describing: badge?.kind))")
    }
  }

  /// Watched is 85% (`WatchProgress.watchedFraction`, kino.pub's rule): 84% of a
  /// two-hour title is still a resume with time left on the chip, 93% is watched.
  func testEightyFourPercentIsStillInProgress() {
    let watch = WatchProgress(position: 0.84 * 7200, duration: 7200)
    XCTAssertTrue(watch.isResumable)
    let badge = LandscapeTimeBadge(
      durationSeconds: 7200,
      progress: watch.resumeFraction,
      isWatched: false
    )
    guard case .inProgress = badge?.kind else {
      return XCTFail("expected inProgress, got \(String(describing: badge?.kind))")
    }
  }

  func testNinetyThreePercentIsWatched() {
    let watch = WatchProgress(position: 0.93 * 7200, duration: 7200)
    XCTAssertFalse(watch.isResumable)
    let badge = LandscapeTimeBadge(
      durationSeconds: 7200,
      progress: watch.resumeFraction,
      isWatched: watch.isFinished
    )
    guard case .watched = badge?.kind else {
      return XCTFail("expected watched, got \(String(describing: badge?.kind))")
    }
  }

  /// 10s into an hour is started. The old 0.02 floor hid the chip until ~72s.
  func testJustStartedIsInProgress() {
    let watch = WatchProgress(position: WatchProgress.startedSeconds, duration: 3600)
    let badge = LandscapeTimeBadge(
      durationSeconds: 3600,
      progress: watch.resumeFraction,
      isWatched: false
    )
    guard case .inProgress = badge?.kind else {
      return XCTFail("expected inProgress, got \(String(describing: badge?.kind))")
    }
  }

  func testNilProgressIsUnwatched() {
    let badge = LandscapeTimeBadge(durationSeconds: 3600, progress: nil, isWatched: false)
    guard case .unwatched = badge?.kind else {
      return XCTFail("expected unwatched, got \(String(describing: badge?.kind))")
    }
  }

  /// macOS rest: duration off, watched check stays (checklist).
  func testMacRestHidesDurationKeepsWatched() {
    let badge = LandscapeTimeBadge(
      durationSeconds: 3600, progress: nil, isWatched: true, includeDuration: false)
    guard case .watched(let total) = badge?.kind else {
      return XCTFail("expected watched, got \(String(describing: badge?.kind))")
    }
    XCTAssertEqual(total, "")
  }

  /// macOS rest: unwatched with no progress has no duration chip until hover.
  func testMacRestHidesUnwatchedDuration() {
    let badge = LandscapeTimeBadge(
      durationSeconds: 3600, progress: nil, isWatched: false, includeDuration: false)
    XCTAssertNil(badge)
  }
}

// `TVUIKitMediaItem` lives behind `#if os(tvOS)`, so these cases cannot compile on the
// macOS runner `swift test` uses.
#if os(tvOS)
final class TVUIKitMediaItemStatusTests: XCTestCase {

  func testResumeFractionPaintsInProgressWithoutAPercentFloor() {
    let watch = WatchProgress(position: WatchProgress.startedSeconds, duration: 3600)
    let card = MediaCard(id: 1, posterURL: "", title: "A",
                         progress: watch.resumeFraction,
                         video: 1)
    let status = TVUIKitMediaItem.status(for: card)
    guard case .inProgress(let value) = status else {
      return XCTFail("expected inProgress, got \(status)")
    }
    XCTAssertEqual(value, watch.resumeFraction)
  }

  func testWatchedIsWatchedEvenWithAStaleFraction() {
    let card = MediaCard(id: 1, posterURL: "", title: "A",
                         progress: 0.5,
                         video: 1,
                         isWatched: true)
    XCTAssertEqual(TVUIKitMediaItem.status(for: card), .watched)
  }

  func testSeriesWithoutAChosenVideoDoesNotPaintAResumeBar() {
    let card = MediaCard(id: 1, posterURL: "", title: "A",
                         progress: 0.5,
                         isSeries: true)
    XCTAssertEqual(TVUIKitMediaItem.status(for: card), .ready)
  }

  func testPlayableCardGetsFocusPlayGlyph() {
    let card = MediaCard(id: 1, posterURL: "", title: "A",
                         landscapeImageURL: "https://example.com/w.jpg",
                         video: 1)
    let item = TVUIKitMediaItem(card: card)
    XCTAssertEqual(item.focusGlyph, .play)
  }

  func testContinueWatchingShowsTheTitleAtRestAndTheEpisodeOnFocus() {
    var card = MediaCard(id: 1, posterURL: "", title: "Сериал",
                         landscapeImageURL: "https://example.com/w.jpg",
                         overlayLabel: "S2 E7: Игра началась",
                         video: 7, season: 2, isSeries: true, primaryAction: .play)
    card.overlayNamesVideo = true
    card.continuePeekHint = "Недосмотрено"
    let item = TVUIKitMediaItem(card: card)
    XCTAssertEqual(item.caption, "Сериал")
    XCTAssertEqual(item.focusedCaption, "S2 E7: Игра началась ∙ Сериал")
  }

  func testContinueWatchingFilmShowsTheTitleNotTheUnfinishedReason() {
    var card = MediaCard(id: 1, posterURL: "", title: "Фильм",
                         landscapeImageURL: "https://example.com/w.jpg",
                         overlayLabel: "Left unfinished",
                         video: 1, primaryAction: .play)
    card.continuePeekHint = "Left unfinished"
    let item = TVUIKitMediaItem(card: card)
    XCTAssertEqual(item.caption, "Фильм")
    XCTAssertNil(item.focusedCaption)
  }

  /// A row saved by an older build: the reason in the overlay, no hint, only the date.
  func testSavedContinueWatchingFilmWithoutAHintShowsTheTitle() {
    var card = MediaCard(id: 1, posterURL: "", title: "Фильм",
                         landscapeImageURL: "https://example.com/w.jpg",
                         overlayLabel: "Left unfinished",
                         video: 1, primaryAction: .play)
    card.continueWatchingActivityDate = Date(timeIntervalSince1970: 1)
    let item = TVUIKitMediaItem(card: card)
    XCTAssertEqual(item.caption, "Фильм")
    XCTAssertNil(item.focusedCaption)
  }

  func testContinueWatchingVersionedFilmShowsTheVersionOnFocus() {
    var card = MediaCard(id: 1, posterURL: "", title: "Spider-Man",
                         landscapeImageURL: "https://example.com/w.jpg",
                         overlayLabel: "IMAX", offeredName: "IMAX",
                         video: 2, primaryAction: .play)
    card.overlayNamesVideo = true
    card.continuePeekHint = "Недосмотрено"
    let item = TVUIKitMediaItem(card: card)
    XCTAssertEqual(item.caption, "Spider-Man")
    XCTAssertEqual(item.focusedCaption, "IMAX ∙ Spider-Man")
  }
}

final class TVUIKitEpisodeRailItemTests: XCTestCase {
  func testEpisodeRailKeepsWorkerStillKinoPubFallbackAndPlayGlyph() {
    let unique = URL(string: "https://proxy.test/img/thumbnail/by/kinopub/50?w=600&s=1&e=1")!
    let kinopub = URL(string: "https://m.staticpop.net/thumb/101.jpg")!
    let backdrop = URL(string: "https://example.com/backdrop.jpg")!
    let wide = URL(string: "https://m.staticpop.net/poster/item/wide/50.jpg")!
    let item = TVUIKitMediaItem.episodeRail(
      id: 101,
      uniqueStill: unique,
      kinopubStill: kinopub,
      backdrop: backdrop,
      fallbackBackdrop: wide,
      caption: "1. Pilot",
      status: .ready,
      timeLabel: "42m",
      focusGlyph: .play,
      isNowPlaying: true)
    XCTAssertEqual(item.imageURL, unique)
    XCTAssertEqual(item.fallbackImageURL, kinopub)
    XCTAssertEqual(item.backdropImageURL, backdrop)
    XCTAssertEqual(item.fallbackBackdropImageURL, wide)
    XCTAssertEqual(item.focusGlyph, .play)
    XCTAssertEqual(item.symbol, "play.rectangle.on.rectangle")
    XCTAssertTrue(item.isNowPlaying)
    XCTAssertTrue(item.showsPlayingBadge)
    XCTAssertEqual(item.caption, "1. Pilot")
  }

  func testNowPlayingRingIsOnlyAtRest() {
    XCTAssertTrue(TVUIKitNowPlayingChrome.drawsRing(isNowPlaying: true, isFocused: false))
    XCTAssertFalse(TVUIKitNowPlayingChrome.drawsRing(isNowPlaying: true, isFocused: true),
                   "focused, the system halo is the one outline")
    XCTAssertFalse(TVUIKitNowPlayingChrome.drawsRing(isNowPlaying: false, isFocused: false))
    XCTAssertFalse(TVUIKitNowPlayingChrome.drawsRing(isNowPlaying: false, isFocused: true))
    XCTAssertFalse(TVUIKitNowPlayingChrome.drawsRing(isNowPlaying: true, isFocused: false, showsBadge: true),
                   "an episode says «Играет» instead")
  }
}
#endif
