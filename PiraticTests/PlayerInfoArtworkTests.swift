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

  override func setUp() {
    CoverLanguageForTests.set(.russian)
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: worker), pixelWidth: 780)
  }

  override func tearDown() {
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: nil), pixelWidth: 0)
    CoverLanguageForTests.set(nil)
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

  /// «Изменить закладку» draws the poster of the row it was opened from, not kino.pub's file
  /// («Джимми»: Russian in the list, English in the sheet, 2026-12-27).
  @MainActor
  func testTheBookmarkSheetDrawsTheRowsPoster() {
    // Made on first use, and it sets the real worker over `setUp`'s.
    _ = AppContext.shared
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: worker), pixelWidth: 780)
    let card = MediaCard(id: 124447, posterURL: kinopubPoster.absoluteString, title: "Джимми",
                         imdbID: 903_747, kinopoiskID: 1_234_567)
    XCTAssertEqual(BookmarkSubject(card: card).posters, card.coverLadder)
    XCTAssertEqual(BookmarkSubject(card: card).posters.first?.host, "worker.test")

    let external = ExternalTitle(tmdbID: 99_999_901, isSeries: true) // no such title: no picture edits
    let arabic = "https://image.tmdb.org/t/p/w500/x.jpg"
    let kept = LocalBookmark(itemID: external.itemID, title: "Рассвет Воут", year: 2027, posterURL: arabic, isSeries: true)
    let page = external.item(title: "Рассвет Воут", originalTitle: nil, year: 2027, posterURL: arabic)
    for posters in [BookmarkSubject(local: kept).posters, BookmarkSubject(item: page).posters] {
      XCTAssertEqual(posters.map(\.absoluteString),
                     ["https://worker.test/img/poster/by/tmdb/tv/99999901?w=780", arabic])
    }
  }

  /// A wide card (Continue Watching) has a still: the sheet's upright frame takes the poster.
  func testTheBookmarkSheetTakesThePosterOfAWideCard() {
    let card = MediaCard(id: 124447, posterURL: still.absoluteString, title: "T", landscapeImageURL: still.absoluteString)
    XCTAssertEqual(BookmarkSubject(card: card).posters.first?.path, "/img/poster/by/kinopub/124447")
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
