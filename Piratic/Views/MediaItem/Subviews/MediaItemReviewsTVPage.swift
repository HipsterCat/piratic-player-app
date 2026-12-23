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
  let payload: RatingsAndReviews

  @State private var selectedReview: Review?

  @State private var lateReviews: [Review] = []
  @State private var criticReviews: [Review] = []
  @Environment(\.appContext) private var appContext

  /// The title page's reviews, then a MyShows film's comments, which it only counts.
  private var reviews: [Review] { payload.reviews + lateReviews }

  var body: some View {
    let shown = FeatureFlags.ratingsSummaryCards ? tabbedSections : sections
    return TVPage(sections: shown,
           status: shown.isEmpty ? .message("MediaItem_NoReviews".localized) : .content,
           accessibilityID: "piratic.page.reviews",
           onSelect: { _, item in select(item) })
      .mediaReviewSheet($selectedReview, item: payload.item)
      .task {
        guard lateReviews.isEmpty, let pager = appContext.reviewPager else { return }
        for await (_, late) in payload.unreadReviews(from: pager) { lateReviews += late ?? [] }
      }
      .task {
        guard criticReviews.isEmpty, let pager = appContext.reviewPager else { return }
        criticReviews = await payload.criticReviews(from: pager)
      }
  }

  /// The viewers' sources, the critics' sources and the reviews, the side the card that led
  /// here names first (Sasha, 2026-11-09): the viewers' card opens on their scores and the
  /// reviews, the critics' card on the critics'.
  private var tabbedSections: [TVPageSection] {
    let input = MediaItemTVSections.Input(mediaItem: payload.item, metadata: payload.metadata,
                                          likeCount: payload.likeCount, dislikeCount: payload.dislikeCount)
    let scores = RatingSources.scores(for: payload.item, metadata: payload.metadata,
                                      likeCount: payload.likeCount, dislikeCount: payload.dislikeCount)
      .filter { !$0.isPlaceholder }
    let summaries = RatingSources.summaries(for: payload.item, metadata: payload.metadata,
                                            likeCount: payload.likeCount, dislikeCount: payload.dislikeCount)
    func strip(_ id: String, _ summary: ScoreSummary?, critics: Bool) -> [TVPageSection] {
      let tiles = scores.filter { RatingSources.isCritic($0.logo) == critics }
        .map { TVPageItem.info(.rating(MediaItemTVSections.rating($0, input))) }
      guard !tiles.isEmpty else { return [] }
      return [.strip(id: id, title: summary?.title, count: summary?.subtitle,
                     groups: [TVPageGroup(id: "\(id)-scores", title: nil, columns: 6, items: tiles)])]
    }
    let viewers = strip("viewers", summaries.viewers, critics: false)
    let critics = strip("critics", summaries.critics, critics: true)
    let verdicts = consensus
    let written = criticSections
    switch payload.tab {
    // Reviews are the viewers' (Sasha, 2026-11-29): they follow the viewers' scores.
    case .viewers: return viewers + verdicts + sections + critics + written
    case .critics: return critics + verdicts + written + viewers + sections
    case .all: return viewers + critics + verdicts + written + sections
    }
  }

  /// The critics' own reviews, in the same grid as the viewers'.
  private var criticSections: [TVPageSection] {
    [MetadataSourceID.criticsLive, .rottenTomatoes].compactMap { source in
      let written = criticReviews.enumerated().filter { $0.element.source == source }
      guard !written.isEmpty else { return nil }
      return TVPageSection(id: "critic-reviews.\(source.rawValue)", title: ReviewSourceKey(id: source).name,
                           count: written.count.formatted(.number.grouping(.automatic)),
                           kind: .infoCard, flow: .grid, columns: Self.columns,
                           // Past the viewers' indices: an item's id is the page's, not the section's.
                           items: written.map {
                             .info(.review(MediaItemTVSections.review($0.element, index: 10_000 + $0.offset)))
                           })
    }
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

  private var sections: [TVPageSection] {
    guard !reviews.isEmpty else { return [] }
    let total = payload.summary.map(\.total) ?? 0
    return [TVPageSection(id: "reviews",
                          title: "Reviews".localized,
                          count: (total > reviews.count ? total : reviews.count).formatted(.number.grouping(.automatic)),
                          kind: .infoCard, flow: .grid, columns: Self.columns,
                          items: reviews.enumerated().map { .info(.review(MediaItemTVSections.review($1, index: $0))) })]
  }

  private func select(_ item: TVPageItem) {
    guard case .info(.review(let review)) = item else { return }
    selectedReview = review.presentation.review
  }
}
#endif
