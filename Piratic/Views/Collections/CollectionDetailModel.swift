//
//  CollectionDetailModel.swift
//  Piratic
//

import Combine
import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging

/// One collection's full item grid — `/v1/collections/view` returns everything in
/// one response, so there is no pagination to drive here (unlike the paginated
/// catalog / search grids).
///
/// The endpoint takes no parameters. The page does not invent a local filter for
/// genre, year, or rating: the only control is sort, which reorders the list the
/// response already held. Default sort is year descending (`sort=year` / `-year`
/// on listings that accept it; here it is applied on the device).
@MainActor
class CollectionDetailModel: ObservableObject {

  @Published public private(set) var collection: Collection
  @Published public private(set) var title: String
  /// The collection's items as fetched — the curator's order.
  @Published public private(set) var allItems: [MediaItem] = []
  /// What the grid shows: `allItems` after the sort control and «Скрыть аниме».
  @Published public var items: [MediaItem] = []
  @Published public private(set) var isLoading: Bool = true
  @Published public private(set) var loadFailed: Bool = false
  @Published public private(set) var loadError: Error?

  /// The header's: the curator's first title's, known at once where a card of the collection has
  /// been drawn. It stays as the order changes.
  @Published public private(set) var pictureURL: URL?

  /// The order a collection opens in until another is picked on its page: year, newest
  /// first. The pick is kept per collection (`CollectionOrders`), and every shelf of the
  /// collection shows that order, so its first cards are the page's first cards.
  nonisolated static let defaultFilter = LibraryFilter(sort: .year)

  /// Sort only: the collection's kept order; other fields stay at their defaults.
  @Published public private(set) var filter: LibraryFilter

  private let collectionID: Int
  private let collectionsService: CollectionsService
  private let errorHandler: ErrorHandler
  private let previews: CollectionPreviewStore
  /// `updated` as the list that opened the page has it: what its shelf checks against.
  private let listedUpdate: Int?

  private var lateNames: AnyCancellable?
  private var animeChoice: AnyCancellable?

  init(collection: Collection, collectionsService: CollectionsService, errorHandler: ErrorHandler,
       previews: CollectionPreviewStore? = nil) {
    let previews = previews ?? .shared
    self.previews = previews
    self.filter = previews.orders.filter(for: collection.id)
    self.listedUpdate = collection.updated
    self.collectionID = collection.id
    self.collection = collection
    self.title = collection.displayTitle
    self.collectionsService = collectionsService
    self.errorHandler = errorHandler
    pictureURL = (previews.cached(collection)?.covers.first).flatMap { CollectionSource.picture(itemID: $0.itemID) }
    lateNames = WorkerTitles.followLateNames(in: self, \.allItems) { $0.applySort() }
    animeChoice = NotificationCenter.default.publisher(for: AnimeVisibility.didChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.applySort() }
  }

  func fetch() async {
    isLoading = allItems.isEmpty
    do {
      let (fetched, items) = try await collectionsService.fetchCollection(id: collectionID)
      collection = fetched
      title = fetched.displayTitle
      allItems = items
      applySort()
      if pictureURL == nil, let first = items.first {
        pictureURL = CollectionSource.picture(itemID: first.id, imdb: first.imdb)
      }
      loadFailed = false
      loadError = nil
    } catch {
      // Left with the page: still loading, and asked again when it is back.
      guard !error.isCancellation else { return }
      Logger.app.debug("fetch collection \(self.collectionID) error: \(error)")
      if self.allItems.isEmpty {
        loadFailed = true
        loadError = error
      } else {
        errorHandler.setError(error)
      }
    }
    isLoading = false
  }

  // MARK: - FilterBarDriver

  /// Honors sort and ignores every other pick. The collection endpoint cannot
  /// filter, and applying the search row on the device was a second filter system.
  func update(_ transform: (inout LibraryFilter) -> Void) {
    var updated = filter
    transform(&updated)
    guard updated.sort != filter.sort || updated.sortDescending != filter.sortDescending else { return }
    filter.sort = updated.sort
    filter.sortDescending = updated.sortDescending
    applySort()
  }

  func clearFilters() {
    let initial = Self.defaultFilter
    guard filter.sort != initial.sort || filter.sortDescending != initial.sortDescending else { return }
    filter.sort = initial.sort
    filter.sortDescending = initial.sortDescending
    applySort()
  }

  /// Reorders the fetched list, and hands it to the collection's shelves in that order.
  private func applySort() {
    let sorted = filter.sortingLocally(allItems)
    // A collection that is mostly anime is opened for it.
    let hidesAnime = AnimeVisibility.isHidden && !AnimeVisibility.isAboutAnime(allItems)
    items = hidesAnime ? sorted.filter { !AnimeVisibility.isAnime($0) } : sorted
    previews.orders.set(filter, for: collectionID)
    guard !allItems.isEmpty else { return }
    previews.keep(allItems, of: collectionID, updated: listedUpdate ?? collection.updated)
  }
}

extension CollectionDetailModel: FilterBarDriver {
  var genres: [MediaGenre] { [] }
  var countries: [Country] { [] }
}
