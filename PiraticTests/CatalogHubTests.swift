//
//  CatalogHubTests.swift
//  PiraticTests
//

import XCTest
import KinoPubBackend
import PiraticMetadata
import PiraticUI
@testable import Piratic

@MainActor
final class CatalogHubTests: XCTestCase {
  private let today = Date(timeIntervalSince1970: 1_798_000_000)
  private let studio = CatalogHub(kind: .company, key: "11461", name: "Bad Robot")

  private func query(_ list: CatalogHub.List) -> [String: String] {
    let pairs = (list.path.split(separator: "?").last ?? "").split(separator: "&").map { $0.split(separator: "=") }
    return Dictionary(pairs.map { (String($0[0]), $0.count > 1 ? String($0[1]) : "") }) { first, _ in first }
  }

  func testAStudioIsFilmsAndSeriesAlreadyOut() throws {
    let lists = studio.released(LibraryFilter(sort: .watchers), today: today)
    XCTAssertEqual(lists.map(\.isSeries), [false, true])
    XCTAssertTrue(lists[0].path.hasPrefix("discover/movie?"))
    let films = query(lists[0])
    XCTAssertEqual(films["with_companies"], "11461")
    XCTAssertEqual(films["primary_release_date.lte"], CatalogHub.day(today))
    XCTAssertEqual(films["sort_by"], "popularity.desc")
    XCTAssertNotNil(query(lists[1])["first_air_date.lte"])
  }

  func testANetworkHasSeriesAlone() {
    let network = CatalogHub(kind: .network, key: "49", name: "HBO")
    XCTAssertEqual(network.released(LibraryFilter(), today: today).map(\.isSeries), [true])
    var films = LibraryFilter()
    films.contentTypes = [.movie]
    XCTAssertTrue(network.released(films, today: today).isEmpty)
  }

  func testANetworkThatIsAStudioHasBothLists() {
    let hbo = CatalogHub(kind: .network, key: "49", name: "HBO", studioKey: "3268")
    let lists = hbo.released(LibraryFilter(), today: today)
    XCTAssertEqual(lists.map(\.isSeries), [false, true, true])
    XCTAssertEqual(lists.map { query($0)["with_companies"] }, ["3268", nil, "3268"])
    XCTAssertEqual(lists.map { query($0)["with_networks"] }, [nil, "49", nil])
    XCTAssertNotEqual(hbo, CatalogHub(kind: .network, key: "49", name: "HBO"))
  }

  // MARK: Chosen logo and picture

  private func artStore() throws -> PageArtStore {
    let name = "tests.page-art.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
    return PageArtStore(defaults: try XCTUnwrap(UserDefaults(suiteName: name)))
  }

  private func tmdb(_ file: String) -> PageArtFile { PageArtFile(url: "https://image.tmdb.org/t/p/original/\(file)") }

  func testANetworkThatIsAStudioKeepsItsPicturesUnderBothNumbers() throws {
    let store = try artStore()
    let hbo = CatalogHub(kind: .network, key: "49", name: "HBO", studioKey: "3268")
    XCTAssertEqual(hbo.artSubjects.map(\.key), ["network/49", "company/3268"])
    XCTAssertTrue(CatalogHub(kind: .genre, key: "18", name: "Drama").artSubjects.isEmpty)
    store.set(tmdb("a.png"), slot: .logo, for: hbo.artSubjects)
    store.set(tmdb("b.jpg"), slot: .picture, for: hbo.artSubjects)
    XCTAssertEqual(store.logo(for: PageArtSubject(kind: .company, id: "3268"))?.lastPathComponent, "a.png")
    store.set(nil, slot: .logo, for: hbo.artSubjects)
    XCTAssertNil(store.logo(for: hbo.artSubjects))
    XCTAssertEqual(store.picture(for: hbo.artSubjects)?.lastPathComponent, "b.jpg")
    store.set(nil, slot: .picture, for: hbo.artSubjects)
    XCTAssertTrue(store.art.isEmpty)
  }

#if !os(tvOS)
  func testTheEditorPutsThePagesOwnFirstAndGivesItBack() async throws {
    let store = try artStore()
    let target = PageArtTarget(subject: PageArtSubject(kind: .company, id: "1"), title: "Lucasfilm Ltd.",
                               currentLogo: URL(string: "https://image.tmdb.org/t/p/w500/own.png"))
    let model = PageArtEditorModel(target: target, catalog: PageArtCatalog(logo: [tmdb("new.png"), tmdb("own.png")],
                                                                          picture: [tmdb("still.jpg")]), store: store)
    // The same file under another width is one file.
    XCTAssertEqual(model.files(.logo).map(\.fileKey), ["own", "new"])
    XCTAssertFalse(model.isCurrent(tmdb("still.jpg"), .picture))
    let chosen = await model.choose(tmdb("new.png"), for: .logo)
    XCTAssertTrue(chosen)
    XCTAssertEqual(model.files(.logo).map(\.fileKey), ["new", "own"])
    XCTAssertTrue(model.isCurrent(tmdb("new.png"), .logo))
    await model.choose(nil, for: .logo)
    XCTAssertNil(model.chosen(.logo))
    XCTAssertTrue(model.isCurrent(tmdb("own.png"), .logo))
  }
#endif

  func testWhichListsAreCollections() {
    XCTAssertEqual(CollectionSource(path: "v1/lists/kinopub/280"), CollectionSource(kinopub: 280))
    let starWars = CollectionSource(path: "v1/lists/collection/10")
    XCTAssertEqual(starWars?.kind, .franchise)
    XCTAssertEqual(starWars?.id, "10")
    XCTAssertEqual(CollectionSource(path: "v1/lists/trakt/832943")?.id, "trakt-832943")
    XCTAssertEqual(CollectionSource(path: "v1/lists/franchise/tv-1405")?.kindTitleKey, "MediaItem_Franchise")
    for path in ["v1/lists/trakt/films-trending", "v1/lists/mal/season", "v1/lists/week/returning",
                 "trending/all/week", "discover/movie?with_genres=28"] {
      XCTAssertNil(CollectionSource(path: path), path)
    }
  }

  // MARK: One company, two roles

  private func companies(network: ProductionCompany, studio: ProductionCompany) -> [TitleCompany] {
    var metadata = TitleMetadata()
    metadata.productionCompanies = [network]
    metadata.studios = [studio]
    return TitleCompany.companies(metadata, isSeries: true)
  }

  func testACompanyInBothRolesStandsOnce() throws {
    let all = companies(network: ProductionCompany(name: "iQiyi", originCountry: "CN", tmdbID: 1330),
                        studio: ProductionCompany(name: "iQIYI", originCountry: "CN", tmdbID: 172414))
    XCTAssertEqual(all.map(\.company.name), ["iQiyi"])
    let hub = try XCTUnwrap(all.first?.hub)
    XCTAssertEqual(hub.key, "1330")
    XCTAssertEqual(hub.studioKey, "172414")
    XCTAssertEqual(hub.kindTitleKey, "Hub_NetworkAndStudio")
  }

  func testOtherCompaniesStayApart() {
    let amc = companies(network: ProductionCompany(name: "AMC", originCountry: "US", tmdbID: 174),
                        studio: ProductionCompany(name: "AMC Studios", originCountry: "US", tmdbID: 23242))
    XCTAssertEqual(amc.map(\.company.name), ["AMC", "AMC Studios"])
    XCTAssertNil(amc.first?.company.studioID)
    let cbc = companies(network: ProductionCompany(name: "CBC", originCountry: "JP", tmdbID: 1),
                        studio: ProductionCompany(name: "CBC", originCountry: "CA", tmdbID: 12113))
    XCTAssertEqual(cbc.count, 2)
  }

  func testTheFilterGoesToTMDB() throws {
    var filter = LibraryFilter(sort: .rating)
    filter.contentTypes = [.movie]
    filter.yearFrom = 2010
    filter.yearTo = 2015
    filter.tmdbMin = 7
    let lists = studio.released(filter, countries: ["GB", "FR"], today: today)
    XCTAssertEqual(lists.count, 1)
    let films = query(lists[0])
    XCTAssertEqual(films["primary_release_date.gte"], "2010-01-01")
    XCTAssertEqual(films["primary_release_date.lte"], "2015-12-31")
    XCTAssertEqual(films["vote_average.gte"], "7")
    XCTAssertEqual(films["with_origin_country"], "GB%7CFR")
    XCTAssertEqual(films["sort_by"], "vote_average.desc")
    XCTAssertNotNil(films["vote_count.gte"], "one viewer's 10 is not a rating")
  }

  func testComingStartsTomorrow() {
    let ahead = query(studio.coming(today: today)[0])
    XCTAssertEqual(ahead["primary_release_date.gte"], CatalogHub.day(today.addingTimeInterval(86_400)))
    XCTAssertEqual(ahead["sort_by"], "primary_release_date.asc")
  }

  func testAnnouncedTitlesAreAskedForWithoutAnyDay() throws {
    let lists = studio.unvoted()
    XCTAssertEqual(lists.map(\.isSeries), [false, true])
    let films = query(lists[0])
    XCTAssertEqual(films["with_companies"], "11461")
    XCTAssertEqual(films["vote_count.lte"], "0")
    XCTAssertFalse(films.keys.contains { $0.contains("date") }, "a date limit drops the undated")
    XCTAssertTrue(CatalogHub(kind: .genre, key: "drama", name: "Drama").unvoted().isEmpty)
  }

  func testTheFilterNarrowsWhatIsToCome() throws {
    let film = try title(1, "movie", popularity: 1, day: "2027-04-02")
    let undated = try title(2, "movie", popularity: 1, day: "")
    let series = try title(3, "tv", popularity: 1, day: "2028-01-01")
    func kept(_ change: (inout LibraryFilter) -> Void) -> [Int] {
      var filter = LibraryFilter(sort: .watchers)
      change(&filter)
      return [film, undated, series].filter { CatalogHub.keepsComing($0, under: filter, countries: []) }.map(\.tmdbID)
    }
    XCTAssertEqual(kept { _ in }, [1, 2, 3])
    XCTAssertEqual(kept { $0.contentTypes = [.movie] }, [1, 2])
    XCTAssertEqual(kept { $0.yearFrom = 2028 }, [3])
    XCTAssertEqual(kept { $0.yearTo = 2027 }, [1])
    XCTAssertEqual(kept { $0.tmdbMin = 7 }, [], "nothing to come has a score")
  }

  func testUndatedTitlesStandLastInYearOrder() throws {
    let titles = [try title(2, "movie", popularity: 9, day: ""), try title(1, "movie", popularity: 1, day: "2027-04-02"),
                  try title(3, "tv", popularity: 5, day: "2028-01-01")]
    func order(_ sort: MediaSortOrder, _ descending: Bool) -> [Int] {
      CatalogHubModel.inOrder(titles, LibraryFilter(sort: sort, sortDescending: descending)).map(\.tmdbID)
    }
    XCTAssertEqual(order(.year, true), [3, 1, 2])
    XCTAssertEqual(order(.year, false), [1, 3, 2])
    XCTAssertEqual(order(.watchers, true), [2, 3, 1])
  }

  func testAThemeLeadsToItsNeighboursAndNotToItself() throws {
    let murder = try XCTUnwrap(TitleTagVocabulary.words(for: [TitleKeyword(id: 9826, name: "murder")]).first)
    let hub = CatalogHub(theme: murder)
    XCTAssertFalse(hub.nested.isEmpty)
    XCTAssertFalse(hub.nested.contains(hub))
    XCTAssertEqual(query(hub.released(LibraryFilter(), today: today)[0])["with_keywords"], "9826%7C161982%7C207046")
  }

  func testNetworkListPassesKnownFactsIntoTheFirstTitleFrame() throws {
    let json = """
    {"view":"rows","results":[{"id":42,"type":"tv","title":"Прослушка","original_title":"The Wire",
      "overview":"Из списка HBO","year":2002,"release_date":"2002-06-02","countries":["US"],
      "ids":{"tmdb":"tv/1","imdb":"tt0306414","kinopoisk":"85908"},"sources":{"kinopub":{"id":9900811}},
      "age":{"ru":18},"ratings":{"imdb":{"value":9.3,"votes":290000},"tmdb":{"value":8.6,"votes":2000}},
      "tv":{"status":"ended","seasons":5,"episodes":60,"last_air":"2008-03-09"}}]}
    """
    let titles = try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: "tv"))
    let images = TitleImageRoute(baseURL: URL(string: "https://example.invalid"))
    let hub = CatalogHub(kind: .network, key: "49", name: "HBO")
    for isGuest in [false, true] {
      let card = try XCTUnwrap(HomeCatalog.listEntries(titles, images: images, isGuest: isGuest).first?.card)
      let route = CatalogHubModel(hub: hub, isGuest: isGuest).route(for: card)
      let tapped = route.withMediaZoomSource("list-row")
      guard case .detailsById(let id, let openingCard, let source) = tapped else {
        return XCTFail("Expected the selected card")
      }
      XCTAssertEqual(source, "list-row")
      XCTAssertNotEqual(tapped, route.withMediaZoomSource("shelf-poster"))
      XCTAssertEqual(openingCard, card)
      let model = MediaItemModel(mediaItemId: id, openingCard: openingCard,
                                 itemsService: VideoContentServiceMock(),
                                 downloadManager: AppContext.shared.downloadManager,
                                 linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler())
      XCTAssertFalse(model.itemLoaded)
      XCTAssertEqual(model.mediaItem.localizedTitle, "Прослушка")
      XCTAssertEqual(model.mediaItem.plot, "Из списка HBO")
      XCTAssertEqual(model.mediaItem.imdbRating, 9.3)
      XCTAssertEqual(model.externalMetadata.tmdbRating, 8.6)
      XCTAssertEqual(model.externalMetadata.ageRating, "18+")
      XCTAssertEqual(model.externalMetadata.productionCountries, ["US"])
      XCTAssertEqual(model.externalMetadata.numberOfSeasons, 5)
      XCTAssertEqual(model.externalMetadata.numberOfEpisodes, 60)
      XCTAssertTrue(SeriesFacts.isFinished(model.mediaItem, model.externalMetadata))
      XCTAssertNotNil(model.openingPosterURL)
      XCTAssertEqual(model.externalMetadata.firstAirDate, titles.first?.releaseDate)

      var fresh = TitleMetadata()
      fresh.status = "Returning Series"
      fresh.ageRating = "16+"
      fresh.overview = "Обновлённое описание"
      model.externalMetadata = fresh
      XCTAssertFalse(SeriesFacts.isFinished(model.mediaItem, model.externalMetadata))
      XCTAssertEqual(model.externalMetadata.ageRating, "16+")
      XCTAssertEqual(model.externalMetadata.overview, "Обновлённое описание")
      XCTAssertEqual(model.externalMetadata.numberOfEpisodes, 60)
    }
  }

  func testEpisodeNotificationUsesTheCalendarInstantOverTheDateOnlySchedule() throws {
    let premiere = "2026-12-30T18:00:00Z"
    let calendar = CatalogTitlesClient.CalendarAnswer(
      askedAt: today, episodes: [.init(season: 2, episode: 10, airDate: "2026-12-30", airStamp: premiere)])
    let midnight = try Date("2026-12-30T00:00:00Z", strategy: .iso8601)
    let scheduled = EpisodeSchedule(episodeNumber: 10, seasonNumber: 2, airDate: midnight)
    let date = try XCTUnwrap(NewEpisodesNotifier.airDate(season: 2, episode: 10,
                                                         schedule: [scheduled], calendar: calendar))
    XCTAssertGreaterThan(date, midnight)
    XCTAssertEqual(date, try Date(premiere, strategy: .iso8601))
    XCTAssertNil(NewEpisodesNotifier.airDate(season: 1, episode: 10,
                                               schedule: [scheduled], calendar: calendar))
  }

  func testOpeningAnEpisodeNotificationKeepsBothKnownSeasons() throws {
    let title = ExternalTitle(tmdbID: 765432, isSeries: true)
    let poster = URL(string: "https://example.invalid/stick.jpg")
    let opening = MediaCard(id: title.itemID, posterURL: poster?.absoluteString ?? "",
                            title: "Король гольфа", isSeries: true, year: 2025)
    let row = NewEpisodeCard.Episode(season: 2, episode: 10, reference: "S2 E10", name: "Финал",
                                     overview: "Описание серии", durationSeconds: 1800,
                                     aired: today, airedText: nil, still: nil, link: nil)
    var notification = NewEpisodeCard(mediaId: title.itemID, header: "Новая серия", series: opening.catalogTitle,
                                      poster: poster, episodes: [row], more: nil,
                                      today: "Сегодня", yesterday: "Вчера", play: "Смотреть", language: "ru")
    notification.titleSeed = .init(cardData: try JSONEncoder().encode(opening), overview: "Описание сериала",
                                  countries: [], countryCodes: ["US"], age: "16+", seasonCounts: [1: 10, 2: 10])
    let data = try XCTUnwrap(notification.data)
    let decoded = try XCTUnwrap(NewEpisodeCard(userInfo: [NewEpisodeCard.userInfoKey: data]))
    let openingCard = try XCTUnwrap(decoded.openingCard())
    let model = MediaItemModel(mediaItemId: title.itemID, openingCard: openingCard,
                               itemsService: VideoContentServiceMock(),
                               downloadManager: AppContext.shared.downloadManager,
                               linkProvider: AppRoutesLinkProvider(), errorHandler: ErrorHandler())
    XCTAssertFalse(model.itemLoaded)
    XCTAssertEqual(model.openingPosterURL, poster)
    XCTAssertEqual(model.mediaItem.plot, "Описание сериала")
    XCTAssertEqual(model.externalMetadata.ageRating, "16+")
    XCTAssertEqual(model.externalSeasons?.map(\.number), [1, 2])
    XCTAssertEqual(model.externalMetadata.seasonSummaries.map(\.episodeCount), [10, 10])
    XCTAssertEqual(model.officialEpisodes.first?.name, "Финал")
    var partial = TitleMetadata()
    partial.tmdbId = title.tmdbID
    partial.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 10)]
    partial.numberOfSeasons = 1
    model.externalMetadata = partial
    XCTAssertEqual(model.externalMetadata.seasonSummaries.map(\.seasonNumber), [1, 2])
    XCTAssertEqual(model.externalMetadata.numberOfSeasons, 2)
  }

  func testCatalogListShowsTheYearRangeWithoutThePremiereDay() {
    var card = MediaCard(id: 42, posterURL: "", title: "The Wire", isSeries: true)
    card.listFacts = MediaCardListFacts {
      $0.releaseDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2002, month: 6, day: 2))
      $0.endYear = 2008
    }
    let text = MediaCardListText(card, language: .ru)
    XCTAssertEqual(text.facts?.components(separatedBy: "\u{00A0}· ").first, "2002–2008")
  }

  // MARK: Films and series as one list

  private func title(_ id: Int, _ kind: String, popularity: Double, day: String) throws -> CatalogTitlesClient.ListTitle {
    let json = """
    {"view":"rows","results":[{"id":\(id),"type":"\(kind)","title":"T\(id)","release_date":"\(day)",
    "ids":{"tmdb":"\(kind)/\(id)"},"popularity":\(popularity)}]}
    """
    return try XCTUnwrap(CatalogTitlesClient.listTitles(Data(json.utf8), kind: kind)?.first)
  }

  func testTwoListsComeInOneOrder() async throws {
    let films = [try title(2, "movie", popularity: 3, day: "2024-01-01"), try title(1, "movie", popularity: 9, day: "2020-01-01")]
    let series = [try title(3, "tv", popularity: 5, day: "2022-01-01")]
    let pages = ["films": films, "series": series]
    let lists = MergedTitleLists(paths: ["films", "series"], order: .date(descending: true)) { path, _ in
      .init(titles: pages[path] ?? [], isLast: true, totalResults: pages[path]?.count)
    }
    let all = await lists.next()
    XCTAssertEqual(all?.map(\.key), ["movie/2", "tv/3", "movie/1"])
    XCTAssertTrue(lists.reachedEnd)
    XCTAssertEqual(lists.total, 3)
  }

  @MainActor private final class Source { var answers = false }

  func testAPageThatDidNotAnswerIsAskedAgain() async throws {
    let film = try title(1, "movie", popularity: 1, day: "2020-01-01")
    let source = Source()
    let lists = MergedTitleLists(paths: ["films"], order: .popularity) { _, _ in
      source.answers ? .init(titles: [film], isLast: true) : nil
    }
    let failed = await lists.next()
    XCTAssertNil(failed)
    source.answers = true
    let second = await lists.next()
    XCTAssertEqual(second?.map(\.key), ["movie/1"])
  }
}
