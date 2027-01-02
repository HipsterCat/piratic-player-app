import XCTest
@testable import PiraticMetadata

/// A film's dates by country (The Surgeon, 2027-01-01).
final class TMDBReleasesTests: XCTestCase {
  private func releases(_ json: String) throws -> [TitleRelease] {
    TMDBSource.releases(in: try JSONDecoder().decode(TMDBReleaseDates.self, from: Data(json.utf8)))
  }

  func testEveryCountryByDayWithItsKindAndNote() throws {
    let found = try releases("""
      {"results":[
        {"iso_3166_1":"US","release_dates":[{"type":3,"note":"","release_date":"2027-04-02T00:00:00.000Z"}]},
        {"iso_3166_1":"FR","release_dates":[{"type":3,"note":"","release_date":"2027-03-31T00:00:00.000Z"}]},
        {"iso_3166_1":"CA","release_dates":[
          {"type":1,"note":"Toronto International Film Festival","release_date":"2026-09-12T00:00:00.000Z"}]}]}
      """)
    XCTAssertEqual(found.map(\.country), ["CA", "FR", "US"])
    XCTAssertEqual(found.map(\.kind), [.premiere, .theatrical, .theatrical])
    XCTAssertEqual(found.map(\.note), ["Toronto International Film Festival", nil, nil])
    XCTAssertEqual(found.first?.date, TMDBSource.parseDate("2026-09-12"))
  }

  func testUndatedUnknownAndRepeatedAreLeftOut() throws {
    let day = #"{"type":4,"note":"Netflix","release_date":"2026-04-24T00:00:00.000Z"}"#
    let found = try releases("""
      {"results":[{"iso_3166_1":"US","release_dates":[\(day),\(day),{"type":3},
        {"type":9,"release_date":"2026-04-24T00:00:00.000Z"}]}]}
      """)
    XCTAssertEqual(found.count, 1)
  }

  func testTheDayIsTheViewersCountrysElseTheFirst() {
    func day(_ text: String) -> Date { TMDBSource.parseDate(text) ?? .distantPast }
    var film = TitleMetadata()
    film.releaseDate = day("2027-03-31")
    film.releases = [
      TitleRelease(country: "CA", kind: .premiere, date: day("2026-09-12")),
      TitleRelease(country: "FR", kind: .theatrical, date: day("2027-03-31")),
      TitleRelease(country: "US", kind: .theatrical, date: day("2027-04-02")),
      TitleRelease(country: "DE", kind: .theatrical, date: day("2030-01-01"), note: "IMAX Re-release"),
    ]
    XCTAssertEqual(film.releaseDate(in: "US"), day("2027-04-02"))
    XCTAssertEqual(film.releaseDate(in: "RU"), day("2027-03-31"), "no date there")
    XCTAssertEqual(film.releaseDate(in: "CA"), day("2027-03-31"), "a festival is no release")
    XCTAssertEqual(film.releaseDate(in: "DE"), day("2027-03-31"), "nor is a return to cinemas")
  }

  /// TMDB says «Released» from the first festival on, and the page offered «Смотреть».
  func testAFilmShownAtFestivalsAloneIsNotOut() {
    func day(_ text: String) -> Date { TMDBSource.parseDate(text) ?? .distantPast }
    let now = day("2027-01-02")
    var film = TitleMetadata()
    XCTAssertFalse(film.isFestivalOnly(now: now), "no dates at all")
    let toronto = TitleRelease(country: "CA", kind: .premiere, date: day("2026-09-12"))
    let cinemas = TitleRelease(country: "FR", kind: .theatrical, date: day("2027-03-31"))
    film.releases = [toronto, cinemas]
    XCTAssertTrue(film.isFestivalOnly(now: now))
    XCTAssertFalse(film.isFestivalOnly(now: day("2027-03-31")), "in cinemas somewhere")
    XCTAssertFalse(film.isFestivalOnly(now: day("2026-09-01")), "not shown anywhere yet")
    film.releases = [toronto]
    XCTAssertTrue(film.isFestivalOnly(now: now), "no release announced")
    XCTAssertFalse(film.isFestivalOnly(now: day("2028-01-02")), "an old one came out unrecorded")
    film.releases = [toronto, TitleRelease(country: "US", kind: .digital, date: day("2026-12-01")), cinemas]
    XCTAssertFalse(film.isFestivalOnly(now: now))
  }

  func testAServiceHasTheFilmItself() {
    let page = URL(string: "https://example.com/film")
    func offer(_ kinds: [WatchOffer.Kind], _ url: URL?) -> WatchOffer {
      WatchOffer(provider: WatchProvider(id: "x", name: "x"), kinds: kinds, countries: [], url: url)
    }
    XCTAssertTrue(offer([.rent], page).isOnService)
    XCTAssertFalse(offer([.rent], nil).isOnService)
    XCTAssertFalse(offer([.site], page).isOnService)
    XCTAssertFalse(offer([.search], page).isOnService)
    var search = offer([.flatrate], page)
    search.isSearchLink = true
    XCTAssertFalse(search.isOnService)
  }
}
