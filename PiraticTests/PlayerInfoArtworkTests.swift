//
//  PlayerInfoArtworkTests.swift
//  PiraticTests
//
//  The Info tab's poster is the same worker route cards and Details use — never
//  kino.pub's raw file first — and an episode still stays the episode's own cover.
//

import XCTest
import PiraticMedia
import PiraticMetadata
import PiraticUI
@testable import Piratic

final class PlayerInfoArtworkTests: XCTestCase {

  private let kinopubPoster = URL(string: "https://m.staticpop.net/poster/item/big/124447.jpg")!
  private let still = URL(string: "https://m.staticpop.net/thumb/item/124447.jpg")!
  private let worker = URL(string: "https://worker.test")!
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    CoverArtworkPreferences.set(.russian)
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: worker), pixelWidth: 780)
  }

  override func tearDown() {
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: nil), pixelWidth: 0)
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  /// «Надежда» / a multi-version film: Info asks the worker poster first, kino.pub next
  /// — the same ladder as a card of that title.
  func testAMovieInfoPosterMatchesTheCardCover() {
    let film = movie(title: "Надежда", edition: "48 fps")
    let context = MediaContext(item: film)
    let candidates = PlayerInfoArtwork.candidates(from: context)
    let card = MediaCard(id: 124447, posterURL: kinopubPoster.absoluteString, title: "Надежда",
                         imdbID: 903_747, kinopoiskID: 1_234_567)
    XCTAssertEqual(candidates.first, card.coverLadder.first)
    XCTAssertEqual(candidates.first, PlayerInfoArtwork.posterURL(for: film))
    XCTAssertTrue(candidates.contains(kinopubPoster),
                  "kino.pub stays the outage fallback, as on a card")
    XCTAssertNotEqual(candidates.first, kinopubPoster)
  }

  func testASingleVersionMovieUsesTheSamePosterRoute() {
    let film = movie(title: "Dune")
    let first = PlayerInfoArtwork.candidates(from: MediaContext(item: film)).first
    XCTAssertEqual(first, CoverArtwork.workerPosterURL(kinopubID: 124447, imdb: 903_747,
                                                       kinopoisk: 1_234_567).flatMap(URL.init(string:)))
  }

  /// An episode is its own still, then the show's worker poster — never the series
  /// poster instead of the frame (prd, 2026-09-28).
  func testAnEpisodeStillLeadsThenTheShowPoster() {
    let show = movie(title: "Ted Lasso")
    var showEntity = show
    showEntity.kind = .show
    let episode = MediaEntity(kind: .episode, title: "Pilot", seasonNumber: 1, episodeNumber: 1,
                              artwork: ArtworkSet(still: still))
    let candidates = PlayerInfoArtwork.candidates(
      from: MediaContext(item: episode, parent: showEntity))
    XCTAssertEqual(candidates.first, still)
    XCTAssertEqual(candidates.dropFirst().first, PlayerInfoArtwork.posterURL(for: showEntity))
  }

  /// Info shows the frame of the episode's tile, not the one the guides gave the context.
  func testTheTilesStillLeadsTheContextsOwn() {
    let tile = URL(string: "https://worker.test/img/thumbnail/by/kinopub/1?w=600&s=1&e=5")!
    let episode = MediaEntity(kind: .episode, title: "Pilot", seasonNumber: 1, episodeNumber: 5,
                              artwork: ArtworkSet(still: still))
    let candidates = PlayerInfoArtwork.candidates(from: MediaContext(item: episode), still: [tile])
    XCTAssertEqual(Array(candidates.prefix(2)), [tile, still])
  }

  func testImdbIdsDropTheTtPrefix() {
    XCTAssertEqual(PlayerInfoArtwork.imdbNumber("tt0903747"), 903_747)
    XCTAssertEqual(PlayerInfoArtwork.imdbNumber("903747"), 903_747)
    XCTAssertNil(PlayerInfoArtwork.imdbNumber(nil))
    XCTAssertNil(PlayerInfoArtwork.imdbNumber("tt"))
  }

  private func movie(title: String, edition: String? = nil) -> MediaEntity {
    MediaEntity(kind: .movie, ids: [
      ExternalID(.kinopub, "124447"),
      ExternalID(.imdb, "tt0903747"),
      ExternalID(.kinopoisk, "1234567"),
    ], title: title, edition: edition,
    artwork: ArtworkSet(poster: kinopubPoster, still: still))
  }
}
