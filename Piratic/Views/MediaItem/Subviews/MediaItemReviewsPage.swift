//
//  MediaItemReviewsPage.swift
//  Piratic
//

import SwiftUI
import Charts
import PiraticUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata

#if !os(tvOS)
/// The title's scores and reviews, from the metadata already carried in the route. A source
/// that answers after the page opened joins it by itself.
struct MediaItemRatingsAndReviewsPage: View {
  private let opened: RatingsAndReviews
  /// What is drawn: the route's, then the title page's as its sources answer (`take`).
  @State private var payload: RatingsAndReviews
  /// Something newer came while the reader was down the page.
  @State private var isBehind = false
  /// Late cards are joining: they fade in where they stand. Off again once they are in, so a
  /// switch of tabs slides the cards in.
  @State private var isJoining = false
  @State private var joins = 0

  /// Opens where the card that led here says — the viewers', the critics' — or on all of it.
  @State private var tab: RatingsTab
  @State private var selectedReview: Review?
  /// Every site's reviews as one list, paging on as it is scrolled.
  @State private var feed: ReviewFeed
  /// The gauges count up and the bars grow once, when the page opens. A card brought back by
  /// the switch is drawn settled: its count-up ran inside the sliding card, and the digits and
  /// the dot flew off on their own (Sasha's iPhone, 2026-11-30).
  @State private var revealed = false
  @State private var episodeBoard: EpisodeScores.Loaded?
  @Environment(\.appContext) private var appContext
#if os(iOS) || os(visionOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
  @Environment(\.dynamicTypeSize) private var typeSize

  init(payload: RatingsAndReviews) {
    opened = payload
    _payload = State(initialValue: payload)
    _tab = State(initialValue: payload.tab)
    _feed = State(initialValue: ReviewFeed(payload: payload))
  }

  /// The title page's metadata with Kinopoisk's late page laid in: its reviews first and its
  /// total for its section. The viewers' tally counts them with the other sources' reviews,
  /// as the title page did; Kinopoisk's own summary would replace those (it read «9 отзывов»
  /// instead of 49).
  private var metadata: TitleMetadata {
    var meta = payload.metadata
    guard let late = feed.kinopoiskPart, !payload.hasKinopoiskReviews else { return meta }
    meta.reviews = late.reviews + meta.reviews
    if let total = late.reviewTotals[.kinopoisk] { meta.reviewTotals[.kinopoisk] = total }
    return meta
  }

  private var reviews: [Review] { feed.kinopoiskPart == nil ? payload.reviews : metadata.reviews }

  /// Takes what the title's sources have answered since. The new rows and cards go in above
  /// the reviews, so under a reader already down the page they wait until the top is back
  /// in view; only the reviews join at once, at the list's end.
  private func take() {
    guard let live = opened.live else { return }
    feed.update(live)
    isBehind = feed.reach.isReading
    guard !isBehind else { return }
    isJoining = true
    joins += 1
    withAnimation(.smooth) { payload = live }
  }

  /// A phone keeps one column in either orientation; the largest text needs the width.
  private var maximumColumns: Int {
#if os(iOS) || os(visionOS)
    if verticalSizeClass == .compact { return 1 }
#endif
    return typeSize.isAccessibilitySize ? 1 : 3
  }

  var body: some View {
    Group {
      if FeatureFlags.ratingsSummaryCards {
        tabbedBody
      } else {
        legacyBody
      }
    }
    .mediaReviewSheet($selectedReview, item: payload.item)
    .onChange(of: opened.live, initial: true) { take() }
    // Not part of the payload's equality.
    .onChange(of: opened.live?.episodeScores?.loadKey) { take() }
  }

  // MARK: Tabs

  private var summaries: RatingSources.Summaries {
    RatingSources.summaries(for: payload.item,
                            metadata: metadata,
                            likeCount: payload.likeCount,
                            dislikeCount: payload.dislikeCount,
                            reviewCount: feed.total(.viewers, totals: metadata.reviewTotals),
                            rowLimit: nil)
  }

  private var tabbedBody: some View {
    let summaries = summaries
    // A side with nothing to show has no tab; with one side left there is nothing to switch
    // between, so no switch (Sasha, 2026-11-29).
    let hasCritics = summaries.critics != nil || scores.contains { RatingSources.isCritic($0.logo) }
    let hasViewers = summaries.viewers != nil || !reviews.isEmpty
      || scores.contains { !RatingSources.isCritic($0.logo) }
    let both = hasCritics && hasViewers
    let shown: RatingsTab = both ? tab : (hasCritics ? .critics : .viewers)
    return ScrollView {
      // One block per side; a tab shows its own, All shows both. Switch cases come and go
      // with the tab, crossfading and sliding a little, so the change reads as a filter.
      // Where the width holds two columns the sides stand beside each other and the sources'
      // cards fill the shorter one; the reviews follow under both (Sasha, 2026-12-23).
      VStack(alignment: .leading, spacing: BlockMetrics.spacing) {
        ColumnFlow(maximumColumns: maximumColumns) {
          if shown != .critics {
            viewersBlock(summaries.viewers, beside: shown == .all)
          }
          if shown != .viewers {
            criticsBlock(summaries.critics, beside: shown == .all)
          }
        }
        reviewFeed(shown)
      }
      .padding(.horizontal, MediaItemLayout.horizontalInset)
      .padding(.vertical, MediaItemLayout.pageSpacing)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .onAppear { revealed = true }
    .task(id: joins) {
      try? await Task.sleep(for: .seconds(1))
      if !Task.isCancelled { isJoining = false }
    }
    .task(id: feed.asks) { await feed.open(with: appContext.reviewPager) }
    .task(id: payload.episodeScores?.loadKey) {
      guard let board = await payload.episodeScores?.load(from: appContext.metadataService),
            !Task.isCancelled else { return }
      episodeBoard = board
    }
    .onScrollReading(for: ReviewFeed.Reach.self) { geometry in
      ReviewFeed.Reach(geometry)
    } action: { _, reach in
      feed.reach = reach
      if isBehind, !reach.isReading { take() }
      if shown != .critics { feed.loadMore() }
    }
#if os(iOS) || os(visionOS)
    // Inline, not `platformNavigationTitle`: its own inline-large mode is the inner one and
    // wins over any set here, and with the switch in the bar the film's name dropped under it
    // as a large title (Sasha, 2026-12-23).
    .navigationTitle(Text(verbatim: payload.item.displayTitle))
    .toolbarTitleDisplayMode(.inline)
#if os(iOS)
    // Under the app's own tabs even the small title took a row of its own.
    .toolbar(removing: switchIsMenu ? .title : nil)
#endif
#else
    .platformNavigationTitle(payload.item.displayTitle)
#endif
    // The switch takes the title's place in the bar, as the episode Info popup's
    // «Сериал | Сезон | Серия» and the «Недосмотрено» filter (Sasha, 2026-11-30). The
    // title stays the page's name for the back button and the Mac's window.
    .toolbar {
      if both {
#if os(iOS)
        if switchIsMenu {
          ToolbarItem(placement: .topBarTrailing) { tabMenu }
        } else {
          ToolbarItem(placement: .principal) { tabPicker }
        }
#else
        ToolbarItem(placement: .principal) { tabPicker }
#endif
      }
    }
    .background(Color.Piratic.background.ignoresSafeArea())
  }

#if os(iOS)
  /// On a wide iPad the app's own tabs may stand in the middle of the bar (upright, or with
  /// the sidebar closed), and the switch went to a second row right under them: two rows of
  /// tabs (Sasha, 2026-12-23). There it is a button at the bar's trailing end, in the same
  /// place whether the sidebar is open or not.
  private var switchIsMenu: Bool {
    UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
  }

  private var tabMenu: some View {
    Menu {
      Picker(selection: $tab.animation(.snappy)) {
        ForEach(RatingsTab.allCases) { tab in
          Text(verbatim: tab.title).tag(tab)
        }
      } label: {
        EmptyView()
      }
      .pickerStyle(.inline)
    } label: {
      HStack(spacing: 4) {
        Text(verbatim: tab.title)
        Image(systemName: "chevron.up.chevron.down")
          .imageScale(.small)
      }
    }
  }
#endif

  /// Segmented and sized to its labels, like `InfoPopup`'s header.
  private var tabPicker: some View {
    Picker(selection: $tab.animation(.snappy)) {
      ForEach(RatingsTab.allCases) { tab in
        Text(verbatim: tab.title).tag(tab)
      }
    } label: {
      EmptyView()
    }
    .pickerStyle(.segmented)
    .labelsHidden()
    .fixedSize()
  }

  /// The card's head without its rows: here the sources are rows of their own, named and
  /// linked (`MediaItemRatingSourceRows`). The viewers' head adds how their reviews were meant:
  /// off the title page's card, here on the reviews page (Sasha, 2026-11-29).
  private func header(_ summary: ScoreSummary) -> some View {
    let tones = summary.kind == .viewers ? ReviewTally(metadata: metadata).tones : summary.tones
    return BlockCard {
      ScoreSummaryCardContent(summary: ScoreSummary(kind: summary.kind, title: summary.title,
                                                    subtitle: summary.subtitle, score: summary.score,
                                                    rows: [], tones: tones),
                              animatesIn: !revealed)
    }
  }

  private func cardTransition(_ edge: Edge) -> AnyTransition {
    // A card leaves by the transition it came in with, so both leave to their side.
    let slide = AnyTransition.opacity.combined(with: .move(edge: edge))
    return isJoining ? .joiningInPlace(removal: slide) : slide
  }

  /// The cards of one side, each on its own in the page's `ColumnFlow`. `beside`: the other
  /// side is on the page too, so this one keeps to its column.
  @ViewBuilder
  private func viewersBlock(_ summary: ScoreSummary?, beside: Bool) -> some View {
    let edge = cardTransition(.leading)
    let side: ColumnFlow.Place = beside ? .leading : .any
    if let summary {
      header(summary).transition(edge).columnFlow(side, rank: 0)
    }
    let audience = scores.filter { !RatingSources.isCritic($0.logo) }
    if !audience.isEmpty {
      MediaItemRatingSourceRows(scores: audience).transition(edge).columnFlow(side, rank: 1)
    }
    if let scores = payload.episodeScores, let episodeBoard {
      EpisodeScoresCard(payload: scores, loaded: episodeBoard).transition(edge).columnFlow(side, rank: 2)
    }
    // One card per source, in the list's order above — by turnout (Sasha, 2026-11-28).
    ForEach(sourceCards(order: audience.map(\.logo)), id: \.self) { card in
      sourceCard(card).transition(edge).columnFlow(.any, rank: 3)
    }
    if hasConsensus(.rottenTomatoesAudience) {
      consensusCard(.rottenTomatoesAudience).transition(edge).columnFlow(side, rank: 2)
    }
    // Kinopoisk's reviews and Trakt's comments are viewers' words (Sasha, 2026-11-29).
    // They sit in Trakt's own card; alone only when Trakt sent no score to make one.
    if traktScore == nil, let insights = traktInsights {
      ReviewInsightsCard(insights: insights).transition(edge).columnFlow(.any, rank: 3)
    }
  }

  // MARK: Reviews

  /// One list of every site's reviews, a card from each in turn (Sasha, 2026-12-23: sections
  /// by site were hard to read and scroll through). The switch filters it; each card carries
  /// its site's mark.
  @ViewBuilder
  private func reviewFeed(_ shown: RatingsTab) -> some View {
    let reviews = feed.reviews(shown)
    // The title page's sources may still bring some.
    let isAnswering = opened.source?.model?.isMetadataAnswering ?? false
    if reviews.isEmpty, feed.isSettled, !isAnswering, !feed.hasFailed {
      // Under the critics' scores «no reviews» would read as theirs.
      if shown != .critics { emptyNote }
    } else {
      VStack(alignment: .leading, spacing: BlockMetrics.spacing / 2) {
        if !reviews.isEmpty {
          SectionHeader("Reviews", count: CompactCountFormat.string(feed.total(shown, totals: metadata.reviewTotals)))
        }
        ReviewColumns(reviews: reviews, maximumColumns: maximumColumns) { selectedReview = $0 }
      }
      if !feed.isSettled || (reviews.isEmpty && isAnswering) || (feed.isLoading && shown != .critics) {
        ProgressView()
          .frame(maxWidth: .infinity)
          .padding(.vertical, BlockMetrics.spacing)
      } else if feed.hasFailed, shown != .critics {
        VStack(spacing: 8) {
          Text("MediaItem_ReviewsPageFailed")
            .font(TypeScale.detailBody)
            .foregroundStyle(.secondary)
          Button("Try Again") { feed.retry() }
            .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, BlockMetrics.spacing)
      }
    }
  }

  /// The sources with a card of their own on the viewers' side.
  private enum SourceCard: Hashable {
    case trakt, douban, myShows
    /// IMDb's ten bars (Sasha, 2026-12-06).
    case imdb
    /// A score with its own bars: AniList, Shikimori, Crunchyroll, film.ru.
    case bars(ExternalRating.Kind)

    var logo: MediaScoreLogo.Source {
      switch self {
      case .trakt: .trakt
      case .douban: .douban
      case .myShows: .myShows
      case .imdb: .imdb
      case .bars(.aniList): .aniList
      case .bars(.shikimori): .shikimori
      case .bars(.crunchyroll): .crunchyroll
      case .bars(.filmRu): .filmRu
      case .bars(.wetrakr): .wetrakr
      case .bars: .kinopub
      }
    }
  }

  /// The kinds whose bars get a card, and their tint.
  private static let barKinds: [ExternalRating.Kind] = [.aniList, .shikimori, .crunchyroll, .filmRu, .wetrakr]

  private func sourceCards(order: [MediaScoreLogo.Source]) -> [SourceCard] {
    var cards: [SourceCard] = []
    if traktScore != nil && hasTraktDetails {
      cards.append(.trakt)
    }
    if payload.externalRatings.contains(where: { $0.kind == .douban }) { cards.append(.douban) }
    if payload.externalRatings.contains(where: { $0.kind == .myShows }) { cards.append(.myShows) }
    if payload.imdbDistribution.count == 10, scores.contains(where: { $0.logo == .imdb && $0.value != nil }) {
      cards.append(.imdb)
    }
    for kind in Self.barKinds where payload.externalRatings.contains(where: { $0.kind == kind && $0.distribution != nil }) {
      cards.append(.bars(kind))
    }
    func rank(_ card: SourceCard) -> Int { order.firstIndex(of: card.logo) ?? order.count }
    return cards.enumerated()
      .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
      .map(\.element)
  }

  @ViewBuilder
  private func sourceCard(_ card: SourceCard) -> some View {
    switch card {
    case .trakt:
      if let trakt = traktScore {
        TraktDistributionCard(score: trakt,
                              distribution: payload.traktDistribution,
                              stats: payload.audienceStats,
                              insights: traktInsights,
                              afterCredits: payload.hasAfterCreditsScene == true,
                              duringCredits: payload.hasDuringCreditsScene == true,
                              url: pageURL(.trakt))
      }
    case .douban:
      if let douban = payload.externalRatings.first(where: { $0.kind == .douban }) {
        DoubanStatsCard(score: douban, stats: payload.doubanStats, url: pageURL(.douban))
      }
    case .myShows:
      if let myShows = payload.externalRatings.first(where: { $0.kind == .myShows }) {
        MyShowsStatsCard(score: myShows, stats: payload.myShowsStats, url: pageURL(.myShows))
      }
    case .imdb:
      if let imdb = scores.first(where: { $0.logo == .imdb && $0.value != nil }) {
        SourceBarsCard(name: "IMDb", logo: .imdb, score: imdb.display, votes: imdb.votes,
                       bars: payload.imdbDistribution, tint: .yellow, url: imdb.url)
      }
    case .bars(let kind):
      if let rating = payload.externalRatings.first(where: { $0.kind == kind }), let bars = rating.distribution {
        SourceBarsCard(rating: rating, logo: card.logo, bars: bars, url: pageURL(card.logo))
      }
    }
  }

  /// The title's page on that site: a source's card opens what its row in the list opens
  /// (Sasha, 2026-12-25).
  private func pageURL(_ logo: MediaScoreLogo.Source) -> URL? {
    scores.first { $0.logo == logo }?.url
  }

  private func hasConsensus(_ kind: ExternalRating.Kind) -> Bool {
    payload.externalRatings.first { $0.kind == kind }?.consensus != nil
  }

  /// Rotten Tomatoes' one-line verdict for its side, under that side's rows.
  @ViewBuilder
  private func consensusCard(_ kind: ExternalRating.Kind) -> some View {
    if let rating = payload.externalRatings.first(where: { $0.kind == kind }), let text = rating.consensus {
      // The same mark as its row (`RatingSources.relayed`).
      let logo: MediaScoreLogo.Source = kind == .rottenTomatoes
        ? .tomatometer(rating.value)
        : (rating.value >= 90 ? .rottenTomatoesAudienceVerified
           : rating.value >= 40 ? .rottenTomatoesAudienceUpright : .rottenTomatoesAudienceSpilled)
      ConsensusCard(title: kind == .rottenTomatoes ? "MediaItem_RTCriticsConsensus" : "MediaItem_RTAudienceSays",
                    logo: logo, text: text, url: pageURL(logo))
    }
  }

  @ViewBuilder
  private func criticsBlock(_ summary: ScoreSummary?, beside: Bool) -> some View {
    let edge = cardTransition(.trailing)
    let side: ColumnFlow.Place = beside ? .trailing : .any
    if let summary {
      header(summary).transition(edge).columnFlow(side, rank: 0)
    }
    let critics = scores.filter { RatingSources.isCritic($0.logo) }
    if !critics.isEmpty {
      MediaItemRatingSourceRows(scores: critics).transition(edge).columnFlow(side, rank: 1)
    }
    if hasConsensus(.rottenTomatoes) {
      consensusCard(.rottenTomatoes).transition(edge).columnFlow(side, rank: 2)
    }
  }

  // MARK: The combined card (Diagnostics: off)

  private var legacyBody: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: BlockMetrics.spacing) {
        // The aggregate without its chip row: on a page there is width for the
        // sources to be rows of their own, named and linked, instead of four marks
        // and four numbers with nothing saying which is which.
        MediaItemRatingsCard(mediaItem: payload.item,
                             externalMetadata: metadata,
                             likeCount: payload.likeCount,
                             dislikeCount: payload.dislikeCount,
                             reviewCount: reviewCount,
                             showsSources: false)
        if !scores.isEmpty {
          MediaItemRatingSourceRows(scores: scores)
        }
        // Trakt's side of the title: how its votes fall, what its users do with it, and
        // what its reviews praise and fault (Sasha, 2026-11-09).
        if let trakt = traktScore, hasTraktDetails {
          TraktDistributionCard(score: trakt,
                                distribution: payload.traktDistribution,
                                stats: payload.audienceStats,
                                insights: traktInsights,
                                afterCredits: payload.hasAfterCreditsScene == true,
                                duringCredits: payload.hasDuringCreditsScene == true,
                                url: pageURL(.trakt))
        }
        if let douban = payload.externalRatings.first(where: { $0.kind == .douban }) {
          DoubanStatsCard(score: douban, stats: payload.doubanStats, url: pageURL(.douban))
        }
        if let myShows = payload.externalRatings.first(where: { $0.kind == .myShows }) {
          MyShowsStatsCard(score: myShows, stats: payload.myShowsStats, url: pageURL(.myShows))
        }
        if traktScore == nil, let stats = payload.audienceStats {
          AudienceStatsCard(stats: stats,
                            afterCredits: payload.hasAfterCreditsScene == true,
                            duringCredits: payload.hasDuringCreditsScene == true)
        }
        if traktScore == nil, let insights = traktInsights {
          ReviewInsightsCard(insights: insights)
        }
        if let summary = payload.summary, !summary.isEmpty, !reviews.isEmpty {
          ReviewsSummaryCard(summary: summary, width: nil)
        }
        reviewCards
      }
      .padding(.horizontal, MediaItemLayout.horizontalInset)
      .padding(.vertical, MediaItemLayout.pageSpacing)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .platformNavigationTitle(payload.item.displayTitle)
    .background(Color.Piratic.background.ignoresSafeArea())
  }

  private var traktInsights: ReviewInsights? {
    payload.reviewInsights.flatMap { $0.isEmpty ? nil : $0 }
  }

  /// Trakt has something to say past its number, so it gets a card.
  private var hasTraktDetails: Bool {
    !payload.traktDistribution.isEmpty || payload.audienceStats != nil || traktInsights != nil
  }

  private var traktScore: ExternalRating? {
    payload.externalRatings.first { $0.kind == .trakt }
  }

  private var reviewCount: Int {
    let total = payload.summary.map(\.total) ?? 0
    return total > 0 ? total : reviews.count
  }

  private var scores: [RatingSources.Score] {
    RatingSources.scores(for: payload.item,
                         metadata: metadata,
                         likeCount: payload.likeCount,
                         dislikeCount: payload.dislikeCount)
  }

  @ViewBuilder
  private var reviewCards: some View {
    if reviews.isEmpty {
      emptyNote
    } else {
      ForEach(reviews) { review in
        ReviewCard(review: review, width: nil, height: BlockMetrics.reviewCardHeight) { selectedReview = review }
      }
    }
  }

  private var emptyNote: some View {
    BlockCard {
      Text("MediaItem_NoReviews")
        .font(TypeScale.detailBody)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

}

/// Review cards, one under another or side by side as the width allows. Lazy by a few rows
/// at a time: each run of six fills whole rows of one, two or three.
private struct ReviewColumns: View {
  let reviews: [Review]
  let maximumColumns: Int
  let action: (Review) -> Void

  private static let run = 6
  /// In one column a card is as tall as its text, up to this many lines (Sasha, 2026-12-26).
  private static let maximumLines = 8
  @ScaledMetric(relativeTo: .callout) private var rowHeight = BlockMetrics.reviewCardHeight

  var body: some View {
    LazyVStack(alignment: .leading, spacing: BlockMetrics.spacing) {
      ForEach(Array(stride(from: 0, to: reviews.count, by: Self.run)), id: \.self) { start in
        ColumnFlow(maximumColumns: maximumColumns, rowHeight: rowHeight) {
          ForEach(reviews[start..<min(start + Self.run, reviews.count)]) { review in
            ReviewCard(review: review, width: nil, maximumLines: Self.maximumLines) { action(review) }
          }
        }
      }
    }
  }
}

/// The ratings page's reviews: every site's in one list, a card from each in turn, then the
/// next pages of the sites that page (Kinopoisk, Trakt, Must, a MyShows film's comments),
/// mixed the same way. Nothing is kept once the page closes (Sasha, 2026-11-30).
@MainActor
@Observable
final class ReviewFeed {
  /// Where the reader is: into the page, and near its end. The height is part of it, so a
  /// page that did not fill the screen asks for the next.
  struct Reach: Equatable {
    var isReading = false
    var endHeight: CGFloat?

    init() {}

    init(_ geometry: ScrollGeometry) {
      isReading = geometry.contentOffset.y + geometry.contentInsets.top > 200
      // A screen before the end, so the next page is usually in before it is seen.
      let left = geometry.contentSize.height - geometry.visibleRect.maxY
      endHeight = left < geometry.containerSize.height ? geometry.contentSize.height : nil
    }
  }

  private(set) var reviews: [Review] = []
  /// Kinopoisk's first page and its counts, asked when the page opens for a title whose page
  /// did not load them (TMDB only: the id comes with the scores). The title page does not ask
  /// its sources again for them (Sasha 2026-12-20: «повтор только при переходе на карточку
  /// отзывов»).
  private(set) var kinopoiskPart: TitleMetadata?
  /// The first asks have all answered: only then is the list paged on.
  private(set) var isSettled = false
  private(set) var isLoading = false
  @ObservationIgnored var reach = Reach()

  /// What the page asks for itself. A source the title page hears from later can make more of
  /// it possible (a Kinopoisk or MyShows id, a Metacritic score), and then it is asked again.
  struct Asks: Hashable {
    let kinopoisk: ReviewPager.Feed?
    let unread: [ReviewPager.Feed]
    let critics: Bool
  }

  private var payload: RatingsAndReviews
  @ObservationIgnored private var answered: Asks?
  /// The sites whose pages the list has begun on: one that ran out does not start over.
  @ObservationIgnored private var started: Set<ReviewSourceKey> = []
  /// Pages past the first are in the list: it is only added to from then on.
  @ObservationIgnored private var hasPaged = false
  @ObservationIgnored private var pager: ReviewPager?
  /// What the sites sent when the page opened, by site.
  @ObservationIgnored private var late: [Review] = []
  @ObservationIgnored private var critics: [Review] = []
  @ObservationIgnored private var seen: Set<String> = []
  /// The next page of each site that has one.
  private var cursors: [ReviewSourceKey: Int] = [:]
  private var failed: Set<ReviewSourceKey> = []

  init(payload: RatingsAndReviews) {
    self.payload = payload
    critics = payload.criticReviews
    mix()
  }

  /// A site did not answer and there is nothing else left to page.
  var hasFailed: Bool { !failed.isEmpty && next.isEmpty }

  private var next: [ReviewSourceKey] {
    cursors.keys.filter { !failed.contains($0) }.sorted { $0.totalsKey.rawValue < $1.totalsKey.rawValue }
  }

  func reviews(_ tab: RatingsTab) -> [Review] {
    switch tab {
    case .all: reviews
    case .viewers: reviews.filter { !$0.isByCritic }
    case .critics: reviews.filter(\.isByCritic)
    }
  }

  /// How many the shown sites hold, by their own counts where they give one.
  func total(_ tab: RatingsTab, totals: [MetadataSourceID: Int]) -> Int {
    TitleMetadata.reviewCount(of: reviews(tab), totals: totals)
  }

  // MARK: Opening

  var asks: Asks {
    Asks(kinopoisk: payload.feed(for: ReviewSourceKey(id: nil)),
         unread: payload.unreadFeeds.map(\.feed),
         critics: payload.criticsIMDb != nil)
  }

  /// More of the title's sources have answered: their reviews join the list.
  func update(_ payload: RatingsAndReviews) {
    let before = self.payload
    self.payload = payload
    guard payload.reviews != before.reviews else { return }
    withAnimation(.smooth) { mix() }
    if isSettled { startPaging() }
  }

  func open(with pager: ReviewPager?) async {
    let asks = asks
    guard answered != asks else { return }
    guard let pager else {
      isSettled = true
      return
    }
    self.pager = pager
    async let kinopoisk: Void = loadKinopoisk(pager)
    async let unread: Void = loadUnread(pager)
    async let written: Void = loadCritics(pager)
    _ = await (kinopoisk, unread, written)
    guard !Task.isCancelled else { return }
    answered = asks
    startPaging()
    isSettled = true
    if reach.endHeight != nil { loadMore() }
  }

  private func startPaging() {
    for key in Set(reviews.filter { !$0.isByCritic }.map(ReviewSourceKey.init)).union(failed) {
      guard let feed = payload.feed(for: key), started.insert(key).inserted else { continue }
      cursors[key] = feed.firstCursor
    }
  }

  private func loadKinopoisk(_ pager: ReviewPager) async {
    guard kinopoiskPart == nil, !payload.hasKinopoiskReviews,
          case .kinopoisk(let filmID)? = payload.feed(for: ReviewSourceKey(id: nil)) else { return }
    let part = await pager.kinopoiskFirstPage(filmID: filmID)
    guard !part.reviews.isEmpty else { return }
    withAnimation(.smooth) {
      kinopoiskPart = part
      mix()
    }
  }

  private func loadUnread(_ pager: ReviewPager) async {
    guard late.isEmpty else { return }
    for await (key, reviews) in payload.unreadReviews(from: pager) {
      guard let reviews else {
        failed.insert(key)
        continue
      }
      failed.remove(key)
      late += reviews
      withAnimation(.smooth) { mix() }
    }
  }

  private func loadCritics(_ pager: ReviewPager) async {
    guard critics.isEmpty else { return }
    critics = await payload.criticReviews(from: pager)
    guard !critics.isEmpty else { return }
    withAnimation(.smooth) { mix() }
  }

  /// Lays the first answers out in turn. Under a reader already in the list nothing moves:
  /// what came late goes to its end.
  private func mix() {
    let kinopoisk = payload.hasKinopoiskReviews ? [] : kinopoiskPart?.reviews ?? []
    let mixed = (critics + kinopoisk + payload.reviews + late)
      .interleaved(by: ReviewSourceKey.init)
    if !reach.isReading, !hasPaged {
      reviews = []
      seen = []
    }
    append(mixed)
  }

  private func append(_ more: [Review]) {
    reviews += more.filter { seen.insert($0.id).inserted }
  }

  // MARK: Paging

  func retry() {
    failed = []
    loadMore()
  }

  func loadMore() {
    guard isSettled, !isLoading, reach.endHeight != nil || reviews.isEmpty, !next.isEmpty, let pager else { return }
    isLoading = true
    Task {
      let before = reviews.count
      // A page of nothing new (spoilers, one-liners, reviews already shown) asks the next.
      while reviews.count == before, !next.isEmpty {
        await loadPages(pager)
      }
      isLoading = false
    }
  }

  /// One page of every site that still has one.
  private func loadPages(_ pager: ReviewPager) async {
    let asked = next.compactMap { key in
      payload.feed(for: key).flatMap { feed in cursors[key].map { (key: key, feed: feed, cursor: $0) } }
    }
    let answers = await withTaskGroup(of: (ReviewSourceKey, ReviewPage?).self) { group in
      for ask in asked {
        group.addTask { (ask.key, try? await pager.page(ask.feed, cursor: ask.cursor)) }
      }
      var pages: [ReviewSourceKey: ReviewPage] = [:]
      for await (key, page) in group { pages[key] = page }
      return pages
    }
    var fresh: [Review] = []
    for ask in asked {
      guard let page = answers[ask.key] else {
        failed.insert(ask.key)
        continue
      }
      cursors[ask.key] = page.next
      fresh += page.reviews.filter { !seen.contains($0.id) }
    }
    if !fresh.isEmpty { hasPaged = true }
    append(fresh.interleaved(by: ReviewSourceKey.init))
  }
}

extension Review {
  var isByCritic: Bool { source == .criticsLive || source == .rottenTomatoes || source == .plex }
}

#Preview("Ratings and reviews page") {
  var metadata = TitleMetadata()
  metadata.reviews = [
    Review(author: "Арсений П.",
           title: "",
           body: "Фильмы философской тематики занимают отдельное место в кинематографическом пьедестале.\n\nНе каждому зрителю дано понять смысл, который художник вкладывает в нутро киноленты.",
           sentiment: "POSITIVE",
           date: "2022-02-18T21:51:09",
           postedAt: Date(timeIntervalSince1970: 1_645_217_469),
           helpfulVotes: 3,
           unhelpfulVotes: 2),
    Review(author: "Lintandil",
           title: "Аромат беды",
           body: "Высочайший пик технических достижений в кинематографе на тот момент.",
           sentiment: "NEUTRAL",
           date: "2015-02-28T12:57:52",
           postedAt: Date(timeIntervalSince1970: 1_425_124_672),
           helpfulVotes: 7,
           unhelpfulVotes: 2),
    Review(author: "Big Homie",
           title: "",
           body: "[Hunter Schafer](https://app.trakt.tv/people/hunter-schafer) carries the film.\n\nThe final scene stayed with me.",
           sentiment: "POSITIVE",
           postedAt: .now,
           helpfulVotes: 24,
           source: .trakt,
           replyCount: 1,
           authorRating: 8)
  ]
  metadata.reviewTotals = [.kinopoisk: 11]
  metadata.reviewsSummary = ReviewsSummary(total: 11, positive: 7, negative: 1, neutral: 3)
  metadata.tmdbRating = 6.3
  metadata.tmdbVotes = 1536

  return NavigationStack {
    MediaItemRatingsAndReviewsPage(
      payload: RatingsAndReviews(item: MediaItem.mock(),
                                 metadata: metadata,
                                 likeCount: 548,
                                 dislikeCount: 12)
    )
  }
}
#endif

/// The reviews on the title page, beside the viewers' and the critics' cards.
enum TitleReviewRail {
  static let limit = 10

  /// Critics whose publication has a logo first (Sasha, 2026-12-26), then the viewers; the
  /// other critics only where there is room left.
  static func reviews(critics: [Review], viewers: [Review]) -> [Review] {
    let marked = critics.filter(\.hasPublicationLogo)
    let named = critics.filter { !$0.hasPublicationLogo }
    var seen: Set<String> = []
    return Array((marked + viewers + named).filter { seen.insert($0.id).inserted }.prefix(limit))
  }
}

extension RatingsAndReviews {
  /// Where a source's reviews page on from. Nil: what came is all it gives.
  func feed(for key: ReviewSourceKey) -> ReviewPager.Feed? {
    switch key.id {
    case nil, .kinopoisk:
      let id = kinopoiskID ?? item.kinopoisk
      return id.flatMap { $0 > 0 ? .kinopoisk(filmID: $0) : nil }
    case .trakt:
      guard let imdb = item.imdb, imdb > 0 else { return nil }
      return .trakt(imdb: TMDBIDFormatter.imdbString(from: imdb), isSeries: item.isSeries)
    case .must:
      return mustID.map { .must(id: $0, isShow: mustIsShow) }
    case .myShows:
      guard myShowsIsMovie, let id = myShowsID else { return nil }
      return .myShowsMovie(id: id)
    case .shikimori:
      return shikimoriID.map { .shikimori(id: $0) }
    default:
      return nil
    }
  }

  var hasKinopoiskReviews: Bool { reviews.contains { ReviewSourceKey($0).id == nil } }

  /// The IMDb id to ask the critics' reviews by; nil: no critics' page is known.
  var criticsIMDb: String? { Self.criticsIMDb(of: item, ratings: externalRatings, linkedIMDb: linkedIMDb) }

  static func criticsIMDb(of item: MediaItem, metadata: TitleMetadata) -> String? {
    criticsIMDb(of: item, ratings: metadata.externalRatings, linkedIMDb: metadata.linkedIMDb)
  }

  private static func criticsIMDb(of item: MediaItem, ratings: [ExternalRating], linkedIMDb: String?) -> String? {
    guard ratings.contains(where: { $0.kind == .metacritic || $0.kind == .rottenTomatoes }) else { return nil }
    return item.imdb.flatMap { $0 > 0 ? TMDBIDFormatter.imdbString(from: $0) : nil } ?? linkedIMDb
  }

  /// The sources the title page counts but does not read (`unreadReviews`).
  var unreadFeeds: [(key: ReviewSourceKey, feed: ReviewPager.Feed)] {
    [ReviewSourceKey(id: .myShows), ReviewSourceKey(id: .shikimori)].compactMap { key in
      guard (reviewTotals[key.totalsKey] ?? 0) > 0, !reviews.contains(where: { ReviewSourceKey($0) == key }),
            let source = feed(for: key) else { return nil }
      return (key, source)
    }
  }

  /// The critics' reviews, for a title Metacritic or Rotten Tomatoes has a page for: the title
  /// page's when it has them already.
  func criticReviews(from pager: ReviewPager) async -> [Review] {
    guard criticReviews.isEmpty else { return criticReviews }
    guard let imdb = criticsIMDb else { return [] }
    return await pager.criticReviews(imdb: imdb, isSeries: item.isSeries, kinopubID: item.id)
  }

  /// The first reviews of the sources the title page counts but does not read: a MyShows
  /// film's comments, Shikimori's reviews. The ratings page asks when it opens; nil: the source did not
  /// answer. One with nothing readable, or switched off in Settings since, is not sent.
  func unreadReviews(from pager: ReviewPager) -> AsyncStream<(ReviewSourceKey, [Review]?)> {
    let asked = unreadFeeds
    return AsyncStream { continuation in
      let task = Task {
        for (key, source) in asked {
          do {
            let page = try await pager.page(source, cursor: source.firstCursor)
            if !page.reviews.isEmpty { continuation.yield((key, page.reviews)) }
          } catch MetadataError.notConfigured {
            continue
          } catch {
            guard !Task.isCancelled else { break }
            continuation.yield((key, nil))
          }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }
}

extension View {
  func mediaReviewSheet(_ selection: Binding<Review?>, item: MediaItem) -> some View {
    modifier(MediaReviewSheet(selection: selection, item: item))
  }
}

private struct MediaReviewSheet: ViewModifier {
  @Binding var selection: Review?
  let item: MediaItem
  @Environment(\.appContext) private var appContext

  func body(content: Content) -> some View {
#if os(tvOS)
    content.fullScreenCover(item: $selection) { review in
      reader(for: review)
        .presentationBackground(.clear)
    }
#else
    content.sheet(item: $selection) { review in
      reader(for: review)
#if os(iOS) || os(visionOS)
        .modifier(FittedReviewSheet())
#else
        .frame(idealWidth: InfoPopupMetrics.maxWidth)
        // As beside the Info panel (Sasha, 2026-12-25).
        .modifier(SheetClosesOnOutsideClick(close: { selection = nil }))
#endif
    }
#endif
  }

  private func reader(for review: Review) -> some View {
    MediaReviewReader(review: review, sourceURL: sourceURL(for: review),
                      repliesService: appContext.traktRepliesService)
      .pageColorScheme()
  }

  private func sourceURL(for review: Review) -> URL? {
#if os(tvOS)
    return nil
#else
    // A critic's whole review, on its publication's site.
    if review.isByCritic { return review.pageURL }
    if review.isFromTrakt {
      return review.sourceId.flatMap { URL(string: "https://trakt.tv/comments/\($0)") }
    }
    // MyShows' comments have no page of their own either.
    if review.source == .myShows { return nil }
    // Must's reviews have no page of their own; Kinopoisk's link is not theirs.
    if review.source == .must { return nil }
    // Nor do Yandex's; they sit on its search card.
    if review.source == .yandex { return nil }
    // soap4.me's reviews sit on the series page, which opens for subscribers only.
    if review.source == .soap4me { return nil }
    // Shikimori's reviews and comments each have their own page.
    if review.source == .shikimori { return review.pageURL }
    // Okko's reviews sit on its title page, which answers Russian addresses only.
    if review.source == .okko { return nil }
    // Kinopoisk's permalink uses a user id the proxy does not provide.
    guard let id = item.kinopoisk, id > 0 else { return nil }
    return kinopoiskPageURL(id, "reviews/")
#endif
  }
}

#if os(iOS) || os(visionOS)
/// The review sheet takes the review's height, up to the page's (Sasha, 2026-11-30).
private struct FittedReviewSheet: ViewModifier {
  @State private var height: CGFloat = 0

  func body(content: Content) -> some View {
    content
      // On iPhone the sheet is the page one either way.
      .environment(\.infoPopupReportsHeight, UIDevice.current.userInterfaceIdiom != .phone)
      .onPreferenceChange(InfoPopupContentHeightKey.self) { height = $0 }
      .presentationSizing(FittedPageSizing(contentHeight: height))
  }
}
#endif

private struct MediaReviewReader: View {
  let review: Review
  let sourceURL: URL?
  let repliesService: any TraktRepliesService

  private enum Replies {
    case loading
    case loaded([TraktCommentReply])
    case failed
  }

  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .body) private var avatarDiameter: CGFloat = 44
  @State private var replies: Replies = .loading
  @State private var attempt = 0
  /// The replies spinner waits until the sheet has settled; see `repliesContent`.
  @State private var showsSpinner = false

  private var commentID: Int? {
    guard review.isFromTrakt, review.replyCount > 0, let id = review.sourceId, id > 0 else { return nil }
    return id
  }

  var body: some View {
    let presentation = ReviewPresentation(review, locale: locale)
    // The sheet is «Отзыв»; the review's own title, stars and date head its content, as an
    // episode's Info does (Sasha, 2026-11-30).
    InfoPopupView(title: Text("MediaItem_ReviewTitle"), pageLink: pageLink(presentation)) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        ReviewReadingContent(review: presentation,
                             avatar: AnyView(CastAvatarView(name: review.author, photoURL: review.authorAvatar,
                                                            style: .circle, diameter: avatarDiameter)))
        if commentID != nil {
          Divider()
          InfoPopupSection(Text("MediaItem_ReviewReplies")) { repliesContent }
        }
      }
    }
    // One task for the sheet, including when the TV popup switches to scrolling.
    .task(id: attempt) { await loadReplies() }
    .task(id: attempt) {
      showsSpinner = false
      try? await Task.sleep(for: .milliseconds(500))
      showsSpinner = true
    }
  }

  /// The whole review on its site, a critic's on the publication's own (Sasha, 2026-12-25).
  private func pageLink(_ presentation: ReviewPresentation) -> InfoPopupPageLink? {
    sourceURL.map { url in
      InfoPopupPageLink(Text(String(format: "Collections_OpenOnSite".localized, review.publication ?? presentation.sourceName)), url: url)
    }
  }

  @ViewBuilder
  private var repliesContent: some View {
    switch replies {
    case .loading:
      // Not while the sheet opens. Sasha's Mac console logged this AppKit spinner at a
      // fractional length every frame right after a review was clicked open (SwiftUI
      // «maximum length doesn't satisfy min <= max», 2026-12-07; not reproduced here).
      // Replies that come quickly also skip a spinner's flash.
      if showsSpinner {
        ProgressView()
          .controlSize(.small)
          .accessibilityLabel(Text("Loading"))
      }
    case .loaded(let replies) where !replies.isEmpty:
      ReviewReplyList(replies: replies)
    case .loaded:
      Text("MediaItem_ReviewRepliesEmpty")
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(.secondary)
    case .failed:
      Text("MediaItem_ReviewRepliesFailed")
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(.secondary)
      Button("Try Again") { attempt += 1 }
        .buttonStyle(.bordered)
    }
  }

  private func loadReplies() async {
    guard let commentID else { return }
    replies = .loading
    do {
      let loaded = try await repliesService.replies(to: commentID)
      try Task.checkCancellation()
      replies = .loaded(loaded)
    } catch {
      if !Task.isCancelled { replies = .failed }
    }
  }
}

#Preview("Trakt review with a reply") {
  let date = Date(timeIntervalSince1970: 1_784_600_000)
  let review = Review(author: "Lintandil", title: "", body: "The last shot was worth staying for.",
                      postedAt: date, helpfulVotes: 14, sourceId: 1, source: .trakt,
                      replyCount: 1, authorRating: 6)
  let reply = TraktCommentReply(id: 2, author: "FrameByFrame", text: "That last shot stayed with me too.",
                                postedAt: date.addingTimeInterval(86_400))
  return MediaReviewReader(review: review, sourceURL: nil,
                           repliesService: TraktRepliesServiceMock(repliesByComment: [1: [reply]]))
}

// MARK: - Trakt

/// Trakt's score over how its votes fall, ten scores folded into five bars as Trakt's own
/// app draws them (1–2, 3–4 … 9–10), the tallest bar brightest.
struct TraktDistributionCard: View {
  let score: ExternalRating
  let distribution: [Int: Int]
  /// What Trakt's users did with the title, under the score as Douban's are — one card
  /// per source (Sasha, 2026-11-28).
  var stats: AudienceStats? = nil
  /// What its comments praise and fault: Trakt's words, so in Trakt's card (Sasha, 2026-12-25).
  var insights: ReviewInsights? = nil
  var afterCredits = false
  var duringCredits = false
  var url: URL? = nil

  /// Trakt's ten scores folded into five bars.
  private var buckets: [Double] {
    (0..<5).map { index in
      let low = index * 2 + 1
      return Double((distribution[low] ?? 0) + (distribution[low + 1] ?? 0))
    }
  }

  var body: some View {
    RatingDistributionCard(title: "MediaItem_TraktRatingTitle",
                           logo: .trakt,
                           url: url,
                           score: "\(Int((score.value * 10).rounded()))%",
                           votes: score.votes,
                           buckets: distribution.isEmpty ? [] : buckets,
                           tint: .purple) {
      if let stats {
        AudienceStatsTiles(stats: stats, afterCredits: afterCredits, duringCredits: duringCredits)
      }
      if let insights {
        VStack(alignment: .leading, spacing: 8) {
          Text("MediaItem_ReviewInsightsSubtitle")
            .font(TypeScale.detailBody.weight(.semibold))
            .foregroundStyle(.secondary)
          ReviewInsightsList(insights: insights)
        }
        .padding(.top, 2)
      }
    }
  }

  nonisolated static func unit(_ votes: Int) -> String {
    switch localizedPluralForm(votes) {
    case 0: "MediaItem_UnitRatingOne".localized
    case 1: "MediaItem_UnitRatingFew".localized
    default: "MediaItem_UnitRatingMany".localized
    }
  }
}

/// A source's score over its own bars, lowest score first: IMDb's, film.ru's and
/// Shikimori's ten, AniList's ten (10…100), Crunchyroll's five stars (Sasha, 2026-12-06).
struct SourceBarsCard: View {
  let name: String
  let logo: MediaScoreLogo.Source
  let score: String
  let votes: Int?
  let bars: [Int]
  let tint: Color
  let url: URL?
  var labelStep = 1
  /// What the site's users did with the title, under its bars as Trakt's are.
  var listCounts: ExternalRating.ListCounts?

  init(name: String, logo: MediaScoreLogo.Source, score: String, votes: Int?, bars: [Int], tint: Color, url: URL?) {
    self.name = name
    self.logo = logo
    self.url = url
    self.score = score
    self.votes = votes
    self.bars = bars
    self.tint = tint
  }

  init(rating: ExternalRating, logo: MediaScoreLogo.Source, bars: [Int], url: URL?) {
    self.logo = logo
    self.url = url
    switch rating.kind {
    case .aniList:
      name = "AniList"; score = "\(Int(rating.value.rounded()))%"; tint = .blue; labelStep = 10
    case .shikimori:
      // Two decimals, as its page prints it.
      name = "Shikimori"; score = String(format: "%.2f", rating.value); tint = .blue
    case .crunchyroll:
      name = "Crunchyroll"; score = String(format: "%.1f", rating.value); tint = .orange
    case .wetrakr:
      name = "WeTrakr"; score = String(format: "%.1f", rating.value); tint = .purple
    default:
      name = "Film.ru"; score = String(format: "%.1f", rating.value); tint = .red
    }
    votes = rating.votes
    self.bars = bars
    listCounts = rating.listCounts
  }

  private var counts: [(symbol: String, title: LocalizedStringKey, value: Int)] {
    guard let listCounts else { return [] }
    // AniList's own order (Sasha, 2026-12-25); Shikimori's «Отложено» stands last, as on its page.
    let list: [(String, LocalizedStringKey, Int)] = [
      ("bookmark.fill", "MediaItem_StatPlanning", listCounts.planning),
      ("play.circle.fill", "MediaItem_DoubanWatching", listCounts.watching),
      ("checkmark.circle.fill", "MediaItem_DoubanWatched", listCounts.completed),
      ("xmark.circle.fill", "MediaItem_StatDropped", listCounts.dropped),
      ("heart.fill", "MediaItem_StatFavorited", listCounts.favorites),
      ("pause.circle.fill", "MediaItem_StatOnHold", listCounts.onHold ?? 0),
    ]
    return list.filter { $0.2 > 0 }.map { (symbol: $0.0, title: $0.1, value: $0.2) }
  }

  var body: some View {
    RatingDistributionCard(title: Text(String(format: "MediaItem_SourceRatingTitle".localized, name)),
                           logo: logo,
                           url: url,
                           score: score,
                           votes: votes,
                           buckets: bars.map(Double.init),
                           tint: tint,
                           labelStep: labelStep) {
      if !counts.isEmpty {
        SourceStatsGrid(stats: counts)
      }
    }
  }
}

/// A card about one site's scores: the whole card opens the title's page there. With no page
/// to open (no id, no search) it is a plain card.
private struct SourceLinkCard<Content: View>: View {
  let url: URL?
  @ViewBuilder var content: Content

  @Environment(\.openURL) private var openURL
  @State private var isHovered = false

  var body: some View {
    if let url {
      BlockCard(.interactive { openURL(url) }) {
        content.environment(\.sourceLinkIsHovered, isHovered)
      }
#if !os(tvOS)
      .onHover { inside in
        withAnimation(.easeOut(duration: 0.15)) { isHovered = inside }
      }
#endif
      .accessibilityAddTraits(.isLink)
    } else {
      BlockCard { content }
    }
  }
}

private extension EnvironmentValues {
  @Entry var sourceLinkIsHovered: Bool = false
}

/// The heading of a site's card: its mark, what the card is, and the arrow of a card that
/// opens the site. The arrow shows as on «Где смотреть»: under the pointer, with the
/// keyboard's focus, or held down.
private struct SourceCardHeading: View {
  let title: Text
  let logo: MediaScoreLogo.Source
  let isLink: Bool

  @ScaledMetric(relativeTo: .body) private var markHeight: CGFloat = 18
  @Environment(\.sourceLinkIsHovered) private var isHovered

  var body: some View {
    HStack(spacing: 8) {
      MediaScoreLogo(logo, height: markHeight, style: .compact)
        .accessibilityHidden(true)
      title
        .foregroundStyle(.secondary)
      if isLink {
        Spacer(minLength: 0)
        CardPressReader { pressed in
          CardFocusReader { focused in
            Image(systemName: "arrow.up.right")
              .font(TypeScale.rowChevron)
              .foregroundStyle(.secondary)
              .opacity(isHovered || focused || pressed ? 0.7 : 0)
          }
        }
        .accessibilityHidden(true)
      }
    }
    .font(TypeScale.detailBody.weight(.semibold))
  }
}

/// Rotten Tomatoes' Critics Consensus / Audience Says: its mark, the heading, the line.
struct ConsensusCard: View {
  let title: LocalizedStringKey
  let logo: MediaScoreLogo.Source
  let text: String
  var url: URL? = nil

  var body: some View {
    SourceLinkCard(url: url) {
      VStack(alignment: .leading, spacing: 8) {
        SourceCardHeading(title: Text(title), logo: logo, isLink: url != nil)
        Text(verbatim: text)
          .font(TypeScale.detailBody)
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}

/// A source's score beside its bars, lowest score first: Trakt's folded ten and Douban's
/// own five, IMDb's and film.ru's ten, AniList's 10…100.
struct RatingDistributionCard<Footer: View>: View {
  let title: Text
  let logo: MediaScoreLogo.Source
  var url: URL? = nil
  let score: String
  let votes: Int?
  /// Votes or shares per bar, lowest score first; only their proportions matter.
  let buckets: [Double]
  /// The score out of five, drawn as stars where the bars stand: for a site that publishes
  /// no breakdown of its votes.
  var stars: Double? = nil
  let tint: Color
  /// What one bar is worth on the source's own scale: AniList's ten bars read 10…100.
  var labelStep: Int = 1
  @ViewBuilder var footer: Footer

  @Environment(\.dynamicTypeSize) var dynamicTypeSize

  var body: some View {
    // Accessibility sizes put the bars under the score: beside it they would keep no width.
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
      : AnyLayout(HStackLayout(alignment: stars == nil ? .bottom : .center, spacing: 24))
    SourceLinkCard(url: url) {
      VStack(alignment: .leading, spacing: 12) {
        SourceCardHeading(title: title, logo: logo, isLink: url != nil)
        layout {
          VStack(alignment: .leading, spacing: 4) {
            ScoreLineNumber(text: score, scale: logo.unusualScale)
              .font(.system(.largeTitle, design: .rounded, weight: .semibold))
              .foregroundStyle(Color.Piratic.text)
            if let votes, votes > 0 {
              Text(verbatim: "\(votes.formatted(.number.grouping(.automatic))) \(TraktDistributionCard.unit(votes))")
                .font(TypeScale.detailBody)
                .foregroundStyle(.secondary)
            }
          }
          .fixedSize()
          if !buckets.isEmpty {
            RatingBarsChart(buckets: buckets, tint: tint, labelStep: labelStep,
                            alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
              // Past this «100» under a phone's narrow last bar is wider than the card's margin and is cut.
              .dynamicTypeSize(...DynamicTypeSize.accessibility2)
          } else if let stars {
            FiveStars(value: stars, tint: tint)
              .frame(maxWidth: .infinity, alignment: dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
          }
        }
        footer
      }
    }
  }
}

/// Five stars filled to the score, the last one in part: MyShows' own look (Sasha, 2026-12-25).
/// The number is beside them, so VoiceOver skips them.
private struct FiveStars: View {
  let value: Double
  let tint: Color

  @ScaledMetric(relativeTo: .title) private var side: CGFloat = 30

  var body: some View {
    HStack(spacing: 6) {
      ForEach(0..<5, id: \.self) { index in
        star.foregroundStyle(Color.primary.opacity(0.08))
          .overlay {
            star.foregroundStyle(tint.opacity(0.9))
              .mask {
                Rectangle().scaleEffect(x: min(max(value - Double(index), 0), 1), anchor: .leading)
              }
          }
          // Narrower beside a long count on a small phone, never cut.
          .frame(maxWidth: side)
      }
    }
    .accessibilityHidden(true)
  }

  private var star: some View {
    Image(systemName: "star.fill").resizable().scaledToFit()
  }
}

/// The bars as a Swift Chart: each score over a full-height track, the tallest brightest.
/// The score axis is Charts' own, so when ten labels don't fit it drops the ones that
/// collide and keeps the first and the last — 1 · 3 · 5 · 7 · 10 — never wraps «10».
private struct RatingBarsChart: View {
  let buckets: [Double]
  let tint: Color
  let labelStep: Int
  /// The side of the card the bars stand at: its trailing edge beside the score, so the last
  /// bars of all the cards line up (Sasha, 2026-12-25), the leading one under it.
  let alignment: HorizontalAlignment

  /// Bar width as a share of its slot: Douban's five read as before, IMDb's ten get the
  /// tighter gaps they need on a phone.
  nonisolated private static let barShare = 0.76
  /// Plot height, and the stub a bar with any votes keeps so it never vanishes.
  /// Half of what it was: no taller than the score beside it (Sasha, 2026-12-25).
  private static let plotHeight: CGFloat = 36
  private static let stubHeight: CGFloat = 4
  /// The least gap between two score labels, growing with the text so «1» and «2» never read as «12».
  @ScaledMetric(relativeTo: .body) private var labelGap: CGFloat = 5
  /// Room past the end bars for a label wider than its bar. Charts drops a label that leaves
  /// the chart, so AniList's «100» was missing on a phone and IMDb's «10» at the largest text.
  @ScaledMetric(relativeTo: .body) private var labelOverhang: CGFloat = 12

  /// One bar, worked out before the chart so its marks stay simple to type-check.
  private struct Bar: Identifiable {
    let id: Int
    let track: Double
    let value: Double
    let isPeak: Bool
    let label: String
    let share: String
  }

  private var bars: [Bar] {
    let peak = max(buckets.max() ?? 0, .leastNonzeroMagnitude)
    let total = max(buckets.reduce(0, +), 1)
    let stub = peak * Double(Self.stubHeight / Self.plotHeight)
    return buckets.enumerated().map { index, value in
      let percent = Int((value / total * 100).rounded())
      return Bar(id: index, track: peak,
                 value: value > 0 ? max(value, stub) : 0, isPeak: value == peak,
                 label: "\((index + 1) * labelStep)", share: "\(percent)%")
    }
  }

  var body: some View {
    let peak = max(buckets.max() ?? 0, .leastNonzeroMagnitude)
    Chart(bars) { bar in
      trackMark(bar)
      valueMark(bar)
    }
    .chartXScale(range: .plotDimension(padding: labelOverhang))
    .chartYScale(domain: 0...peak)
    .chartYAxis(.hidden)
    .chartXAxis {
      AxisMarks(values: bars.map(\.label)) { value in
        scoreLabel(value)
      }
    }
    .chartPlotStyle { $0.frame(height: Self.plotHeight) }
    // The overhang lies over the card's own margins: the bars keep the width given.
    .padding(.horizontal, -labelOverhang)
    // Five bars as wide as they were (56 pt each, 10 pt apart), not stretched across an iPad.
    .frame(maxWidth: CGFloat(buckets.count) * 66)
    // Half the gap beside the end bar is the plot's own: out of the way, so the bar itself
    // meets the card's edge whether there are five or ten of them.
    .visualEffect { [count = buckets.count, alignment] content, proxy in
      let gap = proxy.size.width / CGFloat(max(count, 1)) * (1 - Self.barShare) / 2
      return content.offset(x: alignment == .trailing ? gap : -gap)
    }
    .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .center))
  }

  /// The ends keep their labels first; the rest fill in where they fit.
  private func scoreLabel(_ value: AxisValue) -> some AxisMark {
    let isEnd = value.index == 0 || value.index == value.count - 1
    let label = value.as(String.self) ?? ""
    // A categorical axis centres each label under its bar; a numeric one set them off to the
    // right, and «10» ran past the plot and was dropped.
    return AxisValueLabel(collisionResolution: .greedy(priority: isEnd ? 1 : 0, minimumSpacing: labelGap)) {
      Text(verbatim: label)
        .font(TypeScale.detailBody)
        .foregroundStyle(.secondary)
    }
  }

  private func trackMark(_ bar: Bar) -> some ChartContent {
    BarMark(x: .value("Score", bar.label), yStart: .value("Share", 0.0),
            yEnd: .value("Share", bar.track), width: .ratio(Self.barShare))
      .foregroundStyle(Color.primary.opacity(0.08))
      .cornerRadius(6, style: .continuous)
      .accessibilityHidden(true)
  }

  private func valueMark(_ bar: Bar) -> some ChartContent {
    BarMark(x: .value("Score", bar.label), yStart: .value("Share", 0.0),
            yEnd: .value("Share", bar.value), width: .ratio(Self.barShare))
      .foregroundStyle(tint.opacity(bar.isPeak ? 0.9 : 0.55))
      .cornerRadius(6, style: .continuous)
      .accessibilityLabel(Text(verbatim: bar.label))
      .accessibilityValue(Text(verbatim: bar.share))
  }
}

extension RatingDistributionCard {
  init(title: LocalizedStringKey, logo: MediaScoreLogo.Source, url: URL?, score: String, votes: Int?,
       buckets: [Double], stars: Double? = nil, tint: Color, @ViewBuilder footer: () -> Footer) {
    self.init(title: Text(title), logo: logo, url: url, score: score, votes: votes, buckets: buckets,
              stars: stars, tint: tint, footer: footer)
  }
}

/// What a site's users did with the title: each count under its name, its filled mark on the
/// number's own line (Sasha, 2026-12-25: a line of its own made the card tall).
private struct SourceStatsGrid: View {
  let stats: [(symbol: String, title: LocalizedStringKey, value: Int)]

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .leading)],
              alignment: .leading, spacing: 12) {
      ForEach(stats, id: \.symbol) { stat in
        VStack(alignment: .leading, spacing: 4) {
          Text(stat.title)
            .foregroundStyle(.secondary)
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: stat.symbol)
              .foregroundStyle(.secondary)
              .accessibilityHidden(true)
            Text(verbatim: CompactCountFormat.string(stat.value))
              .fontWeight(.semibold)
              .foregroundStyle(Color.Piratic.text)
          }
        }
        .font(TypeScale.detailBody)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
      }
    }
  }
}

/// MyShows' side of a series: its five-star score and how many people follow it. MyShows
/// publishes no breakdown of its votes, so its stars stand where the others have bars.
struct MyShowsStatsCard: View {
  let score: ExternalRating
  let stats: MyShowsStats?
  var url: URL? = nil

  private var counts: [(symbol: String, title: LocalizedStringKey, value: Int)] {
    guard let stats else { return [] }
    let list: [(String, LocalizedStringKey, Int)] = [
      // Not `watchingTotal`: it is the same ~1M on every show — MyShows' own user count,
      // not the title's (Sasha, 2026-11-28).
      ("play.circle.fill", "MediaItem_MyShowsWatching", stats.watching),
      // A film counts who has watched it, as its MyShows page does (Sasha, 2026-11-30).
      ("checkmark.circle.fill", "MediaItem_DoubanWatched", stats.watched),
    ]
    return list.filter { $0.2 > 0 }.map { (symbol: $0.0, title: $0.1, value: $0.2) }
  }

  var body: some View {
    RatingDistributionCard(title: "MediaItem_MyShowsRatingTitle",
                           logo: .myShows,
                           url: url,
                           score: String(format: "%.1f", score.value),
                           votes: score.votes,
                           buckets: [],
                           stars: score.value,
                           tint: .red) {
      if !counts.isEmpty {
        SourceStatsGrid(stats: counts)
      }
    }
  }
}

/// Douban: its score over five stars, what its users did with the title, and where it
/// ranks in its genres — "better than 99% of crime films". Numbers and English only
/// reach the app; the genre names are ours (Sasha, 2026-11-09).
struct DoubanStatsCard: View {
  let score: ExternalRating
  let stats: DoubanStats?
  var url: URL? = nil

  private var counts: [(symbol: String, title: LocalizedStringKey, value: Int)] {
    guard let stats else { return [] }
    let list: [(String, LocalizedStringKey, Int?)] = [
      ("checkmark.circle.fill", "MediaItem_DoubanWatched", stats.watched),
      ("bookmark.fill", "MediaItem_StatPlanning", stats.wantToWatch),
      ("play.circle.fill", "MediaItem_DoubanWatching", stats.watching),
    ]
    return list.compactMap { entry in
      guard let value = entry.2, value > 0 else { return nil }
      return (symbol: entry.0, title: entry.1, value: value)
    }
  }

  var body: some View {
    RatingDistributionCard(title: "MediaItem_DoubanRatingTitle",
                           logo: .douban,
                           url: url,
                           score: String(format: "%.1f", score.value),
                           votes: score.votes,
                           buckets: stats?.shares ?? [],
                           tint: .green) {
      if !counts.isEmpty {
        SourceStatsGrid(stats: counts)
      }
      ForEach(stats?.ranks ?? [], id: \.genre) { rank in
        if let line = Self.rankLine(rank, isSeries: stats?.isSeries == true) {
          Label(line, systemImage: "trophy")
            .font(TypeScale.detailBody)
            .foregroundStyle(Color.Piratic.text)
        }
      }
    }
  }

  /// «Лучше 99% фильмов жанра «криминал»». A genre we have no name for is left out.
  static func rankLine(_ rank: DoubanStats.Rank, isSeries: Bool) -> String? {
    let key = "MediaItem_DoubanGenre_\(rank.genre)"
    let genre = key.localized
    guard genre != key else { return nil }
    let percent = rank.betterThan.formatted(.percent.precision(.fractionLength(0)))
    let format = (isSeries ? "MediaItem_DoubanRankSeries" : "MediaItem_DoubanRankFilm").localized
    return String(format: format, percent, genre)
  }
}

/// What Trakt's users did with the title: played it, watched it, listed it, loved it.
/// And whether there is something after the credits, which Trakt's users mark. On its own
/// card only when Trakt sent no score; otherwise under the score (`TraktDistributionCard`).
struct AudienceStatsCard: View {
  let stats: AudienceStats
  var afterCredits = false
  var duringCredits = false

  var body: some View {
    BlockCard {
      VStack(alignment: .leading, spacing: 12) {
        Text("MediaItem_TraktStatsTitle")
          .font(TypeScale.detailBody.weight(.semibold))
          .foregroundStyle(.secondary)
        AudienceStatsTiles(stats: stats, afterCredits: afterCredits, duringCredits: duringCredits)
      }
    }
  }
}

/// Trakt's counts as tiles, and the credits scene line.
struct AudienceStatsTiles: View {
  let stats: AudienceStats
  var afterCredits = false
  var duringCredits = false

  private var tiles: [(symbol: String, title: LocalizedStringKey, value: Int)] {
    var list: [(String, LocalizedStringKey, Int)] = [
      ("play.fill", "MediaItem_StatPlays", stats.plays),
      ("person.2.fill", "MediaItem_StatWatchers", stats.watchers),
      ("list.bullet", "MediaItem_StatLists", stats.lists),
    ]
    if let favorited = stats.favorited { list.append(("heart.fill", "MediaItem_StatFavorited", favorited)) }
    // Not `recommended`: Trakt itself shows no such count, and it repeats `favorited`
    // (Sasha, 2026-12-25).
    return list.filter { $0.2 > 0 }.map { (symbol: $0.0, title: $0.1, value: $0.2) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      SourceStatsGrid(stats: tiles)
      if afterCredits || duringCredits {
        Label(afterCredits ? LocalizedStringKey("MediaItem_AfterCreditsScene")
                           : LocalizedStringKey("MediaItem_DuringCreditsScene"),
              systemImage: "sparkles")
          .font(TypeScale.detailBody)
          .foregroundStyle(Color.Piratic.text)
      }
    }
  }
}

/// What a title's reviews praise and fault, on a card of its own: Trakt sent no score, so
/// there is no Trakt card to hold it, nor a page to open.
struct ReviewInsightsCard: View {
  let insights: ReviewInsights

  var body: some View {
    BlockCard {
      VStack(alignment: .leading, spacing: 14) {
        // Where it comes from is the title, Trakt's mark first: no footnote under the list
        // (Sasha, 2026-11-30).
        SourceCardHeading(title: Text("MediaItem_ReviewInsightsTitle"), logo: .trakt, isLink: false)
        ReviewInsightsList(insights: insights)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

/// What Trakt's comments praise (+) and fault (−), one list: the marks say which is which
/// (Sasha, 2026-12-25), and VoiceOver hears it in words. Its phrases are English; they are
/// shown as written.
private struct ReviewInsightsList: View {
  let insights: ReviewInsights

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(insights.good, id: \.self) { point in
        row(point, symbol: "plus.circle.fill", tint: .green, meaning: "MediaItem_ReviewInsightsGood")
      }
      ForEach(insights.bad, id: \.self) { point in
        row(point, symbol: "minus.circle.fill", tint: .red, meaning: "MediaItem_ReviewInsightsBad")
      }
    }
  }

  private func row(_ point: String, symbol: String, tint: Color, meaning: LocalizedStringKey) -> some View {
    Label {
      Text(verbatim: point)
        .foregroundStyle(Color.Piratic.text)
        .fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: symbol)
        .foregroundStyle(tint)
        .accessibilityLabel(Text(meaning))
    }
    .font(TypeScale.detailBody)
  }
}
