import XCTest
@testable import KinoPubBackend

/// The rows of a series' checkmark menu.
final class WatchedMarkTests: XCTestCase {
  /// `seasons`: episodes in each. `watched` and `started` are «season·100 + number».
  private func item(_ seasons: [Int], watched: Set<Int> = [], started: Int? = nil,
                    notOut: Set<Int> = []) -> MediaItem {
    var item = MediaItem.mock(id: 87940)
    item.seasons = seasons.enumerated().map { index, count in
      let number = index + 1
      let episodes = (1...count).map { n -> Episode in
        let id = number * 100 + n
        return Episode(id: id, title: "", thumbnail: "", duration: notOut.contains(id) ? 0 : 3_000, tracks: 1,
                       number: n, ac3: 0, audios: [], watched: watched.contains(id) ? 1 : 0,
                       watching: EpisodeWatching(status: 0, time: started == id ? 1_200 : 0),
                       subtitles: [], files: [])
      }
      return Season(id: number, title: "", number: number, watching: SeasonWatching(status: 0), episodes: episodes)
    }
    return item
  }

  private func rows(_ seasons: [Int], watched: Set<Int> = [], started: Int? = nil,
                    notOut: Set<Int> = []) -> [String] {
    item(seasons, watched: watched, started: started, notOut: notOut).watchedMarks.map {
      switch $0 {
      case .episode(let number): "\(number)"
      case .episodes(let range): "\(range.lowerBound)-\(range.upperBound)"
      case .season(let season): "season \(season.number)"
      case .all(let count): "all \(count)"
      }
    }
  }

  func testOneSeasonNeverNamesIt() {
    XCTAssertEqual(rows([3]), ["1", "all 3"])
    XCTAssertEqual(rows([1]), ["1"])
  }

  func testOpenedInTheMiddleWithNothingMarked() {
    XCTAssertEqual(rows([20], started: 114), ["14", "1-14", "all 20"])
    XCTAssertEqual(rows([20, 10], started: 114), ["14", "1-14", "season 1", "all 30"])
    XCTAssertEqual(rows([20, 10], started: 205), ["5", "1-5", "season 2", "all 30"])
  }

  func testNoTwoRowsMarkTheSame() {
    XCTAssertEqual(rows([14], started: 114), ["14", "all 14"], "1–14 is all of them")
    XCTAssertEqual(rows([14, 2], started: 114), ["14", "season 1", "all 16"])
    XCTAssertEqual(rows([3], watched: [101, 102]), ["3"], "only the last is left")
    XCTAssertEqual(rows([2, 3], watched: [101, 102]), ["1", "season 2"], "season 2 is all that is left")
  }

  func testRangeStartsAtTheFirstUnwatched() {
    XCTAssertEqual(rows([20], watched: [101, 102], started: 114), ["14", "3-14", "all 20"])
    XCTAssertEqual(rows([20], watched: Set(101...113)), ["14", "all 20"])
  }

  func testEpisodesNotOutDoNotCount() {
    XCTAssertEqual(rows([10], notOut: Set(104...110)), ["1", "all 3"])
  }

  /// «…» and its «Все серии до», which takes the earlier seasons too.
  func testMenuOffersOnlyWhatMarksSomethingElse() {
    func wider(_ seasons: [Int], watched: Set<Int> = [], started: Int? = nil) -> WiderWatchedMarks {
      item(seasons, watched: watched, started: started).widerWatchedMarks
    }
    XCTAssertEqual(wider([9]), .init(series: true), "one season, its first episode")
    XCTAssertEqual(wider([9], started: 105), .init(upToHere: true, series: true))
    XCTAssertEqual(wider([9], started: 109), .init(series: true), "up to the last is all of them")
    XCTAssertEqual(wider([9], watched: Set(101...104)), .init(series: true), "nothing unwatched before it")
    XCTAssertTrue(wider([1]).isEmpty)
    XCTAssertTrue(wider([9], watched: Set(101...108)).isEmpty, "only the last is left")
    XCTAssertEqual(wider([9, 9]), .init(season: true, series: true))
    XCTAssertEqual(wider([9, 9], started: 201), .init(upToHere: true, season: true, series: true),
                   "the whole first season and this one")
    XCTAssertEqual(wider([9, 9], started: 209), .init(season: true, series: true))
    XCTAssertEqual(wider([9, 9], watched: Set(101...109)), .init(season: true), "season 2 is all that is left")
  }
}
