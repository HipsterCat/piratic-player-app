//
//  PlayLaunchingStateTests.swift
//  PiraticTests
//
//  Per-item spinner on tvOS Play: only the pressed card spins, and start / finish /
//  error / cancel all restore the Play glyph.
//

import XCTest
import PiraticUI
@testable import Piratic

@MainActor
final class PlayLaunchingStateTests: XCTestCase {

  private var state: PlayLaunchingState!

  override func setUp() async throws {
    state = PlayLaunchingState()
    PlayLaunchingState.shared.finish()
  }

  override func tearDown() async throws {
    PlayLaunchingState.shared.finish()
  }

  func testOnlyTheTappedItemShowsTheSpinner() {
    state.begin(cardID: 7)
    XCTAssertTrue(state.isLaunching(id: 7))
    XCTAssertFalse(state.isLaunching(id: 8))
    XCTAssertEqual(state.focusGlyph(.play, forID: 7), .loading)
    XCTAssertEqual(state.focusGlyph(.play, forID: 8), .play)
    XCTAssertEqual(state.focusGlyph(.follow, forID: 7), .follow)
  }

  func testResolvedEpisodeSpinsTheSameCardAndTheEpisodeTile() {
    state.begin(cardID: 11, itemID: 42)
    XCTAssertTrue(state.isLaunching(id: 11))
    XCTAssertTrue(state.isLaunching(id: 42))
    XCTAssertFalse(state.isLaunching(id: 12))
    XCTAssertEqual(state.focusGlyph(.play, forID: 42), .loading)
  }

  func testFinishRestoresThePlayGlyph() {
    state.begin(itemID: 7)
    XCTAssertEqual(state.focusGlyph(.play, forID: 7), .loading)
    state.finish()
    XCTAssertFalse(state.isLaunching(id: 7))
    XCTAssertEqual(state.focusGlyph(.play, forID: 7), .play)
    XCTAssertFalse(state.isLaunching)
  }

  func testCancelClearsTheSpinner() {
    state.begin(cardID: 1, itemID: 2)
    state.finish()
    XCTAssertFalse(state.isLaunching(id: 1))
    XCTAssertFalse(state.isLaunching(id: 2))
  }

  func testErrorClearsTheSpinner() {
    state.begin(itemID: 9)
    state.finish()
    XCTAssertFalse(state.isLaunching(id: 9))
    XCTAssertEqual(state.focusGlyph(.play, forID: 9), .play)
  }

  func testHeroPlayIsItsOwnId() {
    state.begin(heroID: 100)
    XCTAssertTrue(state.isLaunching(id: 100))
    XCTAssertFalse(state.isLaunching(id: 101))
    state.finish()
    XCTAssertFalse(state.isLaunching(id: 100))
  }

  func testLauncherPublishesPendingIdsToTheSharedState() {
    let launcher = PlaybackLauncher.shared
    launcher.cancel()
    XCTAssertFalse(PlayLaunchingState.shared.isLaunching)

    let ticket = launcher.beginResolving(cardID: 55, inHero: false, cancelLookup: {})
    XCTAssertNotNil(ticket)
    XCTAssertTrue(PlayLaunchingState.shared.isLaunching(id: 55))
    XCTAssertEqual(PlayLaunchingState.shared.focusGlyph(.play, forID: 55), .loading)
    XCTAssertEqual(PlayLaunchingState.shared.focusGlyph(.play, forID: 56), .play)

    launcher.cancel()
    XCTAssertFalse(PlayLaunchingState.shared.isLaunching(id: 55))
    XCTAssertEqual(PlayLaunchingState.shared.focusGlyph(.play, forID: 55), .play)
  }

  func testHeroResolvingPublishesHeroId() {
    let launcher = PlaybackLauncher.shared
    launcher.cancel()
    XCTAssertNotNil(launcher.beginResolving(cardID: 3, inHero: true, cancelLookup: {}))
    XCTAssertTrue(PlayLaunchingState.shared.isLaunching(id: 3))
    launcher.endResolving(UUID())
    // A stale ticket does not clear the press; cancel does.
    XCTAssertTrue(PlayLaunchingState.shared.isLaunching(id: 3))
    launcher.cancel()
    XCTAssertFalse(PlayLaunchingState.shared.isLaunching)
  }

  // MARK: A row of «Выберите версию»

  func testFailedSourceSaysSoOnItsRow() async throws {
    let loader = VersionRowLoader()
    loader.press("filmix", navigation: nil, resolve: { .failed("нет видео") }, present: { _ in XCTFail("nothing to play") })
    XCTAssertEqual(loader.loadingID, "filmix")
    try await waitUntil { loader.loadingID == nil }
    XCTAssertEqual(loader.failure(of: "filmix"), "нет видео")
    XCTAssertNil(loader.failure(of: "kinopub"))
  }

  func testSecondPressAndClosingDropTheWait() async throws {
    let loader = VersionRowLoader()
    let slow: @MainActor () async -> PlaybackAlternatives.Outcome = {
      try? await Task.sleep(for: .milliseconds(50))
      return .failed("late")
    }
    loader.press("filmix", navigation: nil, resolve: slow, present: { _ in XCTFail("dropped") })
    loader.press("filmix", navigation: nil, resolve: slow, present: { _ in XCTFail("dropped") })
    XCTAssertNil(loader.loadingID)
    loader.press("filmix", navigation: nil, resolve: slow, present: { _ in XCTFail("dropped") })
    loader.press("rezka", navigation: nil, resolve: slow, present: { _ in XCTFail("dropped") })
    XCTAssertEqual(loader.loadingID, "rezka")
    loader.cancel()
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertNil(loader.loadingID)
    XCTAssertNil(loader.failure(of: "filmix"))
    XCTAssertNil(loader.failure(of: "rezka"))
  }

  private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
    for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertTrue(condition())
  }
}
