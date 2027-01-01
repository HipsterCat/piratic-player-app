//
//  CoverArtworkTests.swift
//

import XCTest
import Nuke
import PiraticMetadata
@testable import PiraticUI

final class CoverArtworkTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let big = "https://m.staticpop.net/poster/item/big/1.jpg"
  private let small = "https://m.staticpop.net/poster/item/small/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"

  private var savedCover: Any?
  private var savedLanguage: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    savedLanguage = UserDefaults.standard.object(forKey: "selectedLanguage")
    UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
  }

  override func tearDown() {
    restore(CoverArtworkPreferences.languageKey, savedCover)
    restore("selectedLanguage", savedLanguage)
  }

  /// Never the Kinopoisk file: for new titles it is the English one-sheet (Sasha,
  /// «Раскопки», 2026-12-07). Without a worker, kino.pub's own file stays.
  func testWithoutAWorkerKinoPubCoversStayAsTheyAre() {
    CoverArtworkPreferences.set(.russian)
    XCTAssertEqual(CoverArtwork.resolve(url: medium, kinopoiskID: 322), medium)
    XCTAssertEqual(CoverArtwork.resolve(url: small, kinopoiskID: 322), small)
    XCTAssertEqual(CoverArtwork.resolve(url: wide, kinopoiskID: 322), wide)
    CoverArtworkPreferences.set(.english)
    XCTAssertEqual(CoverArtwork.resolve(url: big, kinopoiskID: 322), big)
  }

  func testTheTitleIdComesFromTheKinoPubPosterPath() {
    XCTAssertEqual(CoverArtwork.kinopubID(ofPoster: "https://m.staticpop.net/poster/item/medium/129352.jpg"), 129352)
    XCTAssertNil(CoverArtwork.kinopubID(ofPoster: "https://m.staticpop.net/poster/item/medium/x.jpg"))
  }

  /// Unset is Russian whatever the interface language (Sasha 2026-11-29: English only when asked).
  func testAnUnsetChoiceIsRussian() {
    for code in ["ru", "en", "de", "ru_US"] {
      UserDefaults.standard.set(code, forKey: "selectedLanguage")
      XCTAssertEqual(CoverArtworkPreferences.language, .russian, code)
    }
    UserDefaults.standard.removeObject(forKey: "selectedLanguage")
    XCTAssertEqual(CoverArtworkPreferences.language, .russian)
  }

  /// A TMDB-only title's card asks for its poster in the cover language, not the interface's.
  func testATMDBOnlyPosterFollowsTheCoverLanguage() {
    let route = "https://worker.example/img/poster/by/tmdb/tv/259878?w=454"
    func shown(_ poster: String) -> String {
      MediaCard(id: -1_000_519_757, posterURL: poster, title: "", primaryAction: .openDetail).coverURL
    }
    CoverArtworkPreferences.set(.russian)
    XCTAssertEqual(shown(route + "&lang=en"), route)
    XCTAssertEqual(shown(route), route)
    CoverArtworkPreferences.set(.english)
    XCTAssertEqual(shown(route), route + "&lang=en")
    let backdrop = URL(string: "https://worker.example/img/backdrop/by/tmdb/tv/259878?w=1920")!
    XCTAssertEqual(CoverArtwork.inCoverLanguage(backdrop), backdrop)
  }

  func testAnExplicitChoiceOutlivesTheAppLanguage() {
    CoverArtworkPreferences.set(.english)
    UserDefaults.standard.set("ru", forKey: "selectedLanguage")
    XCTAssertEqual(CoverArtworkPreferences.language, .english)
  }

  private func restore(_ key: String, _ value: Any?) {
    if let value {
      UserDefaults.standard.set(value, forKey: key)
    } else {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
}

final class CardArtworkLadderTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"
  private let kinopoisk = "https://kinopoiskapiunofficial.tech/images/posters/kp/16497.jpg"
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
  }

  override func tearDown() {
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  /// «Иностранная интрига» on Mac Home: the wide backdrop was cropped into the poster
  /// tile while the Kinopoisk cover loaded. A vertical card tries vertical covers only.
  func testAPosterCardNeverTriesTheBackdrop() {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 1, posterURL: medium, title: "Иностранная интрига",
                         backdropURL: wide, kinopoiskID: 16497)
    XCTAssertEqual(card.artworkLadder.map(\.absoluteString), [medium])
  }

  func testEnglishPosterCardTriesItsKinoPubCoverOnce() {
    CoverArtworkPreferences.set(.english)
    let card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide, kinopoiskID: 16497)
    XCTAssertEqual(card.artworkLadder.map(\.absoluteString), [medium])
  }

  func testAWideCardKeepsTheBackdropAsTheLastResort() {
    let still = "https://example.com/still.jpg"
    var card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide,
                         landscapeImageURL: still)
    card.fallbackLandscapeURL = "https://example.com/thumb.jpg"
    XCTAssertEqual(card.artworkLadder.map(\.absoluteString),
                   [still, "https://example.com/thumb.jpg", wide])
  }

  /// An announced episode with no still wears the series' backdrop, else kino.pub's wide.
  func testAnEpisodeWithoutAStillFallsBackOnTheSeriesPictures() {
    let backdrop = "https://example.com/backdrop.jpg"
    func ladder(_ still: String?) -> [String] {
      MediaCard(unavailableEpisodeID: -1, number: 4, title: nil, episodeLabel: nil, dateLabel: nil,
                stillURL: still, backdropURLs: [backdrop, wide]).artworkLadder.map(\.absoluteString)
    }
    XCTAssertEqual(ladder(nil), [backdrop, wide])
    XCTAssertEqual(ladder("https://example.com/still.jpg"), ["https://example.com/still.jpg", backdrop, wide])
  }
}

/// kino.pub's CDN went down (2026-11-26): every vertical cover now asks the worker.
final class WorkerPosterRouteTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"
  private let kinopoisk = "https://kinopoiskapiunofficial.tech/images/posters/kp/16497.jpg"
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: URL(string: "https://worker.test")),
                                 pixelWidth: 780)
  }

  override func tearDown() {
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: nil), pixelWidth: 0)
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  func testAPosterAsksTheWorkerAndUsesKinoPubDuringAnOutage() throws {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide,
                         kinopoiskID: 16497)
    let ladder = card.artworkLadder.map(\.absoluteString)
    XCTAssertEqual(ladder.count, 2)
    XCTAssertEqual(Array(ladder.dropFirst()), [medium])
    XCTAssertEqual(card.directCoverURL, ladder[0])
    let worker = try XCTUnwrap(URLComponents(string: ladder[0]))
    XCTAssertEqual(worker.host, "worker.test")
    XCTAssertEqual(worker.path, "/img/poster/by/kinopub/1")
    let query = Dictionary(uniqueKeysWithValues: (worker.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(query["w"], "780")
    XCTAssertEqual(query["lang"], "ru")
    XCTAssertEqual(query["kinopoisk"], "16497")
    XCTAssertNil(query["src"])
    XCTAssertEqual(card.coverURL, ladder[0])
  }

  @MainActor
  func testEditingArtworkRefreshesOnlyThatTitlesWorkerURLs() throws {
    let id = Int.random(in: 10_000_000...99_999_999)
    let card = MediaCard(id: id, posterURL: medium, title: "Edited")
    let other = MediaCard(id: 1, posterURL: medium, title: "Other")
    let before = card.coverLadder
    let otherBefore = other.coverLadder

    CoverArtwork.refreshTitle(id)

    XCTAssertNotEqual(card.coverLadder.first, before.first)
    XCTAssertEqual(card.coverLadder.dropFirst(), before.dropFirst())
    XCTAssertEqual(other.coverLadder, otherBefore)
    let url = try XCTUnwrap(card.coverLadder.first)
    let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    XCTAssertEqual(query.first(where: { $0.name == "w" })?.value, "780")
    XCTAssertNotNil(query.first(where: { $0.name == "edit" })?.value)
  }

  /// Picking a picture gives the worker's address a new token and leaves a source's own file alone.
  @MainActor
  func testOnlyWorkerAddressesCarryTheEditToken() throws {
    let id = -Int.random(in: 2_000_000_000...2_900_000_000)
    CoverArtwork.refreshTitle(id)
    let file = URL(string: "https://image.tmdb.org/t/p/w500/x.jpg")
    XCTAssertEqual(CoverArtwork.editedURL(file, titleID: id), file)
    let route = CoverArtwork.workerPosterURL(tmdb: "movie/603", titleID: id).flatMap(URL.init(string:))
    let again = try XCTUnwrap(CoverArtwork.editedURL(route, titleID: id))
    XCTAssertEqual(again, route)
    XCTAssertEqual(again.query?.components(separatedBy: "edit=").count, 2)
  }

  func testAWorkerRouteIsResolvedIntoTheCoverLanguage() {
    CoverArtworkPreferences.set(.russian)
    let route = "https://worker.test/img/poster/by/kinopub/1?w=500"
    XCTAssertEqual(CoverArtwork.resolve(url: route + "&lang=en", kinopoiskID: nil), route)
    CoverArtworkPreferences.set(.english)
    XCTAssertEqual(CoverArtwork.workerPosterURL(tmdb: "movie/603", titleID: -1_000_001_206),
                   "https://worker.test/img/poster/by/tmdb/movie/603?w=780&lang=en")
  }

  func testEnglishCoversAskTheWorkerInEnglish() throws {
    CoverArtworkPreferences.set(.english)
    let card = MediaCard(id: 1, posterURL: medium, title: "T")
    let worker = try XCTUnwrap(URLComponents(string: card.coverURL))
    XCTAssertTrue(worker.queryItems?.contains(URLQueryItem(name: "lang", value: "en")) == true)
  }

  /// A download made by an older build stored the Kinopoisk one-sheet: English for
  /// «Раскопки». It asks the worker by the title id like every other card.
  func testAStoredKinopoiskPosterAsksTheWorker() throws {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 129352, posterURL: kinopoisk, title: "Раскопки")
    let worker = try XCTUnwrap(URLComponents(string: card.coverURL))
    XCTAssertEqual(worker.path, "/img/poster/by/kinopub/129352")
    XCTAssertTrue(worker.queryItems?.contains(URLQueryItem(name: "lang", value: "ru")) == true)
    XCTAssertEqual(CoverArtwork.resolve(url: "https://m.staticpop.net/poster/item/small/129352.jpg", kinopoiskID: 1),
                   CoverArtwork.workerPosterURL(kinopubID: 129352, kinopoisk: 1))
  }

  func testArtThatIsNotAKinoPubPosterStaysDirect() {
    let card = MediaCard(id: 1, posterURL: wide, title: "T")
    XCTAssertEqual(card.coverURL, wide)
  }
}

final class WorkerWideCardTests: XCTestCase {
  private let medium = "https://m.staticpop.net/poster/item/medium/1.jpg"
  private let wide = "https://m.staticpop.net/poster/item/wide/1.jpg"
  private var savedCover: Any?

  override func setUp() {
    savedCover = UserDefaults.standard.object(forKey: CoverArtworkPreferences.languageKey)
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: URL(string: "https://worker.test")),
                                 pixelWidth: 780, widePixelWidth: 1280)
  }

  override func tearDown() {
    CoverArtwork.configureWorker(TitleImageRoute(baseURL: nil), pixelWidth: 0)
    if let savedCover {
      UserDefaults.standard.set(savedCover, forKey: CoverArtworkPreferences.languageKey)
    } else {
      UserDefaults.standard.removeObject(forKey: CoverArtworkPreferences.languageKey)
    }
  }

  /// Sasha 2026-11-26: a wide title card is cover by language › backdrop › kino.pub wide.
  func testATitleWideCardAsksTheWorkerWideCardChain() throws {
    let card = MediaCard(id: 1, posterURL: medium, title: "T", backdropURL: wide,
                         landscapeImageURL: wide)
    let ladder = card.artworkLadder.map(\.absoluteString)
    XCTAssertEqual(Array(ladder.dropFirst()), [wide])
    let worker = try XCTUnwrap(URLComponents(string: ladder[0]))
    XCTAssertEqual(worker.path, "/img/cover/by/kinopub/1")
    let query = Dictionary(uniqueKeysWithValues: (worker.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    XCTAssertEqual(query["w"], "1280")
    XCTAssertEqual(query["wide"], "1")
    XCTAssertEqual(query["kinopoisk"], nil)
  }

  func testAnEpisodeStillStaysAsItIs() {
    let still = "https://example.com/still.jpg"
    let card = MediaCard(id: 1, posterURL: medium, title: "T", landscapeImageURL: still)
    XCTAssertEqual(card.landscapeArtworkURL, still)
  }

  func testFilmPreviewReusesTheSameRussianWorkerCoverAsTheShelf() throws {
    CoverArtworkPreferences.set(.russian)
    let card = MediaCard(id: 1, posterURL: medium, title: "Film", landscapeImageURL: wide,
                         hoverStillURL: "https://m.staticpop.net/thumb/0/1/hash/still.jpg",
                         video: 1, imdbID: 9042)
    let peek = MediaCardContextPreviewSpec.from(card: card, surface: .shelf)
    XCTAssertEqual(peek.artworkURLs, card.artworkLadder)
    XCTAssertTrue(peek.reusesShelfArtwork)
    let artwork = try XCTUnwrap(URLComponents(string: peek.url?.absoluteString ?? ""))
    XCTAssertEqual(artwork.path, "/img/cover/by/kinopub/1")
    XCTAssertTrue(artwork.queryItems?.contains(URLQueryItem(name: "lang", value: "ru")) == true)
    XCTAssertTrue(artwork.queryItems?.contains(URLQueryItem(name: "imdb", value: "tt0009042")) == true)
  }

  func testAPlainFilmKeepsItsCoverUnderThePointer() {
    let card = MediaCard(id: 1, posterURL: medium, title: "Film", landscapeImageURL: wide,
                         hoverStillURL: "https://m.staticpop.net/thumb/0/1/hash/still.jpg",
                         itemID: 1, video: 1)
    let route = TitleImageRoute(baseURL: URL(string: "https://images.example"))
    XCTAssertNil(card.pointerArtwork(images: route, points: 320, scale: 2))
  }

  func testAMultiVersionFilmMaySwapToTheOfferedStill() {
    let still = "https://m.staticpop.net/thumb/0/1/hash/imax.jpg"
    let card = MediaCard(id: 1, posterURL: medium, title: "Film", landscapeImageURL: wide,
                         offeredName: "IMAX", hoverStillURL: still,
                         itemID: 1, video: 2)
    let route = TitleImageRoute(baseURL: URL(string: "https://images.example"))
    XCTAssertEqual(card.pointerArtwork(images: route, points: 320, scale: 2)?.primary.absoluteString,
                   still)
  }

  @MainActor
  func testATrailersCardShowsTheVideosOwnPicture() throws {
    var card = MediaCard(id: 1, posterURL: medium, title: "Криминал", landscapeImageURL: wide,
                         overlayLabel: "Премьера 13 января", isSeries: true)
    card.trailer = MediaCardTrailer(tmdbKey: "tv/243214", youTubeKey: "YJf49_iHCok", youTubeName: "Official Trailer")
    let stills = ["maxresdefault", "hqdefault"].map { "https://i.ytimg.com/vi/YJf49_iHCok/\($0).jpg" }
    let route = TitleImageRoute(baseURL: URL(string: "https://images.example"))
    let pointer = try XCTUnwrap(card.pointerArtwork(images: route, points: 320, scale: 2))
    XCTAssertEqual([pointer.primary.absoluteString, pointer.fallback?.absoluteString], stills)
    // At rest the title's picture comes first, the video's only where there is none.
    XCTAssertEqual(card.artworkLadder.suffix(2).map(\.absoluteString), stills)
    XCTAssertGreaterThan(card.artworkLadder.count, 2)

    let peek = MediaCardContextPreviewSpec.from(card: card, surface: .shelf)
    XCTAssertEqual(peek.artworkURLs.prefix(2).map(\.absoluteString), stills)
    XCTAssertEqual(peek.title, "Official Trailer")
    XCTAssertEqual(peek.subtitle, "Криминал · Премьера 13 января")
    XCTAssertFalse(peek.reusesShelfArtwork)

#if os(tvOS)
    // With "Blur previews" on too: the picture is the trailer's, not an unwatched episode's.
    let blurred = UserDefaults.standard.object(forKey: EpisodeSpoilers.blurPreviewsKey)
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.blurPreviewsKey)
    defer { UserDefaults.standard.set(blurred, forKey: EpisodeSpoilers.blurPreviewsKey) }
    let item = TVUIKitMediaItem(card: card).focusingStill(of: card, images: route)
    XCTAssertEqual([item.focusImageURL?.absoluteString, item.focusFallbackImageURL?.absoluteString], stills)
    XCTAssertEqual(TVUIKitMediaItemCell.pictureLadder(for: item).suffix(2).map(\.absoluteString), stills)
#endif
  }

  @MainActor
  func testATrailersPeekWaitsWithTheCoverOfItsCard() throws {
    var card = MediaCard(id: 1, posterURL: medium, title: "Криминал",
                         landscapeImageURL: "https://covers.example/peek-waits-\(UUID().uuidString).jpg")
    card.trailer = MediaCardTrailer(tmdbKey: "tv/243214", youTubeKey: "peek-waits", youTubeName: "Official Trailer")
    let peek = MediaCardContextPreviewSpec.from(card: card, surface: .shelf)
    XCTAssertNil(peek.standIn)

    let cover = PlatformImage()
    Artwork.remember(cover, for: try XCTUnwrap(card.artworkLadder.first))
    XCTAssertTrue(peek.standIn === cover)
  }

  func testATrailerYouTubeDoesNotHaveKeepsTheTitlesPicture() {
    var card = MediaCard(id: 1, posterURL: medium, title: "Асока", landscapeImageURL: wide)
    let ladder = card.artworkLadder
    card.trailer = MediaCardTrailer(tmdbKey: "tv/114461", season: 2)
    XCTAssertEqual(card.artworkLadder, ladder)
    XCTAssertEqual(MediaCardContextPreviewSpec.from(card: card, surface: .shelf).title, "Асока")
  }
}
