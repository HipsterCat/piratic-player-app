//
//  CollectionOrdersTests.swift
//  PiraticTests
//
//  A collection's shelf shows the titles in the order of the collection's page.
//

import KinoPubBackend
import XCTest
@testable import Piratic

@MainActor
final class CollectionOrdersTests: XCTestCase {
  private struct Service: CollectionsService {
    func fetchCollections(page: Int?, sort: String?, perpage: Int?) async throws -> CollectionsData {
      .mock(data: [])
    }
    func fetchCollection(id: Int) async throws -> (Collection, [MediaItem]) {
      // The curator's order: neither by year nor by name.
      (.mock(id: id), [film(1, 1983, "Б"), film(2, 2026, "В"), film(3, 1996, "А")])
    }
    func fetchCollections(forItem id: Int) async throws -> [Collection] { [] }

    private func film(_ id: Int, _ year: Int, _ title: String) -> MediaItem {
      MediaItem(id: id, type: "movie", subtype: "", title: title, year: year, cast: "", director: "",
                genres: [], countries: [], voice: nil, duration: Duration(average: 0, total: 0),
                langs: 0, quality: 0, plot: "", imdb: nil, imdbRating: nil, imdbVotes: nil,
                kinopoisk: nil, kinopoiskRating: nil, kinopoiskVotes: nil, rating: 0, ratingVotes: 0,
                ratingPercentage: 0, views: 0, comments: 0,
                posters: Posters(small: "", medium: "", big: "", wide: ""), trailer: nil,
                finished: true, advert: false, poorQuality: false, createdAt: 0, updatedAt: 0,
                inWatchlist: nil, subscribed: nil, ac3: nil, bookmarks: nil, seasons: nil, videos: nil)
    }
  }

  private let suite = "CollectionOrdersTests"
  private let collection = Collection.mock(id: 7)

  override func tearDown() async throws {
    UserDefaults.standard.removePersistentDomain(forName: suite)
  }

  private func makeStore() throws -> CollectionPreviewStore {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    return CollectionPreviewStore(fileURL: nil, orders: CollectionOrders(defaults: defaults))
  }

  private func makePage(_ store: CollectionPreviewStore) -> CollectionDetailModel {
    CollectionDetailModel(collection: collection, collectionsService: Service(),
                          errorHandler: ErrorHandler(), previews: store)
  }

  func testShelfOpensNewestFirstAndTheFanKeepsTheCuratorsOrder() async throws {
    let preview = await (try makeStore()).preview(for: collection, service: Service())
    XCTAssertEqual(preview?.cards.map(\.id), [2, 3, 1])
    XCTAssertEqual(preview?.covers.map(\.id), [1, 2, 3])
  }

  func testAnOrderPickedOnThePageReachesTheShelfAndIsKept() async throws {
    let store = try makeStore()
    _ = await store.preview(for: collection, service: Service())
    let page = makePage(store)
    await page.fetch()
    XCTAssertEqual(page.items.map(\.id), [2, 3, 1])

    var told: [Int] = []
    let listening = store.changed.sink { told.append($0) }
    defer { listening.cancel() }
    page.update {
      $0.sort = .title
      $0.sortDescending = false
    }
    XCTAssertEqual(page.items.map(\.id), [3, 1, 2])
    XCTAssertEqual(store.cached(collection)?.cards.map(\.id), [3, 1, 2])
    XCTAssertEqual(told, [7])

    // The next launch: the page and the shelf open in the picked order.
    let relaunched = try makeStore()
    XCTAssertEqual(makePage(relaunched).filter.sort, .title)
    XCTAssertFalse(makePage(relaunched).filter.sortDescending)
    let shelf = await relaunched.preview(for: collection, service: Service())
    XCTAssertEqual(shelf?.cards.map(\.id), [3, 1, 2])
  }
}
