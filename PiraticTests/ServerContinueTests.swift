//
//  ServerContinueTests.swift
//  PiraticTests
//
//  What a server would go on with, read from answers of Plex 1.43, Jellyfin 12.4 and Emby 4.10.
//

import XCTest
@testable import PiraticMetadata
import PiraticMedia
import PiraticUI
@testable import Piratic

@MainActor
final class ServerContinueTests: XCTestCase {

  // MARK: Plex

  private func json(_ text: String) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  func testPlexPlacesTakeTheSeriesIDs() throws {
    let hub = try json(#"""
    {"Metadata":[
      {"ratingKey":"11","grandparentRatingKey":"3","type":"episode","title":"Cat's in the Bag","grandparentTitle":"Breaking Bad",
       "index":2,"parentIndex":1,"lastViewedAt":1798032959,"year":2008,"duration":1200000,"Guid":[{"id":"tmdb://62086"}]},
      {"ratingKey":"9","type":"movie","title":"Fight Club","viewOffset":300000,"lastViewedAt":1798032960,"year":1999,"duration":1200000},
      {"ratingKey":"20","type":"clip","title":"Home video","viewOffset":300000,"lastViewedAt":1798032961}]}
    """#)
    let titles = try json(#"""
    {"Metadata":[{"ratingKey":"3","type":"show","year":2008,"Guid":[{"id":"imdb://tt0903747"},{"id":"tmdb://1396"},{"id":"tvdb://81189"}]},
                 {"ratingKey":"9","type":"movie","year":1999,"Guid":[{"id":"tmdb://550"}]}]}
    """#)
    let places = PlexServerClient.adding(titles: titles, to: PlexServerClient.places(in: hub))
    XCTAssertEqual(places.map(\.itemID), ["9", "11"])
    XCTAssertEqual(places[0].progress, 0.25)
    XCTAssertEqual(places[0].keys, ["tmdb:550"])
    XCTAssertFalse(places[0].isSeries)
    XCTAssertEqual(places[1].keys, ["imdb:tt0903747", "tmdb:1396", "tvdb:81189"])
    XCTAssertEqual([places[1].season, places[1].episode], [1, 2])
    XCTAssertNil(places[1].progress, "an episode not begun")
    XCTAssertEqual(places[1].title, "Breaking Bad")
  }

  // MARK: Jellyfin and Emby

  private func items(_ text: String) throws -> [JellyfinClient.PlaceItem] {
    try JSONDecoder().decode(JellyfinClient.PlacePage.self, from: Data(text.utf8)).items
  }

  func testJellyfinPlaces() throws {
    let resumable = try items(#"""
    {"Items":[{"Id":"f","Type":"Movie","Name":"Fight Club","ProductionYear":1999,"RunTimeTicks":12000000000,
      "ProviderIds":{"Imdb":"tt0137523","Tmdb":"550"},
      "UserData":{"PlaybackPositionTicks":3000000000,"LastPlayedDate":"2026-12-23T13:35:58.6458336Z"}}]}
    """#)
    let upcoming = try items(#"""
    {"Items":[{"Id":"e2","Type":"Episode","Name":"Ep 2","SeriesId":"s","SeriesName":"Breaking Bad","ParentIndexNumber":1,"IndexNumber":2,
      "RunTimeTicks":12000000000,"UserData":{"PlaybackPositionTicks":0}},
     {"Id":"x2","Type":"Episode","Name":"Ep 2","SeriesId":"undated","SeriesName":"X","ParentIndexNumber":1,"IndexNumber":2}]}
    """#)
    let watched = try items(#"""
    {"Items":[{"Id":"e1","Type":"Episode","SeriesId":"s","UserData":{"LastPlayedDate":"2026-12-23T13:36:00.0000000Z"}},
              {"Id":"e0","Type":"Episode","SeriesId":"s","UserData":{"LastPlayedDate":"2026-12-01T10:00:00Z"}}]}
    """#)
    let series = try items(#"{"Items":[{"Id":"s","Type":"Series","ProductionYear":2008,"ProviderIds":{"Tmdb":"1396"}}]}"#)
    let places = JellyfinClient.adding(titles: series, to: JellyfinClient.places(resumable: resumable, upcoming: upcoming, watched: watched))
    XCTAssertEqual(places.map(\.itemID), ["e2", "f"], "a series with no date has no turn")
    XCTAssertEqual(places[0].keys, ["tmdb:1396"])
    XCTAssertEqual(places[0].year, 2008)
    XCTAssertEqual(places[0].playedAt, JellyfinClient.date("2026-12-23T13:36:00Z"))
    XCTAssertEqual(places[1].position, 300)
    XCTAssertEqual(places[1].keys, ["imdb:tt0137523", "tmdb:550"])
  }

  func testASeriesGoesOnFromTheEpisodeBegun() {
    let date = Date()
    let next = MediaServerPlace(itemID: "3", seriesID: "s", season: 1, episode: 3, title: "", playedAt: date)
    let begun = MediaServerPlace(itemID: "2", seriesID: "s", season: 1, episode: 2, title: "", position: 100, playedAt: date)
    XCTAssertEqual(MediaServerPlace.onePerTitle([next, begun]).map(\.itemID), ["2"])
  }

  // MARK: The title in our catalogue

  private func place(_ keys: [String], series: Bool) -> MediaServerPlace {
    MediaServerPlace(itemID: "1", seriesID: series ? "s" : nil, season: series ? 1 : nil, episode: series ? 2 : nil,
                     keys: keys, title: "Server", year: 2008, playedAt: Date())
  }

  private func entry(_ title: ServerContinue.Title?, series: Bool = true) -> ServerContinue.Entry {
    .init(sourceID: UUID(), place: place([], series: series), title: title)
  }

  func testTheWorkerIsAskedByTheTitlesKind() {
    XCTAssertEqual(ServerContinue.queries(for: place(["tvdb:9", "tmdb:1396", "imdb:tt1"], series: true)),
                   ["imdb:tt1", "tmdb:tv/1396", "tvdb:9"])
    XCTAssertEqual(ServerContinue.queries(for: place(["tvdb:9", "tmdb:550"], series: false)), ["tmdb:movie/550"])
  }

  func testATitleOfTheOtherKindIsNotTaken() throws {
    let name = try JSONDecoder().decode(CatalogTitle.Name.self, from: Data(#"{"ru":"Фильм"}"#.utf8))
    var film = CatalogTitle(query: "imdb:tt1", title: name, kinopubIDs: [5])
    film.ids = ["tmdb": "movie/7"]
    let title = ServerContinue.title(of: place(["imdb:tt1", "tmdb:1396"], series: true), in: ["imdb:tt1": film])
    XCTAssertEqual(title, ServerContinue.Title(tmdb: "tv/1396", kinopubIDs: [], name: nil))
  }

  /// «Слово пацана» from a library kept in English, as the worker answered on 2026-12-25:
  /// kino.pub lacks it, so `/v1/title` has its ids and no name.
  func testATitleKinoPubLacksIsNamedInOurLanguage() throws {
    let ids = Data(#"{"results":[{"query":"imdb:tt28429213","title":null,"ids":{"tmdb":"tv/234763","imdb":"tt28429213"},"watch":[]}]}"#.utf8)
    let found = try XCTUnwrap(CatalogTitlesClient.results(ids)).first
    let title = ServerContinue.title(of: place(["imdb:tt28429213"], series: true), in: ["imdb:tt28429213": try XCTUnwrap(found)])
    XCTAssertEqual(title, ServerContinue.Title(tmdb: "tv/234763"))

    let name = "Слово пацана. Кровь на асфальте"
    let row = CatalogTitlesClient.ListTitle(tmdbID: 234763, isSeries: true, title: name, originalTitle: name, year: 2023,
                                            posterPath: nil, voteAverage: nil, voteCount: nil, overview: nil)
    let named = ServerContinue.named(title, by: [row.key: row], before: nil)
    XCTAssertEqual(entry(named).name, name)
    let item = try XCTUnwrap(entry(named).item)
    XCTAssertEqual(item.localizedTitle, name)
    XCTAssertFalse(item.title.contains("Server"), "the server's name is not the original one")

    XCTAssertEqual(ServerContinue.named(title, by: [:], before: named), named, "the worker did not answer: the names stay")
    XCTAssertEqual(entry(title).name, "Server", "never named yet")
    let kinopub = ServerContinue.Title(tmdb: "tv/234763", kinopubIDs: [5], name: "Как на Кинопабе")
    XCTAssertEqual(ServerContinue.named(kinopub, by: [row.key: row], before: nil), kinopub)
  }

  /// One season on the viewer's server: the card says «1 серия», as Кинопаб's do. The count
  /// is there from the first frame after a relaunch.
  func testSeasonsOfATitleKinoPubLacksAreKept() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let answer = Data(#"{"results":[{"type":"tv","title":"Слово пацана","ids":{"tmdb":"tv/234763"},"tv":{"seasons":1,"episodes":8}}]}"#.utf8)
    let row = try XCTUnwrap(CatalogTitlesClient.rows(answer)?.first)
    let store = SeasonCountStore(directory: directory)
    XCTAssertTrue(store.learn([row.key: row]))
    XCTAssertFalse(store.learn([row.key: row]), "nothing new")
    let relaunched = SeasonCountStore(directory: directory)
    let count = relaunched.count(of: ExternalTitle(tmdbID: 234763, isSeries: true).itemID)
    XCTAssertEqual(count, 1)
    XCTAssertEqual(EpisodeText(season: 1, number: 1, seasonCount: count).text(for: .continueWatchingCard, language: .ru), "1 серия")
    XCTAssertNil(relaunched.count(of: 82354), "a Кинопаб card has its own seasons")
  }

  func testACardFromAnySourceHasItsEpisodesFrame() throws {
    let images = TitleImageRoute(baseURL: URL(string: "https://images.example"), language: "ru")
    func card(_ id: Int, still: String? = nil, series: Bool = true) -> MediaCard {
      MediaCard(id: id, posterURL: "", title: "T", progress: 0.1, landscapeImageURL: "https://images.example/wide.jpg",
                hoverStillURL: still, itemID: id, video: 2, season: series ? 1 : nil, isSeries: series)
    }
    func pointed(_ card: MediaCard) -> URL? {
      HomeCatalog.withEpisodeStill(card, images: images).pointerArtwork(images: images, points: 320, scale: 2)?.primary
    }
    let standIn = try XCTUnwrap(pointed(card(ExternalTitle(tmdbID: 234763, isSeries: true).itemID)))
    XCTAssertEqual(standIn.path, "/img/thumbnail/by/tmdb/tv/234763")
    XCTAssertTrue(standIn.query?.contains("s=1&e=2") == true)
    XCTAssertEqual(pointed(card(82354))?.path, "/img/thumbnail/by/kinopub/82354")
    let own = "https://m.staticpop.net/thumb/0/1/hash/still.jpg"
    XCTAssertEqual(HomeCatalog.withEpisodeStill(card(82354, still: own), images: images).hoverStillURL, own)
    XCTAssertNil(HomeCatalog.withEpisodeStill(card(7, series: false), images: images).hoverStillURL)
  }

  func testAnEpisodeIsNamedInTheAppsLanguage() {
    XCTAssertEqual(ServerContinue.episodeName(ours: "Кот в мешке", server: "Cat's in the Bag", language: .ru), "Кот в мешке")
    XCTAssertNil(ServerContinue.episodeName(ours: "Эпизод 2", server: "Cat's in the Bag", language: .ru))
    XCTAssertEqual(ServerContinue.episodeName(ours: nil, server: "Кот в мешке", language: .ru), "Кот в мешке")
    XCTAssertEqual(ServerContinue.episodeName(ours: "Cat's in the Bag", server: "Кот в мешке", language: .en), "Cat's in the Bag")
  }

  /// A page opened by a server's name before ours came.
  func testAPageOpenedByAnEnglishNameTakesTheRussianOne() {
    let name = "Слово пацана. Кровь на асфальте"
    let page = ExternalTitle.names(seeded: ("The Boy's Word", ""), localized: name, original: name)
    XCTAssertEqual(page.localized, name)
    XCTAssertEqual(page.original, name)
    let ours = ExternalTitle.names(seeded: ("Уэйлфолл", "Whalefall"), localized: "Китопад", original: "Whalefall")
    XCTAssertEqual(ours.localized, "Уэйлфолл", "the opener's Russian name stands")
    let english = ExternalTitle.names(seeded: ("The Boy's Word", ""), localized: "The Boy's Word: Blood on the Asphalt", original: name)
    XCTAssertEqual(english.localized, "The Boy's Word", "nothing Russian to take")
  }

  func testOneCardATitleWhicheverSourceHasIt() {
    let both = entry(.init(tmdb: "tv/1396", kinopubIDs: [10, 20], name: "Во все тяжкие"))
    XCTAssertEqual(both.itemID(known: [], usesKinoPub: true), 10)
    XCTAssertEqual(both.itemID(known: [20], usesKinoPub: true), 20, "the version that is on the row")
    let standIn = ExternalTitle(tmdbID: 1396, isSeries: true).itemID
    XCTAssertEqual(both.itemID(known: [20], usesKinoPub: false), standIn)
    XCTAssertEqual(entry(.init(tmdb: "tv/1396")).itemID(known: [], usesKinoPub: true), standIn)
    XCTAssertNil(entry(nil).itemID(known: [], usesKinoPub: true), "not asked about yet")
    XCTAssertNil(entry(.init()).itemID(known: [], usesKinoPub: true), "no id, no card")
  }

  // MARK: Hiding

  func testAHiddenTitleStaysOffUntilPlayedThereAgain() throws {
    let suite = "ServerContinueTests"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let kept = ServerContinue.Entry(sourceID: UUID(), place: place(["tmdb:1396"], series: true),
                                    title: .init(tmdb: "tv/1396", kinopubIDs: [10]))
    try JSONEncoder().encode([kept]).write(to: directory.appending(path: "ServerContinue.json"))
    let servers = ServerContinue(defaults: defaults, directory: directory)
    XCTAssertFalse(servers.isDismissed(kept.place))
    servers.dismiss(itemID: 10)
    XCTAssertTrue(servers.isDismissed(kept.place))
    XCTAssertTrue(ServerContinue(defaults: defaults, directory: directory).isDismissed(kept.place), "after a relaunch too")
    var later = kept.place
    later.playedAt = Date().addingTimeInterval(60)
    XCTAssertFalse(servers.isDismissed(later))
  }
}
