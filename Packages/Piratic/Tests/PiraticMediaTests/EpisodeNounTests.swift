import XCTest
@testable import PiraticMedia

/// A TV show's episodes are «выпуски» (Sasha, 2027-01-01).
final class EpisodeNounTests: XCTestCase {

  func testCountsAgreeInRussian() {
    let words = [1: "1 выпуск", 2: "2 выпуска", 4: "4 выпуска", 5: "5 выпусков", 11: "11 выпусков",
                 14: "14 выпусков", 21: "21 выпуск", 22: "22 выпуска", 111: "111 выпусков"]
    for (count, text) in words {
      XCTAssertEqual(EpisodesLeftText(count, noun: .issue)?.formatted(language: .ru), text)
      XCTAssertEqual(UnwatchedEpisodesCountText(count, noun: .issue).formatted(language: .ru), text)
    }
    XCTAssertEqual(EpisodesLeftText(5, noun: .issue)?.formatted(language: .en), "5 episodes")
  }

  func testNewOnesAgreeInRussian() {
    let words = [1: "новый выпуск", 2: "2 новых выпуска", 5: "5 новых выпусков",
                 11: "11 новых выпусков", 21: "21 новый выпуск"]
    for (count, text) in words {
      XCTAssertEqual(NewEpisodesCountText(count, noun: .issue)?.formatted(language: .ru), text)
    }
  }

  func testAnEpisodeIsNamedByItsShow() {
    let issue = EpisodeText(season: 2, number: 10, noun: .issue)
    XCTAssertEqual(issue.text(for: .heroAction, language: .ru), "2 сезон, 10 выпуск")
    XCTAssertEqual(issue.listItem(language: .ru), "10 выпуск")
    XCTAssertEqual(issue.listItem(language: .en), "Episode 10")
    XCTAssertEqual(EpisodeText(season: 2, number: 10).text(for: .heroAction, language: .ru), "2 сезон, 10 серия")
  }

  func testGenresTellAShowFromASeries() {
    func noun(_ ids: String...) -> EpisodeNoun { .of(genres: ids.compactMap(GenreVocabulary.genre(id:))) }
    XCTAssertEqual(noun("tv-show", "documentary"), .issue)
    XCTAssertEqual(noun("talk", "comedy"), .issue)
    XCTAssertEqual(noun("reality"), .issue)
    XCTAssertEqual(noun("news"), .issue)
    XCTAssertEqual(noun("comedy"), .episode)
    XCTAssertEqual(noun("reality", "drama"), .episode)
    XCTAssertEqual(noun("documentary", "reality"), .episode)
    XCTAssertEqual(noun(), .episode)
  }

  func testShowsAreKeptBetweenLaunches() throws {
    let suite = "EpisodeNounTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let shows = ShowTitles(defaults: defaults)
    XCTAssertFalse(shows.contains(7))
    shows.insert(7)
    XCTAssertTrue(shows.contains(7))
    shows.save()
    XCTAssertTrue(ShowTitles(defaults: defaults).contains(7))
  }
}
