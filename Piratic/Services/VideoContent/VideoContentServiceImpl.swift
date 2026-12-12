import Foundation
import KinoPubBackend
import PiraticUI

final class VideoContentServiceImpl: VideoContentService, Sendable {

  private let apiClient: APIClient

  init(apiClient: APIClient) {
    self.apiClient = apiClient
  }

  func fetch(shortcut: MediaShortcut, contentType: MediaType, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ShortcutItemsRequest(shortcut: shortcut, contentType: contentType, page: page, perPage: perPage)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: PaginatedData<MediaItem>.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func fetch(shortcut: MediaShortcut, filter: LibraryFilter, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ShortcutItemsRequest(shortcut: shortcut, filter: filter, page: page, perPage: perPage)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: PaginatedData<MediaItem>.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func search(query: String?, filter: LibraryFilter?, sort: MediaSortOrder?,
              field: SearchItemsRequest.Field?,
              page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = SearchItemsRequest(query: query, filter: filter, sort: sort, field: field,
                                     page: page, perPage: perPage)
    var response = try await apiClient.performRequest(with: request,
                                                      decodingType: PaginatedData<MediaItem>.self)
    if let filter, filter.hasClientSideFacets {
      response.items = response.items.filter { filter.clientSideMatches($0) }
    }
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func autocomplete(query: String) async throws -> [SearchAutocompleteEntry] {
    try await SearchAutocomplete.fetch(query)
  }

  func fetchDetails(for id: String, excludeLinks: Bool) async throws -> SingleItemData<MediaItem> {
    if let status = DebugLaunch.failDetails(for: id) {
      throw APIClientError.httpStatus(status, data: nil)
    }
    return try await TitleDetailRequests.shared.fetch(id: id, excludeLinks: excludeLinks, client: apiClient)
  }

  func fetchMediaLinks(mediaId: Int) async throws -> MediaLinks {
    let request = MediaLinksRequest(mediaId: mediaId)
    return try await apiClient.performRequest(with: request, decodingType: MediaLinks.self)
  }

  func fetchSimilar(for id: String) async throws -> ArrayData<MediaItem> {
    let request = SimilarItemsRequest(id: id)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<MediaItem>.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func fetchBookmarks() async throws -> ArrayData<Bookmark> {
    let request = BookmarksRequest()
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<Bookmark>.self)
    return response
  }
  
  func fetchBookmarkItems(id: String, page: Int?, perPage: Int?) async throws -> BookmarkFolderItemsData {
    let request = BookmarkItemsRequest(id: id, page: page, perPage: perPage)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: BookmarkFolderItemsData.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func fetchWatchingMovies() async throws -> ArrayData<WatchingItem> {
    let request = WatchingMoviesRequest()
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<WatchingItem>.self)
    return response
  }

  func fetchWatchingSerials(subscribedOnly: Bool) async throws -> ArrayData<WatchingItem> {
    let request = WatchingSerialsRequest(subscribedOnly: subscribedOnly)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<WatchingItem>.self)
    return response
  }

  func fetchHistory(page: Int?, perPage: Int = 20) async throws -> HistoryData {
    let request = HistoryRequest(page: page, perPage: perPage)
    return try await apiClient.performRequest(with: request,
                                              decodingType: HistoryData.self)
  }

  func fetchItems(filter: LibraryFilter, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ItemsRequest(filter: filter, page: page, perPage: perPage)
    var response = try await apiClient.performRequest(
      with: request,
      decodingType: PaginatedData<MediaItem>.self
    )
    // Rating / quality / AC3 query params are silently ignored by /v1/items — filter locally.
    if filter.hasClientSideFacets {
      response.items = response.items.filter { filter.clientSideMatches($0) }
    }
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func fetchGenres(for type: MediaType?) async throws -> ArrayData<MediaGenre> {
    let request = GenresRequest(contentType: type)
    return try await apiClient.performRequest(with: request,
                                              decodingType: ArrayData<MediaGenre>.self)
  }

  func fetchCountries() async throws -> ArrayData<Country> {
    let request = CountriesRequest()
    return try await apiClient.performRequest(with: request,
                                              decodingType: ArrayData<Country>.self)
  }

  func fetchItemFolders(itemId: Int) async throws -> ArrayData<Bookmark> {
    let request = ItemFoldersRequest(itemId: itemId)
    let response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<Bookmark>.self)
    return response
  }

  func toggleBookmark(itemId: Int, folderId: Int) async throws {
    let request = ToggleBookmarkRequest(itemId: itemId, folderId: folderId)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await TitleDetailRequests.shared.forget(itemId)
  }

  func fetchTVChannels() async throws -> [TVChannel] {
    let request = TVChannelsRequest()
    let response = try await apiClient.performRequest(
      with: request,
      decodingType: TVChannelsData.self
    )
    return response.channels
  }

}

/// One short-lived request per API client and exact item query, shared by every caller
/// of fetchDetails. A link-free series cannot satisfy a request for playable files.
/// Personal responses live only in memory. Mutations detach the old read so an open
/// page can finish loading, while an account change also rejects its result.
@MainActor
final class TitleDetailRequests {
  static var shared: TitleDetailRequests { WatchingListCache.shared.titleDetails }

  private struct Key: Hashable {
    let client: ObjectIdentifier
    let id: String
    let excludeLinks: Bool
  }

  private final class Request {
    var expires: ContinuousClock.Instant?
    let client: APIClient // Keep its identity alive for as long as the key is stored.
    let task: Task<SingleItemData<MediaItem>, Error>

    init(client: APIClient, id: String, excludeLinks: Bool) {
      self.client = client
      task = Task {
        try Task.checkCancellation()
        return try await client.performRequest(
          with: ItemDetailsRequest(id: id, excludeLinks: excludeLinks),
          decodingType: SingleItemData<MediaItem>.self
        )
      }
    }
  }

  private var requests: [Key: Request] = [:]
  private var session = 0

  func fetch(id: String, excludeLinks: Bool, client: APIClient) async throws -> SingleItemData<MediaItem> {
    try Task.checkCancellation()
    let key = Key(client: ObjectIdentifier(client), id: id, excludeLinks: excludeLinks)
    let started = session
    if let expires = requests[key]?.expires, expires <= .now { requests[key] = nil }
    let existing = requests[key]
    let request = existing ?? Request(client: client, id: id, excludeLinks: excludeLinks)
    requests[key] = request
    let result = await request.task.result
    guard session == started else { throw CancellationError() }
    if existing == nil, case .success = result {
      let deadline = ContinuousClock.now + .seconds(15)
      request.expires = deadline
      Task { [weak self, weak request] in
        try? await Task.sleep(until: deadline, clock: .continuous)
        if let request, self?.requests[key] === request { self?.requests[key] = nil }
      }
    } else if case .failure = result, requests[key] === request {
      requests[key] = nil
    }
    try Task.checkCancellation()
    return try result.get()
  }

  func forget(_ id: Int) {
    let value = String(id)
    requests = requests.filter { $0.key.id != value }
  }

  func invalidate() {
    requests.removeAll()
  }

  func clearSession() {
    session += 1
    for request in requests.values { request.task.cancel() }
    invalidate()
  }
}
