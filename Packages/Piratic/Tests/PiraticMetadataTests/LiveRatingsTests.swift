import Testing
import XCTest
@testable import PiraticMetadata

/// Worker routes `/v1/ratings/kinopoisk/{id}` and `/v1/ratings/anime` (2026-11-29).
final class LiveRatingsTests: XCTestCase {

  func testKinopoiskLiveFillsRelayedScores() throws {
    let json = #"{"kinopoisk_id":1,"kinopoisk":{"value":6.4,"votes":685},"imdb":{"value":6.1,"votes":1200},"source":"graphql"}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.relayedKinopoiskRating, 6.4)
    XCTAssertEqual(meta.relayedKinopoiskVotes, 685)
    XCTAssertEqual(meta.relayedIMDbRating, 6.1)
    XCTAssertEqual(meta.relayedIMDbVotes, 1200)
    XCTAssertEqual(meta.kinopoiskID, 1)
  }

  /// Kinopoisk's critics as 301 answered (2026-11-29): world 7.9 of 10 from 209, Russia 60 % of 5.
  func testKinopoiskLiveCritics() throws {
    let json = #"{"kinopoisk_id":301,"kinopoisk":{"value":8.5,"votes":820370},"imdb":null,"critics":{"world":{"value":7.9,"votes":209},"russia":{"value":60,"votes":5}}}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.apply(dto, to: &meta)
    let world = try XCTUnwrap(meta.externalRatings.first { $0.kind == .kinopoiskCritics })
    XCTAssertEqual(world.score10, 7.9)
    XCTAssertEqual(world.votes, 209)
    XCTAssertEqual(world.url?.absoluteString, "https://www.kinopoisk.ru/film/301/press/")
    let russia = try XCTUnwrap(meta.externalRatings.first { $0.kind == .kinopoiskCriticsRussia })
    XCTAssertEqual(russia.score10, 6)
    XCTAssertEqual(russia.votes, 5)
  }

  /// `/v1/ratings/imdb/{tt}`: IMDb's own reading for a series without a Kinopoisk id (2026-12-02).
  func testIMDbLiveFillsRelayedIMDbWhenItHasTheVotes() throws {
    let json = #"{"imdb_id":"tt48343927","imdb":{"value":5.9,"votes":47},"source":"graphql"}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.applyIMDb(dto, to: &meta)
    XCTAssertEqual(meta.relayedIMDbRating, 5.9)
    XCTAssertEqual(meta.relayedIMDbVotes, 47)
    var kinopoiskAhead = TitleMetadata()
    kinopoiskAhead.relayedIMDbRating = 6.0
    kinopoiskAhead.relayedIMDbVotes = 60
    KinopoiskLiveRatingsSource.applyIMDb(dto, to: &kinopoiskAhead)
    XCTAssertEqual(kinopoiskAhead.relayedIMDbVotes, 60)
  }

  func testKinopoiskLiveWithoutIMDb() throws {
    let json = #"{"kinopoisk":{"value":7.2,"votes":null},"imdb":null}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.apply(dto, to: &meta)
    XCTAssertEqual(meta.relayedKinopoiskRating, 7.2)
    XCTAssertNil(meta.relayedIMDbRating)
  }

  func testMergeKeepsTheKinopoiskCopyWithMoreVotes() {
    var base = TitleMetadata()
    base.relayedKinopoiskRating = 6.4
    base.relayedKinopoiskVotes = 685
    var older = TitleMetadata()
    older.relayedKinopoiskRating = 6.0
    older.relayedKinopoiskVotes = 10
    base.merge(older)
    XCTAssertEqual(base.relayedKinopoiskRating, 6.4)
  }

  func testAnimeWorkerURL() throws {
    let base = URL(string: "https://w.example")!
    let known = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Фрирен", originalTitle: "Sousou no Frieren",
                              year: 2023, isSeries: true, mal: 52991, isAnime: true)
    // The titles go along with the id: AniLibria is searched by name, matched on the MAL id.
    let knownURL = try XCTUnwrap(MyAnimeListSource.workerURL(base: base, identity: known))
    XCTAssertEqual(URLComponents(url: knownURL, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name),
                   ["mal", "title", "title_ru", "year", "kinopub"])
    let search = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Фрирен", originalTitle: "Sousou no Frieren",
                               year: 2023, isSeries: true, isAnime: true)
    let url = try XCTUnwrap(MyAnimeListSource.workerURL(base: base, identity: search))
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    XCTAssertEqual(items.first { $0.name == "title" }?.value, "Sousou no Frieren")
    XCTAssertEqual(items.first { $0.name == "title_ru" }?.value, "Фрирен")
    XCTAssertEqual(items.first { $0.name == "year" }?.value, "2023")
    let film = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "Фильм", originalTitle: "Film",
                             year: 2020, isSeries: false)
    XCTAssertNil(MyAnimeListSource.workerURL(base: base, identity: film))
  }

  func testJikanShapeDecodesAsMALDetails() throws {
    let json = #"{"id":52991,"title":"Sousou no Frieren","mean":9.28,"num_scoring_users":712345,"rank":1,"popularity":150,"statistics":{"num_list_users":1300000},"start_date":"2023-09-29","source":"jikan"}"#
    let dto = try JSONDecoder().decode(MALAnimeDetailsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    MyAnimeListSource.apply(dto, to: &meta)
    let rating = try XCTUnwrap(meta.externalRatings.first { $0.kind == .myAnimeList })
    XCTAssertEqual(rating.votes, 712_345)
    XCTAssertEqual(meta.myAnimeListStats?.numListUsers, 1_300_000)
  }

  func testCriticsLiveMapsSitesToExternalRatings() throws {
    let json = #"{"imdb":"tt0111161","rotten_tomatoes":{"url":"https://www.rottentomatoes.com/m/shawshank_redemption","critics":{"score":89,"votes":147,"average":8.4,"certified":true},"audience":{"score":98,"votes":250000,"average":4.7,"verified":false}},"metacritic":{"url":"https://www.metacritic.com/movie/the-shawshank-redemption/","score":82,"votes":22},"letterboxd":{"url":"https://letterboxd.com/film/the-shawshank-redemption/","value":4.6,"votes":3280647,"reviews":370726},"sources":["rottentomatoes","metacritic","letterboxd","mdblist"],"roger_ebert":{"url":null,"stars":3.5}}"#
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(json.utf8))
    let ratings = CriticsLiveRatingsSource.ratings(dto)
    let rt = try XCTUnwrap(ratings.first { $0.kind == .rottenTomatoes })
    XCTAssertEqual(rt.value, 89)
    XCTAssertEqual(rt.votes, 147)
    XCTAssertEqual(rt.state, "certified")
    XCTAssertEqual(ratings.first { $0.kind == .rottenTomatoesAudience }?.state, "upright")
    XCTAssertEqual(ratings.first { $0.kind == .metacritic }?.value, 82)
    XCTAssertEqual(ratings.first { $0.kind == .letterboxd }?.votes, 3_280_647)
    let ebert = try XCTUnwrap(ratings.first { $0.kind == .rogerEbert })
    XCTAssertEqual(ebert.value, 3.5)
    XCTAssertEqual(ebert.score10, 8.75)
  }

  /// film.ru's own reviewers beside its viewers (Слово пацана, 2026-12-25).
  func testFilmRuCriticsAreTheirOwnScore() throws {
    let both = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","filmru":{"url":"https://www.film.ru/serials/x","value":6.37,"votes":70104,"critics":{"url":"https://www.film.ru/serials/x#review","value":8}}}"#.utf8))
    let ratings = CriticsLiveRatingsSource.ratings(both)
    XCTAssertEqual(ratings.first { $0.kind == .filmRu }?.value, 6.37)
    let critics = try XCTUnwrap(ratings.first { $0.kind == .filmRuCritics })
    XCTAssertEqual(critics.score10, 8)
    XCTAssertNil(critics.votes)
    let reviewed = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","filmru":{"url":"https://www.film.ru/movies/x","value":null,"votes":null,"distribution":null,"critics":{"url":null,"value":7}}}"#.utf8))
    XCTAssertEqual(CriticsLiveRatingsSource.ratings(reviewed).map(\.kind), [.filmRuCritics])
  }

  func testCriticsLivePendingFlag() throws {
    let quick = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","metacritic":{"score":82},"pending":true,"late":["filmru"]}"#.utf8))
    XCTAssertEqual(quick.pending, true)
    XCTAssertEqual(CriticsLiveRatingsSource.ratings(quick).map(\.kind), [.metacritic])
    let whole = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1"}"#.utf8))
    XCTAssertNil(whole.pending)
    XCTAssertNil(whole.stale)
    let old = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","metacritic":{"score":82},"stale":true}"#.utf8))
    XCTAssertEqual(old.stale, true)
    XCTAssertEqual(CriticsLiveRatingsSource.ratings(old).map(\.kind), [.metacritic])
  }

  func testCriticsLiveMapsCrunchyrollStars() throws {
    let json = #"{"imdb":"tt12343534","rotten_tomatoes":null,"metacritic":null,"letterboxd":null,"crunchyroll":{"url":"https://www.crunchyroll.com/series/GRDV0019R","stars":4.9,"votes":419451,"distribution":null},"sources":["crunchyroll"]}"#
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(json.utf8))
    let cr = try XCTUnwrap(CriticsLiveRatingsSource.ratings(dto).first { $0.kind == .crunchyroll })
    XCTAssertEqual(cr.value, 4.9)
    XCTAssertEqual(cr.votes, 419_451)
    XCTAssertEqual(cr.score10, 9.8, accuracy: 0.001)
    XCTAssertEqual(cr.url?.absoluteString, "https://www.crunchyroll.com/series/GRDV0019R")

    // The worker's null (the unofficial path failed): no badge.
    let none = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","crunchyroll":null}"#.utf8))
    XCTAssertTrue(CriticsLiveRatingsSource.ratings(none).isEmpty)

    // An unexpected Crunchyroll shape drops only Crunchyroll.
    let odd = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"metacritic":{"score":82},"crunchyroll":{"stars":"x"}}"#.utf8))
    XCTAssertEqual(CriticsLiveRatingsSource.ratings(odd).map(\.kind), [.metacritic])
  }

  func testLiveCriticsWinOverTraktsRelay() {
    var live = TitleMetadata()
    live.externalRatings = [ExternalRating(kind: .rottenTomatoes, value: 95, votes: 242)]
    var trakt = TitleMetadata()
    trakt.externalRatings = [ExternalRating(kind: .rottenTomatoes, value: 90)]
    live.merge(trakt)
    XCTAssertEqual(live.externalRatings.first { $0.kind == .rottenTomatoes }?.value, 95)
  }

  /// «Снегурочка» (1952): Trakt relays the score of «Maiden» (2019), OMDb may copy it.
  func testAnotherFilmsRottenTomatoesIsDroppedInAnyOrder() throws {
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt0045160","rotten_tomatoes":null,"letterboxd":{"value":3.41,"votes":588},"rejected":{"rottenTomatoes":"m/maiden"}}"#.utf8))
    var live = TitleMetadata()
    CriticsLiveRatingsSource.apply(dto, to: &live)
    XCTAssertTrue(live.hasForeignRottenTomatoes)
    var trakt = TitleMetadata()
    trakt.externalRatings = [ExternalRating(kind: .trakt, value: 7, votes: 10),
                             ExternalRating(kind: .rottenTomatoes, value: 98),
                             ExternalRating(kind: .rottenTomatoesAudience, value: 95)]
    var omdb = TitleMetadata()
    omdb.externalRatings = [ExternalRating(kind: .rottenTomatoes, value: 98)]

    var first = live
    first.merge(trakt)
    first.merge(omdb)
    XCTAssertEqual(Set(first.externalRatings.map(\.kind)), [.letterboxd, .trakt])
    var last = trakt
    last.merge(omdb)
    last.merge(live)
    XCTAssertEqual(Set(last.externalRatings.map(\.kind)), [.letterboxd, .trakt])

    let plain = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"imdb":"tt1","rotten_tomatoes":null}"#.utf8))
    var other = TitleMetadata()
    CriticsLiveRatingsSource.apply(plain, to: &other)
    other.merge(trakt)
    XCTAssertEqual(other.externalRatings.first { $0.kind == .rottenTomatoes }?.value, 98)
  }

  func testCriticReviewsKeepThePublicationAndScoreApart() throws {
    let json = #"""
    {"imdb":"tt17055444","totals":{"metacritic":8},"reviews":[
     {"source":"metacritic","author":"Glenn Kenny","publication":"RogerEbert.com","text":"This will do nicely.",
      "score":75,"tone":"positive","date":"2026-11-25","url":"https://www.rogerebert.com/reviews/hershey"},
     {"source":"metacritic","author":null,"publication":"Variety","text":"Sweet.","score":null,"tone":null,"date":null,"url":null},
     {"source":"rottentomatoes","author":"Adam Courtliff","publication":"InSession Film","text":"Every bit as bland.",
      "score":null,"scoreText":"D","tone":"negative","date":"2026-12-02","url":"https://insessionfilm.com/movie-review-hershey/"}]}
    """#
    let reviews = try JSONDecoder().decode(CriticReviewsDTO.self, from: Data(json.utf8)).reviews
      .map(CriticsLiveRatingsSource.review(from:))
    XCTAssertEqual(reviews[0].publication, "RogerEbert.com")
    XCTAssertEqual(reviews[0].publicationScore, "75/100")
    XCTAssertEqual(reviews[0].title, "")
    XCTAssertEqual(reviews[0].author, "Glenn Kenny")
    XCTAssertEqual(reviews[0].sentiment, "POSITIVE")
    XCTAssertEqual(reviews[0].source, .criticsLive)
    XCTAssertEqual(reviews[0].pageURL?.host(), "www.rogerebert.com")
    let day = try XCTUnwrap(reviews[0].postedAt)
    XCTAssertEqual(Calendar.current.component(.day, from: day), 25)
    XCTAssertEqual(Calendar.current.component(.hour, from: day), 0)
    XCTAssertEqual(reviews[1].publication, "Variety")
    XCTAssertNil(reviews[1].publicationScore)
    XCTAssertEqual(reviews[1].author, "Variety")
    XCTAssertNil(reviews[1].postedAt)
    XCTAssertEqual(reviews[2].publication, "InSession Film")
    XCTAssertEqual(reviews[2].publicationScore, "D")
    XCTAssertEqual(reviews[2].source, .rottenTomatoes)
  }

  func testCriticsLiveMapsUsersConsensusFilmRuAndBars() throws {
    let json = #"""
    {"imdb":"tt15239678",
     "rotten_tomatoes":{"url":"https://www.rottentomatoes.com/m/dune_part_two",
       "critics":{"score":92,"votes":466,"certified":true,"positive":429,"negative":37,"consensus":"Visually thrilling."},
       "audience":{"score":95,"votes":5000,"consensus":"Nearly three hours of epic."}},
     "metacritic":{"score":79,"votes":62},
     "metacritic_user":{"url":"https://www.metacritic.com/movie/dune-part-two/user-reviews/","score":8.4,"votes":1805,"positive":1564,"mixed":121,"negative":120},
     "filmru":{"url":"https://www.film.ru/movies/dyuna-chast-2","value":8.09,"votes":1127,"distribution":[67,32,16,18,24,38,96,194,180,462]},
     "letterboxd":{"value":4.4,"votes":3000000,"reviews":370726},
     "crunchyroll":{"stars":4.9,"votes":861453,"distribution":{"1":2,"2":1,"3":1,"4":3,"5":93}}}
    """#
    let dto = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(json.utf8))
    let ratings = CriticsLiveRatingsSource.ratings(dto)
    XCTAssertEqual(ratings.first { $0.kind == .rottenTomatoes }?.consensus, "Visually thrilling.")
    XCTAssertEqual(ratings.first { $0.kind == .rottenTomatoesAudience }?.consensus, "Nearly three hours of epic.")
    let users = try XCTUnwrap(ratings.first { $0.kind == .metacriticUser })
    XCTAssertEqual(users.value, 8.4)
    XCTAssertEqual(users.votes, 1805)
    XCTAssertEqual(users.score10, 8.4)
    let filmRu = try XCTUnwrap(ratings.first { $0.kind == .filmRu })
    XCTAssertEqual(filmRu.value, 8.09)
    XCTAssertEqual(filmRu.distribution?.last, 462)
    XCTAssertEqual(filmRu.kind.serviceKey, "filmru")
    XCTAssertEqual(ratings.first { $0.kind == .letterboxd }?.reviews, 370_726)
    XCTAssertEqual(ratings.first { $0.kind == .crunchyroll }?.distribution, [2, 1, 1, 3, 93])

    // A user score Metacritic has not published («tbd») is no badge.
    let tbd = try JSONDecoder().decode(CriticsLiveDTO.self, from: Data(#"{"metacritic_user":{"score":8,"votes":0}}"#.utf8))
    XCTAssertTrue(CriticsLiveRatingsSource.ratings(tbd).isEmpty)
  }

  func testIMDbDistributionLandsBesideTheScore() throws {
    let json = #"{"imdb_id":"tt15239678","imdb":{"value":8.4,"votes":812215},"distribution":[10763,3902,3462,6460,11659,29476,81746,216061,220956,227730],"source":"graphql"}"#
    let dto = try JSONDecoder().decode(KinopoiskLiveRatingsDTO.self, from: Data(json.utf8))
    var meta = TitleMetadata()
    KinopoiskLiveRatingsSource.applyIMDb(dto, to: &meta)
    XCTAssertEqual(meta.imdbDistribution.count, 10)
    XCTAssertEqual(meta.imdbDistribution.last, 227_730)
    // A merged copy without bars keeps them; the later copy fills a kept rating's bars.
    var later = TitleMetadata()
    later.merge(meta)
    XCTAssertEqual(later.imdbDistribution.first, 10_763)
  }

  func testKeptRatingTakesBarsFromTheLaterCopy() {
    var first = TitleMetadata()
    first.externalRatings = [ExternalRating(kind: .aniList, value: 91, votes: 7)]
    var device = TitleMetadata()
    var withBars = ExternalRating(kind: .aniList, value: 90, votes: 7)
    withBars.distribution = [0, 0, 0, 0, 0, 0, 0, 0, 2, 5]
    device.externalRatings = [withBars]
    first.merge(device)
    XCTAssertEqual(first.externalRatings.first?.value, 91)
    XCTAssertEqual(first.externalRatings.first?.distribution, [0, 0, 0, 0, 0, 0, 0, 0, 2, 5])
  }
}

@Suite("Reviews of several sites in one list")
struct ReviewInterleaveTests {
  private func review(_ author: String, _ source: MetadataSourceID?) -> Review {
    Review(author: author, title: "", body: "text", source: source)
  }

  @Test("One from each site in turn, each site in its own order")
  func takesTurns() {
    let mixed = [review("m1", .criticsLive), review("m2", .criticsLive), review("m3", .criticsLive),
                 review("k1", nil), review("t1", .trakt), review("t2", .trakt)]
      .interleaved(by: \.source)
    #expect(mixed.map(\.author) == ["m1", "k1", "t1", "m2", "t2", "m3"])
  }

  @Test("Nothing in, nothing out")
  func empty() {
    #expect([Review]().interleaved(by: \.source).isEmpty)
  }
}
