//
//  CollectionsServiceImpl.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMetadata

final class CollectionsServiceImpl: CollectionsService, Sendable {

  private let apiClient: APIClient
  private let catalogTitles: CatalogTitlesClient?

  init(apiClient: APIClient, catalogTitles: CatalogTitlesClient? = nil) {
    self.apiClient = apiClient
    self.catalogTitles = catalogTitles
  }

  func fetchCollections(page: Int?, sort: String?, perpage: Int?) async throws -> CollectionsData {
    let request = CollectionsRequest(page: page, perpage: perpage, sort: sort)
    return try await apiClient.sharedRead(request, as: CollectionsData.self)
  }

  /// 🔎 Captured from the PWA on `api2/v1.1`; this asks our own `/v1` for the same
  /// path. If that host does not have it the call throws and the detail page simply
  /// shows no collection shelves — the log line is what tells us which it was.
  func fetchCollections(forItem id: Int) async throws -> [Collection] {
    let request = ItemCollectionsRequest(itemId: id)
    // The captured payload answers `items`, the listing answers `collections`, and
    // `CollectionsData` already accepts either.
    let response = try await apiClient.sharedRead(request, as: CollectionsData.self)
    return response.collections
  }

  func fetchCollection(id: Int) async throws -> (Collection, [MediaItem]) {
    let request = CollectionViewRequest(id: id)
    let response = try await apiClient.sharedRead(request, as: CollectionItemsData.self)
    let collection = response.collection ?? Collection.mock(id: id)
    return (collection, await WorkerTitles.overlay(response.items, client: catalogTitles))
  }
}
