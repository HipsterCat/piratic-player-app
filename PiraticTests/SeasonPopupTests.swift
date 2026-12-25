//
//  SeasonPopupTests.swift
//  PiraticTests
//
//  A season's Info: its people out of TMDB's season credits, and the episodes of a season
//  that is only announced.
//

import KinoPubBackend
import PiraticMetadata
import XCTest
@testable import Piratic

#if !os(tvOS)
@MainActor
final class SeasonPopupTests: XCTestCase {

  private func credit(_ id: Int, _ name: String, _ part: String, _ department: String,
                      _ episodes: Int) -> SeasonDetails.Credit {
    .init(personID: id, name: name, part: part, department: department, episodeCount: episodes, photo: nil)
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

  func testAnAnnouncedSeasonListsItsOwnDatedEpisodes() {
    let official = [EpisodeSchedule(seasonNumber: 3, episodeNumber: 2, name: "Second", airDate: nil),
                    EpisodeSchedule(seasonNumber: 2, episodeNumber: 1, name: "Old", airDate: nil),
                    EpisodeSchedule(seasonNumber: 3, episodeNumber: 1, name: "First", airDate: .now)]
    let lines = SeasonsRailView.announcedLines(official, season: 3)
    XCTAssertEqual(lines.map(\.number), [1, 2])
    XCTAssertEqual(lines.map(\.name), ["First", "Second"])
    XCTAssertNotNil(lines.first?.date)
    XCTAssertFalse(lines.contains { $0.isAvailable })
  }
}
#endif
