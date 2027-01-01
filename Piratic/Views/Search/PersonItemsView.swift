//
//  PersonItemsView.swift
//  Piratic
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata

/// Everything kino.pub has under one name, reached from the credits on an item page.
/// The web client calls this a search with `mode=actor`; it is the same `/v1/items`
/// listing as the library, narrowed to a person. On tvOS the header scrolls with
/// the poster grid: photo, name, role, and room for a biography, then sort and the
/// type pull-down. Elsewhere the same filters sit over the shared list.
///
/// TMDB `combined_credits` fill titles Kinopub does not carry — same chronological
/// grid as the Kinopub listing (not a second rail).
/// Matched against the **loaded** Kinopub window only — no page prefetch, no TMDB-only
/// card for titles that may still appear later. Catalog queries use
/// `MediaPerson.catalogNames` / `also_known_as`, not display localization alone.
struct PersonItemsView: View {

  /// Where the person is shown: a page of their own, or the pane beside a title's Cast &
  /// Crew list (Mac, iPad), which heads itself and leaves the bar to the title.
  enum Presentation {
    case page
    case pane
  }

  private let person: MediaPerson
  private let presentation: Presentation
  private let linkProvider: NavigationLinkProvider
  private let metadataService: MetadataService

  @Environment(ErrorHandler.self) var errorHandler
  @EnvironmentObject private var authState: AuthState
  @Environment(NavigationState.self) var navigationState
#if !os(tvOS)
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
#endif
  @Environment(\.openURL) private var openURL
  @StateObject private var catalog: LibraryCatalog
  @StateObject private var cardMenu = MediaCardMenuCoordinator()
  @State private var personMetadata = PersonMetadata()
  @State private var externalCards: [MediaCard] = []
  /// The worker's answer for the TMDB credits (`/v1/title?tmdb=…`): which are on kino.pub.
  @State private var catalogTitles: [String: CatalogTitle] = [:]
  @State private var resolvedPerson: MediaPerson
  /// The listing and TMDB's credits were asked once for this page. `.task` runs again each
  /// time the page comes back into view (back from a title): `load()` then read one page
  /// past the end, the TMDB-only window shrank while it did, and the grid lost and
  /// reshuffled half its cards under the closing zoom (Sasha, 2026-11-30: 68 → 37).
  @State private var didLoad = false
  /// TMDB's answer about the person is in (or there is no TMDB id to ask by).
  @State private var personLoaded = false
  /// The worker has answered for every TMDB credit (`catalogTitles` is the whole truth).
  @State private var catalogChecked = false
  /// The worker's request is over, answered or not.
  @State private var catalogueAnswered = false
  /// TMDB's credits are on the page's cards, and the header has settled over them.
  @State private var creditsApplied = false
  /// Every anime role of a voice actor (MyAnimeList), newest first; empty for anyone else.
  @State private var voiceRoles: [VoiceRole] = []
  /// MyAnimeList's roles are in, or none were asked for: the grid waits for them as for the
  /// catalogue, `creditsGrace` at most.
  @State private var voicesAnswered = false
  /// The characters they have played, with a picture in the role (TheTVDB); nil until asked.
  @State private var personRoles: [PersonRole]?
  /// Those they are known as, over the filters; built with the timeline.
  @State private var knownRoles: [KnownRole] = []
  /// Both the listing's first page and the TMDB credits (with the worker's answer) are in:
  /// the grid is drawn from then on, so cards do not drop in between the ones on screen.
  @State private var creditsResolved = false
  /// TMDB gave spellings kino.pub was not asked with yet.
  @State private var namesToRetry = false
  /// kino.pub's first page is in, or failed.
  @State private var kinopubAnswered = false
  /// Draws the grid from TMDB when the worker or kino.pub is slow to answer.
  @State private var graceTask: Task<Void, Never>?
  /// What the page still waits for, named under the spinner: TMDB, the worker's
  /// catalogue, kino.pub (Sasha, 2026-11-30: «непонятно чего ждёт»).
  @State private var waitingTMDB = false
  @State private var waitingCatalogue = false
  /// The merged timeline, built when its inputs change rather than on every read.
  @State private var allCards: [MediaCard] = []
  /// What is still to come: a shelf over the grid, narrowed and counted with it (Sasha,
  /// 2026-12-25), on the TV a rail.
  @State private var comingCards: [MediaCard] = []
#if !os(tvOS)
  @State private var showsComing = true
#endif
  /// Each card's parts, for the department filter.
  @State private var cardRoles: [Int: Set<PersonCreditRole>] = [:]
  /// Filmography filters: where it can be watched, which part they had (Sasha, 2026-11-30),
  /// films or series. The page opens on what they are known for (Sasha, 2026-12-26).
  @State private var narrowing = PersonFilmography.Narrowing(department: .featured)
  /// Those titles; empty where there are too few to pick from.
  @State private var featured: Set<Int> = []
  /// The person's Info: biography whole, facts, portraits (on the TV: the biography in the header).
  @State private var showingInfo = false
#if os(tvOS)
  @ObservedObject private var follows = TopicFollowStore.shared
#else
  /// The synopsis view's focus binding (unused off tvOS, required by it).
  @FocusState private var bioFocus: MediaItemFocusTarget?
  /// The header (photo and name) is out of view: the bar shows the name.
  @State private var headerScrolledAway = false
  /// Where the header's name ends in the page's content.
  @State private var nameBottom: CGFloat = 0
  /// The header portrait opens the person's photos in the gallery: the face on the page
  /// first, then TMDB's portraits, swiped through (Sasha, 2026-12-16: «фотка не кликается…
  /// листание аватарок»). Taken at the tap, so the pages do not shift under the finger.
  @State private var portraitGallery: [GalleryImage] = []
  @State private var portraitGalleryOpen = false
  @State private var portraitGalleryIndex = 0
  @Namespace private var portraitNamespace
  @AppStorage(MediaGridLayout.storageKey) private var layoutRaw = MediaGridLayout.posters.rawValue
  /// Read here, not from the environment: `catalogGridChrome` sets that on this page's
  /// body, below the view that reads it, so the segment switched nothing.
  private var gridLayout: MediaGridLayout { MediaGridLayout.resolved(from: layoutRaw) }
  @State private var containerWidth: CGFloat = 1920
  @AppStorage(HiddenTitles.storageKey) private var hides: HiddenTitles = []
  @State private var hiddenIDs: Set<Int> = []
  /// One height for the chips: a symbol and a word are not equally tall, and each made its own.
#if os(macOS)
  private let chipLabelHeight: CGFloat = 16
#else
  @ScaledMetric(relativeTo: .body) private var chipLabelHeight: CGFloat = 22
#endif
#endif

  init(person: MediaPerson,
       linkProvider: NavigationLinkProvider,
       metadataService: MetadataService,
       presentation: Presentation = .page,
       catalog: @autoclosure @escaping () -> LibraryCatalog) {
    self.person = person
    self.presentation = presentation
    self.linkProvider = linkProvider
    self.metadataService = metadataService
    _catalog = StateObject(wrappedValue: catalog())
    _resolvedPerson = State(initialValue: person)
  }

  var body: some View {
    barChrome(catalogBody.background(Color.Piratic.background))
#if !os(tvOS)
    .catalogGridChrome()
    .onAppear { updateHidden() }
    .onChange(of: hides) { _, _ in updateHidden() }
    .onChange(of: allCards.map(\.id)) { _, _ in updateHidden() }
#endif
    // No page-wide loading overlay: the spinner under «Фильмография» names what the page
    // waits for, and the overlay drew a second one under it (Sasha, 2026-12-13).
    .animation(.easeInOut(duration: 0.3), value: catalog.isLoading)
    .animation(.easeInOut(duration: 0.3), value: catalog.loadFailed)
    .task {
      cardMenu.bind(errorHandler: errorHandler)
      guard !didLoad else { return }
      didLoad = true
      // TMDB is asked while kino.pub's first page loads, and its answer is drawn as soon as
      // it is in: the header at once, the filmography a moment later (`creditsGrace`). It
      // never waits for kino.pub, which can hang on a 502 for long (Sasha, 2026-12-13), nor
      // for the worker's catalogue, which held the page for 45 s (2026-12-26). Both then
      // join the grid.
      async let listing: Void = loadListing()
      async let roles: Void = loadRoles()
      let meta = await fetchPersonMetadata()
      async let placing: Void = placeCredits(meta?.credits ?? [])
      async let voiced = addingVoiceRoles(to: meta)
      await applyPersonMetadata(meta)
      // Beside the roles: kino.pub can hang on the second ask as on the first.
      async let renamed: Void = retryAnsweredListing()
      applyVoiceRoles(await voiced)
      await renamed
      await placing
      await listing
      await roles
      await retryListingWithNewNames()
      resolveCreditsIfReady()
    }
    .task { await cardMenu.refreshFolders() }
    // Rebuild the TMDB unavailable set whenever the loaded Kinopub window moves —
    // page append, refresh, or filter/sort — never against a stale first page alone.
    .onChange(of: catalog.items.map(\.id)) { _, _ in rebuildExternalCards() }
    .onChange(of: catalog.hasMorePages) { _, _ in rebuildExternalCards() }
    .onChange(of: catalog.isLoading) { _, _ in rebuildExternalCards() }
    .onChange(of: catalog.isLoadingMore) { _, _ in rebuildExternalCards() }
    .onChange(of: kinopubConnected) { _, connected in
      if !connected { narrowing.source = .all }
      rebuildExternalCards()
    }
    .mediaCardNewFolderAlert(cardMenu)
  }

  /// Someone is signed in to kino.pub. Without that, «на Кинопабе» says
  /// nothing: every title is as far from playing as the next (Sasha, 2026-12-16: «все по
  /// идее одинаково мне недоступны … а значит доступны все»).
  private var kinopubConnected: Bool { authState.userState == .authorized }

  private func loadListing() async {
    await catalog.load()
    seedSourceTitle()
    kinopubAnswered = true
    resolveCreditsIfReady()
  }

  /// The grid is drawn once TMDB, the worker and kino.pub are in, or a short grace after TMDB:
  /// healthy ones answer within it, and their rows do not drop in between cards on screen; a
  /// hung one adds its marks and rows when it comes.
  private func resolveCreditsIfReady() {
    guard !creditsResolved, creditsApplied else { return }
    if resolvedPerson.tmdbPersonId == nil || (kinopubAnswered && catalogueAnswered && voicesAnswered && personRoles != nil) {
      showCredits()
      return
    }
    // Without TMDB's credits there is nothing to draw before kino.pub.
    guard !personMetadata.credits.isEmpty, graceTask == nil else { return }
    graceTask = Task { @MainActor in
      try? await Task.sleep(for: personMetadata.isVoiceActor ? Self.voiceGrace : Self.creditsGrace)
      guard !Task.isCancelled else { return }
      showCredits()
    }
  }

  private func showCredits() {
    creditsResolved = true
    rebuildExternalCards()
  }

#if !os(tvOS)
  private var showsEmptyMessage: Bool {
    creditsResolved && !catalog.isLoading && !catalog.loadFailed
      && catalog.items.isEmpty && externalCards.isEmpty
  }
#endif

  /// Kinopub + TMDB-only cards in one year-ordered timeline. Empty until the credits are
  /// resolved, so the first cards drawn are the ones that stay.
  private var timelineCards: [MediaCard] {
    guard creditsResolved else { return [] }
    return shown(allCards, by: picks)
  }

  /// Everything the person has a part in, what is still to come included.
  private var allWorks: [MediaCard] { comingCards + allCards }

  private func rebuildTimeline() {
    let descending = catalog.filter.sort != .year || catalog.filter.sortDescending
    let byKinopub = PersonFilmography.creditsByKinopubID(credits: personMetadata.credits,
                                                         catalog: catalogTitles,
                                                         listed: catalog.items)
    let cards = PersonFilmography.mergedTimeline(
      kinopubItems: catalog.items,
      externalCards: externalCards,
      descending: descending,
      images: metadataService.images,
      creditsByKinopubID: byKinopub
    )
    (allCards, comingCards) = PersonFilmography.splitComing(cards, credits: personMetadata.credits,
                                                            catalog: catalogTitles)
    cardRoles = PersonFilmography.rolesByCardID(
      cards: cards, credits: personMetadata.credits, byKinopubID: byKinopub,
      fallback: resolvedPerson.role == .actor ? .acting : .directing)
    featured = PersonFilmography.featured(cards: allCards, credits: personMetadata.credits,
                                          byKinopubID: byKinopub,
                                          knownFor: personMetadata.knownForDepartment)
    rebuildKnownRoles()
  }

  /// Only the titles the page can open count. Once both answers are in: a voice actor's few
  /// screen roles came first and were swapped for the anime ones a moment later.
  private func rebuildKnownRoles() {
    guard creditsResolved, voicesAnswered, let personRoles, !(personRoles.isEmpty && voiceRoles.isEmpty) else { return }
    let renown = PersonFilmography.actingRenown(personMetadata.credits)
    knownRoles = KnownRole.known(roles: personRoles, voices: voiceRoles) { renown[$0] }
  }

  private func loadRoles() async {
    if DetailsEnrichmentPreferences.isCharactersEnabled, let id = resolvedPerson.tmdbPersonId {
      personRoles = await metadataService.characters?.personRoles(tmdb: id) ?? []
    } else {
      personRoles = []
    }
    rebuildKnownRoles()
    resolveCreditsIfReady()
  }

  /// A role's title: its name under the character's, and the page the card opens.
  private func title(of role: KnownRole) -> (name: String, itemID: Int, route: Route)? {
    guard let credit = personMetadata.credits.first(where: { PersonFilmography.tmdbKey($0) == role.tmdbKey })
    else { return nil }
    let ids = Set((catalogTitles[role.tmdbKey]?.kinopubIDs ?? []) + [PersonFilmography.external(credit).itemID])
    guard let card = allCards.first(where: { ids.contains($0.itemID) }) else { return nil }
    if let external = PersonFilmography.externalItem(for: card, credits: personMetadata.credits) {
      return (card.title, external.id, .details(external))
    }
    return (card.title, card.itemID, .detailsById(card.itemID))
  }

  /// The bar's title and «…». A pane keeps the bar's title for the title whose cast it
  /// is, and puts its «…» in the bar as any page's — not a circle in the content over the
  /// photo (Sasha, 2026-12-06: «три точки… кринжовые»).
  @ViewBuilder
  private func barChrome<Content: View>(_ content: Content) -> some View {
#if os(tvOS)
    content.platformNavigationTitle(resolvedPerson.name)
#else
    if presentation == .pane {
      content
#if os(macOS)
        .macSolidToolbar()
#endif
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            personLinksMenu
          }
        }
    } else {
      content
        // Named in the bar only once the header's name has scrolled away, as the title page.
        .modifier(ScrolledTitleBar(title: resolvedPerson.name, showsTitle: headerScrolledAway))
        .toolbar {
          ToolbarItem(placement: .primaryAction) {
            personLinksMenu
          }
          // Sort and posters / list live over the filmography, not in the bar (Sasha, 2026-11-30).
        }
    }
#endif
  }

  @ViewBuilder
  private var catalogBody: some View {
#if os(tvOS)
    tvCatalog
      .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
#else
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        hero
        knownRolesRail
        creditsHeader
        comingShelf
        if catalog.loadFailed && catalog.items.isEmpty && allCards.isEmpty {
          UnavailableView(
            title: "Couldn't Load",
            systemImage: "wifi.exclamationmark",
            message: catalog.loadError?.userFacingMessage ?? "Check your connection and try again.".localized,
            retryTitle: "Try Again",
            onRetry: {
              Task { await catalog.refresh() }
            },
            secondaryTitle: "Back",
            onSecondary: { dismiss() }
          )
          .padding(.top, 24)
        } else if !creditsResolved {
          // Under the header while TMDB and the worker answer; the grid comes in whole.
          VStack(spacing: 10) {
            ProgressView()
            if let waitingLabel {
              Text(waitingLabel)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
            }
          }
          .frame(maxWidth: .infinity)
          .padding(.top, 40)
        } else if showsEmptyMessage {
          UnavailableView(title: "No Results", systemImage: "magnifyingglass")
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
        } else if timelineCards.isEmpty, !allCards.isEmpty {
          // «Скоро» over it may still hold what matches.
          if shownComing.isEmpty {
            UnavailableView(title: "Nothing Matches These Filters", systemImage: "line.3.horizontal.decrease")
              .frame(maxWidth: .infinity)
              .padding(.top, 40)
          }
        } else {
          releasedHeader
          if gridLayout == .list {
            timelineList
          } else {
            timelineGrid
          }
        }
        if !showsFeaturedWhole {
          PaginationFooter(state: catalog.paginationState, onRetry: { catalog.retryPagination() })
        }
      }
      .coordinateSpace(.named(ScrolledTitleBar.contentSpace))
    }
    .loadsPagesUntilFilled(count: catalog.items.count, pagination: catalog.paginationState,
                           loadMore: showsFeaturedWhole ? nil : {
      if let last = catalog.items.last { catalog.loadMoreContent(after: last) }
    })
    .remembersScroll()
    .onScrollReading(for: Bool.self) { [nameBottom] geometry in
      ScrolledTitleBar.isNameGone(geometry, nameBottom: nameBottom)
    } action: { _, away in
      headerScrolledAway = away
    }
    .environment(\.shelfGridInset, shelfMetrics.gridInset(in: containerWidth))
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      if width > 0 { containerWidth = width }
    }
#endif
  }

#if !os(tvOS)
  private var shelfMetrics: ShelfMetrics {
    .posters(width: containerWidth, typeSize: dynamicTypeSize)
  }

  private var gridColumns: [GridItem] {
    Array(
      repeating: GridItem(.flexible(), spacing: shelfMetrics.gutter, alignment: .top),
      count: shelfMetrics.columns
    )
  }

  /// Who they are known as, each in the role, over the filters: it is about the person, not the
  /// list under it, and is not narrowed with it. Comes in with the grid.
  @ViewBuilder
  private var knownRolesRail: some View {
    if !knownRoles.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("Person_KnownRoles")
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(alignment: .top, spacing: MediaItemCastSection.spacing) {
            ForEach(knownRoles) { role in
              if let title = title(of: role) {
                MediaZoomLink(value: title.route, itemID: title.itemID) {
                  CastPortraitView(person: MediaPerson(name: role.displayName, role: .actor),
                                   member: CastMember(name: role.displayName, character: title.name),
                                   characterArt: role.image)
                }
                .railCardInnerControl()
                .keyboardFocusCard(role.id) { navigationState.push(title.route) }
                .buttonStyle(PortraitButtonStyle())
              }
            }
          }
          .pageMarginPadding(fallback: pageInset)
          .padding(.vertical, MediaItemCastSection.focusPadding)
        }
        .keyboardFocusRail()
        .horizontalPagingArrows(artwork: CastPortraitView.railArtwork)
      }
#if !os(macOS)
      // The header's too: without the page's margins it takes the iPhone's, half the iPad's.
      .environment(\.pageMargins, PageMargins(leading: pageInset, trailing: pageInset,
                                              contentWidth: containerWidth, base: pageInset))
#endif
      .modifier(GridAlignedShelf(width: containerWidth))
      .padding(.top, Self.verticalPadding)
      .transition(.opacity)
    }
  }

  /// «Скоро», open until folded, under the filters, which narrow it too. The wide gap under it,
  /// folded or not, keeps the released titles from reading as its content (Sasha, 2026-12-25).
  @ViewBuilder
  private var comingShelf: some View {
    let coming = shownComing
    if creditsResolved, !coming.isEmpty {
      MediaPosterShelf<Int>(
        title: "Coming soon".localized,
        count: coming.count.formatted(),
        cards: coming,
        expansion: $showsComing,
        navigationLinkProvider: { card in
          PersonFilmography.externalItem(for: card, credits: personMetadata.credits)
            .map { Route.details($0) } ?? Route.detailsById(card.itemID)
        },
        contextMenuProvider: { timelineMenuEntries($0) }
      )
      .modifier(GridAlignedShelf(width: containerWidth))
      .padding(.top, Self.verticalPadding)
      .padding(.bottom, Self.comingSpacing)
      .transition(.opacity)
    }
  }

  /// Names the grid while «Скоро» stands over it, its number following the filters (Sasha,
  /// 2026-12-25). With nothing to come there is nothing to tell it from.
  @ViewBuilder
  private var releasedHeader: some View {
    if !shownComing.isEmpty {
      SectionHeader("Person_Released", count: timelineCards.count.formatted())
        .contentTransition(.numericText())
        .cardGridMargins(pageInset)
    }
  }

  private var timelineGrid: some View {
    LazyVGrid(columns: gridColumns,
              spacing: shelfMetrics.posterRowSpacing(
                captionLines: MediaCardDisplaySettings.shared.snapshot.gridCaptionLines(.poster))) {
      ForEach(timelineCards) { card in
        timelineCell(card)
      }
    }
    .cardGridMargins(pageInset)
    .padding(.vertical, 8)
  }

  private var timelineList: some View {
    LazyVStack(alignment: .leading, spacing: 0) {
      ForEach(timelineCards) { card in
        timelineCell(card, listRow: true)
          .catalogRowActions(card, entries: { timelineMenuEntries(card) })
        Divider().opacity(0.35)
      }
    }
    .cardGridMargins(pageInset)
    .padding(.vertical, 8)
  }

  @ViewBuilder
  private func timelineCell(_ card: MediaCard, listRow: Bool = false) -> some View {
    let kinopubItem = catalog.items.first { $0.id == card.itemID }
    if let kinopubItem {
      MediaZoomLink(value: linkProvider.link(for: kinopubItem), itemID: kinopubItem.id) {
        timelineLabel(card, listRow: listRow)
          .onAppear {
            if !showsFeaturedWhole { catalog.loadMoreContent(after: kinopubItem) }
          }
      }
      .modifier(TimelineCardButtonStyle(listRow: listRow))
      .modifier(timelineMenu(card))
    } else if card.id > 0 {
      // On kino.pub by its TMDB id, not on a loaded listing page: its page opens by id.
      MediaZoomLink(value: Route.detailsById(card.itemID), itemID: card.itemID) {
        timelineLabel(card, listRow: listRow)
          .onAppear { loadMoreNearEnd(card) }
      }
      .modifier(TimelineCardButtonStyle(listRow: listRow))
      .modifier(timelineMenu(card))
    } else if let external = PersonFilmography.externalItem(for: card, credits: personMetadata.credits) {
      // Not on kino.pub: its page from TMDB, Play is «Где смотреть».
      MediaZoomLink(value: Route.details(external), itemID: external.id) {
        timelineLabel(card, listRow: listRow)
          .onAppear { loadMoreNearEnd(card) }
      }
      .modifier(TimelineCardButtonStyle(listRow: listRow))
      .modifier(timelineMenu(card))
    } else {
      timelineLabel(card, listRow: listRow)
        .onAppear { loadMoreNearEnd(card) }
    }
  }

  /// Every filmography poster gets the card menu other grids give it, whichever way it
  /// opens (Sasha 2026-12-21: one poster had a menu, the next none).
  private func timelineMenu(_ card: MediaCard) -> MediaCardContextMenuModifier {
    MediaCardContextMenuModifier(
      isEnabled: true,
      entriesProvider: { timelineMenuEntries(card) },
      previewCard: card,
      previewSurface: .shelf
    )
  }

  /// A card that is not a listing row still pages the listing on when it nears the end.
  private func loadMoreNearEnd(_ card: MediaCard) {
    guard !showsFeaturedWhole, let last = catalog.items.last,
          timelineCards.suffix(6).contains(where: { $0.id == card.id }) else { return }
    catalog.loadMoreContent(after: last)
  }

  @ViewBuilder
  private func timelineLabel(_ card: MediaCard, listRow: Bool) -> some View {
    if listRow {
      CatalogMediaRow(card: card)
    } else {
      MediaCardView(card: card, caption: .always)
    }
  }
#endif

  /// The card menu for a filmography card: a loaded kino.pub listing row, a kino.pub title
  /// known by id, or a TMDB-only title (the menu the search and guest grids give it).
  private func timelineMenuEntries(_ card: MediaCard) -> [MediaCardContextEntry] {
    if let item = catalog.items.first(where: { $0.id == card.itemID }) {
      return MediaCardContextMenus.entries(
        for: item,
        menu: cardMenu,
        pushRoute: { navigationState.push($0) },
        openURL: { openURL($0) }
      )
    }
    if card.id > 0 {
      return MediaCardContextMenus.entries(
        for: card,
        surface: .shelf,
        menu: cardMenu,
        pushRoute: { navigationState.push($0) },
        openURL: { openURL($0) }
      )
    }
    if let external = PersonFilmography.externalItem(for: card, credits: personMetadata.credits) {
      return MediaCardContextMenus.externalEntries(
        for: card,
        menu: cardMenu,
        onGoToTitle: { navigationState.push(.details(external)) },
        openURL: { openURL($0) },
        pushRoute: { navigationState.push($0) }
      )
    }
    return []
  }

#if os(tvOS)
  private var tvCatalog: some View {
    TVPage(
      sections: tvSections,
      status: tvStatus,
      accessibilityID: "piratic.page.person",
      onSelect: { section, item in
        if section.id == "person-header" {
          if case .chip = item { toggleFollow() } else { showingInfo = true }
          return
        }
        if section.id == "known-roles" {
          if case .person(let shown) = item, let role = knownRoles.first(where: { $0.id == shown.id }),
             let title = title(of: role) { navigationState.push(title.route) }
          return
        }
        guard let card = item.card else { return }
        if let media = catalog.items.first(where: { $0.id == card.itemID }),
           let route = linkProvider.link(for: media) as? Route {
          navigationState.push(route)
        } else if card.id > 0 {
          // On kino.pub by its TMDB id, not on a loaded listing page.
          navigationState.push(.detailsById(card.itemID))
        } else if let external = PersonFilmography.externalItem(for: card, credits: personMetadata.credits) {
          // Not on kino.pub: its page from TMDB, Play is «Где смотреть».
          navigationState.push(.details(external))
        }
      },
      onChipOption: { chip, option in
        if !narrow(chip: chip, option: option) {
          TVSearchFilters.apply(chip: chip, option: option, to: catalog)
        }
      },
      onChipSelection: { chip, selection in
        TVSearchFilters.applySelection(chip: chip, selection: selection, to: catalog)
      },
      onNearEnd: { section in
        guard section.id == "credits", !showsFeaturedWhole,
              let last = catalog.items.last else { return }
        catalog.loadMoreContent(after: last)
      },
      contextMenuProvider: { card in timelineMenuEntries(card) },
      onRetry: { Task { await catalog.refresh() } }
      // Focus enters on the order, the first of the filters (Sasha, 2026-12-25), not on a poster:
      // that opened the page scrolled, the name and the photo's top gone.
    )
    // A pick can leave too few titles for the grid's end to ask for the next page.
    .onChange(of: narrowing) { _, _ in loadRestWhileNarrowed() }
    .onChange(of: catalog.isLoadingMore) { _, _ in loadRestWhileNarrowed() }
    .infoPopup(Text("Information"), isPresented: $showingInfo, contentHasHeading: true) {
      PersonInfoPopupContent(name: resolvedPerson.name,
                             roles: roleTitle,
                             lifeLines: lifeLines,
                             biography: biography,
                             photos: [])
    }
  }

  /// The other platforms' page (Sasha, 2026-12-25): the header, the filters with their numbers,
  /// «Скоро», and what is out under «Вышедшие», named only while «Скоро» stands over it. One
  /// chronological grid, Кинопаб's and TMDB's titles together.
  private var tvSections: [TVPageSection] {
    let header = [TVPageSection.masthead(id: "person-header", personMasthead)] + tvKnownRoles
    let sort = TVSearchFilters.controlChips(catalog: catalog, includeType: false)
    let controls = TVPageSection.chips(id: "filters", title: nil, chips: sort + narrowingChips)
    let cards = timelineCards
    if cards.isEmpty && (catalog.isLoading || !creditsResolved) {
      return header + [controls, .placeholder(id: "credits", title: nil, kind: .poster, columns: 6, flow: .grid)]
    }
    var sections = header + [controls]
    let coming = creditsResolved ? shownComing : []
    if !coming.isEmpty {
      sections.append(.posters(id: "coming", title: "Coming soon".localized, count: coming.count.formatted(),
                               caption: .alwaysWithPart, cards: coming))
    }
    if !cards.isEmpty {
      sections.append(.posters(id: "credits",
                               title: coming.isEmpty ? nil : "Person_Released".localized,
                               count: coming.isEmpty ? nil : cards.count.formatted(),
                               flow: .grid, caption: .alwaysWithPart,
                               loadsMore: catalog.hasMorePages && !showsFeaturedWhole, cards: cards))
    }
    return sections
  }

  /// `knownRolesRail`, on the person cards of a title's characters.
  private var tvKnownRoles: [TVPageSection] {
    let people = knownRoles.compactMap { role in
      title(of: role).map { title in
        TVUIKitPerson(id: role.id, name: role.displayName,
                      nameComponents: TVUIKitPerson.nameComponents(from: role.displayName),
                      caption: title.name, photoURL: nil, characterArt: role.image)
      }
    }
    guard !people.isEmpty else { return [] }
    return [.strip(id: "known-roles", title: "Person_KnownRoles".localized,
                   groups: [TVPageGroup(id: "known-roles", title: nil, columns: 3,
                                        items: people.map(TVPageItem.person))])]
  }

  private var personMasthead: TVPageMasthead {
    TVPageMasthead(style: .person,
                   title: resolvedPerson.name,
                   nameLine: nameLine,
                   subtitle: roleTitle,
                   biography: biography,
                   biographyMore: "Synopsis_More".localized,
                   portraits: photoCandidates.map { .init(url: $0, largeURL: Self.largePortraitURL($0)) },
                   actions: followButton.map { [$0] } ?? [])
  }

  /// «Sylvester Stallone · 80 лет · 🇺🇸 New York City, NY»; the full dates are with the whole
  /// biography. Of someone who has died, the years too: an age alone reads as of the living.
  private var nameLine: String? {
    let died = personMetadata.deathday
    let age = personMetadata.birthday.flatMap { PersonRoleLine.age(from: $0, to: died ?? Date()) }
    let years = died == nil ? nil : PersonRoleLine.years(birthday: personMetadata.birthday, deathday: died)
    let parts = [originalName, years, age, Birthplace.short(personMetadata.placeOfBirth)].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Nil where the page's name is the original already: in English, and for a Russian.
  private var originalName: String? {
    guard let name = personMetadata.latinName,
          name.localizedCaseInsensitiveCompare(resolvedPerson.name) != .orderedSame,
          personMetadata.placeOfBirth?.localizedCaseInsensitiveContains("Russia") != true else { return nil }
    return name
  }

  private var topic: TopicFollow? { TopicFollow(person: resolvedPerson, photoURL: personMetadata.photo) }

  private var followButton: TVPageChip? {
    topic.map { .follow(isFollowed: follows.contains($0)) }
  }

  private func toggleFollow() {
    // The notifications come on the devices that have them; the list goes there by iCloud.
    if let topic { follows.toggle(topic) }
  }

  // MARK: Filters

  private static let partChip = "part", kindChip = "type", sourceChip = "source"
  private static let everything = PersonFilmography.Department.all.id

  /// `narrowingMenus` as the page's pull-downs.
  private var narrowingChips: [TVPageChip] {
    guard creditsResolved else { return [] }
    var chips: [TVPageChip] = []
    if departments.count > 1 {
      chips.append(narrowingChip(Self.partChip, part: \.department, choices: departments,
                                 optionID: \.id, name: partTitle))
    }
    if hasBothKinds {
      // Not «Все» beside «Все роли», and their number is the same one (Sasha, 2026-12-26).
      chips.append(narrowingChip(Self.kindChip, part: \.kind, countsAll: false,
                                 choices: [nil, .movies, .series],
                                 optionID: { $0?.rawValue ?? Self.everything },
                                 name: { ($0?.titleKey ?? "Search_Titles").localized }))
    }
    if kinopubConnected {
      chips.append(narrowingChip(Self.sourceChip, part: \.source, countsAll: false,
                                 choices: PersonFilmography.Source.allCases,
                                 optionID: \.rawValue, name: { $0.titleKey.localized }))
    }
    return chips
  }

  /// `choices`: the first narrows nothing; without `countsAll` it has no number.
  private func narrowingChip<Value: Hashable>(
    _ id: String, part: WritableKeyPath<PersonFilmography.Narrowing, Value>, countsAll: Bool = true,
    choices: [Value], optionID: (Value) -> String, name: (Value) -> String
  ) -> TVPageChip {
    let picked = picks[keyPath: part]
    var labels = narrowingLabels(part, choices: choices, name: name)
    if !countsAll, let all = choices.first { labels[all] = name(all) }
    return TVPageChip(id: id, title: labels[picked] ?? "",
                      menu: .init(options: choices.map { .init(id: optionID($0), title: labels[$0] ?? "") },
                                  selectedID: optionID(picked)),
                      isActive: narrows(part))
  }

  /// False for a chip that is not one of these.
  private func narrow(chip: String, option: String) -> Bool {
    switch chip {
    case Self.partChip: narrowing.department = .init(id: option)
    case Self.kindChip: narrowing.kind = PersonFilmography.Kind(rawValue: option)
    case Self.sourceChip: narrowing.source = PersonFilmography.Source(rawValue: option) ?? .all
    default: return false
    }
    return true
  }

  private func loadRestWhileNarrowed() {
    guard !showsFeaturedWhole, picks != .init(), catalog.hasMorePages, let last = catalog.items.last else { return }
    catalog.loadMoreContent(after: last)
  }

  private var tvStatus: TVPageStatus {
    // Keep status for true empty/error with chrome still showing — TVPage pins it
    // below masthead + chips so filters stay reachable.
    if catalog.items.isEmpty && externalCards.isEmpty && catalog.loadFailed {
      return .failed(message: catalog.loadError?.userFacingMessage
                       ?? "Check your connection and try again.".localized,
                     retryTitle: "Try Again".localized)
    }
    if catalog.items.isEmpty && externalCards.isEmpty && !catalog.isLoading {
      return .message((catalog.filter.hasActiveFilters
                       ? "Nothing Matches These Filters"
                       : "No Results").localized)
    }
    if creditsResolved, !allWorks.isEmpty, timelineCards.isEmpty, shownComing.isEmpty {
      return .message("Nothing Matches These Filters".localized)
    }
    return .content
  }
#endif

#if !os(tvOS)
  // MARK: - Hero

  /// The page's side margin: the grid's first column, as on the title page. The hero read
  /// the environment's inset from outside the scroll view, a larger one, and sat in off
  /// the posters under it (Sasha, 2026-11-30). Applied with `cardGridMargins`, so on the Mac
  /// the header and the grid sit on the window's scene padding like every other grid
  /// there (Фильмы, lists), not 40 pt in (Sasha, 2026-12-16: «стандартные для гридов»).
  private var pageInset: CGFloat { shelfMetrics.gridInset(in: containerWidth) }

  /// The name beside the photo, on a page and in the cast's pane alike: a heading over
  /// the photo with a hairline read as a second title bar (Sasha, 2026-12-06: «заголовок
  /// не там, над аватаркой»).
  private var hero: some View {
    heroBody
  }

  private var heroBody: some View {
    VStack(alignment: .leading, spacing: Self.heroSpacing) {
      // At accessibility sizes the name and «Подписаться» need the whole width, under the photo.
      let row = dynamicTypeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Self.heroSpacing))
        : AnyLayout(HStackLayout(alignment: .center, spacing: Self.heroSpacing))
      row {
        // Prefer the rail URL already on screen — upgrading w185 → w342 only
        // swaps the cache key and blinks the avatar for a sharper copy. The others are
        // its fallbacks: a Kinopoisk face can be its «no photo» card (Ella Stiller).
        let faces = photoCandidates
        Button(action: openPortraitGallery) {
          CastAvatarView(name: resolvedPerson.name, photoURL: faces.first,
                         fallbackURLs: Array(faces.dropFirst()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Person_Photos"))
        // The face flies out of the portrait and back into it. Another photo closes in
        // place: landing it in the portrait swapped to the face a moment later (a blink).
        .imageGallerySource(index: 0, in: portraitNamespace,
                            cornerRadius: CastAvatarView.posterCornerRadius)

        VStack(alignment: .leading, spacing: 6) {
          // Beside the photo; the bar names them only once this is scrolled away
          // (Sasha, 2026-11-30).
          Text(resolvedPerson.name)
            .contentTransition(.opacity)
            .font(Self.nameFont)
            .foregroundStyle(Color.Piratic.text)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
              proxy.frame(in: .named(ScrolledTitleBar.contentSpace)).maxY
            } action: { nameBottom = $0 }
          if !roleTitle.isEmpty {
            Text(roleTitle)
              .font(Self.roleFont)
              .foregroundStyle(Color.Piratic.text)
          }

          ForEach(lifeLines, id: \.self) { line in
            Text(verbatim: line)
              .font(Self.metaFont)
              .foregroundStyle(Color.Piratic.subtitle)
          }
          if awaitingPerson {
            // The role and birth lines' room while TMDB is asked: the name, centred on the
            // photo, no longer slides up when they come in (Sasha, 2026-12-13).
            Group {
              Text(verbatim: " ").font(Self.roleFont)
              Text(verbatim: " ").font(Self.metaFont)
              Text(verbatim: " ").font(Self.metaFont)
            }
            .hidden()
            .accessibilityHidden(true)
          }
          if let topic = TopicFollow(person: resolvedPerson, photoURL: personMetadata.photo) {
            FollowTopicButton(topic: topic)
              .padding(.top, 4)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Inside the photo's height: the text cross-fades, nothing below it moves.
        .animation(.easeInOut(duration: 0.25), value: personLoaded)
        .animation(.easeInOut(duration: 0.25), value: resolvedPerson.name)
      }

      bioSlot
    }
    .cardGridMargins(pageInset)
    .padding(.top, Self.verticalPadding)
    .padding(.bottom, 8)
    // The bar says what the sheet is; the name and roles are its heading, not twice.
    .infoPopup(Text("Information"),
               isPresented: $showingInfo, refreshKey: personMetadata.photos.count) {
      PersonInfoPopupContent(name: resolvedPerson.name,
                             roles: roleTitle,
                             lifeLines: lifeLines,
                             biography: biography,
                             photos: personMetadata.photos)
    }
    .imageGallery(isPresented: $portraitGalleryOpen,
                  images: portraitGallery,
                  index: $portraitGalleryIndex,
                  title: resolvedPerson.name,
                  subtitle: nil,
                  transition: portraitNamespace)
  }

  /// The face the header shows (the one decoded), big, then TMDB's portraits; TMDB's copy
  /// of that same face is left out when the worker took it from TMDB.
  private func openPortraitGallery() {
    var images: [GalleryImage] = []
    var shownTMDBFile: String?
    if let face = photoCandidates.first(where: { PortraitCache.shared.image(for: $0) != nil }),
       let decoded = PortraitCache.shared.image(for: face) {
      // The flying copy and the first page draw the decoded face at once.
      Artwork.remember(decoded, for: face)
      images.append(GalleryImage(url: Self.largePortraitURL(face), previewURL: face))
      if PortraitCache.shared.source(for: face) == "tmdb" || face.host == "image.tmdb.org" {
        shownTMDBFile = personMetadata.photo?.lastPathComponent
      }
    }
    for photo in personMetadata.photos where photo.url.lastPathComponent != shownTMDBFile {
      images.append(GalleryImage(url: photo.url, previewURL: photo.previewURL))
    }
    guard !images.isEmpty else { return }
    portraitGallery = images
    portraitGalleryIndex = 0
    portraitGalleryOpen = true
  }

  /// The biography as the title page's synopsis: a few lines, the last fading into «ЕЩЁ»,
  /// the person's Info (whole text, facts, portraits) on a tap, as the title's synopsis
  /// opens its own. Its lines are kept while TMDB is asked, so the text coming in does not
  /// push the filmography down (Sasha, 2026-11-30).
  @ViewBuilder
  private var bioSlot: some View {
    if let biography, !biography.isEmpty {
      MediaItemPlotView(title: resolvedPerson.name, plot: biography,
                        maxLines: Self.bioLines, focus: $bioFocus,
                        onOpen: { showingInfo = true })
    } else if !personLoaded, resolvedPerson.tmdbPersonId != nil {
      Text(verbatim: Array(repeating: " ", count: Self.bioLines).joined(separator: "\n"))
        .font(MediaItemPlotView.font)
        .hidden()
        .accessibilityHidden(true)
    }
  }

  // MARK: - Credits row

  /// The filters, then the pull-downs with their numbers and the sort, in a row that scrolls
  /// (Sasha, 2026-12-26), as over a studio's titles. Posters / list is the second button on a
  /// phone, and stands at the end of the row where there is room. No heading over them: the
  /// pull-downs carry the numbers (Sasha, 2026-12-25).
  @ViewBuilder
  private var creditsHeader: some View {
    Group {
      if isCompact {
        ScrollView(.horizontal, showsIndicators: false) {
          chipRow.cardGridMargins(pageInset)
        }
        .accessibilityIdentifier("piratic.person-filters")
      } else {
        HStack(spacing: LibraryFilterMetrics.spacing) {
          ScrollView(.horizontal, showsIndicators: false) { chipRow }
            .scrollClipDisabled()
            // Out to the page's leading edge, but gone before the switch in a narrow window.
            .mask {
              HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                  .frame(width: LibraryFilterMetrics.spacing)
              }
              .padding(.leading, -pageInset)
              // In the gap before the switch, so a chip that fits is whole.
              .padding(.trailing, -LibraryFilterMetrics.spacing)
              .padding(.vertical, -LibraryFilterMetrics.verticalPadding)
            }
            .accessibilityIdentifier("piratic.person-filters")
          layoutPicker
        }
        .cardGridMargins(pageInset)
      }
    }
    .padding(.vertical, Self.verticalPadding)
  }

  private var chipRow: some View {
    HStack(spacing: LibraryFilterMetrics.spacing) {
      filtersMenu
      if isCompact { layoutButton }
      // Together with the pull-downs before it: alone at first, it moved aside for them.
      if creditsResolved {
        narrowingMenus
        // The catalog toolbar's Sort, the same items and glass (Sasha, 2026-12-02).
        LibrarySortMenu(catalog: catalog, inPage: true, labelHeight: chipLabelHeight)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(.vertical, LibraryFilterMetrics.verticalPadding)
  }

  /// A phone's width.
  private var isCompact: Bool { containerWidth < 520 }

  /// One button to the other layout, by its picture.
  private var layoutButton: some View {
    let other: MediaGridLayout = gridLayout == .list ? .posters : .list
    return Button { layoutRaw = other.rawValue } label: {
      Label(LocalizedStringKey(other.titleKey), systemImage: other.systemImage)
        .labelStyle(.iconOnly)
        .frame(height: chipLabelHeight)
    }
    .fixedSize()
    .modifier(LibraryFilterGlassStyle(isProminent: false))
  }

  private var layoutPicker: some View {
    Picker("Layout", selection: $layoutRaw) {
      ForEach(MediaGridLayout.allCases) { layout in
        Label(LocalizedStringKey(layout.titleKey), systemImage: layout.systemImage)
          .labelStyle(.iconOnly)
          .tag(layout.rawValue)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
  }

  /// Where to watch and what to hide. Without Кинопаб «На Кинопабе» / «Нет на Кинопабе» say
  /// nothing, and only the hiding is there.
  private var filtersMenu: some View {
    let isOn = !hides.isEmpty || picks.source != .all
    return Menu {
      if kinopubConnected {
        let choices = PersonFilmography.Source.allCases
        let labels = narrowingLabels(\.source, choices: choices) { $0.titleKey.localized }
        Picker("Person_Source", selection: $narrowing.source) {
          ForEach(choices) { source in
            Text(verbatim: labels[source] ?? "").tag(source)
          }
        }
        .pickerStyle(.inline)
      }
      Section("Filter_Hide") {
        ForEach(HiddenTitles.choices, id: \.id) { choice in
          Toggle(LocalizedStringKey(choice.titleKey), isOn: Binding(
            get: { hides.contains(choice.hides) },
            set: { on in if on { hides.insert(choice.hides) } else { hides.remove(choice.hides) } }
          ))
        }
      }
    } label: {
      Label("Filters", systemImage: "line.3.horizontal.decrease")
        .labelStyle(.iconOnly)
        .frame(height: chipLabelHeight)
    }
    .fixedSize()
    .help(Text("Filters"))
    .modifier(LibraryFilterGlassStyle(isProminent: isOn))
  }

  /// Which part, and films or series, a pull-down each, with how many titles every choice
  /// leaves (Sasha, 2026-12-23). One with nothing to split is not there.
  @ViewBuilder
  private var narrowingMenus: some View {
    if departments.count > 1 {
      narrowingMenu("Person_Department", symbol: "person", part: \.department,
                    choices: departments, name: partTitle)
    }
    if hasBothKinds {
      // Not «Все» beside «Все роли», and their number is the same one (Sasha, 2026-12-26).
      narrowingMenu("Type", symbol: "movieclapper", part: \.kind, countsAll: false,
                    choices: [nil, .movies, .series]) { kind in
        (kind?.titleKey ?? "Search_Titles").localized
      }
    }
  }

  /// `choices`: the first narrows nothing; without `countsAll` it has no number.
  private func narrowingMenu<Value: Hashable>(
    _ title: LocalizedStringKey, symbol: String,
    part: WritableKeyPath<PersonFilmography.Narrowing, Value>, countsAll: Bool = true,
    choices: [Value], name: (Value) -> String
  ) -> some View {
    let picked = picks[keyPath: part]
    var labels = narrowingLabels(part, choices: choices, name: name)
    if !countsAll, let all = choices.first { labels[all] = name(all) }
    return Menu {
      Picker(title, selection: Binding(get: { picked }, set: { narrowing[keyPath: part] = $0 })) {
        ForEach(choices, id: \.self) { choice in
          Text(verbatim: labels[choice] ?? "").tag(choice)
        }
      }
      .pickerStyle(.inline)
    } label: {
      Label(labels[picked] ?? "", systemImage: symbol)
        .labelStyle(.titleAndIcon)
        .lineLimit(1)
        .modifier(PageMenuChevron())
        .frame(height: chipLabelHeight)
    }
    .fixedSize()
    .accessibilityLabel(Text(title))
    .accessibilityValue(Text(verbatim: labels[picked] ?? ""))
    // The Sort beside it is glass; this one was a grey bordered capsule.
    .modifier(LibraryFilterGlassStyle(isProminent: narrows(part)))
  }

  /// This person on Kinopoisk / TMDB.
  @ViewBuilder
  private var personLinksMenu: some View {
    let links = personExternalLinks
    if !links.isEmpty { GoToMenu(links: links) }
  }

  /// TMDB when we have an id; Kinopoisk via name search until `staffId` lands on
  /// `MediaPerson` (KinopoiskSource note — deliberately deferred).
  private var personExternalLinks: [(name: String, url: URL)] {
    var links: [(name: String, url: URL)] = []
    let queryName = LocalePreferredText.preferRuEn(
      [resolvedPerson.name] + resolvedPerson.catalogNames
    ) ?? resolvedPerson.name
    if var components = URLComponents(string: "https://www.kinopoisk.ru/index.php") {
      components.queryItems = [URLQueryItem(name: "kp_query", value: queryName)]
      if let url = components.url {
        links.append((ExternalLink.Site.kinopoisk.name, url))
      }
    }
    if let id = resolvedPerson.tmdbPersonId,
       let url = URL(string: "https://www.themoviedb.org/person/\(id)") {
      links.append(("TMDB", url))
    }
    return links
  }
#endif

#if !os(tvOS)
  /// Poster vs list button chrome for the shared filmography timeline.
  private struct TimelineCardButtonStyle: ViewModifier {
    let listRow: Bool
    @ViewBuilder
    func body(content: Content) -> some View {
      if listRow {
        content.buttonStyle(.plain)
      } else {
        content.buttonStyle(MediaCardButtonStyle())
      }
    }
  }
#endif

  /// What is to come under the filters picked.
  /// None under «Известные работы»: what is not out yet cannot be known (Sasha, 2026-12-26).
  private var shownComing: [MediaCard] { shown(comingCards, by: picks) }

  /// `narrowing` as it works on this page: what they are known for is all where none was picked out.
  private var picks: PersonFilmography.Narrowing {
    narrowing.department == .featured && featured.isEmpty ? narrowing.with(\.department, .all) : narrowing
  }

  /// Every credit is on the page from the start, so what they are known for is there whole, and
  /// further pages of the listing add nothing to it.
  private var showsFeaturedWhole: Bool { picks.department == .featured }

  private func shown(_ cards: [MediaCard], by narrowing: PersonFilmography.Narrowing) -> [MediaCard] {
#if os(tvOS)
    narrowing.cards(cards, roles: cardRoles, featured: featured)
#else
    narrowing.cards(cards, roles: cardRoles, featured: featured, hidden: hiddenIDs)
#endif
  }

#if !os(tvOS)
  private func updateHidden() {
    let hidden = hides.isEmpty ? [] : hides.ids(in: allCards)
    if hidden != hiddenIDs { hiddenIDs = hidden }
  }
#endif

  /// A pick the viewer made, for the chip's tint: neither «Известные работы», where the page
  /// opens, nor «Все роли» is one.
  private func narrows<Value: Hashable>(_ part: WritableKeyPath<PersonFilmography.Narrowing, Value>) -> Bool {
    let plain = PersonFilmography.Narrowing(department: picks.department == .featured ? .featured : .all)
    return picks[keyPath: part] != plain[keyPath: part]
  }

  /// What the part's pull-down offers: known for, all, then the parts this person has, most
  /// titles first.
  private var departments: [PersonFilmography.Department] {
    var counts: [PersonCreditRole: Int] = [:]
    for roles in cardRoles.values { for role in roles { counts[role, default: 0] += 1 } }
    let roles: [PersonFilmography.Department] = counts
      .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
      .map { .role($0.key) }
    // One part alone is «Все роли» over again.
    return (featured.isEmpty ? [.all] : [.featured, .all]) + (roles.count > 1 ? roles : [])
  }

  private func partTitle(_ department: PersonFilmography.Department) -> String {
    switch department {
    case .featured: "Person_Featured".localized
    case .all: "Person_Dept_All".localized
    case .role(let role): PersonRoleLine.title(role, gender: personMetadata.gender,
                                                      isVoice: personMetadata.isVoiceActor)
    }
  }

  /// There are both films and series to tell apart.
  private var hasBothKinds: Bool { Set(allWorks.map(\.isSeries)).count > 1 }

  /// Each choice of a pull-down with how many titles it leaves, the other picks staying.
  private func narrowingLabels<Value: Hashable>(
    _ part: WritableKeyPath<PersonFilmography.Narrowing, Value>, choices: [Value], name: (Value) -> String
  ) -> [Value: String] {
    choices.reduce(into: [:]) { labels, choice in
      let count = shown(allWorks, by: picks.with(part, choice)).count
      labels[choice] = "\(name(choice)) (\(count.formatted()))"
    }
  }

  /// TMDB is still being asked about the person: the header keeps room for what it adds.
  private var awaitingPerson: Bool {
    !personLoaded && resolvedPerson.tmdbPersonId != nil
  }

  /// The face the page was opened with (the rail's), the worker's for this name and TMDB id,
  /// then what is left: the rail's fallback and TMDB's portrait from the person request.
  private var photoCandidates: [URL] {
    var out: [URL] = []
    let urls = [resolvedPerson.photoURL,
                ActorImageProvider.portraitURL(name: person.name, tmdbPersonId: resolvedPerson.tmdbPersonId),
                resolvedPerson.photoFallbackURL, personMetadata.photo]
    for url in urls.compactMap({ $0 }) where !out.contains(url) { out.append(url) }
    return out
  }

  /// The header's face at a size worth looking at full screen: the worker's portrait at
  /// its widest, TMDB's at w780 (as the person's other photos).
  static func largePortraitURL(_ url: URL) -> URL {
    if url.path.hasSuffix("/img/person"),
       var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
      components.queryItems = (components.queryItems ?? []).map {
        $0.name == "w" ? URLQueryItem(name: "w", value: "1280") : $0
      }
      return components.url ?? url
    }
    return URL(string: url.absoluteString.replacingOccurrences(
      of: #"/t/p/(w\d+|h\d+)/"#, with: "/t/p/w780/", options: .regularExpression)) ?? url
  }

  private var biography: String? {
    personMetadata.biography.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// What the person does, from TMDB's whole filmography: the department they are known
  /// for first, then the others by how many titles, up to three («Актриса, продюсер,
  /// режиссёр»). The acting word follows TMDB's gender. Without TMDB, the credit the
  /// page was opened from (Sasha, 2026-11-30).
  private var roleTitle: String {
    let roles = PersonRoleLine.roles(counts: personMetadata.roleCounts,
                                     knownFor: personMetadata.knownForDepartment)
    guard !roles.isEmpty else {
      // Nothing until TMDB answers: «Актёр» first and «Актриса, Продюсер» a moment later
      // read as a mistake corrected (Sasha, 2026-11-30).
      if !personLoaded, resolvedPerson.tmdbPersonId != nil { return "" }
      if resolvedPerson.role == .actor, personMetadata.gender == .female {
        return "Person_Actress".localized
      }
      return resolvedPerson.role.titleKey.localized
    }
    return PersonRoleLine.line(roles, gender: personMetadata.gender, isVoice: personMetadata.isVoiceActor)
  }

  /// Born (with age), died, birthplace: «6 авг. 1962 · 64 года», «Ипох, Малайзия».
  private var lifeLines: [String] {
    PersonRoleLine.lifeLines(birthday: personMetadata.birthday,
                             deathday: personMetadata.deathday,
                             place: personMetadata.placeOfBirth)
  }

  /// Put the title the viewer navigated from at the front of the filmography when
  /// `cast=` spelling missed it.
  private func seedSourceTitle() {
    guard let id = resolvedPerson.sourceItemID,
          let item = ListedItemCache.shared.item(id: id) else { return }
    catalog.ensureSeedItem(item)
  }

  /// What TMDB knows about the person, asked alongside kino.pub's first page. Nil without a
  /// TMDB id.
  private func fetchPersonMetadata() async -> PersonMetadata? {
    waitingTMDB = true
    defer { waitingTMDB = false }
    if resolvedPerson.tmdbPersonId == nil, let mal = resolvedPerson.malPersonId {
      guard let voice = await metadataService.voicePerson(mal: mal) else { return nil }
      guard let found = voice.tmdbID else { return voice.person }
      resolvedPerson = resolvedPerson.withTMDBPersonID(found)
    }
    guard let tmdbId = resolvedPerson.tmdbPersonId else { return nil }
    return await metadataService.person(id: tmdbId)
  }

  /// A voice actor's anime roles that TMDB does not list, and which of them are on kino.pub.
  private func addingVoiceRoles(to meta: PersonMetadata?) async
    -> (person: PersonMetadata, roles: [VoiceRole], found: [String: CatalogTitle])? {
    guard let meta, let voiced = await metadataService.addingVoiceRoles(
      to: meta, id: resolvedPerson.tmdbPersonId, mal: resolvedPerson.malPersonId) else { return nil }
    let added = Array(voiced.person.credits.dropFirst(meta.credits.count))
    guard !added.isEmpty else { return (voiced.person, voiced.roles, [:]) }
    let found = await metadataService.catalogTitles?.byTMDB(PersonFilmography.tmdbKeys(added))
    return (voiced.person, voiced.roles, found ?? [:])
  }

  private func applyVoiceRoles(
    _ voiced: (person: PersonMetadata, roles: [VoiceRole], found: [String: CatalogTitle])?) {
    if let voiced {
      personMetadata = voiced.person
      voiceRoles = voiced.roles
      catalogTitles.merge(voiced.found) { current, _ in current }
      rebuildExternalCards()
    }
    voicesAnswered = true
    rebuildKnownRoles()
    resolveCreditsIfReady()
  }

  /// Asks the worker which credits are on kino.pub, one round for them all, and puts the answer
  /// on the cards.
  private func placeCredits(_ credits: [PersonCredit]) async {
    if !credits.isEmpty, let lookup = metadataService.catalogTitles {
      waitingCatalogue = true
      let found = await lookup.byTMDB(PersonFilmography.tmdbKeys(credits))
      waitingCatalogue = false
      // Nil when the worker did not answer (not configured or failed).
      if let found {
        catalogTitles.merge(found) { _, new in new }
        catalogChecked = true
        rebuildExternalCards()
      }
    }
    catalogueAnswered = true
    resolveCreditsIfReady()
  }

  private var waitingLabel: String? {
    var steps: [String] = []
    if waitingTMDB { steps.append("Person_Waiting_TMDB".localized) }
    if waitingCatalogue { steps.append("Person_Waiting_Catalogue".localized) }
    if catalog.isLoading { steps.append("Person_Waiting_Kinopub".localized) }
    return steps.isEmpty ? nil : steps.joined(separator: "\n")
  }

  /// TMDB bio + also_known_as (retry Kinopub queries) + combined_credits (external cards).
  private func applyPersonMetadata(_ meta: PersonMetadata?) async {
    defer { resolveCreditsIfReady() }
    guard let meta else {
      // Still demote a Hangul/CJK-only display name when catalog spellings have RU/EN.
      if let preferred = LocalePreferredText.preferRuEn(
        [resolvedPerson.name] + resolvedPerson.catalogNames
      ), preferred != resolvedPerson.name {
        resolvedPerson = resolvedPerson.withDisplayName(preferred)
      }
      rebuildExternalCards()
      personLoaded = true
      creditsApplied = true
      return
    }
    let beforeNames = resolvedPerson.queryNames
    // No page-wide animation: the header's text fades on its own (`heroText`), and the
    // grid under it moving in one transaction with an animated header ran the sort bar
    // over the first card for a frame.
    // The biography's reserved lines close when TMDB has none. That move is animated, and
    // the grid waits for it to finish, so the filmography's heading glides up once over
    // the spinner instead of jumping with the grid (Sasha, 2026-12-13).
    let closesBioRoom = (meta.biography ?? "").isEmpty && !creditsResolved
    if closesBioRoom {
      withAnimation(.easeInOut(duration: 0.25)) {
        personMetadata = meta
        personLoaded = true
      }
      try? await Task.sleep(for: .milliseconds(260))
    } else {
      personMetadata = meta
      personLoaded = true
    }
    var extras = meta.alsoKnownAs
    if let canonical = meta.name { extras.insert(canonical, at: 0) }
    var enriched = resolvedPerson.appendingCatalogNames(extras)
    // Display: RU then EN — never leave Hangul/CJK first when a RU/EN form exists.
    if let preferred = LocalePreferredText.preferRuEn(
      [enriched.name, meta.name].compactMap { $0 } + meta.alsoKnownAs + enriched.catalogNames
    ) {
      enriched = enriched.withDisplayName(preferred)
    }
    resolvedPerson = enriched
    rebuildExternalCards()
    creditsApplied = true
    // Empty or thin Kinopub result with new spellings: asked again with also_known_as, only
    // once kino.pub has answered: while its first page is still out, asking again would
    // throw that request away and start over.
    let gainedNames = enriched.queryNames.contains { !beforeNames.map { $0.lowercased() }.contains($0.lowercased()) }
    if gainedNames { namesToRetry = true }
  }

  private func retryAnsweredListing() async {
    if kinopubAnswered { await retryListingWithNewNames() }
  }

  /// kino.pub found nothing (or one title) under the names the page opened with, and TMDB
  /// has given more spellings: ask once more with them all.
  private func retryListingWithNewNames() async {
    guard namesToRetry, !catalog.loadFailed,
          catalog.items.isEmpty || catalog.items.count < 2 else { return }
    namesToRetry = false
    var next = catalog.filter
    next.person = resolvedPerson
    catalog.filter = next
    kinopubAnswered = false
    resolveCreditsIfReady()
    await catalog.refresh()
    seedSourceTitle()
    kinopubAnswered = true
  }

  /// Kinopub listing has nowhere further to go — safe to treat remaining TMDB credits
  /// outside the year window as unavailable too.
  private var kinopubListingComplete: Bool {
    !catalog.isLoading && !catalog.isLoadingMore && !catalog.hasMorePages
  }

  private func rebuildExternalCards() {
    let complete = kinopubListingComplete
    let window: PersonFilmography.MatchWindow
    if catalog.filter.sort == .year {
      window = .yearSorted(items: catalog.items,
                           complete: complete,
                           descending: catalog.filter.sortDescending)
    } else {
      window = .completeOnly(complete)
    }
    externalCards = PersonFilmography.externalCards(
      credits: personMetadata.credits,
      kinopubItems: catalog.items,
      role: resolvedPerson.role,
      window: window,
      catalog: catalogTitles,
      // Drawn without the worker's answer, every credit is there all the same.
      catalogChecked: catalogChecked || creditsResolved,
      kinopubConnected: kinopubConnected,
      images: metadataService.images
    )
    rebuildTimeline()
  }

  /// How long TMDB's grid waits for the worker's answer and kino.pub's first page.
  static let creditsGrace: Swift.Duration = .milliseconds(1500)
  /// A voice actor's: their anime roles take two more asks, and come as cards and as the row
  /// over the grid, which would move under the viewer.
  static let voiceGrace: Swift.Duration = .seconds(3)

  /// Built the same way from every navigation stack; only the routes differ.
  static func make(person: MediaPerson,
                   linkProvider: NavigationLinkProvider,
                   context: AppContextProtocol,
                   authState: AuthState,
                   errorHandler: ErrorHandler,
                   presentation: Presentation = .page) -> PersonItemsView {
    PersonItemsView(person: person,
                    linkProvider: linkProvider,
                    metadataService: context.metadataService,
                    presentation: presentation,
                    catalog: LibraryCatalog(itemsService: context.contentService,
                                            authState: authState,
                                            errorHandler: errorHandler,
                                            filter: LibraryFilter(sort: .year, person: person)))
  }

#if !os(tvOS)
  static let heroSpacing: CGFloat = 16
  static let verticalPadding: CGFloat = 8
  /// Between «Скоро» and the released titles: twice a studio page's gap between sections.
  static let comingSpacing: CGFloat = 48
  /// The biography's lines before «ЕЩЁ».
  static let bioLines = 3
  static let nameFont: Font = .title2.bold()
  static let roleFont: Font = .system(size: 14, weight: .regular)
  static let metaFont: Font = .system(size: 13, weight: .regular)
  static let sectionFont: Font = .system(size: 17, weight: .semibold)
#endif
}
