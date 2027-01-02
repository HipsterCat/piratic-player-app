#if os(tvOS)
//
//  MediaItemReviewsTVPage.swift
//  Piratic
//
//  The TVUIKit collection of ratings and all reviews carried by the route.
//

import SwiftUI
import PiraticUI
import PiraticMetadata

struct MediaItemReviewsTVPage: View {
  private let opened: RatingsAndReviews

  /// The route's, with what the title's sources have answered since.
  private var payload: RatingsAndReviews { opened.live ?? opened }

  /// Reviews that came after the page opened, at the grid's end in the order they came:
  /// the cards already there keep their places under the focus.
  @State private var joinedReviews: [Review] = []

  @State private var selectedReview: Review?

  /// Кинопаб's thumb, asked from its tile here: the title page under this one can't present.
  @State private var showsVoteChoice = false
  @State private var showsVoteLocked = false
  private var titleModel: MediaItemModel? { opened.source?.model }

  /// A MyShows film's comments, which the title page only counts.
  @State private var lateReviews: [Review] = []
  @State private var criticReviews: [Review] = []

  /// Kinopoisk's first page, asked here for a title whose page did not load it (TMDB only).
  @State private var kinopoiskPart: TitleMetadata?
  @Environment(\.appContext) private var appContext

  init(payload: RatingsAndReviews) {
    opened = payload
    _criticReviews = State(initialValue: payload.criticReviews)
  }

  var body: some View {
    let shown = FeatureFlags.ratingsSummaryCards ? tabbedSections : sections
    return TVPage(sections: shown,
           status: shown.isEmpty ? .message("MediaItem_NoReviews".localized) : .content,
           accessibilityID: "piratic.page.reviews",
           onSelect: { _, item in select(item) })
      .mediaReviewSheet($selectedReview, item: payload.item)
      .modifier(VoteChoicePresentation(isPresented: $showsVoteChoice, isLocked: $showsVoteLocked,
                                       onVote: { titleModel?.vote(up: $0) }))
      .hudToast(Binding(get: { titleModel?.hero.hudToast }, set: { titleModel?.hero.hudToast = $0 }))
      .onChange(of: payload.reviews, initial: true) { _, reviews in
        let shown = Set((opened.reviews + (kinopoiskPart?.reviews ?? []) + joinedReviews).map(\.id))
        joinedReviews += reviews.filter { !shown.contains($0.id) }.interleaved(by: ReviewSourceKey.init)
      }
      .task(id: payload.unreadFeeds.map(\.feed)) {
        guard lateReviews.isEmpty, let pager = appContext.reviewPager else { return }
        for await (_, late) in payload.unreadReviews(from: pager) { lateReviews += late ?? [] }
      }
      .task(id: payload.feed(for: ReviewSourceKey(id: nil))) {
        guard kinopoiskPart == nil, !payload.hasKinopoiskReviews, let pager = appContext.reviewPager,
              case .kinopoisk(let filmID)? = payload.feed(for: ReviewSourceKey(id: nil)) else { return }
        let part = await pager.kinopoiskFirstPage(filmID: filmID)
        // The title page may have brought them meanwhile.
        guard !part.reviews.isEmpty, !payload.hasKinopoiskReviews else { return }
        kinopoiskPart = part
      }
      .task(id: payload.criticsIMDb) {
        guard criticReviews.isEmpty, let pager = appContext.reviewPager else { return }
        criticReviews = await payload.criticReviews(from: pager)
      }
  }

  /// The viewers' sources, the critics' sources and the reviews, the side the card that led
  /// here names first (Sasha, 2026-11-09).
  private var tabbedSections: [TVPageSection] {
    let summaries = RatingSources.summaries(for: payload.item, metadata: payload.metadata,
                                            likeCount: payload.likeCount, dislikeCount: payload.dislikeCount,
                                            reviewCount: total(of: numbered.map(\.review).filter { !$0.isByCritic }))
    func strip(_ id: String, _ summary: ScoreSummary?, critics: Bool) -> [TVPageSection] {
      let tiles = Self.tiles(payload, myVote: titleModel?.hero.myVote ?? .none, critics: critics)
        .map { TVPageItem.info(.rating($0)) }
      guard !tiles.isEmpty else { return [] }
      return [.strip(id: id, title: summary?.title, count: summary?.subtitle,
                     groups: [TVPageGroup(id: "\(id)-scores", title: nil, columns: 6, items: tiles)])]
    }
    let viewers = strip("viewers", summaries.viewers, critics: false)
    let critics = strip("critics", summaries.critics, critics: true)
    let verdicts = consensus
    // The reviews are both sides' in one grid (Sasha, 2026-12-23), so they follow both.
    return (payload.tab == .critics ? critics + viewers : viewers + critics) + verdicts + sections
  }

  /// One side's scores. Кинопаб's stands even before anyone has voted: its tile is the vote.
  static func tiles(_ payload: RatingsAndReviews, myVote: MediaItemUserVote,
                    critics: Bool) -> [TVPageInfoCard.Rating] {
    var input = MediaItemTVSections.Input(mediaItem: payload.item, metadata: payload.metadata,
                                          likeCount: payload.likeCount, dislikeCount: payload.dislikeCount)
    input.myVote = myVote
    return RatingSources.scores(for: payload.item, metadata: payload.metadata,
                                likeCount: payload.likeCount, dislikeCount: payload.dislikeCount)
      .filter { RatingSources.isCritic($0.logo) == critics && (!$0.isPlaceholder || $0.logo == .kinopub) }
      .map { MediaItemTVSections.rating($0, input) }
  }

  /// Rotten Tomatoes' one-line verdicts beside each other, the viewers' and the critics', in
  /// the reviews' two columns.
  private var consensus: [TVPageSection] {
    let kinds: [(ExternalRating.Kind, String)] = [(.rottenTomatoesAudience, "MediaItem_RTAudienceSays"),
                                                  (.rottenTomatoes, "MediaItem_RTCriticsConsensus")]
    let groups = kinds.compactMap { kind, title -> TVPageGroup? in
      guard let text = payload.externalRatings.first(where: { $0.kind == kind })?.consensus else { return nil }
      let id = "consensus.\(kind.rawValue)"
      let spec = TVPageInfoCard.Spec(id: id, title: title.localized, showsHeader: false,
                                     rows: [.init(id: "\(id).title", text: title.localized, style: .caption),
                                            .init(id: "\(id).text", text: text, style: .value)])
      return TVPageGroup(id: id, title: nil, columns: Self.columns, stacked: true, items: [.info(.spec(spec))])
    }
    return groups.isEmpty ? [] : [.strip(id: "consensus", groups: groups)]
  }

  /// Two, as an iPad and a wide Mac window (Sasha, 2026-12-23: «как и на твос»).
  private static let columns = 2

  /// Every review the page holds. Each list numbers its own, so a card keeps its id, and the
  /// focus on it, when the rest come in between.
  private var numbered: [(review: Review, index: Int)] {
    let lists = [(criticReviews, 20_000), (kinopoiskPart?.reviews ?? [], 40_000),
                 (opened.reviews, 0), (lateReviews, 10_000)]
    let mixed = lists.flatMap { list, base in
      list.enumerated().map { (review: $0.element, index: base + $0.offset) }
    }
    return mixed.interleaved { ReviewSourceKey($0.review) }
      + joinedReviews.enumerated().map { (review: $0.element, index: 30_000 + $0.offset) }
  }

  /// Counted as the other platforms' page counts them (`ReviewFeed.total`).
  private func total(of reviews: [Review]) -> Int {
    var totals = payload.reviewTotals
    if let late = kinopoiskPart?.reviewTotals[.kinopoisk] { totals[.kinopoisk] = late }
    return TitleMetadata.reviewCount(of: reviews, totals: totals)
  }

  /// Every site's reviews in one grid, a card from each in turn; the card carries its mark.
  private var sections: [TVPageSection] {
    let mixed = numbered
    guard !mixed.isEmpty else { return [] }
    let total = self.total(of: mixed.map(\.review))
    return [TVPageSection(id: "reviews",
                          title: "Reviews".localized,
                          count: total.formatted(.number.grouping(.automatic)),
                          kind: .infoCard, flow: .grid, columns: Self.columns,
                          items: mixed.map { .info(.review(MediaItemTVSections.review($0.review, index: $0.index))) })]
  }

  private func select(_ item: TVPageItem) {
    switch item {
    case .info(.review(let review)):
      selectedReview = review.presentation.review
    case .info(.rating(let rating)) where rating.id == MediaItemTVSections.ID.kinoPubScore:
      // Once: Кинопаб does not take a thumb back.
      guard let titleModel else { return }
      if titleModel.hero.myVote == .none { showsVoteChoice = true } else { showsVoteLocked = true }
    case .info(.rating(let rating)):
      let scores = RatingSources.scores(for: payload.item, metadata: payload.metadata,
                                        likeCount: payload.likeCount, dislikeCount: payload.dislikeCount)
      guard let score = scores.first(where: { $0.id == rating.id }) else { return }
      Task { await WatchServiceApp.open(score) }
    default:
      break
    }
  }
}
#endif
