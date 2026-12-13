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
    let response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func fetch(shortcut: MediaShortcut, filter: LibraryFilter, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ShortcutItemsRequest(shortcut: shortcut, filter: filter, page: page, perPage: perPage)
    let response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func search(query: String?, filter: LibraryFilter?, sort: MediaSortOrder?,
              field: SearchItemsRequest.Field?,
              page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = SearchItemsRequest(query: query, filter: filter, sort: sort, field: field,
                                     page: page, perPage: perPage)
    var response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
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
    let request = ItemDetailsRequest(id: id, excludeLinks: excludeLinks)
    return try await apiClient.sharedRead(request, as: SingleItemData<MediaItem>.self, titleID: id)
  }

  func fetchMediaLinks(mediaId: Int) async throws -> MediaLinks {
    let request = MediaLinksRequest(mediaId: mediaId)
    return try await apiClient.performRequest(with: request, decodingType: MediaLinks.self)
  }

  func fetchSimilar(for id: String) async throws -> ArrayData<MediaItem> {
    let request = SimilarItemsRequest(id: id)
    let response = try await apiClient.sharedRead(request, as: ArrayData<MediaItem>.self)
    ListedItemCache.shared.remember(response.items)
    return response
  }

  func fetchBookmarks() async throws -> ArrayData<Bookmark> {
    let request = BookmarksRequest()
    let response = try await apiClient.sharedRead(request, as: ArrayData<Bookmark>.self)
    return response
  }
  
  func fetchBookmarkItems(id: String, page: Int?, perPage: Int?) async throws -> BookmarkFolderItemsData {
    let request = BookmarkItemsRequest(id: id, page: page, perPage: perPage)
    let response = try await apiClient.sharedRead(request, as: BookmarkFolderItemsData.self)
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
    return try await apiClient.sharedRead(request, as: HistoryData.self)
  }

  func fetchItems(filter: LibraryFilter, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ItemsRequest(filter: filter, page: page, perPage: perPage)
    var response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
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
    let response = try await apiClient.sharedRead(request, as: ArrayData<Bookmark>.self)
    return response
  }

  func toggleBookmark(itemId: Int, folderId: Int) async throws {
    let request = ToggleBookmarkRequest(itemId: itemId, folderId: folderId)
    _ = try await apiClient.performRequest(with: request, decodingType: EmptyResponseData.self)
    await SharedContentRequests.shared.forget(itemId)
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

extension APIClient {
  func sharedRead<T: Decodable & Sendable>(_ request: any Endpoint & Sendable, as type: T.Type,
                                               titleID: String? = nil) async throws -> T {
    guard let url = readURL(for: request) else {
      return try await self.performRequest(with: request, decodingType: type)
    }
    return try await SharedContentRequests.shared.fetch(client: self, url: url, titleID: titleID) {
      try await self.performRequest(with: request, decodingType: type)
    }
  }
}

/// Identical content reads share one decoded response. The URL includes the server
/// filters, page and page size. Each caller applies its local filters to its own copy.
/// Writes, live streams and signed-link refreshes do not enter this path.
/// Pull-to-refresh marks its reads with `SharedContentRefresh.$active` so they skip the
/// shared copy. It lives outside the main-actor class: Swift 6.3 (Xcode 26.6) gives the
/// `@TaskLocal` macro's `$` peer the class's isolation and rejects nonisolated uses.
enum SharedContentRefresh {
  @TaskLocal static var active = false
}

@MainActor
final class SharedContentRequests {
  static var shared: SharedContentRequests { WatchingListCache.shared.contentRequests }
  nonisolated static let lifetime: TimeInterval = 15
  /// Catalogue reads — shelves, a genre's or a person's titles, Similar, collections,
  /// search: nothing the viewer does moves them, and a title page opened again a minute
  /// later asked for all five of its lists again; back and forth on a genre page, five
  /// times in ten seconds (Pulse log, 2026-12-13). Titles' own payloads and the personal
  /// lists keep `lifetime`: they carry watch state.
  nonisolated static let catalogueLifetime: TimeInterval = 10 * 60

  nonisolated static func lifetime(for url: URL) -> TimeInterval {
    let parts = url.pathComponents
    let personal: Set<String> = ["bookmarks", "watching", "history", "user", "device"]
    if parts.contains(where: personal.contains) { return lifetime }
    // `/v1/items/{id}`: the title's payload (watch marks inside).
    if let last = parts.last, Int(last) != nil, parts.dropLast().last == "items",
       !parts.contains("collections") { return lifetime }
    return catalogueLifetime
  }

  private struct Key: Hashable {
    let client: ObjectIdentifier
    let url: URL
    let response: ObjectIdentifier
    let titleID: String?
  }

  private protocol Pending: AnyObject {
    var expires: ContinuousClock.Instant? { get }
    func cancel()
  }

  private final class Request<T: Sendable>: Pending {
    var expires: ContinuousClock.Instant?
    let client: APIClient // Keep the identity alive until this entry expires.
    let task: Task<T, Error>

    init(client: APIClient, load: @escaping @Sendable () async throws -> T) {
      self.client = client
      task = Task {
        try Task.checkCancellation()
        return try await load()
      }
    }

    func cancel() { task.cancel() }
  }

  private var requests: [Key: any Pending] = [:]
  private var session = 0

  func fetch<T: Sendable>(client: APIClient, url: URL, titleID: String?,
                          load: @escaping @Sendable () async throws -> T) async throws -> T {
    try Task.checkCancellation()
    let key = Key(client: ObjectIdentifier(client), url: url, response: ObjectIdentifier(T.self), titleID: titleID)
    let started = session
    if let expires = requests[key]?.expires, SharedContentRefresh.active || expires <= .now { requests[key] = nil }
    let existing = requests[key] as? Request<T>
    let request = existing ?? Request(client: client, load: load)
    requests[key] = request
    let result = await request.task.result
    guard session == started else { throw CancellationError() }
    if existing == nil, case .success = result {
      let deadline = ContinuousClock.now + .seconds(Self.lifetime(for: url))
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

  /// Any list may include the changed title. Keep unrelated individual titles.
  func forget(_ id: Int) {
    requests = requests.filter { $0.key.titleID != nil && $0.key.titleID != String(id) }
  }

  func invalidateBookmarks() {
    requests = requests.filter { !$0.key.url.pathComponents.contains("bookmarks") }
  }

  func invalidate() {
    requests.removeAll()
  }

  func clearSession() {
    session += 1
    for request in requests.values { request.cancel() }
    invalidate()
  }
}
