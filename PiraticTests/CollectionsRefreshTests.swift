//
//  CollectionsRefreshTests.swift
//  PiraticTests
//
//  Refreshing «Подборки» keeps the cards on screen, and a dropped load is never an error.
//

import KinoPubBackend
import XCTest
@testable import Piratic

@MainActor
final class CollectionsRefreshTests: XCTestCase {
  private final class Service: CollectionsService, @unchecked Sendable {
    /// Every request in turn; a test sets what it answers.
    var pages: [[Int]] = [[1, 2], [3, 4]]
    var failure: Error?
    /// Runs while the request is in flight.
    var onRequest: (@MainActor (Int) -> Void)?

    func fetchCollections(page: Int?, sort: String?, perpage: Int?) async throws -> CollectionsData {
      let number = page ?? 1
      await onRequest?(number)
      if let failure { throw failure }
      return CollectionsData(collections: pages[number - 1].map { Collection.mock(id: $0) },
                             pagination: Pagination(total: pages.count, current: number, perpage: 2))
    }
    func fetchCollection(id: Int) async throws -> (Collection, [MediaItem]) { (.mock(id: id), []) }
    func fetchCollections(forItem id: Int) async throws -> [Collection] { [] }
  }

  private let service = Service()
  private let errorHandler = ErrorHandler()

  private func makeModel() -> CollectionsModel {
    let auth = AuthState(authService: AuthorizationServiceMock(), accessTokenService: AccessTokenServiceMock())
    auth.userState = .authorized
    return CollectionsModel(collectionsService: service, authState: auth, errorHandler: errorHandler)
  }

  func testCancelledRefreshKeepsTheCardsAndSaysNothing() async {
    let model = makeModel()
    await model.fetch()
    for error in [CancellationError(), URLError(.cancelled),
                  APIClientError.networkError(URLError(.cancelled))] as [Error] {
      service.failure = error
      await model.refresh()
      XCTAssertEqual(model.collections.map(\.id), [1, 2])
      XCTAssertFalse(model.loadFailed)
      XCTAssertFalse(errorHandler.state.showError)
      XCTAssertTrue(model.hasMorePages, "paging goes on from where it was")
    }
  }

  func testCancelledFirstLoadIsNotAFailureAndLoadsNextTime() async {
    let model = makeModel()
    service.failure = CancellationError()
    await model.fetch()
    XCTAssertFalse(model.loadFailed)
    XCTAssertFalse(model.isLoaded)
    service.failure = nil
    await model.fetch()
    XCTAssertEqual(model.collections.map(\.id), [1, 2])
  }

  func testFailedRefreshKeepsTheCardsAndShowsTheToast() async {
    let model = makeModel()
    await model.fetch()
    service.failure = URLError(.notConnectedToInternet)
    await model.refresh()
    XCTAssertEqual(model.collections.map(\.id), [1, 2])
    XCTAssertFalse(model.loadFailed)
    XCTAssertTrue(errorHandler.state.showError)
  }

  func testGroupedRefreshNeverShrinksTheListAndDropsWhatIsGone() async {
    let model = makeModel()
    await model.setGroupsByCategory(true)
    XCTAssertEqual(model.collections.map(\.id), [1, 2, 3, 4])
    service.pages = [[5, 1], [2, 4]]
    var shown: [[Int]] = []
    service.onRequest = { _ in shown.append(model.collections.map(\.id)) }
    await model.refresh()
    XCTAssertEqual(shown, [[1, 2, 3, 4], [5, 1, 2, 3, 4]])
    XCTAssertEqual(model.collections.map(\.id), [5, 1, 2, 4])
  }

  func testRefreshWhileTheRestLoadsFinishesTheWholeList() async {
    let model = makeModel()
    var refresh: Task<Void, Never>?
    service.onRequest = { page in
      if page == 2, refresh == nil { refresh = Task { await model.refresh() } }
    }
    await model.setGroupsByCategory(true)
    await refresh?.value
    XCTAssertNotNil(refresh)
    XCTAssertEqual(model.collections.map(\.id), [1, 2, 3, 4])
    XCTAssertFalse(model.loadFailed)
    XCTAssertFalse(errorHandler.state.showError)
  }
}
