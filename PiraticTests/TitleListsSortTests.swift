//
//  TitleListsSortTests.swift
//  PiraticTests
//
//  How the page of the lists a title is in orders them, and how it says when a list changed.
//

import KinoPubBackend
import PiraticMetadata
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import Piratic

final class TitleListsSortTests: XCTestCase {
  private func list(_ id: String, _ title: String, count: Int?, day: Double?) -> CatalogTitlesClient.ListEntry {
    .init(id: id, title: title, subtitle: nil, count: count, poster: nil, path: "v1/lists/\(id)", group: nil,
          updatedAt: day.map { Date(timeIntervalSince1970: $0 * 86_400) })
  }

  private var lists: [CatalogTitlesClient.ListEntry] {
    [list("trakt/1", "Б", count: 10, day: 3), list("trakt/2", "А", count: nil, day: nil),
     list("trakt/3", "В", count: 30, day: 1)]
  }

  private func ids(_ sort: TitleListsSort, descending: Bool) -> [String] {
    sort.sorted(lists, descending: descending).map(\.id)
  }

  /// Every order the app's Sort menus offer has an icon of its own, and the system knows it.
  func testEverySortHasAnIcon() {
    let keys = TitleListsSort.allCases.map(\.titleKey)
      + GuestListItemSort.allCases.map(\.titleKey) + MediaSortOrder.allCases.map(\.titleKey)
      + DownloadsSort.allCases.map(\.titleKey)
      + ["Relevance", "Sort_TmdbRating"]
    for key in keys {
      let symbol = SortMenuIcon.symbol(for: key)
      XCTAssertNotEqual(symbol, SortMenuIcon.symbol(for: ""), key)
#if canImport(UIKit)
      XCTAssertNotNil(UIImage(systemName: symbol), symbol)
#endif
    }
  }

  func testPopularityIsTheWorkersOrder() {
    XCTAssertEqual(ids(.popularity, descending: true), ["trakt/1", "trakt/2", "trakt/3"])
  }

  func testAListWithoutTheValueIsLastEitherWay() {
    XCTAssertEqual(ids(.updated, descending: true), ["trakt/1", "trakt/3", "trakt/2"])
    XCTAssertEqual(ids(.updated, descending: false), ["trakt/3", "trakt/1", "trakt/2"])
    XCTAssertEqual(ids(.count, descending: true), ["trakt/3", "trakt/1", "trakt/2"])
  }

  func testNamesGoFromAToZ() {
    XCTAssertEqual(ids(.title, descending: false), ["trakt/2", "trakt/1", "trakt/3"])
  }

  func testChangeIsSaidInTheAppsLanguage() {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    let ru = Locale(identifier: "ru")
    XCTAssertEqual(CatalogTitlesClient.ListEntry.changed(now.addingTimeInterval(-92 * 86_400), now: now, locale: ru),
                   "3 месяца назад")
    let ahead = CatalogTitlesClient.ListEntry.changed(now.addingTimeInterval(120), now: now, locale: ru)
    XCTAssertFalse(ahead.contains("через"), ahead)
  }
}
