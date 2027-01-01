//
//  LibrarySectionCatalog.swift
//  Piratic
//

import Foundation
import Combine
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticUI
import PiraticLogging
import OSLog

/// The grid behind one Library sidebar section.
///
/// Page 1 lives in `ContentStore`, so switching back to a section paints instantly
/// (and still paints offline). Pages past the first are session-only: `RowState` has
/// no pagination, and caching a half-scrolled folder to disk would mean deciding what
/// a partially-cached list even means on the next launch. Scroll position is not
/// restored across section switches either, so the extra pages have nothing to serve.
@MainActor
final class LibrarySectionCatalog: ObservableObject, FilterBarDriver {

  /// Page 1 (from the store) followed by any pages this session has paged in.
  @Published private(set) var cards: [MediaCard] = []
  /// True while the first page is on its way — the grid draws placeholders.
  @Published private(set) var isLoading = false
  @Published private(set) var isLoaded = false
  /// Nothing to show *and* the fetch failed — the view swaps to a retry state. A
  /// cached page always wins over this.
  @Published private(set) var loadFailed = false
  @Published private(set) var loadError: Error?
  /// A page past the first failed: keep what is on screen, offer an inline retry.
  @Published private(set) var paginationFailed = false
  /// A page past the first is in flight.
  @Published private(set) var isLoadingMore = false
  /// History is being walked for a picked kind: between two of its pages too.
  @Published private(set) var isSearchingHistory = false

  /// What the grid footer should say. `.complete` needs a `pagination` to be sure —
  /// the unpaginated sections never reach it and stay `.idle`.
  var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: cards.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: cards.count) }
    guard section.isPaginated, let pagination, pagination.current >= pagination.total
    else { return .idle }
    return PaginationState(phase: .complete, loadedCount: cards.count)
  }

  /// Another page may exist: the grid ends on a skeleton row and a spinner. Page 1 from
  /// the store carries no pagination, so a paginated section counts as "maybe more"
  /// until page 2 answers.
  var hasMorePages: Bool {
    guard !isGuest else { return false }
    guard section.isPaginated, !paginationFailed, !cards.isEmpty else { return false }
    // Only the device's bookmarks so far: more while Кинопаб's first page is on its way.
    guard hasServerCards else { return isLoading }
    guard let pagination else { return true }
    return pagination.current < pagination.total
  }

  private(set) var section: LibrarySection = .watchlist

  /// Sort / type / year the header chips drive. Bookmark folders have no filter
  /// parameters on the wire, so picks apply to what is already loaded.
  @Published var filter = LibraryFilter()
  @Published private(set) var genres: [MediaGenre] = []
  @Published private(set) var countries: [Country] = []
  /// Nil until the user picks a sort — the server's order stays until then.
  private var userSorted = false

  private var pagedCards: [MediaCard] = []
  /// History's series whose episodes are opened out of their one card.
  private var expandedShows: Set<Int> = []
  /// «Моё» without Кинопаб: the section's cards come from this device (`localCards`),
  /// not from the store.
  private let isGuest: Bool
  /// The cards are this device's own list: a guest's sections, and its bookmarks when no
  /// folder of the account takes them in.
  var isLocal: Bool { isGuest || section == .localBookmarks }
  /// The section has the device's own bookmarks among Кинопаб's titles.
  private var listsLocalBookmarks: Bool {
    switch section {
    case .allBookmarks: return true
    case .folder(let id): return LocalBookmarkHome.holds(id)
    case .watchlist, .unwatched, .history, .downloads, .savedTitles: return false
    }
  }
  /// Кинопаб's part of the section is on hand, whatever the filter leaves of it.
  private var hasServerCards: Bool {
    !pagedCards.isEmpty || section.rowKey.map { !store.cards($0).isEmpty } == true
  }
  /// Кинопаб's part of the section to its last page: what the viewer's earlier accounts left
  /// comes after it.
  private var hasEveryPage: Bool {
    pagination.map { $0.current >= $0.total } ?? (isLoaded && !hasServerCards)
  }
  /// Кинопаб's bookmarks, one folder's or every folder's: in the order they were added.
  private var listsByDateAdded: Bool {
    switch section {
    case .allBookmarks, .folder: return true
    case .watchlist, .unwatched, .history, .downloads, .savedTitles, .localBookmarks: return false
    }
  }
  private var localBase: [MediaCard] = []
  private var pagination: Pagination?
  private var isFetchingPage = false

  private let contentService: VideoContentService
  private let authState: AuthState
  private let errorHandler: ErrorHandler
  private let store: ContentStore
  private let seriesTotals: SeriesTotalsStore
  private var bag = Set<AnyCancellable>()
  /// Progress ticks while the player is up only set this; the invalidate runs once
  /// when the session clears so Library's next `activate` sees stale rows without
  /// bumping generation on every ~10 s mark.
  private var pendingWatchInvalidate = false

  init(contentService: VideoContentService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       store: ContentStore = AppContext.shared.contentStore,
       seriesTotals: SeriesTotalsStore = .shared,
       isGuest: Bool = false) {
    self.isGuest = isGuest
    self.contentService = contentService
    self.authState = authState
    self.errorHandler = errorHandler
    self.store = store
    self.seriesTotals = seriesTotals
    // Watching something changes what the server lists here: a subscription whose last
    // new episode was just watched leaves Subscriptions, a film finished leaves
    // Unwatched, and History gains a row. The player writes local progress as it goes;
    // the next `activate` — coming back to the Library — refetches instead of painting
    // the cached page for the rest of its TTL (Sasha, 2026-10-03).
    //
    // While the player is active, only mark the need — do not invalidate on every
    // progress tick (that used to notify Home and flood watching/history/bookmarks).
    NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        self?.noteWatchProgressChanged()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .unfinishedCardRemoved)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.repaintPlaces() }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .titlesNamedLate)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in if self?.isLoaded == true { self?.publishCards() } }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .bookmarkMembershipDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] note in
        guard let change = BookmarkFolderToggle.change(from: note) else { return }
        self?.membershipChanged(itemID: change.itemID, folderIDs: change.folderIDs)
      }
      .store(in: &bag)
    PlaybackSession.shared.managerChanges
      .receive(on: RunLoop.main)
      .sink { [weak self] manager in
        guard manager == nil else { return }
        self?.flushPendingWatchInvalidate()
      }
      .store(in: &bag)
    // A title bookmarked or played elsewhere on this device (or synced from another)
    // shows up here at once.
    LocalBookmarkStore.shared.$records
      .dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        if self.isLocal { self.loadLocal() } else if self.listsLocalBookmarks { self.publishCards() }
      }
      .store(in: &bag)
    // Which folder lists the device's bookmarks follows from the folders there are.
    BookmarkFoldersStore.shared.$folders
      .dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self, !self.isLocal, case .folder = self.section else { return }
        self.publishCards()
      }
      .store(in: &bag)
    LocalBookmarkPromotion.didMove
      .receive(on: RunLoop.main)
      .sink { [weak self] in
        guard let self, !self.isGuest, self.listsLocalBookmarks else { return }
        Task { await self.load(force: true) }
      }
      .store(in: &bag)
    if isGuest {
      NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
        .debounce(for: .seconds(1), scheduler: RunLoop.main)
        .sink { [weak self] _ in
          guard self?.section == .history else { return }
          self?.loadLocal()
        }
        .store(in: &bag)
    }
  }

  /// The Library rows that playback changes on the server.
  static let rowsWatchingChanges: [RowKey] = [.watchlist, .unfinishedSerials, .history]

  private func noteWatchProgressChanged() {
    if PlaybackSession.shared.currentManager != nil {
      pendingWatchInvalidate = true
      return
    }
    store.invalidate(Self.rowsWatchingChanges)
    repaintPlaces()
  }

  private func flushPendingWatchInvalidate() {
    guard pendingWatchInvalidate else { return }
    pendingWatchInvalidate = false
    store.invalidate(Self.rowsWatchingChanges)
    repaintPlaces()
  }

  /// «Недосмотрено» on screen shows where each film was left: the cards are read again.
  private func repaintPlaces() {
    if section == .unwatched, isLoaded { publishCards() }
  }

  // MARK: - Section switching

  /// Point the catalog at a section: paint whatever is cached for it, then refresh in
  /// the background if that cache is stale. Safe to call again for the same section.
  func activate(_ section: LibrarySection) async {
    if section != self.section {
      self.section = section
      pagedCards = []
      expandedShows = []
      pagination = nil
      paginationFailed = false
      loadFailed = false
      loadError = nil
      isLoaded = false
      filter = LibraryFilter()
      userSorted = false
    }
    // Side by side: the stored cards used to wait for the filters' genres and countries,
    // an empty grid for as long as those took.
    async let pickers: Void = loadPickerDataIfNeeded()
    await load(force: false)
    await pickers
  }

  @Sendable
  func refresh() async {
    errorHandler.reset()
    pagedCards = []
    pagination = nil
    paginationFailed = false
    await load(force: true)
    if section == .history { loadRemainingPagesForFilter() }
  }

  private func load(force: Bool) async {
    guard section.usesCardGrid else {
      cards = []
      isLoaded = true
      return
    }
    guard !isLocal else {
      loadLocal()
      return
    }
    guard authState.userState == .authorized else {
      subscribeForAuth()
      return
    }
    guard let key = section.rowKey else { return }

    // Paint first, fetch second — even a stale page beats an empty pane.
    publishCards()
    // The device's bookmarks alone are not the section yet.
    isLoading = !hasServerCards
    isLoaded = hasServerCards

    let section = self.section
    let service = contentService
    let fetch: @Sendable () async throws -> [RowItem] = {
      try await Self.firstPage(of: section, using: service).cards.map(RowItem.card)
    }
    if force {
      await store.refresh(key, fetch: fetch)
    } else {
      await store.refreshIfStale(key, fetch: fetch)
    }
    // A slow switch can resolve after the user has moved on — don't paint someone
    // else's section over the current one.
    guard section == self.section else { return }

    isLoading = false
    isLoaded = true
    publishCards()
    let error = store.lastError(key)
    loadFailed = cards.isEmpty && error != nil
    loadError = cards.isEmpty ? error : nil
    if !cards.isEmpty, let error {
      errorHandler.setError(error)
    }
  }

  /// «Моё» without Кинопаб: the device's own Закладки (iCloud-synced `LocalBookmarkStore`)
  /// and История (the plays the player kept: Lampac, soap4.me, Filmix…). With Кинопаб the
  /// bookmarks are part of «Закладки» (`publishCards`).
  private func loadLocal() {
    switch section {
    case .allBookmarks, .localBookmarks:
      localBase = (isGuest ? LocalBookmarkStore.shared.bookmarks.compactMap { LocalBookmarksView.item(for: $0) }
                           : LocalBookmarkHome.items + LocalBookmarkHome.importedItems).map(MediaCard.init)
    case .history:
      localBase = KinoPubKeptLibrary.shared.guestHistory(
        local: HistoryView.localCards(from: AppContext.shared.localProgressStore.allEntries()))
    default:
      localBase = []
    }
    publishCards()
    isLoading = false
    isLoaded = true
    loadFailed = false
    loadError = nil
  }

  /// History with «Объединять сериалы» on. Joined here, over every page loaded, because a
  /// series goes on past the end of a page. A device's own list has one card a title already.
  private var joinsShows: Bool { section == .history && !isLocal && HistoryGrouping.current == .byShow }

  private func publishCards() {
    let shown = Self.apply(filter, to: loadedCards, sorted: userSorted)
    guard joinsShows else {
      cards = shown
      return
    }
    cards = HistoryView.joiningShows(shown, expanded: expandedShows) { seriesTotals.totals(of: $0) }
    let series = shown.filter(\.isSeries).map(\.itemID)
    Task { [weak self, seriesTotals] in
      guard await seriesTotals.refresh(for: series), let self, self.joinsShows else { return }
      self.publishCards()
    }
  }

  /// «Объединять сериалы» was switched: the same plays, laid out anew.
  func groupingChanged() {
    guard section == .history, isLoaded else { return }
    expandedShows = []
    publishCards()
  }

  /// A press on a series' one card: its episodes come out after it, or go back.
  func toggleGroup(_ card: MediaCard) {
    expandedShows.formSymmetricDifference([card.itemID])
    publishCards()
  }

  /// Every card this section has, before the chips narrow it.
  private var loadedCards: [MediaCard] {
    if isLocal { return localBase }
    let cached = section.rowKey.map { store.cards($0) } ?? []
    // Page 2 can return while the store is still refreshing page 1, and the two
    // lists then share an id. The grid's identity is that id, so the first copy wins.
    var seen = Set<Int>()
    var server = cached + pagedCards.map(WorkerTitles.known)
    if listsByDateAdded {
      let folder: Int? = if case .folder(let id) = section { id } else { nil }
      // After a failed page nothing waits for it.
      server = LocalBookmarkHome.byDateAdded(server.filter { seen.insert($0.id).inserted }, folder: folder,
                                             isWhole: hasEveryPage || paginationFailed,
                                             id: \.itemID, device: MediaCard.init)
      seen = []
    }
    let older = listsLocalBookmarks && hasEveryPage ? LocalBookmarkHome.importedItems.map(MediaCard.init) : []
    let cards = (server + older).filter { seen.insert($0.id).inserted }
    guard section == .history else { return cards }
    return ImportedLibrary.current.joined(to: cards, isComplete: hasEveryPage,
                                          clearedAt: AppContext.shared.localProgressStore.clearedAt)
  }

  func update(_ transform: (inout LibraryFilter) -> Void) {
    var updated = filter
    transform(&updated)
    guard updated != filter else { return }
    if updated.sort != filter.sort || updated.sortDescending != filter.sortDescending { userSorted = true }
    filter = updated
    publishCards()
    loadRemainingPagesForFilter()
  }

  /// Nothing of the picked kind among the plays loaded, and there are older ones.
  var canSearchOlderHistory: Bool {
    section == .history && !isLocal && filter.hasActiveFilters && cards.isEmpty && !isSearchingHistory
      && (pagination.map { $0.current < $0.total } ?? hasServerCards)
  }

  /// Goes on through History for the picked kind, or asks again for a page that failed.
  func searchOlderHistory() {
    paginationFailed = false
    loadRemainingPagesForFilter()
  }

  func clearFilters() {
    filter = LibraryFilter(sort: filter.sort, sortDescending: filter.sortDescending)
    publishCards()
  }

  // MARK: - What the chips offer

  /// Bookmarks are sorted on the device: by the facts a card carries, or kino.pub's
  /// order (`recentlyAdded`, `BookmarkDateOrder`). Views, watchers, kino.pub's rating
  /// and «updated» are not on a card, so they are not offered.
  /// The watching lists and History carry no year or scores, a device's own bookmark no scores.
  var sortOrders: [MediaSortOrder] {
    switch section {
    case .folder, .allBookmarks:
      return isLocal ? [.recentlyAdded, .title, .year]
        : [.recentlyAdded, .title, .year, .kinopoiskRating, .imdbRating]
    case .watchlist, .unwatched, .history, .downloads, .savedTitles:
      return [.recentlyAdded, .title]
    }
  }
  /// A card tells films from series and nothing finer.
  var filterTypes: [MediaType] { [.movie, .serial] }
  /// kino.pub's bookmarks carry genres, and with them the finer kinds (`matches`). The other
  /// lists know films from series and nothing finer.
  var filterKinds: [CatalogKind] {
    switch section {
    case .folder, .allBookmarks: return isLocal ? [.movies, .series] : CatalogKind.allCases
    case .history: return HistoryKindFilter.choices
    case .watchlist, .unwatched, .downloads, .savedTitles: return [.movies, .series]
    }
  }
  /// History's one kind, as the iPhone's and the Mac's View Options pick it. The TV's Type
  /// chip takes several.
  var historyKind: CatalogKind? {
    get { filter.kinds.count == 1 ? filter.kinds.first : nil }
    set { update { $0.kinds = newValue.map { [$0] } ?? [] } }
  }
  /// A card keeps its first country's name only, so a country pick would miss
  /// co-productions: not offered.
  var offersCountryFilter: Bool { false }

  /// Filters and sorts apply to what is loaded. A bookmark list is a few pages, so with
  /// a pick on, the rest is fetched: a narrowed grid would otherwise show page 1's
  /// matches and never reach the card that asks for page 2.
  /// History can be hundreds of pages, so it stops at a screenful, or after `HistoryKindFilter.pageBudget`.
  private func loadRemainingPagesForFilter() {
    guard section.isPaginated,
          filter.hasActiveFilters || userSorted,
          !isFetchingPage, !paginationFailed else { return }
    let isHistory = section == .history
    // A device's own list is whole already.
    guard !isHistory || !isLocal else { return }
    isSearchingHistory = isHistory
    Task {
      defer { isSearchingHistory = false }
      var pages = 0
      while filter.hasActiveFilters || userSorted, !paginationFailed {
        if isHistory {
          guard section == .history, HistoryKindFilter.wantsMore(shown: cards.count, pagesWalked: pages) else { return }
          pages += 1
        }
        if let pagination, pagination.current >= pagination.total { return }
        let before = pagination?.current
        let next = before.map { $0 + 1 } ?? 2
        await loadPage(next)
        // Nothing moved (another fetch running, or the section changed): stop.
        guard let after = pagination?.current, after != before else { return }
      }
    }
  }

  private func loadPickerDataIfNeeded() async {
    guard !isGuest else { return }
    guard genres.isEmpty || countries.isEmpty else { return }
    async let genresTask = try? contentService.fetchGenres(for: nil).items
    async let countriesTask = try? contentService.fetchCountries().items
    genres = (await genresTask) ?? genres
    countries = (await countriesTask) ?? countries
  }

  /// Type, year and genre from the header chips; sort only after the user picks one.
  nonisolated static func apply(_ filter: LibraryFilter,
                                to cards: [MediaCard],
                                sorted: Bool) -> [MediaCard] {
    var result = cards
    // The TV's Type chip sets `kinds`, the iPhone's `contentTypes`: films or series there.
    let types = filter.contentTypes.union(filter.contentType.map { [$0] } ?? [])
    if !filter.kinds.isEmpty {
      result = result.filter { card in filter.kinds.contains { matches($0, card) } }
    } else if !types.isEmpty {
      let episodicTypes: Set<MediaType> = [.serial, .docuserial, .tvshow]
      let episodic = !types.isDisjoint(with: episodicTypes)
      let films = !types.subtracting(episodicTypes).isEmpty
      if episodic != films {
        result = result.filter { $0.isSeries == episodic }
      }
    }
    // The Years chip sets a decade (`years`); `yearFrom`/`yearTo` win as on the wire.
    if let from = filter.yearFrom ?? filter.years?.from {
      result = result.filter { ($0.year ?? 0) >= from }
    }
    if let to = filter.yearTo ?? filter.years?.to {
      result = result.filter { ($0.year ?? Int.max) <= to }
    }
    let genreIDs = Set(filter.genreIDs).union(filter.genreID.map { [$0] } ?? [])
    if !genreIDs.isEmpty {
      // By the model's genre ids: kino.pub's ids for each of the card's genres.
      let wanted = genreIDs
      result = result.filter { card in
        card.genres.contains { !wanted.isDisjoint(with: GenreVocabulary.kinopubIDs(ofGenre: $0.id)) }
      }
    }
    guard sorted else { return result }
    let descending = filter.sortDescending
    /// A title without the value closes the list either way round.
    func ordered(by value: (MediaCard) -> Double?) -> [MediaCard] {
      result.sorted { lhs, rhs in
        switch (value(lhs).flatMap { $0 > 0 ? $0 : nil }, value(rhs).flatMap { $0 > 0 ? $0 : nil }) {
        case let (l?, r?): return descending ? l > r : l < r
        case (_?, nil): return true
        default: return false
        }
      }
    }
    switch filter.sort {
    case .title:
      let order: ComparisonResult = descending ? .orderedDescending : .orderedAscending
      return result.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == order }
    case .year: return ordered { $0.year.map(Double.init) }
    case .kinopoiskRating: return ordered { $0.scores.kinopoiskScore }
    case .imdbRating: return ordered { $0.scores.imdbScore }
    // The list arrives newest first.
    case .recentlyAdded: return descending ? result : result.reversed()
    case .recentlyUpdated, .views, .watchers, .rating: return result
    }
  }

  /// Whether a card is of a kind the Type chip names. The payload's own type is not on the
  /// card, but the genre it implies is (`KinoPubMediaMapping.typeMapping`): a concert carries
  /// `concert`, a documentary `documentary`, a show `tv-show`. Films and series are the rest.
  nonisolated static func matches(_ kind: CatalogKind, _ card: MediaCard) -> Bool {
    // History says the type and no genres.
    if kind.axis == .type, let type = card.catalogType.flatMap(MediaType.init(rawValue:)) {
      return kind.types.contains(type == .threeD ? .movie : type)
    }
    let genres = Set(card.genres.map(\.id))
    switch kind {
    case .concerts: return genres.contains("concert")
    case .documentaries: return genres.contains("documentary")
    case .tvShows: return genres.contains("tv-show")
    case .movies, .series:
      return card.isSeries == (kind == .series)
        && genres.isDisjoint(with: ["concert", "documentary", "tv-show"])
    case .anime, .cartoons, .shorts, .standup:
      guard let id = kind.genreID, !card.isSeries || kind.isEpisodic else { return false }
      return genres.contains { GenreVocabulary.kinopubIDs(ofGenre: $0).contains(id) }
    }
  }

  // MARK: - Pagination

  func loadMoreContent(after card: MediaCard) {
    guard !isGuest else { return }
    guard section.isPaginated, hasServerCards,
          CatalogLoadMore.isThresholdID(card.id, lastID: cards.last?.id),
          !isFetchingPage else { return }
    if let pagination, pagination.current >= pagination.total { return }
    // Page 1 came from the store, which keeps no pagination — ask for page 2 and let
    // the response tell us whether there is more after that.
    let next = pagination.map { $0.current + 1 } ?? 2
    Task { await loadPage(next) }
  }

  func retryPagination() {
    paginationFailed = false
    let next = pagination.map { $0.current + 1 } ?? 2
    Task { await loadPage(next) }
  }

  /// Raw history *entries* per request on the Library History grid. History is one row
  /// per play, and under `HistoryGrouping.byShow` those collapse to one card per series
  /// — so a page of 20 entries can easily be three cards for someone part-way through
  /// a season. 50 keeps that grid filling in one round trip instead of three.
  static let historyPerPage = 50

  /// A page that adds nothing new must not end the list, but chasing it forever is
  /// worse. Three consecutive all-duplicate pages and we stop until the user scrolls
  /// again.
  private static let emptyPageBudget = 3

  private func loadPage(_ page: Int) async {
    guard !isFetchingPage else { return }
    isFetchingPage = true
    defer { isFetchingPage = false }
    isLoadingMore = true
    defer { isLoadingMore = false }

    var page = page
    var barren = 0

    while true {
      let section = self.section
      do {
        let result = try await Self.pageRetryingGateway(page, of: section, using: contentService)
        guard section == self.section else { return }

        // Appending blind put duplicate ids into the grid, where `ForEach` keeps the
        // first and silently drops the rest: three requests, nothing new on screen —
        // and, because the last card never changed, its `onAppear` kept asking. Still
        // needed with grouping off: two pages can carry the same play, and ids are
        // synthesised from the entry precisely so identical plays collide here. One
        // response can repeat an id too, so the set grows as the page is accepted.
        // Against what is loaded, not what is shown: a joined series shows none of its plays.
        var seen = Set((joinsShows ? loadedCards : cards).map(\.id))
        let fresh = result.cards.filter { seen.insert($0.id).inserted }

        let lastBefore = cards.last?.id
        pagedCards.append(contentsOf: fresh)
        pagination = result.pagination
        paginationFailed = false
        publishCards()

        // A page that went whole into series already listed shows nothing new either, nor does
        // one of bookmarks that all go above the last card.
        let joinedWhole = (joinsShows || listsByDateAdded) && !fresh.isEmpty && cards.last?.id == lastBefore
        guard fresh.isEmpty || joinedWhole else { return }
        // Nothing new, and the threshold card is unchanged — no further `onAppear`
        // will fire, so the grid would sit there looking finished. Walk forward
        // ourselves rather than stalling.
        // More of the same series is progress, not a dead end, unless a chip hides it.
        if !joinedWhole || filter.hasActiveFilters { barren += 1 }
        guard barren < Self.emptyPageBudget,
              let pagination, pagination.current < pagination.total else { return }
        page = pagination.current + 1
      } catch {
        guard section == self.section else { return }
        // The footer says it failed and offers Try Again — no toast on top of it.
        paginationFailed = true
        if listsByDateAdded { publishCards() }
        Logger.app.debug("Library section page \(page) failed, keeping loaded cards: \(error)")
        return
      }
    }
  }
 
  // MARK: - Fetching


  private struct PageResult {
    var cards: [MediaCard]
    var pagination: Pagination?
  }

  /// A page past the first, waited for and asked again (twice at most) when every
  /// mirror answers 502–504. The footer keeps its spinner meanwhile.
  private nonisolated static func pageRetryingGateway(_ page: Int,
                                                      of section: LibrarySection,
                                                      using service: VideoContentService) async throws -> PageResult {
    var attempt = 0
    while true {
      do {
        return try await Self.page(page, of: section, using: service)
      } catch {
        guard let delay = GatewayPageRetry.delay(beforeRetry: attempt, after: error) else { throw error }
        try await Task.sleep(for: delay)
        attempt += 1
      }
    }
  }

  private nonisolated static func firstPage(of section: LibrarySection,
                                            using service: VideoContentService) async throws -> PageResult {
    try await page(nil, of: section, using: service)
  }

  private nonisolated static func page(_ page: Int?,
                                       of section: LibrarySection,
                                       using service: VideoContentService) async throws -> PageResult {
    switch section {
    case .watchlist:
      let items = try await WatchingListCache.shared.serials(subscribedOnly: true, using: service)
      return PageResult(cards: items.map { followingCard(for: $0) }, pagination: nil)
    case .unwatched:
      return PageResult(cards: try await continueCards(using: service), pagination: nil)
    case .history:
      let data = try await service.fetchHistory(page: page, perPage: historyPerPage)
      return PageResult(cards: HistoryView.cards(from: data.history), pagination: data.pagination)
    case .downloads, .localBookmarks, .savedTitles:
      // Both are on the device: `DownloadsView` and `loadLocal` own them.
      return PageResult(cards: [], pagination: nil)
    case .folder(let id):
      let data = try await service.fetchBookmarkItems(id: "\(id)", page: page)
      return PageResult(cards: data.items.map { LibrarySectionCatalog.listed(MediaCard($0), in: [id]) },
                        pagination: data.pagination)
    case .allBookmarks:
      return try await allBookmarkCards(page: page, using: service)
    }
  }

  /// A folder's listing carries no `bookmarks`, but the folder it came from is kino.pub's
  /// own word: the card reports those folders, so its menu ticks them before the title
  /// has ever been opened (Sasha, 2026-11-30).
  nonisolated static func listed(_ card: MediaCard, in folders: Set<Int>) -> MediaCard {
    guard !folders.isEmpty else { return card }
    var state = card.reportedState
    state.bookmarkFolderIDs = folders
    return card.withViewerState(state)
  }

  // MARK: - Bookmark membership

  /// A title taken out of the folder on screen — or out of every folder, under All
  /// Bookmarks — leaves the grid now. One added (or put back when kino.pub refused the
  /// removal) shows on the next `activate`.
  private func membershipChanged(itemID: Int, folderIDs: Set<Int>) {
    // The device's own bookmark: `LocalBookmarkStore.records` brings it, no folder changed.
    guard ExternalTitle(itemID: itemID) == nil else { return }
    let stays: Bool
    switch section {
    case .folder(let id): stays = folderIDs.contains(id)
    case .allBookmarks: stays = !folderIDs.isEmpty
    default: return
    }
    guard let key = section.rowKey else { return }
    let listed = cards.filter { $0.itemID == itemID }
    if !stays, !listed.isEmpty {
      for card in listed { store.removeCard(id: card.id, from: key) }
      pagedCards.removeAll { $0.itemID == itemID }
      publishCards()
    } else if stays, listed.isEmpty {
      // Not fetched now: a bookmark added anywhere would refetch every folder. The next
      // `activate` does, as it does after any bookmark change.
      store.invalidate(family: .bookmarks)
    }
  }

  /// `/v1/watching/serials?subscribed=1` — the Library's Following. Unwatched count
  /// lives on `unwatchedEpisodes` (Appearance chrome / tvOS caption); subtitle stays
  /// the original title like every other poster.
  nonisolated static func followingCard(for item: WatchingItem) -> MediaCard {
    let left = item.unwatchedCount.flatMap { $0 > 0 ? $0 : nil }
    return MediaCard(id: item.id,
                     posterURL: item.posters.medium,
                     title: item.localizedTitle,
                     subtitle: item.originalTitle,
                     progress: item.progress,
                     backdropURL: item.posters.wideURL ?? item.posters.big,
                     isSeries: true,
                     viewerState: ViewerState(isFollowing: true),
                     unwatchedEpisodes: left,
                     kinopoiskID: item.kinopoisk)
  }

  /// Every folder's titles, first page of each in parallel, then the same page
  /// number on load-more. Duplicates (a title in two folders) keep the first copy.
  private nonisolated static func allBookmarkCards(page: Int?,
                                                   using service: VideoContentService) async throws -> PageResult {
    let folders = try await service.fetchBookmarks().items
    guard !folders.isEmpty else {
      return PageResult(cards: [], pagination: Pagination(total: 1, current: 1, perpage: 20))
    }
    return try await withThrowingTaskGroup(of: ([MediaCard], Int, Int).self) { group in
      for folder in folders {
        group.addTask {
          let data = try await service.fetchBookmarkItems(id: "\(folder.id)", page: page)
          let current = data.pagination?.current ?? page ?? 1
          let total = data.pagination?.total ?? current
          return (data.items.map { LibrarySectionCatalog.listed(MediaCard($0), in: [folder.id]) }, current, total)
        }
      }
      var seen = Set<Int>()
      var merged: [MediaCard] = []
      var folderIDs: [Int: Set<Int>] = [:]
      var current = page ?? 1
      var total = current
      for try await (cards, pageCurrent, pageTotal) in group {
        current = max(current, pageCurrent)
        total = max(total, pageTotal)
        for card in cards {
          folderIDs[card.itemID, default: []].formUnion(card.viewerState.bookmarkFolderIDs ?? [])
          if seen.insert(card.id).inserted { merged.append(card) }
        }
      }
      // A title in two folders is one card that knows both.
      return PageResult(cards: merged.map { LibrarySectionCatalog.listed($0, in: folderIDs[$0.itemID] ?? []) },
                        pagination: Pagination(total: total, current: current, perpage: 20))
    }
  }

  /// Continue: kino.pub's unfinished films (`/v1/watching/movies`, the reference client's
  /// «Недосмотренные › Фильмы») and unfinished series (`/v1/watching/serials?subscribed=0`)
  /// that are not in Subscriptions — those have their own section (Sasha, 2026-10-17).
  /// 16:9 title artwork (not the episode still), Select plays, subtitle is time remaining.
  nonisolated static func continueCards(using service: VideoContentService) async throws -> [MediaCard] {
    // Hop onto the main actor for `WatchingListCache` (#125).
    try await continueCardsMain(using: service)
  }

  @MainActor
  private static func continueCardsMain(using service: VideoContentService) async throws -> [MediaCard] {
    let watching = WatchingListCache.shared
    async let moviesTask = watching.movies(using: service)
    async let unfinishedTask = watching.serials(subscribedOnly: false, using: service)
    async let followedTask = watching.serials(subscribedOnly: true, using: service)
    let movies = try await moviesTask
    let unfinished = (try? await unfinishedTask) ?? []
    let followed = (try? await followedTask) ?? []
    // The three lists are the section; no `/v1/history` (Sasha, 2026-11-23).
    let titles = WatchingListCache.unfinished(movies: movies, serials: unfinished, followed: followed,
                                              older: ImportedLibrary.currentUnfinished)
    return (titles.movies + titles.serials).map { continueCard(for: $0, history: nil) }
  }

  /// `/v1/watching/*` plus the newest history / local resume point for remaining time.
  nonisolated static func continueCard(for item: WatchingItem,
                                       history: HistoryEntry?,
                                       local: LocalWatchEntry? = nil) -> MediaCard {
    let isSeries = item.type.contains("serial")
    let wide = MediaCard.titleWideArtwork(posters: item.posters)
      ?? MediaCard.titleWideArtwork(posters: history?.item.posters)
      ?? MediaCard.titleWideArtwork(posters: local?.item.posters)
    let progress = history?.progress ?? local?.progress
    let duration = history?.media?.duration.flatMap { $0 >= 60 ? $0 : nil }
      ?? local.flatMap { $0.duration >= 60 ? Int($0.duration) : nil }
    let remaining: String?
    if let progress, let duration {
      remaining = RemainingText(progress: progress, durationSeconds: duration).formatted(.medium)
    } else {
      remaining = nil
    }
    return MediaCard(id: item.id,
                     posterURL: item.posters.medium,
                     title: item.localizedTitle,
                     subtitle: remaining,
                     progress: progress,
                     backdropURL: wide,
                     landscapeImageURL: wide ?? ExternalTitle.wideCover(itemID: item.id, kinopoisk: item.kinopoisk),
                     itemID: item.id,
                     video: history?.media?.number ?? local?.episode ?? (isSeries ? nil : 1),
                     season: history?.isEpisode == true ? history?.media?.snumber : local?.season,
                     mediaID: history?.media?.id,
                     isSeries: isSeries,
                     durationSeconds: duration,
                     primaryAction: .play,
                     kinopoiskID: item.kinopoisk)
  }

  private func subscribeForAuth() {
    authState.$userState.filter({ $0 == .authorized }).first().sink { [weak self] _ in
      Task { await self?.load(force: false) }
    }.store(in: &bag)
  }
}
