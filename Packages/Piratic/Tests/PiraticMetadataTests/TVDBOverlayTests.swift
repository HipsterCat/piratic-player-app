//
//  TVDBOverlayTests.swift
//
//  Shapes from the worker's `/v1/tvdb/show` (The Simpsons, 71663, read 2026-12-24).
//

import XCTest
@testable import PiraticMetadata

final class TVDBOverlayTests: XCTestCase {

  private func episode(_ number: Int, day: String?, name: String = "Name", ru: String? = nil,
                       plot: String? = nil, season: Int = 1) -> String {
    func json(_ value: String?) -> String { value.map { "\"\($0)\"" } ?? "null" }
    return """
    {"id": \(season * 100 + number), "season": \(season), "number": \(number), "name": \(json(name)),
     "name_ru": \(json(ru)), "overview": "Plot.", "overview_ru": \(json(plot)), "airdate": \(json(day)),
     "runtime": 60, "image": null, "finale": null}
    """
  }

  private func show(_ episodes: [String]) throws -> TVDBShow {
    let json = """
    {"id": 71663, "url": "https://thetvdb.com/series/the-simpsons", "name": "X", "name_ru": null,
     "status": "Continuing", "episodes": [\(episodes.joined(separator: ","))]}
    """
    return try JSONDecoder().decode(TVDBShow.self, from: Data(json.utf8))
  }

  private func day(_ raw: String) throws -> Date { try XCTUnwrap(TVDBOverlay.day(raw)) }

  private func row(_ number: Int, _ raw: String?, name: String? = nil, plot: String? = nil,
                   finale: Bool = false) throws -> EpisodeSchedule {
    EpisodeSchedule(episodeNumber: number, seasonNumber: 1, name: name, overview: plot,
                    airDate: try raw.map(day), isSeasonFinale: finale)
  }

  func testRussianTextReplacesStandInsAndEnglishOnly() throws {
    let tvdb = try show([
      episode(1, day: "2026-12-06", ru: "Первая", plot: "Описание."),
      episode(2, day: "2026-12-13", ru: "Вторая", plot: "Описание."),
      episode(3, day: "2026-12-20", ru: "Эпизод 3"),
    ])
    let rows = [try row(1, "2026-12-06", name: "Эпизод 1", plot: "An English plot."),
                try row(2, "2026-12-13", name: "Своё имя", plot: "Своё описание."),
                try row(3, "2026-12-20", name: "Pilot")]
    let merged = TVDBOverlay.overlay(rows, season: 1, with: tvdb, russian: true, now: try day("2026-12-24"))
    XCTAssertEqual(merged.map(\.name), ["Первая", "Своё имя", "Pilot"])
    XCTAssertEqual(merged[0].overview, "Описание.")
    XCTAssertEqual(merged[0].overviewSource, "TheTVDB")
    XCTAssertEqual(merged[1].overview, "Своё описание.")
    XCTAssertNil(merged[1].overviewSource)
    XCTAssertTrue(merged.allSatisfy { $0.runtime == nil }, "never the broadcast slot")

    let english = TVDBOverlay.overlay(rows, season: 1, with: tvdb, russian: false, now: try day("2026-12-24"))
    XCTAssertEqual(english, rows)
  }

  /// Bad Monkey: TheTVDB is a day off TMDB. A day another source gave stays.
  func testDaysAreFilledButNeverReplaced() throws {
    let tvdb = try show([episode(1, day: "2026-12-07"), episode(2, day: "2026-12-14")])
    let rows = [try row(1, "2026-12-06"), try row(2, nil)]
    let merged = TVDBOverlay.overlay(rows, season: 1, with: tvdb, russian: true, now: try day("2026-12-08"))
    XCTAssertEqual(merged[0].airDate, try day("2026-12-06"))
    XCTAssertTrue(merged[0].airDates.isEmpty)
    XCTAssertEqual(merged[1].airDate, try day("2026-12-14"))
    XCTAssertEqual(merged[1].airDates.map(\.source), ["TheTVDB"])
  }

  func testLaterDatedEpisodesAreAdded() throws {
    let tvdb = try show([
      episode(1, day: "2026-12-20"), episode(2, day: "2026-12-27", ru: "Вторая"),
      episode(3, day: "2027-01-03", name: "TBA"), episode(4, day: nil), episode(5, day: "2027-01-17"),
    ])
    let now = try day("2026-12-24")
    let merged = TVDBOverlay.overlay([try row(1, "2026-12-20")], season: 1, with: tvdb, russian: true, now: now)
    XCTAssertEqual(merged.map(\.episodeNumber), [1, 2, 3], "stops at the first one without a day")
    XCTAssertEqual(merged[1].name, "Вторая")
    XCTAssertNil(merged[2].name)
    XCTAssertEqual(merged[2].airDates.map(\.source), ["TheTVDB"])

    let again = TVDBOverlay.overlay(merged, season: 1, with: tvdb, russian: true, now: now)
    XCTAssertEqual(again, merged, "laying it over twice adds nothing")

    let finale = [try row(1, "2026-12-20", finale: true)]
    XCTAssertEqual(TVDBOverlay.overlay(finale, season: 1, with: tvdb, russian: true, now: now).count, 1)
  }

  /// A daily series counted one episode apart: every day matches within two days, no name does.
  func testShiftedDailyNumberingIsLeftAlone() throws {
    let tvdb = try show((1...5).map { episode($0, day: "2026-12-0\($0 + 1)", ru: "Имя") })
    let rows = try (1...5).map { try row($0, "2026-12-0\($0)") }
    XCTAssertEqual(TVDBOverlay.overlay(rows, season: 1, with: tvdb, russian: true, now: try day("2026-12-05")), rows)
  }

  func testRowsWithoutAnyDayAreLeftAlone() throws {
    let tvdb = try show([episode(1, day: "2026-12-06", ru: "Первая")])
    let rows = [try row(1, nil)]
    XCTAssertEqual(TVDBOverlay.overlay(rows, season: 1, with: tvdb, russian: true, now: try day("2026-12-01")), rows)
  }

  func testNextEpisodeOnlyWhenNobodyElseHasOne() throws {
    let tvdb = try show([episode(1, day: "2026-12-20"), episode(2, day: "2026-12-27", ru: "Вторая")])
    let now = try day("2026-12-24")
    var meta = TitleMetadata()
    meta.schedule = [1: [try row(1, "2026-12-20")]]
    var ended = meta
    ended.status = "Ended"
    TVDBOverlay.apply(tvdb, to: &meta, russian: true, now: now)
    XCTAssertEqual(meta.nextEpisode?.episodeNumber, 2)
    XCTAssertEqual(meta.nextEpisode?.name, "Вторая")
    TVDBOverlay.apply(tvdb, to: &ended, russian: true, now: now)
    XCTAssertNil(ended.nextEpisode)

    var known = TitleMetadata()
    known.schedule = meta.schedule
    known.nextEpisode = EpisodeRef(seasonNumber: 1, episodeNumber: 2, name: "Episode 2", airDate: try day("2026-12-28"))
    TVDBOverlay.apply(tvdb, to: &known, russian: true, now: now)
    XCTAssertEqual(known.nextEpisode?.name, "Вторая")
    XCTAssertEqual(known.nextEpisode?.airDate, try day("2026-12-28"))
  }
}
