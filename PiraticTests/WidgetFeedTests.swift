//
//  WidgetFeedTests.swift
//  PiraticTests
//

#if !os(tvOS)
import XCTest
@testable import Piratic

final class WidgetFeedTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_800_000)

  private func series(_ id: Int, left: Int, newest: Date?, coming: [Date] = []) -> WidgetFeed.Series {
    .init(itemID: id, title: "\(id)", poster: nil, left: left, newest: newest, coming: coming,
          link: TopShelfLink.title(id).url)
  }

  func testAComingEpisodeBringsItsSeriesInAndUpOnlyOnceItIsOut() {
    let out = now.addingTimeInterval(3_600)
    let feed = WidgetFeed(newEpisodes: [series(1, left: 2, newest: now.addingTimeInterval(-60)),
                                        series(2, left: 0, newest: nil, coming: [out]),
                                        series(3, left: 1, newest: nil)])
    XCTAssertEqual(feed.series(at: now).map(\.itemID), [1, 3])
    XCTAssertEqual(feed.series(at: out).map(\.itemID), [2, 1, 3])
    XCTAssertEqual(feed.newEpisodes[1].left(at: out), 1)
    XCTAssertEqual(feed.changes(after: now).first, out)
    XCTAssertEqual(feed.changes(after: now).count, 2, "the episode and the midnight")
  }

  func testTheFeedComesBackAsItWasWritten() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertNil(WidgetFeed.load(from: folder))
    let feed = WidgetFeed(language: "ru",
                          continueWatching: [.init(itemID: 7, title: "Орбита", detail: "2 сезон, 3 серия", picture: nil,
                                                   progress: 0.5, link: TopShelfLink.play(7).url)],
                          newEpisodes: [series(1, left: 2, newest: now)])
    XCTAssertTrue(feed.save(to: folder))
    XCTAssertEqual(WidgetFeed.load(from: folder), feed)
    XCTAssertFalse(feed.save(to: nil), "no App Group, nothing written")
  }
}
#endif
