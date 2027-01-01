//
//  HistoryView.swift
//  Piratic
//

import SwiftUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI
import OSLog
import PiraticLogging

/// macOS View-menu preference for the History grid. Default is landscape (episode
/// stills when the history payload carries a thumbnail).
enum HistoryCardLayout: String, CaseIterable, Identifiable {
  case landscape
  case posters

  var id: String { rawValue }

  static let storageKey = "historyCardLayout"

  var titleKey: String {
    switch self {
    case .landscape: return "Landscape"
    case .posters: return "Posters"
    }
  }
}

/// Whether the history list folds several episodes of one series in a row into a single card,
/// which counts them and opens them out on a press (Sasha, 2026-12-26 and 2027-01-01).
///
/// **Off by default, on purpose.** History is one row per play, and collapsing it was
/// the shipped behaviour with no way out — someone working through a season saw one
/// card where the API had sent twenty, and no indication that anything had been
/// merged. The default is now what the API actually returned; collapsing is a choice.
enum HistoryGrouping: String, CaseIterable, Identifiable {
  /// One card per history entry, in the order the API sent them.
  case none
  /// One card per title, newest play first.
  case byShow

  var id: String { rawValue }

  static let storageKey = "historyGrouping"

  /// `@AppStorage` is a view-side wrapper; the catalogs that build history cards are
  /// plain models, so both read the same default through here.
  static var current: HistoryGrouping {
    UserDefaults.standard.string(forKey: storageKey).flatMap(HistoryGrouping.init(rawValue:)) ?? .none
  }

  /// The "Combine Shows" check item, over the stored raw value.
  static func combinesShows(_ raw: Binding<String>) -> Binding<Bool> {
    Binding(
      get: { raw.wrappedValue == HistoryGrouping.byShow.rawValue },
      set: { raw.wrappedValue = ($0 ? HistoryGrouping.byShow : .none).rawValue }
    )
  }

  var titleKey: String {
    switch self {
    case .none: return "History_Group_None"
    case .byShow: return "History_Group_ByShow"
    }
  }
}

/// Whether the history list is broken into dated sections, and how: by day, by month or one
/// unbroken list, a choice of one in View Options (Sasha, 2026-12-26).
enum HistorySectioning: String, CaseIterable, Identifiable {
  case none
  /// Notes / Music headings that coarsen with age: «Сегодня», «Вчера», «Предыдущие 7
  /// дней», «Предыдущие 30 дней», this year's months, then years (Sasha, 2026-12-06).
  /// Stored as `"day"`, the raw value of the one-heading-per-day sections it replaced,
  /// so «Group By Date» that was on stays on and gets the new headings.
  case byDate = "day"
  /// A heading per month: «Декабрь», an earlier year's with its year, «Ноябрь 2025».
  case month

  var id: String { rawValue }

  static let storageKey = "historySectioning"

  /// As the menus list them.
  static let choices: [HistorySectioning] = [.byDate, .month, .none]

  static var current: HistorySectioning {
    UserDefaults.standard.string(forKey: storageKey).flatMap(HistorySectioning.init(rawValue:)) ?? .byDate
  }

  var titleKey: String {
    switch self {
    case .none: return "History_Section_None"
    case .byDate: return "History_Section_Day"
    case .month: return "History_Section_Month"
    }
  }

  /// Cards into headed buckets, preserving the order they arrive in (newest first, so
  /// the headings come out newest first too). Anything without a usable timestamp falls
  /// into a trailing bucket rather than being dropped — a history row we cannot date is
  /// still a row the user watched.
  ///
  /// Runs in `body`, so per card it is a few date comparisons; a heading's words are
  /// formatted once, when its bucket first appears.
  func sections(for cards: [MediaCard], now: Date = Date(),
                calendar: Calendar = .current) -> [MediaCardSection] {
    guard self != .none else { return [] }
    let classifier = HistoryPeriod.Classifier(now: now, calendar: calendar)
    let currentYear = calendar.component(.year, from: now)
    var order: [String] = []
    var grouped: [String: [MediaCard]] = [:]
    var heads: [String: (title: String, style: HistoryEventText.Style)] = [:]
    var undated: [MediaCard] = []
    /// The bucket the last card went to; nil is the undated one.
    var last: String?

    for card in cards {
      // Opened out of its series' card: beside it, whatever day it was watched.
      if card.isInPlayGroup {
        if let last { grouped[last, default: []].append(card) } else { undated.append(card) }
        continue
      }
      last = nil
      guard let date = card.watchedAt else {
        undated.append(card)
        continue
      }
      let key: String
      switch self {
      case .none:
        continue
      case .byDate:
        let period = classifier.period(for: date)
        key = period.id
        if heads[key] == nil {
          heads[key] = (period.title(calendar: calendar), period.eventStyle)
        }
      case .month:
        let parts = calendar.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let month = parts.month else {
          undated.append(card)
          continue
        }
        key = "month-\(year)-\(month)"
        if heads[key] == nil {
          let name = HistoryPeriod.month(month).title(calendar: calendar)
          heads[key] = (year == currentYear ? name : "\(name) \(year)", .dayAndTime)
        }
      }
      if grouped[key] == nil { order.append(key) }
      grouped[key, default: []].append(card)
      last = key
    }

    var result = order.map { key in
      MediaCardSection(id: key,
                       title: heads[key]?.title ?? "",
                       cards: grouped[key] ?? [],
                       watchedStyle: heads[key]?.style ?? .dayAndTime)
    }
    if !undated.isEmpty {
      result.append(MediaCardSection(id: "undated", title: "History_Section_Undated".localized, cards: undated))
    }
    return result
  }
}

/// History narrowed to one type, as Кинопаб's own site does it (Sasha, 2027-01-01). Its
/// `/v1/history` is not known to take a type, and every row names its own, so the plays are
/// picked here and older pages are asked for until the grid has something to show.
enum HistoryKindFilter {
  static let choices: [CatalogKind] = [.movies, .series, .documentaries, .tvShows, .concerts]

  /// Pages one pick may ask for by itself: a type watched once must not walk years of plays.
  static let pageBudget = 10
  /// Cards that fill a screen; scrolling asks for the rest.
  static let screenful = 12

  static func wantsMore(shown: Int, pagesWalked: Int) -> Bool {
    shown < screenful && pagesWalked < pageBudget
  }

  /// The plays of that type. Joining by series comes after: a series' card says no type.
  nonisolated static func plays(_ plays: [MediaCard], of kind: CatalogKind?) -> [MediaCard] {
    guard let kind else { return plays }
    return plays.filter { LibrarySectionCatalog.matches(kind, $0) }
  }
}

/// History's View Options, the same in the iPhone and iPad toolbar and the Mac's View menu:
/// the type, joining by series, then one of the date groupings. The TV's are `TVSearchFilters.historyOptions`.
struct HistoryArrangementItems: View {
  @Binding var kind: CatalogKind?
  @AppStorage(HistoryGrouping.storageKey) private var grouping: String = HistoryGrouping.none.rawValue
  @AppStorage(HistorySectioning.storageKey) private var sectioning: String = HistorySectioning.byDate.rawValue

  var body: some View {
    Picker("Type", selection: $kind) {
      Text("All").tag(CatalogKind?.none)
      ForEach(HistoryKindFilter.choices) { choice in
        Text(LocalizedStringKey(choice.titleKey)).tag(CatalogKind?.some(choice))
      }
    }
    .pickerStyle(.inline)
    Toggle("Combine Shows", isOn: HistoryGrouping.combinesShows($grouping))
    Picker("Group By Date", selection: $sectioning) {
      ForEach(HistorySectioning.choices) { choice in
        Text(LocalizedStringKey(choice.titleKey)).tag(choice.rawValue)
      }
    }
    .pickerStyle(.inline)
  }
}

#if os(iOS) || os(visionOS)
/// The toolbar's button over `HistoryArrangementItems`, filled while a type is picked.
struct HistoryOptionsMenu: View {
  @Binding var kind: CatalogKind?

  var body: some View {
    Menu {
      HistoryArrangementItems(kind: $kind)
    } label: {
      Label("View Options", systemImage: kind == nil ? "line.3.horizontal.decrease.circle"
                                                     : "line.3.horizontal.decrease.circle.fill")
    }
  }
}
#endif

/// Marks the frontmost scene as showing a list that the View menu's arrangement items
/// apply to, and hands them its type filter.
///
/// Menu items that are always enabled but only sometimes do anything are the thing
/// Apple's own menus avoid: Finder greys out "Clean Up" outside icon view rather than
/// leaving it live and inert. A focused value is how a command learns what is in front
/// of it without the App owning every screen's state.
struct ListArrangementFocusKey: FocusedValueKey {
  typealias Value = Binding<CatalogKind?>
}

extension FocusedValues {
  var listArrangement: Binding<CatalogKind?>? {
    get { self[ListArrangementFocusKey.self] }
    set { self[ListArrangementFocusKey.self] = newValue }
  }
}

/// Viewing history as a vertical poster-column grid. Landscape tiles by default
/// (episode still when the payload has one); macOS View menu can switch to posters.
struct HistoryView: View {
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(NavigationState.self) var navigationState
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL
  @EnvironmentObject private var authState: AuthState
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  @AppStorage(HistoryCardLayout.storageKey) private var layoutRaw: String = HistoryCardLayout.landscape.rawValue
  @AppStorage(HistoryGrouping.storageKey) private var groupingRaw: String = HistoryGrouping.none.rawValue
  @AppStorage(HistorySectioning.storageKey) private var sectioningRaw: String = HistorySectioning.byDate.rawValue

  /// Every play loaded, newest first.
  @State private var plays: [MediaCard] = []
  /// `plays` as the grid has them: joined by series when that is on (`publish`).
  @State private var cards: [MediaCard] = []
  /// The joined cards whose episodes are opened out, by card id.
  @State private var expandedShows: Set<Int> = []
  /// The one type shown, nil for all. Not kept: a forgotten filter would read as lost history.
  @State private var kind: CatalogKind?
  /// Older pages are being asked for until one holds that type.
  @State private var isSearching = false
  @State private var pagination: Pagination?
  @State private var isLoaded = false
  /// The heading that has scrolled up out of sight, shown as the window title in place
  /// of «Недавно смотрели», as Music does (Sasha, 2026-12-07).
  @State private var scrolledSectionTitle: String?
  @State private var isFetching = false
  @State private var loadFailed = false
  @State private var loadError: Error?
  @State private var paginationFailed = false
  /// A page past the first is in flight. Separate from `isFetching`, which also covers
  /// the first page — that one has its own full-screen loading state.
  @State private var isLoadingMore = false

  /// What the grid footer should say.
  private var paginationState: PaginationState {
    if isLoadingMore { return PaginationState(phase: .loading, loadedCount: displayCards.count) }
    if paginationFailed { return PaginationState(phase: .failed, loadedCount: displayCards.count) }
    guard let pagination, pagination.current >= pagination.total else { return .idle }
    return PaginationState(phase: .complete, loadedCount: displayCards.count)
  }

  private var layout: HistoryCardLayout {
    HistoryCardLayout(rawValue: layoutRaw) ?? .landscape
  }

  private var grouping: HistoryGrouping {
    HistoryGrouping(rawValue: groupingRaw) ?? .none
  }

  private var sectioning: HistorySectioning {
    HistorySectioning(rawValue: sectioningRaw) ?? .byDate
  }

  private var displayCards: [MediaCard] {
    switch layout {
    case .landscape:
      return cards
    case .posters:
      // Only the picture changes. The hand-copied card here left out `watchedAt`, so
      // every poster lost its date line and fell under «Ранее» (Sasha, 2026-12-07).
      return cards.map { $0.withoutLandscapeArtwork() }
    }
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    Group {
      if cards.isEmpty && (!isLoaded || isSearching) {
#if os(tvOS)
        LoadingIndicatorView()
          .pageStateScrollRoot()
#else
        MediaCardsListView(cards: [], onLoadMoreContent: { _ in }, navigationLinkProvider: { $0.id },
                           skeleton: layout == .posters ? .poster : .landscape)
#endif
      } else if cards.isEmpty && loadFailed {
        UnavailableView(title: "Couldn't Load",
                        systemImage: "wifi.exclamationmark",
                        message: loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                        retryTitle: "Try Again",
                        onRetry: {
          Task { await refresh() }
        })
        .pageStateScrollRoot()
      } else if cards.isEmpty && kind != nil {
        UnavailableView(title: "No Results",
                        systemImage: "magnifyingglass",
                        message: (hasOlderPages ? "History_NoneOfTypeYet" : "Nothing Matches These Filters").localized,
                        retryTitle: hasOlderPages ? "History_SearchOlder" : nil,
                        onRetry: hasOlderPages ? { searchOlder() } : nil)
          .pageStateScrollRoot()
      } else if cards.isEmpty {
        UnavailableView(title: "No History", systemImage: "clock", takesFocus: true)
          .pageStateScrollRoot()
      } else {
        MediaCardsListView(
          cards: displayCards,
          onLoadMoreContent: { loadMoreContent(after: $0) },
          navigationLinkProvider: { card in MainRoutes.detailsById(card.itemID) },
          onPlay: { card in
            cardMenu.play(card, navigation: navigationState)
          },
          onToggleGroup: { card in
            withAnimation {
              expandedShows.formSymmetricDifference([card.id])
              publish()
            }
          },
          contextMenuProvider: { card in
            MediaCardContextMenus.entries(
              for: card,
              surface: .shelf,
              menu: cardMenu,
              pushRoute: { navigationState.push($0) },
              openURL: { openURL($0) }
            )
          },
          sections: sectioning.sections(for: displayCards),
          pagination: paginationState,
          onRetryPagination: { retryPagination() },
          onTopSectionChange: { title in
            if scrolledSectionTitle != title { scrolledSectionTitle = title }
          }
        )
      }
    }
    .pullToRefresh { await refresh() }
    .platformNavigationTitle(scrolledSectionTitle ?? "Recently Watched".localized)
    .focusedSceneValue(\.listArrangement, $kind)
#if os(iOS) || os(visionOS)
    // iPad and iPhone reach the same options through the toolbar; macOS has them in
    // the View menu, where a Mac user looks for how a list is arranged.
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        HistoryOptionsMenu(kind: $kind)
      }
    }
#endif
    .onChange(of: groupingRaw) {
      expandedShows = []
      publish()
    }
    .onChange(of: kind) {
      publish()
      searchOlder()
    }
    .background(Color.Piratic.background)
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      await loadInitial()
    }
    .task { await cardMenu.refreshFolders() }
    .mediaCardNewFolderAlert(cardMenu)
    .handleError(state: $errorHandler.state)
  }

  private func loadInitial() async {
    guard plays.isEmpty else { return }
    await fetchPage(reset: true)
    searchOlder()
  }

  private func refresh() async {
    errorHandler.reset()
    pagination = nil
    paginationFailed = false
    loadFailed = false
    loadError = nil
    await fetchPage(reset: true)
    searchOlder()
  }

  private var hasOlderPages: Bool { pagination.map { $0.current < $0.total } ?? false }

  /// With a type picked, older pages until the grid has a screenful of it.
  private func searchOlder() {
    guard kind != nil, !isSearching else { return }
    paginationFailed = false
    isSearching = true
    Task {
      defer { isSearching = false }
      var pages = 0
      while kind != nil, hasOlderPages, !paginationFailed,
            HistoryKindFilter.wantsMore(shown: cards.count, pagesWalked: pages) {
        let page = pagination?.current
        await fetchPage(reset: false)
        guard pagination?.current != page else { return }
        pages += 1
      }
    }
  }

  private func retryPagination() {
    paginationFailed = false
    Task { await fetchMore() }
  }

  /// The next page, and the ones after it while all they hold is more of the run that
  /// ends the list: the last card is then the same, and it does not appear a second time to ask.
  private func fetchMore() async {
    let last = cards.last?.id
    var pages = 0
    repeat {
      pages += 1
      let page = pagination?.current
      await fetchPage(reset: false)
      guard pagination?.current != page else { return }
    } while cards.last?.id == last && !paginationFailed
      && (kind == nil || pages < HistoryKindFilter.pageBudget)
      && (pagination.map { $0.current < $0.total } ?? false)
  }

  /// Lays `plays` out for the grid, with the older accounts' ones (`ImportedLibrary`).
  private func publish() {
    var plays = plays
    if authState.userState == .authorized {
      plays = ImportedLibrary.current.joined(
        to: plays, isComplete: pagination.map { $0.current >= $0.total } ?? false,
        clearedAt: appContext.localProgressStore.clearedAt)
    }
    plays = HistoryKindFilter.plays(plays, of: kind)
    let joins = grouping == .byShow && authState.userState == .authorized
    cards = joins ? Self.joiningShows(plays, expanded: expandedShows) : plays
  }

  private func loadMoreContent(after card: MediaCard) {
    guard let pagination,
          CatalogLoadMore.isThresholdID(card.id, lastID: cards.last?.id),
          pagination.current < pagination.total else {
      return
    }
    Task { await fetchMore() }
  }

  private func fetchPage(reset: Bool) async {
    // No Кинопаб: this device's own plays (Lampac, soap4.me, Filmix…), which the player
    // keeps locally and Home's «Продолжить» already shows (Sasha, 2026-12-14).
    guard authState.userState == .authorized else {
      // With what Кинопаб's «История» switch kept from the account (`KinoPubKeptLibrary`).
      // One card a title already.
      plays = KinoPubKeptLibrary.shared.guestHistory(
        local: Self.localCards(from: appContext.localProgressStore.allEntries()))
      publish()
      pagination = nil
      isLoaded = true
      loadFailed = false
      return
    }
    let isFirstPage = reset || pagination == nil
    if !isFirstPage {
      guard !isFetching else { return }
    }
    isFetching = true
    defer { isFetching = false }
    isLoadingMore = !isFirstPage
    defer { isLoadingMore = false }

    do {
      let page = isFirstPage ? nil : pagination.map { $0.current + 1 }
      let data = try await fetchHistoryRetryingGateway(page: page)
      let newPlays = Self.cards(from: data.history)
      var seen = Set(isFirstPage ? [] : plays.map(\.id))
      let fresh = newPlays.filter { seen.insert($0.id).inserted }
      plays = isFirstPage ? fresh : plays + fresh
      pagination = data.pagination
      publish()
      isLoaded = true
      loadFailed = false
      loadError = nil
      paginationFailed = false
    } catch {
      guard !error.isCancellation else { return }
      if isFirstPage {
        loadFailed = cards.isEmpty
        loadError = error
        Logger.app.error("History first page fetch failed: \(error)")
      } else {
        // The footer already says it failed and offers Try Again; a toast on top
        // repeated the same thing over the button.
        paginationFailed = true
        Logger.app.debug("History page fetch failed, keeping loaded items: \(error)")
      }
      isLoaded = true
    }
  }

  /// One page, waited for and asked again (twice at most) when kino.pub's backend
  /// answers 502–504 on every mirror. The footer keeps its spinner meanwhile.
  private func fetchHistoryRetryingGateway(page: Int?) async throws -> HistoryData {
    var attempt = 0
    while true {
      do {
        return try await appContext.contentService.fetchHistory(
          page: page, perPage: LibrarySectionCatalog.historyPerPage)
      } catch {
        guard let delay = GatewayPageRetry.delay(beforeRetry: attempt, after: error) else { throw error }
        Logger.app.info("History page \(page ?? 1, privacy: .public) got a gateway error, retry \(attempt + 1, privacy: .public) in \(delay, privacy: .public)")
        try await Task.sleep(for: delay)
        attempt += 1
      }
    }
  }

  /// History rows as cards.
  ///
  /// `grouping` decides whether repeated plays of one title collapse. **Ungrouped is
  /// the default and the honest one** — the API sends one row per play, and the old
  /// unconditional collapse silently hid most of them.
  ///
  /// Ungrouped cards cannot key on `item.id`: the same title appears many times, and
  /// duplicate ids in a `ForEach` are dropped without a word. Each card takes a
  /// synthetic id built from the entry instead, while `itemID` keeps pointing at the
  /// title so navigation and context menus are unaffected.
  nonisolated static func cards(from history: [HistoryEntry],
                                grouping: HistoryGrouping = .none,
                                primaryAction: MediaCardPrimaryAction = .play) -> [MediaCard] {
    let ordered = history.sorted { ($0.lastSeen ?? 0) > ($1.lastSeen ?? 0) }
    switch grouping {
    case .byShow:
      var seen = Set<Int>()
      return ordered.compactMap { entry in
        guard seen.insert(entry.item.id).inserted else { return nil }
        return card(for: entry, id: entry.item.id, primaryAction: primaryAction)
      }
    case .none:
      return ordered.map { card(for: $0, id: syntheticID(for: $0), primaryAction: primaryAction) }
    }
  }

  /// History with «Объединять сериалы» on: episodes of one series standing in a row, a season
  /// ticked watched at once above all, fold into one card that counts them. One on its own stays
  /// an ordinary play, and the same series further down is its own card (Sasha, 2027-01-01).
  /// A film's repeated plays are the newest one, and so are an episode's within a run.
  ///
  /// A run's card has its newest play's id, which that play had while it stood alone: a run that
  /// goes on past the end of a page grows where it is. `expanded` holds those ids; such a card is
  /// followed by its episodes. Newest first in, and out.
  nonisolated static func joiningShows(_ plays: [MediaCard], expanded: Set<Int> = []) -> [MediaCard] {
    var films = Set<Int>()
    var runs: [[MediaCard]] = []
    for play in plays where play.isSeries || films.insert(play.itemID).inserted {
      if play.isSeries, let last = runs.last?.last, last.isSeries, last.itemID == play.itemID {
        runs[runs.count - 1].append(play)
      } else {
        runs.append([play])
      }
    }
    return runs.flatMap { run -> [MediaCard] in
      var seen = Set<[Int]>()
      let episodes = run.filter { play in
        guard let season = play.season, let video = play.video else { return true }
        return seen.insert([season, video]).inserted
      }
      guard episodes.count > 1, let newest = episodes.first else { return episodes }
      let isExpanded = expanded.contains(newest.id)
      let show = showCard(for: newest, seasons: Set(episodes.compactMap(\.season)).count,
                          episodes: episodes.count, isExpanded: isExpanded)
      guard isExpanded else { return [show] }
      return [show] + episodes.map { episode in
        // The newest one's own id is the card's.
        var episode = episode.id == show.id ? episode.withID(openedID(of: episode.id)) : episode
        episode.isInPlayGroup = true
        return episode
      }
    }
  }

  private nonisolated static func openedID(of id: Int) -> Int {
    var hasher = Hasher()
    hasher.combine("opened")
    hasher.combine(id)
    return abs(hasher.finalize())
  }

  private nonisolated static func showCard(for play: MediaCard, seasons: Int, episodes: Int,
                                           isExpanded: Bool) -> MediaCard {
    // A play's title is «Name · 5 сезон, 4 серия» (`card(for:id:)`).
    func name(_ title: String) -> String {
      guard play.season != nil, play.video != nil,
            let reference = title.range(of: " · ", options: .backwards) else { return title }
      return String(title[..<reference.lowerBound])
    }
    var card = MediaCard(id: play.id, posterURL: play.posterURL, title: name(play.catalogTitle),
                         watchedAt: play.watchedAt, landscapeImageURL: play.landscapeImageURL,
                         itemID: play.itemID, isSeries: true, isInHistory: true,
                         viewerState: play.viewerState, primaryAction: .openDetail,
                         kinopoiskID: play.kinopoiskID, originalTitle: play.originalTitle.map(name))
    card.playGroup = MediaCardPlayGroup(seasons: seasons, episodes: episodes, isExpanded: isExpanded)
    return card
  }

  /// Unique per *play*, and stable across refetches so cards don't lose identity mid
  /// scroll. `media.id` alone repeats when one episode is watched twice, so the
  /// timestamp goes in too.
  private nonisolated static func syntheticID(for entry: HistoryEntry) -> Int {
    var hasher = Hasher()
    hasher.combine(entry.item.id)
    hasher.combine(entry.media?.id)
    hasher.combine(entry.lastSeen)
    // Kept positive: negative ids are the rails' convention for synthetic *placeholder*
    // cards, and these are real, openable entries.
    return abs(hasher.finalize())
  }

  /// This device's plays as History cards, newest first: one per title, its latest
  /// episode, dated by the play.
  nonisolated static func localCards(from entries: [LocalWatchEntry]) -> [MediaCard] {
    entries.map { entry in
      let item = entry.item
      let watchedAt = Date(timeIntervalSince1970: entry.updatedAt)
      let isSeries = item.isEpisodicType || entry.season != nil
      var title = item.displayTitle
      if isSeries, let season = entry.season, let episode = entry.episode {
        title += " · " + EpisodeText(season: season, number: episode).text(for: .historyRow)
      }
      var card = MediaCard(
        id: item.id,
        posterURL: item.posters.medium.isEmpty ? item.posters.big : item.posters.medium,
        title: title,
        subtitle: HistoryEventText(watchedAt)?.formatted(),
        watchedAt: watchedAt,
        progress: entry.progress,
        landscapeImageURL: MediaCard.titleWideArtwork(posters: item.posters)
          ?? ExternalTitle.wideCover(itemID: item.id, imdb: item.imdb, kinopoisk: item.kinopoisk),
        itemID: item.id,
        video: entry.episode,
        season: entry.season,
        isSeries: isSeries,
        isInHistory: true,
        primaryAction: .play
      )
      card.catalogType = item.type
      return card
    }
  }

  nonisolated static func card(for entry: HistoryEntry, id: Int,
                               primaryAction: MediaCardPrimaryAction = .play) -> MediaCard {
    let posters = entry.item.posters
    let isSeries = entry.isEpisode || (entry.item.type?.contains("serial") ?? false)
    // Episode thumb is parked (Sasha, 2026-10-10): History shows the title's wide art.
    // let still = entry.media?.thumbnail
    let landscape = MediaCard.titleWideArtwork(posters: posters)
      ?? ExternalTitle.wideCover(itemID: entry.item.id)
    let names = entry.item.titleParts
    let profile = MediaPresentationProfile(type: entry.item.type ?? "", genres: [])
    let title: String
    let original: String?
    if entry.isEpisode, let season = entry.media?.snumber, let episode = entry.media?.number {
      let reference = EpisodeText(season: season, number: episode).text(for: .historyRow)
      title = "\(names.localized) · \(reference)"
      original = "\(names.original) · \(reference)"
    } else {
      title = names.localized
      original = profile.hasBilingualTitle ? names.original : nil
    }
    let durationSeconds = entry.media?.duration.flatMap { $0 >= 60 ? $0 : nil }
    var card = MediaCard(
      id: id,
      // Never a /wide/ path in the poster slot — that letterboxes landscape pixels
      // into a 2:3 lockup (Sasha, 2026-11-14).
      posterURL: posters?.medium ?? posters?.big ?? "",
      title: title,
      subtitle: HistoryEventText(entry.lastSeenDate)?.formatted(),
      watchedAt: entry.lastSeenDate,
      progress: entry.progress,
      landscapeImageURL: landscape,
      // The episode's own still is what the pointer brings up (Sasha, 2026-10-30).
      hoverStillURL: entry.media?.thumbnail.flatMap { $0.isEmpty ? nil : $0 },
      itemID: entry.item.id,
      video: entry.media?.number,
      season: entry.isEpisode ? entry.media?.snumber : nil,
      mediaID: entry.media?.id,
      isSeries: isSeries,
      isInHistory: true,
      durationSeconds: durationSeconds,
      primaryAction: primaryAction,
      kinopoiskID: entry.item.kinopoisk,
      originalTitle: original
    )
    card.catalogType = entry.item.type
    return card
  }
}
