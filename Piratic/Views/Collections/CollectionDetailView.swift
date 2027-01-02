//
//  CollectionDetailView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia

/// The grid behind one collection shelf's title / "+N more" — every item the
/// collection has, no pagination (the endpoint returns them all at once).
struct CollectionDetailView: View {
  @Environment(NavigationState.self) var navigationState
  @Environment(ErrorHandler.self) var errorHandler
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize
  @StateObject private var model: CollectionDetailModel
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
#if !os(tvOS)
  @State private var showingFilters = false
  @State private var headerLayout = PictureHeaderLayout()
  @State private var editedArt: PageArtTarget?
#endif

  init(model: @autoclosure @escaping () -> CollectionDetailModel) {
    _model = StateObject(wrappedValue: model())
  }

  var body: some View {
    @Bindable var errorHandler = errorHandler
    content
#if os(tvOS)
      .platformNavigationTitle(model.title)
#else
      .modifier(PictureHeaderPage(title: model.title, showsHeader: !model.items.isEmpty || isFirstLoad,
                                  layout: $headerLayout))
#endif
#if !os(tvOS) && !os(visionOS)
      .toolbar {
        if PageArtStore.canEdit {
          ToolbarItem(placement: .primaryAction) {
            CollectionPicturesButton(source: source, title: model.title, pictureURL: model.pictureURL,
                                     target: $editedArt)
          }
        }
        LibraryFiltersToolbar(catalog: model, chrome: .sort, showingFilters: $showingFilters)
      }
      .catalogGridChrome()
      .pageArtEditor(item: $editedArt)
#endif
      .background(Color.Piratic.background)
      .task {
        cardMenu.bind(errorHandler: errorHandler)
        await model.fetch()
      }
      .task { await cardMenu.refreshFolders() }
      .mediaCardNewFolderAlert(cardMenu)
      .handleError(state: $errorHandler.state)
  }

  private var source: CollectionSource { CollectionSource(kinopub: model.collection.id) }

#if !os(tvOS)
  private var isFirstLoad: Bool { model.isLoading && !model.loadFailed }

  private var header: some View {
    CollectionPageHeader(source: source, title: model.title,
                         pictureURL: model.pictureURL,
                         count: model.items.isEmpty ? model.collection.itemsCount : model.items.count,
                         watchers: model.collection.watchers, views: model.collection.views,
                         inset: gridInset, layout: $headerLayout)
  }

  /// The grid's own, which the header stands on.
  private var gridInset: CGFloat { ShelfMetrics.posters(width: headerLayout.width, typeSize: typeSize).inset }
#endif

  @ViewBuilder
  private var content: some View {
#if os(tvOS)
    // Header, the buttons and the grid — one collection, so the header scrolls away with it.
    tvCatalog
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
    if model.items.isEmpty && model.loadFailed {
      UnavailableView(title: "Couldn't Load",
                      systemImage: "wifi.exclamationmark",
                      message: model.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
                      retryTitle: "Try Again",
                      onRetry: {
        Task { await model.fetch() }
      })
      .pageStateScrollRoot()
    } else if model.items.isEmpty && !model.isLoading {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
        .pageStateScrollRoot()
    } else {
      ContentItemsListView(
        items: $model.items,
        onLoadMoreContent: { _ in },
        navigationLinkProvider: { item in Route.details(item) },
        contextMenuProvider: { item in
          MediaCardContextMenus.entries(
            for: item,
            menu: cardMenu,
            pushRoute: { navigationState.push($0) },
            openURL: { openURL($0) }
          )
        },
        showsSkeleton: model.items.isEmpty,
        // The whole collection arrives in one page, so the count is its size.
        footer: Text(verbatim: TitleCountText.titles(model.items.count, onlyIsSeries: model.items.first?.isSeries))
      ) {
        header
#if !os(macOS)
        filterBar
#endif
      }
    }
#endif
  }

#if os(tvOS)
  private var tvCatalog: some View {
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.collection",
      onSelect: { _, item in
        guard let card = item.card,
              let media = model.items.first(where: { $0.id == card.itemID })
                ?? model.allItems.first(where: { $0.id == card.itemID }) else { return }
        navigationState.push(.details(media))
      },
      onChipOption: { chip, option in
        switch chip {
        case TVSearchFilters.layout: layout = TVTitlesLayout(rawValue: option) ?? .posters
        case TVSearchFilters.works: kind = PersonFilmography.Kind(rawValue: option)
        default: TVSearchFilters.apply(chip: chip, option: option, to: model)
        }
      },
      onChipSelection: { chip, picked in
        if chip == TVSearchFilters.hide { hides = HiddenTitles(picked: picked) }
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
      onRetry: { Task { await model.fetch() } }
      // Focus enters on the order (Sasha, 2026-12-25): on a poster the page opened scrolled.
    )
    .onAppear { updateHidden() }
    .onChange(of: model.allItems.count) { _, _ in updateHidden() }
    .onChange(of: hides) { _, _ in updateHidden() }
  }

  private func updateHidden() {
    hiddenIDs = hides.ids(in: model.allItems.map { MediaCard($0) })
  }

  @AppStorage(TVTitlesLayout.storageKey) private var layout = TVTitlesLayout.posters
  @AppStorage(HiddenTitles.storageKey) private var hides: HiddenTitles = []
  @State private var kind: PersonFilmography.Kind?
  @State private var hiddenIDs: Set<Int> = []

  /// The name and its numbers, the buttons, then the titles. Default sort is year descending.
  private var tvSections: [TVPageSection] {
    let all = model.items.map { MediaCard.listRow($0) }
    let unhidden = all.filter { !hiddenIDs.contains($0.id) }
    func cards(_ kind: PersonFilmography.Kind?) -> [MediaCard] {
      kind.map { kind in unhidden.filter(kind.admits) } ?? unhidden
    }
    let header = TVPageSection.masthead(
      id: "collection-header",
      TVPageMasthead(style: .collection, title: model.title, companyLogoURL: source.chosenLogoURL,
                     facts: facts(total: unhidden.count), pictureURL: source.chosenPictureURL ?? model.pictureURL))
    let hasBothKinds = Set(all.map(\.isSeries)).count > 1
    let controls = TVSearchFilters.titleControls(
      catalog: model, works: hasBothKinds ? TVSearchFilters.worksChip(kind) { cards($0).count } : nil,
      layout: layout, hides: hides)
    if model.allItems.isEmpty && model.isLoading {
      return [header, controls, TVSearchFilters.titlePlaceholder(id: "collection", layout: layout)]
    }
    let shown = cards(kind)
    guard !shown.isEmpty else { return [header, controls] }
    return [header, controls, TVSearchFilters.titleGrid(id: "collection", layout: layout, cards: shown)]
  }

  /// `total`: of the titles here, the same number «Все» has; the collection's own until they come.
  private func facts(total: Int) -> [TVPageFact] {
    let collection = model.collection
    var facts = CollectionCounts.facts(total: model.allItems.isEmpty ? collection.itemsCount : total,
                                       watchers: collection.watchers, views: collection.views)
    if let updated = collection.updated, updated > 0 {
      let date = Date(timeIntervalSince1970: TimeInterval(updated))
        .formattedForDisplay(.dateTime.month(.abbreviated).year().locale(AppLanguage.lookupLocale))
      facts.append(TVPageFact(symbol: "calendar", value: date,
                              spoken: "\("Updated".localized) \(date)"))
    }
    return facts
  }

  private var tvStatus: TVPageStatus {
    if model.items.isEmpty && model.loadFailed && model.allItems.isEmpty {
      return .failed(message: model.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    if model.items.isEmpty && !model.isLoading {
      return .message("No Results".localized)
    }
    // Every title hidden or of the other kind; over a page with titles it is not drawn.
    return model.isLoading ? .content : .message("Nothing Matches These Filters".localized)
  }
#else
  /// Sort only. The collection endpoint takes no parameters, so the rest of the
  /// search filter row is not offered here.
  private var filterBar: some View {
    LibraryFiltersBar(catalog: model, chrome: .sort)
  }
#endif

  static func make(collection: Collection,
                   context: AppContextProtocol,
                   errorHandler: ErrorHandler) -> CollectionDetailView {
    CollectionDetailView(model: CollectionDetailModel(collection: collection,
                                                       collectionsService: context.collectionsService,
                                                       errorHandler: errorHandler))
  }
}

struct CollectionDetailView_Previews: PreviewProvider {
  static var previews: some View {
    NavigationStack {
      CollectionDetailView(model: CollectionDetailModel(collection: .mock(id: 1, title: "Mock Collection"),
                                                         collectionsService: CollectionsServiceMock(),
                                                         errorHandler: ErrorHandler()))
    }
  }
}
