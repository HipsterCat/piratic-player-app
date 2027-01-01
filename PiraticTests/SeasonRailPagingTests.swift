//
//  SeasonRailPagingTests.swift
//  PiraticTests
//
//  Windowed hydration for the continuous seasons rail (KP-70): seed around the
//  opening tab, expand toward a displayed neighbour, never hydrate every season
//  on appear.
//

import XCTest
@testable import Piratic
@testable import KinoPubBackend
import PiraticMetadata

@MainActor
final class SeasonRailPagingTests: XCTestCase {

  private func seasons(_ counts: [Int]) -> [Season] {
    counts.enumerated().map { index, count in
      let number = index + 1
      let episodes = (1...count).map { n in
        Episode(id: number * 100 + n, title: "", thumbnail: "", duration: 2_400, tracks: 1,
                number: n, ac3: 0, audios: [], watched: -1,
                watching: EpisodeWatching(status: -1, time: 0),
                subtitles: [], files: [])
      }
      return Season(id: number * 10, title: "Сезон \(number)", number: number,
                    watching: SeasonWatching(status: 0), episodes: episodes)
    }
  }

#if !os(tvOS)
  /// Room after the last card only while nobody knows how long the season is: with the
  /// count known, or a season already full, the row is as long as it will be.
  func testRailKeepsTrailingRoomOnlyForAnUnknownSeason() {
    func room(_ counts: [Int], _ official: [Int: Int] = [:], awaits: Bool = true) -> Bool {
      SeasonsRailView.keepsTrailingRoom(in: seasons(counts), officialCounts: official, awaitsEpisodeGrid: awaits)
    }
    XCTAssertFalse(room([10]), "ten of ten, nothing asked yet")
    XCTAssertFalse(room([6], [1: 10]), "placeholders fill the row")
    XCTAssertFalse(room([10, 6], [2: 10]))
    XCTAssertTrue(room([10, 6]), "S2E5 with the rest still to come")
    XCTAssertFalse(room([10, 6], awaits: false))
    XCTAssertFalse(room([]))
  }

  /// Five cards of ten fit a wide iPad: the row ends with the fifth at the margin and the
  /// seventh, the one to watch, in view. It is the fifth the rail then holds.
  func testRailAtItsEndHoldsTheCardAtTheMargin() {
    let mids = (0..<10).map { CGFloat($0) * 100 + 45 }
    let reading = RailScrollReading(visibleLeadingX: 400, contentWidth: 990, isPinnedAtEnd: true)
    XCTAssertEqual(SeasonsRailView.standingIndex(midXs: mids, reading: reading, landing: 6), 4)
    XCTAssertEqual(SeasonsRailView.standingIndex(midXs: mids, reading: reading, landing: 4), 4)
    XCTAssertNil(SeasonsRailView.standingIndex(midXs: mids, reading: reading, landing: 2))
    XCTAssertNil(SeasonsRailView.standingIndex(midXs: mids, reading: reading, landing: nil))
  }

  /// 100 pt cards, 10 apart, 60 pt of the rail under the sidebar: the card under it is in
  /// view and still not the first one on the page.
  func testLeadingCardIsTheFirstPastTheMargin() {
    let cells = (0..<10).map { CGFloat($0) * 110...CGFloat($0) * 110 + 100 }
    var reading = RailScrollReading(visibleLeadingX: 220, contentWidth: 1090, isPinnedAtEnd: false)
    reading.visibleX = 160...500
    XCTAssertEqual(reading.visibleCells(cells), [1, 2, 3, 4], "half of 110–210 is in view")
    XCTAssertEqual(reading.leadingCell(cells), 2)
    reading.visibleX = 165...485
    XCTAssertEqual(reading.visibleCells(cells), [2, 3], "45 pt each side are not half")
    reading.visibleLeadingX = 5000
    XCTAssertEqual(reading.leadingCell(cells), 2, "none past the margin: the first in view")
    XCTAssertNil(reading.leadingCell([]))
  }

  /// The rail acts once when episodes arrive at its end, on the card it stood on before, and
  /// not on the lazy row's own passes: before the insets, away from the end, scrolled by hand.
  func testRailActsOnlyWhenItGrowsAtItsEnd() {
    func reading(_ x: CGFloat, _ width: CGFloat, atEnd: Bool) -> RailScrollReading {
      RailScrollReading(visibleLeadingX: x, contentWidth: width, isPinnedAtEnd: atEnd)
    }
    let rail = RailVisibility()
    rail.landing = "episode-7"
    rail.note(reading(0, 0, atEnd: true), hasFinalInsets: false) { _ in nil }
    rail.note(reading(0, 900, atEnd: true), hasFinalInsets: false) { _ in nil }
    rail.note(reading(0, 990, atEnd: false), hasFinalInsets: true) { _ in nil }
    XCTAssertEqual(rail.growths, 0, "the first layout")

    rail.note(reading(400, 990, atEnd: true), hasFinalInsets: true) { _ in "episode-5" }
    XCTAssertEqual(rail.growths, 0, "the jump itself")
    rail.note(reading(400, 1500, atEnd: false), hasFinalInsets: true) { _ in nil }
    XCTAssertEqual(rail.growths, 1)
    XCTAssertEqual(rail.standingBeforeGrowth, "episode-5")
    XCTAssertNil(rail.standing)
    rail.note(reading(400, 1500, atEnd: false), hasFinalInsets: true) { _ in "episode-1" }
    XCTAssertNil(rail.standing, "the same reading again")
    rail.note(reading(400, 1900, atEnd: false), hasFinalInsets: true) { _ in nil }
    XCTAssertEqual(rail.growths, 1, "not at its end")

    rail.landing = nil
    rail.note(reading(900, 1900, atEnd: true), hasFinalInsets: true) { _ in nil }
    rail.note(reading(900, 2400, atEnd: false), hasFinalInsets: true) { _ in nil }
    XCTAssertEqual(rail.growths, 1, "scrolled by hand")
  }
#endif

  func testSeedWindowIsOpeningSeasonPlusNeighbors() {
    let seasons = seasons([3, 3, 3, 3, 3])
    let seed = seasons[2].id
    let hydrated = SeasonsRailView.effectiveHydratedIDs(
      seasons: seasons, hydrated: [], selectedTabID: seed)
    XCTAssertEqual(hydrated, [seasons[1].id, seasons[2].id, seasons[3].id])
  }

  func testEmptyHydrationFallsBackToPreferredOpeningTab() {
    let seasons = seasons([2, 2, 2])
    // preferredOpeningTabID picks the first season with an unwatched episode → S1.
    let hydrated = SeasonsRailView.effectiveHydratedIDs(
      seasons: seasons, hydrated: [], selectedTabID: nil)
    XCTAssertEqual(hydrated, [seasons[0].id, seasons[1].id])
  }

  func testPersistedHydrationWinsOverSeed() {
    let seasons = seasons([2, 2, 2, 2])
    let hydrated = SeasonsRailView.effectiveHydratedIDs(
      seasons: seasons, hydrated: [seasons[3].id], selectedTabID: seasons[0].id)
    XCTAssertEqual(hydrated, [seasons[3].id])
  }

  func testExpandingTowardEndAddsNextSeasonOnly() {
    let seasons = seasons([2, 2, 2, 2])
    let before: Set<Int> = [seasons[0].id, seasons[1].id]
    let after = SeasonsRailView.expandingHydration(
      displayedSeasonID: seasons[1].id,
      seasons: seasons,
      hydrated: before)
    XCTAssertEqual(after, [seasons[0].id, seasons[1].id, seasons[2].id])
  }

  func testExpandingTowardStartAddsPreviousSeason() {
    let seasons = seasons([2, 2, 2, 2])
    let before: Set<Int> = [seasons[2].id, seasons[3].id]
    let after = SeasonsRailView.expandingHydration(
      displayedSeasonID: seasons[2].id,
      seasons: seasons,
      hydrated: before)
    XCTAssertEqual(after, [seasons[1].id, seasons[2].id, seasons[3].id])
  }

  func testFarSeasonJumpDoesNotAnimate() {
    XCTAssertFalse(SeasonsRailView.animatesSeasonJump(
      tabDistance: 6, landingVisible: false, targetSeasonVisible: false))
    XCTAssertFalse(SeasonsRailView.animatesSeasonJump(
      tabDistance: 2, landingVisible: true, targetSeasonVisible: true))
  }

  func testNeighborOffScreenDoesNotAnimate() {
    XCTAssertFalse(SeasonsRailView.animatesSeasonJump(
      tabDistance: 1, landingVisible: false, targetSeasonVisible: false))
  }

  func testNeighborAlreadyOnScreenAnimates() {
    XCTAssertTrue(SeasonsRailView.animatesSeasonJump(
      tabDistance: 1, landingVisible: false, targetSeasonVisible: true))
    XCTAssertTrue(SeasonsRailView.animatesSeasonJump(
      tabDistance: 1, landingVisible: true, targetSeasonVisible: true))
  }

  func testSameSeasonAnimatesOnlyWhenLandingIsVisible() {
    XCTAssertTrue(SeasonsRailView.animatesSeasonJump(
      tabDistance: 0, landingVisible: true, targetSeasonVisible: true))
    XCTAssertFalse(SeasonsRailView.animatesSeasonJump(
      tabDistance: 0, landingVisible: false, targetSeasonVisible: true))
  }

  func testMissingCurrentTabDoesNotAnimate() {
    XCTAssertFalse(SeasonsRailView.animatesSeasonJump(
      tabDistance: nil, landingVisible: true, targetSeasonVisible: true))
  }

  func testTabDistanceCountsStripStops() {
    let tabs = [
      SeasonTab(id: 15, first: 15, last: 15, status: .available),
      SeasonTab(id: 16, first: 16, last: 16, status: .available),
      SeasonTab(id: 21, first: 21, last: 21, status: .available),
    ]
    XCTAssertEqual(SeasonsRailView.tabDistance(from: 15, to: 21, in: tabs), 2)
    XCTAssertEqual(SeasonsRailView.tabDistance(from: 15, to: 16, in: tabs), 1)
    XCTAssertEqual(SeasonsRailView.tabDistance(from: 16, to: 16, in: tabs), 0)
    XCTAssertNil(SeasonsRailView.tabDistance(from: nil, to: 16, in: tabs))
    XCTAssertNil(SeasonsRailView.tabDistance(from: 15, to: 99, in: tabs))
  }

  func testNeighborRadiusAtEdgesDoesNotInventSeasons() {
    let seasons = seasons([1, 1, 1])
    XCTAssertEqual(
      SeasonsRailView.neighborSeasonIDs(around: seasons[0].id, seasons: seasons, radius: 1),
      [seasons[0].id, seasons[1].id])
    XCTAssertEqual(
      SeasonsRailView.neighborSeasonIDs(around: seasons[2].id, seasons: seasons, radius: 1),
      [seasons[1].id, seasons[2].id])
  }

  // MARK: Announced season past the last one (South Park 30, Sasha 2026-12-07)

  func testAnnouncementAddsOnlyACalendarTab() {
    var meta = TitleMetadata()
    meta.announcedSeasons = [SeasonSummary(seasonNumber: 2, premiereYear: 2099)]
    let rail = SeasonsRailView(seasons: seasons([2]), linkProvider: AppRoutesLinkProvider(),
                               seriesTitle: "Series", externalMetadata: meta)
    XCTAssertEqual(rail.tabs.last?.status, .soon)
    XCTAssertEqual(rail.tabs.last?.premiereYear, 2099)
    XCTAssertEqual(rail.entries.map(\.id), [101, 102])
  }

  /// A season's poster in front of its run only from two seasons that are out («Задача трёх
  /// тел», Sasha 2026-12-26): an announced one and the specials do not count.
  func testSeasonCardsNeedTwoSeasonsOut() {
    let now = Date()
    let day: TimeInterval = 86_400
    func bare(_ number: Int) -> Season {
      Season(id: number * 10, title: "", number: number, watching: SeasonWatching(status: 0), episodes: [])
    }
    func shows(_ seasons: [Season], _ dates: [Int: Date], status: String = "Returning Series") -> Bool {
      var meta = TitleMetadata()
      meta.status = status
      meta.seasonSummaries = seasons.map { SeasonSummary(seasonNumber: $0.number, episodeCount: 8, airDate: dates[$0.number]) }
      return SeasonsRailView.showsSeasonCards(seasons: seasons, metadata: meta, now: now)
    }
    let past = now.addingTimeInterval(-day * 400), recent = now.addingTimeInterval(-day * 5)
    let ahead = now.addingTimeInterval(day * 60)
    XCTAssertFalse(shows([bare(1), bare(2)], [1: past, 2: ahead]))
    XCTAssertFalse(shows([bare(1), bare(2), bare(3)], [1: past]), "two undated seasons to come")
    XCTAssertFalse(shows([bare(0), bare(1)], [0: past, 1: past]), "specials")
    XCTAssertFalse(shows(seasons([8]) + [bare(2)], [1: past]), "Кинопаб's one and a stand-in to come")
    XCTAssertTrue(shows([bare(1), bare(2)], [1: past, 2: recent]))
    XCTAssertTrue(shows(seasons([8]) + [bare(2)], [2: recent]), "a season Кинопаб lacks is out")
    XCTAssertTrue(shows([bare(1), bare(2)], [1: past], status: "Ended"))
    XCTAssertTrue(shows(seasons([8, 8]), [:]))
  }

  func testTVmazeAnnouncedSeasonWithoutDateShowsYear() {
    var meta = TitleMetadata()
    meta.status = "Returning Series"
    meta.seasonSummaries = [SeasonSummary(seasonNumber: 29, episodeCount: 6)]
    meta.announcedSeasons = [SeasonSummary(seasonNumber: 30, premiereYear: 2027)]
    let now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 7))!
    let next = SeasonsRailView.announcedSeason(after: 29, metadata: meta, now: now)
    XCTAssertEqual(next?.number, 30)
    XCTAssertNil(next?.date)
    XCTAssertEqual(next?.year, 2027, "the year goes on the calendar pill")
  }

  func testDatedNextEpisodeWinsAndEndedShowAnnouncesNothing() {
    let now = Date()
    var meta = TitleMetadata()
    meta.announcedSeasons = [SeasonSummary(seasonNumber: 4)]
    meta.nextEpisode = EpisodeRef(seasonNumber: 4, episodeNumber: 1, name: nil,
                                  airDate: now.addingTimeInterval(86_400 * 30))
    XCTAssertEqual(SeasonsRailView.announcedSeason(after: 3, metadata: meta, now: now)?.date,
                   meta.nextEpisode?.airDate)

    var ended = TitleMetadata()
    ended.status = "Ended"
    ended.seasonSummaries = [SeasonSummary(seasonNumber: 6, episodeCount: 0)]
    XCTAssertNil(SeasonsRailView.announcedSeason(after: 5, metadata: ended, now: now))
  }

  func testAiredSeasonsAreNotAnnounced() {
    let now = Date()
    var meta = TitleMetadata()
    meta.seasonSummaries = [SeasonSummary(seasonNumber: 4, episodeCount: 8,
                                          airDate: now.addingTimeInterval(-86_400 * 90))]
    XCTAssertNil(SeasonsRailView.announcedSeason(after: 3, metadata: meta, now: now))

    // TVmaze has no dated episode of that season yet: still aired, not announced.
    meta.announcedSeasons = [SeasonSummary(seasonNumber: 4)]
    XCTAssertNil(SeasonsRailView.announcedSeason(after: 3, metadata: meta, now: now))

    // TMDB with neither a count nor a date says nothing about the season.
    var unknown = TitleMetadata()
    unknown.seasonSummaries = [SeasonSummary(seasonNumber: 4)]
    XCTAssertNil(SeasonsRailView.announcedSeason(after: 3, metadata: unknown, now: now))
  }

  /// A page built from TMDB lists the announced season among its own («Брачный токсин» 2).
  func testOnlyASeasonWithNothingOutHasAPremiereAhead() {
    let now = Date()
    let past = now.addingTimeInterval(-86_400 * 90)
    let ahead = now.addingTimeInterval(86_400 * 11)
    var meta = TitleMetadata()
    meta.seasonSummaries = [SeasonSummary(seasonNumber: 1, episodeCount: 13, airDate: past),
                            SeasonSummary(seasonNumber: 2, episodeCount: 1, airDate: ahead)]
    XCTAssertEqual(SeasonsRailView.premiereAhead(of: 2, metadata: meta, now: now)?.date, ahead)
    XCTAssertNil(SeasonsRailView.premiereAhead(of: 1, metadata: meta, now: now))

    // Season 2 on the air: its next episode is ahead, its first is not.
    meta.seasonSummaries[1].airDate = past
    meta.nextEpisode = EpisodeRef(seasonNumber: 2, episodeNumber: 5, airDate: ahead)
    XCTAssertNil(SeasonsRailView.premiereAhead(of: 2, metadata: meta, now: now))
  }
}
