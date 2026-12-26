//
//  HomeFeedEntryTests.swift
//  PiraticTests
//
//  Home's feed: every part of the app is in it, and it goes on for hundreds of rows
//  (Sasha, 2026-12-25).
//

import XCTest
import SwiftUI
import KinoPubBackend
import PiraticMetadata
@testable import Piratic

@MainActor
final class HomeFeedEntryTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23

  func testHoldsEveryPartOfTheAppNearTheTop() {
    let top = HomeFeedEntry.feed(collections: [], now: now).prefix(34).map(\.id)
    for part in ["themes-0", "calendar", "services", "on-air", "coming-up", "critics-year", "alltime-films",
                 "alltime-series", "streaming", "anime", "reality", "people", "standup", "studios"] {
      XCTAssertTrue(top.contains("feed-\(part)"), part)
    }
  }

  func testEveryServiceHasItsRowOnce() {
    let feed = HomeFeedEntry.feed(collections: [], now: now)
    let services = feed.compactMap { entry -> ServicePage? in
      switch entry.kind {
      case .kinopub: .kinopub
      case .list(let list): list.service
      default: nil
      }
    }
    XCTAssertEqual(services.count, ServicePage.allCases.count)
    XCTAssertEqual(Set(services), Set(ServicePage.allCases))
  }

  func testGoesOnForHundredsOfRowsEachOnce() {
    let feed = HomeFeedEntry.feed(collections: [], now: now)
    XCTAssertGreaterThan(feed.count, 300)
    XCTAssertEqual(Set(feed.map(\.id)).count, feed.count)
  }

  func testIsTheSameAllDayAndAnotherTomorrow() {
    let ids = HomeFeedEntry.feed(collections: [], now: now).map(\.id)
    XCTAssertEqual(ids, HomeFeedEntry.feed(collections: [], now: now.addingTimeInterval(60)).map(\.id))
    XCTAssertNotEqual(ids, HomeFeedEntry.feed(collections: [], now: now.addingTimeInterval(86_400)).map(\.id))
  }

  /// Collections that came late: what was shown stays, a row put off comes again, nothing twice.
  func testLateCollectionsJoinWhatIsStillToCome() throws {
    var entries = HomeFeedEntry.feed(collections: [], now: now)
    entries.insert(entries[2], at: 12)
    let json = Data(#"{"id":"1","title":"Лучшее","count":40,"path":"v1/lists/kinopub/1"}"#.utf8)
    let late = [try JSONDecoder().decode(CatalogTitlesClient.ListEntry.self, from: json)]
    let feed = HomeFeedEntry.feed(collections: late, now: now, isRussian: true)
    let ids = HomeFeedEntry.rejoined(entries, at: 8, with: feed).map(\.id)
    XCTAssertEqual(Array(ids.prefix(8)), Array(entries.prefix(8).map(\.id)))
    XCTAssertEqual(ids[8], entries[2].id)
    XCTAssertEqual(ids.filter { $0 == "feed-collection-v1/lists/kinopub/1" }.count, 1)
    XCTAssertEqual(ids.count, Set(ids).count + 1)
  }

  func testLeavesOutTheListsAlreadyOnThePage() {
    let taken: Set<String> = ["trending/all/week", "movie/top_rated"]
    for case .list(let list) in HomeFeedEntry.feed(collections: [], taken: taken, now: now).map(\.kind) {
      XCTAssertFalse(taken.contains(list.path))
    }
  }

  /// Sasha's examples of 2026-12-26: each is a row of its own, not far down.
  func testHoldsWhatIsNewAndTheStreamingCharts() {
    let top = Set(HomeFeedEntry.feed(collections: [], now: now).prefix(62).map(\.id))
    for row in ["in-cinemas", "today", "returning", "premieres", "digital", "streaming-films", "streaming-series",
                "popular-films", "popular-series", "coming-films", "coming-series", "gems-films", "gems-series", "oscars",
                "netflix-new-series", "disneyplus-new-series", "netflix-films", "hbomax-series", "appletv-series"] {
      XCTAssertTrue(top.contains("feed-\(row)"), row)
    }
  }

  func testNoTwoRowsAreTheSameList() {
    let paths = HomeFeedEntry.feed(collections: [], now: now).compactMap { entry -> String? in
      if case .list(let list) = entry.kind { return list.path }
      return nil
    }
    XCTAssertEqual(Set(paths).count, paths.count)
  }

  /// Under Movies there are films alone, under Series series alone, without the shelves above.
  func testMoviesAndSeriesGoOnWithTheirOwnKind() {
    for (type, other) in [(MediaType.movie, "tv"), (.serial, "movie")] {
      let above = "Home_Guest_TopRated\(type == .movie ? "Movies" : "")".localized
      let feed = HomeFeedEntry.feed(of: type, titles: [above], now: now)
      XCTAssertGreaterThan(feed.count, 120)
      XCTAssertEqual(Set(feed.map(\.id)).count, feed.count)
      XCTAssertTrue(feed.prefix(5).contains { $0.id == "feed-streaming" })
      let lists = feed.compactMap { entry -> HomeCatalog.GuestList? in
        if case .list(let list) = entry.kind { return list }
        return nil
      }
      XCTAssertFalse(lists.contains { $0.path.hasPrefix("\(other)/") || $0.path.hasPrefix("discover/\(other)?") })
      XCTAssertFalse(lists.contains { $0.titleKey.localized == above })
      XCTAssertEqual(Set(lists.map(\.titleKey.localized)).count, lists.count)
    }
  }

  func testEveryTitleIsTranslated() {
    for entry in HomeFeedEntry.feed(collections: [], now: now) {
      switch entry.kind {
      case .list(let list): XCTAssertFalse(list.titleKey.localized.contains("HomeFeed_"), list.titleKey)
      case .capsules(let section, let capsules):
        let key = section.titleKey
        XCTAssertFalse(key.localized.contains("HomeFeed_"), key)
        for capsule in capsules { XCTAssertFalse(capsule.title.contains("HomeFeed_"), capsule.title) }
      default: break
      }
    }
  }

  /// Every theme of the rows is in the vocabulary, once, and every drawing is in the assets.
  func testThemesOfTheRowsAreKnownAndTheirPicturesExist() {
    let ids = HomeFeedEntry.plainThemes
    XCTAssertEqual(Set(ids).count, ids.count)
    for id in ids { XCTAssertNotNil(TitleTagVocabulary.word(id: id), "\(id)") }
    for (id, picture) in HomeFeedEntry.themePictures {
      XCTAssertNotNil(TitleTagVocabulary.word(id: id), picture)
#if canImport(UIKit)
      XCTAssertNotNil(UIImage(named: "genre_color_\(picture)"), picture)
#endif
    }
  }

  /// A row's page holds what the row does and more, each once, all of it named.
  func testASectionWholeHoldsItsRow() {
    for entry in HomeFeedEntry.feed(collections: [], now: now) {
      guard case .capsules(let section, let capsules) = entry.kind else { continue }
      let whole = HomeFeedEntry.whole(section).flatMap(\.capsules)
      XCTAssertGreaterThan(whole.count, 6, section.rawValue)
      XCTAssertEqual(Set(whole.map(\.id)).count, whole.count, section.rawValue)
      XCTAssertTrue(Set(capsules.map(\.id)).isSubset(of: Set(whole.map(\.id))), section.rawValue)
    }
    for section in HomeSection.allCases {
      XCTAssertNotEqual(section.titleKey.localized, section.titleKey)
      XCTAssertEqual(HomeFeedEntry.whole(section).isEmpty, !section.isCapsules, section.rawValue)
      for group in HomeFeedEntry.whole(section) {
        XCTAssertFalse(group.title?.contains("HomeFeed_") ?? false)
        for capsule in group.capsules { XCTAssertFalse(capsule.title.contains("HomeFeed_"), capsule.title) }
      }
    }
  }
}
