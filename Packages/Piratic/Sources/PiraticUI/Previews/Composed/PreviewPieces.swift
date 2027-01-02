//
//  PreviewPieces.swift
//  PiraticUI
//
//  Small previews, each a view of its own, so a larger preview is put together from them
//  instead of repeating them. Change a piece and every page preview that holds it changes.
//
//  A piece brings its data (`PreviewSample`) and nothing else: no outer padding, no
//  background. Those belong to `previewStage()` or to the page the piece stands in.
//

#if DEBUG
import PiraticMedia
import PiraticMetadata
import SwiftUI

extension View {
  /// What a piece stands on when it is looked at alone.
  func previewStage() -> some View {
    padding(24)
      .background(Color.Piratic.background)
  }
}

/// The side margin of the composed pages, the shelves' own for that width.
enum PreviewLayout {
  static func inset(width: CGFloat) -> CGFloat {
    ShelfMetrics.posters(width: width, typeSize: .large).inset
  }

#if os(tvOS)
  static let episodeWidth: CGFloat = 410
#else
  static let episodeWidth: CGFloat = 260
#endif
}

// MARK: - Atoms

struct PreviewScores: View {
  var title = PreviewSample.film
  var body: some View { MediaScoresView(title.scores) }
}

struct PreviewBadges: View {
  var mode = MediaCapabilityBadgesView.Mode.detail
  var body: some View { MediaCapabilityBadgesView(badges: PreviewSample.badges, mode: mode) }
}

/// Every kind of badge: the drawn marks, the poster's typed chips, a certification without
/// a drawing. The words also show where the asset catalogue is not compiled (`swift test`
/// under Xcode 26), where a drawn mark is blank.
struct PreviewBadgeKinds: View {
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(verbatim: "Drawn, on the title page").font(.caption).foregroundStyle(.secondary)
      PreviewBadges()
      Text(verbatim: "Typed: on a poster, and an age rating without a drawing").font(.caption).foregroundStyle(.secondary)
      HStack {
        PreviewBadges(mode: .poster)
        MediaCapabilityBadgesView(badges: MediaCapabilityBadges(ageRating: "R18+"))
      }
    }
  }
}

struct PreviewActions: View {
  var body: some View { MediaActionButtonRow(PreviewSample.actions) { _ in } }
}

struct PreviewPosterCard: View {
  var card = PreviewSample.film.card()
  var body: some View { MediaCardView(card: card, caption: .always) }
}

struct PreviewWideCard: View {
  var card = PreviewSample.episodes[2]
  /// Play, which a Mac draws only under the pointer. The progress bar has its own setting
  /// (`card.progressVisibility`) and stays hidden at rest there.
  var showsPlay = false
  var body: some View { MediaCardView(card: card, caption: .always, forcePlayChrome: showsPlay) }
}

// MARK: - Made of atoms

/// A poster in each state a shelf can show it in.
struct PreviewPosterStates: View {
  private var cards: [MediaCard] {
    [PreviewSample.film.card(),
     PreviewSample.series.card(badge: "+2", isFollowing: true),
     PreviewSample.longName.card(progress: 0.35),
     PreviewSample.titles[3].card(isWatched: true),
     PreviewSample.bareCard]
  }

  var body: some View {
    HStack(alignment: .top, spacing: 24) {
      ForEach(cards) { PreviewPosterCard(card: $0).frame(width: 180) }
    }
  }
}

struct PreviewPosterShelf: View {
  var title = "Похожее"
  var cards = PreviewSample.posters

  var body: some View {
    MediaPosterShelf(title: title, cards: cards, navigationLinkProvider: { $0.id })
  }
}

struct PreviewEpisodeRail: View {
  let inset: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "2 сезон", count: "\(PreviewSample.episodes.count)", showsChevron: true, leadingInset: inset)
      BlockRail(inset: inset) {
        ForEach(PreviewSample.episodes) { card in
          PreviewWideCard(card: card).frame(width: PreviewLayout.episodeWidth)
        }
      }
    }
  }
}

struct PreviewRatings: View {
  let inset: CGFloat
  private let summaries = [PreviewSample.viewers, PreviewSample.critics]
  /// The tallest card's, as on the title page.
  private var height: CGFloat { summaries.map { ScoreSummaryMetrics.cardHeight(for: $0) }.max() ?? 0 }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      SectionHeader(title: "Оценки и рецензии", count: "2 224", showsChevron: true, leadingInset: inset)
      BlockRail(height: height, inset: inset) {
        ForEach(summaries, id: \.kind) { ScoreSummaryCard(summary: $0) }
      }
    }
  }
}

#if !os(tvOS)
struct PreviewReviews: View {
  let inset: CGFloat

  var body: some View {
    BlockRail(height: BlockMetrics.textCardHeight, inset: inset) {
      ForEach(PreviewSample.reviews) { ReviewCard(review: $0) {} }
    }
  }
}

/// Two lines of capsules, «Детективы» as under the pointer.
struct PreviewCapsules: View {
  let inset: CGFloat
  private let lines = [["😂 Комедии", "🛸 Фантастика", "🕵️ Детективы", "❤️ Мелодрамы", "🐉 Фэнтези"],
                       ["🎭 Драмы", "🦈 Триллеры", "💥 Боевики", "👻 Ужасы", "🗺️ Приключения"]]

  var body: some View {
    BlockRail(inset: inset, spacing: 10, isCapsules: true) {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(lines, id: \.self) { line in
          HStack(spacing: 10) {
            ForEach(line, id: \.self) { title in
              MediaCapsuleLink(capsule: .init(id: title, title: title, image: nil, destination: title),
                               startsHovered: title.hasSuffix("Детективы"))
            }
          }
        }
      }
    }
  }
}
#endif

/// The top of a title page: its picture, and over it the name, scores, badges and buttons.
/// Stands in for the app's `MediaItemHeroView`, which the package cannot see.
struct PreviewTitleHead: View {
  var title = PreviewSample.series
  let size: CGSize
  let inset: CGFloat

  var body: some View {
    CachedRemoteImage(url: title.wide, size: size)
      .frame(width: size.width, height: size.height)
      .clipped()
      .overlay {
        LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
      }
      .overlay(alignment: .bottomLeading) {
        VStack(alignment: .leading, spacing: 12) {
          Text(verbatim: title.name).font(.largeTitle.bold())
          Text(verbatim: HomeHeroText.metaParts(for: title.card(), genres: 2).joined(separator: " · "))
            .font(.subheadline)
          PreviewScores(title: title)
          PreviewBadges()
          PreviewActions()
        }
        .padding(.horizontal, inset)
        .padding(.bottom, 20)
      }
      .environment(\.colorScheme, .dark)
  }
}

struct PreviewCatalogList: View {
  var body: some View {
    VStack(spacing: 0) {
      ForEach(PreviewSample.posters) { card in
        CatalogMediaRow(card: card)
        Divider()
      }
    }
  }
}

struct PreviewCollections: View {
  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 20)], spacing: 24) {
      CollectionTile(title: "Про море", total: "Всего 48",
                     stats: [.init(systemImage: "person.2.fill", value: "1 204", help: "Подписчики"),
                             .init(systemImage: "eyes", value: "173K", help: "Просмотры")],
                     posters: PreviewSample.posters)
      CollectionTile(title: "Две", total: "Всего 2", posters: Array(PreviewSample.posters.prefix(2)))
      CollectionTile(title: "Одна", total: nil, posters: Array(PreviewSample.posters.prefix(1)))
      CollectionTile(title: "Пусто", total: nil, posters: [])
    }
  }
}

// MARK: - Canvas

#Preview("Title head") {
  PreviewTitleHead(size: CGSize(width: 720, height: 440), inset: 24)
}
#Preview("Episode rail") { PreviewEpisodeRail(inset: 24).background(Color.Piratic.background) }
#if !os(tvOS)
#Preview("Reviews") { PreviewReviews(inset: 24).background(Color.Piratic.background) }
#endif
#Preview("Poster shelf") { NavigationStack { PreviewPosterShelf().background(Color.Piratic.background) } }
#endif
