//
//  CatalogHubView.swift
//  Piratic
//
//  The page of a studio, a TV network, a genre, a theme or a country (Sasha, 2026-12-23):
//  the logo or the first title's picture, then the app's own filters over what is coming and
//  the titles already out.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI

#if !os(tvOS)
struct CatalogHubView: View {
  private let hub: CatalogHub
  @StateObject private var model: CatalogHubModel
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.openURL) private var openURL
  @Environment(\.dynamicTypeSize) private var typeSize
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue

  @State private var width: CGFloat = 390
  @State private var topInset: CGFloat = 0
  @State private var showsComing: Bool
  @State private var showsFilters = false
  @State private var headerScrolledAway = false
  /// Where the header's name ends in the page's content.
  @State private var textBottom: CGFloat = 0
  /// Where a studio's plate ends there.
  @State private var plateBottom: CGFloat = 0
  /// The logo that would not load.
  @State private var missingLogo: URL?
  @State private var editedArt: PageArtTarget?

  init(hub: CatalogHub, isGuest: Bool) {
    self.hub = hub
    _model = StateObject(wrappedValue: CatalogHubModel(hub: hub, isGuest: isGuest))
    // A studio's is open, as a person's; a tag's is folded.
    _showsComing = State(initialValue: hub.isCompany)
  }

  /// Where the page's own name ends: on the plate when the plate is all that says it.
  private var nameBottom: CGFloat { plateNamesPage ? plateBottom : textBottom }

  private var metrics: ShelfMetrics { .posters(width: width, typeSize: typeSize) }
  /// The poster grids' and the shelves' own margin, so «Скоро» stands over the titles.
  private var inset: CGFloat { metrics.inset }
  private var isWide: Bool { width > 700 }
  private static let spacing: CGFloat = 12
  /// Between the page's sections: the header, «Скоро», the titles.
  private static let sectionSpacing: CGFloat = 24
  /// How far a studio's plate goes on above the page.
  private static let plateOverhang: CGFloat = 1000

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        header
        titlesHeader
        comingShelf
        titles
        PaginationFooter(state: model.pagination, onRetry: { model.loadMore() })
      }
      .coordinateSpace(.named(ScrolledTitleBar.contentSpace))
    }
    .loadsPagesUntilFilled(count: model.cards.count, pagination: model.pagination) { model.loadMore() }
    .remembersScroll()
    .onScrollReading(for: Bool.self) { [nameBottom] geometry in
      ScrolledTitleBar.isNameGone(geometry, nameBottom: nameBottom)
    } action: { _, away in
      headerScrolledAway = away
    }
    .background(Color.Piratic.background)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
    .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
    .coordinateSpace(.named(PagePictureStretch.pageSpace))
    .modifier(ScrolledTitleBar(title: hub.name, showsTitle: headerScrolledAway))
    .toolbar {
      if !links.isEmpty {
        ToolbarItem(placement: .primaryAction) { GoToMenu(links: links, onEditPictures: editPictures) }
      }
    }
    .catalogGridChrome()
    .sheet(isPresented: $showsFilters) {
      LibraryFilterSheet(catalog: model)
#if os(macOS)
        .frame(minWidth: 420, minHeight: 560)
#endif
    }
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      await model.start()
    }
    .task { await cardMenu.refreshFolders() }
    .mediaCardNewFolderAlert(cardMenu)
    .pageArtEditor(item: $editedArt)
  }

  /// Nil for anyone without the admin token, and for a page with no logo.
  private var editPictures: (() -> Void)? {
    guard let subject = hub.artSubjects.first, PageArtStore.canEdit else { return nil }
    return {
      editedArt = PageArtTarget(subject: subject, title: hub.name, currentLogo: ownLogoURL,
                                also: Array(hub.artSubjects.dropFirst()))
    }
  }

  // MARK: - Header

  @ViewBuilder
  private var header: some View {
    if hub.isCompany {
      Group {
        if let picture = hub.chosenPictureURL { pictureHeader(picture) } else { companyHeader }
      }
      .animation(.easeInOut(duration: 0.25), value: hub.chosenPictureURL)
    } else {
      tagHeader
    }
  }

  /// With a picture chosen for it a company opens as a tag does, its logo in white on the picture.
  private func pictureHeader(_ picture: URL) -> some View {
    PagePictureHeader(name: hub.name, pictureURL: picture, width: width, inset: inset, topInset: topInset,
                      nameBottom: $textBottom) {
      if let logoURL {
        CompanyLogo(company: ProductionCompany(name: hub.name, logoURL: logoURL), ink: .white,
                    namesMissing: false)
          // Thin letters over a motley picture.
          .shadow(color: .black.opacity(0.45), radius: 10)
      }
    } lines: {
      if isWide && !typeSize.isAccessibilitySize {
        HStack(alignment: .center, spacing: Self.spacing) {
          VStack(alignment: .leading, spacing: 2) {
            kindLine
            placeLine
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          followButton
        }
      } else {
        kindLine
        placeLine
        followButton
          .padding(.top, 8)
      }
    }
    .padding(.bottom, Self.sectionSpacing)
  }

  private var kindLine: some View {
    Text(LocalizedStringKey(hub.kindTitleKey))
      .font(.subheadline)
      .foregroundStyle(Color.Piratic.subtitle)
  }

  private var companyHeader: some View {
    VStack(alignment: .leading, spacing: Self.spacing) {
      CompanyLogo(company: ProductionCompany(name: hub.name, logoURL: logoURL),
                  nameFont: .title.weight(.bold), namesWhileLoading: true,
                  onLoaded: { missingLogo = $0 ? nil : logoURL })
        .frame(maxWidth: width * (isWide ? 0.3 : 0.6))
        .padding(.vertical, isWide ? 28 : 20)
        .frame(maxWidth: .infinity)
        .aspectRatio(isWide ? 7 : 3, contentMode: .fit)
        .background {
          // Up under the bar and the clock, and on past the edge: a pull down opens no gap
          // over it (Sasha, 2026-12-23).
          Rectangle().fill(.fill.quaternary)
            .padding(.top, -Self.plateOverhang)
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
          proxy.frame(in: .named(ScrolledTitleBar.contentSpace)).maxY
        } action: { plateBottom = $0 }
        // With no logo the plate's name is the page's.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: hub.name))
        .accessibilityAddTraits(.isHeader)
        .accessibilityHidden(!plateNamesPage)
      VStack(alignment: .leading, spacing: 10) {
        // «Подписаться» stands under the name, where a long one leaves it no room beside
        // (Sasha, 2026-12-30); a wide page keeps it at the name's side.
        if isWide && !typeSize.isAccessibilitySize {
          HStack(alignment: .center, spacing: Self.spacing) {
            nameBlock(showsName: !plateNamesPage)
              .frame(maxWidth: .infinity, alignment: .leading)
            followButton
          }
          placeLine
        } else {
          nameBlock(showsName: !plateNamesPage)
          placeLine
          followButton
            .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .cardGridMargins(inset)
      .animation(.easeInOut(duration: 0.25), value: model.company)
      .animation(.easeInOut(duration: 0.25), value: plateNamesPage)
    }
    .padding(.bottom, Self.spacing)
  }

  private var links: [(name: String, url: URL)] {
    [(name: "Website".localized, url: model.company?.homepage), (name: "TMDB", url: hub.tmdbURL)]
      .compactMap { link in link.url.map { (link.name, $0) } }
  }

  private var logoURL: URL? { hub.chosenLogoURL ?? ownLogoURL }

  /// TMDB's.
  private var ownLogoURL: URL? { model.company?.logoURL ?? hub.logoURL }

  /// A company with no logo has its name on the plate, so the page does not say it twice
  /// (Sasha, 2026-12-30).
  private var plateNamesPage: Bool {
    hub.isCompany && hub.chosenPictureURL == nil && (logoURL == nil || missingLogo == logoURL)
  }

  @ViewBuilder
  private var followButton: some View {
    if let topic = TopicFollow(hub: hub, logoURL: model.company?.logoURL) {
      FollowTopicButton(topic: topic)
    }
  }

  @ViewBuilder
  private var placeLine: some View {
    if let place {
      Text(verbatim: place)
        .font(.subheadline)
        .foregroundStyle(Color.Piratic.subtitle)
        .transition(.opacity)
    }
  }

  private var place: String? { model.place }

  private var tagHeader: some View {
    PagePictureHeader(name: [hub.emoji, hub.name].compactMap { $0 }.joined(separator: " "),
                      pictureURL: model.pictureURL, width: width, inset: inset, topInset: topInset,
                      nameBottom: $textBottom) {
      // It lies over the end of the picture.
      Text(LocalizedStringKey(hub.kindTitleKey))
        .font(.subheadline)
        .foregroundStyle(Color.Piratic.text)
      if !hub.nested.isEmpty {
        AboutFlowLayout(spacing: LibraryFilterMetrics.spacing) {
          ForEach(hub.nested, id: \.self) { tag in
            NavigationLink(value: Route.hub(tag)) {
              // At accessibility sizes the name needs the whole width, on as many lines as it takes.
              Text(verbatim: typeSize.isAccessibilitySize
                ? tag.name : [tag.emoji, tag.name].compactMap { $0 }.joined(separator: " "))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .multilineTextAlignment(.leading)
            }
            .modifier(LibraryFilterGlassStyle(isProminent: false))
          }
        }
        .padding(.top, Self.spacing - 2)
      }
    }
    .padding(.bottom, Self.sectionSpacing)
  }

  private func nameBlock(showsName: Bool = true) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      if showsName {
        Text(verbatim: [hub.emoji, hub.name].compactMap { $0 }.joined(separator: " "))
          .font(.largeTitle.weight(.bold))
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
          .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(ScrolledTitleBar.contentSpace)).maxY
          } action: { textBottom = $0 }
          .accessibilityAddTraits(.isHeader)
          .transition(.opacity)
      }
      kindLine
    }
  }

  // MARK: - Coming

  /// Under the filters, which narrow it too, as on a person's page (Sasha, 2027-01-02).
  @ViewBuilder
  private var comingShelf: some View {
    if !model.coming.isEmpty {
      MediaPosterShelf<Int>(
        title: "Coming soon".localized,
        count: model.comingIsWhole ? model.coming.count.formatted() : nil,
        cards: model.coming,
        expansion: $showsComing,
        navigationLinkProvider: { model.route(for: $0) },
        contextMenuProvider: { menuEntries(for: $0) }
      )
      .modifier(GridAlignedShelf(width: width))
      .padding(.top, PersonItemsView.verticalPadding)
      .padding(.bottom, PersonItemsView.comingSpacing)
      .transition(.opacity)
    }
  }

  // MARK: - Titles

  private var titlesHeader: some View {
    VStack(alignment: .leading, spacing: 10) {
      SectionHeader(hub.showsSeriesAlone ? "Series" : "Search_Titles", count: model.coming.isEmpty ? titlesCount : nil)
        .contentTransition(.numericText())
        .cardGridMargins(inset)
      TitlesFilterRow(width: width, inset: inset, accessibilityID: "piratic.filter-bar") {
        filtersButton
      } chips: {
        if model.filterTypes.count > 1 { typeMenu }
        LibrarySortMenu(catalog: model, inPage: true)
        // The type has its own menu beside them.
        ActiveFilterChips(filters: model.activeFilters.filter { $0.group != .type }, onRemove: model.remove)
      }
    }
    .animation(.default, value: model.total)
  }

  /// Names the titles that are out while «Скоро» stands over them, and takes their number.
  @ViewBuilder
  private var releasedHeader: some View {
    if !model.coming.isEmpty {
      SectionHeader("Person_Released", count: titlesCount)
        .contentTransition(.numericText())
        .cardGridMargins(inset)
        .animation(.default, value: model.total)
    }
  }

  private var titlesCount: String? {
    guard let total = model.total, total > 0 else { return nil }
    return total.formatted(.number.grouping(.automatic))
  }

  private var filtersButton: some View {
    let count = model.filter.activeFilterCount
    return Button { showsFilters = true } label: {
      Label {
        Text(verbatim: count > 0 ? "\("Filters".localized) \(count)" : "Filters".localized)
      } icon: {
        Image(systemName: "line.3.horizontal.decrease")
      }
      .labelStyle(.titleAndIcon)
      .lineLimit(1)
      .modifier(FilterChipHeight())
    }
    .modifier(LibraryFilterGlassStyle(isProminent: count > 0))
    .accessibilityValue(count > 0 ? Text(verbatim: "\(count)") : Text("None"))
  }

  private var typeMenu: some View {
    let picked = model.filter.contentTypes.count == 1 ? model.filter.contentTypes.first : nil
    return Menu {
      Picker("Type", selection: Binding(get: { picked }, set: { type in
        model.update {
          $0.contentType = nil
          $0.contentTypes = type.map { [$0] } ?? []
        }
      })) {
        Text("All").tag(MediaType?.none)
        Text("Movies").tag(MediaType?.some(.movie))
        Text("Series").tag(MediaType?.some(.serial))
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } label: {
      Text(picked == .movie ? "Movies" : picked == .serial ? "Series" : "Type")
        .lineLimit(1)
        .modifier(PageMenuChevron())
        .modifier(FilterChipHeight())
    }
    .fixedSize()
    .modifier(LibraryFilterGlassStyle(isProminent: picked != nil))
  }

  @ViewBuilder
  private var titles: some View {
    if model.cards.isEmpty {
      // «Скоро» over it may still hold what matches.
      if model.coming.isEmpty || model.isLoading || model.loadFailed {
        status
          .frame(maxWidth: .infinity)
          .padding(.top, 40)
      }
    } else {
      releasedHeader
      grid
        .cardGridMargins(inset)
        .padding(.vertical, 8)
        // The old answer steps back while the filter's new one is on its way. The new one
        // takes its place at once: animated, every poster flew to its new cell, and a menu
        // opened on the Mac meanwhile froze them halfway (Sasha, 2026-12-25).
        .opacity(model.isLoading ? 0.4 : 1)
        .animation(model.isLoading ? .easeInOut(duration: 0.2) : nil, value: model.isLoading)
    }
  }

  @ViewBuilder
  private var status: some View {
    if model.isLoading {
      ProgressView()
    } else if model.loadFailed {
      UnavailableView(title: "Couldn't Load", systemImage: "wifi.exclamationmark",
                      message: "Check your connection and try again.".localized,
                      retryTitle: "Try Again", onRetry: { model.reload() })
    } else if model.filter.hasActiveFilters {
      UnavailableView(title: "Nothing Matches These Filters", systemImage: "line.3.horizontal.decrease",
                      retryTitle: "Clear All Filters", onRetry: { model.clearFilters() })
    } else {
      UnavailableView(title: "No Results", systemImage: "rectangle.stack")
    }
  }

  @ViewBuilder
  private var grid: some View {
    if MediaGridLayout.resolved(from: layoutRaw) == .list {
      LazyVStack(alignment: .leading, spacing: 0) {
        ForEach(model.cards) { card in
          link(card) { CatalogMediaRow(card: card) }
            .buttonStyle(.plain)
            .catalogRowActions(card, entries: { menuEntries(for: card) })
          Divider().opacity(0.35)
        }
      }
    } else {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: metrics.gutter, alignment: .top),
                               count: metrics.columns),
                spacing: metrics.posterRowSpacing(
                  captionLines: MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(.poster))) {
        ForEach(model.cards) { card in
          link(card) {
            MediaCardView(card: card, caption: .always)
          }
          .buttonStyle(MediaCardButtonStyle())
        }
      }
    }
  }

  private func link(_ card: MediaCard, @ViewBuilder label: @escaping () -> some View) -> some View {
    MediaZoomLink(value: model.route(for: card), itemID: card.itemID, label: label)
      .onAppear { model.loadMore(after: card) }
      .modifier(MediaCardContextMenuModifier(isEnabled: true, entriesProvider: { menuEntries(for: card) },
                                             previewCard: card, previewSurface: .shelf))
  }

  private func menuEntries(for card: MediaCard) -> [MediaCardContextEntry] {
    guard let item = model.item(for: card) else {
      return MediaCardContextMenus.entries(for: card, surface: .shelf, menu: cardMenu,
                                           pushRoute: { navigationState.push($0) }, openURL: { openURL($0) })
    }
    return MediaCardContextMenus.externalEntries(for: card, menu: cardMenu,
                                                 onGoToTitle: { navigationState.push(.details(item)) },
                                                 openURL: { openURL($0) },
                                                 pushRoute: { navigationState.push($0) })
  }
}

/// A shelf over a page's grid, on the grid's own margin: on the Mac that is the window's scene
/// padding (`cardGridMargins`), which a shelf does not know. `width`: the page's.
struct GridAlignedShelf: ViewModifier {
  let width: CGFloat
#if os(macOS)
  /// What `.scenePadding` comes to.
  @State private var sceneInset: CGFloat = 20
  private nonisolated static let space = "gridAlignedShelf"
#endif

  func body(content: Content) -> some View {
#if os(macOS)
    content
      .environment(\.pageMargins, PageMargins(leading: sceneInset, trailing: sceneInset,
                                              contentWidth: width, base: sceneInset))
      .background(alignment: .top) {
        Color.clear
          .frame(height: 0)
          .onGeometryChange(for: CGFloat.self) {
            // Where it starts, not the width left over: compared with a width from before the
            // resize, that threw the shelf half the difference off the grid.
            $0.frame(in: .named(Self.space)).minX
          } action: { sceneInset = max(0, $0) }
          .scenePadding(.horizontal)
      }
      .coordinateSpace(.named(Self.space))
#else
    content
#endif
  }
}

/// The bar names the page only once the header has scrolled away, as the title page's does:
/// people, studios and tags spell their name out in the header (Sasha, 2026-12-25).
struct ScrolledTitleBar: ViewModifier {
  let title: String
  let showsTitle: Bool

  /// The page's scroll content, which the name's place is measured in.
  nonisolated static let contentSpace = "scrolled-title-content"

  /// The page's own name is out of sight, so the bar's can come in: neither two names at once
  /// nor a stretch with none.
  nonisolated static func isNameGone(_ geometry: ScrollGeometry, nameBottom: CGFloat) -> Bool {
#if os(macOS)
    // The toolbar stands on a solid strip.
    let seenUnderBar: CGFloat = 0
#else
    // The bar is clear: the name is still read through its lower part (seen on an iPad).
    let seenUnderBar: CGFloat = 30
#endif
    return nameBottom > 0
      && geometry.contentOffset.y + geometry.contentInsets.top > nameBottom + seenUnderBar
  }

  func body(content: Content) -> some View {
#if os(macOS)
    content
      .navigationTitle(showsTitle ? title : "")
      // Window › keeps the page's name while the bar has none.
      .preference(key: MacWindowMenuTitleKey.self, value: title)
      .scrollEdgeEffectStyle(.soft, for: .top)
      // Over the header, a studio's plate or a portrait, bare; solid once the title is in.
      .macSolidToolbar(isBare: !showsTitle)
#else
    content
      .navigationTitle(title)
      .toolbarTitleDisplayMode(.inline)
#if !os(visionOS)
      // visionOS has no scroll edge effect.
      .scrollEdgeEffectStyle(.soft, for: .top)
#endif
      .toolbar {
        ToolbarItem(placement: .principal) {
          Text(verbatim: title)
            .font(.headline)
            .lineLimit(1)
            .opacity(showsTitle ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: showsTitle)
        }
      }
#endif
  }
}
#else
/// The same page on Apple TV (Sasha, 2026-12-25): the logo and the name, the order, «Скоро» and
/// the titles that are out, as on a person's page there.
struct CatalogHubView: View {
  private let hub: CatalogHub
  @StateObject private var model: CatalogHubModel
  @StateObject private var cardMenu = MediaCardMenuCoordinator()

  @Environment(NavigationState.self) private var navigationState
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.openURL) private var openURL
  @ObservedObject private var follows = TopicFollowStore.shared
  @AppStorage(TVTitlesLayout.storageKey) private var layout = TVTitlesLayout.posters
  @AppStorage(HiddenTitles.storageKey) private var hides: HiddenTitles = []
  @State private var hiddenIDs: Set<Int> = []

  init(hub: CatalogHub, isGuest: Bool) {
    self.hub = hub
    _model = StateObject(wrappedValue: CatalogHubModel(hub: hub, isGuest: isGuest))
  }

  var body: some View {
    TVPage(
      sections: sections,
      status: status,
      accessibilityID: "piratic.page.hub",
      onSelect: { _, item in
        if case .chip(let chip) = item {
          switch chip.id {
          case Self.retryChip: model.loadMore()
          case TVPageChip.followID: if let topic { follows.toggle(topic) }
          default: break
          }
          return
        }
        if let card = item.card { navigationState.push(model.route(for: card)) }
      },
      onChipOption: { chip, option in
        switch chip {
        case TVSearchFilters.layout: layout = TVTitlesLayout(rawValue: option) ?? .posters
        case TVSearchFilters.works:
          let kind = PersonFilmography.Kind(rawValue: option)
          model.update {
            $0.contentType = nil
            $0.contentTypes = kind.map { [$0 == .movies ? .movie : .serial] } ?? []
          }
        default: TVSearchFilters.apply(chip: chip, option: option, to: model)
        }
      },
      onChipSelection: { chip, picked in
        if chip == TVSearchFilters.hide { hides = HiddenTitles(picked: picked) }
      },
      onNearEnd: { section in
        if section.id == "titles", !model.loadFailed { model.loadMore() }
      },
      contextMenuProvider: { menuEntries(for: $0) },
      onRetry: { model.reload() }
      // Focus enters on the order, as on a person's page, so the page opens at its top.
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
    .background(Color.Piratic.background)
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      await model.start()
    }
    .task { await cardMenu.refreshFolders() }
    .mediaCardNewFolderAlert(cardMenu)
    .onAppear { hiddenIDs = hides.ids(in: model.cards) }
    .onChange(of: model.cards) { _, _ in updateHidden() }
    .onChange(of: hides) { _, _ in updateHidden() }
  }

  private var shownCards: [MediaCard] {
    model.cards.filter { !hiddenIDs.contains($0.id) }
  }

  private func updateHidden() {
    hiddenIDs = hides.ids(in: model.cards)
    // Hiding can leave too few titles for the grid's end to ask for the next page.
    guard !hides.isEmpty, shownCards.count < 12, !model.cards.isEmpty, !model.loadFailed else { return }
    model.loadMore()
  }

  private var topic: TopicFollow? { TopicFollow(hub: hub, logoURL: model.company?.logoURL) }

  private var pickedKind: PersonFilmography.Kind? {
    model.filter.contentTypes.first.map { $0 == .movie ? .movies : .series }
  }

  private static let retryChip = "hub.retry"

  private var sections: [TVPageSection] {
    let header = TVPageSection.masthead(id: "hub-header", masthead)
    let controls = TVSearchFilters.titleControls(
      catalog: model, works: model.filterTypes.count > 1 ? TVSearchFilters.worksChip(pickedKind) { kind in
        // TMDB counts what is picked, not the other choices.
        kind == pickedKind ? model.total : nil
      } : nil,
      layout: layout, hides: hides)
    var sections = [header, controls]
    if !model.coming.isEmpty { sections.append(comingRail) }
    guard !model.cards.isEmpty else {
      if model.isLoading { sections.append(TVSearchFilters.titlePlaceholder(id: "titles", layout: layout)) }
      return sections
    }
    let reachedEnd = model.pagination.phase == .complete
    sections.append(TVSearchFilters.titleGrid(id: "titles",
                                              title: model.coming.isEmpty ? nil : "Person_Released".localized,
                                              count: model.coming.isEmpty ? nil : model.total?.formatted(),
                                              layout: layout,
                                              loadsMore: !reachedEnd && !model.loadFailed, cards: shownCards))
    if model.loadFailed {
      // A later page failed: the posters stay, and the row under them asks for it again.
      sections.append(.chips(id: "titles-retry", title: nil,
                             chips: [TVPageChip(id: Self.retryChip, title: "Try Again".localized,
                                                systemImage: "arrow.clockwise")]))
    }
    return sections
  }

  private var comingRail: TVPageSection {
    .posters(id: "coming", title: "Coming soon".localized, count: model.comingIsWhole ? model.coming.count.formatted() : nil,
             caption: .always, cards: model.coming)
  }

  private var masthead: TVPageMasthead {
    let about = [hub.kindTitleKey.localized, model.place].compactMap { $0 }.map { TVPageFact(value: $0) }
    return TVPageMasthead(style: .collection,
                          title: [hub.emoji, hub.name].compactMap { $0 }.joined(separator: " "),
                          actions: topic.map { [.follow(isFollowed: follows.contains($0))] } ?? [],
                          companyLogoURL: hub.chosenLogoURL ?? model.company?.logoURL ?? hub.logoURL,
                          facts: about + CollectionCounts.facts(total: model.total),
                          pictureURL: hub.chosenPictureURL)
  }

  private var status: TVPageStatus {
    if !model.cards.isEmpty {
      return shownCards.isEmpty && model.coming.isEmpty && !model.isLoadingMore ? .message("Nothing Matches These Filters".localized) : .content
    }
    guard model.coming.isEmpty || model.loadFailed, !model.isLoading else { return .content }
    if model.loadFailed {
      return .failed(message: "Check your connection and try again.".localized, retryTitle: "Try Again".localized)
    }
    return .message("No Results".localized)
  }

  private func menuEntries(for card: MediaCard) -> [MediaCardContextEntry] {
    guard let item = model.item(for: card) else {
      return MediaCardContextMenus.entries(for: card, surface: .shelf, menu: cardMenu,
                                           pushRoute: { navigationState.push($0) }, openURL: { openURL($0) })
    }
    return MediaCardContextMenus.externalEntries(for: card, menu: cardMenu,
                                                 onGoToTitle: { navigationState.push(.details(item)) },
                                                 openURL: { openURL($0) },
                                                 pushRoute: { navigationState.push($0) })
  }
}
#endif
