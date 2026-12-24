import Foundation
import KinoPubBackend
import os
import PiraticMetadata
import PiraticUI

final class VideoContentServiceImpl: VideoContentService, Sendable {

  private let apiClient: APIClient
  /// Our worker's titles: the fresh IMDb / Kinopoisk numbers every listed card carries
  /// (`WorkerScores`). Nil without a worker: kino.pub's own numbers stay.
  private let catalogTitles: CatalogTitlesClient?

  init(apiClient: APIClient, catalogTitles: CatalogTitlesClient? = nil) {
    self.apiClient = apiClient
    self.catalogTitles = catalogTitles
  }

  /// A listing's cards with our worker's numbers on them, before anything draws or keeps
  /// them: the shelf, the banner and the page opened from the card read the same.
  private func fresh(_ items: [MediaItem]) async -> [MediaItem] {
    await WorkerScores.overlay(items, client: catalogTitles)
  }

  func fetch(shortcut: MediaShortcut, contentType: MediaType, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ShortcutItemsRequest(shortcut: shortcut, contentType: contentType, page: page, perPage: perPage)
    let listing = ListedItemCache.shared.generation
    var response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
    return response
  }

  func fetch(shortcut: MediaShortcut, filter: LibraryFilter, page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = ShortcutItemsRequest(shortcut: shortcut, filter: filter, page: page, perPage: perPage)
    let listing = ListedItemCache.shared.generation
    var response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
    return response
  }

  func search(query: String?, filter: LibraryFilter?, sort: MediaSortOrder?,
              field: SearchItemsRequest.Field?,
              page: Int?, perPage: Int?) async throws -> PaginatedData<MediaItem> {
    let request = SearchItemsRequest(query: query, filter: filter, sort: sort, field: field,
                                     page: page, perPage: perPage)
    let listing = ListedItemCache.shared.generation
    var response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
    if let filter, filter.hasClientSideFacets {
      response.items = response.items.filter { filter.clientSideMatches($0) }
    }
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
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
    var response = try await apiClient.sharedRead(request, as: SingleItemData<MediaItem>.self, titleID: id)
    // The numbers the card showed, not kino.pub's older ones: no swap as details land.
    response.item = WorkerScores.known(response.item)
    return response
  }

  func fetchMediaLinks(mediaId: Int) async throws -> MediaLinks {
    let request = MediaLinksRequest(mediaId: mediaId)
    return try await apiClient.performRequest(with: request, decodingType: MediaLinks.self)
  }

  func fetchSimilar(for id: String) async throws -> ArrayData<MediaItem> {
    let request = SimilarItemsRequest(id: id)
    let listing = ListedItemCache.shared.generation
    var response = try await apiClient.sharedRead(request, as: ArrayData<MediaItem>.self)
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
    return response
  }

  func fetchBookmarks() async throws -> ArrayData<Bookmark> {
    let request = BookmarksRequest()
    let response = try await apiClient.sharedRead(request, as: ArrayData<Bookmark>.self)
    return response
  }
  
  func fetchBookmarkItems(id: String, page: Int?, perPage: Int?) async throws -> BookmarkFolderItemsData {
    let request = BookmarkItemsRequest(id: id, page: page, perPage: perPage)
    let membership = BookmarkMembershipStore.shared
    let epoch = membership.epoch, askedAt = Date()
    let listing = ListedItemCache.shared.generation
    var response = try await apiClient.sharedRead(request, as: BookmarkFolderItemsData.self)
    // Whoever asked, the folder's titles are now known to be in it: every card menu,
    // title page and banner reads that (`BookmarkMembershipStore`).
    if let folderID = Int(id) {
      membership.note(folderID: folderID, itemIDs: response.items.map(\.id),
                      pagination: response.pagination, askedAt: askedAt, epoch: epoch)
    }
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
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
    let listing = ListedItemCache.shared.generation
    var response = try await apiClient.sharedRead(request, as: PaginatedData<MediaItem>.self)
    // Rating / quality / AC3 query params are silently ignored by /v1/items — filter locally.
    if filter.hasClientSideFacets {
      response.items = response.items.filter { filter.clientSideMatches($0) }
    }
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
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

/// Fresh IMDb and Kinopoisk numbers for kino.pub cards, from our worker (Asana «Карточки и
/// баннер: свежие IMDb и Кинопоиск из воркера пачкой»). kino.pub stamps a card with the
/// numbers it once copied; the worker holds IMDb's own daily ones (`src/imdb.js`) and
/// Kinopoisk's, and answers a whole page of a shelf in one request (`/v1/title?kinopub=`).
/// Every listing passes through `overlay` before it is drawn or kept, so a shelf, the
/// banner and the page opened from a card show the same numbers; details reuse what is
/// known (`known`) without asking again.
enum WorkerScores {
  struct Scores: Sendable {
    var imdb: Double?
    var imdbVotes: Int?
    var kinopoisk: Double?
    var kinopoiskVotes: Int?
  }

  /// How long a listing waits for the worker before it is drawn with kino.pub's numbers.
  /// The worker's answer is kept six hours on the device, so this is paid once.
  static let budget: Swift.Duration = .milliseconds(700)

  private static let store = OSAllocatedUnfairLock(initialState: [Int: Scores]())

  static func overlay(_ items: [MediaItem], client: CatalogTitlesClient?) async -> [MediaItem] {
    guard let client, !items.isEmpty else { return items }
    let held = store.withLock { known in Set(items.map(\.id).filter { known[$0] != nil }) }
    let asked = items.map(\.id).filter { $0 > 0 && !held.contains($0) }
    if !asked.isEmpty {
      // Whichever comes first; a late answer is still kept for the next draw.
      await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        let resumed = OSAllocatedUnfairLock(initialState: false)
        let finish: @Sendable () -> Void = {
          if resumed.withLock({ was in defer { was = true }; return !was }) { done.resume() }
        }
        Task(priority: .userInitiated) {
          await learn(asked, client: client)
          finish()
        }
        Task {
          try? await Task.sleep(for: budget)
          finish()
        }
      }
    }
    return items.map(known)
  }

  /// The item with the numbers already known for it; itself otherwise.
  static func known(_ item: MediaItem) -> MediaItem {
    guard let scores = store.withLock({ $0[item.id] }),
          scores.imdb != nil || scores.kinopoisk != nil else { return item }
    return item.withScores(imdbRating: scores.imdb, imdbVotes: scores.imdbVotes,
                           kinopoiskRating: scores.kinopoisk, kinopoiskVotes: scores.kinopoiskVotes)
  }

  private static func learn(_ ids: [Int], client: CatalogTitlesClient) async {
    guard let titles = await client.byKinopub(ids) else { return }
    var found: [Int: Scores] = [:]
    for id in ids {
      // Held nothing is remembered too: not asked again this session.
      found[id] = scores(titles[id])
    }
    keep(found)
  }

  /// Titles the worker already answered for another reason — the banner's trending list
  /// comes with each title's numbers. Kept for every kino.pub card of the title, so the
  /// details fetched for it next (`known`) wear them instead of kino.pub's copy: the banner
  /// showed «IMDb 5.8 (4.1K)» from kino.pub under a page that said 6.7K (Sasha, 2026-12-14).
  static func remember(_ titles: [CatalogTitle]) {
    var found: [Int: Scores] = [:]
    for title in titles {
      let scores = scores(title)
      guard scores.imdb != nil || scores.kinopoisk != nil else { continue }
      for id in title.kinopubIDs { found[id] = scores }
    }
    keep(found)
  }

  private static func scores(_ title: CatalogTitle?) -> Scores {
    let ratings = title?.ratings ?? [:]
    return Scores(imdb: valid(ratings["imdb"]?.value), imdbVotes: ratings["imdb"]?.votes,
                  kinopoisk: valid(ratings["kinopoisk"]?.value),
                  kinopoiskVotes: ratings["kinopoisk"]?.votes)
  }

  private static func keep(_ learned: [Int: Scores]) {
    guard !learned.isEmpty else { return }
    store.withLock { known in
      if known.count > 5000 { known.removeAll() }
      known.merge(learned) { _, new in new }
    }
  }

  private static func valid(_ value: Double?) -> Double? {
    guard let value, value > 0, value <= 10 else { return nil }
    return value
  }
}
