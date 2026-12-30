import XCTest
@testable import PiraticMetadata

final class MyAnimeListSourceTests: XCTestCase {

  private let detailsJSON = """
  {
    "id": 5114,
    "title": "Fullmetal Alchemist: Brotherhood",
    "mean": 9.1,
    "rank": 1,
    "popularity": 3,
    "num_scoring_users": 2100000,
    "statistics": {
      "status": {
        "watching": "150000",
        "completed": "1800000",
        "on_hold": "40000",
        "dropped": "20000",
        "plan_to_watch": "300000"
      },
      "num_list_users": 2310000
    }
  }
  """

  func testDetailsMapMeanVotesRankAndStatistics() throws {
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(detailsJSON.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)

    XCTAssertEqual(meta.malID, 5114)
    let rating = try XCTUnwrap(meta.externalRatings.first { $0.kind == .myAnimeList })
    XCTAssertEqual(rating.value, 9.1, accuracy: 0.001)
    XCTAssertEqual(rating.votes, 2_100_000)
    XCTAssertEqual(rating.url?.absoluteString, "https://myanimelist.net/anime/5114")

    let stats = try XCTUnwrap(meta.myAnimeListStats)
    XCTAssertEqual(stats.rank, 1)
    XCTAssertEqual(stats.popularity, 3)
    XCTAssertEqual(stats.watching, 150_000)
    XCTAssertEqual(stats.completed, 1_800_000)
    XCTAssertEqual(stats.planToWatch, 300_000)
    XCTAssertEqual(stats.numListUsers, 2_310_000)
  }

  func testWorkerAnswerCarriesAniListScore() throws {
    let json = """
    {"id":52991,"mean":9.28,"num_scoring_users":700000,
     "anilist":{"id":154587,"url":"https://anilist.co/anime/154587","score":91,"votes":150500,"popularity":420000}}
    """
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    let aniList = try XCTUnwrap(meta.externalRatings.first { $0.kind == .aniList })
    XCTAssertEqual(aniList.value, 91)
    XCTAssertEqual(aniList.votes, 150500)
    XCTAssertEqual(aniList.score10, 9.1, accuracy: 0.001)
    XCTAssertEqual(meta.externalLinks.map(\.site), [.myAnimeList, .aniList])
  }

  func testWorkerAnswerCarriesShikimoriAndAniLibria() throws {
    let json = """
    {"id":52991,"mean":9.24,"num_scoring_users":956757,
     "shikimori":{"id":52991,"url":"https://shikimori.io/animes/52991","score":8.83,"votes":72404},
     "anilibria":{"id":9542,"alias":"sousou-no-frieren","url":"https://anilibria.top/anime/releases/release/sousou-no-frieren","episodes":28,"ongoing":false}}
    """
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.externalRatings.first { $0.kind == .shikimori }?.votes, 72404)
    XCTAssertEqual(meta.aniLibriaRelease?.alias, "sousou-no-frieren")
    XCTAssertEqual(meta.externalLinks.map(\.site), [.myAnimeList, .shikimori, .aniLibria])
  }

  func testWorkerAnswerCarriesYummyAnime() throws {
    let json = """
    {"id":62978,"num_scoring_users":3,
     "yummyanime":{"id":25049,"url":"https://yummyani.me/catalog/item/elf","score":8.44,"votes":9}}
    """
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    let rating = try XCTUnwrap(meta.externalRatings.first { $0.kind == .yummyAnime })
    XCTAssertEqual(rating.value, 8.44)
    XCTAssertEqual(rating.votes, 9)
    XCTAssertEqual(rating.url?.absoluteString, "https://yummyani.me/catalog/item/elf")
  }

  func testShikimoriFramesFollowOtherStillsOnce() throws {
    let json = """
    {"id":65529,"num_scoring_users":2,
     "shikimori":{"id":65529,"url":"https://shikimori.io/animes/65529","score":4,"votes":4,
      "screenshots":[{"url":"https://shikimori.io/o/a.jpg","preview":"https://shikimori.io/p/a.jpg"},{"url":"https://shikimori.io/o/b.jpg","preview":null}]}}
    """
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var anime = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &anime)
    XCTAssertEqual(anime.externalRatings.first { $0.kind == .shikimori }?.votes, 4)
    XCTAssertEqual(anime.stills.map(\.source), ["Shikimori", "Shikimori"])
    XCTAssertEqual(anime.stills.first?.previewURL?.absoluteString, "https://shikimori.io/p/a.jpg")

    var page = TitleMetadata()
    page.merge(anime)
    XCTAssertEqual(page.stills.count, 2)

    var withKinopoisk = TitleMetadata()
    withKinopoisk.stills = [StillImage(url: URL(string: "https://kp.example/1.jpg")!, source: "Кинопоиск")]
    withKinopoisk.merge(anime)
    withKinopoisk.merge(anime)
    XCTAssertEqual(withKinopoisk.stills.map(\.source), ["Кинопоиск", "Shikimori", "Shikimori"])
  }

  func testWorkerAnswerCarriesAniDB() throws {
    let json = """
    {"id":5114,"mean":9.1,"num_scoring_users":2100000,
     "anidb":{"id":6107,"url":"https://anidb.net/anime/6107","kitsu":3936,"score":8.71,"votes":21650}}
    """
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    let aniDB = try XCTUnwrap(meta.externalRatings.first { $0.kind == .aniDB })
    XCTAssertEqual(aniDB.value, 8.71, accuracy: 0.001)
    XCTAssertEqual(aniDB.votes, 21650)
    XCTAssertEqual(aniDB.score10, 8.71, accuracy: 0.001)
    XCTAssertEqual(meta.externalLinks.map(\.site), [.myAnimeList, .aniDB])
  }

  func testWorkerAnswerWithAniDBIdOnlyLinksThePage() throws {
    let json = #"{"id":5114,"mean":9.1,"anidb":{"id":6107}}"#
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    XCTAssertFalse(meta.externalRatings.contains { $0.kind == .aniDB })
    XCTAssertEqual(meta.externalLinks.last?.url.absoluteString, "https://anidb.net/anime/6107")
  }

  func testShikimoriMarksListsAndCounts() throws {
    let json = #"{"id":59415,"mean":5.85,"shikimori":{"id":59415,"url":"https://shikimori.io/animes/59415-x","score":7.61,"average":5.43,"votes":70,"distribution":[3,2,5,12,13,16,9,7,0,3],"lists":{"planning":1063,"completed":56,"watching":170,"dropped":116,"on_hold":39},"reviews":1,"comments":40}}"#
    var meta = TitleMetadata()
    MyAnimeListSource.apply(try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8)), to: &meta)
    let rating = try XCTUnwrap(meta.externalRatings.first { $0.kind == .shikimori })
    XCTAssertEqual(rating.value, 7.61)
    XCTAssertEqual(rating.distribution, [3, 2, 5, 12, 13, 16, 9, 7, 0, 3])
    XCTAssertEqual(rating.listCounts,
                   ExternalRating.ListCounts(planning: 1063, watching: 170, completed: 56, dropped: 116, onHold: 39))
    XCTAssertEqual(meta.shikimoriID, 59415)
    XCTAssertEqual(meta.reviewTotals[.shikimori], 41)
    var page = TitleMetadata()
    page.merge(meta)
    XCTAssertEqual(page.shikimoriID, 59415)
  }

  func testShikimoriReviewAndCommentRows() throws {
    let json = #"{"next":1001,"reviews":[{"id":142634,"kind":"review","body":"Слабо","date":"2026-12-24T11:33:22.674787+03:00","opinion":"negative","likes":3,"dislikes":1,"replies":2,"url":"https://shikimori.io/animes/59415-x/reviews/142634","user":{"name":"A","avatar":"https://shikimori.io/a.png"}},{"id":7,"kind":"comment","body":"ok","date":"2026-12-25T14:09:42.922+03:00","opinion":null,"likes":0,"dislikes":0,"replies":0,"url":"https://shikimori.io/comments/7","user":{"name":null,"avatar":null}}]}"#
    let page = try JSONDecoder().decode(ShikimoriReviewsPageDTO.self, from: Data(json.utf8))
    XCTAssertEqual(page.next, 1001)
    let review = page.reviews[0].review
    XCTAssertEqual(review.tone, .negative)
    XCTAssertEqual(review.source, .shikimori)
    XCTAssertNotNil(review.postedAt)
    XCTAssertEqual(review.pageURL?.lastPathComponent, "142634")
    let comment = page.reviews[1].review
    XCTAssertNil(comment.tone)
    XCTAssertEqual(comment.author, "Shikimori")
    XCTAssertNotNil(comment.postedAt)
  }

  func testAniListOwnAnswerMapsToTheWorkerShape() throws {
    let json = #"{"data":{"Media":{"id":154587,"siteUrl":"https://anilist.co/anime/154587","averageScore":90,"favourites":39,"stats":{"scoreDistribution":[{"score":100,"amount":5},{"score":90,"amount":2}],"statusDistribution":[{"status":"CURRENT","amount":1359},{"status":"PLANNING","amount":1762},{"status":"COMPLETED","amount":473},{"status":"DROPPED","amount":400},{"status":"PAUSED","amount":80}]}}}}"#
    let media = try XCTUnwrap(JSONDecoder().decode(AniListScoreResponseDTO.self, from: Data(json.utf8)).data?.media)
    XCTAssertEqual(media.score.score, 90)
    XCTAssertEqual(media.score.votes, 7)
    XCTAssertEqual(media.score.listCounts,
                   ExternalRating.ListCounts(planning: 1762, watching: 1359, completed: 473, dropped: 400, favorites: 39))
  }

  func testWorkerAnswerWithAniListAlone() throws {
    let json = #"{"id":52991,"mean":null,"anilist":{"id":154587,"score":91,"votes":7}}"#
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.externalRatings.map(\.kind), [.aniList])
  }

  func testAnimeIDParsedFromMALURL() {
    let url = URL(string: "https://myanimelist.net/anime/5114/Fullmetal_Alchemist__Brotherhood")
    XCTAssertEqual(MyAnimeListSource.animeID(from: url), 5114)
    XCTAssertEqual(MyAnimeListSource.animeID(fromLink: "https://myanimelist.net/anime/20"), 20)
    XCTAssertNil(MyAnimeListSource.animeID(fromLink: "https://myanimelist.net/manga/1"))
  }

  func testSearchPrefersYearMatch() throws {
    let payload = """
    {"data":[
      {"node":{"id":1,"title":"Other","start_date":"2003-01-01","start_season":{"year":2003,"season":"winter"}}},
      {"node":{"id":5114,"title":"Fullmetal Alchemist: Brotherhood","start_date":"2009-04-05","start_season":{"year":2009,"season":"spring"}}}
    ]}
    """
    let dto = try JSONDecoder().decode(MALAnimeSearchDTO.self, from: Data(payload.utf8))
    XCTAssertEqual(
      MyAnimeListSource.pick(from: dto.data ?? [], year: 2009, title: "Fullmetal Alchemist: Brotherhood"),
      5114)
  }

  func testMergePrefersFresherMALVotes() throws {
    var base = TitleMetadata()
    base.externalRatings = [
      ExternalRating(kind: .myAnimeList, value: 8.5, votes: 46_305,
                     url: URL(string: "https://myanimelist.net/anime/1"))
    ]
    var official = TitleMetadata()
    official.externalRatings = [
      ExternalRating(kind: .myAnimeList, value: 8.6, votes: 64_129,
                     url: URL(string: "https://myanimelist.net/anime/1"))
    ]
    base.merge(official)
    XCTAssertEqual(base.externalRatings.first?.votes, 64_129)
    XCTAssertEqual(try XCTUnwrap(base.externalRatings.first?.value), 8.6, accuracy: 0.001)
  }

  func testCredentialsRejectPlaceholders() {
    XCTAssertNil(MyAnimeListCredentials.sanitize("$(MAL_CLIENT_ID)"))
    XCTAssertNil(MyAnimeListCredentials.sanitize("  "))
    XCTAssertEqual(MyAnimeListCredentials.sanitize("abc123"), "abc123")
  }

  func testShikimoriOAuthNamesAndRedirect() {
    XCTAssertEqual(ShikimoriOAuth.userAgent, "Piratic")
    XCTAssertEqual(ShikimoriOAuth.redirectURI, "piratic://shikimori")
    XCTAssertEqual(ShikimoriOAuth.clientIDEnvName, "SHIKIMORI_CLIENT_ID")
    XCTAssertEqual(ShikimoriOAuth.clientSecretEnvName, "SHIKIMORI_CLIENT_SECRET")
    XCTAssertNil(ShikimoriOAuth.clientSecret(environment: [:]))
    let url = ShikimoriOAuth.authorizationURL(clientID: "test-id")
    XCTAssertEqual(url?.host, "shikimori.io")
    let query = url?.query ?? ""
    XCTAssertTrue(query.contains("piratic"), query)
    XCTAssertTrue(query.contains("user_rates"), query)

    XCTAssertEqual(PiraticOAuthRedirect(url: URL(string: "piratic://myanimelist?code=1")!),
                   .myAnimeList(URL(string: "piratic://myanimelist?code=1")!))
    XCTAssertEqual(PiraticOAuthRedirect(url: URL(string: "piratic://shikimori?code=1")!),
                   .shikimori(URL(string: "piratic://shikimori?code=1")!))
    XCTAssertNil(PiraticOAuthRedirect(url: URL(string: "piratic://item/1")!))
  }
}
