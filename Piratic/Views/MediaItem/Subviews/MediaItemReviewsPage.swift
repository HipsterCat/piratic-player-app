//
//  MediaItemReviewsPage.swift
//  Piratic
//

import SwiftUI
import Charts
import PiraticUI
import KinoPubBackend
import PiraticMetadata

#if !os(tvOS)
/// The title's scores and reviews, from the metadata already carried in the route.
struct MediaItemRatingsAndReviewsPage: View {
  let payload: RatingsAndReviews

  /// Opens where the card that led here says — the viewers', the critics' — or on all of it.
  @State private var tab: RatingsTab
  @State private var selectedReview: Review?
  /// The gauges count up and the bars grow once, when the page opens. A card brought back by
  /// the switch is drawn settled: its count-up ran inside the sliding card, and the digits and
  /// the dot flew off on their own (Sasha's iPhone, 2026-11-30).
  @State private var revealed = false
  @Environment(\.appContext) private var appContext
  /// Kinopoisk's first page and its counts, asked when this page opens for a title whose page
  /// did not load them (TMDB only: the id comes with the scores). The title page does not ask
  /// its sources again for them (Sasha 2026-12-20: «повтор только при переходе на карточку
  /// отзывов»).
  @State private var kinopoiskPart: TitleMetadata?
  /// First reviews of the sources the title page only counts: a MyShows film's comments.
  @State private var lateReviews: [ReviewSourceKey: [Review]] = [:]
  /// Those of them that did not answer, each with a way to ask again.
  @State private var unansweredSources: [ReviewSourceKey] = []
  @State private var lateAttempt = 0
  /// What the critics wrote (Sasha, 2026-12-23), asked when this page opens.
  @State private var criticReviews: [Review] = []
#if os(iOS) || os(visionOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
  @Environment(\.dynamicTypeSize) private var typeSize

  init(payload: RatingsAndReviews) {
    self.payload = payload
    _tab = State(initialValue: payload.tab)
  }

  /// The title page's metadata with Kinopoisk's late page laid in: its reviews first and its
  /// total for its section. The viewers' tally counts them with the other sources' reviews,
  /// as the title page did; Kinopoisk's own summary would replace those (it read «9 отзывов»
  /// instead of 49).
  private var metadata: TitleMetadata {
    var meta = payload.metadata
    guard let late = kinopoiskPart else { return meta }
    meta.reviews = late.reviews + meta.reviews
    if let total = late.reviewTotals[.kinopoisk] { meta.reviewTotals[.kinopoisk] = total }
    return meta
  }

  private var reviews: [Review] { kinopoiskPart == nil ? payload.reviews : metadata.reviews }

  private func loadKinopoiskReviews() async {
    guard kinopoiskPart == nil, !payload.reviews.contains(where: { ReviewSourceKey($0).id == nil }),
          case .kinopoisk(let filmID)? = payload.feed(for: ReviewSourceKey(id: nil)),
          let pager = appContext.reviewPager else { return }
    let part = await pager.kinopoiskFirstPage(filmID: filmID)
    guard !part.reviews.isEmpty else { return }
    withAnimation(.smooth) { kinopoiskPart = part }
  }

  private func loadUnreadReviews() async {
    guard lateReviews.isEmpty, let pager = appContext.reviewPager else { return }
    for await (key, reviews) in payload.unreadReviews(from: pager) {
      withAnimation(.smooth) {
        unansweredSources.removeAll { $0 == key }
        if let reviews {
          lateReviews[key] = reviews
        } else {
          unansweredSources.append(key)
        }
      }
    }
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
  }

  // MARK: Tabs

  private var summaries: RatingSources.Summaries {
    RatingSources.summaries(for: payload.item,
                            metadata: metadata,
                            likeCount: payload.likeCount,
                            dislikeCount: payload.dislikeCount,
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
      ColumnFlow(maximumColumns: maximumColumns) {
        if shown != .critics {
          viewersBlock(summaries.viewers, beside: shown == .all)
        }
        if shown != .viewers {
          criticsBlock(summaries.critics, beside: shown == .all)
        }
      }
      .padding(.horizontal, MediaItemLayout.horizontalInset)
      .padding(.vertical, MediaItemLayout.pageSpacing)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .onAppear { revealed = true }
    .task { await loadKinopoiskReviews() }
    .task(id: lateAttempt) { await loadUnreadReviews() }
    .task {
      guard criticReviews.isEmpty, let pager = appContext.reviewPager else { return }
      let found = await payload.criticReviews(from: pager)
      withAnimation(.smooth) { criticReviews = found }
    }
#if os(iOS) || os(visionOS)
    // Inline, not `platformNavigationTitle`: its own inline-large mode is the inner one and
    // wins over any set here, and with the switch in the bar the film's name dropped under it
    // as a large title (Sasha, 2026-12-23).
    .navigationTitle(Text(verbatim: payload.item.displayTitle))
    .toolbarTitleDisplayMode(.inline)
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

  /// The cards of one side, each on its own in the page's `ColumnFlow`. `beside`: the other
  /// side is on the page too, so this one keeps to its column.
  @ViewBuilder
  private func viewersBlock(_ summary: ScoreSummary?, beside: Bool) -> some View {
    let edge = AnyTransition.opacity.combined(with: .move(edge: .leading))
    let side: ColumnFlow.Place = beside ? .leading : .any
    if let summary {
      header(summary).transition(edge).columnFlow(side, rank: 0)
    }
    let audience = scores.filter { !RatingSources.isCritic($0.logo) }
    if !audience.isEmpty {
      MediaItemRatingSourceRows(scores: audience).transition(edge).columnFlow(side, rank: 1)
    }
    // One card per source, in the list's order above — by turnout (Sasha, 2026-11-28).
    ForEach(sourceCards(order: audience.map(\.logo)), id: \.self) { card in
      sourceCard(card).transition(edge).columnFlow(.any, rank: 3)
    }
    if hasConsensus(.rottenTomatoesAudience) {
      consensusCard(.rottenTomatoesAudience).transition(edge).columnFlow(side, rank: 2)
    }
    // Kinopoisk's reviews and Trakt's comments are viewers' words (Sasha, 2026-11-29).
    if let insights = payload.reviewInsights, !insights.isEmpty {
      ReviewInsightsCard(insights: insights).transition(edge).columnFlow(.any, rank: 3)
    }
    if reviewGroups.isEmpty {
      // Under the critics' reviews «no reviews» would be untrue.
      if criticReviews.isEmpty, unansweredSources.isEmpty {
        emptyNote.transition(edge).columnFlow(.span, rank: 5)
      }
    } else {
      ForEach(reviewGroups) { group in
        reviewSection(group).transition(edge).columnFlow(.span, rank: 5)
      }
    }
    ForEach(unansweredSources, id: \.self) { key in
      unansweredSection(key).transition(edge).columnFlow(.span, rank: 5)
    }
  }

  // MARK: Reviews by source

  /// The first few of each source's reviews under its own header: the source, how many it
  /// holds, a chevron to all of them (Sasha, 2026-11-30).
  private static var previewLimit: Int {
#if os(iOS)
    // Whole rows of two and of three.
    UIDevice.current.userInterfaceIdiom == .phone ? 5 : 6
#else
    6
#endif
  }

  /// Sources in the order their reviews come (Kinopoisk, then the appended ones).
  private struct ReviewGroup: Identifiable {
    let key: ReviewSourceKey
    let reviews: [Review]
    var id: ReviewSourceKey { key }
  }

  private var reviewGroups: [ReviewGroup] {
    var groups = Self.groups(of: reviews)
    // A source the title page only counted joins once its reviews are here: a header with
    // nothing under it read as the next block's title (Sasha, 2026-12-23).
    for (key, late) in lateReviews where !late.isEmpty && !groups.contains(where: { $0.key == key }) {
      groups.append(ReviewGroup(key: key, reviews: late))
    }
    return groups
  }

  private static func groups(of reviews: [Review]) -> [ReviewGroup] {
    var order: [ReviewSourceKey] = []
    var groups: [ReviewSourceKey: [Review]] = [:]
    for review in reviews {
      let key = ReviewSourceKey(review)
      if groups[key] == nil { order.append(key) }
      groups[key, default: []].append(review)
    }
    return order.map { ReviewGroup(key: $0, reviews: groups[$0] ?? []) }
  }

  private func reviewSection(_ group: ReviewGroup) -> some View {
    let destination = sourceReviews(group.key, reviews: group.reviews)
    return VStack(alignment: .leading, spacing: BlockMetrics.spacing / 2) {
      ReviewSourceHeader(source: group.key, total: destination.total ?? group.reviews.count,
                         destination: Route.sourceReviews(destination))
      ReviewColumns(reviews: Array(group.reviews.prefix(Self.previewLimit)),
                    maximumColumns: maximumColumns) { selectedReview = $0 }
    }
  }

  /// A source that counts reviews but did not send them: its header leads to its own page.
  private func unansweredSection(_ key: ReviewSourceKey) -> some View {
    let destination = sourceReviews(key, reviews: [])
    return VStack(alignment: .leading, spacing: BlockMetrics.spacing / 2) {
      ReviewSourceHeader(source: key, total: destination.total, destination: Route.sourceReviews(destination))
      Text("MediaItem_ReviewsPageFailed")
        .font(TypeScale.detailBody)
        .foregroundStyle(.secondary)
      Button("Try Again") { lateAttempt += 1 }
        .buttonStyle(.bordered)
    }
  }

  private func sourceReviews(_ key: ReviewSourceKey, reviews: [Review]) -> SourceReviews {
    let feed = payload.feed(for: key)
    // A source that does not page has given everything it will: its count is what came.
    let total = metadata.reviewTotals[key.totalsKey] ?? (feed == nil ? reviews.count : nil)
    return SourceReviews(item: payload.item, source: key, reviews: reviews, total: total, feed: feed)
  }

  /// The sources with a card of their own on the viewers' side.
  private enum SourceCard: Hashable {
    case trakt, douban, myShows
    /// IMDb's ten bars (Sasha, 2026-12-06).
    case imdb
    /// A score with its own bars: AniList, Crunchyroll, film.ru.
    case bars(ExternalRating.Kind)

    var logo: MediaScoreLogo.Source {
      switch self {
      case .trakt: .trakt
      case .douban: .douban
      case .myShows: .myShows
      case .imdb: .imdb
      case .bars(.aniList): .aniList
      case .bars(.crunchyroll): .crunchyroll
      case .bars(.filmRu): .filmRu
      case .bars(.wetrakr): .wetrakr
      case .bars: .kinopub
      }
    }
  }

  /// The kinds whose bars get a card, and their tint.
  private static let barKinds: [ExternalRating.Kind] = [.aniList, .crunchyroll, .filmRu, .wetrakr]

  private func sourceCards(order: [MediaScoreLogo.Source]) -> [SourceCard] {
    var cards: [SourceCard] = []
    if traktScore != nil && (!payload.traktDistribution.isEmpty || payload.audienceStats != nil) {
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
                              afterCredits: payload.hasAfterCreditsScene == true,
                              duringCredits: payload.hasDuringCreditsScene == true)
      }
    case .douban:
      if let douban = payload.externalRatings.first(where: { $0.kind == .douban }) {
        DoubanStatsCard(score: douban, stats: payload.doubanStats)
      }
    case .myShows:
      if let myShows = payload.externalRatings.first(where: { $0.kind == .myShows }) {
        MyShowsStatsCard(score: myShows, stats: payload.myShowsStats)
      }
    case .imdb:
      if let imdb = scores.first(where: { $0.logo == .imdb && $0.value != nil }) {
        SourceBarsCard(name: "IMDb", score: imdb.display, votes: imdb.votes,
                       bars: payload.imdbDistribution, tint: .yellow)
      }
    case .bars(let kind):
      if let rating = payload.externalRatings.first(where: { $0.kind == kind }), let bars = rating.distribution {
        SourceBarsCard(rating: rating, bars: bars)
      }
    }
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
        ? (rating.value >= 90 ? .rottenTomatoesCertified : rating.value >= 40 ? .rottenTomatoesFresh : .rottenTomatoesRotten)
        : (rating.value >= 90 ? .rottenTomatoesAudienceVerified
           : rating.value >= 40 ? .rottenTomatoesAudienceUpright : .rottenTomatoesAudienceSpilled)
      ConsensusCard(title: kind == .rottenTomatoes ? "MediaItem_RTCriticsConsensus" : "MediaItem_RTAudienceSays",
                    logo: logo, text: text)
    }
  }

  @ViewBuilder
  private func criticsBlock(_ summary: ScoreSummary?, beside: Bool) -> some View {
    let edge = AnyTransition.opacity.combined(with: .move(edge: .trailing))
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
    ForEach(Self.groups(of: criticReviews)) { group in
      reviewSection(group)
        .transition(edge).columnFlow(.span, rank: 4)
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
        if let trakt = traktScore, !payload.traktDistribution.isEmpty || payload.audienceStats != nil {
          TraktDistributionCard(score: trakt,
                                distribution: payload.traktDistribution,
                                stats: payload.audienceStats,
                                afterCredits: payload.hasAfterCreditsScene == true,
                                duringCredits: payload.hasDuringCreditsScene == true)
        }
        if let douban = payload.externalRatings.first(where: { $0.kind == .douban }) {
          DoubanStatsCard(score: douban, stats: payload.doubanStats)
        }
        if let myShows = payload.externalRatings.first(where: { $0.kind == .myShows }) {
          MyShowsStatsCard(score: myShows, stats: payload.myShowsStats)
        }
        if traktScore == nil, let stats = payload.audienceStats {
          AudienceStatsCard(stats: stats,
                            afterCredits: payload.hasAfterCreditsScene == true,
                            duringCredits: payload.hasDuringCreditsScene == true)
        }
        if let insights = payload.reviewInsights, !insights.isEmpty {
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
        ReviewCard(review: review, width: nil, height: BlockMetrics.textCardHeight) { selectedReview = review }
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

extension ReviewSourceKey {
  var logo: MediaScoreLogo.Source {
    switch id {
    case .trakt: .trakt
    case .myShows: .myShows
    case .must: .must
    case .yandex: .yandex
    case .soap4me: .soap4me
    case .okko: .okko
    case .criticsLive: .metacritic
    // The site's own mark, whatever this title's verdict.
    case .rottenTomatoes: .rottenTomatoesFresh
    default: .kinopoisk
    }
  }
}

/// A source's mark, its name, how many reviews it holds and a chevron: opens all of them.
private struct ReviewSourceHeader: View {
  let source: ReviewSourceKey
  let total: Int?
  let destination: Route

  @ScaledMetric(relativeTo: .title3) private var markHeight: CGFloat = 20

  var body: some View {
    NavigationLink(value: destination) {
      HStack(spacing: 8) {
        MediaScoreLogo(source.logo, height: markHeight, style: .color)
          .accessibilityHidden(true)
        SectionHeader(title: source.name,
                      count: total.map { CompactCountFormat.string($0) },
                      showsChevron: true)
      }
    }
    .buttonStyle(RowHeaderButtonStyle())
    .accessibilityIdentifier("piratic.reviews.source.\(source.totalsKey.rawValue)")
  }
}

/// Review cards, one under another or side by side as the width allows. Lazy by a few rows
/// at a time: each run of six fills whole rows of one, two or three.
private struct ReviewColumns: View {
  let reviews: [Review]
  let maximumColumns: Int
  var onAppear: (Review) -> Void = { _ in }
  let action: (Review) -> Void

  private static let run = 6

  var body: some View {
    LazyVStack(alignment: .leading, spacing: BlockMetrics.spacing) {
      ForEach(Array(stride(from: 0, to: reviews.count, by: Self.run)), id: \.self) { start in
        ColumnFlow(maximumColumns: maximumColumns) {
          ForEach(reviews[start..<min(start + Self.run, reviews.count)]) { review in
            ReviewCard(review: review, width: nil, height: BlockMetrics.textCardHeight) { action(review) }
              .onAppear { onAppear(review) }
          }
        }
      }
    }
  }
}

/// One source's reviews, paging on as the list reaches its end: Kinopoisk, Trakt and Must
/// ask their next pages (`ReviewPager`); the rest show what the title page loaded. Nothing
/// is kept once the page closes (Sasha, 2026-11-30).
struct MediaItemSourceReviewsPage: View {
  let payload: SourceReviews

  @Environment(\.appContext) private var appContext
  @State private var reviews: [Review]
  @State private var seen: Set<String>
  @State private var cursor: Int?
  @State private var total: Int?
  @State private var isLoading = false
  @State private var failed = false
  @State private var selectedReview: Review?
#if os(iOS) || os(visionOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif
  @Environment(\.dynamicTypeSize) private var typeSize

  init(payload: SourceReviews) {
    self.payload = payload
    _reviews = State(initialValue: payload.reviews)
    _seen = State(initialValue: Set(payload.reviews.map(\.id)))
    _cursor = State(initialValue: payload.feed?.firstCursor)
    _total = State(initialValue: payload.total)
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: BlockMetrics.spacing) {
        ReviewColumns(reviews: reviews, maximumColumns: maximumColumns, onAppear: { review in
          // Five cards before the end, so the next page is usually in before it is seen.
          if let index = reviews.lastIndex(of: review), index >= reviews.count - 5 { loadMore() }
        }, action: { selectedReview = $0 })
        footer
      }
      .padding(.horizontal, MediaItemLayout.horizontalInset)
      .padding(.vertical, MediaItemLayout.pageSpacing)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .platformNavigationTitle(title)
    .background(Color.Piratic.background.ignoresSafeArea())
    .mediaReviewSheet($selectedReview, item: payload.item)
    .task { if reviews.count < 5 { loadMore() } }
  }

  private var maximumColumns: Int {
#if os(iOS) || os(visionOS)
    if verticalSizeClass == .compact { return 1 }
#endif
    return typeSize.isAccessibilitySize ? 1 : 3
  }

  private var title: String {
    guard let total, total > 0 else { return payload.source.name }
    return "\(payload.source.name) · \(total.formatted(.number))"
  }

  @ViewBuilder
  private var footer: some View {
    if isLoading {
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, BlockMetrics.spacing)
    } else if failed {
      VStack(spacing: 8) {
        Text("MediaItem_ReviewsPageFailed")
          .font(TypeScale.detailBody)
          .foregroundStyle(.secondary)
        Button("Try Again") { loadMore() }
          .buttonStyle(.bordered)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, BlockMetrics.spacing)
    }
  }

  private func loadMore() {
    guard !isLoading, let feed = payload.feed, let pager = appContext.reviewPager, let from = cursor else { return }
    isLoading = true
    failed = false
    Task {
      do {
        var next: Int? = from
        var added = 0
        // A page of nothing new (spoilers, one-liners, reviews already shown) asks the next.
        while let page = next, added == 0 {
          let answer = try await pager.page(feed, cursor: page)
          let fresh = answer.reviews.filter { seen.insert($0.id).inserted }
          reviews.append(contentsOf: fresh)
          added += fresh.count
          if let count = answer.total, count > 0 { total = count }
          next = answer.next
        }
        cursor = next
      } catch {
        failed = !Task.isCancelled
      }
      isLoading = false
    }
  }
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
    default:
      return nil
    }
  }

  /// The critics' reviews, for a title Metacritic or Rotten Tomatoes has a page for.
  func criticReviews(from pager: ReviewPager) async -> [Review] {
    let own = item.imdb.flatMap { $0 > 0 ? TMDBIDFormatter.imdbString(from: $0) : nil }
    guard let imdb = own ?? linkedIMDb, externalRatings.contains(where: { $0.kind == .metacritic || $0.kind == .rottenTomatoes }) else { return [] }
    return await pager.criticReviews(imdb: imdb, isSeries: item.isSeries, kinopubID: item.id)
  }

  /// The first reviews of the sources the title page counts but does not read: a MyShows
  /// film's comments. The ratings page asks when it opens; nil: the source did not
  /// answer. One with nothing readable, or switched off in Settings since, is not sent.
  func unreadReviews(from pager: ReviewPager) -> AsyncStream<(ReviewSourceKey, [Review]?)> {
    let asked: [(key: ReviewSourceKey, feed: ReviewPager.Feed)] = [ReviewSourceKey(id: .myShows)].compactMap { key in
      guard (reviewTotals[key.totalsKey] ?? 0) > 0, !reviews.contains(where: { ReviewSourceKey($0) == key }),
            let source = feed(for: key) else { return nil }
      return (key, source)
    }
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
    if review.source == .criticsLive || review.source == .rottenTomatoes { return review.pageURL }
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
    InfoPopupView(title: Text("MediaItem_ReviewTitle")) {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
        ReviewReadingContent(review: presentation, sourceURL: sourceURL,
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
  var afterCredits = false
  var duringCredits = false

  /// Trakt's ten scores folded into five bars.
  private var buckets: [Double] {
    (0..<5).map { index in
      let low = index * 2 + 1
      return Double((distribution[low] ?? 0) + (distribution[low + 1] ?? 0))
    }
  }

  var body: some View {
    RatingDistributionCard(title: "MediaItem_TraktRatingTitle",
                           score: "\(Int((score.value * 10).rounded()))%",
                           votes: score.votes,
                           buckets: distribution.isEmpty ? [] : buckets,
                           tint: .purple) {
      if let stats {
        AudienceStatsTiles(stats: stats, afterCredits: afterCredits, duringCredits: duringCredits)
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

/// A source's score over its own bars, lowest score first: IMDb's and film.ru's ten,
/// AniList's ten (10…100), Crunchyroll's five stars (Sasha, 2026-12-06).
struct SourceBarsCard: View {
  let name: String
  let score: String
  let votes: Int?
  let bars: [Int]
  let tint: Color
  var labelStep = 1

  init(name: String, score: String, votes: Int?, bars: [Int], tint: Color) {
    self.name = name
    self.score = score
    self.votes = votes
    self.bars = bars
    self.tint = tint
  }

  init(rating: ExternalRating, bars: [Int]) {
    switch rating.kind {
    case .aniList:
      name = "AniList"; score = "\(Int(rating.value.rounded()))%"; tint = .blue; labelStep = 10
    case .crunchyroll:
      name = "Crunchyroll"; score = String(format: "%.1f", rating.value); tint = .orange
    case .wetrakr:
      name = "WeTrakr"; score = String(format: "%.1f", rating.value); tint = .purple
    default:
      name = "Film.ru"; score = String(format: "%.1f", rating.value); tint = .red
    }
    votes = rating.votes
    self.bars = bars
  }

  var body: some View {
    RatingDistributionCard(title: Text(String(format: "MediaItem_SourceRatingTitle".localized, name)),
                           score: score,
                           votes: votes,
                           buckets: bars.map(Double.init),
                           tint: tint,
                           labelStep: labelStep) { EmptyView() }
  }
}

/// Rotten Tomatoes' Critics Consensus / Audience Says: its mark, the heading, the line.
struct ConsensusCard: View {
  let title: LocalizedStringKey
  let logo: MediaScoreLogo.Source
  let text: String

  var body: some View {
    BlockCard {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 8) {
          MediaScoreLogo(logo, height: 20, style: .compact)
          Text(title)
            .font(TypeScale.detailBody.weight(.semibold))
            .foregroundStyle(.secondary)
        }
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
  let score: String
  let votes: Int?
  /// Votes or shares per bar, lowest score first; only their proportions matter.
  let buckets: [Double]
  let tint: Color
  /// What one bar is worth on the source's own scale: AniList's ten bars read 10…100.
  var labelStep: Int = 1
  @ViewBuilder var footer: Footer

  @Environment(\.dynamicTypeSize) var dynamicTypeSize

  var body: some View {
    // Accessibility sizes put the bars under the score: beside it they would keep no width.
    let layout = dynamicTypeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
      : AnyLayout(HStackLayout(alignment: .bottom, spacing: 24))
    BlockCard {
      VStack(alignment: .leading, spacing: 12) {
        title
          .font(TypeScale.detailBody.weight(.semibold))
          .foregroundStyle(.secondary)
        layout {
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: score)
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
            RatingBarsChart(buckets: buckets, tint: tint, labelStep: labelStep)
          }
        }
        footer
      }
    }
  }
}

/// The bars as a Swift Chart: each score over a full-height track, the tallest brightest.
/// The score axis is Charts' own, so when ten labels don't fit it drops the ones that
/// collide and keeps the first and the last — 1 · 3 · 5 · 7 · 10 — never wraps «10».
private struct RatingBarsChart: View {
  let buckets: [Double]
  let tint: Color
  let labelStep: Int

  /// Bar width as a share of its slot: Douban's five read as before, IMDb's ten get the
  /// tighter gaps they need on a phone.
  private static let barShare = 0.76
  /// Plot height, and the stub a bar with any votes keeps so it never vanishes.
  private static let plotHeight: CGFloat = 72
  private static let stubHeight: CGFloat = 6
  /// The least gap between two score labels, growing with the text so «1» and «2» never read as «12».
  @ScaledMetric(relativeTo: .body) private var labelGap: CGFloat = 5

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
    .chartYScale(domain: 0...peak)
    .chartYAxis(.hidden)
    .chartXAxis {
      AxisMarks(values: bars.map(\.label)) { value in
        scoreLabel(value)
      }
    }
    .chartPlotStyle { $0.frame(height: Self.plotHeight) }
    // Five bars as wide as they were (56 pt each, 10 pt apart), not stretched across an iPad.
    .frame(maxWidth: CGFloat(buckets.count) * 66)
    .frame(maxWidth: .infinity)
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
      .cornerRadius(8, style: .continuous)
      .accessibilityHidden(true)
  }

  private func valueMark(_ bar: Bar) -> some ChartContent {
    BarMark(x: .value("Score", bar.label), yStart: .value("Share", 0.0),
            yEnd: .value("Share", bar.value), width: .ratio(Self.barShare))
      .foregroundStyle(tint.opacity(bar.isPeak ? 0.9 : 0.55))
      .cornerRadius(8, style: .continuous)
      .accessibilityLabel(Text(verbatim: bar.label))
      .accessibilityValue(Text(verbatim: bar.share))
  }
}

extension RatingDistributionCard {
  init(title: LocalizedStringKey, score: String, votes: Int?, buckets: [Double], tint: Color,
       @ViewBuilder footer: () -> Footer) {
    self.init(title: Text(title), score: score, votes: votes, buckets: buckets, tint: tint, footer: footer)
  }
}

extension RatingDistributionCard where Footer == EmptyView {
  init(title: LocalizedStringKey, score: String, votes: Int?, buckets: [Double], tint: Color) {
    self.init(title: Text(title), score: score, votes: votes, buckets: buckets, tint: tint) { EmptyView() }
  }

  init(title: Text, score: String, votes: Int?, buckets: [Double], tint: Color) {
    self.init(title: title, score: score, votes: votes, buckets: buckets, tint: tint) { EmptyView() }
  }
}

/// MyShows' side of a series: its five-star score and how many people follow it. MyShows
/// publishes no breakdown of its votes, so the card has no bars (Sasha, 2026-11-09).
struct MyShowsStatsCard: View {
  let score: ExternalRating
  let stats: MyShowsStats?

  private var counts: [(symbol: String, title: LocalizedStringKey, value: Int)] {
    guard let stats else { return [] }
    let list: [(String, LocalizedStringKey, Int)] = [
      // Not `watchingTotal`: it is the same ~1M on every show — MyShows' own user count,
      // not the title's (Sasha, 2026-11-28).
      ("play.circle", "MediaItem_MyShowsWatching", stats.watching),
      // A film counts who has watched it, as its MyShows page does (Sasha, 2026-11-30).
      ("checkmark.circle", "MediaItem_DoubanWatched", stats.watched),
    ]
    return list.filter { $0.2 > 0 }.map { (symbol: $0.0, title: $0.1, value: $0.2) }
  }

  var body: some View {
    RatingDistributionCard(title: "MediaItem_MyShowsRatingTitle",
                           score: String(format: "%.1f", score.value),
                           votes: score.votes,
                           buckets: [],
                           tint: .red) {
      if !counts.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .leading)],
                  alignment: .leading, spacing: 12) {
          ForEach(counts, id: \.symbol) { tile in
            VStack(alignment: .leading, spacing: 4) {
              Image(systemName: tile.symbol)
                .foregroundStyle(.secondary)
              Text(tile.title)
                .foregroundStyle(.secondary)
              Text(verbatim: CompactCountFormat.string(tile.value))
                .font(TypeScale.detailBody.weight(.semibold))
                .foregroundStyle(Color.Piratic.text)
            }
            .font(TypeScale.detailBody)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
          }
        }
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

  private var counts: [(symbol: String, title: LocalizedStringKey, value: Int)] {
    guard let stats else { return [] }
    let list: [(String, LocalizedStringKey, Int?)] = [
      ("checkmark.circle", "MediaItem_DoubanWatched", stats.watched),
      ("bookmark", "MediaItem_DoubanWantToWatch", stats.wantToWatch),
      ("play.circle", "MediaItem_DoubanWatching", stats.watching),
    ]
    return list.compactMap { entry in
      guard let value = entry.2, value > 0 else { return nil }
      return (symbol: entry.0, title: entry.1, value: value)
    }
  }

  var body: some View {
    RatingDistributionCard(title: "MediaItem_DoubanRatingTitle",
                           score: String(format: "%.1f", score.value),
                           votes: score.votes,
                           buckets: stats?.shares ?? [],
                           tint: .green) {
      if !counts.isEmpty {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .leading)],
                  alignment: .leading, spacing: 12) {
          ForEach(counts, id: \.symbol) { tile in
            VStack(alignment: .leading, spacing: 4) {
              Image(systemName: tile.symbol)
                .foregroundStyle(.secondary)
              Text(tile.title)
                .foregroundStyle(.secondary)
              Text(verbatim: CompactCountFormat.string(tile.value))
                .font(TypeScale.detailBody.weight(.semibold))
                .foregroundStyle(Color.Piratic.text)
            }
            .font(TypeScale.detailBody)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
          }
        }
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
      ("play", "MediaItem_StatPlays", stats.plays),
      ("person.2", "MediaItem_StatWatchers", stats.watchers),
      ("list.bullet", "MediaItem_StatLists", stats.lists),
    ]
    if let favorited = stats.favorited { list.append(("heart", "MediaItem_StatFavorited", favorited)) }
    if let recommended = stats.recommended {
      list.append(("hand.thumbsup", "MediaItem_StatRecommended", recommended))
    }
    return list.filter { $0.2 > 0 }.map { (symbol: $0.0, title: $0.1, value: $0.2) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 12, alignment: .leading)],
                alignment: .leading, spacing: 12) {
        ForEach(tiles, id: \.symbol) { tile in
          VStack(alignment: .leading, spacing: 4) {
            Image(systemName: tile.symbol)
              .foregroundStyle(.secondary)
            Text(tile.title)
              .foregroundStyle(.secondary)
            Text(verbatim: CompactCountFormat.string(tile.value))
              .font(TypeScale.detailBody.weight(.semibold))
              .foregroundStyle(Color.Piratic.text)
          }
          .font(TypeScale.detailBody)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityElement(children: .combine)
        }
      }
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

/// What a title's reviews praise and fault, as Trakt sums them up. Its phrases are
/// English; they are shown as written, with where they come from.
struct ReviewInsightsCard: View {
  let insights: ReviewInsights

  @ScaledMetric(relativeTo: .body) private var markHeight: CGFloat = 18

  var body: some View {
    BlockCard {
      VStack(alignment: .leading, spacing: 14) {
        // Where it comes from is the title, Trakt's mark first: no footnote under the list
        // (Sasha, 2026-11-30).
        HStack(spacing: 8) {
          MediaScoreLogo(.trakt, height: markHeight, style: .color)
            .accessibilityHidden(true)
          Text("MediaItem_ReviewInsightsTitle")
        }
        .font(TypeScale.detailBody.weight(.semibold))
        .foregroundStyle(.secondary)
        group("MediaItem_ReviewInsightsGood", symbol: "plus.circle.fill", tint: .green, points: insights.good)
        group("MediaItem_ReviewInsightsBad", symbol: "minus.circle.fill", tint: .red, points: insights.bad)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder
  private func group(_ title: LocalizedStringKey, symbol: String, tint: Color, points: [String]) -> some View {
    if !points.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Text(title)
          .font(TypeScale.detailBody.weight(.semibold))
          .foregroundStyle(Color.Piratic.text)
        ForEach(points, id: \.self) { point in
          Label {
            Text(verbatim: point)
              .foregroundStyle(Color.Piratic.text)
              .fixedSize(horizontal: false, vertical: true)
          } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
          }
          .font(TypeScale.detailBody)
        }
      }
    }
  }
}
