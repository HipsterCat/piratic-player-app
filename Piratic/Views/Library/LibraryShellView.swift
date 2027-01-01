import SwiftUI
import PiraticUI
import KinoPubBackend
#if os(tvOS)
import UIKit
#endif

#if os(macOS) || os(tvOS)
/// Both platforms lay the sidebar out as **content**, not as window/system chrome, so
/// the tab bar keeps the full width above it. On tvOS that also keeps focus honest:
/// each column is its own `focusSection`, so Left out of the grid lands in the list and
/// Right comes back, without a `NavigationSplitView` deciding when to collapse.
///
/// On tvOS the sidebar is a `UITableView` — one section, the system's own focus
/// and selection. Focus moving onto a row switches the grid. The first row is the
/// default selection; `remembersLastFocusedIndexPath` restores that row when focus
/// comes back from the grid.
struct LibraryShellView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL

  @StateObject private var model: LibraryModel
  @StateObject private var catalog: LibrarySectionCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  /// History's joined card whose episodes are listed over the page.
  @State private var openedRun: HistoryRun?
#if os(tvOS)
  @ObservedObject private var localFollows = LocalFollowStore.shared
#endif
  @AppStorage(HistoryGrouping.storageKey) private var historyGrouping: String = HistoryGrouping.none.rawValue
  @AppStorage(HistorySectioning.storageKey) private var historySectioning: String = HistorySectioning.byDate.rawValue
#if os(tvOS)
  @EnvironmentObject private var authState: AuthState
  @FocusState private var sidebarFocused: Bool
  @State private var sidebarLayout = LibrarySidebarLayout()
  @AppStorage(TVNavigationStyle.storageKey) private var tvNavigationStyleRaw = TVNavigationStyle.tabBar.rawValue
#endif

  /// Library History follows «Group By Date» like the History page: Notes-style dated
  /// headings by default (Sasha, 2026-12-06; by day since 2026-10-10). The toggle in this
  /// page's own View Options menu used to be ignored here.
  private var sectioning: HistorySectioning {
    HistorySectioning(rawValue: historySectioning) ?? .byDate
  }

  init(model: @autoclosure @escaping () -> LibraryModel,
       catalog: @autoclosure @escaping () -> LibrarySectionCatalog) {
    _model = StateObject(wrappedValue: model())
    _catalog = StateObject(wrappedValue: catalog())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    // Deliberately NOT a `NavigationSplitView`. On macOS that makes the sidebar window
    // chrome: it runs full height beside the title bar, so the tab bar and the search
    // field get pushed into the detail half and the traffic lights end up sitting on
    // the sidebar. Here the sidebar is content — the chrome spans the full width above
    // it — which is also why there is no collapse control left to remove.
    //
    // The stack wraps sidebar AND detail together, not just detail: every other tab's
    // `NavigationStack` spans its whole content area, so a pushed title's detail page
    // covers the full tab. A stack scoped to only the detail pane would leave that
    // pane's width beside a sidebar that never goes anywhere — section switching is
    // separate state (`model.selection`), not a stack push, so it is unaffected by
    // where the stack sits.
    RouteStack(tab: .library, zoom: true) {
      libraryColumns
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.hidesMediaCardBookmarkSymbol, model.selection.hidesCardBookmarkSymbol)
    }
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      await model.load()
    }
    .task { await cardMenu.refreshFolders() }
    // New Folder, Change Images and a card's «Скачать» need their host here too.
    .mediaCardNewFolderAlert(cardMenu)
    .historyRun($openedRun, play: { cardMenu.play($0, navigation: navigationState) }, menu: { card in
      MediaCardContextMenus.entries(for: card, surface: .shelf, menu: cardMenu,
                                    pushRoute: { navigationState.push($0) }, openURL: { openURL($0) })
    })
    .onChange(of: historyGrouping) { catalog.groupingChanged() }
    // Section switches are cheap when the cache is warm — `activate` paints from the
    // store first and only refetches past the TTL.
    .task(id: model.selection) {
      if case .savedTitles = model.selection { return }
      await catalog.activate(model.selection)
    }
#if os(tvOS)
    // What the last account left moves into the device's own follows.
    .onChange(of: KinoPubKeptLibrary.shared.unplacedFollows.map(\.itemID)) {
      guard catalog.isLocal, model.selection == .watchlist else { return }
      Task { await catalog.activate(.watchlist) }
    }
    .task(id: calendarKey) {
      guard model.selection == .watchlist else { return }
      await SubscriptionCalendar.shared.refresh(cards: catalog.cards,
                                                client: appContext.metadataService.catalogTitles)
      guard catalog.isLoaded, !catalog.loadFailed, !catalog.isLocal else { return }
      SubscriptionCalendar.shared.confirmFollows(listed: catalog.cards, service: appContext.contentService)
    }
#endif
    // Back at the Library's own root from a pushed title (and whatever it opened): the
    // grid underneath never went away, so nothing above runs again. Activating repaints
    // from the store and refetches what went stale meanwhile — a title watched to the
    // end invalidates the watching rows (`LibrarySectionCatalog.rowsWatchingChanges`).
    .onChange(of: navigationState.path(for: .library).wrappedValue.isEmpty) { _, atRoot in
      guard atRoot else { return }
      if case .savedTitles = model.selection { return }
      Task { await catalog.activate(model.selection) }
    }
    // Only Recently Watched has anything to arrange, so the View menu's items only
    // appear there.
    .focusedSceneValue(\.listArrangement, model.selection == .history ? $catalog.historyKind : nil)
#if os(iOS) || os(visionOS)
    // Only Recently Watched has anything to arrange, so the control only appears there.
    // macOS reaches the same options through the View menu.
    .toolbar {
      if model.selection == .history {
        ToolbarItem(placement: .topBarTrailing) {
          HistoryOptionsMenu(kind: $catalog.historyKind)
        }
      }
    }
#endif
    .alert("New Bookmark", isPresented: $model.isCreatingFolder) {
      TextField("Folder name", text: $model.newFolderName)
      Button("Create") { model.confirmNewFolder() }
      Button("Cancel", role: .cancel) { model.isCreatingFolder = false }
    }
    .alert("Rename", isPresented: renamePresented) {
      TextField("Folder name", text: $model.renameFolderName)
      Button("Rename") { model.confirmRenameFolder() }
      Button("Cancel", role: .cancel) { model.folderToRename = nil }
    }
    .alert("Delete Folder", isPresented: deletePresented) {
      Button("Delete Folder", role: .destructive) { model.confirmDeleteFolder() }
      Button("Cancel", role: .cancel) { model.folderToDelete = nil }
    } message: {
      if let folder = model.folderToDelete {
        Text(String(format: "Delete Folder Confirmation".localized, folder.title))
      }
    }
    .handleError(state: $errorHandler.state)
  }

  private var renamePresented: Binding<Bool> {
    Binding(get: { model.folderToRename != nil },
            set: { if !$0 { model.folderToRename = nil } })
  }

  private var deletePresented: Binding<Bool> {
    Binding(get: { model.folderToDelete != nil },
            set: { if !$0 { model.folderToDelete = nil } })
  }

#if os(tvOS)
  private var sidebarStyle: LibrarySidebarStyle {
    TVNavigationStyle(rawValue: tvNavigationStyleRaw) == .sidebar ? .compact : .regular
  }

  private var libraryColumns: some View {
    // The grid keeps its own side inset on both edges, so from the sidebar's rows to the
    // first column is that one inset, as from the last column to the screen's edge. The
    // sidebar's trailing margin is only the room its focused row grows into, so the
    // columns overlap by it.
    HStack(alignment: .top, spacing: -sidebarLayout.focusRoom) {
        sidebar
        detail
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          // «Календарь» is a rail: its passed cards slide off to the left, over the sidebar.
          // It is on «Подписки» only: elsewhere nothing scrolls sideways, and a cut there
          // would only take the shadow of a focused card in the first column.
          .clipShape(LeadingEdgeClip(inset: model.selection == .watchlist ? 0 : nil))
          .focusSection()
          .onExitCommand { sidebarFocused = true }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // Both columns, so the list's first row stays level with the grid's header.
    .safeAreaPadding(.top, sidebarStyle.topRoom)
    .ignoresSafeArea(.container, edges: [.horizontal])
  }
#else
  private var libraryColumns: some View {
    HStack(alignment: .top, spacing: 0) {
      sidebar
      detail
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
#endif

  // MARK: - Sidebar

#if os(macOS)
  private var sidebar: some View {
    List(selection: selectionBinding) {
      ForEach(LibrarySection.leadingFixed, id: \.self) { section in
        row(for: section)
          .tag(section)
      }

      ForEach(model.folders, id: \.id) { folder in
        row(for: .folder(folder.id))
          .tag(LibrarySection.folder(folder.id))
          .contextMenu {
            Button("Rename") { model.promptRenameFolder(id: folder.id) }
            Button("Delete Folder", role: .destructive) {
              model.promptDeleteFolder(id: folder.id)
            }
          }
      }

      Button {
        model.promptNewFolder()
      } label: {
        Label("New Folder", systemImage: BookmarkFolderMenu.newFolderGlyph)
      }
      .buttonStyle(.plain)

      ForEach(SavedTitlesSource.connected.map(LibrarySection.savedTitles) + LibrarySection.trailingFixed, id: \.self) { section in
        row(for: section)
          .tag(section)
      }
    }
    // No material behind the sidebar: it shares the window's background with the grid
    // so the two columns read as one surface, not as chrome bolted onto content.
    .scrollContentBackground(.hidden)
    .listStyle(.sidebar)
    .frame(width: 240)
  }

  /// `List` writes straight to the binding, so persistence has to hang off the setter
  /// rather than off a button action — there is no button.
  private var selectionBinding: Binding<LibrarySection?> {
    Binding(
      get: { model.selection },
      set: { newValue in
        guard let newValue else { return }  // clicking empty space must not clear the pane
        model.select(newValue)
      }
    )
  }
#endif

#if os(tvOS)
  /// One flat table. Fixed sections and bookmark folders are rows of that single
  /// section — a second section would put a header between them. Width hugs the
  /// widest row as the table draws it, up to a share of the screen.
  private var sidebar: some View {
    LibrarySidebar(
      rows: model.sections.map { section in
        LibrarySidebarRow(id: section.persistenceID,
                          folderID: section.renamableFolderID,
                          title: model.title(for: section),
                          count: model.count(for: section),
                          systemImage: model.symbol(for: section))
      },
      selection: model.selection.persistenceID,
      style: sidebarStyle,
      layout: $sidebarLayout,
      onSelect: { id in
        guard model.selection.persistenceID != id,
              let section = model.sections.first(where: { $0.persistenceID == id }) else { return }
        model.select(section)
      },
      onRename: { model.promptRenameFolder(id: $0) },
      onDelete: { model.promptDeleteFolder(id: $0) }
    )
    .frame(width: sidebarLayout.width)
    .frame(maxHeight: .infinity)
    .focusSection()
    .focused($sidebarFocused)
    .defaultFocus($sidebarFocused, true, priority: .userInitiated)
  }
#endif

  private func row(for section: LibrarySection) -> some View {
    HStack {
      if let image = section.systemImage {
        Label(model.title(for: section), systemImage: image)
          .lineLimit(1)
          .font(.system(.footnote, weight: .regular))
          .foregroundStyle(model.selection == section ? .primary : .secondary)
      } else {
        Text(model.title(for: section))
          .lineLimit(1)
          .font(.system(.footnote, weight: .regular))
          .foregroundStyle(model.selection == section ? .primary : .secondary)
      }
      if let count = model.count(for: section) {
        Spacer()
        Text(count)
          .foregroundStyle(.tertiary)
          .monospacedDigit()
          .font(.system(.caption, weight: .regular))
      }
    }
  }

  // MARK: - Detail

  @ViewBuilder
  private var detail: some View {
    if case .savedTitles(let source) = model.selection {
      SavedTitlesView(source: source).id(source)
    } else if model.selection == .downloads {
      // Downloads brings its own stack and its own route list — local files, not a
      // card grid, so it does not go through `LibrarySectionCatalog`. That inner stack
      // is still scoped to this pane (unchanged) — nothing downloads pushes today is
      // the kind of full-bleed page that needs to cover the sidebar.
      DownloadsView(center: appContext.downloadsCenter)
    } else {
      sectionContent
        .pullToRefresh { await catalog.refresh() }
        .platformNavigationTitle(model.title(for: model.selection))
#if os(macOS)
        .macToolbarSearch()
#endif
    }
  }

#if os(tvOS)
  /// The same page collection as the tabs, in grid flow: the same cards at the same
  /// class size, wrapping instead of running off the edge. Recently Watched keeps its
  /// month (or week) sections as titled grids.
  private var sectionContent: some View {
    TVPage(
      sections: librarySections,
      status: libraryStatus,
      sideInset: 0,
      accessibilityID: "piratic.page.library",
      onSelect: { section, item in
        guard case .card(let card) = item else { return }
        // Device bookmarks retain the source they came from.
        if let route = externalRoute(for: card) {
          navigationState.push(route)
          return
        }
        // Several episodes in one card: the page that lists them (Sasha, 2027-01-01).
        if card.playGroup != nil {
          openedRun = catalog.run(of: card)
          return
        }
        // Only a horizontal tile plays — the shape the section draws (Sasha, 2026-12-06).
        if card.primaryAction == .play, section.kind == .still {
          cardMenu.play(card, navigation: navigationState)
        } else {
          navigationState.push(.detailsById(card.itemID, card: card))
        }
      },
      onChipOption: { chip, option in
        switch chip {
        case TVSearchFilters.folderActions:
          guard case .folder(let id) = model.selection else { return }
          switch option {
          case TVSearchFilters.folderRename: model.promptRenameFolder(id: id)
          case TVSearchFilters.folderDelete: model.promptDeleteFolder(id: id)
          default: break
          }
        case TVSearchFilters.folderRename:
          if case .folder(let id) = model.selection { model.promptRenameFolder(id: id) }
        case TVSearchFilters.folderDelete:
          if case .folder(let id) = model.selection { model.promptDeleteFolder(id: id) }
        case TVSearchFilters.viewOptions:
          if let choice = HistorySectioning(rawValue: option) {
            historySectioning = choice.rawValue
          } else {
            HistoryGrouping.combinesShows($historyGrouping).wrappedValue.toggle()
          }
        default:
          TVSearchFilters.apply(chip: chip, option: option, to: catalog)
        }
      },
      onChipSelection: { chip, selection in
        TVSearchFilters.applySelection(chip: chip, selection: selection, to: catalog)
      },
      onNearEnd: { section in
        // Only the end of the list: History is a section per day, and the last card of
        // every day on screen used to ask for the next page.
        guard section.loadsMore, let last = catalog.cards.last else { return }
        catalog.loadMoreContent(after: last)
      },
      contextMenuProvider: { card in
        if let route = externalRoute(for: card) {
          return MediaCardContextMenus.externalEntries(for: card,
                                                       menu: cardMenu,
                                                       onGoToTitle: { navigationState.push(route) },
                                                       openURL: { openURL($0) },
                                                       pushRoute: { navigationState.push($0) })
        }
        return MediaCardContextMenus.entries(for: card,
                                      surface: .shelf,
                                      menu: cardMenu,
                                      pushRoute: { navigationState.push($0) },
                                      openURL: { openURL($0) })
      },
      onRetry: { authState.retryKinopub(after: catalog.loadError) { await catalog.refresh() } },
      // Sort and Type sit in the header; entry focus is the first poster.
      prefersFirstPosterFocus: true,
      // First Menu from a grid row below the top returns there; at the top it
      // passes through to the sidebar (`onExitCommand` on the detail column).
      returnsToTopOnMenu: true,
      // Another section is another list: it opens at its top.
      contentID: model.selection.persistenceID
    )
    // Keep the top safe area: the section title sat under the tab / sidebar
    // when this ignored the vertical edges. Bottom and trailing still bleed.
    .ignoresSafeArea(.container, edges: [.bottom, .trailing])
  }

  /// Bookmarks and calendar cards may use an external ID for display.
  private func externalRoute(for card: MediaCard) -> Route? {
    guard ExternalTitle(itemID: card.itemID) != nil else { return nil }
    return LocalBookmarkHome.route(for: card.itemID, canOpenKinoPub: authState.phase == .signedIn)
      ?? SubscriptionCalendar.route(for: card)
  }

  private var libraryHeaderActions: [TVPageChip] {
    TVSearchFilters.libraryHeaderChips(catalog: catalog, section: model.selection)
  }

  /// The followed series, device-local ones included: a change asks for the new ones' dates.
  private var calendarKey: [Int] {
    guard model.selection == .watchlist else { return [] }
    return catalog.cards.map(\.itemID) + localFollows.follows.map(\.itemID)
      + FollowedSeriesStore.shared.followed.map(\.itemID).sorted() + [catalog.isLoaded ? 1 : 0]
  }

  /// «Календарь» under the followed series: when their next episodes come out.
  private var calendarCards: [MediaCard] {
    guard model.selection == .watchlist, catalog.isLoaded || !catalog.cards.isEmpty else { return [] }
    return SubscriptionCalendar.shared.cards(following: catalog.cards,
                                             images: appContext.metadataService.images)
  }

  /// The section's grid; on «Подписки» the followed series Кинопаб lacks stand among its own,
  /// by the newest episode out.
  private var shownCards: [MediaCard] {
    guard model.selection == .watchlist, catalog.isLoaded || !catalog.cards.isEmpty else { return catalog.cards }
    return SubscriptionCalendar.shared.followedCards(catalog.cards, images: appContext.metadataService.images)
  }

  private var librarySections: [TVPageSection] {
    let coming = calendarCards
    guard !coming.isEmpty else { return listSections }
    // Everything watched: the calendar alone, with no empty grid above it.
    let list = shownCards.isEmpty ? [] : listSections
    return list + [.stills(id: "library.calendar", title: "Library_Calendar".localized, columns: 4,
                                   flow: .rail, caption: .always, cards: coming)]
  }

  private var listSections: [TVPageSection] {
    let cards = shownCards
    let sectionID = "library.\(model.selection.persistenceID)"
    let title = model.headerTitle(for: model.selection, cards: cards,
                                  isFiltered: catalog.filter.hasActiveFilters)
    let actions = libraryHeaderActions
    guard !cards.isEmpty else {
      // The rest of the pages may still hold a match (`loadRemainingPagesForFilter`).
      // Not while Кинопаб is silent: empty cards on the page would hide `libraryStatus`.
      let isSilent = authState.isKinopubOut && !catalog.isLocal
      let empty = (catalog.isLoading || catalog.isLoadingMore || catalog.isSearchingHistory) && !isSilent
        ? TVPageSection.placeholder(id: sectionID, title: title,
                                    kind: model.selection.listsStills ? .still : .poster,
                                    columns: model.selection.listsStills ? 4 : 6, flow: .grid,
                                    // Whole rows, whether the sidebar leaves room for three or four.
                                    count: 12)
        : TVPageSection.posters(id: sectionID, title: title, flow: .grid,
                                caption: .always, headerActions: actions, cards: [])
      return [empty.withHeaderActions(actions)]
    }
    let grouped: [(id: String, title: String?, cards: [MediaCard])]
    if model.selection == .history {
      grouped = sectioning.sections(for: cards).map { ($0.id, $0.title, $0.cards) }
    } else {
      grouped = []
    }
    let groups: [(id: String, title: String?, cards: [MediaCard])] = grouped.isEmpty
      ? [(sectionID, title, cards)]
      : grouped
    let lastID = groups.last?.id
    let usesOwnCounts = !grouped.isEmpty
    return groups.enumerated().map { index, group in
      let loadsMore = group.id == lastID && catalog.hasMorePages
      // Named groups (History days) keep that name.
      // Everywhere else the count is the title — never title + count.
      let headerTitle = usesOwnCounts ? (group.title ?? title) : title
      let headerActions = index == 0 ? actions : []
      // The buttons stand in the first group's header: under one id it is the same header
      // whatever heads the list, and focus stays on them when the date grouping changes.
      let id = index == 0 ? sectionID : group.id
      return group.cards.first?.isLandscape == true
        ? .stills(id: id, title: headerTitle, columns: 4, flow: .grid,
                  caption: .always, loadsMore: loadsMore, headerActions: headerActions,
                  overlayOnFocus: model.selection == .history, cards: group.cards)
        : .posters(id: id, title: headerTitle, flow: .grid,
                   caption: .always, loadsMore: loadsMore, headerActions: headerActions,
                   cards: group.cards)
    }
  }

  private var libraryStatus: TVPageStatus {
    let cards = shownCards
    if cards.isEmpty, catalog.loadFailed || (authState.isKinopubOut && !catalog.isLocal) {
      return authState.kinopubFailure(catalog.loadError)
    }
    if calendarCards.isEmpty, let empty = paneEmpty(visibleCount: cards.count) {
      return .unavailable(title: empty.titleKey,
                          systemImage: empty.systemImage,
                          message: empty.messageKey.localized)
    }
    return .content
  }

#else
  @ViewBuilder
  private var sectionContent: some View {
    if catalog.cards.isEmpty && catalog.isLoading {
      LoadingIndicatorView()
    } else if catalog.cards.isEmpty && catalog.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: { Task { await catalog.refresh() } })
    } else if let empty = paneEmpty(visibleCount: catalog.cards.count) {
      paneUnavailable(empty)
    } else if catalog.cards.isEmpty {
      LoadingIndicatorView()
    } else {
      MediaCardsListView(
        cards: catalog.cards,
        onLoadMoreContent: { card in catalog.loadMoreContent(after: card) },
        navigationLinkProvider: { card in LocalBookmarkHome.route(for: card.itemID) ?? Route.detailsById(card.itemID) },
        onPlay: { card in
          cardMenu.play(card, navigation: navigationState)
        },
        onOpenGroup: { openedRun = catalog.run(of: $0) },
        contextMenuProvider: { card in
          LocalBookmarkHome.menuEntries(for: card, menu: cardMenu,
                                        pushRoute: { navigationState.push($0) },
                                        openURL: { openURL($0) })
          ?? MediaCardContextMenus.entries(
            for: card,
            surface: .shelf,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) }
          )
        },
        sections: model.selection == .history
          ? sectioning.sections(for: catalog.cards)
          : [],
        pagination: catalog.paginationState,
        onRetryPagination: { catalog.retryPagination() }
      )
    }
  }
#endif

  /// Loaded, and the grid has nothing to draw. Not a failure — that keeps its retry.
  private func paneEmpty(visibleCount: Int) -> LibraryPaneEmpty? {
    guard !catalog.isLoading, !catalog.isLoadingMore, !catalog.isSearchingHistory, catalog.isLoaded, !catalog.loadFailed else { return nil }
    return LibraryPaneEmpty.make(section: model.selection,
                                 visibleCount: visibleCount,
                                 filtersActive: catalog.filter.hasActiveFilters,
                                 hasOlder: catalog.canSearchOlderHistory)
  }

  private func paneUnavailable(_ empty: LibraryPaneEmpty) -> some View {
    UnavailableView(title: LocalizedStringKey(stringLiteral: empty.titleKey),
                    systemImage: empty.systemImage,
                    message: empty.messageKey.localized,
                    retryTitle: catalog.canSearchOlderHistory ? "History_SearchOlder" : nil,
                    onRetry: catalog.canSearchOlderHistory ? { catalog.searchOlderHistory() } : nil)
  }
}

#if os(tvOS)
/// Cuts only what leaves by the leading edge; the other edges keep painting past the frame,
/// where the screen is what cuts. The whole side margin stays for the first column's focus
/// growth and its shadow. `nil` cuts nothing.
private struct LeadingEdgeClip: Shape {
  let inset: CGFloat?

  func path(in rect: CGRect) -> Path {
    let reach: CGFloat = 4000
    let leading = rect.minX + (inset ?? -reach)
    return Path(CGRect(x: leading, y: rect.minY - reach,
                       width: rect.maxX + reach - leading, height: rect.height + 2 * reach))
  }
}

/// What the sidebar tells the columns beside it: how wide it is, and how much of that is
/// the trailing margin a focused row grows into rather than rows.
struct LibrarySidebarLayout: Equatable {
  var width: CGFloat = 280
  var focusRoom: CGFloat = 0
}

/// How large the list's rows are.
enum LibrarySidebarStyle: Equatable {
  /// The system's own list row, under the top tab bar.
  case regular
  /// Under the system sidebar (Sasha, 2026-12-27): names, symbols and counts the size and
  /// weight of the buttons over a grid (`TVPageChipView`), as the TV app's Library, and the
  /// first row clear of the collapsed menu's button.
  case compact

  /// `nil` leaves the row the system's font.
  var font: UIFont? {
    self == .compact ? .preferredFont(forTextStyle: .body) : nil
  }

  var symbol: UIImage.SymbolConfiguration {
    self == .compact ? UIImage.SymbolConfiguration(textStyle: .body)
      : UIImage.SymbolConfiguration(textStyle: .headline, scale: .medium)
  }

  /// Added to the top safe area, which ends 10 pt under the collapsed menu's button.
  var topRoom: CGFloat { self == .compact ? 30 : 0 }

  /// The height of a button over a grid at the current text size; the table never goes under its
  /// own 66 pt by itself, however small the font.
  @MainActor var rowHeight: CGFloat {
    guard let font else { return UITableView.automaticDimension }
    var configuration = UIButton.Configuration.bordered()
    configuration.attributedTitle = AttributedString("A", attributes: AttributeContainer([.font: font]))
    return ceil(UIButton(configuration: configuration).intrinsicContentSize.height)
  }
}

/// A row of the list on the left of a full-screen page: «Моё», and the admin's title editor.
struct LibrarySidebarRow: Equatable {
  let id: String
  /// The bookmark folder its context menu renames and deletes.
  var folderID: Int? = nil
  let title: String
  /// Trailing value. Nil on the rows that have no honest total.
  var count: String? = nil
  let systemImage: String?
}

struct LibrarySidebar: UIViewControllerRepresentable {
  let rows: [LibrarySidebarRow]
  let selection: String
  var style: LibrarySidebarStyle = .regular
  @Binding var layout: LibrarySidebarLayout
  let onSelect: (String) -> Void
  var onRename: (Int) -> Void = { _ in }
  var onDelete: (Int) -> Void = { _ in }

  func makeUIViewController(context: Context) -> LibrarySidebarController {
    LibrarySidebarController()
  }

  func updateUIViewController(_ controller: LibrarySidebarController, context: Context) {
    controller.onSelect = onSelect
    controller.onRename = onRename
    controller.onDelete = onDelete
    controller.onLayoutChange = { newLayout in
      if abs(layout.width - newLayout.width) > 0.5 || abs(layout.focusRoom - newLayout.focusRoom) > 0.5 {
        layout = newLayout
      }
    }
    controller.style = style
    controller.setRows(rows, selection: selection)
  }
}

/// Plain `UITableView`. `selectionFollowsFocus` is unavailable on tvOS, so focus
/// updates call `selectRow` — the same selection Enter uses. The cell's own
/// selection style is left alone. The first row is selected until focus moves.
final class LibrarySidebarController: UITableViewController {
  var onSelect: (String) -> Void = { _ in }
  var onRename: (Int) -> Void = { _ in }
  var onDelete: (Int) -> Void = { _ in }
  var onLayoutChange: (LibrarySidebarLayout) -> Void = { _ in }
  var style: LibrarySidebarStyle = .regular {
    didSet {
      guard style != oldValue else { return }
      guard isViewLoaded else { return }
      tableView.rowHeight = style.rowHeight
      // Other fonts: nothing measured so far holds.
      publishedWidth = 0
      onScreenShortfall = 0
      tableView.reloadData()
      applySelection()
      needsWidth = true
      view.setNeedsLayout()
    }
  }
  private var rows: [LibrarySidebarRow] = []
  private var selection: String?
  /// Until the table has actually held focus, the preferred row is the selected one
  /// (the first, by default). After that, `remembersLastFocusedIndexPath` answers —
  /// returning a path on every move would pin focus to that row.
  private var hasFocusedOnce = false

  private static let minWidth: CGFloat = 220
  /// Past this share of the screen a row stops widening the sidebar and its title
  /// scrolls while focused instead.
  private static let maxScreenShare: CGFloat = 0.25

  override func viewDidLoad() {
    super.viewDidLoad()
    // `UITableViewController` clears the selection in `viewWillAppear` by default,
    // which is why the sidebar opened with nothing selected.
    clearsSelectionOnViewWillAppear = false
    tableView.remembersLastFocusedIndexPath = true
    // `publishWidth` sets the margins. Left to itself the table adds its own minimum margin on
    // top of the safe area.
    tableView.insetsLayoutMarginsFromSafeArea = false
    // Nor are the rows' contents pushed back onto it: the platter reaches past the side inset
    // and the symbol is on it (`LibrarySidebarCell` does the same for its own margins).
    tableView.insetsContentViewsToSafeArea = false
    tableView.register(LibrarySidebarCell.self, forCellReuseIdentifier: LibrarySidebarCell.reuseIdentifier)
    tableView.rowHeight = style.rowHeight
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (controller: LibrarySidebarController, _) in
      controller.tableView.rowHeight = controller.style.rowHeight
      controller.tableView.reloadData()
      controller.applySelection()
      controller.needsWidth = true
      controller.view.setNeedsLayout()
    }
    tableView.reloadData()
    applySelection()
    // SwiftUI may be updating here, as in `setRows`: the first layout hands the width over.
    needsWidth = true
  }

  func setRows(_ rows: [LibrarySidebarRow], selection: String) {
    self.selection = selection
    guard isViewLoaded else {
      self.rows = rows
      return
    }
    let titlesChanged = rows.map(\.title) != self.rows.map(\.title)
    if rows.map(\.id) != self.rows.map(\.id) {
      // The rows lay out inside this, still at the old rows' width: nothing to measure yet.
      publishedWidth = 0
      replaceRows(with: rows)
    } else if rows != self.rows {
      self.rows = rows
      tableView.reloadData()
    } else {
      applySelection()
      return
    }
    // What a title that is gone lacked says nothing of these.
    if titlesChanged { onScreenShortfall = 0 }
    // SwiftUI is updating here and drops a width handed to it now: the next layout does it.
    needsWidth = true
    view.setNeedsLayout()
    applySelection()
  }

  /// A folder made or deleted. Inserted and removed as rows, never `reloadData`: that gives
  /// focus back by position, so a folder coming above took it from the one the remote was on.
  private func replaceRows(with rows: [LibrarySidebarRow]) {
    isReplacingRows = true
    defer { isReplacingRows = false }
    let held = tableView.visibleCells.contains(where: \.isFocused)
    // A focused row that goes hands focus to the selected one.
    hasFocusedOnce = false
    let change = rows.map(\.id).difference(from: self.rows.map(\.id))
    UIView.performWithoutAnimation {
      tableView.performBatchUpdates {
        self.rows = rows
        for step in change {
          switch step {
          case .remove(let row, _, _): tableView.deleteRows(at: [IndexPath(row: row, section: 0)], with: .none)
          case .insert(let row, _, _): tableView.insertRows(at: [IndexPath(row: row, section: 0)], with: .none)
          }
        }
      }
      tableView.reconfigureRows(at: tableView.indexPathsForVisibleRows ?? [])
      tableView.layoutIfNeeded()
    }
    guard held else { return }
    if tableView.visibleCells.contains(where: \.isFocused) {
      hasFocusedOnce = true
    } else {
      setNeedsFocusUpdate()
      updateFocusIfNeeded()
    }
  }

  /// Selects `selection`, or the first row when that is still the default.
  /// Leaving the table (focus in the grid) does not call this, so the row stays
  /// selected behind the content it is showing.
  private func applySelection() {
    guard isViewLoaded, !rows.isEmpty else { return }
    let row: Int
    if let selection, let index = rows.firstIndex(where: { $0.id == selection }) {
      row = index
    } else {
      row = 0
    }
    let indexPath = IndexPath(row: row, section: 0)
    guard tableView.indexPathForSelectedRow != indexPath else { return }
    tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
  }

  /// Width the rows on screen still lacked: what their title (as the cell really draws
  /// it, font and insets included) plus the count needs, past the cell's width. The
  /// off-screen sizing cell measures a smaller font and a tighter accessory than the table
  /// draws (226 against 266 + 67 pt on the TV, 2026-12-16), which cut «Закладки» to
  /// «Заклад…» beside its «2». Only grows; a title past the width cap still marquees.
  private var onScreenShortfall: CGFloat = 0

  private var needsWidth = false
  private var isReplacingRows = false

  /// The widest a row grows for its title, the margins included.
  private var titleCap: CGFloat {
    ((view.window?.screen.bounds.width ?? 1920) * Self.maxScreenShare).rounded()
  }

  /// The width last handed to SwiftUI. Cells are only measured once the table has it, so
  /// a layout pass still at the old width does not add the same shortfall twice.
  private var publishedWidth: CGFloat = 0

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if let centre = tableView.visibleCells.lazy.compactMap(Self.symbolCentre(in:)).first,
       abs(centre - symbolCentre) > 0.5 {
      symbolCentre = centre
      needsWidth = true
    }
    // Laid out from inside SwiftUI's update (`replaceRows`): a width handed over now is
    // state changed during that update. The pass `setRows` asks for hands it over.
    guard !isReplacingRows else { return }
    if needsWidth { publishWidth() }
    guard publishedWidth > 0, abs(view.bounds.width - publishedWidth) < 0.5 else { return }
    var shortfall: CGFloat = 0
    for cell in tableView.visibleCells {
      // The table has its new width before its cells lay their contents out in it.
      cell.layoutIfNeeded()
      guard let label = Self.firstLabel(in: cell.contentView) else { continue }
      let start = label.convert(label.bounds, to: cell.contentView).minX
      let titleNeeds = start + ceil(label.intrinsicContentSize.width) + cell.contentView.directionalLayoutMargins.trailing
      // Past the cap a title marquees; it lacks nothing the sidebar would give.
      let margins = tableView.directionalLayoutMargins
      let most = titleCap - margins.leading - margins.trailing
      shortfall = max(shortfall, min(titleNeeds, most) - cell.contentView.frame.width)
    }
    guard shortfall > 0.5 else { return }
    onScreenShortfall = min(onScreenShortfall + ceil(shortfall), 1920)
    publishWidth()
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    needsWidth = true
    view.setNeedsLayout()
  }

  /// The table's margins and the widest row as a cell of this table lays it out — the
  /// font, the icon slot and the padding are the system's, so they are measured, not
  /// added up from numbers of ours.
  private func publishWidth() {
    needsWidth = false
    let room = systemMinimumLayoutMargins.trailing
    // The symbols are centred on the side inset, where the collapsed system menu has its own,
    // and the titles start under its title: the TV app's Library (Sasha, 2026-12-26).
    let leading = max(sideInset - symbolCentre, 0)
    tableView.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: leading,
                                                                 bottom: 0, trailing: room)
    let sizing = LibrarySidebarCell(style: .default, reuseIdentifier: nil)
    let font = titleFont(in: sizing)
    // The 25% cap limits the title. A row's count comes after it, so a number never steals
    // letters from a title that already fit — «All Bookmarks» stays whole, and a long folder
    // name still marquees inside the cap.
    let widest = rows.map { row in
      min(ceil(leading + titleWidth(of: row, in: sizing) + room), titleCap)
        + Self.countColumnWidth(for: row, font: font, in: sizing)
    }.max() ?? 0
    publishedWidth = max(widest, Self.minWidth) + onScreenShortfall
    onLayoutChange(LibrarySidebarLayout(width: publishedWidth, focusRoom: room))
  }

  /// The screen's side inset.
  private var sideInset: CGFloat {
    let inset = view.safeAreaInsets.left
    return inset > 0 ? inset : TVHIGGrid.sideInset
  }

  /// From a row's leading edge to the middle of its symbol, read from a row on screen: a cell
  /// outside the table has other margins. Every symbol is centred in the same standard slot.
  private var symbolCentre: CGFloat = 0

  private static func symbolCentre(in cell: UITableViewCell) -> CGFloat? {
    // In the content's own space: a focused cell is scaled.
    guard let symbol = (cell.contentView as? UIListContentView)?.imageLayoutGuide?.layoutFrame,
          symbol.width > 0 else { return nil }
    return symbol.midX
  }

  /// The title and symbol. The count is the cell's accessory, laid out beside this.
  private func titleWidth(of row: LibrarySidebarRow, in sizing: LibrarySidebarCell) -> CGFloat {
    sizing.contentConfiguration = content(for: row, in: sizing)
    let fitted = sizing.contentView.systemLayoutSizeFitting(
      CGSize(width: UIView.layoutFittingCompressedSize.width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .fittingSizeLevel,
      verticalFittingPriority: .fittingSizeLevel
    ).width
    // The fitting pass can hand back a label already squeezed (a short title beside a
    // count came out «Заклад…» on the TV, 2026-12-16). Lay the cell out wide and read
    // where its text starts, plus the text's own width and the trailing margin.
    sizing.accessoryView = nil
    sizing.frame = CGRect(x: 0, y: 0, width: 1000, height: 100)
    sizing.setNeedsLayout()
    sizing.layoutIfNeeded()
    guard let label = Self.firstLabel(in: sizing.contentView) else { return fitted }
    let start = label.convert(label.bounds, to: sizing.contentView).minX
    let text = ceil((row.title as NSString).size(withAttributes: [.font: label.font as Any]).width)
    return max(fitted, ceil(start + text + sizing.contentView.directionalLayoutMargins.trailing))
  }

  private static func firstLabel(in view: UIView) -> UILabel? {
    for sub in view.subviews {
      if let label = sub as? UILabel { return label }
      if let found = firstLabel(in: sub) { return found }
    }
    return nil
  }

  private func titleFont(in cell: UITableViewCell) -> UIFont {
    content(for: LibrarySidebarRow(id: "", title: " ", systemImage: nil),
            in: cell).textProperties.font
  }

  /// Width the trailing number takes, including the gap before it. Zero when the row
  /// has no count.
  ///
  /// Measured as the cell lays its accessory out — the label, the system's gap before it
  /// and the cell's trailing margin — so a short title beside a number («Закладки 2» on
  /// the TV without Кинопаб) is not cut to «Заклад…» by a guessed gap.
  private static func countColumnWidth(for row: LibrarySidebarRow, font: UIFont,
                                       in sizing: LibrarySidebarCell) -> CGFloat {
    guard let label = countAccessory(for: row, font: font) else { return 0 }
    let text = ceil(label.bounds.width) + 12
    let probeWidth: CGFloat = 1000
    sizing.accessoryView = label
    sizing.frame = CGRect(x: 0, y: 0, width: probeWidth, height: 100)
    sizing.setNeedsLayout()
    sizing.layoutIfNeeded()
    let laidOut = probeWidth - sizing.contentView.frame.width
    sizing.accessoryView = nil
    // A cell that never laid the accessory out reports nothing taken: keep the old sum.
    return laidOut > text && laidOut < probeWidth / 2 ? ceil(laidOut) : text
  }

  private static let emptySymbol = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }

  /// The side margin tvOS gives a row's content inside a table; a cell outside one has none
  /// to read.
  private static let sideMargin: CGFloat = 20
  /// The system's is 20; with that the titles start 5 pt right of the collapsed menu's title
  /// (read off the screen, tvOS 27.3).
  private static let symbolGap: CGFloat = 15

  private func content(for row: LibrarySidebarRow, in cell: UITableViewCell) -> UIListContentConfiguration {
    var content = cell.defaultContentConfiguration()
    content.text = row.title
    // One line: the marquee runs on single-line labels only.
    content.textProperties.numberOfLines = 1
    if let font = style.font { content.textProperties.font = font }
    // Without a symbol the slot stays, empty: the title keeps the other titles' line.
    content.image = row.systemImage.flatMap { UIImage(systemName: $0) } ?? Self.emptySymbol
    // The symbol follows the row's text style, so it grows with Dynamic Type.
    // Its slot is the system's standard one, which lines its leading edge up with a folder
    // label's (Sasha, 2026-10-17).
    content.imageProperties.preferredSymbolConfiguration = style.symbol
    content.imageProperties.reservedLayoutSize = CGSize(width: UIListContentConfiguration.ImageProperties.standardDimension,
                                                        height: UIListContentConfiguration.ImageProperties.standardDimension)
    // The titles start where the collapsed menu's own does.
    content.imageToTextPadding = Self.symbolGap
    // Stated, not inherited: the inherited margins grow by the safe area the row covers.
    content.axesPreservingSuperviewLayoutMargins = .vertical
    content.directionalLayoutMargins.leading = Self.sideMargin
    content.directionalLayoutMargins.trailing = Self.sideMargin
    return content
  }

  /// The count sits in the cell's accessory slot, so it keeps its width and the title
  /// is what truncates. A value cell's secondary text does the opposite once the row
  /// is tight: the number compresses to nothing.
  private static func countAccessory(for row: LibrarySidebarRow, font: UIFont) -> UILabel? {
    guard let count = row.count, !count.isEmpty else { return nil }
    let label = UILabel()
    label.text = count
    label.font = font
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.setContentCompressionResistancePriority(.required, for: .horizontal)
    label.sizeToFit()
    return label
  }

  override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    rows.count
  }

  override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: LibrarySidebarCell.reuseIdentifier, for: indexPath)
    let row = rows[indexPath.row]
    let content = content(for: row, in: cell)
    cell.contentConfiguration = content
    // `reconfigureRows` hands back the cell on screen, and a new content does not run its
    // `updateConfiguration` by itself: once the folders came, the symbols lost their colour
    // and stood white on the light page until focused.
    cell.setNeedsUpdateConfiguration()
    cell.accessoryView = Self.countAccessory(for: row, font: content.textProperties.font)
    cell.accessibilityIdentifier = "piratic.library.section.\(row.id)"
    return cell
  }

  override func tableView(_ tableView: UITableView,
                          contextMenuConfigurationForRowAt indexPath: IndexPath,
                          point: CGPoint) -> UIContextMenuConfiguration? {
    guard rows.indices.contains(indexPath.row),
          let id = rows[indexPath.row].folderID else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      UIMenu(children: [
        UIAction(title: "Rename".localized, image: UIImage(systemName: "pencil")) { _ in
          self?.onRename(id)
        },
        UIAction(title: "Delete Folder".localized, image: UIImage(systemName: "trash"),
                 attributes: .destructive) { _ in
          self?.onDelete(id)
        }
      ])
    }
  }

  override func indexPathForPreferredFocusedView(in tableView: UITableView) -> IndexPath? {
    guard !hasFocusedOnce, !rows.isEmpty else { return nil }
    let row = selection.flatMap { id in rows.firstIndex { $0.id == id } } ?? 0
    return IndexPath(row: row, section: 0)
  }

  override func tableView(_ tableView: UITableView,
                           didUpdateFocusIn context: UITableViewFocusUpdateContext,
                           with coordinator: UIFocusAnimationCoordinator) {
    guard context.nextFocusedIndexPath != context.previouslyFocusedIndexPath else { return }
    guard let indexPath = context.nextFocusedIndexPath, rows.indices.contains(indexPath.row) else { return }
    hasFocusedOnce = true
    let id = rows[indexPath.row].id
    selection = id
    if tableView.indexPathForSelectedRow != indexPath {
      tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
    }
    onSelect(id)
  }
}

/// The system cell, with the system's marquee on its title: a folder named wider than the
/// sidebar ends in an ellipsis at rest and scrolls while its row is focused, as tvOS's own
/// lists do. `UIListContentConfiguration` has no switch for it, so it is set on the label
/// the configuration draws into.
private final class LibrarySidebarCell: UITableViewCell {
  /// The row starts left of the side inset, and margins inset from the safe area would push its
  /// content back by the part it covers. The content view is the configuration's, replaced with it.
  private func ignoreSafeArea() {
    if insetsLayoutMarginsFromSafeArea { insetsLayoutMarginsFromSafeArea = false }
    if contentView.insetsLayoutMarginsFromSafeArea { contentView.insetsLayoutMarginsFromSafeArea = false }
  }

  override func updateConfiguration(using state: UICellConfigurationState) {
    super.updateConfiguration(using: state)
    // The symbol is secondary at rest and takes the title's colour when the row is focused
    // or selected — the system's colour for that state, whatever the platter behind it.
    // The accessory count follows: grey on grey does not read on the light platter.
    if var content = contentConfiguration as? UIListContentConfiguration {
      let active = state.isFocused || state.isSelected
      let tint = active ? content.updated(for: state).textProperties.resolvedColor() : .secondaryLabel
      if content.imageProperties.tintColor != tint {
        content.imageProperties.tintColor = tint
        contentConfiguration = content
      }
      if let count = accessoryView as? UILabel, count.textColor != tint {
        count.textColor = tint
      }
    }
    enableMarquee(in: contentView)
  }

  override func layoutSubviews() {
    ignoreSafeArea()
    super.layoutSubviews()
    enableMarquee(in: contentView)
  }

  private func enableMarquee(in view: UIView) {
    for subview in view.subviews {
      if let label = subview as? UILabel {
        if !label.enablesMarqueeWhenAncestorFocused { label.enablesMarqueeWhenAncestorFocused = true }
      } else {
        enableMarquee(in: subview)
      }
    }
  }
}

private extension UITableViewCell {
  static var reuseIdentifier: String {
    String(reflecting: self)
  }
}
#endif
#endif
