//
//  TitleSearch.swift
//  Piratic
//
//  Search that needs no source: films, series and people from TMDB (with Trakt's hits) through
//  the worker's `/v1/search`, and what is current right now (`/v1/search/trending`: TMDB, IMDb's
//  STARmeter and charts, Trakt) for the empty field — in place of the six fixed starters
//  («Нолан»…), Sasha 2026-12-05.
//

import SwiftUI
import PiraticUI
import PiraticMedia
import PiraticMetadata
import KinoPubBackend

/// One search for the whole window: the Search page without kino.pub and the field's drop-down
/// both read it, so the drop-down's quick results and the page are the same answer.
///
/// Nothing is kept: a query lives as long as the field holds it, and only the first page is
/// asked until the grid is scrolled to its end (at most `maxPages`).
@MainActor
@Observable
final class TitleSearch {
  static let shared = TitleSearch()

  /// One service's own search for its tab (`SearchTab`); nil is TMDB with Trakt's hits.
  private let source: String?
  /// A search nobody scrolls far: five pages of twenty are a hundred results. A source's own
  /// tab goes as far as the worker pages (`SearchTabs`).
  private let maxPages: Int

  init(source: String? = nil, maxPages: Int = 5) {
    self.source = source
    self.maxPages = maxPages
  }

  struct Person: Identifiable, Hashable {
    let id: Int
    let name: String
    /// What they are known for (the best known title), or their trade.
    let caption: String?
    let photoURL: URL?
    let department: String?

    var mediaPerson: MediaPerson {
      MediaPerson(name: name, role: department == "Directing" ? .director : .actor,
                  photoURL: photoURL, tmdbPersonId: id)
    }
  }

  private(set) var query = ""
  private(set) var people: [Person] = []
  private(set) var cards: [MediaCard] = []
  /// The query `people` and `cards` answer — they stay up while the next one loads.
  private(set) var answeredQuery = ""
  private(set) var isLoading = false
  private(set) var loadFailed = false
  private(set) var reachedEnd = false
  /// The source has pages past the last one asked (`maxPages`).
  private(set) var isCut = false
  /// How many titles the whole answer holds, by its source's estimate; nil when it does not say.
  private(set) var foundTitles: Int?
  /// Кинопаб's own rows were in when this answer was shown, so the exact match among them can
  /// lead it. Later ones would push down what is already being read (`UnifiedSearch.merge`).
  private(set) var kinopubWasIn = false
  /// The viewer's own titles as they were when this answer was shown (`KnownTitles`).
  private(set) var known = KnownTitles()
  /// Waits for Кинопаб's rows for a query; true once they are in. Nil where nothing is mixed in.
  @ObservationIgnored private var awaitKinopub: (@MainActor (String) async -> Bool)?

  /// The one title a pasted link named: the page opens it by itself (`OpensLinkedTitle`).
  private(set) var linkedCard: MediaCard?
  /// The link whose title was opened. Back or Forward to its results only shows them.
  @ObservationIgnored private var openedLink: String?

  private(set) var trendingPeople: [Person] = []
  private(set) var trendingCards: [MediaCard] = []
  private(set) var trendingFailed = false

  /// The title page each card opens with, and its TMDB key (`movie/603`).
  private var items: [Int: MediaItem] = [:]
  private var keys: [Int: String] = [:]
  /// The page each card came on and its names, for `UnifiedSearch`.
  private var pages: [Int: Int] = [:]
  private var names: [Int: [String]] = [:]
  /// Each card's genres (genres.json ids), for `SearchResultsFilter`.
  private var genres: [Int: Set<String>] = [:]
  /// Which results kino.pub has, by TMDB key — the worker's catalogue (`/v1/title`), so it
  /// answers while kino.pub's own API is down. `checkedKeys`: keys the worker has answered
  /// for, there or not. Kept for the launch (keys only, a few hundred at most), never saved.
  private(set) var links: [String: CatalogTitle] = [:]
  private(set) var checkedKeys: Set<String> = []
  private var nextPage = 1
  private var searchTask: Task<Void, Never>?
  private var trendingTask: Task<Void, Never>?
  private var trendingLoaded = false
  /// What «Скрыть аниме» said when they were loaded.
  private var trendingHidesAnime = false

  func item(for card: MediaCard) -> MediaItem? { items[card.id] }

  /// The worker's row of a found title Kinopub has, by its Kinopub id.
  func linkedTitle(kinopubID: Int) -> CatalogTitle? {
    links.values.first { $0.kinopubIDs.contains(kinopubID) }
  }

  static let typingPause: Swift.Duration = .milliseconds(250)

  /// Follows the field. A short pause in typing asks; a new letter cancels the question.
  /// `pause` is zero for a query submitted whole (the Mac's Return). `kinopub` holds the first
  /// page until Кинопаб's rows can be mixed into it.
  func update(query raw: String, pause: Swift.Duration = TitleSearch.typingPause,
              kinopub: (@MainActor (String) async -> Bool)? = nil) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    awaitKinopub = kinopub
    guard trimmed != query else { return }
    query = trimmed
    searchTask?.cancel()
    nextPage = 1
    reachedEnd = false
    loadFailed = false
    linkedCard = nil
#if os(macOS)
    // The Mac's field empties by itself when another place is opened.
    if !trimmed.isEmpty, trimmed != openedLink { openedLink = nil }
#else
    openedLink = nil
#endif
    guard !trimmed.isEmpty else {
      people = []
      cards = []
      answeredQuery = ""
      isLoading = false
      return
    }
    isLoading = true
    searchTask = Task { [weak self] in
      if pause > .zero { try? await Task.sleep(for: pause) }
      guard !Task.isCancelled else { return }
      await self?.load(page: 1, for: trimmed)
    }
  }

  /// Forgets the last answer: a tab opened again on another text starts empty instead of
  /// showing what it found for the old one.
  func reset() {
    update(query: "")
  }

  /// The next page, once the grid has shown its last card.
  func loadMore(after card: MediaCard) {
    guard card.id == cards.last?.id, !isLoading, !reachedEnd, !query.isEmpty, answeredQuery == query else { return }
    let page = nextPage
    let asked = query
    isLoading = true
    searchTask = Task { [weak self] in await self?.load(page: page, for: asked) }
  }

  /// The next page of an answered query: the signed-in page asks this for TMDB beside
  /// kino.pub's own next page once its merged list reaches its end.
  func loadNextPage() {
    guard let last = cards.last else { return }
    loadMore(after: last)
  }

  var canLoadMore: Bool { !reachedEnd && !query.isEmpty && answeredQuery == query }

  /// TMDB's answer for what is typed, as `UnifiedSearch` reads it.
  var hits: [UnifiedSearch.Hit] {
    cards.map { card in
      UnifiedSearch.Hit(card: card, key: keys[card.id] ?? "", page: pages[card.id] ?? 1,
                        names: names[card.id] ?? [card.title], genreIDs: genres[card.id] ?? [])
    }
  }

  func retry() {
    let asked = query
    guard !asked.isEmpty else { return }
    let page = answeredQuery == asked ? nextPage : 1
    isLoading = true
    loadFailed = false
    searchTask = Task { [weak self] in await self?.load(page: page, for: asked) }
  }

  private func load(page: Int, for asked: String) async {
    let metadata = AppContext.shared.metadataService
    guard let lookup = metadata.catalogTitles else {
      isLoading = false
      loadFailed = true
      return
    }
    let result = await lookup.search(asked, page: page, source: source)
    guard !Task.isCancelled, asked == query else { return }
    guard let result else {
      isLoading = false
      loadFailed = true
      return
    }
    linkKinopub(result.titles.map(\.key))
    if page == 1 {
      // The last answer stays up meanwhile. A link names its title: nothing to rank.
      var wasIn = false
      if let awaitKinopub, !ServiceCatalog.namesOneTitle(asked) { wasIn = await awaitKinopub(asked) }
      guard !Task.isCancelled, asked == query else { return }
      kinopubWasIn = wasIn
      known = source == nil ? KnownTitles.current() : KnownTitles()
    }
    isLoading = false
    loadFailed = false
    if page == 1 {
      cards = []
      emptyPages = 0
      people = result.people.map { Self.person($0, images: metadata.images) }
      answeredQuery = asked
      foundTitles = source == nil
        ? result.totalResults.map { max(result.titles.count, $0 - result.people.count) } : nil
    }
    var seen = Set(cards.map(\.id))
    let shown = cards.count
    for title in result.catalog {
      guard let id = title.kinopubIDs.first, seen.insert(id).inserted else { continue }
      let card = UnifiedSearch.linkedCard(MediaCard(id: id, posterURL: "", title: ""), title: title,
                                          kinopubID: id, images: metadata.images)
      cards.append(card)
      keys[id] = title.query
      links[title.query] = title
      pages[id] = page
      genres[id] = Set(title.genres)
      names[id] = [card.title, card.originalTitle].compactMap { $0 }
    }
    for title in result.titles {
      let entry = HomeCatalog.guestEntry(title, images: metadata.images)
      guard seen.insert(entry.card.id).inserted else { continue }
      cards.append(entry.card)
      items[entry.card.id] = entry.item
      keys[entry.card.id] = title.key
      pages[entry.card.id] = page
      genres[entry.card.id] = title.genreIDs
      names[entry.card.id] = [title.title, title.originalTitle].compactMap { $0 }
    }
    if page == 1, source == nil {
      // What links came while Кинопаб was waited for count; later ones would move the rows.
      var own = known
      for (id, key) in keys where links[key]?.kinopubIDs.contains(where: { own.contains($0) }) == true { own.add(id) }
      known = own
      cards = UnifiedSearch.knownFirst(cards, query: asked, names: { names[$0.id] ?? [$0.title] },
                                       isKnown: { own.contains($0.id, names: names[$0.id] ?? [$0.title], year: $0.year) })
    }
    if ServiceCatalog.namesOneTitle(asked), openedLink != asked {
      // A title added to Кинопаб today is not in the worker's catalogue yet: its page knows it.
      linkedCard = cards.first ?? ServiceCatalog.kinopubID(inLink: asked).map { MediaCard(id: $0, posterURL: "", title: "") }
    }
    nextPage = page + 1
    let lastPage = min(result.totalPages, maxPages)
    isCut = result.totalPages > maxPages
    guard source != nil else {
      reachedEnd = nextPage > lastPage || (result.titles.isEmpty && result.people.isEmpty)
      return
    }
    // A service's page can hold nothing we can open (TMDB lacks its titles) with more after
    // it. No new card means no card to scroll to, so the next page is asked here, a few only.
    emptyPages = cards.count > shown ? 0 : emptyPages + 1
    reachedEnd = nextPage > lastPage || emptyPages > Self.emptyPagesLimit
    if emptyPages > 0, !reachedEnd {
      isLoading = true
      await load(page: nextPage, for: asked)
    }
  }

  /// Pages a filter or a sort is applied over before the grid is scrolled: what narrows or
  /// orders the first twenty alone would leave a near-empty grid with nothing to scroll.
  private static let filteredPages = 5

  /// The next page while a filter or a sort is on and fewer than `filteredPages` are in.
  func fillForFilter() {
    guard canLoadMore, !isLoading, !loadFailed, nextPage <= Self.filteredPages else { return }
    loadNextPage()
  }

  /// Pages in a row that added no card.
  private var emptyPages = 0
  private static let emptyPagesLimit = 2

  /// Once a launch: the worker refreshes the list every few hours.
  func loadTrending() {
    let hidesAnime = AnimeVisibility.isHidden
    guard !trendingLoaded || trendingHidesAnime != hidesAnime, trendingTask == nil else { return }
    trendingTask = Task { [weak self] in
      guard let self else { return }
      let metadata = AppContext.shared.metadataService
      let answer = await metadata.catalogTitles?.searchTrending()
      trendingTask = nil
      guard let answer else {
        trendingFailed = true
        return
      }
      trendingFailed = false
      trendingLoaded = true
      trendingPeople = answer.people.map { Self.person($0, images: metadata.images) }
      trendingHidesAnime = hidesAnime
      let titles = hidesAnime ? answer.titles.filter { !$0.isAnime } : answer.titles
      trendingCards = titles.map { title in
        let entry = HomeCatalog.guestEntry(title, images: metadata.images)
        items[entry.card.id] = entry.item
        keys[entry.card.id] = title.key
        return entry.card
      }
    }
  }

  /// One worker round for a page's keys; the page does not wait for it.
  private func linkKinopub(_ newKeys: [String]) {
    let wanted = Array(Set(newKeys.filter { !$0.isEmpty && !checkedKeys.contains($0) }))
    guard !wanted.isEmpty, let lookup = AppContext.shared.metadataService.catalogTitles else { return }
    Task { [weak self] in
      guard let found = await lookup.byTMDB(wanted) else { return }
      guard let self else { return }
      for key in wanted {
        guard let title = found[key], let id = title.kinopubIDs.first else { continue }
        // Before the card changes its address: the poster drawn by the TMDB id stays up.
        ArtworkSizes.noteSameTitle(tmdb: key, kinopub: id)
        links[key] = title
      }
      checkedKeys.formUnion(wanted)
    }
  }

  /// The page of the title the pasted link named, once for a link.
  func takeLinkedRoute(signedIn: Bool) async -> Route? {
    guard let card = linkedCard else { return nil }
    let asked = query
    linkedCard = nil
    // Known by its Кинопаб id alone: without Кинопаб there is nothing to open.
    guard signedIn || cards.contains(where: { $0.id == card.id }) else { return nil }
    let route = await route(for: card, signedIn: signedIn)
    guard asked == query else { return nil }
    openedLink = asked
    return route
  }

  /// Where a card leads: with kino.pub connected, its kino.pub page when kino.pub has the
  /// title; otherwise the TMDB title page the guest rows open.
  func route(for card: MediaCard, signedIn: Bool) async -> Route {
    if card.id > 0 { return .detailsById(card.id) }
    if signedIn, let key = keys[card.id], let id = links[key]?.kinopubIDs.first {
      return .detailsById(id)
    }
    if signedIn, let key = keys[card.id], !checkedKeys.contains(key),
       let found = await AppContext.shared.metadataService.catalogTitles?.byTMDB([key])?[key],
       let id = found.kinopubIDs.first {
      links[key] = found
      return .detailsById(id)
    }
    return items[card.id].map { Route.details($0) } ?? .detailsById(card.id)
  }

  static func person(_ person: CatalogTitlesClient.SearchPerson, images: TitleImageRoute) -> Person {
    let trade: String? = switch person.department {
    case "Directing": "Director".localized
    case "Acting": "Actor".localized
    default: nil
    }
    return Person(id: person.id, name: person.name, caption: person.knownFor.first ?? trade,
                  photoURL: TMDBImageURL.url(path: person.profilePath, size: .profileW185, proxyBase: images.baseURL),
                  department: person.department)
  }
}

/// A pasted link names one title, so its page opens without a tap (Sasha 2027-01-01). Back leads
/// to the results with the title's card. Goes on the search page, `search` being the open tab's.
struct OpensLinkedTitle: ViewModifier {
  let search: TitleSearch
  let signedIn: Bool
  @Environment(NavigationState.self) private var navigationState

  func body(content: Content) -> some View {
    content.onChange(of: search.linkedCard?.id) { _, id in
      guard id != nil else { return }
      Task {
        guard let route = await search.takeLinkedRoute(signedIn: signedIn),
              navigationState.selectedTab == .search, navigationState.searchRoutes.isEmpty else { return }
        navigationState.push(route)
      }
    }
  }
}

/// One answer for a typed query with kino.pub connected (Sasha 2026-12-13: «искать через тмдб
/// по умолчанию подмешивая результаты кинопаба»): TMDB's results in TMDB's order, each that
/// kino.pub has as its kino.pub card, the rest as TMDB's, unmarked: other sources play them too
/// (Sasha, 2026-12-23); then what kino.pub found that TMDB did not (a Russian show TMDB
/// misses). Page by page — TMDB's page 1, kino.pub's extras from its page 1, TMDB's page 2… —
/// so a page that arrives only adds at the end, never moves what is on screen.
///
/// What kino.pub alone has and is named exactly as typed stands with TMDB's exact matches, not
/// under everything that shares a word («Музыкальный ринг» was the seventh of seven, Sasha
/// 2027-01-01). The worker already puts TMDB's exact names first (`exactFirst`).
///
/// On the first page the viewer's own titles go over strangers that match as well (`KnownTitles`).
///
/// Matched by TMDB id through the worker's catalogue; by name and year when the worker
/// holds no link (a kino.pub card it has not matched yet).
enum UnifiedSearch {
  struct Hit {
    let card: MediaCard
    /// `movie/603`.
    let key: String
    let page: Int
    let names: [String]
    var genreIDs: Set<String> = []
  }

  struct KinopubEntry {
    let card: MediaCard
    let names: [String]
    let year: Int?
    /// Came after the answer was shown: it only adds at the end, whatever its name.
    var isLate = false
  }

  /// `tmdbFinished`: TMDB has no further page (or failed). Until then kino.pub's extras of a
  /// page TMDB has not answered yet wait: shown first, TMDB's hits of that page would land
  /// above them and push them down. `query` is what an exact match is exact to.
  static func merge(query: String = "",
                    hits: [Hit],
                    links: [String: CatalogTitle],
                    kinopub: [KinopubEntry],
                    kinopubPageSize: Int = 20,  // `LibraryCatalog.searchPageSize`
                    tmdbFinished: Bool = true,
                    known: KnownTitles = KnownTitles(),
                    images: TitleImageRoute = TitleImageRoute(baseURL: nil)) -> [MediaCard] {
    let byID = Dictionary(kinopub.map { ($0.card.id, $0) }, uniquingKeysWith: { first, _ in first })
    var placed = Set<Int>()
    var out: [MediaCard] = []
    let tmdbPages = hits.map(\.page).max() ?? 0
    let kinopubPages = kinopub.isEmpty ? 0 : (kinopub.count - 1) / kinopubPageSize + 1
    let lastPage = tmdbFinished ? max(tmdbPages, kinopubPages) : tmdbPages
    guard lastPage > 0 else { return [] }
    let wanted = normalize(query)
    let isExact = { (names: [String]) in !wanted.isEmpty && names.contains { normalize($0) == wanted } }
    /// Where the first page's exact matches end.
    var exactEnd = 0
    /// The first page's cards by id: every name of theirs, and which are the viewer's own.
    var names: [Int: [String]] = [:]
    var own = Set<Int>()
    /// A row that came late says nothing: the page is being read.
    let isOwn = { (entry: KinopubEntry) in
      !entry.isLate && known.contains(entry.card.id, names: entry.names, year: entry.year)
    }
    for page in 1...lastPage {
      for hit in hits where hit.page == page {
        if let title = links[hit.key], let first = title.kinopubIDs.first {
          // Any of its kino.pub cards (a film's 3D copy) already up: one card for the title.
          guard !title.kinopubIDs.contains(where: placed.contains) else { continue }
          if title.kinopubIDs.contains(where: { byID[$0].map(isOwn) ?? false }) { own.insert(hit.card.id) }
          placed.formUnion(title.kinopubIDs)
          let id = title.kinopubIDs.first(where: { byID[$0] != nil }) ?? first
          out.append(byID[id]?.card ?? linkedCard(hit.card, title: title, kinopubID: id, images: images))
        } else if let entry = nameMatch(hit, in: kinopub, placed: placed) {
          if isOwn(entry) { own.insert(hit.card.id) }
          placed.insert(entry.card.id)
          out.append(entry.card)
        } else {
          out.append(hit.card)
        }
        guard page == 1, let shown = out.last?.id else { continue }
        names[shown] = hit.names
        if own.contains(hit.card.id) || known.contains(hit.card.id, names: hit.names, year: hit.card.year) { own.insert(shown) }
        if isExact(hit.names) { exactEnd = out.count }
      }
      let pageEntries = kinopub.enumerated()
        .filter { $0.offset / kinopubPageSize + 1 == page }
        .map(\.element)
      for entry in pageEntries where !placed.contains(entry.card.id) {
        placed.insert(entry.card.id)
        if page == 1 {
          names[entry.card.id] = entry.names
          if isOwn(entry) { own.insert(entry.card.id) }
        }
        if page == 1, !entry.isLate, isExact(entry.names) {
          out.insert(entry.card, at: exactEnd)
          exactEnd += 1
        } else {
          out.append(entry.card)
        }
      }
      if page == 1, !own.isEmpty {
        out = knownFirst(out, query: query, names: { names[$0.id] ?? [] }, isKnown: { own.contains($0.id) })
      }
    }
    return out
  }

  /// `KnownTitles.first` for cards, `names` being every name a card's title has.
  static func knownFirst(_ cards: [MediaCard], query: String, names: (MediaCard) -> [String],
                         isKnown: (MediaCard) -> Bool) -> [MediaCard] {
    let wanted = normalize(query)
    guard !wanted.isEmpty else { return cards }
    return KnownTitles.first(cards, isKnown: isKnown,
                             isExact: { names($0).contains { normalize($0) == wanted } },
                             matches: { SearchSuggestion.matches(query, in: names($0)) })
  }

  /// A kino.pub card of the same name within a year (kino.pub dates a series by its first
  /// season, TMDB by its premiere — they differ by one now and then).
  private static func nameMatch(_ hit: Hit, in kinopub: [KinopubEntry], placed: Set<Int>) -> KinopubEntry? {
    let wanted = Set(hit.names.map(normalize).filter { !$0.isEmpty })
    guard !wanted.isEmpty, let year = hit.card.year else { return nil }
    return kinopub.first { entry in
      guard !placed.contains(entry.card.id), let other = entry.year, abs(other - year) <= 1 else { return false }
      return entry.names.contains { wanted.contains(normalize($0)) }
    }
  }

  /// A TMDB result kino.pub has but whose card is not among kino.pub's own hits: kino.pub's
  /// id, name and poster, the scores the worker holds.
  static func linkedCard(_ card: MediaCard, title: CatalogTitle, kinopubID: Int,
                         images: TitleImageRoute) -> MediaCard {
    let poster = images.url(.poster, kinopubID: kinopubID, imdb: nil, width: PersonFilmography.posterPixelWidth)?
      .absoluteString ?? card.posterURL
    let name = title.title?.ru.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } ?? card.title
    let original = title.title?.original.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    let genres = title.genres.compactMap { GenreVocabulary.genre(id: $0) }
    var linked = MediaCard(
      id: kinopubID,
      posterURL: poster,
      title: name,
      scores: MediaScores(
        imdb: title.ratings["imdb"]?.value, imdbVotes: title.ratings["imdb"]?.votes,
        kinopoisk: title.ratings["kinopoisk"]?.value, kinopoiskVotes: title.ratings["kinopoisk"]?.votes,
        tmdb: card.scores.tmdb, tmdbVotes: card.scores.tmdbVotes
      ),
      isSeries: title.kind.map { $0 == "show" } ?? card.isSeries,
      year: title.year ?? card.year,
      yearEnd: card.yearEnd,
      genres: genres.isEmpty ? card.genres : genres,
      country: card.country,
      primaryAction: .openDetail,
      originalTitle: original
    )
    linked.releaseDate = card.releaseDate
    linked.listFacts = card.listFacts
    return linked
  }

  /// A kino.pub listing card with the names matching reads.
  static func entry(_ item: MediaItem, images: TitleImageRoute, isLate: Bool = false) -> KinopubEntry {
    KinopubEntry(card: PersonFilmography.kinopubCard(item, images: images),
                 names: [item.title, item.localizedTitle, item.originalTitle],
                 year: item.year > 0 ? item.year : nil,
                 isLate: isLate)
  }

  static func normalize(_ name: String) -> String {
    name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "ru"))
      .replacingOccurrences(of: "ё", with: "е")
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}

#if !os(tvOS)
#if !os(macOS)
/// The empty field's suggestions: people and titles current right now, each opening its page in
/// one tap. Under typed text the page itself answers. The Mac's are `MacSearchSection.current`.
struct TitleSearchSuggestions: View {
  let text: String

  @Environment(NavigationState.self) private var navigationState
  @EnvironmentObject private var authState: AuthState
  private var search: TitleSearch { .shared }

  var body: some View {
    if text.trimmingCharacters(in: .whitespaces).isEmpty {
      if !search.trendingPeople.isEmpty {
        Section("Search_TrendingPeople") {
          ForEach(search.trendingPeople.prefix(5)) { person in personRow(person) }
        }
      }
      if !search.trendingCards.isEmpty {
        Section("Search_TrendingTitles") {
          ForEach(search.trendingCards.prefix(5)) { card in titleRow(card) }
        }
      }
    }
  }

  private func personRow(_ person: TitleSearch.Person) -> some View {
    Button {
      open(.person(person.mediaPerson))
    } label: {
      SearchSuggestionRow(title: person.name, caption: person.caption) {
        CastAvatarView(name: person.name, photoURL: person.photoURL, style: .circle,
                       diameter: SearchSuggestionPoster.side)
      }
    }
  }

  private func titleRow(_ card: MediaCard) -> some View {
    Button {
      let signedIn = authState.phase == .signedIn
      Task { open(await search.route(for: card, signedIn: signedIn)) }
    } label: {
      SearchSuggestionRow(title: card.title, caption: card.suggestionCaption) {
        SearchSuggestionPoster(url: URL(string: card.coverURL))
      }
    }
  }

  private func open(_ route: Route) {
    navigationState.enterSearch()
    navigationState.push(route)
  }
}
#endif

extension MediaCard {
  /// «2010 · Сериал»: the year and, for a series, that it is one.
  var suggestionCaption: String? {
    let parts = [year.map(String.init), isSeries ? "Kind_series_One".localized : nil].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// Picture, then the name over its one grey line: every row the same two lines, one line
/// each, the picture clear of the words.
struct SearchSuggestionRow<Icon: View>: View {
  let title: String
  let caption: String?
  @ViewBuilder let icon: () -> Icon

  var body: some View {
    HStack(spacing: 10) {
      icon()
      VStack(alignment: .leading, spacing: 1) {
        Text(verbatim: title)
          .lineLimit(1)
        if let caption {
          Text(verbatim: caption)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
    }
    .padding(.leading, 2)
  }
}

struct SearchSuggestionPoster: View {
  let url: URL?
  static let side: CGFloat = 28

  var body: some View {
    ZStack {
      if let colors = url.flatMap(Artwork.colors(for:)) {
        ArtworkColorMesh(colors: colors, brightness: ArtworkColorMesh.placeholderBrightness)
      } else {
        ArtworkPlate()
      }
      // The results' poster of the same title stands in while this one loads, and the reverse
      // (`CatalogMediaRow`).
      FallbackRemoteImage(urls: [url].compactMap(\.self),
                          size: CGSize(width: Self.side * 2 / 3, height: Self.side),
                          paintsFromMemory: true, paintsAnySize: true, fadesInFetched: true)
    }
    .frame(width: Self.side * 2 / 3, height: Self.side)
    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    // A poster is narrower than a portrait: the same box, so the names line up.
    .frame(width: Self.side)
  }
}

#if os(iOS) || os(visionOS)
/// The Search tab chosen again at its root puts the cursor in the field, as in Apple's own
/// apps (Sasha, 2026-12-25). With a page open over the results the first tap only goes back
/// to them (`NavigationState.reselect`). Goes on the view that is `.searchable`.
struct SearchTabReselectFocus: ViewModifier {
  @Environment(NavigationState.self) private var navigationState
  @FocusState private var isFocused: Bool

  func body(content: Content) -> some View {
    content
      .searchFocused($isFocused)
      .onChange(of: navigationState.scrollToTopRequests[.search]) { isFocused = true }
  }
}
#endif

/// A link is not read back to the person: it is long and says nothing.
struct SearchFoundNothing: View {
  let text: String

  var body: some View {
    if ServiceCatalog.namesOneTitle(text) {
      // `.search`, with an empty text too, takes the query from the field around it and prints the link.
      ContentUnavailableView("No Results", systemImage: "magnifyingglass")
    } else {
      ContentUnavailableView.search(text: text)
    }
  }
}

/// Search without a source: what is current while the field is empty, then TMDB's films,
/// series and people for what is typed — the people as the cast rail's portraits, the titles
/// as every guest grid's cards.
struct GuestSearchView: View {
  @Environment(NavigationState.self) private var navigationState
  @Environment(\.openURL) private var openURL
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
#if !os(macOS)
  @State private var searchFieldText = ""
#endif
  private var search: TitleSearch { .shared }
  @ObservedObject private var filters = SearchTabs.shared.filters
  private var tab: SearchTab { SearchTabs.shared.current(signedIn: false) }
  private var hasQuery: Bool { !fieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  /// The open tab's own search; nil on the first tab, TMDB.
  private var sourceSearch: TitleSearch? { hasQuery ? SearchTabs.shared.search(for: tab) : nil }

#if os(macOS)
  /// The Mac's query is a finished one.
  private static let pause: Swift.Duration = .zero
#else
  private static let pause = TitleSearch.typingPause
#endif

  /// The field changed or a tab was opened: only the open tab asks.
  private func updateSearch(tabOpened: Bool = false) {
    let query = fieldText.trimmingCharacters(in: .whitespacesAndNewlines)
    if query.isEmpty { filters.reset() }
    guard let sourceSearch else {
      search.update(query: query, pause: Self.pause)
      return
    }
    if tabOpened, sourceSearch.query != query { sourceSearch.reset() }
    sourceSearch.update(query: query, pause: Self.pause)
  }

  var body: some View {
    RouteStack(tab: .search) {
      Group {
        if let sourceSearch {
          SourceSearchResults(search: sourceSearch, signedIn: false, filters: filters)
        } else {
          content
        }
      }
        .background(Color.Piratic.background)
#if os(macOS)
        .searchTabsBar(signedIn: false, isShown: hasQuery)
        .macToolbarSearch()
        .navigationTitle("Search")
        .navigationSubtitle(subtitle)
        .macSolidToolbar()
#else
        .modifier(SearchPillsBar(signedIn: false, showsSource: hasQuery, hasQuery: hasQuery) {
          FilterBarMenus(catalog: filters)
        })
        .searchable(text: $searchFieldText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: Text("Search"))
        .searchSuggestions {
          TitleSearchSuggestions(text: searchFieldText)
        }
        .modifier(SearchTabReselectFocus())
        .platformNavigationTitle("Search".localized)
        .onChange(of: searchFieldText) { updateSearch() }
#endif
        .task {
          search.loadTrending()
          updateSearch()
        }
#if os(macOS)
        .onChange(of: navigationState.macSearchQuery) { updateSearch() }
#endif
        .onChange(of: tab) { updateSearch(tabOpened: true) }
        .mediaCardNewFolderAlert(cardMenu)
        .modifier(OpensLinkedTitle(search: sourceSearch ?? search, signedIn: false))
    }
  }

  private var fieldText: String {
#if os(macOS)
    navigationState.macSearchQuery
#else
    searchFieldText
#endif
  }

#if os(macOS)
  /// «Найдено 129»; nothing over the trending rows of an empty field.
  private var subtitle: String {
    hasQuery ? LibraryBrowserSubtitle.text(for: sourceSearch ?? search) : ""
  }
#endif

  @ViewBuilder
  private var content: some View {
    if search.query.isEmpty {
      trending
    } else if search.answeredQuery != search.query && search.cards.isEmpty && search.people.isEmpty {
      if search.loadFailed { failed } else { LoadingIndicatorView() }
    } else if search.cards.isEmpty && search.people.isEmpty {
      SearchFoundNothing(text: search.query)
    } else if filters.isActive {
      // Filtered or sorted, TMDB's answer is a source's like any other.
      SourceSearchResults(search: search, signedIn: false, filters: filters)
    } else {
      results
    }
  }

  private var failed: some View {
    UnavailableView(title: "Couldn't Load",
                    systemImage: "wifi.exclamationmark",
                    message: "Check your connection and try again.".localized,
                    retryTitle: "Try Again",
                    onRetry: { search.retry() })
  }

  @ViewBuilder
  private var trending: some View {
    if search.trendingCards.isEmpty && search.trendingPeople.isEmpty {
      if search.trendingFailed {
        UnavailableView(title: "Couldn't Load",
                        systemImage: "wifi.exclamationmark",
                        message: "Check your connection and try again.".localized,
                        retryTitle: "Try Again",
                        onRetry: { search.loadTrending() })
      } else {
        LoadingIndicatorView()
      }
    } else {
      grid(people: search.trendingPeople, peopleTitle: "Search_TrendingPeople",
           cards: search.trendingCards, cardsTitle: "Search_TrendingTitles".localized,
           pagination: .idle)
    }
  }

  private var results: some View {
    grid(people: search.people, peopleTitle: "Search_People",
         cards: search.cards, cardsTitle: MediaCardSection.searchTitle(besidePeople: !search.people.isEmpty),
         pagination: pagination)
  }

  private var pagination: PaginationState {
    if search.isLoading && !search.cards.isEmpty { return PaginationState(phase: .loading, loadedCount: search.cards.count) }
    if search.loadFailed { return PaginationState(phase: .failed, loadedCount: search.cards.count) }
    if search.reachedEnd { return PaginationState(phase: .complete, loadedCount: search.cards.count) }
    return .idle
  }

  private func grid(people: [TitleSearch.Person], peopleTitle: LocalizedStringKey,
                    cards: [MediaCard], cardsTitle: String?,
                    pagination: PaginationState) -> some View {
    MediaCardsListView(
      cards: cards,
      onLoadMoreContent: { search.loadMore(after: $0) },
      navigationLinkProvider: { card in
        search.item(for: card).map { Route.details($0) } ?? Route.detailsById(card.id)
      },
      contextMenuProvider: { card in
        MediaCardContextMenus.externalEntries(
          for: card,
          menu: cardMenu,
          onGoToTitle: { if let item = search.item(for: card) { navigationState.push(.details(item)) } },
          openURL: { openURL($0) },
          pushRoute: { navigationState.push($0) })
      },
      sections: MediaCardSection.titles(cards, title: cardsTitle),
      pagination: pagination,
      onRetryPagination: { search.retry() },
      header: people.isEmpty ? nil : { inset in
        AnyView(SearchPeopleRail(title: peopleTitle, people: people, inset: inset))
      }
    )
  }
}

/// People as the title page's cast rail draws them: round portrait, name, what they are known for.
struct SearchPeopleRail: View {
  /// Nil where the page draws the header itself (Home's feed).
  let title: LocalizedStringKey?
  let people: [TitleSearch.Person]
  let inset: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      if let title { SectionHeader(title, leadingInset: inset) }
      ScrollView(.horizontal, showsIndicators: false) {
        LazyHStack(alignment: .top, spacing: MediaItemCastSection.spacing) {
          ForEach(people) { person in
            NavigationLink(value: Route.person(person.mediaPerson)) {
              CastPortraitView(person: person.mediaPerson,
                               member: CastMember(name: person.name, character: person.caption))
            }
            .buttonStyle(PortraitButtonStyle())
          }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, MediaItemCastSection.focusPadding)
      }
      .horizontalPagingArrows(artwork: CastPortraitView.railArtwork)
    }
    .padding(.top, title == nil ? 0 : Metrics.focusPadding)
  }
}
#endif
