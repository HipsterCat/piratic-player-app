import Combine
import Foundation
import KinoPubBackend
import os
import PiraticMetadata
import PiraticUI

final class VideoContentServiceImpl: VideoContentService, Sendable {

  private let apiClient: APIClient
  /// Our worker's titles: the name and the fresh IMDb / Kinopoisk numbers every listed card
  /// carries (`WorkerTitles`). Nil without a worker: kino.pub's own stay.
  private let catalogTitles: CatalogTitlesClient?

  init(apiClient: APIClient, catalogTitles: CatalogTitlesClient? = nil) {
    self.apiClient = apiClient
    self.catalogTitles = catalogTitles
  }

  /// A listing's cards with our worker's name and numbers on them, before anything draws or keeps
  /// them: the shelf, the banner and the page opened from the card read the same.
  private func fresh(_ items: [MediaItem]) async -> [MediaItem] {
    await WorkerTitles.overlay(items, client: catalogTitles)
  }

  func filterCheckPage(_ request: CatalogFilterCheck.Request) async throws -> CatalogFilterCheck.Page {
    try await apiClient.performRequest(with: request, decodingType: CatalogFilterCheck.Page.self)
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
    // The name and numbers the card showed, not kino.pub's own: no swap as details land.
    response.item = WorkerTitles.known(response.item)
    return response
  }

  @MainActor
  func detailRead(for id: String, excludeLinks: Bool) -> (item: MediaItem?, requestedAt: Date)? {
    let request = ItemDetailsRequest(id: id, excludeLinks: excludeLinks)
    guard let url = apiClient.readURL(for: request),
          let read = SharedContentRequests.shared.current(client: apiClient, url: url, titleID: id,
                                                          as: SingleItemData<MediaItem>.self) else { return nil }
    return (read.value.map { WorkerTitles.known($0.item) }, read.requestedAt)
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
                      createdAt: Dictionary(response.items.map { ($0.id, $0.createdAt) }, uniquingKeysWith: max),
                      pagination: response.pagination, askedAt: askedAt, epoch: epoch)
    }
    response.items = await fresh(response.items)
    ListedItemCache.shared.remember(response.items, generation: listing)
    return response
  }

  func fetchWatchingMovies() async throws -> ArrayData<WatchingItem> {
    let request = WatchingMoviesRequest()
    var response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<WatchingItem>.self)
    await WorkerTitles.ask(response.items.map(\.id), client: catalogTitles)
    response.items = response.items.map(WorkerTitles.known)
    return response
  }

  func fetchWatchingSerials(subscribedOnly: Bool) async throws -> ArrayData<WatchingItem> {
    let request = WatchingSerialsRequest(subscribedOnly: subscribedOnly)
    var response = try await apiClient.performRequest(with: request,
                                                      decodingType: ArrayData<WatchingItem>.self)
    await WorkerTitles.ask(response.items.map(\.id), client: catalogTitles)
    response.items = response.items.map(WorkerTitles.known)
    return response
  }

  func fetchHistory(page: Int?, perPage: Int = 20) async throws -> HistoryData {
    let request = HistoryRequest(page: page, perPage: perPage)
    let response = try await apiClient.sharedRead(request, as: HistoryData.self)
    await WorkerTitles.ask(response.history.map(\.item.id), client: catalogTitles)
    return HistoryData(history: response.history.map(WorkerTitles.known), pagination: response.pagination)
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
    let requestedAt = Date()
    // Only title details need a synchronous first-frame read.
    var value: T?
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

  func current<T: Sendable>(client: APIClient, url: URL, titleID: String, as type: T.Type)
    -> (value: T?, requestedAt: Date)? {
    let key = Key(client: ObjectIdentifier(client), url: url, response: ObjectIdentifier(type), titleID: titleID)
    guard !SharedContentRefresh.active, let request = requests[key] as? Request<T>,
          request.expires.map({ $0 > .now }) ?? true else { return nil }
    return (request.value, request.requestedAt)
  }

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
    if case .success(let value) = result, request.expires == nil, requests[key] === request {
      if titleID != nil { request.value = value }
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

/// The name of a kino.pub card and its fresh IMDb and Kinopoisk numbers, from our worker (Asana «Карточки и
/// баннер: свежие IMDb и Кинопоиск из воркера пачкой»). kino.pub stamps a card with the
/// numbers it once copied; the worker holds IMDb's own daily ones (`src/imdb.js`) and
/// Kinopoisk's, and answers a whole page of a shelf in one request (`/v1/title?kinopub=`).
/// Every listing passes through here before it is drawn or kept, so a shelf, the banner,
/// Continue Watching, history and the page opened from a card show the same name and
/// numbers; details reuse what is known (`known`) without asking again.
/// The name is the title's own, one for every provider (Sasha, 2026-12-27), so a new
/// provider's cards need no fitting to kino.pub's names.
enum WorkerTitles {
  struct Facts: Sendable {
    /// The title's Russian name.
    var russian: String?
    var imdb: Double?
    var imdbVotes: Int?
    var kinopoisk: Double?
    var kinopoiskVotes: Int?
  }

  /// How long a listing waits for the worker before it is drawn as kino.pub sent it.
  /// The worker's answer is kept six hours on the device, so this is paid once.
  static let budget: Swift.Duration = .milliseconds(700)

  /// Kino.pub's name of a title and ours, where they differ.
  struct Renaming: Codable, Equatable, Sendable {
    var own: String
    var ours: String
  }

  private struct State {
    var facts: [Int: Facts] = [:]
    /// Kino.pub's names as cards came with them, for the ones named later.
    var own: [Int: String] = [:]
    /// Kept on disk: a slow network does not bring kino.pub's name back at the next launch.
    var renamings: [Int: Renaming] = TitleRenamings.load()
  }

  private static let store = OSAllocatedUnfairLock(initialState: State())

  static func overlay(_ items: [MediaItem], client: CatalogTitlesClient?) async -> [MediaItem] {
    await ask(items.map(\.id), client: client)
    return items.map(known)
  }

  /// Learns the cards not known yet, waiting no longer than `budget`.
  static func ask(_ ids: [Int], client: CatalogTitlesClient?) async {
    guard let client, !ids.isEmpty else { return }
    let asked = store.withLock { state in ids.filter { $0 > 0 && state.facts[$0] == nil } }
    guard !asked.isEmpty else { return }
    // Whichever comes first; a late answer is still kept for the next draw.
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable () -> Bool = {
        let isFirst = resumed.withLock { was in defer { was = true }; return !was }
        if isFirst { done.resume() }
        return isFirst
      }
      Task(priority: .userInitiated) {
        await learn(asked, client: client)
        if !finish() { await namedLate(asked) }
      }
      Task {
        try? await Task.sleep(for: budget)
        _ = finish()
      }
    }
  }

  /// The item with the name and numbers already known for it; itself otherwise.
  static func known(_ item: MediaItem) -> MediaItem {
    let named = item.named(russian: russian(item.id, own: item.title))
    guard let facts = facts(item.id) else { return named }
    guard facts.imdb != nil || facts.kinopoisk != nil else { return named }
    return named.withScores(imdbRating: facts.imdb, imdbVotes: facts.imdbVotes,
                            kinopoiskRating: facts.kinopoisk, kinopoiskVotes: facts.kinopoiskVotes)
  }

  static func known(_ item: WatchingItem) -> WatchingItem {
    item.named(russian: russian(item.id, own: item.title))
  }

  static func known(_ entry: HistoryEntry) -> HistoryEntry {
    entry.named(russian: russian(entry.item.id, own: entry.item.title))
  }

  /// A card made before our name was known, or kept from an earlier launch.
  static func known(_ card: MediaCard) -> MediaCard {
    guard card.itemID > 0, !card.opensCollection,
          let name = name(of: card.itemID, shown: card.catalogTitle) else { return card }
    return card.renamed(name)
  }

  /// Keeps a list of titles on screen named: the names that come after it was drawn are put
  /// in, and `changed` runs. Only when one of its titles is among them.
  @MainActor
  static func followLateNames<Owner: AnyObject>(in owner: Owner,
                                                _ items: ReferenceWritableKeyPath<Owner, [MediaItem]>,
                                                changed: @escaping @MainActor (Owner) -> Void = { _ in }) -> AnyCancellable {
    NotificationCenter.default.publisher(for: .titlesNamedLate)
      .receive(on: RunLoop.main)
      .sink { [weak owner] _ in
        MainActor.assumeIsolated {
          guard let owner else { return }
          let held = owner[keyPath: items]
          let named = held.map(known)
          guard zip(held, named).contains(where: { $0.title != $1.title }) else { return }
          owner[keyPath: items] = named
          changed(owner)
        }
      }
  }

  /// Our name for a title on screen as `shown`; nil when that is not kino.pub's name for it.
  /// What a card adds after the name («Амадей · Театральная версия») stays.
  static func name(of id: Int, shown: String) -> String? {
    guard let renaming = store.withLock({ $0.renamings[id] }) else { return nil }
    if shown == renaming.own { return renaming.ours }
    guard shown.hasPrefix(renaming.own + " · ") else { return nil }
    return renaming.ours + shown.dropFirst(renaming.own.count)
  }

  private static func facts(_ id: Int) -> Facts? { store.withLock { $0.facts[id] } }

  /// Our Russian name for a card that came named `own`, learned now or before.
  private static func russian(_ id: Int, own: String?) -> String? {
    let (name, changed) = store.withLock { state -> (String?, [Int: Renaming]?) in
      guard let own else { return (state.facts[id]?.russian ?? state.renamings[id]?.ours, nil) }
      let shown = KinoPubTitleNaming.localized(own)
      // Named already: a card goes through here more than once.
      if state.renamings[id]?.ours != shown { state.own[id] = shown }
      guard let russian = state.facts[id]?.russian else { return (state.renamings[id]?.ours, nil) }
      return (russian, note(id, own: own, russian: russian, in: &state) ? state.renamings : nil)
    }
    if let changed { TitleRenamings.save(changed) }
    return name
  }

  /// Keeps the pair of names when they differ. True when that is news.
  private static func note(_ id: Int, own: String, russian: String, in state: inout State) -> Bool {
    let shown = KinoPubTitleNaming.localized(own)
    let ours = KinoPubTitleNaming.localized(KinoPubTitleNaming.named(own, russian: russian))
    let renaming = Renaming(own: shown, ours: ours)
    guard shown != ours, state.renamings[id] != renaming else { return false }
    if state.renamings.count > 5000 { state.renamings.removeAll() }
    state.renamings[id] = renaming
    return true
  }

  /// The names came after the cards were drawn: the lists on screen take them now.
  @MainActor
  static func namedLate(_ ids: [Int]) {
    let (renamed, all) = store.withLock { state -> (Bool, [Int: Renaming]) in
      for id in ids {
        guard let own = state.own[id], let russian = state.facts[id]?.russian else { continue }
        _ = note(id, own: own, russian: russian, in: &state)
      }
      return (ids.contains { state.renamings[$0] != nil }, state.renamings)
    }
    guard renamed else { return }
    TitleRenamings.save(all)
    SavedTitles.renamed()
    NotificationCenter.default.post(name: .titlesNamedLate, object: nil)
  }

  /// An admin gave the title another Russian name, or took a hand-written one away: this
  /// device's lists show it without waiting for the worker's answer kept for them to age.
  @MainActor
  static func renamed(_ id: Int, russian: String?) {
    guard id > 0 else { return }
    let all = store.withLock { state in
      // Without the hand-written name only the worker knows the title's own: asked again.
      if let russian { state.facts[id]?.russian = russian } else { state.facts[id] = nil }
      let own = state.renamings[id]?.own ?? state.own[id]
      state.renamings[id] = nil
      if let own {
        state.own[id] = own
        if let russian { _ = note(id, own: own, russian: russian, in: &state) }
      }
      return state.renamings
    }
    TitleRenamings.save(all)
    SavedTitles.renamed()
    NotificationCenter.default.post(name: .titlesNamedLate, object: nil)
  }

  private static func learn(_ ids: [Int], client: CatalogTitlesClient) async {
    guard let titles = await client.byKinopub(ids) else { return }
    var found: [Int: Facts] = [:]
    for id in ids {
      // Held nothing is remembered too: not asked again this session.
      found[id] = facts(titles[id])
    }
    keep(found)
  }

  /// Titles the worker already answered for another reason — the banner's trending list
  /// comes with each title's numbers. Kept for every kino.pub card of the title, so the
  /// details fetched for it next (`known`) wear them instead of kino.pub's copy: the banner
  /// showed «IMDb 5.8 (4.1K)» from kino.pub under a page that said 6.7K (Sasha, 2026-12-14).
  static func remember(_ titles: [CatalogTitle]) {
    var found: [Int: Facts] = [:]
    for title in titles {
      let facts = facts(title)
      guard facts.imdb != nil || facts.kinopoisk != nil else { continue }
      for id in title.kinopubIDs { found[id] = facts }
    }
    keep(found)
  }

  private static func facts(_ title: CatalogTitle?) -> Facts {
    let ratings = title?.ratings ?? [:]
    return Facts(russian: title?.title?.ru,
                 imdb: valid(ratings["imdb"]?.value), imdbVotes: ratings["imdb"]?.votes,
                 kinopoisk: valid(ratings["kinopoisk"]?.value),
                 kinopoiskVotes: ratings["kinopoisk"]?.votes)
  }

  private static func keep(_ learned: [Int: Facts]) {
    guard !learned.isEmpty else { return }
    store.withLock { state in
      if state.facts.count > 5000 {
        state.facts.removeAll()
        state.own.removeAll()
      }
      state.facts.merge(learned) { _, new in new }
    }
  }

  private static func valid(_ value: Double?) -> Double? {
    guard let value, value > 0, value <= 10 else { return nil }
    return value
  }
}

extension Notification.Name {
  /// Our server named titles after their cards were drawn (`WorkerTitles`): lists repaint
  /// what they hold, no request.
  static let titlesNamedLate = Notification.Name("Piratic.titlesNamedLate")
}

/// `WorkerTitles.Renaming` on disk, only the titles whose names differ.
private enum TitleRenamings {
  /// Unit tests keep to memory.
  private static let usesDisk = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
  private static var fileURL: URL {
    RowSnapshotStore.defaultDirectory.appendingPathComponent("title-names-v1.json")
  }

  static func load() -> [Int: WorkerTitles.Renaming] {
    guard usesDisk, let data = try? Data(contentsOf: fileURL) else { return [:] }
    return (try? JSONDecoder().decode([Int: WorkerTitles.Renaming].self, from: data)) ?? [:]
  }

  static func save(_ names: [Int: WorkerTitles.Renaming]) {
    guard usesDisk else { return }
    CacheFileQueue.write {
      guard let data = try? JSONEncoder().encode(names) else { return }
      try? data.write(to: fileURL, options: .atomic)
    }
  }
}
