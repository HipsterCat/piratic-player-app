import XCTest
@testable import PiraticMetadata

final class EpisodeCalendarTests: XCTestCase {
  private var moscow: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
    return calendar
  }
  private var now: Date { try! Date("2026-12-23T18:00:00Z", strategy: .iso8601) }

  private func day(_ day: Int) -> Date {
    moscow.date(from: DateComponents(year: 2026, month: 12, day: day))!
  }

  func testTheNearestDayFromTodayOnWithEverythingOfThatDay() {
    let release = CalendarRelease.next(of: [
      CalendarEpisode(season: 2, episode: 4, airDate: "2027-01-02"),
      CalendarEpisode(season: 2, episode: 3, airDate: "2026-12-26"),
      CalendarEpisode(season: 2, episode: 2, airDate: "2026-12-26"),
      CalendarEpisode(season: 2, episode: 1, airDate: "2026-12-22")
    ], now: now, calendar: moscow)
    XCTAssertEqual(release?.day, day(26))
    XCTAssertEqual(release?.episodes.map(\.episode), [2, 3])
  }

  func testAllListsEveryComingDayOnce() {
    let releases = CalendarRelease.all(of: [
      CalendarEpisode(season: 2, episode: 4, airDate: "2026-12-30"),
      CalendarEpisode(season: 2, episode: 3, airDate: "2026-12-26"),
      CalendarEpisode(season: 2, episode: 2, airDate: "2026-12-26"),
      CalendarEpisode(season: 2, episode: 1, airDate: "2026-12-22")
    ], now: now, calendar: moscow)
    XCTAssertEqual(releases.map(\.day), [day(26), day(30)])
    XCTAssertEqual(releases.map { $0.episodes.map(\.episode) }, [[2, 3], [4]])
  }

  func testTodayCountsAndThePastDoesNot() {
    let today = CalendarEpisode(season: 1, episode: 5, airDate: "2026-12-23")
    XCTAssertEqual(CalendarRelease.next(of: [today], now: now, calendar: moscow)?.day, day(23))
    let past = CalendarEpisode(season: 1, episode: 4, airDate: "2026-12-22")
    XCTAssertNil(CalendarRelease.next(of: [past], now: now, calendar: moscow))
  }

  func testAKnownMinuteMovesToTheViewersDay() {
    let evening = CalendarEpisode(season: 1, episode: 1, airDate: "2026-12-24",
                                  airStamp: "2026-12-25T02:00:00+00:00")
    XCTAssertEqual(evening.day(calendar: moscow), day(25))
  }

  func testTheNameInTheViewersLanguageElseTheOther() throws {
    let episode = try JSONDecoder().decode(CalendarEpisode.self, from: Data("""
    {"season": 2, "episode": 3, "air_date": "2026-12-26", "air_stamp": null, "name": "Young Blood",
     "name_ru": "Свежая кровь", "still": "https://image.tmdb.org/t/p/original/a.jpg"}
    """.utf8))
    XCTAssertEqual(episode.title(language: .ru), "Свежая кровь")
    XCTAssertEqual(episode.title(language: .en), "Young Blood")
    XCTAssertEqual(episode.still, "https://image.tmdb.org/t/p/original/a.jpg")
    XCTAssertEqual(CalendarEpisode(season: 1, episode: 1, airDate: "2026-12-26", name: "Bog").title(language: .ru), "Bog")
    // An answer kept from before the names.
    XCTAssertNil(CalendarEpisode(season: 1, episode: 1, airDate: "2026-12-26").title(language: .ru))
  }

  func testUnwatchedCountsWhatIsOutBySeason() throws {
    // The third is out today, the fourth's minute has not come, the fifth is next week.
    let row = try JSONDecoder().decode(CatalogTitlesClient.CalendarBody.self, from: Data("""
    {"results": [{"query": "tmdb:tv/1", "aired": {"1": 6, "2": 2}, "episodes": [
      {"season": 2, "episode": 3, "air_date": "2026-12-23", "air_stamp": null},
      {"season": 2, "episode": 4, "air_date": "2026-12-23", "air_stamp": "2026-12-23T19:00:00+00:00"},
      {"season": 2, "episode": 5, "air_date": "2026-12-30", "air_stamp": null}]}]}
    """.utf8)).results[0]
    let answer = CatalogTitlesClient.CalendarAnswer(askedAt: now, episodes: row.episodes, aired: row.aired)
    XCTAssertEqual(answer.released(now: now, calendar: moscow), [1: 6, 2: 3])
    XCTAssertEqual(answer.unwatchedCount(watched: [:], now: now, calendar: moscow), 9)
    XCTAssertEqual(answer.unwatchedCount(watched: [1: [1, 2, 3, 4, 5, 6], 2: [1], 0: [1]], now: now, calendar: moscow), 2)
    let kept = try JSONDecoder().decode(CatalogTitlesClient.CalendarAnswer.self, from: JSONEncoder().encode(answer))
    XCTAssertEqual(kept, answer)
    let unknown = CatalogTitlesClient.CalendarAnswer(askedAt: now, episodes: row.episodes)
    XCTAssertNil(unknown.unwatchedCount(watched: [:], now: now, calendar: moscow))
  }

  func testADayAloneIsOutFromItsNoonNotTheViewersMidnight() throws {
    // «Король гольфа» 2×10, a streaming drop of 30 December with no hour, seen from Dubai.
    var dubai = Calendar(identifier: .gregorian)
    dubai.timeZone = TimeZone(identifier: "Asia/Dubai")!
    let answer = CatalogTitlesClient.CalendarAnswer(
      askedAt: now, episodes: [CalendarEpisode(season: 2, episode: 10, airDate: "2026-12-30")],
      aired: [1: 10, 2: 9])
    let watched: [Int: Set<Int>] = [1: Set(1...10), 2: Set(1...9)]
    let morning = try Date("2026-12-30T05:53:00Z", strategy: .iso8601)
    XCTAssertEqual(answer.unwatchedCount(watched: watched, now: morning, calendar: dubai), 0)
    XCTAssertEqual(answer.nextEpisode(now: morning, calendar: dubai)?.episodeNumber, 10)
    // Still today's on the calendar.
    XCTAssertEqual(CalendarRelease.next(of: answer.episodes, now: morning, calendar: dubai)?.episodes.count, 1)
    let afternoon = try Date("2026-12-30T12:00:00Z", strategy: .iso8601)
    XCTAssertEqual(answer.unwatchedCount(watched: watched, now: afternoon, calendar: dubai), 1)
  }

  func testTheNewestEpisodeOutNeverTheComingOne() throws {
    let row = try JSONDecoder().decode(CatalogTitlesClient.CalendarBody.self, from: Data("""
    {"results": [{"query": "tmdb:tv/1", "aired": {"1": 9}, "last_aired": {"air_date": "2026-12-16", "air_stamp": null},
      "episodes": [{"season": 1, "episode": 10, "air_date": "2026-12-23", "air_stamp": "2026-12-23T19:00:00+00:00"}]}]}
    """.utf8)).results[0]
    let answer = CatalogTitlesClient.CalendarAnswer(askedAt: now, episodes: row.episodes, aired: row.aired,
                                                    lastAired: row.lastAired)
    // 18:00: the tenth is an hour away, the ninth came out on the 16th.
    XCTAssertEqual(answer.newestOut(now: now), try Date("2026-12-16T12:00:00Z", strategy: .iso8601))
    XCTAssertEqual(answer.newestOut(now: now.addingTimeInterval(3600)),
                   try Date("2026-12-23T19:00:00Z", strategy: .iso8601))
    let kept = try JSONDecoder().decode(CatalogTitlesClient.CalendarAnswer.self, from: JSONEncoder().encode(answer))
    XCTAssertEqual(kept.lastAired, answer.lastAired)
    XCTAssertNil(CatalogTitlesClient.CalendarAnswer(askedAt: now, episodes: row.episodes).newestOut(now: now))
  }

  func testASeriesPageOpensOnItsSeasonsAndNextEpisode() throws {
    let row = try JSONDecoder().decode(CatalogTitlesClient.CalendarBody.self, from: Data("""
    {"results": [{"query": "kinopub:1", "aired": {"1": 6, "2": 2}, "year": 2025,
      "ids": {"tmdb": "tv/1", "imdb": "tt0000001"}, "episodes": [
      {"season": 2, "episode": 3, "air_date": "2026-12-23", "air_stamp": null},
      {"season": 2, "episode": 4, "air_date": "2026-12-23", "air_stamp": "2026-12-23T19:00:00+00:00"},
      {"season": 2, "episode": 5, "air_date": "2026-12-30", "air_stamp": null}]}]}
    """.utf8)).results[0]
    let answer = CatalogTitlesClient.CalendarAnswer(askedAt: now, episodes: row.episodes, aired: row.aired,
                                                    ids: row.ids, year: row.year)
    XCTAssertEqual(answer.seasonSummaries.map(\.seasonNumber), [1, 2])
    XCTAssertEqual(answer.seasonSummaries.map(\.episodeCount), [6, 5])
    let next = try XCTUnwrap(answer.nextEpisode(now: now, calendar: moscow))
    XCTAssertEqual([next.seasonNumber, next.episodeNumber], [2, 4])
    XCTAssertTrue(next.hasAirTime)
    XCTAssertEqual(answer.ids?["imdb"], "tt0000001")
    // What came out is not known: no count rather than a wrong one.
    XCTAssertEqual(CatalogTitlesClient.CalendarAnswer(askedAt: now, episodes: row.episodes).seasonSummaries, [])
  }

  func testAnUnaskedWorkerKeepsWhatWasKnown() async {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("EpisodeCalendarTests-\(UUID().uuidString)", isDirectory: true)
    let client = CatalogTitlesClient(configuration: MetadataConfiguration(proxyBaseURL: nil),
                                     cache: MetadataCache(directory: directory))
    let answer = CatalogTitlesClient.CalendarAnswer(
      askedAt: now.addingTimeInterval(-86_400),
      episodes: [CalendarEpisode(season: 1, episode: 1, airDate: "2026-12-30")])
    let known = await client.refreshedCalendar(["kinopub:1"], known: ["kinopub:1": answer, "kinopub:2": answer], now: now)
    XCTAssertEqual(known, ["kinopub:1": answer])
    let stored = await client.knownCalendar()
    XCTAssertEqual(stored.keys.sorted(), ["kinopub:1"])
  }
}
