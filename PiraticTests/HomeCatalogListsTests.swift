//
//  HomeCatalogListsTests.swift
//  PiraticTests
//
//  Which lists Home and the kind pages draw from: a kind's hero is what is out now, not
//  kino.pub's all-time list (Sasha, 2026-12-22: «сверху баннер со старьем… на аниме»).
//

import XCTest
import KinoPubBackend
import PiraticUI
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

  func testBannerPutsWhatBeganLatelyFirst() {
    XCTAssertEqual(HomeCatalog.newestFirst([2017, 2026, 2022, 2025], year: { $0 }, now: now), [2026, 2025, 2017, 2022])
  }

  func testHiddenRowsKeepTheirPlacesWhenShownOnesMove() {
    XCTAssertEqual(SectionOrder.merged(["a", "b", "c", "d"], shown: ["d", "a", "c"]), ["d", "b", "a", "c"])
  }

  // MARK: - Lists of the other services (`ServiceLists.swift`)

  func testEveryPagesListsHaveTheirOwnIdsAndNames() {
    for page in ServiceListStore.Page.allCases {
      let items = page.items
      XCTAssertFalse(items.isEmpty, page.rawValue)
      XCTAssertEqual(Set(items.map(\.id)).count, items.count, page.rawValue)
      for item in items { XCTAssertFalse(item.title.contains("_"), "\(item.id): \(item.title)") }
    }
  }

  func testAnimeListsAreMyAnimeLists() {
    let lists = HomeCatalog.guestLists(contentType: nil, kind: .anime, now: now)
    XCTAssertEqual(lists.first?.path, "v1/lists/mal/season")
    XCTAssertEqual(lists.first?.source, "MyAnimeList")
    XCTAssertEqual(lists.filter(\.coming).map(\.path), ["v1/lists/mal/upcoming"])
  }

  func testGenreShelvesAreOfTheLastYears() {
    let lists = HomeCatalog.guestLists(contentType: .movie, kind: nil, now: now)
    for list in lists where list.path.contains("with_genres=") {
      XCTAssertTrue(list.path.contains("primary_release_date.gte=2023-12-"), list.path)
    }
  }

  func testStreamingServicesListOnlyWhatTheyHave() {
    let services = Dictionary(uniqueKeysWithValues: StreamingService.all.map { ($0.id, $0) })
    XCTAssertEqual(services.count, StreamingService.all.count)
    XCTAssertTrue(services["netflix"]?.path(for: .serial)?.contains("with_networks=213&") == true)
    XCTAssertTrue(services["netflix"]?.path(for: .movie)?.contains("with_watch_providers=8&") == true)
    XCTAssertTrue(services["crunchyroll"]?.path(for: .serial)?.contains("with_watch_providers=283&") == true)
    XCTAssertNil(services["start"]?.path(for: .movie))
    XCTAssertNil(services["mubi"]?.path(for: .serial))
    XCTAssertNil(services["netflix"]?.path(for: nil))
  }

  func testViewersOrderAndTicksAreKept() throws {
    let suite = "HomeCatalogListsTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ServiceListStore(defaults: defaults)
    let ids = store.ordered(.anime).map(\.id)
    store.move(ids[2], by: -1, on: .anime)
    store.setVisible(false, id: ids[0], on: .anime)

    let again = ServiceListStore(defaults: defaults)
    XCTAssertEqual(Array(again.ordered(.anime).map(\.id).prefix(3)), [ids[0], ids[2], ids[1]])
    XCTAssertEqual(again.visible(ids, on: .anime, id: { $0 }).first, ids[2])
    // A list an update adds is shown at the end, not lost.
    XCTAssertEqual(again.visible(ids + ["new"], on: .anime, id: { $0 }).last, "new")

    again.resetToDefaults()
    XCTAssertEqual(ServiceListStore(defaults: defaults).ordered(.anime).map(\.id), ids)
  }

  /// A row's «›» page starts as the row does and still holds the titles the hero took
  /// (Sasha, 2026-12-23).
  func testRowPageStartsWithTheRowAndKeepsTheHeroTitles() {
    let all = (1...5).map { MediaCard(id: $0, posterURL: "", title: "\($0)") }
    let row = HomeCatalog.guestRowsUnderHero([MediaRow(id: "row", title: "", cards: all)], hero: Array(all.prefix(2)))
    XCTAssertEqual(HomeCatalog.guestSeedCards(shown: row[0].cards, all: all).map(\.id), [3, 4, 5, 1, 2])
    XCTAssertEqual(HomeCatalog.guestSeedCards(shown: [], all: all).map(\.id), [1, 2, 3, 4, 5])
  }

  func testGuestRowsOpenAsRows() {
    XCTAssertNotEqual(Route.tmdbList(path: "tv/popular", title: "", coming: false, fromRow: true),
                      Route.tmdbList(path: "tv/popular", title: "", coming: false))
  }
}
