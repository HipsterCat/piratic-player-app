//
//  HomeCatalogListsTests.swift
//  PiraticTests
//
//  Which lists Home and the kind pages draw from: a kind's hero is what is out now, not
//  kino.pub's all-time list (Sasha, 2026-12-22: «сверху баннер со старьем… на аниме»).
//

import XCTest
import KinoPubBackend
@testable import Piratic

@MainActor
final class HomeCatalogListsTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)  // 2026-12-23

  func testKindHeroNeverSendsThePeriodKinopubIgnores() {
    for source in HomeCatalog.HeroSource.allCases {
      guard let kind = source.kind else { continue }
      XCTAssertNil(source.filter.period, source.rawValue)
      XCTAssertNotNil(source.filter.createdWithinDays, source.rawValue)
      XCTAssertEqual(source.filter.kinds, [kind])
    }
  }

  func testAnimeHeroLeadsWithTheSeason() {
    let lists = HomeCatalog.currentLists(.anime, now: now)
    XCTAssertEqual(lists.first, "v1/lists/mal/season")
    XCTAssertTrue(lists.last?.contains("primary_release_date.gte=2025-12-") == true)
  }

  func testEveryKindHeroListIsBoundedByDates() {
    for kind in [CatalogKind.cartoons, .documentaries, .tvShows] {
      let lists = HomeCatalog.currentLists(kind, now: now)
      XCTAssertFalse(lists.isEmpty)
      for list in lists { XCTAssertTrue(list.contains("date.gte=") && list.contains("date.lte="), list) }
    }
  }

  func testListsAreTakenInTurnsEachIdOnce() {
    XCTAssertEqual(HomeCatalog.inTurns([[1, 2, 3], [2, 4]]), [1, 2, 4, 3])
    XCTAssertEqual(HomeCatalog.inTurns([]), [])
  }
}
