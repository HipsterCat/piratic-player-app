//
//  SeasonPageTests.swift
//  PiraticTests
//
//  A season's own page: its people out of TMDB's season credits, a stand-in for a season
//  that is only announced, and the title's model kept while the page is up.
//

import KinoPubBackend
import PiraticMetadata
import XCTest
@testable import Piratic

#if !os(tvOS)
@MainActor
final class SeasonPageTests: XCTestCase {

  private func credit(_ id: Int, _ name: String, _ part: String, _ department: String,
                      _ episodes: Int) -> SeasonDetails.Credit {
    .init(personID: id, name: name, part: part, department: department, episodeCount: episodes, photo: nil)
  }

  private func seasons(_ numbers: ClosedRange<Int>) throws -> [Season] {
    try XCTUnwrap(ExternalTitle.seasons(numbers.map { SeasonSummary(seasonNumber: $0, episodeCount: 8) }))
  }

  func testCastTakesTheSeasonsPartAndTheTitlesName() throws {
    let details = SeasonDetails(cast: [credit(1, "Jess Hong", "Jin Cheng", "Acting", 6)])
    let known = CastMember(name: "Джесс Хонг", localizedName: "Jess Hong", character: "Other",
                           department: "Acting", tmdbPersonId: 1, episodeCount: 14)
    let made = SeasonCompany.make(details, title: .init(members: [known], crew: [], people: []), itemID: 7)
    let first = try XCTUnwrap(made.people.first)
    XCTAssertEqual(first.member.name, "Джесс Хонг")
    XCTAssertEqual(first.member.character, "Jin Cheng")
    XCTAssertEqual(first.member.episodeCount, 6)
  }

  func testCrewFollowsTheCastOncePerPerson() {
    let details = SeasonDetails(cast: [credit(1, "Actor", "Hero", "Acting", 6)],
                                crew: [credit(2, "Maker", "Executive Producer", "Production", 6),
                                       credit(2, "Maker", "Writer", "Writing", 2),
                                       credit(3, "Helmer", "Director", "Directing", 3),
                                       credit(4, "Driver", "Driver", "Crew", 6)])
    let made = SeasonCompany.make(details, title: .init(members: [], crew: [], people: []), itemID: 7)
    XCTAssertEqual(made.people.map(\.member.name), ["Actor", "Helmer", "Maker"])
    XCTAssertEqual(made.people.last?.member.episodeCount, 6)
    XCTAssertEqual(made.crew.count, 4, "the header's page has everyone")
    XCTAssertEqual(Set(made.people.map(\.person.id)).count, 3)
  }

  func testAnAnnouncedSeasonGetsAStandIn() throws {
    let known = try seasons(1...2)
    let item = ExternalTitle(tmdbID: 1, isSeries: true).item(title: "T", originalTitle: nil, year: nil, posterURL: nil)
    let own = SeasonsRailView.seasons(known, including: TitleSeason(item: item, seasonID: known[1].id, number: 2, title: ""))
    XCTAssertEqual(own.seasons.count, 2)
    XCTAssertEqual(own.id, known[1].id)

    let announced = SeasonsRailView.seasons(known, including: TitleSeason(item: item, seasonID: -2_100_000_003,
                                                                          number: 3, title: ""))
    XCTAssertEqual(announced.seasons.map(\.number), [1, 2, 3])
    XCTAssertEqual(announced.id, announced.seasons.last?.id)
    XCTAssertTrue(SeasonsRailView.isGapSeason(announced.id))
  }

  func testTheTitlesModelStaysWhileItsSeasonIsOnTheStack() {
    let item = ExternalTitle(tmdbID: 5, isSeries: true).item(title: "T", originalTitle: nil, year: nil, posterURL: nil)
    let route = Route.titleSeason(TitleSeason(item: item, seasonID: 1, number: 1, title: "Season 1"))
    XCTAssertEqual(MediaItemModelCache.itemIDs(in: [route]), [item.id])
  }
}
#endif
