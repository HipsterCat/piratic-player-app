//
//  CatalogHubModel.swift
//  Piratic
//
//  What a `CatalogHub`'s page shows: its titles under the page's filter, what is coming, and
//  a company's own facts.
//

import Combine
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

@MainActor
final class CatalogHubModel: ObservableObject {
  typealias Entry = (card: MediaCard, item: MediaItem?)

  let hub: CatalogHub
  private let isGuest: Bool

  @Published private(set) var filter = CatalogHubModel.plainFilter
  @Published private(set) var countries: [Country] = []
  @Published private(set) var cards: [MediaCard] = []
  /// What is still to come, under the filter. Empty for a studio with nothing out yet: all it
  /// has is `cards` then, as on a person's page.
  @Published private(set) var coming: [MediaCard] = []
  /// All of it is in: its number waits for that, or it is seen jumping.
  @Published private(set) var comingIsWhole = false
  /// The first page under the current filter is on its way; what the last one gave stays up.
  @Published private(set) var isLoading = true
  @Published private(set) var isLoadingMore = false
  @Published private(set) var loadFailed = false
  /// TMDB's count, where it counts each title once.
  @Published private(set) var total: Int?
  @Published private(set) var company: CatalogTitlesClient.Company?
  /// A wide picture of the first title, for a page with no logo. The first answer's: a
  /// filter does not change what the page is about.
  @Published private(set) var pictureURL: URL?

  /// Items of the titles that open by themselves, not by a kino.pub id.
  private var items: [Int: MediaItem] = [:]
  private var lists: MergedTitleLists?
  private var loading: Task<Void, Never>?
  /// All that is still to come: those with a day, soonest first, then the undated, most popular first.
  private var ahead: [CatalogTitlesClient.ListTitle] = []
  private var loadedAhead = false
  private var nothingIsOut = false
  /// The titles wait here for what stands over them, so it does not push them down.
  private var settled = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var didStart = false
  private var animeChoice: AnyCancellable?
  /// A studio of anime, by its first titles: its page shows it whole.
  private var isAboutAnime = false
  private var hiddenAnswers = 0

  private var metadata: MetadataService { AppContext.shared.metadataService }

  /// Popularity stands under `watchers`: kino.pub's own orders have no such one.
  private static let plainFilter = LibraryFilter(sort: .watchers, sortDescending: true)
  /// How many titles «Скоро» asks for: a studio's are all there, a genre's are the most awaited.
  private var comingCount: Int { hub.isCompany ? 200 : 40 }
  /// The longest the titles, once here, wait for it. Counted from their answer, not from the
  /// page's opening: a studio nobody has opened lately takes the worker 3–4 s for either.
  private static let comingGrace: Swift.Duration = .milliseconds(1500)

  init(hub: CatalogHub, isGuest: Bool) {
    self.hub = hub
    self.isGuest = isGuest
    animeChoice = NotificationCenter.default.publisher(for: AnimeVisibility.didChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self, didStart else { return }
        reload()
      }
  }

  func start() async {
    guard !didStart else { return }
    didStart = true
    reload()
    async let ahead: Void = loadComing()
    async let facts: Void = loadCompany()
    async let places: Void = loadCountries()
    _ = await (ahead, facts, places)
  }

  func route(for card: MediaCard) -> Route {
    .detailsById(card.itemID, card: card)
  }

  func item(for card: MediaCard) -> MediaItem? { items[card.id] }

  /// «🇺🇸 Burbank, California»; the country alone where TMDB has no address.
  var place: String? {
    guard let company else { return nil }
    let flag = company.country.map(WhereToWatchPreferences.flag)
    let name = company.headquarters
      ?? company.country.map { AppLanguage.lookupLocale.localizedString(forRegionCode: $0) ?? $0 }
    let line = [flag, name].compactMap { $0 }.joined(separator: " ")
    return line.isEmpty ? nil : line
  }

  // MARK: Titles

  func reload() {
    loading?.cancel()
    isLoading = true
    isLoadingMore = false
    loadFailed = false
    if nothingIsOut {
      guard loadedAhead else {
        Task { await loadComing() }
        return
      }
      isLoading = false
      showAhead()
      return
    }
    let released = hub.released(filter, countries: pickedCountries)
    let lists = MergedTitleLists(paths: released.map(\.path), order: order, page: page)
    self.lists = lists
    // Two lists of one kind overlap, and TMDB counts a title in each.
    let countsOnce = Set(released.map(\.isSeries)).count == released.count
    loading = Task { [weak self] in
      let titles = await lists.next()
      await self?.comingSettled()
      guard !Task.isCancelled, let self else { return }
      if let titles, let path = released.first?.path {
        isAboutAnime = isAboutAnime || AnimeVisibility.isAboutAnime(path, firstPage: titles)
      }
      isLoading = false
      guard let titles else {
        loadFailed = true
        cards = []
        total = nil
        showAhead()
        return
      }
      if hub.isCompany, !filter.hasActiveFilters, titles.isEmpty, lists.reachedEnd {
        nothingIsOut = true
        isLoading = !loadedAhead
        showAhead()
        return
      }
      cards = keep(titles, after: [])
      hiddenAnswers = 0
      if cards.isEmpty { loadPastHidden() }
      total = countsOnce ? lists.total : nil
      showAhead()
      if pictureURL == nil, !hub.isCompany, let first = titles.first {
        pictureURL = metadata.images.url(.backdrop, tmdb: first.key, width: 1280)
      }
    }
  }

  func loadMore(after card: MediaCard) {
    guard card.id == cards.last?.id else { return }
    loadMore()
  }

  func loadMore() {
    guard !isLoading, !isLoadingMore, let lists, !lists.reachedEnd else { return }
    isLoadingMore = true
    loadFailed = false
    loading = Task { [weak self] in
      let titles = await lists.next()
      guard !Task.isCancelled, let self else { return }
      isLoadingMore = false
      if let titles {
        let fresh = keep(titles, after: cards)
        cards += fresh
        if fresh.isEmpty { loadPastHidden() } else { hiddenAnswers = 0 }
      } else {
        loadFailed = true
      }
    }
  }

  /// All of an answer was hidden anime: the page asks again only on a new last card. A few in
  /// a row at most, or «Animation» from Japan would be read to its end for nothing.
  private func loadPastHidden() {
    guard hidesAnime, hiddenAnswers < 8 else { return }
    hiddenAnswers += 1
    loadMore()
  }

  var pagination: PaginationState {
    guard !cards.isEmpty else { return .idle }
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: cards.count) }
    if loadFailed { return PaginationState(phase: .failed, loadedCount: cards.count) }
    if lists?.reachedEnd == true { return PaginationState(phase: .complete, loadedCount: cards.count) }
    return .idle
  }

  private var order: MergedTitleLists.Order {
    switch filter.sort {
    case .year: .date(descending: filter.sortDescending)
    case .rating: .rating(descending: filter.sortDescending)
    default: .popularity
    }
  }

  private var page: @MainActor (String, Int) async -> CatalogTitlesClient.ListPage? {
    let client = metadata.catalogTitles
    return { path, number in await client?.tmdbListPage(path, page: number) }
  }

  private var hidesAnime: Bool {
    guard AnimeVisibility.isHidden, !isAboutAnime else { return false }
    return hub.released(Self.plainFilter, countries: []).allSatisfy { AnimeVisibility.hides(inList: $0.path) }
      && !AnimeVisibility.asksForAnime(filter)
  }

  private func keep(_ titles: [CatalogTitlesClient.ListTitle], after shown: [MediaCard]) -> [MediaCard] {
    let titles = hidesAnime ? titles.filter { !$0.isAnime } : titles
    let seen = Set(shown.map(\.id))
    let entries = HomeCatalog.listEntries(titles, images: metadata.images, isGuest: isGuest)
      .filter { !seen.contains($0.card.id) }
    for entry in entries { items[entry.card.id] = entry.item }
    return entries.map(\.card)
  }

  // MARK: Around them

  private func loadComing() async {
    let order: MergedTitleLists.Order = hub.isCompany ? .date(descending: false) : .popularity
    let dated = MergedTitleLists(paths: hub.coming().map(\.path), order: order, page: page)
    let unvoted = MergedTitleLists(paths: hub.unvoted().map(\.path), order: .popularity, page: page)
    // The first page of each, which the titles wait for; the rest follows.
    async let first = dated.next()
    async let second = unvoted.next()
    let (firstDays, firstAnnounced) = await (first, second)
    comingIsWhole = false
    defer {
      comingIsWhole = true
      settle()
    }
    guard firstDays != nil || firstAnnounced != nil else {
      if nothingIsOut {
        isLoading = false
        loadFailed = true
      }
      return
    }
    var days = firstDays ?? []
    var announced = Self.undated(firstAnnounced)
    loadedAhead = true
    if nothingIsOut { isLoading = false }
    setAhead(days, announced)
    settle()
    let known = days.count + announced.count
    while days.count < comingCount, !dated.reachedEnd, let more = await dated.next() { days += more }
    while days.count + announced.count < comingCount, !unvoted.reachedEnd, let more = await unvoted.next() {
      announced += Self.undated(more)
    }
    // All at once, and only if there was more.
    if days.count + announced.count > known { setAhead(days, announced) }
  }

  private func setAhead(_ days: [CatalogTitlesClient.ListTitle], _ announced: [CatalogTitlesClient.ListTitle]) {
    // A studio's announced film is news before it has a poster; in a genre it is noise.
    ahead = hub.isCompany
      ? days.filter { !$0.isReleased() } + announced
      : HomeCatalog.guestShown(days, coming: true, hidesAnime: false)
    showAhead()
  }

  private static func undated(_ titles: [CatalogTitlesClient.ListTitle]?) -> [CatalogTitlesClient.ListTitle] {
    (titles ?? []).filter { $0.releaseDay == nil }
  }

  /// What is to come, under the filter picked.
  private func showAhead() {
    let countries = pickedCountries
    let shown = ahead.filter { CatalogHub.keepsComing($0, under: filter, countries: countries) }
    guard nothingIsOut else {
      coming = Array(keep(shown, after: []).prefix(comingCount))
      return
    }
    coming = []
    cards = keep(Self.inOrder(shown, filter), after: [])
    total = cards.count
  }

  /// The undated stand last in either direction, as in TMDB's own lists.
  static func inOrder(_ titles: [CatalogTitlesClient.ListTitle],
                      _ filter: LibraryFilter) -> [CatalogTitlesClient.ListTitle] {
    guard filter.sort == .year else {
      return titles.sorted { ($0.row?.popularity ?? 0) > ($1.row?.popularity ?? 0) }
    }
    let dated = titles.filter { $0.releaseDay != nil }.sorted {
      let (a, b) = ($0.releaseDay ?? "", $1.releaseDay ?? "")
      return filter.sortDescending ? a > b : a < b
    }
    return dated + undated(titles)
  }

  private var pickedCountries: [String] {
    let codes = filter.countryIDs.union(filter.countryID.map { [$0] } ?? [])
    return countries.filter { codes.contains($0.id) }.compactMap(CountryFlag.code(forCountry:))
  }

  private func comingSettled() async {
    guard !settled else { return }
    Task {
      try? await Task.sleep(for: Self.comingGrace)
      settle()
    }
    await withCheckedContinuation { waiting.append($0) }
  }

  private func settle() {
    settled = true
    waiting.forEach { $0.resume() }
    waiting = []
  }

  private func loadCompany() async {
    guard let id = hub.tmdbID else { return }
    company = await metadata.catalogTitles?.company(id: id, isNetwork: hub.kind == .network)
  }

  private func loadCountries() async {
    guard offersCountryFilter else { return }
    countries = await KinoPubConfig.load()?.countries.filter { CountryFlag.code(forCountry: $0) != nil } ?? []
  }
}

extension CatalogHubModel: FilterBarDriver {
  /// By kino.pub's ids, which the filter holds (`SearchResultsFilter`).
  private static let allGenres: [(genre: String, media: MediaGenre)] = GenreVocabulary.tmdbGenres.compactMap { genre in
    GenreVocabulary.kinopubIDs(ofGenre: genre.id).first.map { (genre.id, MediaGenre(id: $0, title: genre.name.ru)) }
  }.sorted { $0.1.title.localizedCaseInsensitiveCompare($1.1.title) == .orderedAscending }

  var genres: [MediaGenre] {
    Self.allGenres.filter { hub.kind != .genre || $0.genre != hub.key }.map(\.media)
  }

  /// TMDB tells films from series and nothing finer; a mere network has series alone.
  var filterTypes: [MediaType] { hub.showsSeriesAlone ? [.serial] : [.movie, .serial] }
  var offersCountryFilter: Bool { hub.kind != .country }
  var offersQualityFilter: Bool { false }
  var ratingFilter: LibraryRatingFilter { .tmdb }

  var sortOrders: [MediaSortOrder] { [.watchers, .year, .rating] }
  func sortTitleKey(_ order: MediaSortOrder) -> String {
    switch order {
    case .watchers: "Sort_Popularity"
    case .rating: "Sort_TmdbRating"
    default: order.titleKey
    }
  }
  func sortHasDirection(_ order: MediaSortOrder) -> Bool { order != .watchers }

  func update(_ transform: (inout LibraryFilter) -> Void) {
    var updated = filter
    transform(&updated)
    guard updated != filter else { return }
    filter = updated
    reload()
  }

  /// The filters alone; the sort stays, as in the library.
  func clearFilters() {
    update { $0 = LibraryFilter(sort: $0.sort, sortDescending: $0.sortDescending) }
  }
}
