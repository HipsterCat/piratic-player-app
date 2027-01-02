//
//  HomeCatalogListsTests.swift
//  PiraticTests
//
//  Which lists Home and the kind pages draw from: a kind's hero is what is out now, not
//  kino.pub's all-time list (Sasha, 2026-12-22: «сверху баннер со старьем… на аниме»).
//

import XCTest
import KinoPubBackend
@testable import PiraticMetadata
import PiraticUI
@testable import Piratic

@MainActor
final class HomeCatalogListsTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23

  func testKindHeroNeverSendsThePeriodKinopubIgnores() {
    for source in HomeCatalog.HeroSource.allCases {
      guard let kind = source.kind else { continue }
      XCTAssertNil(source.filter.period, source.rawValue)
      XCTAssertNotNil(source.filter.createdWithinDays, source.rawValue)
      XCTAssertEqual(source.filter.kinds, [kind])
    }
  }

  func testAnimeHeroLeadsWithTheSeason() {
    let lists = HomeCatalog.currentLists(.anime, now: now)
    XCTAssertEqual(lists.first, "v1/lists/mal/season")
    XCTAssertTrue(lists.last?.contains("primary_release_date.gte=2025-12-") == true)
  }

  func testEveryKindHeroListIsBoundedByDates() {
    for kind in [CatalogKind.cartoons, .documentaries, .tvShows] {
      let lists = HomeCatalog.currentLists(kind, now: now)
      XCTAssertFalse(lists.isEmpty)
      for list in lists { XCTAssertTrue(list.contains("date.gte=") && list.contains("date.lte="), list) }
    }
  }

  /// The anime sites' own scores stand on their own pages only (Sasha, 2026-12-25); a title
  /// the site has not scored keeps the usual ones.
  func testAnimeServicePagesShowTheirOwnScores() throws {
    XCTAssertTrue(ServicePage.myAnimeList.lists.allSatisfy { $0.scoredBy == .myAnimeList })
    XCTAssertTrue(ServicePage.shikimori.lists.allSatisfy { $0.scoredBy == .shikimori })
    XCTAssertTrue(ServicePage.ivi.lists.allSatisfy { $0.scoredBy == nil })
    XCTAssertTrue(HomeCatalog.guestLists(contentType: nil, kind: .anime, now: now).allSatisfy { $0.scoredBy == nil })

    let images = AppContext.shared.metadataService.images
    var title = CatalogTitlesClient.ListTitle(
      tmdbID: 209_867, isSeries: true, title: "Фрирен", originalTitle: nil, year: 2023, posterPath: nil,
      voteAverage: 8.8, voteCount: 1065, overview: nil)
    let row = #"{"ratings": {"imdb": {"value": 8.9, "votes": 88977}, "mal": {"value": 9.24, "votes": 963464}}}"#
    title.row = try JSONDecoder().decode(CatalogTitlesClient.CatalogRow.self, from: Data(row.utf8))
    let onMAL = HomeCatalog.guestCard(title, images: images, scoredBy: .myAnimeList).scores
    XCTAssertEqual(onMAL.heroScores.map(\.source), [.myAnimeList])
    XCTAssertEqual(onMAL.imdb, 8.9)
    XCTAssertEqual(HomeCatalog.guestCard(title, images: images, scoredBy: .shikimori).scores.heroScores.map(\.source),
                   [.imdb, .tmdb])
    XCTAssertEqual(HomeCatalog.guestCard(title, images: images).scores.heroScores.map(\.source), [.imdb, .tmdb])
    XCTAssertNotEqual(Route.tmdbList(path: "v1/lists/mal/top", title: "", coming: false, scoredBy: .myAnimeList),
                      Route.tmdbList(path: "v1/lists/mal/top", title: "", coming: false))
  }

  /// «Пацаны»: the card said «Всего 4», the list left out «Рассвет Воут» of March 2027
  /// (Sasha, 2026-12-28).
  func testFranchiseIsShownWholeWithWhatIsStillToCome() {
    func part(_ id: Int, _ day: String?) -> CatalogTitlesClient.ListTitle {
      var title = CatalogTitlesClient.ListTitle(tmdbID: id, isSeries: true, title: "\(id)", originalTitle: nil, year: nil,
                                                posterPath: nil, voteAverage: nil, voteCount: nil, overview: nil)
      title.releaseDay = day
      return title
    }
    let titles = [part(76_479, "2019-07-25"), part(259_878, "2027-03-03"), part(1, nil)]
    func shown(_ path: String) -> [Int] {
      HomeCatalog.openedListShown(titles, path: path, digitalOnly: true, today: now).map(\.tmdbID)
    }
    XCTAssertEqual(shown("v1/lists/franchise/tv-259878"), [76_479, 259_878, 1])
    XCTAssertEqual(shown("v1/lists/collection/1241"), [76_479, 259_878, 1])
    XCTAssertEqual(shown("v1/lists/trakt/12"), [76_479])
    XCTAssertEqual(shown("tv/popular"), [76_479])
  }

  // MARK: «Скрыть аниме»

  private func animated(_ id: Int, language: String) -> CatalogTitlesClient.ListTitle {
    var title = CatalogTitlesClient.ListTitle(tmdbID: id, isSeries: true, title: "\(id)", originalTitle: nil, year: 2020,
                                              posterPath: nil, voteAverage: nil, voteCount: nil, overview: nil)
    title.releaseDay = "2020-01-01"
    title.tmdbGenreIDs = [16]
    title.originalLanguage = language
    return title
  }

  func testHiddenAnimeLeavesListsButNotFranchisesOrAnimeCharts() {
    let titles = [animated(1, language: "ja"), animated(2, language: "en")]
    XCTAssertEqual(HomeCatalog.guestShown(titles, coming: false, hidesAnime: true, today: now).map(\.tmdbID), [2])
    XCTAssertEqual(HomeCatalog.guestShown(titles, coming: false, hidesAnime: false, today: now).map(\.tmdbID), [1, 2])
    XCTAssertEqual(HomeCatalog.openedListShown(titles, path: "v1/lists/franchise/tv-1", digitalOnly: false,
                                               hidesAnime: true, today: now).count, 2)
    for list in HomeCatalog.guestLists(contentType: nil, kind: .anime, now: now) + ServicePage.shikimori.lists + ServicePage.myAnimeList.lists {
      XCTAssertTrue(AnimeVisibility.isAnimeList(list.path), list.path)
    }
    for list in HomeCatalog.guestLists(contentType: nil, kind: .cartoons, now: now) {
      XCTAssertFalse(AnimeVisibility.isAnimeList(list.path), list.path)
    }
  }

  func testAStudioOfAnimeIsAboutItAGenreIsNot() {
    let page = [animated(1, language: "ja"), animated(2, language: "ja"), animated(3, language: "en")]
    XCTAssertTrue(AnimeVisibility.isAboutAnime("discover/movie?with_companies=10342", firstPage: page))
    XCTAssertFalse(AnimeVisibility.isAboutAnime("discover/tv?with_genres=16", firstPage: page))
    XCTAssertFalse(AnimeVisibility.isAboutAnime("v1/lists/trakt/12", firstPage: []))
  }

  func testAFilterThatAsksForAnimeIsObeyed() {
    var filter = LibraryFilter(sort: .views)
    XCTAssertFalse(AnimeVisibility.asksForAnime(filter))
    filter.genreIDs = [25]
    XCTAssertTrue(AnimeVisibility.asksForAnime(filter))
    filter = LibraryFilter(sort: .views)
    filter.kinds = [.anime]
    XCTAssertTrue(AnimeVisibility.asksForAnime(filter))
  }

  /// A page of nothing but anime adds no card, and a grid asks on only from a new one.
  func testAnAllAnimePageIsReadPast() async throws {
    func item(_ id: Int, anime: Bool) -> MediaItem {
      title(.serial, year: 2020, created: 0, id: id, genres: anime ? [TypeClass(id: 25, title: "Аниме")] : [])
    }
    let pages = [1: [item(1, anime: true), item(2, anime: true)], 2: [item(3, anime: true), item(4, anime: false)], 3: [item(5, anime: false)]]
    func read(_ page: Int) -> PaginatedData<MediaItem> {
      PaginatedData(items: pages[page] ?? [], pagination: Pagination(total: 3, current: page, perpage: 2))
    }
    let hidden = try await AnimeVisibility.firstShown(from: 1, hides: true) { read($0) }
    XCTAssertEqual(hidden.data.items.map(\.id), [4])
    XCTAssertEqual(hidden.data.pagination.current, 2, "the next page is the third")
    XCTAssertEqual(hidden.hidden, 3)
    let all = try await AnimeVisibility.firstShown(from: 1, hides: false) { read($0) }
    XCTAssertEqual(all.data.items.map(\.id), [1, 2])
  }

  func testListsAreTakenInTurnsEachIdOnce() {
    XCTAssertEqual(HomeCatalog.inTurns([[1, 2, 3], [2, 4]]), [1, 2, 4, 3])
    XCTAssertEqual(HomeCatalog.inTurns([]), [])
  }

  /// The three pages kept their chart under one key: a film led Series (Sasha, 2026-12-25).
  func testMoviesAndSeriesBannersDrawFromTheirOwnLists() {
    let home = HomeCatalog.heroSources(contentType: nil, trending: true)
    let movies = HomeCatalog.heroSources(contentType: .movie, trending: true)
    let series = HomeCatalog.heroSources(contentType: .serial, trending: true)
    XCTAssertEqual(home.compactMap(\.trendingKind), [.all])
    XCTAssertEqual(movies.compactMap(\.trendingKind), [.movie])
    XCTAssertEqual(series.compactMap(\.trendingKind), [.tv])
    XCTAssertTrue(Set(movies.map(\.rawValue)).isDisjoint(with: series.map(\.rawValue)))
    let charts = (home + movies + series).filter { $0.trendingKind != nil }.map(\.rawValue)
    XCTAssertEqual(Set(charts).count, 3)
    for key in charts { XCTAssertEqual(RowKey.homeSection(key).ttl, 3 * 60 * 60) }
  }

  func testBannerPutsWhatBeganLatelyFirst() {
    XCTAssertEqual(HomeCatalog.newestFirst([2017, 2026, 2022, 2025], year: { $0 }, now: now), [2026, 2025, 2017, 2022])
  }

  func testBannerTakesOnlyWhatIsNewOnKinopub() {
    // kino.pub's own dates on 2026-12-23.
    XCTAssertFalse(HomeCatalog.isCurrent(title(.movie, year: 2026, created: 1_791_200_484), now: now), "Человек-паук, 5 октября")
    XCTAssertFalse(HomeCatalog.isCurrent(title(.movie, year: 2026, created: 1_794_074_895), now: now), "Одиссея, 7 ноября")
    XCTAssertTrue(HomeCatalog.isCurrent(title(.movie, year: 2026, created: 1_797_571_939), now: now), "Рэй Ганн, 18 декабря")
    XCTAssertFalse(HomeCatalog.isCurrent(title(.movie, year: 1994, created: 1_797_571_939), now: now), "an old film added lately")
    XCTAssertTrue(HomeCatalog.isCurrent(title(.serial, year: 2022, created: 1_668_408_484, updated: 1_797_607_852), now: now),
                  "Король Талсы: new episodes")
    XCTAssertFalse(HomeCatalog.isCurrent(title(.serial, year: 2026, created: 1_790_000_000, updated: 1_795_000_000), now: now))
    XCTAssertTrue(HomeCatalog.isCurrent(title(.movie, year: 2026, created: 0), now: now), "no date")
  }

  /// TMDB's charts of 2026-12-25: the week picks the titles, the day orders them.
  func testBannerLeadsWithTodaysMostWatched() {
    let week = ["tmdb:movie/940009", "tmdb:movie/1457866", "tmdb:tv/224377", "tmdb:tv/296244", "tmdb:tv/259909"]
    let today = ["tmdb:tv/224377", "tmdb:movie/1003596", "tmdb:movie/1457866", "tmdb:movie/940009", "tmdb:tv/259909",
                 "tmdb:tv/224377"]
    XCTAssertEqual(HomeCatalog.todaysOrder(week, today: today) { $0 },
                   ["tmdb:tv/224377", "tmdb:movie/1457866", "tmdb:movie/940009", "tmdb:tv/259909", "tmdb:tv/296244"])
    XCTAssertEqual(HomeCatalog.todaysOrder(week, today: []) { $0 }, week, "no chart of the day")
  }

  func testBannerIsDrawnAgainAfterSixHours() {
    XCTAssertTrue(HomeCatalog.isBannerOutdated(drawnFrom: now.addingTimeInterval(-7 * 3600), latest: now))
    XCTAssertFalse(HomeCatalog.isBannerOutdated(drawnFrom: now.addingTimeInterval(-4 * 3600), latest: now))
    XCTAssertFalse(HomeCatalog.isBannerOutdated(drawnFrom: nil, latest: now))
  }

  private func title(_ type: MediaType, year: Int, created: Int, updated: Int = 0, id: Int = 1, genres: [TypeClass] = []) -> MediaItem {
    MediaItem(id: id, type: type.rawValue, subtype: "", title: "T", year: year, cast: "", director: "",
              genres: genres, countries: [], voice: nil, duration: KinoPubBackend.Duration(average: 0, total: 0), langs: 0, quality: 0,
              plot: "", imdb: 1, imdbRating: nil, imdbVotes: nil, kinopoisk: nil, kinopoiskRating: nil,
              kinopoiskVotes: nil, rating: 0, ratingVotes: 0, ratingPercentage: 0, views: 0, comments: 0,
              posters: Posters(small: "", medium: "", big: "", wide: ""), trailer: nil, finished: false,
              advert: false, poorQuality: false, createdAt: created, updatedAt: updated, inWatchlist: nil,
              subscribed: nil, ac3: nil, bookmarks: nil, seasons: nil, videos: nil)
  }

  func testHiddenRowsKeepTheirPlacesWhenShownOnesMove() {
    XCTAssertEqual(SectionOrder.merged(["a", "b", "c", "d"], shown: ["d", "a", "c"]), ["d", "b", "a", "c"])
  }

  // MARK: - «Трейлеры и тизеры»

  private func row(_ id: String, _ cards: [Int]) -> MediaRow {
    MediaRow(id: id, title: id, cards: cards.map { MediaCard(id: $0, posterURL: "", title: "\($0)") })
  }

  func testTrailersRowIsNeitherTheBannersNorDeduplicated() {
    let rows = [row(HomeCatalog.trailersRowID, [1, 2]), row("trending", [1, 2, 3])]
    let hero = [MediaCard(id: 1, posterURL: "", title: "1")]
    let under = HomeCatalog.guestRowsUnderHero(rows, hero: hero)
    XCTAssertEqual(under.map(\.id), rows.map(\.id))
    XCTAssertEqual(under.map { $0.cards.map(\.id) }, [[1, 2], [2, 3]])
    XCTAssertEqual(HomeCatalog.withoutRepeats(rows.reversed()).last?.cards.map(\.id), [1, 2])
  }

  @MainActor
  func testTrailersRowOpensItsOwnList() {
    guard case .tmdbList(let path, let title, _, let fromRow, _) = HomeCatalog.trailersPage(title: "Трейлеры") else {
      return XCTFail("not a list")
    }
    XCTAssertEqual(path, HomeCatalog.trailersPath)
    XCTAssertEqual(title, "Трейлеры")
    XCTAssertTrue(fromRow)
  }

  func testNewSectionComesAfterTheOneItFollowsByDefault() {
    let defaults = ["a", "b", "new", "c"]
    XCTAssertEqual(SectionVisibilityStore.merged(["c", "b", "a"], defaults: defaults), ["c", "b", "new", "a"])
    XCTAssertEqual(SectionVisibilityStore.merged(["b", "c"], defaults: ["new", "b", "c"]), ["new", "b", "c"])
    XCTAssertEqual(SectionVisibilityStore.merged(["c", "new", "b", "a"], defaults: defaults), ["c", "new", "b", "a"])
  }

  func testTrailerCardIsWideAndPlaysItsOwnSeason() throws {
    let json = #"""
    {"view":"rows","results":[
      {"id":5,"type":"tv","title":"Эмили в Париже","ids":{"tmdb":"tv/82596"},"sources":{},
       "release":{"kind":"season","date":"2026-12-24","season":6},"youtube":{"key":"yt","name":"Сезон 6"}},
      {"id":6,"type":"movie","title":"Клифф Бут","ids":{"tmdb":"movie/1"},"sources":{},
       "release":{"kind":"digital","date":"2026-12-28","season":null}}
    ]}
    """#
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: nil))
    let cards = titles.map { HomeCatalog.trailerCard(MediaCard(id: 9, posterURL: "p", title: $0.title), title: $0) }
    XCTAssertEqual(cards.map(\.trailer), [MediaCardTrailer(tmdbKey: "tv/82596", season: 6, youTubeKey: "yt", youTubeName: "Сезон 6"),
                                          MediaCardTrailer(tmdbKey: "movie/1", season: nil)])
    XCTAssertTrue(cards.allSatisfy { $0.isLandscape && $0.primaryAction == .play })
    XCTAssertTrue(try XCTUnwrap(cards[0].overlayLabel).contains("24"))
    XCTAssertTrue(try XCTUnwrap(cards[1].overlayLabel).contains("28"))
  }

  // MARK: - Lists of the other services (`ServiceLists.swift`)

  func testEveryPagesListsHaveTheirOwnIdsAndNames() {
    for page in ServiceListStore.Page.allCases {
      let items = page.items
      XCTAssertFalse(items.isEmpty, page.rawValue)
      XCTAssertEqual(Set(items.map(\.id)).count, items.count, page.rawValue)
      for item in items { XCTAssertFalse(item.title.contains("_"), "\(item.id): \(item.title)") }
    }
  }

  func testAnimeListsAreMyAnimeLists() {
    let lists = HomeCatalog.guestLists(contentType: nil, kind: .anime, now: now)
    XCTAssertEqual(lists.first?.path, "v1/lists/mal/season")
    XCTAssertEqual(lists.first?.source, "MyAnimeList")
    XCTAssertEqual(lists.filter(\.coming).map(\.path), ["v1/lists/mal/upcoming"])
  }

  func testGenreShelvesAreOfTheLastYears() {
    let lists = HomeCatalog.guestLists(contentType: .movie, kind: nil, now: now)
    for list in lists where list.path.contains("with_genres=") {
      XCTAssertTrue(list.path.contains("primary_release_date.gte=2023-12-"), list.path)
    }
  }

  func testStreamingServicesListOnlyWhatTheyHave() {
    let services = Dictionary(uniqueKeysWithValues: StreamingService.all.map { ($0.id, $0) })
    XCTAssertEqual(services.count, StreamingService.all.count)
    XCTAssertTrue(services["netflix"]?.path(for: .serial)?.contains("with_networks=213&") == true)
    XCTAssertTrue(services["netflix"]?.path(for: .movie)?.contains("with_watch_providers=8&") == true)
    XCTAssertTrue(services["crunchyroll"]?.path(for: .serial)?.contains("with_watch_providers=283&") == true)
    XCTAssertNil(services["start"]?.path(for: .movie))
    XCTAssertNil(services["mubi"]?.path(for: .serial))
    XCTAssertNil(services["netflix"]?.path(for: nil))
  }

  func testViewersOrderAndTicksAreKept() throws {
    let suite = "HomeCatalogListsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ServiceListStore(defaults: defaults)
    let ids = store.ordered(.anime).map(\.id)
    store.move(ids[2], by: -1, on: .anime)
    store.setVisible(false, id: ids[0], on: .anime)

    let again = ServiceListStore(defaults: defaults)
    XCTAssertEqual(Array(again.ordered(.anime).map(\.id).prefix(3)), [ids[0], ids[2], ids[1]])
    XCTAssertEqual(again.visible(ids, on: .anime, id: { $0 }).first, ids[2])
    // A list an update adds is shown at the end, not lost.
    XCTAssertEqual(again.visible(ids + ["new"], on: .anime, id: { $0 }).last, "new")

    again.resetToDefaults()
    XCTAssertEqual(ServiceListStore(defaults: defaults).ordered(.anime).map(\.id), ids)
  }

  func testSoap4meRowsStandBesideTheNewest() {
    for (type, path) in [(MediaType.movie, "v1/lists/soap4me/movies"), (.serial, "v1/lists/soap4me/series")] {
      let lists = HomeCatalog.guestLists(contentType: type, kind: nil, now: now)
      XCTAssertEqual(lists.first { $0.path == path }?.source, "soap4.me")
      XCTAssertNotEqual(lists.first?.path, path)
    }
  }

  func testIviListsStandUnderTheirGroups() throws {
    // As the worker sends them (`/v1/lists`).
    let json = """
    {"id": "ivi", "lists": [
      {"id": "ivi/1", "title": "1", "path": "v1/lists/ivi/1", "group": "best"},
      {"id": "ivi/2", "title": "2", "path": "v1/lists/ivi/2", "group": "holidays"},
      {"id": "ivi/3", "title": "3", "path": "v1/lists/ivi/3", "group": "new kind"}
    ]}
    """
    let section = try JSONDecoder().decode(CatalogTitlesClient.ListSection.self, from: Data(json.utf8))
    let summer = GuestCollectionsView.makeSources(from: [section], now: Date(timeIntervalSince1970: 1_782_000_000))
    XCTAssertEqual(summer.map(\.title), ["Иви"])
    // A group this version does not know is left out, not shown under a raw key.
    XCTAssertEqual(summer.first?.subcategories.first?.groups.map { $0.lists.map(\.title) }, [["1"], ["2"]])
    // In December the New Year's lists come first.
    let winter = GuestCollectionsView.makeSources(from: [section], now: now)
    XCTAssertEqual(winter.first?.subcategories.first?.groups.first?.lists.map(\.title), ["2"])
  }

  /// A row's «›» page starts as the row does and still holds the titles the hero took
  /// (Sasha, 2026-12-23).
  func testRowPageStartsWithTheRowAndKeepsTheHeroTitles() {
    let all = (1...5).map { MediaCard(id: $0, posterURL: "", title: "\($0)") }
    let row = HomeCatalog.guestRowsUnderHero([MediaRow(id: "row", title: "", cards: all)], hero: Array(all.prefix(2)))
    XCTAssertEqual(HomeCatalog.guestSeedCards(shown: row[0].cards, all: all).map(\.id), [3, 4, 5, 1, 2])
    XCTAssertEqual(HomeCatalog.guestSeedCards(shown: [], all: all).map(\.id), [1, 2, 3, 4, 5])
  }

  func testGenrePageHasEveryServiceThatFilesByGenre() {
    let crime = ServiceGenre(tmdbID: 80, isSeries: true, title: "").lists(now: now)
    XCTAssertEqual(Set(crime.map(\.source)), ["TMDB", "Trakt", "soap4.me", "Service_Ivi".localized])
    XCTAssertTrue(crime.contains { $0.path == "v1/lists/ivi/series-popular-crime" })
    XCTAssertEqual(Set(crime.map(\.id)).count, crime.count)
    // Neither has them: such a list would answer 404.
    let western = ServiceGenre(tmdbID: 37, isSeries: true, title: "").lists(now: now)
    XCTAssertFalse(western.contains { $0.path.hasPrefix("v1/lists/ivi/") })
    let films = ServiceGenre(tmdbID: 28, isSeries: false, title: "").lists(now: now)
    XCTAssertFalse(films.contains { $0.path.hasPrefix("v1/lists/soap4me/") })
  }

  /// Two charts of the same week begin alike: the lower row starts with its own titles.
  func testRowsLeaveOutWhatTheRowsAboveBeginWith() {
    func row(_ id: String, _ ids: ClosedRange<Int>) -> MediaRow {
      MediaRow(id: id, title: "", cards: ids.map { MediaCard(id: $0, posterURL: "", title: "\($0)") })
    }
    let rows = HomeCatalog.withoutRepeats([row("a", 1...20), row("b", 5...24), row("c", 1...10)])
    XCTAssertEqual(rows[0].cards.map(\.id), Array(1...20))
    XCTAssertEqual(rows[1].cards.map(\.id), Array(9...24))
    // Too little left without them: the row stays whole.
    XCTAssertEqual(rows[2].cards.map(\.id), Array(1...10))
  }

  /// Кинопаб's shelves by genre (Sasha, 2027-01-02: «Пацаны» opened three in a row): every
  /// row above counts, and a row that can be filled keeps only its own titles however few.
  func testShelvesOfOnePageShareNoOpenings() {
    func row(_ id: String, _ ids: [Int]) -> MediaRow {
      MediaRow(id: id, title: "", cards: ids.map { MediaCard(id: $0, posterURL: "", title: "\($0)") })
    }
    let fillers = (1...7).map { n in row("filler\(n)", Array(n * 100..<n * 100 + 8)) }
    let page = [row("continue", [3]), row("top", Array(1...12))] + fillers
      + [row("drama", Array(1...12)), row("over", [1, 2, 9]), row("comedy", [1, 9, 30])]
    let drawn = HomeCatalog.withoutRepeats(page, rowsAbove: page.count, aside: ["continue"], whole: ["over"])
    XCTAssertEqual(drawn[0].cards.map(\.id), [3])
    XCTAssertEqual(drawn[1].cards.map(\.id), Array(1...12))
    XCTAssertEqual(drawn[9].cards.map(\.id), [9, 10, 11, 12])
    XCTAssertEqual(drawn[10].cards.map(\.id), [1, 2, 9])
    XCTAssertEqual(drawn[11].cards.map(\.id), [30])
  }

  /// Every list of the page is the same one: each shelf goes on where the ones above stopped,
  /// with a screenful of its own on the first drawing, and its next pages follow.
  func testAPageOfAlikeListsFillsEveryShelf() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("HomeCatalogListsTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ContentStore(disk: RowSnapshotStore(directory: directory),
                             records: MediaRecordStore(disk: MediaRecordDisk(directory: directory)))
    var content = VideoContentServiceMock()
    content.catalogItems = { _, page, perPage in
      let page = page ?? 1, size = perPage ?? 12
      let ids = Array(1...200).dropFirst((page - 1) * size).prefix(size)
      return PaginatedData(items: ids.map { MediaItem.mock(id: $0, type: "movie") },
                           pagination: Pagination(total: (200 + size - 1) / size, current: page, perpage: size))
    }
    let auth = AuthState(authService: AuthorizationServiceMock(), accessTokenService: AccessTokenServiceMock())
    auth.userState = .authorized
    let catalog = HomeCatalog(itemsService: content, authState: auth, errorHandler: ErrorHandler(),
                              store: store, kind: .standup, watchesHome: false)
    await catalog.fetch()

    let rows = catalog.rows
    XCTAssertGreaterThanOrEqual(rows.count, 3, "\(rows.map(\.id))")
    let openings = rows.map { $0.cards.prefix(8).map(\.id) }
    XCTAssertTrue(openings.allSatisfy { $0.count == 8 }, "\(openings)")
    XCTAssertEqual(Set(openings.flatMap { $0 }).count, rows.count * 8, "\(openings)")
    // The list behind the shelf stays whole, and the shelf goes stale as any other.
    let last = try XCTUnwrap(rows.last)
    let kept = store.cards(.homeSection(last.id)).map(\.id)
    XCTAssertEqual(kept, Array(1...kept.count))

    catalog.loadMore(rowID: last.id)
    for _ in 0..<100 where catalog.rows.last?.cards.count == last.cards.count {
      try await Task.sleep(for: .milliseconds(20))
    }
    let longer = try XCTUnwrap(catalog.rows.last).cards.map(\.id)
    XCTAssertGreaterThan(longer.count, last.cards.count)
    XCTAssertEqual(Array(longer.prefix(last.cards.count)), last.cards.map(\.id))
  }

  func testGuestRowsOpenAsRows() {
    XCTAssertNotEqual(Route.tmdbList(path: "tv/popular", title: "", coming: false, fromRow: true),
                      Route.tmdbList(path: "tv/popular", title: "", coming: false))
  }

  // MARK: Service pages

  func testEveryServicePageHasItsOwnShelves() {
    var ids = Set<String>()
    for service in ServicePage.allCases where service.showsLists {
      XCTAssertGreaterThanOrEqual(service.lists.count, 6, service.rawValue)
      XCTAssertFalse(service.lists[0].coming, service.rawValue)
      for list in service.lists {
        XCTAssertTrue(ids.insert(list.id).inserted, list.id)
        XCTAssertNotEqual(list.titleKey.localized, list.titleKey)
        // One service's lists only.
        XCTAssertEqual(list.source, service.title, list.path)
      }
    }
    XCTAssertTrue(ServicePage.kinopub.lists.isEmpty)
  }

  func testKinopubCapsulesStartWithEverythingAndAreNamed() {
    let capsules = ServicePage.kinopub.capsules
    XCTAssertEqual(capsules.first?.route, .kinopubCatalog)
    XCTAssertEqual(Set(capsules.map(\.id)).count, capsules.count)
    for capsule in capsules { XCTAssertFalse(capsule.title.hasPrefix("Genre_"), capsule.title) }
  }

  func testKinopubPageDoesNotNameItselfOnItsShelves() throws {
    for meta in SectionVisibilityStore.allHomeSections {
      let spec = try XCTUnwrap(HomeCatalog.homeSectionSpecsByID[meta.id])
      let named = HomeCatalog.namedOnItsOwnPage(spec)
      XCTAssertEqual(named.id, spec.id)
      XCTAssertFalse(named.title.contains("Кинопаб") || named.title.contains("Kinopub"), named.title)
    }
  }

  func testHomesCommonRowsTakeServicesInTurnsAndEachTitleOnce() {
    func card(_ id: Int, _ title: String, year: Int?) -> MediaCard {
      MediaCard(id: id, posterURL: "", title: title, year: year)
    }
    let mixed = HomeCatalog.mixed([
      [card(1, "A", year: 2026), card(2, "B", year: 2026)],
      [card(-5, "a", year: 2026), card(-6, "B", year: 2025), card(1, "A", year: 2026)],
    ])
    // The same name and year is one title; another year is another title.
    XCTAssertEqual(mixed.map(\.id), [1, 2, -6])
    XCTAssertFalse(HomeMix.novelties.admits(card(1, "A", year: 1994)))
    for mix in HomeMix.allCases {
      XCTAssertNotNil(HomeCatalog.homeSectionSpecsByID[mix.kinopubSection])
      XCTAssertNotEqual(mix.titleKey.localized, "NewEpisodesTitle")
      for service in ServicePage.allCases {
        // Only lists the service's own page shows too.
        XCTAssertTrue(Set(mix.paths(of: service)).isSubset(of: service.lists.map(\.path)), service.rawValue)
      }
    }
  }

  func testAMixAsksAgainForThePageThatDidNotCome() {
    var progress = HomeCatalog.MixProgress()
    progress.read("a", page: 2, isLast: false)
    progress.read("b", page: 2, isLast: true)
    XCTAssertEqual(progress.next(of: "a"), 3)
    XCTAssertNil(progress.next(of: "b"))
    XCTAssertEqual(progress.next(of: "late"), 1)
  }

  func testServicePlacesAreAGroupOfTheirOwn() {
    let services = SidebarPlace.places(in: .services)
    XCTAssertEqual(services.compactMap(\.service), ServicePage.allCases)
    XCTAssertTrue(services.allSatisfy { SidebarPlace.place(for: $0.tab) == $0 })
    XCTAssertFalse(SidebarPlace.kinopub.worksWithoutSource)
    XCTAssertTrue(SidebarPlace.subscriptions.worksWithoutSource)
    XCTAssertTrue(SidebarPlace.unfinished.worksWithoutSource)
    XCTAssertFalse(SidebarPlace.trakt.defaultVisible)
  }

#if os(tvOS)
  /// The screen saver shows titles once each, the banner's and the unfinished ones first, and
  /// never a collection, a channel, a trailer or a card with no title behind it.
  func testScreenSaverTakesTitlesOnce() {
    func card(_ id: Int, opensCollection: Bool = false) -> MediaCard {
      MediaCard(id: id, posterURL: "", title: "\(id)", opensCollection: opensCollection)
    }
    let cards = HomeCatalog.screenSaverCards(
      banner: [card(1), card(2)],
      rows: [MediaRow(id: "shelf", title: "", cards: [card(2), card(20), card(21), card(22)]),
             MediaRow(id: HomeCatalog.continueWatchingRowID, title: "", cards: [card(10), card(1)]),
             MediaRow(id: HomeCatalog.trailersRowID, title: "", cards: [card(30)]),
             MediaRow(id: HomeCatalog.collectionsRowID, title: "", cards: [card(40, opensCollection: true)]),
             MediaRow(id: "other", title: "", cards: [card(0), card(41, opensCollection: true), card(50)])])
    XCTAssertEqual(cards.map(\.itemID), [1, 2, 10, 20, 21, 50])
  }
#endif
}
