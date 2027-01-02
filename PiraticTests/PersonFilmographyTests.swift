//
//  PersonFilmographyTests.swift
//  PiraticTests
//
//  Loaded-window matching: no TMDB-only card for years still behind pagination;
//  none carries a Kinopub-absence chip.
//

import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
@testable import Piratic

final class PersonFilmographyTests: XCTestCase {

  /// Talk shows and award nights are a choice of their own in the filter, and a guest who
  /// also played a part there is under both.
  func testAppearancesAsThemselvesAreAPart() {
    for character in ["Self", "Himself - Host", "Self- Narrator", "Self (archive footage)", "Herself / Guest",
                      "Archive / Himself"] {
      XCTAssertEqual(PersonCreditRole.cast(character: character), .asSelf, character)
    }
    for character in ["Rocky Balboa", "Selfie Guy", "Self-Help Guru", "", nil] {
      XCTAssertEqual(PersonCreditRole.cast(character: character), .acting, character ?? "nil")
    }
    let cards = [1, 2, 3].map {
      MediaCard(id: $0, posterURL: "", title: "", isSeries: false, year: 2026, primaryAction: .openDetail)
    }
    let roles: [Int: Set<PersonCreditRole>] = [1: [.asSelf], 2: [.acting], 3: [.asSelf, .acting]]
    let narrowing = PersonFilmography.Narrowing(department: .role(.asSelf))
    XCTAssertEqual(narrowing.cards(cards, roles: roles).map(\.id), [1, 3])
  }

  /// The number beside a choice is what the grid shows once it is picked.
  func testNarrowingCombinesSourcePartAndKind() {
    let film = MediaCard(id: 1, posterURL: "", title: "Film", isSeries: false, primaryAction: .openDetail)
    let series = MediaCard(id: 2, posterURL: "", title: "Series", isSeries: true, primaryAction: .openDetail)
    let elsewhere = MediaCard(id: -3, posterURL: "", title: "Elsewhere", isSeries: false, primaryAction: .openDetail)
    let cards = [film, series, elsewhere]
    let roles: [Int: Set<PersonCreditRole>] = [1: [.acting, .directing], 2: [.acting], -3: [.directing]]

    var narrowing = PersonFilmography.Narrowing()
    XCTAssertEqual(narrowing.cards(cards, roles: roles).map(\.id), [1, 2, -3])
    narrowing.kind = .movies
    XCTAssertEqual(narrowing.cards(cards, roles: roles).map(\.id), [1, -3])
    XCTAssertEqual(narrowing.with(\.department, .role(.acting)).cards(cards, roles: roles).map(\.id), [1])
    XCTAssertEqual(narrowing.with(\.kind, .series).cards(cards, roles: roles).map(\.id), [2])
    narrowing.source = .elsewhere
    XCTAssertEqual(narrowing.cards(cards, roles: roles).map(\.id), [-3])
  }

  /// Without the worker's answer a listed title still finds its credit by name, kind and year.
  func testListedTitleFindsItsCreditWithoutTheWorker() {
    let item = sampleItem(title: "Оппенгеймер / Oppenheimer", year: 2023)
    func credit(_ id: Int, type: String, year: Int) -> PersonCredit {
      PersonCredit(tmdbId: id, mediaType: type, title: item.originalTitle, releaseDate: date(year))
    }
    let kind = item.isEpisodic ? "tv" : "movie", other = item.isEpisodic ? "movie" : "tv"
    let found = PersonFilmography.creditsByKinopubID(
      credits: [credit(1, type: other, year: item.year), credit(2, type: kind, year: item.year - 20),
                credit(3, type: kind, year: item.year)],
      catalog: [:], listed: [item])
    XCTAssertEqual(found[item.id]?.tmdbId, 3)
  }

  /// What a person is known for: seen by many, and with them noticed in it.
  func testFeaturedTakesTheSeenAndTheBilled() {
    func credit(_ id: Int, _ votes: Int, _ type: String = "movie", billing: Int? = 0, episodes: Int? = nil,
                roles: Set<PersonCreditRole> = [.acting], genres: [Int] = []) -> PersonCredit {
      var credit = PersonCredit(tmdbId: id, mediaType: type, title: "\(id)", voteCount: votes)
      credit.billing = billing
      credit.episodeCount = episodes
      credit.roles = roles
      credit.tmdbGenreIDs = genres
      return credit
    }
    var credits = [
      credit(1, 8_000),
      credit(2, 20_000, billing: 30),
      credit(3, 5_000, "tv", billing: nil, episodes: 60),
      credit(4, 6_000, "tv", billing: nil, episodes: 1),
      credit(5, 4_000),
      credit(6, 9_000, roles: [.asSelf]),
      credit(7, 9_000, "tv", billing: nil, episodes: 40, genres: [10767]),
      credit(8, 3_000, billing: 2),
      credit(9, 0),
      credit(10, 9_000, roles: [.producing]),
      // Not out yet: never among them, however many wait for it (Sasha, 2026-12-26).
      PersonCredit(tmdbId: 11, mediaType: "movie", title: "11", releaseDate: .distantFuture, voteCount: 30_000)
    ]
    credits[10].roles = [.acting]
    let cards = credits.map {
      MediaCard(id: PersonFilmography.external($0).itemID, posterURL: "", title: $0.title, primaryAction: .openDetail)
    }
    let ids = PersonFilmography.featured(cards: cards, credits: credits, byKinopubID: [:], knownFor: "Acting")
    XCTAssertEqual(Set(cards.filter { ids.contains($0.id) }.map(\.title)), ["1", "3", "5", "8", "2"])

    // Too few to pick from: no such choice.
    XCTAssertTrue(PersonFilmography.featured(cards: Array(cards.prefix(6)), credits: credits,
                                             byKinopubID: [:], knownFor: "Acting").isEmpty)
    var narrowing = PersonFilmography.Narrowing(department: .featured)
    narrowing.kind = .movies
    XCTAssertEqual(narrowing.cards(cards, roles: [:], featured: [cards[0].id], hidden: []).map(\.title), ["1"])
    XCTAssertTrue(narrowing.cards(cards, roles: [:], featured: [cards[0].id], hidden: [cards[0].id]).isEmpty)
  }

  /// «Скоро» takes what has a later day or none, soonest first; the filmography keeps the rest.
  func testComingTitlesLeaveTheFilmography() {
    let now = date(2026)
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Later", releaseDate: date(2028)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Next", releaseDate: date(2027)),
      PersonCredit(tmdbId: 3, mediaType: "movie", title: "Out", releaseDate: date(2020)),
      PersonCredit(tmdbId: 4, mediaType: "movie", title: "Announced"),
      PersonCredit(tmdbId: 5, mediaType: "tv", title: "Old, no day", voteCount: 3),
      PersonCredit(tmdbId: 6, mediaType: "movie", title: "On Kinopub")
    ]
    let catalog = ["movie/6": CatalogTitle(query: "tmdb:movie/6", kinopubIDs: [77])]
    // Signed out: the title Кинопаб has is a card with a TMDB id too.
    let cards = credits.map {
      MediaCard(id: PersonFilmography.external($0).itemID, posterURL: "", title: $0.title,
                primaryAction: .openDetail)
    }

    let split = PersonFilmography.splitComing(cards, credits: credits, catalog: catalog, now: now)
    XCTAssertEqual(split.coming.map(\.title), ["Next", "Later", "Announced"])
    XCTAssertEqual(split.coming.first?.releaseDate, date(2027))
    XCTAssertEqual(split.out.map(\.title), ["Out", "Old, no day", "On Kinopub"])

    // Nothing out yet: the filmography is not left empty under a folded row.
    let debut = PersonFilmography.splitComing([cards[3]], credits: credits, now: now)
    XCTAssertEqual(debut.out.map(\.title), ["Announced"])
    XCTAssertTrue(debut.coming.isEmpty)
  }

  func testYearWindowWithholdsOlderCreditsUntilLoaded() {
    let kinopub = [
      sampleItem(title: "New Film / New Film", year: 2024),
      sampleItem(title: "Mid Film / Mid Film", year: 2020)
    ]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "New Film",
                   character: "Lead", releaseDate: date(2024)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Missing 2022",
                   character: "Lead", releaseDate: date(2022)),
      PersonCredit(tmdbId: 3, mediaType: "movie", title: "Old Missing",
                   character: "Lead", releaseDate: date(2010))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: false)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    // 2024 matched; 2022 in window unmatched → shown; 2010 outside window → withheld.
    XCTAssertEqual(cards.map(\.title), ["Missing 2022"])
    XCTAssertNil(cards.first?.unavailableNotice)
  }

  func testCompleteListingEmitsOutsideWindow() {
    let kinopub = [sampleItem(title: "Only / Only", year: 2024)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Only",
                   character: "Lead", releaseDate: date(2024)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Ancient",
                   character: "Lead", releaseDate: date(1999))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    XCTAssertEqual(cards.map(\.title), ["Ancient"])
  }

  func testLocalizedTitleMatchAvoidsFalseUnavailable() {
    let kinopub = [sampleItem(title: "Оппенгеймер / Oppenheimer", year: 2023)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Оппенгеймер",
                   originalTitle: "Oppenheimer", character: "Lead", releaseDate: date(2023))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    XCTAssertTrue(cards.isEmpty)
  }

  func testNonYearSortWaitsUntilComplete() {
    let kinopub = [sampleItem(title: "A / A", year: 2020)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Missing",
                   character: "Lead", releaseDate: date(2020))
    ]
    let incomplete = PersonFilmography.MatchWindow.completeOnly(false)
    XCTAssertTrue(PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                   role: .actor, window: incomplete).isEmpty)
    let complete = PersonFilmography.MatchWindow.completeOnly(true)
    XCTAssertEqual(PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                   role: .actor, window: complete).count, 1)
  }

  func testMissingTitlesCarryNoBadge() {
    let kinopub = [sampleItem(title: "Past / Past", year: 2022)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Avatar 5",
                   character: "Lead", releaseDate: date(2031)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Missing Now",
                   character: "Lead", releaseDate: date(2022))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                role: .actor, window: window)
    let avatar = cards.first { $0.title == "Avatar 5" }
    let missing = cards.first { $0.title == "Missing Now" }
    XCTAssertNotNil(avatar)
    XCTAssertNil(avatar?.unavailableNotice)
    XCTAssertNotNil(missing)
    XCTAssertNil(missing?.unavailableNotice)
  }

  func testMergedTimelineInterleavesByYear() {
    let kinopub = [
      sampleItem(title: "New / New", year: 2024),
      sampleItem(title: "Old / Old", year: 2018)
    ]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Missing Mid",
                   character: "Lead", releaseDate: date(2021)),
      PersonCredit(tmdbId: 2, mediaType: "movie", title: "Missing New",
                   character: "Lead", releaseDate: date(2023))
    ]
    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: true)
    let external = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub,
                                                   role: .actor, window: window)
    let timeline = PersonFilmography.mergedTimeline(kinopubItems: kinopub,
                                                    externalCards: external,
                                                    descending: true)
    XCTAssertEqual(timeline.map(\.title), ["New", "Missing New", "Missing Mid", "Old"])
  }

  /// The worker resizes the poster itself (`w=`); no images.weserv.nl hop in London.
  func testMatchedKinopubPosterUsesWorkerResize() throws {
    let worker = URL(string: "https://kinopub-tmdb-proxy.example.workers.dev")!
    let images = TitleImageRoute(baseURL: worker, language: "en")
    let item = sampleItem(title: "Film / Film", year: 2024, id: 7, imdb: 42)
    let card = PersonFilmography.kinopubCard(item, images: images)
    let url = try XCTUnwrap(URL(string: card.posterURL))
    XCTAssertNotEqual(url.host, "images.weserv.nl")
    XCTAssertEqual(url.path, "/img/poster/by/kinopub/7")
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first(where: { $0.name == "imdb" })?.value, "tt0000042")
    XCTAssertEqual(items.first(where: { $0.name == "lang" })?.value, "en")
    XCTAssertEqual(items.first(where: { $0.name == "w" })?.value, "454")
  }

  /// The worker places a credit on kino.pub by TMDB id: a real card, outside the window,
  /// never a TMDB-only one; one already listed (any version) is not drawn twice.
  func testCatalogByTMDBIdLinksCreditsToKinopub() throws {
    let kinopub = [sampleItem(title: "Listed / Listed", year: 2024, id: 50)]
    let credits = [
      PersonCredit(tmdbId: 1, mediaType: "movie", title: "Listed under another name",
                   character: "Lead", releaseDate: date(2024)),
      PersonCredit(tmdbId: 2, mediaType: "tv", title: "TMDB name",
                   character: "Lead", releaseDate: date(2001), voteAverage: 7.1),
      PersonCredit(tmdbId: 3, mediaType: "movie", title: "Not There",
                   character: "Lead", releaseDate: date(2001))
    ]
    let body = Data("""
    {"results":[
      {"query":"tmdb:movie/1","kind":"movie","watch":[{"provider":"kinopub","id":49},{"provider":"kinopub","id":50}]},
      {"query":"tmdb:tv/2","kind":"show","type":"serial","title":{"ru":"Старый сериал","original":"Old Show"},
       "year":2001,"genres":["drama"],"ratings":{"imdb":{"value":8.1,"votes":1000}},
       "watch":[{"provider":"kinopub","id":77}]}
    ],"missing":["tmdb:movie/3"]}
    """.utf8)
    let decoded = try XCTUnwrap(CatalogTitlesClient.results(body))
    XCTAssertEqual(decoded.map(\.kinopubIDs), [[49, 50], [77]])
    let catalog = Dictionary(uniqueKeysWithValues: decoded.map { (String($0.query.dropFirst(5)), $0) })
    XCTAssertEqual(PersonFilmography.tmdbKeys(credits), ["movie/1", "tv/2", "movie/3"])

    let window = PersonFilmography.MatchWindow.yearSorted(items: kinopub, complete: false)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: kinopub, role: .actor,
                                                window: window, catalog: catalog)
    // movie/1 is listed as 50; tv/2 is on kino.pub (77) though 2001 is outside the window;
    // movie/3 is outside the window and not placed: withheld, as before.
    XCTAssertEqual(cards.map(\.id), [77])
    XCTAssertNil(cards[0].unavailableNotice)
    // The worker's names, picked for the interface language like every listed card.
    XCTAssertEqual(cards[0].title, MediaTitleText.preferred(localized: "Старый сериал", original: "Old Show"))
    XCTAssertEqual(cards[0].year, 2001)
    XCTAssertTrue(cards[0].isSeries)
    XCTAssertEqual(cards[0].scores.imdb, 8.1)
  }

  /// A TMDB-only card's id names its TMDB title, and opens it as a title kino.pub does not
  /// have; two credits on one title are one card.
  @MainActor
  func testUnavailableCardOpensItsTMDBTitle() throws {
    let credits = [
      PersonCredit(tmdbId: 603, mediaType: "movie", title: "Матрица", originalTitle: "The Matrix",
                   character: "Neo", releaseDate: date(1999)),
      PersonCredit(tmdbId: 603, mediaType: "movie", title: "Матрица", originalTitle: "The Matrix",
                   character: "Neo (voice)", releaseDate: date(1999)),
      PersonCredit(tmdbId: 603, mediaType: "tv", title: "Same number, a show",
                   character: "Lead", releaseDate: date(2001))
    ]
    let window = PersonFilmography.MatchWindow.completeOnly(true)
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: [], role: .actor, window: window)
    XCTAssertEqual(cards.count, 2)
    let film = try XCTUnwrap(cards.first)
    XCTAssertEqual(ExternalTitle(itemID: film.id), ExternalTitle(tmdbID: 603, isSeries: false))
    XCTAssertEqual(ExternalTitle(itemID: cards[1].id), ExternalTitle(tmdbID: 603, isSeries: true))
    XCTAssertNil(film.unavailableNotice)
    let item = try XCTUnwrap(PersonFilmography.externalItem(for: film, credits: credits))
    XCTAssertEqual(item.id, film.id)
    XCTAssertEqual(item.title, "Матрица / The Matrix")
    XCTAssertEqual(item.year, 1999)
    XCTAssertEqual(ExternalTitle(itemID: item.id)?.tmdbKey, "movie/603")
  }

  /// The worker's poster in the picture language, on the card and on the page it opens; TMDB's
  /// own file only without a worker («Рассвет Воут» was English on Jensen Ackles' page).
  @MainActor
  func testUnavailableCardTakesTheWorkersPoster() throws {
    let tmdb = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/en.jpg"))
    let credits = [PersonCredit(tmdbId: 259878, mediaType: "tv", title: "Рассвет Воут",
                                releaseDate: date(2027), posterURL: tmdb)]
    func card(_ images: TitleImageRoute) throws -> MediaCard {
      try XCTUnwrap(PersonFilmography.externalCards(credits: credits, kinopubItems: [], role: .actor,
                                                    window: .completeOnly(true), images: images).first)
    }
    let worker = TitleImageRoute(baseURL: URL(string: "https://worker.example"), language: nil)
    let shown = try card(worker)
    XCTAssertEqual(URL(string: shown.posterURL)?.path, "/img/poster/by/tmdb/tv/259878")
    let item = try XCTUnwrap(PersonFilmography.externalItem(for: shown, credits: credits))
    XCTAssertEqual(item.posters.medium, shown.posterURL)
    XCTAssertEqual(try card(TitleImageRoute(baseURL: nil)).posterURL, tmdb.absoluteString)
  }

  /// A season's poster is the worker's for a title of either id, in the cover language whatever
  /// the interface's.
  @MainActor
  func testSeasonPosterByEitherID() throws {
    defer { CoverLanguageForTests.set(nil) }
    CoverLanguageForTests.set(.english)
    let images = TitleImageRoute(baseURL: URL(string: "https://worker.example"), language: "en")
    let external = try XCTUnwrap(images.seasonPoster(itemID: ExternalTitle(tmdbID: 259878, isSeries: true).itemID,
                                                     imdb: nil, width: 300, season: 1))
    XCTAssertEqual(external.path, "/img/poster/by/tmdb/tv/259878")
    XCTAssertEqual(external.query, "w=300&s=1&lang=en")
    let kinopub = try XCTUnwrap(images.seasonPoster(itemID: 7, imdb: nil, width: 300, season: 2))
    XCTAssertEqual(kinopub.path, "/img/poster/by/kinopub/7")
    XCTAssertEqual(kinopub.query, "w=300&s=2&lang=en")
    CoverLanguageForTests.set(.russian)
    XCTAssertEqual(images.seasonPoster(itemID: 7, imdb: nil, width: 300, season: 2)?.query, "w=300&s=2")
  }

  /// No «Недоступно» on any card; signed out of kino.pub, a title the worker places
  /// on kino.pub opens its TMDB page (a kino.pub page without a session was a 401), still
  /// drawn with kino.pub's name and the worker's numbers.
  @MainActor
  func testSignedOutCardsHaveNoBadgeAndOpenTMDB() throws {
    let credits = [
      PersonCredit(tmdbId: 299536, mediaType: "movie", title: "Avengers: Infinity War",
                   character: "Tony Stark", releaseDate: date(2018)),
      PersonCredit(tmdbId: 3, mediaType: "movie", title: "Not There",
                   character: "Lead", releaseDate: date(2001))
    ]
    let body = Data("""
    {"results":[
      {"query":"tmdb:movie/299536","kind":"movie","title":{"ru":"Мстители: Война бесконечности"},
       "year":2018,"ratings":{"imdb":{"value":8.4,"votes":1000}},
       "watch":[{"provider":"kinopub","id":31000}]}
    ],"missing":["tmdb:movie/3"]}
    """.utf8)
    let decoded = try XCTUnwrap(CatalogTitlesClient.results(body))
    let catalog = Dictionary(uniqueKeysWithValues: decoded.map { (String($0.query.dropFirst(5)), $0) })
    let cards = PersonFilmography.externalCards(credits: credits, kinopubItems: [], role: .actor,
                                                window: .completeOnly(true), catalog: catalog,
                                                catalogChecked: true, kinopubConnected: false)
    XCTAssertEqual(cards.count, 2)
    XCTAssertTrue(cards.allSatisfy { $0.unavailableNotice == nil })
    XCTAssertTrue(cards.allSatisfy { $0.id < 0 })
    let linked = try XCTUnwrap(cards.first { ExternalTitle(itemID: $0.id)?.tmdbID == 299536 })
    XCTAssertEqual(linked.scores.imdb, 8.4)
    XCTAssertNotNil(PersonFilmography.externalItem(for: linked, credits: credits))

    let signedIn = PersonFilmography.externalCards(credits: credits, kinopubItems: [], role: .actor,
                                                   window: .completeOnly(true), catalog: catalog,
                                                   catalogChecked: true)
    XCTAssertEqual(signedIn.map(\.id).sorted().last, 31000)
    XCTAssertTrue(signedIn.contains { $0.id < 0 })
    XCTAssertTrue(signedIn.allSatisfy { $0.unavailableNotice == nil })
  }

  /// A credit with no day opens as not out yet («Скоро»); a dated one carries its day.
  @MainActor
  func testCreditOpensKnowingItsRelease() throws {
    let undated = PersonCredit(tmdbId: 990001, mediaType: "movie", title: "Fortune")
    let dated = PersonCredit(tmdbId: 990002, mediaType: "movie", title: "Later",
                             releaseDate: date(2031))
    let credits = [undated, dated]
    let a = PersonFilmography.external(undated).itemID
    let b = PersonFilmography.external(dated).itemID
    _ = PersonFilmography.externalItem(for: MediaCard(id: a, posterURL: "", title: "", primaryAction: .openDetail),
                                       credits: credits)
    _ = PersonFilmography.externalItem(for: MediaCard(id: b, posterURL: "", title: "", primaryAction: .openDetail),
                                       credits: credits)
    XCTAssertTrue(ExternalTitle.undatedHints.contains(a))
    XCTAssertNil(ExternalTitle.releasedHints[a])
    XCTAssertEqual(ExternalTitle.releasedHints[b], false)
    XCTAssertEqual(ExternalTitle.releaseDayHints[b], date(2031))
    XCTAssertEqual(ExternalTitle.upcomingLabel(day: nil, year: 0), "Coming soon".localized)
    XCTAssertEqual(ExternalTitle.upcomingLabel(day: nil, year: 2031), "2031")
  }

  /// A TMDB-built series page gets TMDB's numbered seasons for its episode rail: specials and
  /// seasons with no episodes yet left out, in order, each empty (TMDB's grid fills it).
  func testExternalSeriesSeasonsFromTMDB() throws {
    let seasons = try XCTUnwrap(ExternalTitle.seasons([
      SeasonSummary(seasonNumber: 2, episodeCount: 9),
      SeasonSummary(seasonNumber: 0, episodeCount: 3),
      SeasonSummary(seasonNumber: 1, episodeCount: 9),
      SeasonSummary(seasonNumber: 3, episodeCount: 0),
    ]))
    XCTAssertEqual(seasons.map(\.number), [1, 2])
    XCTAssertEqual(Set(seasons.map(\.id)).count, 2)
    XCTAssertTrue(seasons.allSatisfy { $0.episodes.isEmpty })
    XCTAssertNil(ExternalTitle.seasons([SeasonSummary(seasonNumber: 0, episodeCount: 2)]))
  }

  /// Not out: no day and no year at all; a renewed show whose first day is still ahead.
  func testUnreleasedRules() {
    let now = date(2026)
    var meta = TitleMetadata()
    XCTAssertTrue(ExternalTitle.isUnreleased(meta, year: 0, now: now))
    XCTAssertFalse(ExternalTitle.isUnreleased(meta, year: 2020, now: now))
    meta.status = "Returning Series"
    meta.firstAirDate = date(2027)
    XCTAssertTrue(ExternalTitle.isUnreleased(meta, year: 2027, now: now))
    meta.firstAirDate = date(2020)
    XCTAssertFalse(ExternalTitle.isUnreleased(meta, year: 2020, now: now))
    meta.status = "Released"
    meta.releaseDate = date(2027)
    XCTAssertFalse(ExternalTitle.isUnreleased(meta, year: 2027, now: now))
  }

  /// TMDB's English tags never reach the row: «(voice)» is the app's «голос», a bare
  /// «(voice)» a role of its own, «Self» the person themselves, «Creator» the app's word.
  func testCreditWordingIsTheAppsOwn() {
    let asNeo = String(format: "Person_AsCharacter".localized, "Neo")
    let asJack = String(format: "Person_AsCharacter".localized, "Jack Reacher")
    XCTAssertEqual(PersonFilmography.characterTitle("Neo"), asNeo)
    XCTAssertEqual(PersonFilmography.characterTitle("Neo (voice)"),
                   String(format: "Person_AsCharacterVoice".localized, asNeo))
    XCTAssertEqual(PersonFilmography.characterTitle("(voice)"), "Person_VoiceRole".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Neo (uncredited)"), asNeo)
    XCTAssertEqual(PersonFilmography.characterTitle("Self"), "Person_AsSelf".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Himself - Host"),
                   "Person_AsSelf".localized + " · " + "Person_Self_Host".localized)
    XCTAssertNil(CreditWording.castCaption("  "))
    XCTAssertEqual(CreditWording.castCaption("Self - Host", gender: .female),
                   "Person_AsSelf".localized + " · " + "Person_Self_Host_F".localized)
    XCTAssertEqual(CreditWording.castCaption("Herself - Judge Mentor"),
                   "Person_AsSelf".localized + " · Judge Mentor")
    XCTAssertEqual(CreditWording.castCaption("Selfie Guy"), "Selfie Guy")
    XCTAssertEqual(CreditWording.castCaption("Self-Help Guru"), "Self-Help Guru")
    XCTAssertEqual(PersonFilmography.characterTitle("Self - Honoree"),
                   "Person_AsSelf".localized + " · " + "Person_Self_Honoree".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Self - Nominee / Presenter", gender: .female),
                   "Person_AsSelf".localized + " · " + "Person_Self_Nominee_F".localized
                     + " / " + "Person_Self_Host_F".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Archive / Himself"), "Person_AsSelf".localized)
    XCTAssertEqual(PersonFilmography.characterTitle("Self (archival footage)"), "Person_AsSelf".localized)
    let host = "Person_Self_Host_F".localized
    XCTAssertEqual(CreditWording.castCaption("Self - Host", gender: .female, compact: true),
                   host.prefix(1).uppercased() + host.dropFirst())
    XCTAssertEqual(CreditWording.castCaption("Self", compact: true), "Person_AsSelf".localized)
    XCTAssertEqual(CreditWording.castCaption("Woody (voice)"),
                   String(format: "Person_AsCharacterVoice".localized, "Woody"))
    XCTAssertEqual(CreditWording.castCaption("(voice)"), "Person_VoiceRole".localized)
    var creator = PersonCredit(tmdbId: 1, mediaType: "tv", title: "Noorzai", job: "Creator",
                               department: "Writing", releaseDate: date(2027))
    creator.parts = [PersonCreditPart(job: "Creator", department: "Writing"),
                     PersonCreditPart(character: "Jack Reacher", episodeCount: 2)]
    let count = String(localized: "Person.EpisodeCount \(2)", locale: AppLanguage.lookupLocale)
    XCTAssertEqual(PersonFilmography.creditLine(creator),
                   sentence("\(asJack) (\(count)), \("MediaItem_CreatorRole".localized.lowercased())"))
  }

  /// One line for every part, cast first: «В роли Rocky Balboa, хореограф, сценарист».
  func testCreditLineJoinsEveryPart() {
    var rocky = PersonCredit(tmdbId: 1366, mediaType: "movie", title: "Rocky", character: "Rocky Balboa")
    rocky.parts = [PersonCreditPart(job: "Choreographer", department: "Crew"),
                   PersonCreditPart(character: "Rocky Balboa"),
                   PersonCreditPart(character: "Robert"),
                   PersonCreditPart(job: "Screenplay", department: "Writing"),
                   PersonCreditPart(job: "Writer", department: "Writing")]
    XCTAssertEqual(PersonFilmography.creditLine(rocky), sentence([
      String(format: "Person_AsCharacter".localized, "Rocky Balboa, Robert"),
      "Person_Job_Choreographer".localized.lowercased(),
      "Person_Role_Writer".localized.lowercased()
    ].joined(separator: ", ")))

    var crew = PersonCredit(tmdbId: 2, mediaType: "movie", title: "Creed")
    crew.parts = [PersonCreditPart(job: "Producer", department: "Production")]
    XCTAssertEqual(PersonFilmography.creditLine(crew), "Person_Role_Producer".localized)
    crew.parts = []
    XCTAssertNil(PersonFilmography.creditLine(crew))
  }

  /// Every trade a TMDB job falls into has a word of the app's.
  func testEveryCrewTradeIsWorded() {
    let header: Set<CrewTrade> = [.director, .producer, .editor, .composer, .cameraOperator]
    for trade in CrewTrade.allCases where !header.contains(trade) {
      XCTAssertNotEqual(trade.titleKey.localized, trade.titleKey)
    }
  }

  private func sentence(_ line: String) -> String { line.prefix(1).uppercased() + line.dropFirst() }

  /// kino.pub ids, the filmography's old synthetic ids and zero are never external titles.
  func testExternalTitleIDsStayApart() {
    XCTAssertNil(ExternalTitle(itemID: 113))
    XCTAssertNil(ExternalTitle(itemID: 0))
    XCTAssertNil(ExternalTitle(itemID: -9_100_000))
    let show = ExternalTitle(tmdbID: 1399, isSeries: true)
    XCTAssertEqual(ExternalTitle(itemID: show.itemID), show)
    XCTAssertEqual(show.tmdbKey, "tv/1399")
  }

  private func date(_ year: Int) -> Date {
    var c = DateComponents()
    c.year = year
    c.month = 6
    c.day = 1
    return Calendar(identifier: .gregorian).date(from: c)!
  }

  private func sampleItem(title: String, year: Int, id: Int? = nil, imdb: Int? = nil) -> MediaItem {
    MediaItem(
      id: id ?? abs(title.hashValue) % 1_000_000 + 1,
      type: "movie",
      subtype: "",
      title: title,
      year: year,
      cast: "",
      director: "",
      genres: [],
      countries: [],
      voice: nil,
      duration: Duration(average: 0, total: 0),
      langs: 0,
      quality: 0,
      plot: "",
      imdb: imdb,
      imdbRating: nil,
      imdbVotes: nil,
      kinopoisk: nil,
      kinopoiskRating: nil,
      kinopoiskVotes: nil,
      rating: 0,
      ratingVotes: 0,
      ratingPercentage: 0,
      views: 0,
      comments: 0,
      posters: Posters(small: "", medium: "", big: "", wide: ""),
      trailer: nil,
      finished: false,
      advert: false,
      poorQuality: false,
      createdAt: 0,
      updatedAt: 0,
      inWatchlist: false,
      subscribed: false,
      ac3: nil,
      bookmarks: nil,
      seasons: nil,
      videos: nil
    )
  }
}

/// Search's tabs: the common list first, then the sources that are there for this viewer.
@MainActor
final class SearchTabsTests: XCTestCase {
  func testTabsFollowWhatIsConnected() {
    XCTAssertEqual(SearchTabs.available(signedIn: true, hasSoap4me: true),
                   [.all, .kinopub, .tmdb, .soap4me, .filmix, .ivi, .shikimori])
    XCTAssertEqual(SearchTabs.available(signedIn: false, hasSoap4me: false), [.all, .filmix, .ivi, .shikimori])
  }

#if !os(tvOS)
  func testCountIsTheSourcesTotalOrWhatHasCome() {
    func found(_ number: String) -> String { String(format: "Catalog_Found".localized, number) }
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 20, total: 129, reachedEnd: false), found("129"))
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 20, total: 129, shown: 23, reachedEnd: false, addsMore: true), found("129+"))
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 20, total: nil, reachedEnd: false), found("20+"))
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 0, total: 0, reachedEnd: true), "")
    // Every page is in: what the page shows, not the source's estimate.
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 74, total: 80, shown: 87, reachedEnd: true), found("87"))
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 74, total: 80, shown: 72, reachedEnd: true), found("72"))
    // Stopped at our own page limit with more behind it.
    XCTAssertEqual(LibraryBrowserSubtitle.foundText(loaded: 100, total: 253, reachedEnd: true, isCut: true), found("100+"))
  }
#endif

  func testFirstTabIsTMDBWithoutKinopub() {
    XCTAssertEqual(SearchTab.all.title(signedIn: false), "TMDB")
    XCTAssertNotEqual(SearchTab.all.title(signedIn: true), "TMDB")
  }

  /// Signed out with «Кинопаб» open: the page falls back to the first tab.
  func testTabWhoseSourceIsGoneGivesWay() {
    let tabs = SearchTabs()
    tabs.selected = .kinopub
    XCTAssertEqual(tabs.current(signedIn: true), .kinopub)
    XCTAssertEqual(tabs.current(signedIn: false), .all)
  }

  /// The page answers the first two itself; every other tab keeps one search of its own.
  func testEachSourceKeepsItsOwnSearch() {
    let tabs = SearchTabs()
    XCTAssertNil(tabs.search(for: .all))
    XCTAssertNil(tabs.search(for: .kinopub))
    XCTAssertTrue(tabs.search(for: .ivi) === tabs.search(for: .ivi))
    XCTAssertFalse(tabs.search(for: .ivi) === tabs.search(for: .tmdb))
  }

  fileprivate func hit(_ id: Int, series: Bool = false, year: Int, score: Double = 5, votes: Int = 100, page: Int = 1,
                   genres: Set<String> = []) -> UnifiedSearch.Hit {
    UnifiedSearch.Hit(card: MediaCard(id: -id, posterURL: "", title: "T\(id)", scores: MediaScores(tmdb: score, tmdbVotes: votes),
                                      isSeries: series, year: year, primaryAction: .openDetail),
                      key: "movie/\(id)", page: page, names: [], genreIDs: genres)
  }

  func testSourceFilterNarrowsByTypeGenreAndYears() throws {
    let filters = SearchResultsFilter()
    let hits = [hit(1, year: 1999, genres: ["sci-fi"]), hit(2, series: true, year: 2003, genres: ["drama"]),
                hit(3, year: 2003, genres: ["sci-fi", "action"])]
    XCTAssertEqual(filters.apply(to: hits).map(\.card.id), [-1, -2, -3])
    let sciFi = try XCTUnwrap(filters.genres.first { $0.genreID == "sci-fi" })
    filters.update { $0.genreIDs = [sciFi.id] }
    XCTAssertEqual(filters.apply(to: hits).map(\.card.id), [-1, -3])
    filters.update { $0.years = YearRange(from: 2000, to: 2009) }
    XCTAssertEqual(filters.apply(to: hits).map(\.card.id), [-3])
    filters.clearFilters()
    filters.update { $0.contentTypes = [.serial] }
    XCTAssertEqual(filters.apply(to: hits).map(\.card.id), [-2])
    filters.reset()
    XCTAssertFalse(filters.isActive)
  }

  /// A sort goes across the pages the merge otherwise keeps apart.
  func testSourceSortCrossesPages() {
    let filters = SearchResultsFilter()
    filters.update { $0.sort = .rating; $0.sortDescending = true }
    let sorted = filters.apply(to: [hit(1, year: 2000, score: 6), hit(2, year: 2001, score: 9, page: 2),
                                     hit(3, year: 2001, score: 10, votes: 1, page: 2)])
    XCTAssertEqual(UnifiedSearch.merge(hits: sorted, links: [:], kinopub: []).map(\.id), [-2, -1, -3])
  }
}

extension SearchTabsTests {
  /// The common list: a Kinopub card sorts by the TMDB score of the hit it stands for.
  func testCommonListSortsKinopubCardsWithTMDBs() {
    let filters = SearchResultsFilter()
    let hits = [hit(1, year: 2000, score: 6), hit(2, year: 2001, score: 9)]
    let links = ["movie/2": CatalogTitle(query: "tmdb:movie/2", kinopubIDs: [500])]
    let extra = UnifiedSearch.KinopubEntry(card: MediaCard(id: 600, posterURL: "", title: "A", year: 2010, primaryAction: .openDetail),
                                           names: ["A"], year: 2010)
    let cards = UnifiedSearch.merge(hits: hits, links: links, kinopub: [extra])
    XCTAssertEqual(filters.sorted(cards, hits: hits, links: links).map(\.id), [-1, 500, 600])
    filters.update { $0.sort = .rating; $0.sortDescending = true }
    XCTAssertEqual(filters.sorted(cards, hits: hits, links: links).map(\.id), [500, -1, 600])
    filters.update { $0.sort = .year }
    XCTAssertEqual(filters.sorted(cards, hits: hits, links: links).map(\.id), [600, 500, -1])
  }

  /// One year: the later day first, then the order of relevance, not its reverse.
  func testSortByYearKeepsRelevanceWithinAYear() {
    func card(_ id: Int, day: TimeInterval? = nil) -> MediaCard {
      var card = MediaCard(id: id, posterURL: "", title: "\(id)", year: 2026, primaryAction: .openDetail)
      card.releaseDate = day.map { Date(timeIntervalSince1970: $0 * 86400) }
      return card
    }
    let filters = SearchResultsFilter()
    let cards = [card(1), card(2), card(3, day: 1), card(4, day: 2)]
    filters.update { $0.sort = .year; $0.sortDescending = true }
    XCTAssertEqual(filters.sorted(cards, hits: [], links: [:]).map(\.id), [4, 3, 1, 2])
    filters.update { $0.sortDescending = false }
    XCTAssertEqual(filters.sorted(cards, hits: [], links: [:]).map(\.id), [1, 2, 3, 4])
  }
}

/// Search with kino.pub connected: TMDB's answer with kino.pub's mixed in (`UnifiedSearch`).
final class UnifiedSearchTests: XCTestCase {

  private func hit(_ id: Int, _ title: String, year: Int, page: Int = 1) -> UnifiedSearch.Hit {
    UnifiedSearch.Hit(card: MediaCard(id: -id, posterURL: "", title: title, year: year, primaryAction: .openDetail),
                      key: "movie/\(id)", page: page, names: [title])
  }

  private func kinopub(_ id: Int, _ title: String, year: Int) -> UnifiedSearch.KinopubEntry {
    UnifiedSearch.KinopubEntry(card: MediaCard(id: id, posterURL: "", title: title, year: year, primaryAction: .openDetail),
                               names: [title], year: year)
  }

  func testTMDBOrderLeadsWithKinopubCardsInPlaceThenKinopubExtras() {
    let links = ["movie/2": CatalogTitle(query: "tmdb:movie/2", kinopubIDs: [500])]
    let cards = UnifiedSearch.merge(
      hits: [hit(1, "Bunker", year: 2026), hit(2, "The Bunker", year: 1981)],
      links: links,
      kinopub: [kinopub(500, "Бункер", year: 1981), kinopub(600, "Бункер (сериал)", year: 2015)])
    XCTAssertEqual(cards.map(\.id), [-1, 500, 600])
    // No «Недоступно» on a title's card: other sources play it too.
    XCTAssertTrue(cards.allSatisfy { $0.unavailableNotice == nil })
  }

  func testLinkedTitleNotInKinopubHitsGetsKinopubID() {
    let links = ["movie/1": CatalogTitle(query: "tmdb:movie/1", kinopubIDs: [777])]
    let cards = UnifiedSearch.merge(hits: [hit(1, "Bunker", year: 2026)], links: links, kinopub: [])
    XCTAssertEqual(cards.map(\.id), [777])
    XCTAssertEqual(cards.first?.title, "Bunker")
  }

  func testNameAndYearMatchWhenTheWorkerHasNoLink() {
    let cards = UnifiedSearch.merge(hits: [hit(1, "Бункер", year: 2023)], links: [:],
                                    kinopub: [kinopub(42, "Бункер", year: 2024)])
    XCTAssertEqual(cards.map(\.id), [42])
  }

  func testKinopubExtrasOfALaterPageComeAfterThatPage() {
    let page2 = (0..<20).map { kinopub(1000 + $0, "K\($0)", year: 2000) } + [kinopub(2000, "Late", year: 2001)]
    let cards = UnifiedSearch.merge(hits: [hit(1, "A", year: 2020), hit(2, "B", year: 2021, page: 2)],
                                    links: [:], kinopub: page2)
    XCTAssertEqual(cards.first?.id, -1)
    XCTAssertEqual(cards[21].id, -2)
    XCTAssertEqual(cards.last?.id, 2000)
  }

  func testKinopubExtrasOfAPageTMDBHasNotAnsweredWait() {
    let rows = (0..<21).map { kinopub(1000 + $0, "K\($0)", year: 2000) }
    let cards = UnifiedSearch.merge(hits: [hit(1, "A", year: 2020)], links: [:],
                                    kinopub: rows, tmdbFinished: false)
    // TMDB page 1 + kino.pub page 1's twenty; page 2's one waits for TMDB page 2.
    XCTAssertEqual(cards.count, 21)
    XCTAssertFalse(cards.contains { $0.id == 1020 })
  }

  /// «Музыкальный ринг», which only Кинопаб has, was the last of seven (Sasha 2027-01-01).
  func testExactKinopubNameLeads() {
    let cards = UnifiedSearch.merge(
      query: "музыкальный  Ринг",
      hits: [hit(1, "Музыкальный альбом", year: 2019), hit(2, "Музыкант", year: 1962)],
      links: [:],
      kinopub: [kinopub(600, "Музыкальный ринг. Лучшее", year: 1990), kinopub(500, "Музыкальный Ринг", year: 1989)])
    XCTAssertEqual(cards.map(\.id), [500, -1, -2, 600])
  }

  /// TMDB's own exact matches keep their place: they are ordered by how known they are.
  func testExactKinopubNameStandsAfterTMDBsExactOnes() {
    let cards = UnifiedSearch.merge(
      query: "Дракула",
      hits: [hit(1, "Дракула", year: 1992), hit(2, "Дракула", year: 2020), hit(3, "Дракула 2000", year: 2000)],
      links: [:], kinopub: [kinopub(500, "Дракула", year: 1980)])
    XCTAssertEqual(cards.map(\.id), [-1, -2, 500, -3])
  }

  /// Rows are being read by then: nothing moves them.
  func testLateExactNameOnlyAddsAtTheEnd() {
    var late = kinopub(500, "Ринг", year: 1989)
    late.isLate = true
    let cards = UnifiedSearch.merge(query: "Ринг", hits: [hit(1, "Ринги", year: 2019)], links: [:], kinopub: [late])
    XCTAssertEqual(cards.map(\.id), [-1, 500])
  }

  private func known(_ itemID: Int, _ title: String, year: Int) -> KnownTitles.Title {
    KnownTitles.Title(itemID: itemID, tmdbKey: nil, title: title, originalTitle: nil, year: year, isSeries: false)
  }

  /// The viewer's own titles go over strangers, a weaker match never over an exact one.
  @MainActor
  func testKnownTitlesLeadAmongEqualMatches() {
    let hits = [hit(1, "Дюна", year: 2021), hit(2, "Дюна", year: 1984), hit(3, "Дюна: Часть вторая", year: 2024),
                hit(4, "Дюна: Пророчество", year: 2024), hit(5, "Дон", year: 2000)]
    let order = { (titles: [KnownTitles.Title], ids: Set<Int>) in
      UnifiedSearch.merge(query: "дюна", hits: hits, links: [:], kinopub: [self.kinopub(500, "Дюна: Мир", year: 2001)],
                          known: KnownTitles(titles: titles, ids: ids)).map(\.id)
    }
    XCTAssertEqual(order([], []), [-1, -2, -3, -4, -5, 500])
    // By name and year: the page was opened under Кинопаб's id. «Дон» matches less.
    XCTAssertEqual(order([known(77, "Дюна", year: 1985)], [-4, -5]), [-2, -1, -4, -3, -5, 500])
    XCTAssertEqual(order([], [500]), [-1, -2, 500, -3, -4, -5])
    XCTAssertEqual(order([known(77, "Дюна", year: 2000)], []), [-1, -2, -3, -4, -5, 500], "a namesake")
  }

  @MainActor
  func testLateKnownTitleMovesNothing() {
    var late = kinopub(500, "Ринг", year: 1989)
    late.isLate = true
    let cards = UnifiedSearch.merge(query: "Ринг", hits: [hit(1, "Ринги", year: 2019)], links: [:], kinopub: [late],
                                    known: KnownTitles(titles: [], ids: [500]))
    XCTAssertEqual(cards.map(\.id), [-1, 500])
  }

  @MainActor
  func testRecentTitlesAreKeptLatestFirst() {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("Recent-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: file) }
    let store = RecentTitles(file: file)
    var film = known(77, "Дюна", year: 2021)
    film.tmdbKey = "movie/438631"
    store.note(film)
    store.note(known(78, "Сёгун", year: 2024))
    store.note(known(77, "Дюна", year: 2021))
    store.note(known(79, "", year: 2021))
    store.flush()
    let kept = RecentTitles(file: file).titles
    XCTAssertEqual(kept.map(\.itemID), [77, 78])
    XCTAssertEqual(kept.first?.tmdbKey, "movie/438631", "a page just opened does not know it yet")
    XCTAssertTrue(KnownTitles(titles: kept).contains(ExternalTitle(tmdbID: 438631, isSeries: false).itemID))
    store.clear()
    store.flush()
    XCTAssertTrue(RecentTitles(file: file).titles.isEmpty)
  }
}

/// The Mac field's drop-down (`SearchSuggestion`).
final class SearchSuggestionTests: XCTestCase {
  private func kinopub(_ id: Int, _ value: String, type: String = "movie") -> SearchSuggestion {
    SearchSuggestion(entry: SearchAutocompleteEntry(id: id, value: value, type: type))
  }

  private func tmdb(_ key: String, _ title: String, _ original: String? = nil, year: Int) -> SearchSuggestion {
    SearchSuggestion(source: .tmdb(key), title: title, originalTitle: original, year: year, isSeries: false)
  }

  func testKinopubRowIsReadIntoNamesAndYear() {
    let row = kinopub(1, "Матрица / The Matrix (1999)")
    XCTAssertEqual(row.title, "Матрица")
    XCTAssertEqual(row.originalTitle, "The Matrix")
    XCTAssertEqual(row.year, 1999)
    XCTAssertNil(kinopub(2, "Матч (2012)").originalTitle)
  }

  /// The original name is shown only when it is what matched.
  func testCaptionNamesTheOriginalThatMatched() {
    let row = kinopub(1, "Север ада / Home Sweet Hell (2014)")
    XCTAssertEqual(row.caption(for: "home sw"), "Home Sweet Hell · 2014")
    XCTAssertEqual(row.caption(for: "север"), "2014")
  }

  /// kino.pub's type-ahead is fuzzy; the exact name leads, the 3D copy is folded.
  func testFuzzyRowsAreDropped() {
    let rows = [kinopub(1, "Ноль / Zero (2018)"), kinopub(2, "Аватар: Путь воды / Avatar 2 (2022)"),
                kinopub(3, "Аватар / Avatar (2009)"), kinopub(4, "Аватар / Avatar (2009)", type: "3d")]
    XCTAssertEqual(SearchSuggestion.relevant(rows, for: "аватар").map(\.id), [.kinopub(3), .kinopub(2)])
    XCTAssertTrue(SearchSuggestion.relevant(rows, for: "нолан").isEmpty)
  }

  /// The later source only adds under what is on screen, without the same title twice.
  func testLaterSourceNeverMovesRows() {
    let shown = [kinopub(3, "Аватар / Avatar (2009)")]
    let later = [tmdb("movie/9", "Аватары", year: 2015), tmdb("movie/19995", "Аватар", "Avatar", year: 2009)]
    XCTAssertEqual(SearchSuggestion.adding(later, to: shown).map(\.id), [.kinopub(3), .tmdb("movie/9")])
  }

  /// TMDB knows which of the namesakes is out now; a name only begun needs no such order.
  func testExactNameWaitsForTMDBsOrder() {
    let rows = [kinopub(1, "Спасатели Малибу / Baywatch (1989)", type: "serial")]
    XCTAssertTrue(SearchSuggestion.waitsForTMDB(rows, for: "спасатели малибу"))
    XCTAssertTrue(SearchSuggestion.waitsForTMDB(rows, for: "baywatch"))
    XCTAssertFalse(SearchSuggestion.waitsForTMDB(rows, for: "спасатели"))
  }

  func testNamesakesStandInTMDBsOrderThenKinopubsOwn() {
    let name = "Спасатели Малибу"
    let rows = SearchSuggestion.together(
      tmdb: [tmdb("tv/248172", name, year: 2027), tmdb("tv/4386", name, year: 1989), tmdb("movie/1", "\(name) 2", year: 2020)],
      kinopub: [kinopub(1, "\(name) (1989)", type: "serial"), kinopub(2, "\(name) (1975)")],
      for: "спасатели малибу")
    XCTAssertEqual(rows.map(\.id), [.tmdb("tv/248172"), .tmdb("tv/4386"), .kinopub(2), .tmdb("movie/1")])
  }

  /// kino.pub's answer to «матрца» (2027-01-01): only what is a typing error away.
  func testSimilarNamesForgiveATypingError() {
    let rows = [kinopub(113, "Матрица / The Matrix (1999)"), kinopub(5, "Мата / Mata (2026)"),
                kinopub(4757, "Матч (2012)"), kinopub(47872, "Матриарх / Matriarch (2018)")]
    XCTAssertEqual(SearchSuggestion.similar(rows, to: "матрца").map(\.id), [.kinopub(113)])
    for (typed, name) in [("interstelar", "Interstellar"), ("титанк", "Титаник"), ("ттианик", "Титаник"),
                          ("игра пристолов", "Игра престолов"), ("во все тяжкии", "Во все тяжкие")] {
      XCTAssertTrue(SearchSuggestion.resembles(typed, in: [name]), typed)
    }
    for (typed, name) in [("нолан", "Ноль"), ("мир", "Мор"), ("матрца время", "Матрица"), ("матч", "Мама")] {
      XCTAssertFalse(SearchSuggestion.resembles(typed, in: [name]), typed)
    }
  }

  /// A title on screen is not offered again: by its id, or TMDB's card of the same film.
  @MainActor
  func testSimilarNamesAreAskedAgainAfterAFailure() async {
    let similar = SimilarTitles()
    let images = TitleImageRoute(baseURL: nil)
    var asked = 0
    await similar.load("матрца", pause: .zero, retries: [.zero, .zero]) { _ in
      asked += 1
      guard asked == 2 else { throw URLError(.timedOut) }
      return [SearchAutocompleteEntry(id: 113, value: "Матрица / The Matrix (1999)", type: "movie")]
    }
    XCTAssertEqual(asked, 2)
    XCTAssertEqual(similar.cards(for: "матрца", besides: [], images: images).map(\.id), [113])
    await similar.load("матрца", pause: .zero, retries: [.zero]) { _ in asked += 1; return [] }
    XCTAssertEqual(asked, 3, "nothing found is an answer")
  }

  /// The viewer's own titles join a source's answer, over strangers of the same match.
  @MainActor
  func testKnownTitlesJoinTheAnswer() {
    let known = KnownTitles(titles: [
      .init(itemID: 50, tmdbKey: nil, title: "Матильда", originalTitle: nil, year: 2017, isSeries: false),
      .init(itemID: 51, tmdbKey: nil, title: "Матрица", originalTitle: "The Matrix", year: 1999, isSeries: false)])
    let images = TitleImageRoute(baseURL: nil)
    let rows = [tmdb("movie/1", "Материнство", year: 2021), tmdb("movie/603", "Матрица", year: 1999)]
    let order = { (query: String) in
      SearchSuggestion.withKnown(rows, known: known, own: known.named(query, limit: 3).map {
        SearchSuggestion(known: $0, images: images, posterWidth: 92)
      }, for: query).map(\.id)
    }
    XCTAssertEqual(order("мат"), [.tmdb("movie/603"), .kinopub(50), .tmdb("movie/1")])
    XCTAssertEqual(order("матрица"), [.tmdb("movie/603"), .tmdb("movie/1")])
  }

  func testSimilarNamesAreNotOnScreenAlready() {
    let rows = [kinopub(113, "Матрица / The Matrix (1999)"), kinopub(7, "Матрица / The Matrix (1999)", type: "3d"),
                kinopub(8, "Матрица времени / Before I Fall (2017)")]
    let shown = [MediaCard(id: -603, posterURL: "", title: "Матрица", year: 1999)]
    XCTAssertEqual(SearchSuggestion.missing(rows, from: shown).map(\.id), [.kinopub(8)])
  }
}

/// The × chips over a listing (`ActiveFilterChips`).
final class ActiveFilterTests: XCTestCase {
  private let genres = (1...5).map { MediaGenre(id: $0, title: "G\($0)") }
  private let countries = (1...6).map { Country(id: $0, title: "C\($0)") }

  private func active(_ filter: LibraryFilter) -> [ActiveFilter] {
    filter.activeFilters(genres: genres, countries: countries)
  }

  func testEachChipTakesOffItselfAlone() {
    var filter = LibraryFilter(sort: .year)
    filter.contentTypes = [.movie, .serial]
    filter.genreIDs = [1, 2]
    filter.countryIDs = [1, 2, 3, 4, 5]
    filter.yearFrom = 2010
    filter.createdWithinDays = 7
    filter.finishedOnly = true
    filter.kinopoiskMin = 7.5
    filter.imdbMax = 9
    filter.minimumQuality = .uhd4K
    filter.want4K = true
    let chips = active(filter)
    // Two types, two genres, one for five countries, then one each.
    XCTAssertEqual(chips.count, 11)
    XCTAssertEqual(Set(chips.map(\.group)).count, filter.activeFilterCount)
    for chip in chips {
      var less = filter
      chip.remove(&less)
      XCTAssertEqual(Set(active(less).map(\.id)), Set(chips.map(\.id)).subtracting([chip.id]), chip.id)
      XCTAssertEqual(less.sort, .year)
    }
    for chip in chips { chip.remove(&filter) }
    XCTAssertFalse(filter.hasActiveFilters)
  }
}

#if os(macOS)
@MainActor
final class MacSearchNavigationTests: XCTestCase {
  func testTypingLeavesThePageAndReturnOpensResults() {
    let state = NavigationState()
    state.selectedTab = .home
    state.macSearchFieldText = "home"
    state.toolbarSearchTextChanged()
    XCTAssertEqual(state.selectedTab, .home)
    XCTAssertEqual(state.macSearchQuery, "")
    state.submitToolbarSearch()
    XCTAssertEqual(state.selectedTab, .search)
    XCTAssertEqual(state.macSearchQuery, "home")
  }

  /// Return over a title opened from the results goes back to results.
  func testReturnOverAnOpenedTitleShowsResults() {
    let state = NavigationState()
    state.macSearchFieldText = "home"
    state.submitToolbarSearch()
    state.push(.detailsById(1))
    state.macSearchFieldText = "home sweet"
    state.toolbarSearchTextChanged()
    XCTAssertEqual(state.searchRoutes.count, 1)
    state.submitToolbarSearch()
    XCTAssertTrue(state.searchRoutes.isEmpty)
    XCTAssertEqual(state.macSearchQuery, "home sweet")
  }

  /// A row picked in the drop-down opens over the page on screen: no Search page, the
  /// submitted query as it was, Back to where it was picked.
  func testPickedRowOpensOverThePage() {
    let state = NavigationState()
    state.macSearchFieldText = "home"
    state.submitToolbarSearch()
    state.selectedTab = .movies
    state.push(.detailsById(1))
    let page = state.currentLocation
    state.macSearchFieldText = "lost"
    state.openFromSearchField(.detailsById(2))
    XCTAssertEqual(state.currentLocation, NavigationLocation(tab: .movies, path: page.path + [.detailsById(2)]))
    XCTAssertEqual(state.macSearchQuery, "home")
  }

  /// The sidebar empties the field; Back to the results brings the query back.
  func testSidebarPlaceEmptiesTheField() {
    let state = NavigationState()
    state.macSearchFieldText = "home"
    state.submitToolbarSearch()
    let results = state.currentLocation
    state.selectedTab = .movies
    state.leaveSearch()
    XCTAssertEqual(state.macSearchFieldText, "")
    state.restore(results)
    XCTAssertEqual(state.macSearchQuery, "home")
  }

  /// Back out of Search empties the field as the sidebar does; Forward brings the query back.
  func testBackOutOfSearchEmptiesTheField() {
    let state = NavigationState()
    state.selectedTab = .movies
    let place = state.currentLocation
    state.macSearchFieldText = "home"
    state.submitToolbarSearch()
    state.macHistory.didMove(from: place, to: state.currentLocation)
    let results = state.currentLocation
    state.goBack()
    XCTAssertEqual(state.currentLocation, place)
    XCTAssertEqual(state.macSearchFieldText, "")
    state.macHistory.didMove(from: results, to: place)
    state.goForward()
    XCTAssertEqual(state.currentLocation, results)
    XCTAssertEqual(state.macSearchFieldText, "home")
    XCTAssertEqual(state.macSearchQuery, "home")
  }

  /// Back from a title opened from the results goes to the results, query and all.
  func testBackToTheResultsKeepsTheField() {
    let state = NavigationState()
    state.macSearchFieldText = "home"
    state.submitToolbarSearch()
    let results = state.currentLocation
    state.push(.detailsById(1))
    state.macHistory.didMove(from: results, to: state.currentLocation)
    state.goBack()
    XCTAssertEqual(state.currentLocation, results)
    XCTAssertEqual(state.macSearchFieldText, "home")
  }
}
#endif
