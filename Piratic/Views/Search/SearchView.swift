//
//  SearchView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticKit
import KinoPubCards
import PiraticMetadata
#if canImport(UIKit)
import UIKit
#endif

/// Search, sorting and filtering all live here so the Main tab can be a pure
/// browse surface (rows of artwork) the way tvOS apps present a home screen.
struct SearchView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext

  @StateObject private var catalog: LibraryCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// What the search field shows. When this matches `filterFieldAnchor`, the
  /// catalog is filter-driven (query stays empty so the filter bar stays up).
//     #if os(tvOS)
//     UISearchBar
//     #endif
#if os(macOS)
  // The shell's field; this page reads what was submitted from it (`macSearchQuery`).
#else
  @State private var searchFieldText = ""
#endif
  /// The label we stuffed into the field for a filter jump — editing away from
  /// it switches to a normal text search.
#if os(macOS)
  private var filterFieldAnchor: String? {
    get { navigationState.macSearchFilterAnchor }
    nonmutating set { navigationState.macSearchFilterAnchor = newValue }
  }
#else
  @State private var filterFieldAnchor: String?
#endif
#if os(tvOS)
  /// kino.pub's own type-ahead for the typed text (`/v1.1/autocomplete`) — the
  /// suggestion row's completions. Empty offline; local titles stand in then.
  @State private var tvAutocomplete: [SearchAutocompleteEntry] = []
  /// First paint is the field, keyboard and filter chips. Catalog posters wait
  /// until this view has appeared so keyboard presentation is not behind a grid.
  @State private var chromeReady = false
  @Environment(\.scenePhase) private var scenePhase
#endif
  @State private var navigationTitleText: String = "Search".localized
  private var tabs: SearchTabs { .shared }
  /// Кинопаб's near misses for a query with a typing error.
  @State private var similar = SimilarTitles()
#if !os(tvOS)
  /// The sort of what is not Kinopub's listing: the common list and the sources' tabs.
  @ObservedObject private var sourceFilters = SearchTabs.shared.filters
#endif
#if !os(tvOS)
  @State private var showingFilters = false
#endif

  @Environment(\.openURL) private var openURL

  init(catalog: @autoclosure @escaping () -> LibraryCatalog) {
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
#if os(tvOS)
    if FeatureFlags.tvUIKitSearch {
      tvBody
    } else {
      standardBody
    }
#else
    standardBody
#endif
  }

#if os(tvOS)
  /// UIKit search (`TVSearchPage`): the system keyboard, suggestion row and scope bar
  /// over the same page collection every tab uses.
  ///
  /// Results are local first: every title the app already holds (`ContentStore` — Home
  /// rows, Library) is matched as you type and painted at once, then the server's
  /// answer fills in whatever the device did not know. Offline, search still finds what
  /// is on the shelves.
  private var tvBody: some View {
    @Bindable var errorHandler = errorHandler
    return RouteStack(tab: .search) {
      TVSearchPage(
        sections: chromeReady ? tvSections : tvFilterRow.map { [$0] } ?? [],
        status: chromeReady ? tvStatus : .content,
        text: searchFieldText,
        placeholder: "Search".localized,
        suggestions: tvSuggestions,
        scopes: tvSearching ? tvTabs.map { $0.title(signedIn: !isGuest) } : [],
        selectedScope: tvTabs.firstIndex(of: tab) ?? 0,
        // «Источник», as the iPhone's pill: «Все» alone, beside «Тип», says nothing.
        scopeMenuTitle: tab == .all && !isGuest ? "Source".localized : nil,
        scopeMenuHeading: "Search_SourceMenu".localized,
        onTextChange: { searchFieldText = $0 },
        onScopeChange: { index in
          guard tvSearching, tvTabs.indices.contains(index) else { return }
          tabs.selected = tvTabs[index]
        },
        onCommit: { SearchHistory.record($0) },
        onSelect: { _, item in
          switch item {
          case .card(let card):
            SearchHistory.record(searchFieldText)
            // A TMDB result kino.pub does not have: its page from TMDB.
            if card.itemID <= 0,
               let external = tabs.search(for: tab)?.item(for: card) ?? TitleSearch.shared.item(for: card) {
              navigationState.push(.details(external))
            } else {
              navigationState.push(.detailsById(card.itemID))
            }
          case .person(let person):
            guard let match = (tvPeople + tvGuestTrendingPeople + tvSourcePeople).first(where: { $0.id == person.id }) else { return }
            SearchHistory.record(searchFieldText)
            navigationState.push(.person(match))
          case .chip(let chip) where chip.id == TVSearchFilters.clear:
            catalog.clearFilters()
          case .chip, .tile, .media, .feature, .hero, .masthead, .info, .groupTitle, .placeholder, .hosted:
            break
          }
        },
        onChipOption: { chip, option in
          TVSearchFilters.apply(chip: chip, option: option, to: catalog)
        },
        onChipSelection: { chip, selection in
          TVSearchFilters.applySelection(chip: chip, selection: selection, to: catalog)
        },
        onNearEnd: { section in
          if let source = tvSourceSearch {
            if section.id == "source", source.canLoadMore, !source.isLoading, !source.loadFailed {
              source.loadNextPage()
            }
            return
          }
          // Only the listing pages. The first letters are an index over what is already
          // loaded: paging under them found a match or two a page, so the short grid kept
          // reaching its end and ran the listing to page 44 (2026-09-27). Nor do the
          // filter chips, the top cards or "Other Results" stand for the next page.
          guard letterFilter == nil, Self.pagedSectionIDs.contains(section.id) || section.id.hasPrefix("kind.")
          else { return }
          // TMDB pages on its own: kino.pub may have nothing (no hits, or its API down).
          let search = TitleSearch.shared
          if tab == .all, catalog.isSearching, search.canLoadMore, !search.isLoading { search.loadNextPage() }
          if let last = catalog.items.last { catalog.loadMoreContent(after: last) }
        },
        contextMenuProvider: { card in
          // A TMDB-only result has no kino.pub actions.
          guard card.itemID > 0 else { return [] }
          return MediaCardContextMenus.entries(for: card,
                                               surface: .shelf,
                                               menu: cardMenu,
                                               pushRoute: { navigationState.push($0) },
                                               openURL: { openURL($0) })
        },
        onRetry: {
          if let source = tvSourceSearch {
            source.retry()
          } else if isGuest {
            TitleSearch.shared.retry()
            TitleSearch.shared.loadTrending()
          } else {
            authState.retryKinopub(after: catalog.loadError) { await catalog.refresh() }
          }
        }
      )
      .onAppear { chromeReady = true }
      .onChange(of: authState.isKinopubOut) { _, isOut in
        if !isOut, catalog.items.isEmpty { Task { await catalog.refresh() } }
      }
      .focusSection()
      // Horizontal and bottom only, never the top: the search container lays its
      // keyboard out below the tab bar from the top safe area — ignoring that put the
      // keyboard, suggestions and scope bar *under* the bar, and the focus engine found
      // nothing below the bar but the results (focus log, 2026-09-24). The sides are the
      // container's own: SwiftUI's 80 pt inset on top of UIKit's doubled the field's
      // indent and clipped the results' rails at 80 / 1840.
#if os(tvOS)
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
      // iPhone and iPad keep the sides: the grid's `safeAreaPadding` then adds the page
      // inset to what covers that edge — the notch in landscape, the iPad's sidebar —
      // the same margin every bleeding page measures (`PageMargins`). Ignored, the
      // results ran under the notch (Sasha, 2026-11-16).
      .ignoresSafeArea(.container, edges: .bottom)
#endif
      .handleError(state: $errorHandler.state)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        if let pending = navigationState.pendingSearch {
          navigationState.pendingSearch = nil
          applyPending(pending)
        } else {
          if let query = DebugLaunch.searchQuery, searchFieldText.isEmpty {
            searchFieldText = query
          }
          // Catalog load starts with the tab bar (`TVSearchTabModel`). Revalidate
          // on first appear would rebuild the grid while the keyboard is presenting.
          // Re-entry still revalidates in `onChange` of the selected tab.
          if catalog.items.isEmpty {
            await catalog.load()
          }
        }
      }
      // Re-entering the tab honors `staleAfter` (~5 min). Force only when empty,
      // pull-to-refresh, or a filter / query change — not every tab hop.
      .onChange(of: navigationState.selectedTab) { old, tab in
        guard tab == .search, old != .search else { return }
        Task { await catalog.revalidate(force: false) }
      }
      .onChange(of: navigationState.searchRoutes.isEmpty) { _, atRoot in
        guard atRoot, navigationState.selectedTab == .search else { return }
        Task { await catalog.revalidate(force: false) }
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .onChange(of: navigationState.pendingSearch) { _, pending in
        guard let pending else { return }
        navigationState.pendingSearch = nil
        applyPending(pending)
      }
      .onChange(of: searchFieldText) { _, newValue in
        handleSearchFieldChange(newValue)
        tabs.search(for: tab)?.update(query: tvSearching ? newValue : "")
      }
      .onChange(of: tab) { _, _ in openTab(text: tvSearching ? searchFieldText : "") }
      .modifier(OpensLinkedTitle(search: tabs.search(for: tab) ?? .shared, signedIn: !isGuest))
      // Typed text lives for one visit: coming back to the app is the library again —
      // its filters and sort kept, the query gone (recents keep it one press away).
      .onChange(of: scenePhase) { _, phase in
        if phase == .background { searchFieldText = "" }
      }
      .task { TitleSearch.shared.loadTrending() }
      // TMDB's search follows what kino.pub is asked (three letters and up on tvOS).
      .onChange(of: catalog.searchQuery, initial: true) { _, query in
        if tab == .all { askCommonList(query) }
      }
      .task(id: trimmedQuery) {
        // Type-ahead after a short pause in typing; a new keystroke cancels this task.
        let query = trimmedQuery
        // Without Кинопаб its type-ahead is not there to ask: recents and starters stay.
        guard !query.isEmpty, !isGuest, !ServiceCatalog.namesOneTitle(query) else { tvAutocomplete = []; return }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let entries = try? await appContext.contentService.autocomplete(query: query)
        guard !Task.isCancelled else { return }
        tvAutocomplete = entries ?? []
        if let entries {
          similar.take(entries, for: query)
        } else {
          await similar.load(query, pause: .seconds(1), retries: [.seconds(3)])
        }
      }
    }
  }

  private var trimmedQuery: String {
    searchFieldText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Without Кинопаб the page is the same page (Sasha, 2026-12-17: «поиск недоступен без
  /// кинопаба а схуяли»): TMDB's films, series and people for what is typed, through the
  /// worker (`TitleSearch`), and what is current while the field is empty. kino.pub's
  /// filter chips, listing and type-ahead stay out — there is nothing behind them.
  /// The same while Кинопаб has a session but does not answer.
  private var isGuest: Bool { !authState.usesKinopub }

  private var tvTabs: [SearchTab] { SearchTabs.available(signedIn: !isGuest) }

  /// Enough letters for a search, whichever tab answers it.
  private var tvSearching: Bool { filterFieldAnchor == nil && trimmedQuery.count >= catalog.minimumQueryLength }

  /// The open tab's own search; nil on «Все» and «Кинопаб», which `catalog` answers.
  private var tvSourceSearch: TitleSearch? { tvSearching ? tabs.search(for: tab) : nil }

  private var tvSourcePeople: [MediaPerson] {
    (tvSourceSearch?.people ?? []).prefix(Self.topPeopleLimit).map(\.mediaPerson)
  }

  /// One source's answer: its people (TMDB has them) and one grid that pages on.
  private func tvSourceSections(_ search: TitleSearch) -> [TVPageSection] {
    guard search.answeredQuery == search.query, !search.query.isEmpty else {
      return search.loadFailed
        ? [] : [.placeholder(id: "source", title: nil, kind: .poster, columns: 6, flow: .grid)]
    }
    let cards = search.tabCards(signedIn: !isGuest, images: appContext.metadataService.images)
    return [
      peopleCards(id: "source.people", title: "Search_People", people: tvSourcePeople, found: search.people),
      cards.isEmpty ? nil : TVPageSection.posters(id: "source", title: nil, flow: .grid, caption: .always,
                                                  loadsMore: search.canLoadMore && !search.loadFailed, cards: cards)
    ].compactMap { $0 }
  }

  /// A row of people as the wide cards they are among the top results (`topCards`). One row:
  /// the titles under it stay on screen.
  private func peopleCards(id: String, title: String, people: [MediaPerson],
                           found: [TitleSearch.Person]) -> TVPageSection? {
    guard !people.isEmpty else { return nil }
    return .cards(id: id, title: title.localized, items: people.map { person in
      .person(TVUIKitPerson(id: person.id,
                            name: person.name,
                            nameComponents: TVUIKitPerson.nameComponents(from: person.name),
                            caption: found.first { $0.mediaPerson.id == person.id }?.caption,
                            photoURL: person.photoURL))
    })
  }

  /// kino.pub's genre / country / sort chips: signed in only.
  private var tvFilterRow: TVPageSection? {
    isGuest ? nil : TVSearchFilters.row(catalog: catalog, searching: catalog.isSearching)
  }

  /// TMDB's people for the typed text, or nothing below the three letters a search starts at.
  private var tvGuestPeople: [MediaPerson] {
    let search = TitleSearch.shared
    guard catalog.isSearching, search.answeredQuery == search.query,
          search.query == catalog.searchQuery else { return [] }
    return search.people.prefix(Self.topPeopleLimit).map(\.mediaPerson)
  }

  /// Who is current, for the empty field.
  private var tvGuestTrendingPeople: [MediaPerson] {
    guard isGuest, !catalog.isSearching else { return [] }
    return TitleSearch.shared.trendingPeople.map(\.mediaPerson)
  }

  /// TMDB's answer for the typed text is still on its way.
  private var tvGuestLoading: Bool {
    let search = TitleSearch.shared
    return isGuest && catalog.isSearching && search.answeredQuery != search.query && !search.loadFailed
  }

  private var tvGuestStatus: TVPageStatus {
    let search = TitleSearch.shared
    let failed = TVPageStatus.failed(message: "Check your connection and try again.".localized,
                                     retryTitle: "Try Again".localized)
    guard catalog.isSearching else {
      return search.trendingFailed && search.trendingCards.isEmpty && search.trendingPeople.isEmpty ? failed : .content
    }
    guard tvResults.isEmpty, tvGuestPeople.isEmpty, !tvGuestLoading else { return .content }
    return search.loadFailed ? failed : .message("No Results".localized)
  }

  /// The empty field: people and titles that are current (TMDB, Trakt, IMDb by the worker).
  private var tvGuestBrowseSections: [TVPageSection] {
    let search = TitleSearch.shared
    let people = tvGuestTrendingPeople
    let cards = search.trendingCards
    if people.isEmpty && cards.isEmpty {
      return search.trendingFailed ? [] : [.placeholder(id: "results", title: nil, kind: .poster, columns: 6, flow: .grid)]
    }
    return [
      peopleCards(id: "trending.people", title: "Search_TrendingPeople", people: people, found: search.trendingPeople),
      cards.isEmpty ? nil : TVPageSection.posters(id: "trending.titles", title: "Search_TrendingTitles".localized,
                                                  flow: .grid, caption: .always, cards: cards)
    ].compactMap { $0 }
  }

  /// Every title the device already knows, matched on title and original title.
  /// Episode stills are skipped — their caption is an episode, not a title.
  private var localMatches: [MediaCard] { localMatches(catalog.searchQuery, prefix: false) }

  /// The first letters (below the search threshold): what is already on screen and on
  /// the device, by a word of the title starting with them — an index, not a search.
  private var letterFilter: String? {
    let query = trimmedQuery
    return !query.isEmpty && !catalog.isSearching ? query : nil
  }

  /// Under the first letters: titles on the device's shelves that match but are not in
  /// the listing — kept apart from it (see `SearchLetterFilter`).
  private var tvOtherResults: [MediaCard] {
    guard let letters = letterFilter else { return [] }
    return SearchLetterFilter.split(loaded: catalog.items.map { MediaCard($0) },
                                    elsewhere: localMatches(letters, prefix: true),
                                    letters: letters).others
  }

  private func localMatches(_ query: String, prefix: Bool) -> [MediaCard] {
    guard !query.isEmpty else { return [] }
    var seen = Set<Int>()
    var out: [MediaCard] = []
    for card in appContext.contentStore.allCards where !card.isLandscape && !card.opensCollection {
      guard !seen.contains(card.itemID),
            prefix ? card.hasWord(startingWith: query) : card.matchesSearch(query) else { continue }
      seen.insert(card.itemID)
      out.append(card)
    }
    return out
  }

  /// Local matches first, then whatever the server adds — while nothing narrows the
  /// search. A filter or a sort is the server's answer alone: the shelves' cards carry
  /// no genres or countries to filter on, and they would break the server's order.
  private var tvResults: [MediaCard] {
    if isGuest {
      let search = TitleSearch.shared
      guard catalog.isSearching, search.query == catalog.searchQuery,
            search.answeredQuery == search.query else { return [] }
      return search.cards
    }
    let server = catalog.items.map { MediaCard($0) }
    if let letters = letterFilter {
      return SearchLetterFilter.split(loaded: server, elsewhere: [], letters: letters).matches
    }
    // Local titles only while the server's answer is the whole search: no type, and
    // every field (a shelf card cannot say whether a name matched its cast).
    guard catalog.isSearching, catalog.filter.kinds.isEmpty,
          catalog.searchField == nil || catalog.searchField == .title else { return server }
    // Local first in order, but a title the server also returned takes the server's
    // card: a shelf card carries no year or genres, and its line under the title was
    // empty (2026-09-26).
    let fromServer = Dictionary(server.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    var seen = Set<Int>()
    var merged: [MediaCard] = []
    for card in localMatches + server where !seen.contains(card.itemID) {
      seen.insert(card.itemID)
      merged.append(fromServer[card.itemID] ?? card)
    }
    // TMDB's answer leads once it is in, kino.pub's own hits mixed in (`UnifiedSearch`).
    let search = TitleSearch.shared
    guard tab == .all, catalog.searchField == nil, search.query == catalog.searchQuery,
          search.answeredQuery == search.query else { return merged }
    // kino.pub's rows of the last query (still in its debounce) stay out of this one.
    let current = catalog.itemsQuery == search.query ? merged : localMatches
    // What the device holds is there from the first letter.
    let early = Set((search.kinopubWasIn ? current : localMatches).map(\.itemID))
    return UnifiedSearch.merge(query: search.query,
                               hits: search.hits,
                               links: search.links,
                               kinopub: current.map {
                                 UnifiedSearch.KinopubEntry(card: $0, names: [$0.title, $0.originalTitle].compactMap { $0 },
                                                            year: $0.year, isLate: !early.contains($0.itemID))
                               },
                               tmdbFinished: !search.canLoadMore || search.loadFailed,
                               known: search.known,
                               images: appContext.metadataService.images)
  }

  /// People whose name holds the query, from title hits *and* cast/director-only hits
  /// (`creditSearchItems`). Directors first, then cast. Multi-word queries require a
  /// strong name match so «майки мэдисон» does not promote Mike Rohl / Austin Madison.
  private var tvPeople: [MediaPerson] {
    if isGuest { return tvGuestPeople }
    let query = catalog.searchQuery
    guard !query.isEmpty else { return [] }
    // The scope says which credits count: titles only — none; actors / directors — that role.
    let roles: [MediaPerson.Role] = switch catalog.searchField {
    case .title: []
    case .cast: [.actor]
    case .director: [.director]
    case nil: [.director, .actor]
    }
    let pool = catalog.items + catalog.creditSearchItems
    var scored: [(score: Int, person: MediaPerson)] = []
    var seen = Set<String>()
    for role in roles {
      for item in pool {
        let credits = role == .director ? item.director : item.cast
        for name in credits.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) })
        where !name.isEmpty {
          guard let score = Self.personNameMatchScore(name: name, query: query) else { continue }
          guard seen.insert(name.lowercased()).inserted else { continue }
          scored.append((score, MediaPerson(name: name, role: role)))
        }
      }
    }
    scored.sort { $0.score > $1.score }
    return scored.prefix(Self.topPeopleLimit).map(\.person)
  }

  /// Higher is better. `nil` = not a person match worth showing.
  /// Multi-word: every query token must anchor a word of the name (order-free), or the
  /// whole query is a contiguous substring of the name. Single-word: prefix of a word.
  private static func personNameMatchScore(name: String, query: String) -> Int? {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    let nameWords = name.split(separator: " ").map(String.init).filter { !$0.isEmpty }
    guard !nameWords.isEmpty else { return nil }
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return nil }

    if q.contains(" ") {
      let tokens = q.split(separator: " ").map(String.init).filter { !$0.isEmpty }
      guard tokens.count >= 2 else { return nil }
      // Contiguous full-query hit inside the name — strongest.
      if name.range(of: q, options: options) != nil {
        return 100 + tokens.count * 10
      }
      // Every token prefixes some name word; prefer covering more distinct words.
      var used = Set<Int>()
      var covered = 0
      for token in tokens {
        guard let index = nameWords.indices.first(where: { i in
          !used.contains(i)
            && nameWords[i].range(of: token, options: options.union(.anchored)) != nil
        }) else { return nil }
        used.insert(index)
        covered += 1
      }
      return 40 + covered * 10
    }

    // Single token: prefix of a name word only ("ма" → Мадс, not Томас).
    guard nameWords.contains(where: {
      $0.range(of: q, options: options.union(.anchored)) != nil
    }) else { return nil }
    if nameWords.contains(where: { $0.compare(q, options: options) == .orderedSame }) {
      return 80
    }
    return 30
  }

  /// The grids that are the listing itself, and so page.
  private static let pagedSectionIDs: Set<String> = ["browse", "results"]

  private static let topPeopleLimit = 3
  /// Two rows of three on screen, a few more a Right away.
  private static let topCardsLimit = 12

  /// The best matches as wide text cards, two rows deep, with the people whose name
  /// matched after the first two titles. No row title — the cards say what they are,
  /// and the rows under them get the height.
  private func topCards(from results: [MediaCard], omittingGenreIDs: Set<String> = []) -> TVPageSection? {
    let people = tvPeople.map { person in
      TVPageItem.person(TVUIKitPerson(
        id: person.id,
        name: person.name,
        nameComponents: TVUIKitPerson.nameComponents(from: person.name),
        caption: (person.role == .director ? "Director" : "Actor").localized,
        // A name from the credits carries no photo; the person page and Cast & Crew fall back
        // to kino.pub's portrait by name, and so does the card that opens it.
        photoURL: person.photoURL ?? ActorImageProvider.photoURL(for: person.name)
      ))
    }
    let titles = results.prefix(Self.topCardsLimit - people.count).map(TVPageItem.card)
    let items = Array(titles.prefix(2)) + people + Array(titles.dropFirst(2))
    guard !items.isEmpty else { return nil }
    // Two rows only once one row is full: two matches are a row of two, not a column.
    let columns = 3
    return .cards(id: "top", title: nil, columns: columns, rows: items.count > columns ? 2 : 1,
                  match: catalog.searchQuery, omittedCaptionGenreIDs: omittingGenreIDs, items: items)
  }

  private var tvSections: [TVPageSection] {
    if let source = tvSourceSearch { return tvSourceSections(source) }
    if isGuest, !catalog.isSearching { return tvGuestBrowseSections }
    let results = tvResults
    let filters = tvFilterRow
    let similar = tvSimilar(besides: results)
    // The first letters: the listing's matches, then — apart, under a title, so a
    // filtered listing is never diluted — what else on the device matches.
    if letterFilter != nil {
      let others = tvOtherResults
      return [
        filters,
        results.isEmpty ? nil : TVPageSection.posters(id: "browse", title: nil, flow: .grid, caption: .always,
                                                     omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                                     cards: results),
        others.isEmpty ? nil : TVPageSection.posters(id: "others", title: "Other Results".localized, flow: .grid,
                                                     caption: .always,
                                                     omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                                     cards: others)
      ].compactMap { $0 }
    }
    // TMDB found only people: their cards alone.
    if isGuest, results.isEmpty, !tvGuestPeople.isEmpty {
      return [topCards(from: [])].compactMap { $0 }
    }
    if results.isEmpty {
      // The filter row stays over "No Results" / a failed load: a filter or sort that
      // emptied the page is undone from there (`TVPageStatus` shows under chip rows).
      return (catalog.isLoading || tvGuestLoading)
        ? [filters, .placeholder(id: "results", title: nil, kind: .poster, columns: 6, flow: .grid)].compactMap { $0 }
        : [filters, similar].compactMap { $0 }
    }
    // Browsing (empty field): the catalog in the chosen order, as one grid.
    guard catalog.isSearching else {
      return [filters, .posters(id: "browse", title: nil, flow: .grid, caption: .always,
                                loadsMore: catalog.hasMorePages,
                                omittedCaptionGenreIDs: catalog.filter.captionOmittedGenreIDs,
                                cards: results)].compactMap { $0 }
    }
    // The best matches as cards, then a titled rail per kind — Фильмы, Сериалы,
    // Документалки… `sectioned=1` would have the server group them, but it answers
    // the same flat list (2026-09-26), so the one answer is filed by each title's
    // type. One kind only (the type filter, or all there is): one grid, no title.
    let groups = Self.kindGroups(results, types: catalog.itemTypes)
    let filterOmit = catalog.filter.captionOmittedGenreIDs
    let omitted = groups.count == 1
      ? (groups.first?.0.redundantCaptionGenreID.map { Set([$0]) } ?? filterOmit)
      : filterOmit
    let cards = topCards(from: results, omittingGenreIDs: omitted)
    guard groups.count > 1 else {
      return [filters, cards, .posters(id: "results", title: nil, flow: .grid, caption: .always,
                                       loadsMore: isGuest ? TitleSearch.shared.canLoadMore && !TitleSearch.shared.loadFailed : catalog.hasMorePages,
                                       omittedCaptionGenreIDs: omitted, cards: results), similar]
        .compactMap { $0 }
    }
    return [filters, cards].compactMap { $0 } + groups.map { kind, cards in
      let omitted = kind.redundantCaptionGenreID.map { Set([$0]) } ?? []
      return TVPageSection.posters(id: "kind.\(kind.rawValue)", title: kind.titleKey.localized,
                                   caption: .always, omittedCaptionGenreIDs: omitted, cards: cards)
    } + [similar].compactMap { $0 }
  }

  /// «Похожие названия» under a search that found little, once every side has answered: a row
  /// that came before the results would be pushed down by them.
  private func tvSimilar(besides results: [MediaCard]) -> TVPageSection? {
    guard !isGuest, catalog.isSearching, !catalog.isLoading, catalog.filter.kinds.isEmpty,
          catalog.searchField == nil || catalog.searchField == .title,
          catalog.itemsQuery == catalog.searchQuery || catalog.loadFailed,
          // Posters would cover the page that has «Try Again».
          !(catalog.loadFailed && results.isEmpty) else { return nil }
    let search = TitleSearch.shared
    guard tab != .all || search.answeredQuery == catalog.searchQuery || search.loadFailed else { return nil }
    let cards = similar.cards(for: catalog.searchQuery, besides: results, images: appContext.metadataService.images)
    return cards.isEmpty ? nil : .posters(id: "similar", title: "Search_Similar".localized, flow: .grid,
                                          caption: .always, cards: cards)
  }

  /// Results by kino.pub's kinds, in the Type menu's order. A title the server did not
  /// return (a local match) is filed by what its card knows: series or not.
  private static func kindGroups(_ cards: [MediaCard],
                                 types: [Int: MediaType]) -> [(CatalogKind, [MediaCard])] {
    var groups: [CatalogKind: [MediaCard]] = [:]
    for card in cards {
      let kind: CatalogKind = switch types[card.itemID] {
      case .serial?: .series
      case .documovie?, .docuserial?: .documentaries
      case .tvshow?: .tvShows
      case .concert?: .concerts
      case .movie?, .threeD?: .movies
      case nil: card.isSeries ? .series : .movies
      }
      groups[kind, default: []].append(card)
    }
    return CatalogKind.allCases.compactMap { kind in groups[kind].map { (kind, $0) } }
  }

  private var tvStatus: TVPageStatus {
    if let source = tvSourceSearch {
      guard source.cards.isEmpty, source.people.isEmpty else { return .content }
      if source.loadFailed {
        return .failed(message: "Check your connection and try again.".localized, retryTitle: "Try Again".localized)
      }
      return source.isLoading || source.answeredQuery != source.query ? .content : .message("No Results".localized)
    }
    if isGuest { return tvGuestStatus }
    let results = tvResults
    if catalog.loadFailed && results.isEmpty { return authState.kinopubFailure(catalog.loadError) }
    if results.isEmpty && !catalog.isLoading && tvSimilar(besides: results) == nil {
      if !catalog.isSearching, letterFilter == nil, catalog.filter.hasActiveFilters {
        return .message("Nothing Matches These Filters".localized)
      }
      if catalog.isSearching { return .message("No Results".localized) }
      if letterFilter != nil, tvOtherResults.isEmpty { return .message("No Results".localized) }
    }
    return .content
  }

  /// Empty field: recent queries, then starters. Typing: recents that still match,
  /// then kino.pub's own type-ahead — or, offline, titles the device knows that start
  /// with what was typed. Never empty: the system takes the whole row away with its last
  /// suggestion, and the results jumped up and back down between letters (Sasha,
  /// 2026-12-26), so with nothing to complete the empty field's row stays.
  private var tvSuggestions: [TVSearchSuggestion] {
    let query = trimmedQuery
    let recents = SearchHistory.recent
    let starters = SearchStarters.current.filter { starter in
      !recents.contains { $0.caseInsensitiveCompare(starter) == .orderedSame }
    }
    let resting = (recents.map { TVSearchSuggestion($0, kind: .recent) }
      + starters.map { TVSearchSuggestion($0, kind: .suggested) }).prefix(8).map { $0 }
    guard !query.isEmpty else { return resting }
    let matchingRecents = recents.filter {
      $0.localizedCaseInsensitiveContains(query) && $0.caseInsensitiveCompare(query) != .orderedSame
    }
    // Without Кинопаб: TMDB's own titles, never the device's kino.pub rows (a session that
    // expired keeps the last viewer's Continue Watching for their sign-in) nor a type-ahead
    // answer that landed before sign-out.
    let completions = isGuest
      ? TitleSearch.shared.cards.map(\.title).filter {
          $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
      : tvAutocomplete.isEmpty
      ? localMatches.map(\.title).filter {
          $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
        }
      : tvAutocomplete.map(\.title)
    var seen = Set<String>([query.lowercased()])
    let items = matchingRecents.map { TVSearchSuggestion($0, kind: .recent) }
      + completions.map { TVSearchSuggestion($0, kind: .suggested) }
    let matches = items.filter { seen.insert($0.text.lowercased()).inserted }.prefix(6)
    return matches.isEmpty ? resting : Array(matches)
  }
#endif

  private var standardBody: some View {
    @Bindable var errorHandler = errorHandler
    return RouteStack(tab: .search) {
      Group {
        // First: kino.pub's API down (502) still leaves TMDB's answer, its links to kino.pub
        // pages from the worker's catalogue.
        if let source = sourceSearch {
          sourceResults(source)
        } else if showsUnifiedResults {
          unifiedResults
        } else if showsSimilarInKinopub {
          kinopubResultsWithSimilar
        } else if waitsForKinopub {
          LoadingIndicatorView()
        } else if catalog.loadFailed && catalog.items.isEmpty {
          // First page failed — full-screen retry. A failed page further down keeps
          // the grid and only adds an inline retry at its bottom.
          UnavailableView(title: "Couldn't Load",
                          systemImage: "wifi.exclamationmark",
                          message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                          retryTitle: "Try Again",
                          onRetry: {
            Task { await catalog.refresh() }
          })
        } else {
          ContentItemsListView(
            items: $catalog.items,
            onLoadMoreContent: { item in
              catalog.loadMoreContent(after: item)
            },
            navigationLinkProvider: { item in
              SearchRoutesLinkProvider().link(for: item)
            },
            contextMenuProvider: { item in
              MediaCardContextMenus.entries(
                for: item,
                menu: cardMenu,
                pushRoute: { navigationState.push($0) },
                openURL: { openURL($0) }
              )
            },
            showsSkeleton: showsPlaceholders,
            emptyMessage: showsEmptyMessage ? "No Results" : nil,
            emptyAction: catalog.filter.hasActiveFilters
              ? (title: "Clear All Filters", action: { catalog.clearFilters() }) : nil,
            pagination: catalog.paginationState,
            onRetryPagination: {
              catalog.retryPagination()
            }
          )
          .environment(\.catalogCaptionOmittedGenreIDs, catalog.filter.captionOmittedGenreIDs)
          .environment(\.scrollMemory, catalog.scrollMemory)
        }
      }
#if os(macOS)
      // Finder/Photos: compact trailing toolbar field + suggestion menu; not under-tab chrome.
      .macToolbarSearch()
      // Another source's tab is not narrowed by them.
      .activeFiltersBar(catalog, isShown: sourceSearch == nil)
      .searchTabsBar(signedIn: true, isShown: showsTabs)
      // Where the query looks is the field's magnifier menu (`macSearchField`), as in
      // Notes — not a scope bar under the toolbar.
      .onChange(of: navigationState.macSearchField, initial: true) { _, field in
        if catalog.searchField != field { catalog.updateSearchField(field) }
      }
      .navigationTitle("Search")
      .macSolidToolbar()
#elseif os(iOS) || os(visionOS)
      // While the field is in use: searching, the bar's toolbar with its Filters button is gone
      // with the large title (Sasha 2026-12-13: «Пилюли под полем ввода когда запрос, сверху
      // тулбар остается как прежде когда неактивен»).
      .modifier(SearchPillsBar(signedIn: true, showsSource: showsTabs, hasQuery: hasQuery,
                               activeFilters: sourceSearch == nil ? catalog.activeFilters : [],
                               onRemoveFilter: { catalog.remove($0) }) {
        if sourceSearch == nil {
          FilterBarMenus(catalog: catalog, showsSearchField: true, sourceSort: sourceSort)
        } else {
          FilterBarMenus(catalog: tabs.filters)
        }
      })
      // App Store / Music / TV Search: field always under the large title — not pull-to-reveal
      // (`.automatic`), which on iPhone with `.inlineLarge` often painted a dead, non-tappable
      // drawer (KP-53). `navigationBarDrawer` is iOS-only; tvOS keeps `.automatic` below.
      // Centered drawer stays — do not move to trailing `.toolbar` / Photos minimize.
      .searchable(text: $searchFieldText,
                  placement: .navigationBarDrawer(displayMode: .always),
                  prompt: Text("Search"))
      .searchSuggestions {
        // Only while the field is empty — who and what is current right now: once there
        // is a query, the results below are the better answer and a menu over them is in
        // the way.
        TitleSearchSuggestions(text: searchFieldText)
      }
      .modifier(SearchTabReselectFocus())
      .task { TitleSearch.shared.loadTrending() }
      .platformNavigationTitle(navigationTitleText)
#else
      .searchable(text: $searchFieldText, placement: .automatic)
      .searchSuggestions {
        if searchFieldText.isEmpty {
          Section("Try Searching") {
            ForEach(SearchStarters.current, id: \.self) { starter in
              Text(starter).searchCompletion(starter)
            }
          }
        }
      }
      .platformNavigationTitle(navigationTitleText)
#endif
#if !os(tvOS)
      // Notes-style count under the title (Всего / Найдено) — restored on Mac + iPad
      // (Sasha, 2026-11-26). Search scopes stay under the centered field.
#if !os(visionOS)
      .navigationSubtitle(resultsSubtitle)
#endif
      .toolbar {
        LibraryFiltersToolbar(catalog: catalog,
                              chrome: .full,
                              showingFilters: $showingFilters,
                              filtersEnabled: sourceSearch == nil,
                              sourceSort: sourceSort)
      }
      .catalogGridChrome()
#if os(macOS)
      // The Mac's four places (directors too) go straight to the field's menu; the
      // three-way scope bar's mapping folded «Режиссёры» into actors.
      .onChange(of: catalog.searchField) { _, field in
        if navigationState.macSearchField != field { navigationState.macSearchField = field }
      }
#endif
      .sheet(isPresented: $showingFilters) {
        LibraryFilterSheet(catalog: catalog, offersSort: sourceSort == nil)
#if os(macOS)
          .frame(minWidth: 420, minHeight: 560)
#endif
      }
#endif
      .handleError(state: $errorHandler.state)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
#if !os(tvOS)
        // Before the first load; the tabs keep it after that (`openTab`).
        let isReordered = catalog.rankByRelevance(tab == .all) && !catalog.itemsQuery.isEmpty
        if isReordered { await catalog.refresh() }
#endif
        if let pending = navigationState.pendingSearch {
          navigationState.pendingSearch = nil
          applyPending(pending)
        } else if !resumeSubmittedQuery() {
          await catalog.load()
        }
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .modifier(OpensLinkedTitle(search: tabs.search(for: tab) ?? .shared, signedIn: true))
#if !os(tvOS)
      .task(id: similarQuery) { await similar.load(similarQuery, pause: Self.similarPause) }
#endif
      .onChange(of: navigationState.pendingSearch) { _, pending in
        guard let pending else { return }
        navigationState.pendingSearch = nil
        applyPending(pending)
      }
#if os(macOS)
      .onChange(of: navigationState.macSearchQuery) { _, newValue in
        if newValue.isEmpty { tabs.filters.reset() }
        submit(newValue)
      }
      .onChange(of: tab) { _, _ in openTab(text: navigationState.macSearchQuery) }
      .task { askOpenTab(navigationState.macSearchQuery) }
#else
      .onChange(of: searchFieldText) { _, newValue in
        handleSearchFieldChange(newValue)
        if newValue.isEmpty { tabs.filters.reset() }
        // Only the open tab asks; «Кинопаб» has the catalog alone.
        if tab == .all || newValue.isEmpty { askCommonList(newValue) }
        sourceSearch?.update(query: newValue)
      }
      .onChange(of: tab) { _, _ in openTab(text: searchFieldText) }
      .task { if tab == .all { askCommonList(searchFieldText) } }
#endif
    }
  }

  /// TMDB for the common list, shown together with Кинопаб's rows when those are soon enough.
  private func askCommonList(_ query: String, pause: Swift.Duration = TitleSearch.typingPause) {
    var kinopub: (@MainActor (String) async -> Bool)?
    if authState.phase == .signedIn {
      kinopub = { [catalog] asked in await catalog.rowsArrive(for: asked) }
    }
    TitleSearch.shared.update(query: query, pause: pause, kinopub: kinopub)
  }

#if !os(tvOS)
  private var titleSearch: TitleSearch { .shared }

  private var fieldText: String {
#if os(macOS)
    navigationState.macSearchQuery
#else
    searchFieldText
#endif
  }

  /// The sources' tabs stand over a typed query; a genre jump is kino.pub's listing alone.
  private var showsTabs: Bool { filterFieldAnchor == nil && hasQuery }
  private var hasQuery: Bool { !fieldText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// The open tab's own search; nil on «Все» and «Кинопаб», which `catalog` answers.
  private var sourceSearch: TitleSearch? { showsTabs ? tabs.search(for: tab) : nil }

  /// Whoever sorts the page when Kinopub's catalog does not. Read off what was asked, not off
  /// what has answered, so the button does not change its words while a query is on its way.
  private var sourceSort: SearchResultsFilter? {
    if sourceSearch != nil { return sourceFilters }
    let tmdbFailed = titleSearch.loadFailed && titleSearch.answeredQuery != titleSearch.query
    guard showsTabs, tab == .all, catalog.searchField == nil, !catalog.filter.hasActiveFilters,
          !tmdbFailed else { return nil }
    return sourceFilters
  }

  private func sourceResults(_ search: TitleSearch) -> some View {
    SourceSearchResults(search: search, signedIn: true, filters: tabs.filters)
  }

  private var resultsSubtitle: String {
#if os(macOS)
    if let sourceSearch { return LibraryBrowserSubtitle.text(for: sourceSearch) }
    if showsUnifiedResults {
      return LibraryBrowserSubtitle.text(for: titleSearch, shown: unifiedCards.count,
                                         addsMore: catalog.hasMorePages || catalog.isLoading || titleSearch.canLoadMore)
    }
#else
    if showsUnifiedResults || sourceSearch != nil { return "" }
#endif
    return LibraryBrowserSubtitle.text(for: catalog)
  }

  /// Kinopub's rows still answer the empty field: the tab opened on a query it was not
  /// asked while another source was up.
  private var waitsForKinopub: Bool {
    showsTabs && catalog.isSearching && catalog.itemsQuery.isEmpty && !catalog.loadFailed
  }

  /// A typed query with nothing narrowing it is TMDB's answer with kino.pub's mixed in
  /// (`UnifiedSearch`). A filter, a sort's field («В актёрах») or a genre jump is kino.pub's
  /// listing alone: TMDB's results cannot be filtered by kino.pub's genres. TMDB's search
  /// failing for this query also leaves kino.pub's listing.
  private var showsUnifiedResults: Bool {
    guard tab == .all, catalog.isSearching, filterFieldAnchor == nil,
          namesOneTitle || (catalog.searchField == nil && !catalog.filter.hasActiveFilters),
          titleSearch.query == catalog.searchQuery else { return false }
    return !(titleSearch.loadFailed && titleSearch.answeredQuery != titleSearch.query)
  }

  /// kino.pub's hits join once TMDB has answered the same query. TMDB's first page waits for
  /// them a little (`askCommonList`), so the exact match among them leads from the start; later
  /// ones only add at the end, never push TMDB's down. Until then the last answer stays up, as it does as a guest.
  private var unifiedCards: [MediaCard] {
    let answered = titleSearch.answeredQuery == titleSearch.query
    let images = appContext.metadataService.images
    let kinopub = answered && catalog.itemsQuery == titleSearch.query
      ? catalog.items.map { UnifiedSearch.entry($0, images: images, isLate: !titleSearch.kinopubWasIn) } : []
    return UnifiedSearch.merge(query: titleSearch.answeredQuery,
                               hits: titleSearch.hits,
                               links: titleSearch.links,
                               kinopub: kinopub,
                               tmdbFinished: !titleSearch.canLoadMore || titleSearch.loadFailed,
                               known: titleSearch.known,
                               images: images)
  }

  @ViewBuilder
  private var unifiedResults: some View {
    let cards = sourceFilters.sorted(unifiedCards, hits: titleSearch.hits, links: titleSearch.links)
    let people = titleSearch.people
    let tmdbWaiting = titleSearch.answeredQuery != titleSearch.query && !titleSearch.loadFailed
    let similar = tmdbWaiting ? [] : similarCards(besides: cards)
    if cards.isEmpty && people.isEmpty && similar.isEmpty {
      if tmdbWaiting || titleSearch.isLoading || catalog.isLoading {
        LoadingIndicatorView()
      } else {
        SearchFoundNothing(text: catalog.searchQuery)
      }
    } else {
      resultsList(cards, people: people, similar: similar, pagination: unifiedPagination(count: cards.count))
      // A sort asks a few more pages, one at a time, as on a source's tab.
      .onChange(of: SortFill(isSorted: sourceFilters.filter.sort != .recentlyAdded, loaded: titleSearch.cards.count,
                             isLoading: titleSearch.isLoading), initial: true) { _, state in
        if state.isSorted, !state.isLoading { titleSearch.fillForFilter() }
      }
    }
  }

  /// The found titles as cards, people over them, near misses under them.
  private func resultsList(_ cards: [MediaCard], people: [TitleSearch.Person], similar: [MediaCard],
                           pagination: PaginationState) -> some View {
    MediaCardsListView(
      cards: cards,
      onLoadMoreContent: { card in
        guard card.id == cards.last?.id else { return }
        if tab == .all, titleSearch.canLoadMore, !titleSearch.isLoading { titleSearch.loadNextPage() }
        if let last = catalog.items.last { catalog.loadMoreContent(after: last) }
      },
      navigationLinkProvider: { card in
        if card.id > 0 {
          if let item = catalog.items.first(where: { $0.id == card.id }) {
            return SearchRoutesLinkProvider().link(for: item)
          }
          return Route.detailsById(card.id)
        }
        return titleSearch.item(for: card).map { Route.details($0) } ?? Route.detailsById(card.id)
      },
      contextMenuProvider: { card in
        if let item = catalog.items.first(where: { $0.id == card.id }) {
          return MediaCardContextMenus.entries(for: item, menu: cardMenu,
                                               pushRoute: { navigationState.push($0) },
                                               openURL: { openURL($0) })
        }
        if card.id > 0 {
          return MediaCardContextMenus.entries(for: card, surface: .shelf, menu: cardMenu,
                                               pushRoute: { navigationState.push($0) },
                                               openURL: { openURL($0) })
        }
        return MediaCardContextMenus.externalEntries(
          for: card,
          menu: cardMenu,
          onGoToTitle: { if let item = titleSearch.item(for: card) { navigationState.push(.details(item)) } },
          openURL: { openURL($0) },
          pushRoute: { navigationState.push($0) })
      },
      sections: MediaCardSection.search(cards, besidePeople: !people.isEmpty, similar: similar),
      pagination: pagination,
      onRetryPagination: {
        if tab == .all, titleSearch.loadFailed { titleSearch.retry() }
        if catalog.paginationFailed { catalog.retryPagination() }
        // kino.pub's first page failed (its API down): TMDB's answer stays up meanwhile.
        if catalog.loadFailed { Task { await catalog.refresh() } }
      },
      header: people.isEmpty ? nil : { inset in
        AnyView(SearchPeopleRail(title: "Search_People", people: people, inset: inset))
      },
      offersListLayout: true
    )
  }

  // MARK: Similar names

#if os(macOS)
  /// The Mac's query is a finished one.
  private static let similarPause: Swift.Duration = .zero
#else
  private static let similarPause = TitleSearch.typingPause
#endif

  /// What Кинопаб's keyless search is asked; empty where its names are not wanted.
  private var similarQuery: String {
    guard showsTabs, sourceSearch == nil, !namesOneTitle else { return "" }
    return fieldText.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Once Кинопаб's own search has answered the same text (or failed), so nothing that comes
  /// later pushes them down. A filter or «В актёрах» narrows the page; these would not be.
  private func similarCards(besides shown: [MediaCard]) -> [MediaCard] {
    let query = catalog.searchQuery
    guard !catalog.isLoading, catalog.itemsQuery == query || catalog.loadFailed,
          !catalog.filter.hasActiveFilters, catalog.searchField == nil || catalog.searchField == .title else { return [] }
    return similar.cards(for: query, besides: shown, images: appContext.metadataService.images)
  }

  private var kinopubCards: [MediaCard] {
    let images = appContext.metadataService.images
    return catalog.items.map { UnifiedSearch.entry($0, images: images).card }
  }

  /// «Кинопаб»'s tab found little: the same list, with the near misses under it.
  private var showsSimilarInKinopub: Bool {
    tab == .kinopub && catalog.isSearching && catalog.items.count <= SimilarTitles.fewResults
      && !similarCards(besides: kinopubCards).isEmpty
  }

  private var kinopubResultsWithSimilar: some View {
    let cards = kinopubCards
    let pagination = catalog.loadFailed ? PaginationState(phase: .failed, loadedCount: cards.count) : catalog.paginationState
    return resultsList(cards, people: [], similar: similarCards(besides: cards), pagination: pagination)
  }

  private struct SortFill: Equatable {
    let isSorted: Bool
    let loaded: Int
    let isLoading: Bool
  }

  private func unifiedPagination(count: Int) -> PaginationState {
    let tmdbMore = titleSearch.isLoading && titleSearch.answeredQuery == titleSearch.query
    if tmdbMore || catalog.isLoadingMore { return PaginationState(phase: .loading, loadedCount: count) }
    if (titleSearch.loadFailed && titleSearch.answeredQuery == titleSearch.query) || catalog.paginationFailed
        || catalog.loadFailed {
      return PaginationState(phase: .failed, loadedCount: count)
    }
    if !titleSearch.canLoadMore && !catalog.hasMorePages && !catalog.isLoading {
      return PaginationState(phase: .complete, loadedCount: count)
    }
    return .idle
  }
#else
  /// tvOS merges in `tvResults`.
  private var showsUnifiedResults: Bool { false }
  private var unifiedResults: some View { EmptyView() }
  /// The sources' tabs are `tvBody`'s scope bar; the SwiftUI fallback page has none.
  private var sourceSearch: TitleSearch? { nil }
  private func sourceResults(_ search: TitleSearch) -> some View { EmptyView() }
  private var showsSimilarInKinopub: Bool { false }
  private var kinopubResultsWithSimilar: some View { EmptyView() }
  private var waitsForKinopub: Bool { false }
#endif

  private func applyPending(_ pending: PendingSearch) {
    filterFieldAnchor = pending.title
#if !os(macOS)
    // The Mac's field and query already hold it (`openSearch`).
    searchFieldText = pending.title
#endif
    navigationTitleText = pending.title
    catalog.applyExternalFilter(pending.filter)
  }

  /// The open tab: the picked one while its source is still there.
  /// A link is read by the worker, which Кинопаб's own tab does not ask.
  private var tab: SearchTab {
    let tab = tabs.current(signedIn: authState.phase == .signedIn)
    return tab == .kinopub && namesOneTitle ? .all : tab
  }

  private var namesOneTitle: Bool {
#if os(macOS)
    ServiceCatalog.namesOneTitle(navigationState.macSearchQuery)
#else
    ServiceCatalog.namesOneTitle(searchFieldText)
#endif
  }

  /// A tab was opened: it is asked what the field holds now, unless it already answered that.
  private func openTab(text: String) {
    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let search = tabs.search(for: tab) {
      if search.query != query { search.reset() }
      search.update(query: query)
      return
    }
#if os(tvOS)
    // Its searches are by relevance in every tab, so this never changes there.
    let isReordered = catalog.rankByRelevance(false)
#else
    let isReordered = catalog.rankByRelevance(tab == .all)
#endif
    if filterFieldAnchor == nil, catalog.query != text {
      setCatalogQuery(text)
    } else if isReordered {
      // The same query in the other tab's order. The common list is asked again with it:
      // kept, it would take the new rows in above what it shows.
      if tab == .all { TitleSearch.shared.reset() }
      Task { await catalog.refresh() }
    }
    if tab == .all { askCommonList(query) }
  }

#if os(macOS)
  private func submit(_ query: String) {
    handleSearchFieldChange(query)
    askOpenTab(query)
  }

  /// Only the open tab asks; «Кинопаб» has the catalog alone.
  private func askOpenTab(_ query: String) {
    if tab == .all || query.isEmpty { askCommonList(query, pause: .zero) }
    sourceSearch?.update(query: query, pause: .zero)
  }

  /// The page is not there while another place is up, and its catalog still holds the query it
  /// left with: one submitted since is asked now. False when the catalog's own is current.
  private func resumeSubmittedQuery() -> Bool {
    let query = navigationState.macSearchQuery
    // A source's tab leaves the catalog behind on purpose (`handleSearchFieldChange`).
    guard query != filterFieldAnchor, query.isEmpty || tabs.search(for: tab) == nil else { return false }
    let before = catalog.searchQuery
    handleSearchFieldChange(query)
    return catalog.searchQuery != before
  }
#else
  private func resumeSubmittedQuery() -> Bool { false }
#endif

  /// Typing waits for a pause; the Mac's query comes whole.
  private func setCatalogQuery(_ text: String) {
#if os(macOS)
    catalog.submit(text)
#else
    catalog.query = text
#endif
  }

  private func handleSearchFieldChange(_ newValue: String) {
    if let anchor = filterFieldAnchor {
      guard newValue != anchor else { return }
      filterFieldAnchor = nil
      navigationTitleText = "Search".localized
      catalog.clearFilters()
      setCatalogQuery(newValue)
      return
    }
    // Kinopub is not asked for a query typed in another source's tab; an empty field is
    // its catalog again, whichever tab is open.
    if tabs.search(for: tab) == nil || newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      setCatalogQuery(newValue)
    }
    if newValue.trimmingCharacters(in: .whitespaces).isEmpty {
      navigationTitleText = "Search".localized
    }
  }

  private var showsPlaceholders: Bool {
    catalog.items.isEmpty && catalog.isLoading
  }

  /// A typed query that found nothing, or filters that left nothing (a genre jump, no
  /// query): both say so, the latter with «Сбросить все фильтры».
  private var showsEmptyMessage: Bool {
    catalog.items.isEmpty && !catalog.isLoading
      && (catalog.isSearching || catalog.filter.hasActiveFilters)
  }
}

/// What a page of titles leaves out, the filter menu's «Скрыть». Nothing by default; one choice
/// for collections and studios on Apple TV and for people's pages elsewhere.
struct HiddenTitles: OptionSet {
  let rawValue: Int

  static let watched = HiddenTitles(rawValue: 1)
  static let bookmarks = HiddenTitles(rawValue: 2)

  static let storageKey = "tv.titles.hides"
  static let choices: [(id: String, titleKey: String, hides: HiddenTitles)] = [
    ("watched", "Filter_Hide_Watched", .watched),
    ("bookmarks", "Filter_Hide_Bookmarks", .bookmarks)
  ]

  init(rawValue: Int) { self.rawValue = rawValue }

  /// From the ids the menu closed with.
  init(picked: Set<String>) {
    self = Self.choices.reduce(into: []) { if picked.contains($1.id) { $0.insert($1.hides) } }
  }

  /// The ones to leave out of `cards`, as this device and the account's other devices know them.
  @MainActor
  func ids(in cards: [MediaCard]) -> Set<Int> {
    let viewer = AppContext.shared.viewerState
    return Set(cards.filter { card in
      (contains(.watched) && viewer.state(for: card.ref, reported: card.reportedState).isWatched)
        || (contains(.bookmarks) && Self.isBookmarked(card))
    }.map(\.id))
  }

  /// In a folder of Кинопаб, or in the list kept without it.
  @MainActor
  private static func isBookmarked(_ card: MediaCard) -> Bool {
    BookmarkMembershipStore.shared.isBookmarked(card.itemID,
                                                serverHint: card.reportedState.bookmarkFolderIDs ?? [])
      || LocalBookmarkStore.shared.contains(card.itemID)
  }
}

#if os(tvOS)
/// How a page of titles looks on Apple TV: the other devices' «Постеры» and «Список»
/// (`MediaGridLayout`), and the wide cards Sasha asked for here, «Обложки» (2026-12-26).
enum TVTitlesLayout: String, CaseIterable {
  case posters, wide, list

  static let storageKey = "tv.titles.layout"

  var titleKey: String {
    switch self {
    case .posters: MediaGridLayout.posters.titleKey
    case .wide: "Covers"
    case .list: MediaGridLayout.list.titleKey
    }
  }

  var systemImage: String {
    switch self {
    case .posters: MediaGridLayout.posters.systemImage
    case .wide: MediaCardRailStyle.wide.systemImage
    case .list: MediaGridLayout.list.systemImage
    }
  }

  /// A row of the list carries every line the Mac's does, two across.
  var columns: Int {
    switch self {
    case .posters: 6
    case .wide: 4
    case .list: 2
    }
  }
}

/// The pull-downs above tvOS search results: type, genre, country, years, the other
/// filters, and the sort at the trailing end. System `UIButton` menus
/// (`TVPageChip.menu`); every pick is a `LibraryFilter` change. What the server applies
/// (verified live 2026-09-26, piratic-watch docs/player-app/providers/kinopub/video.md): type, genre, country (a
/// comma is OR), year and rating ranges (`conditions[]`), quality ("at least"),
/// finished. AC3 and "no adverts" are filtered on the device from fields every result
/// carries. Language, voiceover, age and subtitles are not offered: the mobile API
/// ignores every form of them tried.
///
/// Type, genre and country are multi-select — a pick toggles and the menu stays up.
/// Every type is on by default (no `type` sent); no genre, no country by default.
enum TVSearchFilters {
  static let type = "type", genre = "genre", country = "country", years = "years"
  static let facets = "facets", sort = "sort"
  private static let any = "any"
  static let rating = "rating", scope = "scope"
  /// The round × that clears every filter. Off for now (2026-09-26): the row starts
  /// with sort and Filters, and the × pushed every pill along when it appeared.
  static let clear = "clear"
  /// Where a typed query looks (`field=`): everywhere (three requests, see
  /// `LibraryCatalog.searchesEveryField`), or titles / actors / directors alone.
  private static let scopes: [(field: SearchItemsRequest.Field, optionKey: String)] = [
    (.title, "Scope_TitlesOnly"), (.cast, "Scope_InActors"), (.director, "Scope_InDirectors")
  ]

  /// The kinds on — empty is "Все".
  static func selectedKinds(_ filter: LibraryFilter) -> Set<CatalogKind> { filter.kinds }

  /// Sort, and — when the page's listing can actually be narrowed — the type
  /// pull-down. Search keeps the full row (`row`); a collection can only be
  /// reordered, and a person's credits take type because `/v1/items` does.
  /// The Library header draws the same chips inside `TVPageHeaderView`.
  @MainActor
  static func controlChips<Catalog: FilterBarDriver>(catalog: Catalog,
                                                     includeType: Bool,
                                                     showsTitle: Bool = true) -> [TVPageChip] {
    let filter = catalog.filter
    let sortChip = TVPageChip(
      id: sort,
      title: catalog.sortTitleKey(filter.sort).localized,
      systemImage: "arrow.up.arrow.down",
      menu: sortMenu(catalog),
      isActive: false,
      showsTitle: showsTitle
    )
    return includeType ? [sortChip, typeChip(for: filter, kinds: catalog.filterKinds)] : [sortChip]
  }

  // MARK: A list's page

  static let works = "works", layout = "layout", hide = "hide"
  /// History's own: «Объединять сериалы» and the date grouping.
  static let viewOptions = "viewOptions", combineShows = "combineShows"

  /// The row over a collection's or a studio's titles, from the left (Sasha, 2026-12-25): the order
  /// with its direction, films or series, the look, and what to hide.
  /// `works`: nil where all are of one kind.
  @MainActor
  static func titleControls<Catalog: FilterBarDriver>(catalog: Catalog, works: TVPageChip?,
                                                      layout: TVTitlesLayout,
                                                      hides: HiddenTitles) -> TVPageSection {
    let order = TVPageChip(id: sort, title: catalog.sortLine(catalog.filter, separator: " ∙ "),
                           systemImage: "arrow.up.arrow.down", menu: sortMenu(catalog))
    // The picked look's icon without its name, as `LibraryViewOptionsMenu` on the Mac.
    let look = TVPageChip(
      id: Self.layout, title: "\("View Options".localized), \(layout.titleKey.localized)",
      systemImage: layout.systemImage,
      menu: .init(options: TVTitlesLayout.allCases.map {
        .init(id: $0.rawValue, title: $0.titleKey.localized, systemImage: $0.systemImage)
      }, selectedID: layout.rawValue),
      showsTitle: false, showsChevron: true)
    // The search's Filters button (Sasha, 2026-12-26). The filled glyph says something is hidden;
    // the button itself is never filled: white without focus looked like a second focus.
    let filters = TVPageChip(
      id: hide, title: "Filters".localized,
      systemImage: hides.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill",
      menu: .init(nodes: [.section(title: "Filter_Hide".localized, children: HiddenTitles.choices.map {
        option($0.id, $0.titleKey.localized, hides.contains($0.hides))
      })], keepsPresented: true),
      showsTitle: false)
    return .chips(id: "filters", title: nil, chips: [order, works, look, filters].compactMap { $0 })
  }

  /// Films, series or both, with how many of each where that is known.
  static func worksChip(_ picked: PersonFilmography.Kind?,
                        count: (PersonFilmography.Kind?) -> Int?) -> TVPageChip {
    func title(_ kind: PersonFilmography.Kind?) -> String {
      let name = (kind?.titleKey ?? "All").localized
      return count(kind).map { "\(name) (\($0.formatted()))" } ?? name
    }
    let kinds: [PersonFilmography.Kind?] = [nil, .movies, .series]
    return TVPageChip(id: works, title: title(picked),
                      menu: .init(options: kinds.map { .init(id: $0?.rawValue ?? any, title: title($0)) },
                                  selectedID: picked?.rawValue ?? any),
                      isActive: picked != nil)
  }

  /// The titles in the picked look.
  @MainActor
  static func titleGrid(id: String, title: String? = nil, count: String? = nil,
                        layout: TVTitlesLayout, loadsMore: Bool = false, cards: [MediaCard]) -> TVPageSection {
    switch layout {
    case .posters:
      .posters(id: id, title: title, count: count, flow: .grid, caption: .always, loadsMore: loadsMore, cards: cards)
    case .wide:
      .stills(id: id, title: title, count: count, columns: layout.columns, flow: .grid, caption: .alwaysWithPart, loadsMore: loadsMore,
              cards: cards.map { $0.asWideTitleCard(tmdbKey: ExternalTitle(itemID: $0.itemID)?.tmdbKey) })
    case .list:
      .titleRows(id: id, title: title, count: count, columns: layout.columns, loadsMore: loadsMore,
                 cards: cards.map { card in
                   var card = card
                   card.listMarks = CatalogRowMarkReader.app.marks(card)
                   return card
                 })
    }
  }

  /// The grid's skeleton, in the picked look too.
  static func titlePlaceholder(id: String, layout: TVTitlesLayout) -> TVPageSection {
    let kind: TVPageCellKind = switch layout {
    case .posters: .poster
    case .wide: .still
    case .list: .titleRow
    }
    return .placeholder(id: id, title: nil, kind: kind, columns: layout.columns, flow: .grid)
  }

  static let folderDelete = "folder.delete"
  static let folderActions = "folder.actions"

  /// One ellipsis before sort: Delete in a system menu, the same action the
  /// sidebar context menu uses.
  @MainActor
  static func folderActionChips() -> [TVPageChip] {
    [
      TVPageChip(
        id: folderActions,
        title: "Library_FolderMenu".localized,
        systemImage: "ellipsis",
        menu: .init(nodes: [
          .option(.init(id: folderDelete, title: "Delete Folder".localized, systemImage: "trash",
                        isDestructive: true),
                  isSelected: false)
        ]),
        showsTitle: false
      )
    ]
  }

  /// Library section header: sort and Type; a folder puts the ellipsis before sort.
  /// Subscriptions sorts only: all of them are series, and kino.pub lists just the ones with
  /// episodes left to watch, so there is no «Все» to switch to (Sasha, 2026-12-23).
  @MainActor
  static func libraryHeaderChips(catalog: LibrarySectionCatalog,
                                 section: LibrarySection) -> [TVPageChip] {
    switch section {
    case .watchlist:
      return controlChips(catalog: catalog, includeType: false, showsTitle: false)
    case .folder where section != .localBookmarks:
      return folderActionChips() + controlChips(catalog: catalog, includeType: true, showsTitle: false)
    // Newest first and no sort: it could only reorder the pages already loaded
    // (Sasha, 2026-12-26). The View Options of the iPhone's toolbar and the Mac's View menu.
    case .history:
      return [historyOptions(),
              typeChip(for: catalog.filter, kinds: catalog.filterKinds)]
    default:
      return controlChips(catalog: catalog, includeType: true, showsTitle: false)
    }
  }

  /// Joining by series, then one of the date groupings: one of those is always checked, so the
  /// names keep their place when the switch over them turns. The glyph people know from the
  /// search's Filters (Sasha, 2026-12-26).
  static func historyOptions() -> TVPageChip {
    let dates = HistorySectioning.choices.map {
      option($0.rawValue, $0.titleKey.localized, $0 == HistorySectioning.current)
    }
    return TVPageChip(
      id: viewOptions, title: "View Options".localized, systemImage: "line.3.horizontal.decrease",
      menu: .init(nodes: [option(combineShows, "Combine Shows".localized, HistoryGrouping.current == .byShow),
                          .section(title: "Group By Date".localized, children: dates)]),
      showsTitle: false)
  }

  /// Type — "Все" on top, checked by default. Types combine freely; the presets
  /// (anime, cartoons, shorts, stand-up) stand alone under a divider.
  @MainActor
  static func typeChip(for filter: LibraryFilter, kinds offered: [CatalogKind]) -> TVPageChip {
    let kinds = selectedKinds(filter)
    let presets = [CatalogKind.anime, .cartoons, .shorts, .standup].filter(offered.contains)
    let kindOption = { (kind: CatalogKind) in option(kind.rawValue, kind.titleKey.localized, kinds.contains(kind)) }
    return TVPageChip(
      id: type,
      title: kindsTitle(kinds),
      menu: .init(nodes: [.section(title: nil, children: [option(any, "All".localized, kinds.isEmpty)]
                                    + offered.filter { $0.axis == .type }.map(kindOption))]
                    + (presets.isEmpty ? [] : [.section(title: nil, children: presets.map(kindOption))]),
                  keepsPresented: true, exclusiveOptionID: any,
                  optionGroups: Dictionary(uniqueKeysWithValues: CatalogKind.allCases.map {
                    ($0.rawValue, $0.axis == .type ? 0 : 1)
                  }),
                  soloGroups: [1]),
      isActive: !kinds.isEmpty
    )
  }

  /// A genre's filter name — the plural ("Военные", "Вестерны") where there is one.
  static func genreTitle(_ genre: MediaGenre) -> String {
    GenrePluralName.title(of: genre)
  }

  /// "Драма", or "Драма +2" for several.
  private static func summary(_ titles: [String], none: String) -> String {
    guard let first = titles.first else { return none }
    return titles.count == 1 ? first : "\(first) +\(titles.count - 1)"
  }

  /// The sort fields as Apple Podcasts lists them (`SortMenuSections` on the other
  /// platforms): names that never change, the checked one with its direction under it;
  /// picking it again turns the direction round (`apply`). No icons on the TV (Sasha, 2026-12-26).
  @MainActor
  static func sortMenu<Catalog: FilterBarDriver>(_ catalog: Catalog) -> TVPageChip.Menu {
    let filter = catalog.filter
    return .init(options: catalog.sortOrders.map { order in
      let direction = filter.sortDescending ? order.descendingTitleKey : order.ascendingTitleKey
      return .init(id: order.rawValue, title: catalog.sortTitleKey(order).localized,
                   subtitle: order == filter.sort && catalog.sortHasDirection(order) ? direction.localized : nil)
    }, selectedID: filter.sort.rawValue)
  }

  private static func option(_ id: String, _ title: String, _ selected: Bool) -> TVPageChip.MenuNode {
    .option(.init(id: id, title: title), isSelected: selected)
  }

  @MainActor
  static func row<Catalog: FilterBarDriver>(catalog: Catalog, searching: Bool) -> TVPageSection {
    let filter = catalog.filter
    let kinds = selectedKinds(filter)
    let genreAxis = kinds.contains { $0.axis == .genre }
    let typeChip = Self.typeChip(for: filter, kinds: catalog.filterKinds)

    // Genre — one list, a divider between sets, each set largest first; only the sets
    // the chosen kinds use. Gone while a preset is on: the preset owns the `genre`
    // parameter, and the API has no genre AND (a comma is OR, `genre[]` is a 502).
    let sets = kinds.isEmpty ? Set(GenreKind.allCases) : Set(kinds.flatMap(\.genreKinds))
    let picked = Set(filter.genreIDs)
    let sections = GenreKind.allCases.filter(sets.contains).map { kind in
      GenrePopularity.sorted(catalog.genres.filter { $0.kind == kind })
        .map { option("\($0.id)", genreTitle($0), picked.contains($0.id)) }
    }.filter { !$0.isEmpty }
    let anyGenre = option(any, "Any_Masculine".localized, picked.isEmpty)
    let genreNodes: [TVPageChip.MenuNode] = sections.enumerated().map { index, options in
      .section(title: nil, children: index == 0 ? [anyGenre] + options : options)
    }
    let genreChip = TVPageChip(
      id: genre,
      title: summary(catalog.genres.filter { picked.contains($0.id) }.map(genreTitle), none: "Genre".localized),
      menu: .init(nodes: genreNodes.isEmpty ? [anyGenre] : genreNodes, keepsPresented: true, exclusiveOptionID: any),
      isActive: !picked.isEmpty
    )

    // Country — kino.pub's popularity order, "Любая" first.
    let countries = filter.countryIDs
    let countryChip = TVPageChip(
      id: country,
      title: summary(catalog.countries.filter { countries.contains($0.id) }.map(\.title), none: "Country".localized),
      menu: .init(nodes: [option(any, "Any_Feminine".localized, countries.isEmpty)]
                    + catalog.countries.map { option("\($0.id)", $0.title, countries.contains($0.id)) },
                  keepsPresented: true, exclusiveOptionID: any),
      isActive: !countries.isEmpty
    )

    let yearsChip = TVPageChip(
      id: years,
      title: yearsTitle(filter),
      menu: .init(nodes: yearNodes(filter)),
      isActive: filter.yearFrom != nil || filter.yearTo != nil
    )

    // Rating — Kinopoisk and IMDb, each from–to.
    let ratingChip = TVPageChip(
      id: rating,
      title: ratingTitle(filter) ?? "Filter_Rating".localized,
      menu: .init(nodes: ratingNodes(filter)),
      isActive: ratingTitle(filter) != nil
    )

    // A typed query: where to look, then the type — kino.pub's search takes nothing
    // else (for now; the other picks stay and come back with the empty field).
    if searching {
      let current = catalog.searchField
      let scopeChip = TVPageChip(
        id: scope,
        // The pick itself, as the menu words it.
        title: scopes.first { $0.field == current }?.optionKey.localized ?? "Scope_Everywhere".localized,
        menu: .init(nodes: [option("scope.all", "Scope_Everywhere".localized, current == nil)]
                      + scopes.map { option("scope.\($0.field.rawValue)", $0.optionKey.localized, current == $0.field) }),
        isActive: current != nil
      )
      return .chips(id: "filters", title: nil, chips: [typeChip, scopeChip])
    }

    // Sort, then Filters (a round icon until something in it is set, then what is
    // set), then the stack — Тип, Жанр, Рейтинг, Год, Страна — with the ones in play
    // moved to its front in that order. A horizontal rail: nothing is pinned to the
    // trailing edge for a longer row to run into.
    // Sort is a round icon of fixed size, like Filters at rest: the order's name is
    // in its menu (and is the button's accessibility label), not on the row.
    let sortChip = TVPageChip(
      id: sort,
      title: catalog.sortTitleKey(filter.sort).localized,
      systemImage: "arrow.up.arrow.down",
      menu: sortMenu(catalog),
      showsTitle: false
    )
    let facetsLabel = facetsTitle(filter)
    let facetsChip = TVPageChip(
      id: facets,
      title: facetsLabel ?? "Filters".localized,
      // Filled once something in it is set — the label beside it says what.
      systemImage: facetsLabel == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill",
      menu: .init(nodes: facetNodes(filter, episodic: kinds.isEmpty || kinds.contains(where: \.isEpisodic),
                                     offersAdded: catalog.offersAddedFilter)),
      isActive: facetsLabel != nil,
      showsTitle: facetsLabel != nil
    )
    let stack = [typeChip, genreAxis ? nil : genreChip, ratingChip, yearsChip, countryChip].compactMap { $0 }
    // if filter.hasActiveFilters { × — see `clear` }
    return .chips(id: "filters", title: nil,
                  chips: [sortChip, facetsChip] + stack.filter(\.isActive) + stack.filter { !$0.isActive })
  }

  /// "Тип", "Фильмы", "Фильмы и сериалы", "Без концертов" (every type but one), or
  /// "Фильмы +2".
  private static func kindsTitle(_ kinds: Set<CatalogKind>) -> String {
    guard !kinds.isEmpty else { return "Type".localized }
    let picked = CatalogKind.allCases.filter(kinds.contains)
    let typeKinds = CatalogKind.allCases.filter { $0.axis == .type }
    if picked.count == typeKinds.count - 1, picked.allSatisfy({ $0.axis == .type }),
       let missing = typeKinds.first(where: { !kinds.contains($0) }) {
      return missing.withoutTitleKey.localized
    }
    if picked.count == 2 {
      return String(format: "%@ and %@".localized, picked[0].titleKey.localized, picked[1].titleKey.localized.lowercased())
    }
    return summary(picked.map { $0.titleKey.localized }, none: "Type".localized)
  }

  // MARK: Years

  private static var currentYear: Int { Calendar.current.component(.year, from: Date()) }
  /// kino.pub's catalogue starts in 1912 — the lower bound, and the default "from".
  private static let firstYear = 1912

  /// Default: 1912 to this year — no condition sent. A bound at its default is `nil`.
  private static func yearsTitle(_ filter: LibraryFilter) -> String {
    switch (filter.yearFrom, filter.yearTo) {
    case let (from?, to?): return from == to ? "\(from)" : "\(from)–\(to)"
    case let (from?, nil): return String(format: "from %lld".localized, from)
    case let (nil, to?): return String(format: "to %lld".localized, to)
    default: return "Filter_Year".localized
    }
  }

  /// "Начиная с ▸" (1912 checked by default, this year first in the list for reach) and
  /// "До ▸" (this year by default). A pick closes the menu and applies at once.
  private static func yearNodes(_ filter: LibraryFilter) -> [TVPageChip.MenuNode] {
    let years = Array((firstYear...currentYear).reversed())
    let from = filter.yearFrom ?? firstYear
    let to = filter.yearTo ?? currentYear
    return [
      .submenu(title: "Years_From".localized, subtitle: "\(from)",
               children: years.map { option("from.\($0)", "\($0)", from == $0) }),
      .submenu(title: "Years_To".localized, subtitle: "\(to)",
               children: years.map { option("to.\($0)", "\($0)", to == $0) })
    ]
  }

  // MARK: Filters

  /// "От" 0…9 up, "До" 10…1 down — the ends of the scale are no bound, so low ratings
  /// are as findable as high ones.
  private static let ratingFloors = Array(0...9)
  private static let ratingCeilings = Array((1...10).reversed())

  /// "5+" (up to the top of the scale) or "7–9".
  private static func ratingRange(_ min: Double?, _ max: Double?) -> String {
    let lo = min.map(Int.init) ?? 0
    let hi = max.map(Int.init) ?? 10
    return hi == 10 ? "\(lo)+" : "\(lo)–\(hi)"
  }

  /// "КП 5+", "IMDb 7–9", "КП 5+, IMDb 7–9" — only what is set; `nil` when neither is.
  private static func ratingTitle(_ filter: LibraryFilter) -> String? {
    var parts: [String] = []
    if filter.kinopoiskMin != nil || filter.kinopoiskMax != nil {
      parts.append("\("Filter_KP_Short".localized) \(ratingRange(filter.kinopoiskMin, filter.kinopoiskMax))")
    }
    if filter.imdbMin != nil || filter.imdbMax != nil {
      parts.append("IMDb \(ratingRange(filter.imdbMin, filter.imdbMax))")
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// Kinopoisk ▸ and IMDb ▸, each "от" 0…9 and "до" 10…1, the range as the second line.
  private static func ratingNodes(_ filter: LibraryFilter) -> [TVPageChip.MenuNode] {
    func range(_ prefix: String, _ name: String, _ min: Double?, _ max: Double?) -> TVPageChip.MenuNode {
      let lo = min.map(Int.init) ?? 0
      let hi = max.map(Int.init) ?? 10
      return .submenu(title: name, subtitle: String(format: "Filter_Range %lld %lld".localized, lo, hi), children: [
        .section(title: "Range_From".localized,
                 children: ratingFloors.map { option("\(prefix).min.\($0)", "\($0)", lo == $0) }),
        .section(title: "Range_To".localized,
                 children: ratingCeilings.map { option("\(prefix).max.\($0)", "\($0)", hi == $0) })
      ])
    }
    return [range("kp", "Filter_Kinopoisk".localized, filter.kinopoiskMin, filter.kinopoiskMax),
            range("imdb", "IMDb", filter.imdbMin, filter.imdbMax)]
  }

  /// What Filters holds when anything in it is set — "4K", "от 720p", "4K, завершённые"
  /// — or `nil` (the chip is then a round icon).
  private static func facetsTitle(_ filter: LibraryFilter) -> String? {
    var parts: [String] = []
    if let quality = filter.minimumQuality {
      parts.append(quality == .uhd4K ? quality.title : String(format: "Filter_From %@".localized, quality.title))
    }
    if filter.finishedOnly {
      let status = "Status_Finished".localized
      parts.append(parts.isEmpty ? status : status.lowercased())
    }
    if let days = filter.createdWithinDays {
      let added = LibraryFilter.addedTitle(days: days)
      parts.append(parts.isEmpty ? added : added.lowercased())
    }
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  private static let qualities: [VideoQuality] = [.uhd4K, .fullHD1080, .hd720]

  /// "Только 4K", "Full HD 1080p+", "HD 720p+" — each at least that good.
  private static func qualityTitle(_ quality: VideoQuality) -> String {
    switch quality {
    case .uhd4K: "Quality_4K_Only".localized
    case .fullHD1080: "Full HD 1080p+"
    case .hd720: "HD 720p+"
    case .sd480: "SD 480p+"
    }
  }

  /// Quality and — while an episodic type is on — status, as submenus with their
  /// value as the second line.
  private static func facetNodes(_ filter: LibraryFilter, episodic: Bool, offersAdded: Bool) -> [TVPageChip.MenuNode] {
    // "Любое" first and checked by default.
    let quality = TVPageChip.MenuNode.submenu(
      title: "Quality".localized,
      subtitle: filter.minimumQuality.map(qualityTitle) ?? "Any_Neuter".localized,
      children: [option("q.any", "Any_Neuter".localized, filter.minimumQuality == nil)]
        + qualities.map { option("q.\($0.rawValue)", qualityTitle($0), filter.minimumQuality == $0) }
    )
    // Only what the server filters: no AC3 / adverts facets (the API ignores both; a
    // client-side filter breaks paging), "finished only" while an episodic type is on.
    var nodes: [TVPageChip.MenuNode] = [quality]
    // Статус ▸ Все ✓ / Завершённые. No "airing": the API cannot select it.
    if episodic {
      nodes.append(.submenu(title: "Filter_Status".localized,
                            subtitle: (filter.finishedOnly ? "Status_Finished" : "All").localized,
                            children: [option("status.all", "All".localized, !filter.finishedOnly),
                                       option("status.finished", "Status_Finished".localized, filter.finishedOnly)]))
    }
    if offersAdded {
      let picked = filter.createdWithinDays
      nodes.append(.submenu(title: "Filter_Added".localized,
                            subtitle: picked.map(LibraryFilter.addedPeriodTitle) ?? "Added_Any".localized,
                            children: [option("added.any", "Added_Any".localized, picked == nil)]
                              + LibraryFilter.addedChoices(picked: picked).map {
                                option("added.\($0)", LibraryFilter.addedPeriodTitle(days: $0), picked == $0)
                              }))
    }
    return nodes
  }

  // MARK: Picks

  @MainActor
  static func apply<Catalog: FilterBarDriver>(chip: String, option: String, to catalog: Catalog) {
    // Type, genre and country are multi-selects: they arrive whole, through
    // `applySelection`, when their menu closes.
    switch chip {
    case years:
      let parts = option.split(separator: ".").map(String.init)
      guard parts.count == 2 else { return }
      guard let picked = Int(parts[1]) else { return }
      catalog.update { filter in
        filter.years = nil
        // A bound at its default (1912 / this year) is no condition at all.
        if parts[0] == "from" {
          filter.yearFrom = picked == firstYear ? nil : picked
        } else {
          filter.yearTo = picked == currentYear ? nil : picked
        }
        // A crossed range reads as "that one year".
        if let from = filter.yearFrom, let to = filter.yearTo, from > to {
          if parts[0] == "from" { filter.yearTo = from } else { filter.yearFrom = to }
        }
      }
    case facets, rating:
      applyFacet(option, to: catalog)
    case scope:
      let id = String(option.dropFirst("scope.".count))
      catalog.updateSearchField(SearchItemsRequest.Field(rawValue: id))
    case sort:
      if let order = MediaSortOrder(rawValue: option) {
        catalog.update {
          if $0.sort == order {
            if catalog.sortHasDirection(order) { $0.sortDescending.toggle() }
          } else {
            $0.sort = order
            $0.sortDescending = order.prefersDescending
          }
        }
      }
    default:
      break
    }
  }

  /// A multi-select menu closed: its whole selection at once.
  @MainActor
  static func applySelection<Catalog: FilterBarDriver>(chip: String, selection: Set<String>, to catalog: Catalog) {
    let everything = selection.contains(any) || selection.isEmpty
    switch chip {
    case type:
      catalog.update { filter in
        let kinds = everything ? [] : Set(selection.compactMap(CatalogKind.init(rawValue:)))
        filter.kinds = kinds
        filter.contentType = nil
        filter.contentTypes = []
        // Genres of a set no chosen kind uses no longer apply; nor does "finished"
        // without an episodic kind.
        let sets = kinds.isEmpty ? Set(GenreKind.allCases) : Set(kinds.flatMap(\.genreKinds))
        let applicable = Set(catalog.genres.filter { $0.kind.map(sets.contains) ?? true }.map(\.id))
        // A preset owns the `genre` parameter — its genre chip is gone, and so are picks.
        filter.genreIDs = kinds.contains { $0.axis == .genre } ? [] : filter.genreIDs.filter(applicable.contains)
        filter.genreID = nil
        if !kinds.isEmpty, !kinds.contains(where: \.isEpisodic) { filter.finishedOnly = false }
      }
    case genre:
      catalog.update { filter in
        filter.genreID = nil
        filter.genreIDs = everything ? [] : selection.compactMap(Int.init).sorted()
      }
    case country:
      catalog.update { filter in
        filter.countryID = nil
        filter.countryIDs = everything ? [] : Set(selection.compactMap(Int.init))
      }
    default:
      break
    }
  }

  @MainActor
  private static func applyFacet<Catalog: FilterBarDriver>(_ option: String, to catalog: Catalog) {
    let parts = option.split(separator: ".").map(String.init)
    if parts.count == 2, parts[0] == "status" {
      catalog.update { $0.finishedOnly = parts[1] == "finished" }
      return
    }
    if parts.count == 2, parts[0] == "added" {
      catalog.update { $0.createdWithinDays = Int(parts[1]) }
      return
    }
    if parts.count == 2, parts[0] == "q" {
      catalog.update { $0.minimumQuality = Int(parts[1]).flatMap(VideoQuality.init(rawValue:)) }
      return
    }
    // "kp.min.7", "imdb.max.any"
    guard parts.count == 3, let number = Double(parts[2]) else { return }
    // The ends of the scale are no bound at all.
    let value: Double? = (parts[1] == "min" && number <= 0) || (parts[1] == "max" && number >= 10) ? nil : number
    catalog.update { filter in
      switch (parts[0], parts[1]) {
      case ("kp", "min"): filter.kinopoiskMin = value
      case ("kp", "max"): filter.kinopoiskMax = value
      case ("imdb", "min"): filter.imdbMin = value
      case ("imdb", "max"): filter.imdbMax = value
      default: break
      }
      // A crossed range reads as "exactly that".
      if let lo = filter.kinopoiskMin, let hi = filter.kinopoiskMax, lo > hi {
        if parts[1] == "min" { filter.kinopoiskMax = lo } else { filter.kinopoiskMin = hi }
      }
      if let lo = filter.imdbMin, let hi = filter.imdbMax, lo > hi {
        if parts[1] == "min" { filter.imdbMax = lo } else { filter.imdbMin = hi }
      }
    }
  }
}

#endif

/// Recent queries, newest first, on this device only. The system keeps no search
/// history of its own; HIG asks for recents among the suggestions and for a way to
/// clear them (Settings › Storage & Data › Search).
enum SearchHistory {
  private static let key = "search.recentQueries"
  /// The Mac's own list until 2026-12-07; folded in once so nothing typed there is lost.
  private static let legacyMacKey = "macSearchRecents"
  private static let limit = 8

  static var recent: [String] {
    let defaults = UserDefaults.standard
    let stored = defaults.stringArray(forKey: key) ?? []
    guard let legacy = defaults.stringArray(forKey: legacyMacKey) else { return stored }
    var merged = stored
    for query in legacy where !merged.contains(where: { $0.caseInsensitiveCompare(query) == .orderedSame }) {
      merged.append(query)
    }
    merged = Array(merged.prefix(limit))
    defaults.set(merged, forKey: key)
    defaults.removeObject(forKey: legacyMacKey)
    return merged
  }

  static func record(_ query: String) {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    // A test copy shares the viewer's settings: its queries are not theirs.
    guard trimmed.count >= 2, !BackgroundCopy.isOn, !ServiceCatalog.namesOneTitle(trimmed) else { return }
    var list = recent.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
    list.insert(trimmed, at: 0)
    UserDefaults.standard.set(Array(list.prefix(limit)), forKey: key)
  }

  static func clear() {
    UserDefaults.standard.removeObject(forKey: key)
  }
}

private extension MediaCard {
  /// Title or original title contains the query, ignoring case and diacritics
  /// ("ё" finds "е", "Вильнев" finds "Вильнёв").
  func matchesSearch(_ query: String) -> Bool {
    let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    if title.range(of: query, options: options) != nil { return true }
    if let subtitle, subtitle.range(of: query, options: options) != nil { return true }
    return false
  }
}

/// What an empty search field offers before anything has been typed.
///
/// Recents can only answer once there *are* recents, so a first-run field had nothing
/// to say until the user guessed a query and pressed Return. These are examples, not
/// analytics: `/v1/items/search` matches `title`, `director` and `cast`, so a name is
/// as good a starting point as a title, and each one lands on a real, populated page.
enum SearchStarters {
  /// Who and what is current right now (`TitleSearch`: TMDB, IMDb, Trakt) once the worker
  /// has answered; the fixed examples until then or offline.
  @MainActor
  static var current: [String] {
    let search = TitleSearch.shared
    let live = zip(search.trendingPeople.prefix(4).map(\.name), search.trendingCards.prefix(4).map(\.title))
      .flatMap { [$0, $1] }
    return live.isEmpty ? queries : live
  }

  static let queries: [String] = [
    "Нолан",
    "Тарантино",
    "Вильнёв",
    "Киану Ривз",
    "Дюна",
    "Во все тяжкие"
  ]
}

#if os(tvOS)
/// Owns Search's catalog and pre-warms the system keyboard when the tab bar is
/// created, not when the Search tab is first selected. Catalog items load in
/// the background; the first paint is the field, keyboard and filters.
@MainActor
final class TVSearchTabModel: ObservableObject {
  let catalog: LibraryCatalog
  private var started = false

  init(catalog: LibraryCatalog) {
    self.catalog = catalog
  }

  func startIfNeeded() {
    guard !started else { return }
    started = true
    TVSearchChrome.prewarm()
    // The suggestion row's starters. Asked for once Search was open, they replaced the fixed
    // ones under the viewer's eyes.
    TitleSearch.shared.loadTrending()
    Task { await catalog.load() }
  }
}

struct TVSearchSessionContainer<Content: View>: View {
  @StateObject private var session: TVSearchTabModel
  let content: (TVSearchTabModel) -> Content

  init(catalog: @autoclosure @escaping () -> LibraryCatalog,
       @ViewBuilder content: @escaping (TVSearchTabModel) -> Content) {
    _session = StateObject(wrappedValue: TVSearchTabModel(catalog: catalog()))
    self.content = content
  }

  var body: some View {
    content(session)
      .onAppear { session.startIfNeeded() }
  }
}
#endif

struct SearchView_Previews: PreviewProvider {
  static let navState = NavigationState()

  static var previews: some View {
    SearchView(catalog: LibraryCatalog(itemsService: VideoContentServiceMock(),
                                       authState: AuthState(authService: AuthorizationServiceMock(),
                                                            accessTokenService: AccessTokenServiceMock()),
                                       errorHandler: ErrorHandler()))
    .environment(navState)
  }
}
