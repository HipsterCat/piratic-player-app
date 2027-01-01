//
//  LibraryView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend

/// The Library tab on iPhone and iPad (Sasha's layout, 2026-10-30): a list of places —
/// History and each bookmark folder with its own count — then «Недосмотрено» as a
/// rail, then every bookmark as a poster grid with the folder, type and sort pickers the
/// rest of the app filters with. Watching (the followed serials) is a tab of its own.
struct LibraryView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject var authState: AuthState
  @Environment(\.appContext) var appContext
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  @StateObject private var catalog: PersonalLibraryCatalog
  /// All Bookmarks, or one folder: the same catalog the Mac and TV Library sections use.
  @StateObject private var bookmarks: LibrarySectionCatalog
  @State private var bookmarksSection: LibrarySection = .allBookmarks
#if !os(tvOS)
  @State private var folderToDelete: Bookmark?
#endif
  @State private var width: CGFloat = 390
  /// The places list's own content height (it doesn't scroll inside the page).
  @State private var placesHeight: CGFloat?

  /// iPhone: Settings behind a gear in the bar, not a tab of its own.
  private let settings: AnyView?
  @State private var showsSettings = false

  init(catalog: @autoclosure @escaping () -> PersonalLibraryCatalog,
       bookmarks: @autoclosure @escaping () -> LibrarySectionCatalog,
       settings: AnyView? = nil) {
    _catalog = StateObject(wrappedValue: catalog())
    _bookmarks = StateObject(wrappedValue: bookmarks())
    self.settings = settings
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    RouteStack(tab: .library) {
      page
        .platformNavigationTitle("Library")
        .background(Color.Piratic.background)
        .task {
          cardMenu.bind(errorHandler: errorHandler)
          await catalog.fetch()
        }
        .task(id: bookmarksSection) { await bookmarks.activate(bookmarksSection) }
        .task { await cardMenu.refreshFolders() }
        .refreshableToCompletion {
          await catalog.refresh()
          await bookmarks.refresh()
        }
        .mediaCardNewFolderAlert(cardMenu)
        .handleError(state: $errorHandler.state)
#if !os(tvOS)
        .bookmarkFolderDeletion($folderToDelete) { errorHandler.setError($0) }
        .onBookmarkFoldersReloaded { Task { await catalog.refresh() } }
        .onBookmarkFolderDeleted { id in
          if bookmarksSection == .folder(id) { bookmarksSection = .allBookmarks }
          Task {
            await catalog.refresh()
            await bookmarks.refresh()
          }
        }
#endif
#if os(iOS)
        // The system's soft scroll edge under the bar, not the hard opaque plate that
        // `.automatic` gave this inline-large page once rows went under it (Sasha,
        // 2026-12-17).
        .scrollEdgeEffectStyle(.soft, for: .top)
#endif
#if os(iOS) || os(visionOS)
        .toolbar {
          if settings != nil {
            SettingsGearToolbarItem(label: "Settings".localized) { showsSettings = true }
          }
        }
        .settingsSheet(isPresented: $showsSettings) { settings }
#endif
    }
  }

  private var metrics: ShelfMetrics { .posters(width: width, typeSize: typeSize) }

  private var page: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 28) {
        places
        if let continueRow {
          MediaPosterShelf<Int>(
            // «Недосмотрено», not «Продолжить»: these are kino.pub's unfinished lists as
            // they are, and the header opens them with the Все / Сериалы / Фильмы segment —
            // not the Home row's ranking (Sasha, 2026-11-30).
            title: "Library_Unfinished".localized,
            count: WatchingListCache.shared.unfinishedTotal.map { "\($0)" } ?? continueRow.count,
            cards: continueRow.cards,
            destination: Route.unfinished,
            navigationLinkProvider: { card in BookmarksRoutes.detailsById(card.itemID) },
            onPlay: { card in cardMenu.play(card, navigation: navigationState) },
            contextMenuProvider: { card in contextEntries(card) },
            caption: .always
          )
        }
        allBookmarks
      }
      .padding(.vertical, 8)
    }
    .loadsPagesUntilFilled(count: bookmarks.cards.count, pagination: bookmarks.paginationState) {
      if let last = bookmarks.cards.last { bookmarks.loadMoreContent(after: last) }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
  }

  // MARK: - Places

  /// Folders that hold something. One is the grid below — no row, no picker; several
  /// are one Collections row that opens them as tiles (Sasha, 2026-10-30).
  private var folders: [Bookmark] {
    catalog.folders.filter { LocalBookmarkHome.isFilled($0) }
  }

  // The page is not a `List` (tried 2026-12-01): its rail and poster grid would be List
  // rows, and a row takes every link and context menu inside it as its own — one tap
  // pushed a whole grid row, every card's menu was the row's first card (simulator).
  // The places alone are a real `List`, so their cells are the system's: its row
  // highlight, disclosure chevron, value colour and separators — inset to the title,
  // none under the last row (Sasha, 2026-12-13: no hand-drawn lines). It doesn't scroll
  // on its own and is as tall as its rows, measured from the list itself.
  private var places: some View {
    List {
      placeRow(title: "History".localized, systemImage: "clock.arrow.circlepath",
               count: nil, route: .history)
        .placeSeparator(hidden: lastPlace == .history)
      // «Загружено», as the TV app's Library has it on iPhone: the phone has no sidebar
      // to hold Downloads, so this row is its one way in.
      if FeatureFlags.downloadsEnabled {
        placeRow(title: "Downloaded".localized, systemImage: "arrow.down.circle",
                 route: .downloads) {
          DownloadsPlaceCount()
        }
        .placeSeparator(hidden: lastPlace == .downloads)
      }
      ForEach(SavedTitlesSource.connected) { source in
        placeRow(title: source.title, systemImage: source.systemImage, count: nil, route: .savedTitles(source))
          .placeSeparator(hidden: lastPlace == .savedTitles(source))
      }
      if folders.count > 1 {
        placeRow(title: "BookmarkCollections".localized, systemImage: "square.stack",
                 count: "\(folders.count)", route: .bookmarkFolders(folders))
          .placeSeparator(hidden: true)
      }
    }
    .listStyle(.plain)
#if !os(tvOS)
    .scrollContentBackground(.hidden)
#endif
    .scrollDisabled(true)
    .contentMargins(.vertical, 0, for: .scrollContent)
    .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, height in
      if height > 0 { placesHeight = height }
    }
    // A List proposed no height lays out no rows, so nothing would be measured: it
    // starts one point tall and grows to its content.
    .frame(height: placesHeight ?? 1)
  }

  private enum PlaceKind: Equatable { case history, downloads, collections, savedTitles(SavedTitlesSource) }

  /// The bottom row: the one without a separator under it.
  private var lastPlace: PlaceKind {
    if folders.count > 1 { return .collections }
    if let source = SavedTitlesSource.connected.last { return .savedTitles(source) }
    return FeatureFlags.downloadsEnabled ? .downloads : .history
  }

  private func placeRow(title: String, systemImage: String, count: String?, route: Route) -> some View {
    placeRow(title: title, systemImage: systemImage, route: route) {
      if let count { Text(count) }
    }
  }

  /// A system cell: `NavigationLink` with a `Label` and the count as `LabeledContent`'s
  /// value. The List draws the chevron, the press highlight and the separator.
  private func placeRow<Value: View>(title: String, systemImage: String, route: Route,
                                     @ViewBuilder value: () -> Value) -> some View {
    NavigationLink(value: route) {
      LabeledContent {
        value()
      } label: {
        Label(title, systemImage: systemImage)
      }
    }
#if os(tvOS)
    .listRowBackground(Color.clear)
#endif
    // No `listRowBackground` on iPhone/iPad: a custom row background replaces the
    // cell's own, and with it goes the system's grey press highlight (Sasha,
    // 2026-12-14: «без тап эффекта»). The plain cell's own fill is `systemBackground`,
    // the page's colour, so nothing shows until the row is pressed — edge to edge,
    // as in Music's Library.
    .listRowInsets(.horizontal, metrics.inset)
  }

  private var continueRow: MediaRow? {
    catalog.rows.first { $0.id == "continue" }
  }

  // MARK: - All Bookmarks

  private var allBookmarks: some View {
    VStack(alignment: .leading, spacing: 6) {
      SectionHeader(title: "Library_AllBookmarks".localized, leadingInset: metrics.inset)
      if showsFilterRow {
        filterRow
      }
      bookmarksGrid
    }
  }

  /// Nothing to filter, nothing to sort: no bookmarks at all, with no filter or folder
  /// picked that could be the reason (Sasha, 2026-12-06). A pick that empties the grid
  /// keeps the row, so it can be undone.
  private var showsFilterRow: Bool {
    !bookmarks.cards.isEmpty || bookmarks.filter.hasActiveFilters || bookmarksSection != .allBookmarks
  }

  /// The folder picker and the filter chips in one row that scrolls edge to edge: the
  /// page margin is the scroll content's inset, not a clip (Sasha, 2026-12-01).
  private var filterRow: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: LibraryFilterMetrics.spacing) {
        if folders.count > 1 {
          folderMenu
        }
        LibraryFiltersBar(catalog: bookmarks).menus
      }
      // One height for every chip: a taller glyph (theatermasks) no longer makes its
      // capsule the odd one out; each label fills the row's height (`filterMenu`).
      .fixedSize(horizontal: false, vertical: true)
      .padding(.vertical, LibraryFilterMetrics.verticalPadding)
    }
    .contentMargins(.horizontal, metrics.inset, for: .scrollContent)
    .accessibilityIdentifier("piratic.filter-bar")
  }

  /// All Bookmarks or one folder — the grid's source, as the Mac sidebar picks it.
  private var folderMenu: some View {
    Menu {
      Picker("Library_AllBookmarks".localized, selection: $bookmarksSection) {
        Text("All").tag(LibrarySection.allBookmarks)
        ForEach(folders, id: \.id) { folder in
          Text(folder.title).tag(LibrarySection.folder(folder.id))
        }
      }
#if !os(tvOS)
      if let pickedFolder {
        Section {
          BookmarkFolderMenuItems(folder: pickedFolder) { folderToDelete = pickedFolder }
        }
      }
#endif
    } label: {
      Label(folderTitle, systemImage: "chevron.down")
        .labelStyle(.titleAndIcon)
        .frame(maxHeight: .infinity)
    }
    .modifier(LibraryFilterGlassStyle(isProminent: bookmarksSection != .allBookmarks))
  }

  private var folderTitle: String { pickedFolder?.title ?? "All".localized }

  private var pickedFolder: Bookmark? {
    guard case .folder(let id) = bookmarksSection else { return nil }
    return catalog.folders.first { $0.id == id }
  }

  @ViewBuilder
  private var bookmarksGrid: some View {
    if bookmarks.cards.isEmpty {
      if bookmarks.isLoading || !bookmarks.isLoaded {
        ProgressView().frame(maxWidth: .infinity).padding()
      } else if showsFilterRow {
        // A filter or folder emptied the grid: say so and offer the way back.
        UnavailableView(title: "No Results",
                        systemImage: "line.3.horizontal.decrease.circle",
                        message: "Library_NoMatchesMessage".localized,
                        retryTitle: bookmarks.filter.hasActiveFilters ? "Reset Filters" : nil,
                        onRetry: bookmarks.filter.hasActiveFilters ? { bookmarks.clearFilters() } : nil)
          .padding(.vertical, 24)
      } else {
        UnavailableView(title: "No Bookmarks",
                        systemImage: "bookmark",
                        message: "Library_NoBookmarksMessage".localized)
          .padding(.vertical, 24)
      }
    } else {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: metrics.gutter, alignment: .top),
                               count: metrics.columns),
                spacing: metrics.posterRowSpacing(
                  captionLines: MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(.poster))) {
        ForEach(bookmarks.cards) { card in
          MediaZoomLink(value: LocalBookmarkHome.route(for: card.itemID) ?? Route.detailsById(card.itemID),
                        itemID: card.itemID) {
            MediaCardView(card: card, caption: .always)
              .onAppear { bookmarks.loadMoreContent(after: card) }
          }
          .buttonStyle(MediaCardButtonStyle())
          .modifier(MediaCardContextMenuModifier(
            isEnabled: true,
            entriesProvider: { contextEntries(card) },
            previewCard: card,
            previewSurface: .shelf
          ))
        }
      }
      .padding(.horizontal, metrics.inset)
      // Every card here is bookmarked: the ribbon says nothing (Sasha, 2026-11-30).
      .environment(\.hidesMediaCardBookmarkSymbol, true)
      PaginationFooter(state: bookmarks.paginationState, onRetry: { bookmarks.retryPagination() })
    }
  }

  private func contextEntries(_ card: MediaCard) -> [MediaCardContextEntry] {
    LocalBookmarkHome.menuEntries(for: card, menu: cardMenu,
                                  pushRoute: { navigationState.push($0) },
                                  openURL: { openURL($0) })
    ?? MediaCardContextMenus.entries(
      for: card,
      surface: .shelf,
      menu: cardMenu,
      pushRoute: { navigationState.push($0) },
      openURL: { openURL($0) },
      listedInFolders: catalog.foldersListing(card.itemID)
    )
  }
}

/// Every bookmark folder as a tile — its name and how many titles it holds — each
/// opening the folder. Pushed from the Library's Collections row.
struct BookmarkFoldersView: View {
  /// As they were when the page was opened, less the ones deleted since.
  @State private var folders: [Bookmark]
#if !os(tvOS)
  @State private var folderToDelete: Bookmark?
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.dismiss) private var dismiss
#endif
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var width: CGFloat = 390

  init(folders: [Bookmark]) {
    _folders = State(initialValue: folders)
  }

  private var metrics: ShelfMetrics { .posters(width: width, typeSize: typeSize) }

  var body: some View {
    ScrollView {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: metrics.gutter)],
                spacing: metrics.gutter) {
        ForEach(folders, id: \.id) { folder in
          NavigationLink(value: Route.bookmark(folder)) {
            VStack(alignment: .leading, spacing: 4) {
              Spacer(minLength: 0)
              Text(folder.title)
                .font(.headline)
                .foregroundStyle(Color.Piratic.text)
                .lineLimit(2)
              Text(verbatim: "\(LocalBookmarkHome.count(of: folder))")
                .font(.subheadline)
                .foregroundStyle(Color.Piratic.subtitle)
            }
            .frame(maxWidth: .infinity, minHeight: 96, alignment: .bottomLeading)
            .padding()
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
          }
          .buttonStyle(MediaCardButtonStyle())
#if !os(tvOS)
          .contextMenu { BookmarkFolderMenuItems(folder: folder) { folderToDelete = folder } }
#endif
        }
      }
      .animation(.default, value: folders.map(\.id))
      .padding(.horizontal, metrics.inset)
      .padding(.vertical, 8)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
#if !os(tvOS)
    .bookmarkFolderDeletion($folderToDelete) { errorHandler.setError($0) }
    .onBookmarkFoldersReloaded {
      let known = BookmarkFoldersStore.shared.folders
      folders = folders.map { shown in known.first { $0.id == shown.id } ?? shown }
    }
    .onBookmarkFolderDeleted { id in
      folders.removeAll { $0.id == id }
      if folders.isEmpty { dismiss() }
    }
#endif
    .platformNavigationTitle("BookmarkCollections".localized)
    .background(Color.Piratic.background)
  }
}

private extension View {
  /// The system separator under a place row, hidden under the last one (tvOS lists
  /// have no separators).
  @ViewBuilder func placeSeparator(hidden: Bool) -> some View {
#if os(tvOS)
    self
#else
    listRowSeparator(hidden ? .hidden : .automatic, edges: .bottom)
#endif
  }
}

/// The Downloads row's count, observed here so a download starting or finishing redraws
/// this text and not the Library page.
private struct DownloadsPlaceCount: View {
  @ObservedObject private var badge = AppContext.shared.downloadsCenter.badge

  var body: some View {
    if badge.count > 0 {
      Text(badge.count, format: .number)
        .contentTransition(.numericText())
        .animation(.default, value: badge.count)
    }
  }
}
