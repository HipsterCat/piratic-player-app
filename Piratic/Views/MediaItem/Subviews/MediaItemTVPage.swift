#if os(tvOS)
//
//  MediaItemTVPage.swift
//  Piratic
//
//  The tvOS detail page: `TVPage` scrolls the hero, the rails and the sections, and
//  this is what a Select on any of it does.
//
//  Navigation goes through the same hook the TVUIKit rails use (`mediaNavigation`), a card
//  that was cut short opens the shared info popup (the clipped thing is the trigger), a
//  hidden spoiler shows itself in place, and the stills open a gallery.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI

struct MediaItemTVPage: View {
  @FocusState private var pageFocused: Bool
  @State private var requestedEntry = false
  var model: MediaItemModel
  /// One coordinator for every poster row on the page, shared with the page above it.
  @ObservedObject var cardMenu: MediaCardMenuCoordinator
  var heroHeight: CGFloat
  var hero: AnyView
  var failure: AnyView?
  var seasons: AnyView?
  var versions: AnyView?
  var trailers: AnyView?
  /// The SwiftUI stack, when `FeatureFlags.tvDetailSections` is off.
  var fallbackInfo: AnyView?
  /// «+ ещё N»: focus goes to the versions rail.
  var focusRequest: TVPageFocusRequest?
  /// Plays a «Где смотреть» service here (`MediaItemView.playServiceInApp`).
  var playService: (WatchOffer) async -> Void = { _ in }
  /// Кинопаб's copy, which its card plays on a page opened without Кинопаб.
  var kinoPubCopy: () -> KinoPubCopyPlay? = { nil }

#if DEBUG
  private static let debugSpecPopup = UserDefaults.standard.string(forKey: "PIRATICOpenSpecPopup")
  @MainActor private static var debugOpenedSpecPopup = false
#endif

  @Environment(NavigationState.self) private var navigationState
  @Environment(\.mediaNavigation) private var mediaNavigation
  @EnvironmentObject private var authState: AuthState
  @Environment(ErrorHandler.self) private var errorHandler
  @Environment(\.appContext) private var appContext
  @Environment(\.pageBackdropStage) private var backdropStage
  @Environment(\.mediaScorePlates) private var scorePlates
  @Environment(\.titleImageRoute) private var titleImageRoute
  @Environment(\.pageMargins) private var pageMargins
  @Environment(\.usesTVUIKitPosters) private var usesTVUIKitPosters
  @Environment(\.openURL) private var openURL

  @State private var revealedFacts: Set<String> = []
  @State private var popup: Popup?
  @State private var selectedReview: Review?
  @State private var showsGallery = false
  @State private var signIn: WatchSignIn?
  /// The «Где смотреть» card being loaded: it spins until its player is up, Menu cancels it and
  /// a second press on it starts nothing.
  @State private var launch: (card: String, task: Task<Void, Never>)?
  /// Кинопаб's card goes through `PlaybackLauncher`, under this name.
  @State private var kinoPubSource = UUID()
  @State private var kinoPubLaunching = false

  /// What the info popup holds. Content comes from the model at the moment of the tap, so
  /// a popup is only the id of the thing that was selected.
  enum Popup: Identifiable, Equatable {
    case fact(text: String)
    case spec(id: String)

    var id: String {
      switch self {
      case .fact(let text): return "fact.\(text.hashValue)"
      case .spec(let id): return "spec.\(id)"
      }
    }
  }

  private var input: MediaItemTVSections.Input {
    .init(mediaItem: model.hero.mediaItem,
          metadata: model.hero.externalMetadata,
          criticReviews: model.extras.criticReviews.reviews,
          likeCount: model.hero.likeCount,
          dislikeCount: model.hero.dislikeCount,
          myVote: model.hero.myVote,
          relatedRows: model.relatedRows,
          authorGroup: model.authorGroup,
          castGroup: model.castGroup,
          revealedFacts: revealedFacts,
          skipPreview: model.playback.skipPreview,
          watchOffers: model.tvWatchOffers,
          online: model.tvOnlineStates,
          kinoPubPlays: WhereToWatchPreferences.isEnabled && model.kinoPubWatchEntry != nil,
          signInNeeded: Set((model.tvWatchOffers ?? [])
            .filter { model.resolver.watchSignIn(for: $0) != nil }.map(\.provider.id)),
          playsHere: Set((model.tvWatchOffers ?? []).filter(playsHere).map(\.provider.id)),
          viaLampac: Set((model.tvWatchOffers ?? []).filter { offer in
            model.resolver.lampacOffers[offer.provider.id] != nil || PlaybackResolver.playsThroughLampac(offer)
          }.map(\.provider.id)),
          loadingCard: kinoPubLaunching ? MediaItemTVSections.ID.kinoPubWatch : launch?.card,
          servers: model.resolver.serverRows.map { .server($0) },
          serverLines: serverLines,
          watchCountry: model.playback.watchCountry,
          kinoPubCatalogID: model.playback.kinoPubCatalogID,
          kinoPubConnected: authState.userState == .authorized,
          collectionAwards: model.extras.collectionAwards,
          characters: model.extras.characters,
          concertMusic: model.extras.concertMusic,
          creditsCount: castAndCrew.cast.count + castAndCrew.crew.count,
          listCount: model.extras.titleLists.count)
  }

  /// What each server has of what its card opens, in words; nothing until it has answered.
  private var serverLines: [String: String] {
    let resolver = model.resolver
    return Dictionary(uniqueKeysWithValues: resolver.serverRows.compactMap { row in
      let next = resolver.isSeriesTitle ? resolver.serverEpisodeToPlay(row.id) : nil
      guard !resolver.isSeriesTitle || next != nil,
            let source = PlaybackSources.of(row.id).row(SourceQuery(season: next?.season, episode: next?.episode), in: resolver),
            let line = source.status == .ready ? (source.opening ?? source.facts)?.words : source.detail else { return nil }
      return (row.id, line)
    })
  }

  /// Whom to ask for them, and about what.
  private struct ServerProbe: Hashable {
    let row: ServerRow
    let episode: EpisodeNumbers?
  }

  private var serverProbes: [ServerProbe] {
    model.resolver.serverRows.map { row in
      let next = model.resolver.isSeriesTitle ? model.resolver.serverEpisodeToPlay(row.id) : nil
      return ServerProbe(row: row, episode: next.map { EpisodeNumbers(season: $0.season, episode: $0.episode) })
    }
  }

  /// Without a crew list of its own the page has whoever the row says made the title.
  private var castAndCrew: CastAndCrew {
    let item = model.hero.mediaItem
    let cast = model.castSection
    let crew = cast.crew.isEmpty
      ? TitleMetadata.enrich(names: item.directorNames, roleDepartment: "Directing", from: model.hero.externalMetadata)
      : cast.crew
    return CastAndCrew(item: item, cast: cast.members, crew: crew)
  }

  var body: some View {
    TVPage(
      sections: pageSections,
      accessibilityID: "piratic.page.detail",
      onSelect: { _, item in select(item) },
      onTitleSelect: open,
      contextMenuProvider: { card in
        MediaCardContextMenus.entries(for: card,
                                      surface: .shelf,
                                      menu: cardMenu,
                                      pushRoute: { navigationState.push($0) },
                                      openURL: { _ in })
      },
      returnsToTopOnMenu: true,
      onMenu: launch != nil || kinoPubLaunching ? { cancelLaunch() } : nil,
      contentID: "\(model.hero.mediaItem.id)",
      hosted: hostedViews,
      onReachesLastFocusTarget: {},
      focusRequest: focusRequest,
      pageScheme: backdropStage?.pageScheme(for: Route.backdropKey(itemID: model.mediaItemId))
    )
    .focused($pageFocused)
    // A cold link can leave the tab bar focused on tvOS 26. Ask for the
    // page once. UIKit chooses the entry control and owns subsequent returns.
    .onAppear {
      guard !requestedEntry else { return }
      requestedEntry = true
      pageFocused = true
    }
    .onReceive(PlaybackLauncher.shared.$pendingSource) { source in
      let launching = source == kinoPubSource
      if kinoPubLaunching != launching { kinoPubLaunching = launching }
    }
    .onDisappear { cancelLaunch() }
    .task(id: serverProbes) {
      for probe in serverProbes {
        model.resolver.probeServers(season: probe.episode?.season, episode: probe.episode?.episode, only: probe.row.id)
      }
    }
    .onChange(of: serverLines, initial: true) { _, lines in
      if model.whereToWatchFeed.serverLines != lines { model.whereToWatchFeed.serverLines = lines }
    }
    .task(id: RatingsAndReviews.criticsIMDb(of: model.hero.mediaItem, metadata: model.hero.externalMetadata)) {
      guard FeatureFlags.ratingsSummaryCards else { return }
      await model.loadCriticReviews(from: appContext.reviewPager)
    }
    .infoPopup(popupTitle, isPresented: popupBinding) { popupContent }
#if DEBUG
    // `-PIRATICOpenTMDB movie/<id>:<year>:<name> -PIRATICOpenSpecPopup box-office`: that
    // card's popup opens by itself once the card is there, for screenshots without a remote.
    .onChange(of: Self.debugSpecPopup.map { fullSpec($0) != nil } ?? false, initial: true) { _, ready in
      guard ready, let id = Self.debugSpecPopup, !Self.debugOpenedSpecPopup else { return }
      Self.debugOpenedSpecPopup = true
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(800))
        popup = .spec(id: id)
      }
    }
#endif
    .mediaReviewSheet($selectedReview, item: model.hero.mediaItem)
    .fullScreenCover(isPresented: $showsGallery) {
      TVImageGallery(items: GalleryImage.pages(model.hero.externalMetadata.stills),
                     title: model.hero.mediaItem.displayTitle)
        .ignoresSafeArea()
    }
    .tvFullScreenForm(item: $signIn) { WatchSignInForm(service: $0) }
    // Signed in from this page: the series' files were not asked for without the account.
    .onChange(of: Soap4meAccount.shared.isSignedIn) { _, isSignedIn in
      if isSignedIn { model.resolver.loadSoap4meFiles() }
    }
  }

  private var pageSections: [TVPageSection] {
    var sections: [TVPageSection] = [
      .hosted(id: "hero", height: heroHeight),
    ]
    if failure != nil { sections.append(.hosted(id: "failure")) }
    if seasons != nil { sections.append(.hosted(id: "seasons")) }
    if versions != nil { sections.append(.hosted(id: "versions")) }
    if trailers != nil { sections.append(.hosted(id: "trailers")) }
    if let fallbackInfo {
      _ = fallbackInfo
      sections.append(.hosted(id: "info"))
    } else {
      sections.append(contentsOf: MediaItemTVSections.make(input))
    }
    sections.append(.hosted(id: "footer"))
    return sections
  }

  private var hostedViews: [String: AnyView] {
    var views: [String: AnyView] = [
      "hero": wrap(hero),
      "footer": wrap(AnyView(footer)),
    ]
    if let failure { views["failure"] = wrap(failure) }
    if let seasons { views["seasons"] = wrap(seasons) }
    if let versions { views["versions"] = wrap(versions) }
    if let trailers { views["trailers"] = wrap(trailers) }
    if let fallbackInfo { views["info"] = wrap(fallbackInfo) }
    return views
  }

  private var footer: some View {
    MediaItemInfoColumns.InfoFooter(mediaItem: model.hero.mediaItem,
                                    attribution: model.hero.externalMetadata.attribution,
                                    tmdbId: model.hero.externalMetadata.tmdbId,
                                    isSeries: model.hero.mediaItem.isEpisodic,
                                    debugLog: model.hero.externalMetadata.debugLog)
      .padding(.horizontal, MediaItemLayout.horizontalInset)
      .padding(.bottom, 60 + MediaItemLayout.pageSpacing)
  }

  /// Hosted roots are a separate SwiftUI graph, so the page's environment is written
  /// onto each one.
  private func wrap(_ view: AnyView) -> AnyView {
    AnyView(
      view
        .environment(errorHandler)
        .environment(navigationState)
        .environmentObject(authState)
        .environment(\.appContext, appContext)
        .environment(\.mediaNavigation, mediaNavigation)
        .environment(\.pageBackdropStage, backdropStage)
        .environment(\.mediaScorePlates, scorePlates)
        .environment(\.titleImageRoute, titleImageRoute)
        .environment(\.pageMargins, pageMargins)
        .environment(\.usesTVUIKitPosters, usesTVUIKitPosters)
        .environment(\.openURL, openURL)
    )
  }

  // MARK: - Select

  /// A row's title: the row whole.
  private func open(_ section: TVPageSection) {
    switch section.id {
    case "credits": mediaNavigation?(model.linkProvider.castAndCrew(castAndCrew))
    case "ratings": openRatingsAndReviews(.all)
    default:
      guard let destination = model.relatedRows.first(where: { $0.id == section.id })?.destination else { return }
      mediaNavigation?(destination)
    }
  }

  private func select(_ item: TVPageItem) {
    switch item {
    case .card(let card):
      let destination = model.relatedItem(forCardID: card.id)
        .map { model.linkProvider.link(for: $0) } ?? Route.detailsById(card.id)
      mediaNavigation?(destination)

    case .person(let card):
      if card.id.hasPrefix(MediaItemTVSections.ID.performerPrefix) {
        guard let performer = MediaItemTVSections.performer(for: card, in: model.extras.concertMusic,
                                                            sourceItemID: model.hero.mediaItem.id) else { return }
        mediaNavigation?(model.linkProvider.person(for: performer))
        return
      }
      if card.id.hasPrefix(MediaItemTVSections.ID.characterPrefix) {
        guard let voice = MediaItemTVSections.voicePerson(for: card, in: model.extras.characters,
                                                          sourceItemID: model.hero.mediaItem.id) else { return }
        mediaNavigation?(model.linkProvider.person(for: voice))
        return
      }
      guard let person = MediaItemTVSections.person(from: card,
                                                   metadata: model.hero.externalMetadata,
                                                   sourceItemID: model.hero.mediaItem.id) else { return }
      mediaNavigation?(model.linkProvider.person(for: person))

    case .info(let card):
      select(card)

    // The pills of type, year, country and genre that opened a narrowed search are gone: the
    // table under the page says what they said.
    case .chip, .feature, .hero, .masthead, .groupTitle, .placeholder, .tile, .media, .hosted:
      break
    }
  }

  /// Whether a service's card plays here, for its corner.
  private func playsHere(_ offer: WatchOffer) -> Bool {
    if WhereToWatchPreferences.onlineProviders.contains(offer.provider.id) {
      return PlaybackSources.of(offer.provider.id).playsInThisBuild
    }
    return model.resolver.playsInPiratic(offer)
  }

  /// Runs what a card plays with the spinner on that card; another card's press takes over.
  private func start(_ card: String, _ operation: @escaping @MainActor () async -> Void) {
    guard launch?.card != card else { return }
    cancelLaunch()
    let task = Task { @MainActor in
      await operation()
      if !Task.isCancelled { launch = nil }
    }
    launch = (card, task)
  }

  private func cancelLaunch() {
    launch?.task.cancel()
    launch = nil
    if kinoPubLaunching { PlaybackLauncher.shared.cancel() }
  }

  private func select(_ card: TVPageInfoCard) {
    switch card {
    case .rating(let rating):
      // kino.pub's own score is the one the viewer can add to — once: votes are one-shot.
      if rating.id == MediaItemTVSections.ID.kinoPubScore {
        model.askToVote()
      } else if let score = RatingSources.scores(for: model.hero.mediaItem, metadata: model.hero.externalMetadata)
        .first(where: { $0.id == rating.id }) {
        Task { await WatchServiceApp.open(score) }
      }

    case .reviews:
      // The reviews' own words are read on a page of their own, and this card is the way in.
      openRatingsAndReviews(.all)

    case .scoreSummary(let summary):
      openRatingsAndReviews(summary.kind == .viewers ? .viewers : .critics)

    case .review(let review):
      selectedReview = review.presentation.review

    case .company(let company):
      if let hub = MediaItemTVSections.companyHub(for: company, in: input) { mediaNavigation?(Route.hub(hub)) }

    case .fact(let fact):
      if fact.isHidden {
        revealedFacts.insert(fact.id)
      } else {
        popup = .fact(text: fact.text)
      }

    case .gallery:
      showsGallery = true

    case .spec(let spec) where spec.id == MediaItemTVSections.ID.listsSpec:
      if let page = model.titleListsPage { mediaNavigation?(Route.titleLists(page)) }

    case .spec(let spec):
      // Select reads a card in full only where there is more to read; the others are for focus.
      if spec.opensInPopup { popup = .spec(id: spec.id) }

    case .track(let track):
      // A song with a time plays from it, as YouTube's chapters (Sasha, 2026-11-29).
      if track.id.hasPrefix(MediaItemTVSections.ID.songPrefix) {
        guard let index = Int(track.id.dropFirst(MediaItemTVSections.ID.songPrefix.count)),
              let song = SetlistTrack.tracks(of: model.hero.mediaItem).first(where: { $0.id == index })
        else { break }
        song.play(in: model.hero.mediaItem) { mediaNavigation?(model.linkProvider.player(for: $0)) }
        break
      }
      if track.id == MediaItemTVSections.ID.kinoPubWatch, let entry = model.kinoPubWatchEntry {
        guard !kinoPubLaunching else { break }
        cancelLaunch()
        PlaybackLauncher.shared.nextSource = kinoPubSource
        mediaNavigation?(entry.route)
        break
      }
      if track.id == MediaItemTVSections.ID.kinoPubWatch, model.playback.kinoPubCatalogID != nil {
        if let copy = kinoPubCopy() {
          start(track.id) {
            let outcome = await copy.resolve()
            if !Task.isCancelled { copy.play(outcome) }
          }
        } else {
          SourceConnection.shared.connectKinoPub()
        }
        break
      }
      guard track.id.hasPrefix(MediaItemTVSections.ID.watchPrefix) else { break }
      let id = String(track.id.dropFirst(MediaItemTVSections.ID.watchPrefix.count))
      if ServerSourceID(id) != nil {
        start(track.id) {
          let numbers = model.hero.mediaItem.isSeriesTitle ? model.resolver.serverEpisodeToPlay(id) : nil
          let outcome = await model.resolver.serverPlay(id, season: numbers?.season, episode: numbers?.episode)
          guard !Task.isCancelled else { return }
          switch outcome {
          case .play(let video): mediaNavigation?(model.linkProvider.trailerPlayer(for: video))
          case .failed(let failure): errorHandler.setMessage(failure.text)
          }
        }
        break
      }
      // soap4.me's film or episode plays in our player, on a device allowed to (Sasha, 2026-11-30).
      if let offer = model.playback.watchOffers?.first(where: { $0.provider.id == id }), model.resolver.playsSoap4meInApp(offer) {
        // `playService` says which episode soap4.me lacks, and that it gave nothing.
        start(track.id) { await playService(offer) }
        break
      }
      guard let offer = model.tvWatchOffers?.first(where: { $0.provider.id == id }) else { break }
      if let service = model.resolver.watchSignIn(for: offer) {
        signIn = service
        break
      }
      start(track.id) {
        if WhereToWatchPreferences.onlineProviders.contains(id) || model.resolver.playsInPiratic(offer) {
          await playService(offer)
        } else if await !WatchServiceApp.open(offer, kinopoisk: model.kinopoiskPageID) {
          errorHandler.setMessage(String(format: String(localized: "WhereToWatch_AppNotOpened"), offer.provider.name))
        }
      }
    }
  }

  private func openRatingsAndReviews(_ tab: RatingsTab) {
    mediaNavigation?(model.linkProvider.ratingsAndReviews(model.ratingsPayload(tab: tab)))
  }

  // MARK: - Popup

  private var popupBinding: Binding<Bool> {
    Binding(get: { popup != nil }, set: { if !$0 { popup = nil } })
  }

  private var popupTitle: Text {
    switch popup {
    case .fact:
      return Text("MediaItem_FactsTitle")
    case .spec(let id):
      return Text(specTitle(id))
    case nil:
      return Text("")
    }
  }

  @ViewBuilder
  private var popupContent: some View {
    switch popup {
    case .fact(let text):
      Text(text)
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(Color.Piratic.text)
        .multilineTextAlignment(.leading)
    case .spec(let id):
      // The box office as a table (an experiment, `FeatureFlags.boxOfficeTable`); off is
      // the caption-over-figure list every other card's popup is.
      if id == MediaItemTVSections.boxOfficeSpecID, FeatureFlags.boxOfficeTable,
         let money = input.metadata.resolvedBoxOffice {
        BoxOfficePopupTable(money: money)
      } else if id == MediaItemTVSections.releaseSpecID {
        ReleaseDatesPopupContent(dates: ReleaseDates(releases: input.metadata.releases))
      } else if let spec = fullSpec(id) {
        SpecPopupBody(spec: spec)
      }
    case nil:
      EmptyView()
    }
  }

  /// A card with everything in it — every language, name and award, not the ones that fit.
  private func fullSpec(_ id: String) -> TVPageInfoCard.Spec? {
    var full = input
    full.showsEveryLanguage = true
    let sections = MediaItemTVSections.specifications(full) + MediaItemTVSections.creditsAsText(full)
      + MediaItemTVSections.stillsAndFacts(full) + MediaItemTVSections.advisory(full)
    for section in sections {
      for group in section.groups {
        for case .info(.spec(let spec)) in group.items where spec.id == id { return spec }
      }
    }
    return nil
  }

  private func specTitle(_ id: String) -> String {
    fullSpec(id)?.title ?? ""
  }
}

/// The sign-in of a «Где смотреть» service, the same screen as in Settings › Accounts.
struct WatchSignInForm: View {
  let service: WatchSignIn

  var body: some View {
    switch service {
    case .soap4me: SourceSignInSheet(provider: .soap4me)
    case .filmix: FilmixSignInSheet()
    }
  }
}

// MARK: - Popup bodies

/// A specification column as a list, nothing folded.
private struct SpecPopupBody: View {
  let spec: TVPageInfoCard.Spec

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(spec.rows, id: \.id) { row in
        HStack(spacing: 12) {
          switch row.leading {
          case .symbol(let name)?: Image(systemName: name).foregroundStyle(.secondary)
          case nil: EmptyView()
          }
          Text(row.text)
            .font(font(for: row.style))
            .foregroundStyle(row.style == .caption || row.style == .detail || row.style == .footnote
                             ? Color.secondary : Color.Piratic.text)
            // Words wrap in full; nothing is cut.
            .fixedSize(horizontal: false, vertical: true)
          if let secondary = row.secondary {
            Text(secondary).font(.caption).foregroundStyle(.secondary)
          }
          if let tertiary = row.tertiary {
            Text(tertiary).font(.caption2).monospacedDigit().foregroundStyle(.tertiary)
          }
          ForEach(row.badges, id: \.self) { badge in
            Text(badge)
              .font(.caption2.weight(.bold))
              .padding(.horizontal, 6)
              .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.Piratic.text, lineWidth: 1.5))
          }
        }
        .padding(.top, row.style == .footnote ? 24 : row.style == .language || row.style == .caption ? 8 : 0)
      }
    }
  }

  private func font(for style: TVPageInfoCard.Spec.Row.Style) -> Font {
    switch style {
    case .caption, .detail, .footnote: return .caption
    case .language: return .body.weight(.medium)
    default: return .body
    }
  }
}

/// «Кассовые сборы» as a table (Sasha, 2026-12-16): the label on the left, the figures in a
/// column a gutter away from it — not pushed to the popup's edge — right-aligned, tabular
/// digits, the currency sign before the number with no space («$2 535 307 073»). Budget
/// first, then what the film made against it. Where the figures came from is a smaller
/// note under the table, well apart from it.
private struct BoxOfficePopupTable: View {
  let money: BoxOffice

  private var rows: [(id: String, label: String, value: BoxOffice.Money)] {
    [("budget", "MediaItem_Budget", money.budget),
     ("world", "MediaItem_BoxOfficeWorldwide", money.worldwide),
     ("us", "MediaItem_BoxOffice", money.domestic),
     ("opening", "MediaItem_BoxOfficeOpeningUS", money.opening),
     ("russia", "MediaItem_BoxOfficeRussiaSpec", money.russia)]
      .compactMap { id, key, value in value.map { (id, key.localized, $0) } }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 120, verticalSpacing: 14) {
        ForEach(rows, id: \.id) { row in
          GridRow {
            Text(verbatim: row.label)
              .foregroundStyle(.secondary)
            Text(verbatim: MediaItemBoxOffice.signed(row.value))
              .monospacedDigit()
              .foregroundStyle(Color.Piratic.text)
              .gridColumnAlignment(.trailing)
          }
          .accessibilityElement(children: .combine)
        }
      }
      .font(.body)
      .lineLimit(1)
      if !money.sources.isEmpty {
        let names = money.sources.map(MediaItemBoxOffice.sourceName)
        // A note in a couple of lines, set well apart and smaller than the table (Sasha,
        // 2026-12-17): where the figures come from and what they are.
        Text(String(format: "MediaItem_BoxOfficeFootnote".localized,
                    ListFormatter.localizedString(byJoining: names)))
          .font(.caption2)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 48)
      }
    }
  }
}

/// Owns the hero's `@FocusState` (its synopsis) inside the hosted cell: the page's own focus
/// state lives in another SwiftUI graph. The buttons are UIKit's (`TVHeroActionRow`), and
/// the cell names the one the page opens on.
struct TVDetailHeroHost<Content: View>: View {
  @ViewBuilder var content: (FocusState<MediaItemFocusTarget?>.Binding) -> Content
  @FocusState private var focus: MediaItemFocusTarget?

  var body: some View {
    content($focus)
  }
}
#endif
