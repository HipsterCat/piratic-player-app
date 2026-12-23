//
//  EpisodeScoresPage.swift
//  Piratic
//
//  «Оценки серий»: how a series was rated from its first episode to its last, all on one page
//  (Sasha, 2026-12-23: «нравится овервью с сеткой… в рамках овервью надо»). The chart, the
//  best and the worst, then every episode in the grid. iPhone, iPad and Mac.
//

import SwiftUI
import PiraticMedia
import PiraticMetadata
import PiraticUI

#if !os(tvOS)
struct EpisodeScoresPage: View {
  @State private var model: EpisodeScoresModel
  @Environment(\.appContext) private var appContext
  @Environment(\.dynamicTypeSize) private var typeSize
#if os(iOS) || os(visionOS)
  @Environment(\.verticalSizeClass) private var verticalSizeClass
#endif

  init(payload: EpisodeScores) {
    _model = State(initialValue: EpisodeScoresModel(payload: payload))
  }

  /// A phone keeps one column in either orientation; the largest text needs the width.
  private var maximumColumns: Int {
#if os(iOS) || os(visionOS)
    if verticalSizeClass == .compact { return 1 }
#endif
    return typeSize.isAccessibilitySize ? 1 : 2
  }

  var body: some View {
    ScrollView {
      if let board = model.loaded?.board {
        VStack(alignment: .leading, spacing: BlockMetrics.spacing) {
          EpisodeScoresChartCard(board: board, model: model)
          ColumnFlow(maximumColumns: maximumColumns) {
            highlights(board)
          }
          BlockCard {
            VStack(alignment: .leading, spacing: 12) {
              Text("EpisodeScores_ByEpisode").font(ScoreSummaryMetrics.titleFont)
              EpisodeScoresGrid(board: board, model: model)
            }
          }
        }
        .padding(.horizontal, MediaItemLayout.horizontalInset)
        .padding(.vertical, MediaItemLayout.pageSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .overlay {
      if model.isEmpty {
        ContentUnavailableView("MediaItem_NotEnoughRatings", systemImage: "chart.xyaxis.line")
      } else if model.loaded == nil {
        ProgressView()
      }
    }
    .task { await model.load(from: appContext.metadataService) }
    .platformNavigationTitle("EpisodeScores_Title")
    .background(Color.Piratic.background.ignoresSafeArea())
  }

  @ViewBuilder
  private func highlights(_ board: EpisodeScoreBoard) -> some View {
    if !board.highest.isEmpty {
      EpisodeHighlightCard(badge: .highestRated, title: "EpisodeScores_BestEpisode",
                           positions: board.highest, board: board, model: model)
    }
    if !board.lowest.isEmpty {
      EpisodeHighlightCard(badge: .lowestRated, title: "EpisodeScores_WorstEpisode",
                           positions: board.lowest, board: board, model: model)
    }
    if let seasons = board.seasonExtremes {
      SeasonHighlightCard(badge: .highestRated, title: "EpisodeScores_BestSeason", season: seasons.best, model: model)
      SeasonHighlightCard(badge: .lowestRated, title: "EpisodeScores_WorstSeason", season: seasons.worst, model: model)
    }
  }
}

// MARK: - Chart card

private struct EpisodeScoresChartCard: View {
  let board: EpisodeScoreBoard
  let model: EpisodeScoresModel
  @State private var selected: Int?
  @ScaledMetric(relativeTo: .body) private var height: CGFloat = 220

  private var cell: EpisodeScoreBoard.Cell? {
    guard let selected else { return nil }
    let cells = board.cells
    return cells.indices.contains(selected) ? cells[selected] : nil
  }

  var body: some View {
    BlockCard {
      VStack(alignment: .leading, spacing: 14) {
        header
        EpisodeScoresChart(board: board, selected: $selected)
          .frame(height: min(height, 340))
        Text(board.seasons.count > 1 ? "EpisodeScores_AxisSeasons" : "EpisodeScores_AxisEpisodes")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .accessibilityHidden(true)
      }
    }
  }

  /// The series' average; the episode under the pointer or the finger while there is one.
  /// Always two lines, so the chart never moves under the finger.
  private var header: some View {
    let score = cell?.score ?? board.average
    let votes = EpisodeVotesText.string(score.votes)
    let title = cell.map { [model.reference($0.position), model.name($0.position)].compactMap { $0 }.joined(separator: ": ") }
      ?? "EpisodeScores_Average".localized
    let detail = cell == nil
      ? [EpisodesLeftText(board.cells.count)?.formatted(), votes].compactMap { $0 }.joined(separator: " · ")
      : votes ?? " "
    return HStack(alignment: .center, spacing: 12) {
      EpisodeScoreLabel(score.value)
        .font(.title.weight(.bold))
        .monospacedDigit()
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(.headline)
        Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary)
      }
      .lineLimit(1)
      Spacer(minLength: 0)
    }
    .accessibilityElement(children: .combine)
  }
}

// MARK: - Best and worst

/// The one card of a best or a worst: its picture, what it is, and its score.
private struct ScoreHighlightCard<Picture: View, Details: View>: View {
  let badge: EpisodeListBadge
  let title: LocalizedStringKey
  let score: EpisodeScore
  @ViewBuilder var picture: () -> Picture
  @ViewBuilder var details: () -> Details
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
    BlockCard {
      layout {
        picture()
        VStack(alignment: .leading, spacing: 4) {
          Label {
            Text(title)
          } icon: {
            Image(systemName: badge == .highestRated ? "trophy.fill" : "hand.thumbsdown.fill")
              .foregroundStyle(badge == .highestRated ? Color.yellow : Color.red)
          }
          .font(.subheadline.weight(.semibold))
          details()
          EpisodeScoreLine(score: score)
        }
        Spacer(minLength: 0)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

/// A picture of its own size; the plate while it loads, or for good where there is none.
private struct ScoreHighlightPicture: View {
  let urls: [URL]
  let size: CGSize

  var body: some View {
    ZStack {
      ArtworkPlate()
      FallbackRemoteImage(urls: urls, size: size)
    }
    .frame(width: size.width, height: size.height)
    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    .accessibilityHidden(true)
  }
}

private struct EpisodeHighlightCard: View {
  let badge: EpisodeListBadge
  let title: LocalizedStringKey
  /// Several when they share the score, the most voted first.
  let positions: [EpisodeScoreBoard.Position]
  let board: EpisodeScoreBoard
  let model: EpisodeScoresModel
  @Environment(\.appContext) private var appContext
  @Environment(\.displayScale) private var displayScale

  private static let size = CGSize(width: 136, height: 76.5)

  private func still(_ position: EpisodeScoreBoard.Position) -> [URL] {
    let own = model.episode(position)?.still
    let worker = model.payload.kinopub.flatMap {
      appContext.metadataService.images.episodeStill(
        kinopubID: $0, imdb: model.payload.item.imdb, season: position.season, episode: position.episode,
        pixelWidth: TitleImageRoute.episodeStillPixelWidth(points: Self.size.width, scale: displayScale),
        kinopubThumb: nil, tmdbStill: own)
    }
    return [worker, own].compactMap { $0 }
  }

  var body: some View {
    if let first = positions.first, let cell = board.cell(first) {
      ScoreHighlightCard(badge: badge, title: title, score: cell.score) {
        ScoreHighlightPicture(urls: still(first), size: Self.size)
      } details: {
        ForEach(positions, id: \.self) { position in
          Text(verbatim: [model.reference(position), model.name(position)].compactMap { $0 }.joined(separator: ": "))
            .font(position == first ? .headline : .subheadline)
            .lineLimit(2)
        }
        if positions.count == 1, let date = model.episode(first)?.airDate {
          Text(verbatim: date.formattedForDisplay(.dateTime.day().month(.wide).year()))
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
    }
  }
}

private struct SeasonHighlightCard: View {
  let badge: EpisodeListBadge
  let title: LocalizedStringKey
  let season: EpisodeScoreBoard.Season
  let model: EpisodeScoresModel
  @Environment(\.appContext) private var appContext
  @Environment(\.displayScale) private var displayScale

  private static let size = CGSize(width: 64, height: 96)

  private var posters: [URL] {
    let worker = model.payload.kinopub.flatMap {
      appContext.metadataService.images.url(.poster, kinopubID: $0, imdb: model.payload.item.imdb,
                                            width: Int(Self.size.width * displayScale / 100 + 1) * 100,
                                            season: season.number)
    }
    return [worker, model.payload.seasons.first { $0.seasonNumber == season.number }?.poster].compactMap { $0 }
  }

  var body: some View {
    ScoreHighlightCard(badge: badge, title: title, score: season.average) {
      ScoreHighlightPicture(urls: posters, size: Self.size)
    } details: {
      Text(verbatim: model.payload.seasonName(season.number))
        .font(.headline)
        .lineLimit(2)
      if let count = EpisodesLeftText(season.cells.count)?.formatted() {
        Text(verbatim: count)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
  }
}

// MARK: - The way in

/// The chart in small, in the title page's «Оценки и рецензии» and on the ratings page: it
/// opens «Оценки серий». Nothing at all for a series with too few rated episodes.
struct EpisodeScoresCard: View {
  let payload: EpisodeScores
  let loaded: EpisodeScores.Loaded
  /// In a rail: the rail's height, and the width of the cards beside it.
  var isInRail = false

  var body: some View {
    let board = loaded.board
    BlockCard(.link(value: Route.episodeScores(payload)),
              width: isInRail ? ScoreSummaryMetrics.cardWidth : nil, fillsHeight: isInRail) {
      VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text("EpisodeScores_Title")
            .font(ScoreSummaryMetrics.titleFont)
            .foregroundStyle(Color.primary)
          HStack(spacing: 6) {
            EpisodeScoreLabel(board.average.value)
              .fontWeight(.semibold)
              .foregroundStyle(Color.primary)
            Text(verbatim: EpisodesLeftText(board.cells.count)?.formatted() ?? "")
              .foregroundStyle(Color.secondary)
          }
          .font(TypeScale.detailBody)
        }
        .lineLimit(1)
        EpisodeScoresChart(board: board, isPlain: true, selected: .constant(nil))
          .frame(minHeight: 72, maxHeight: isInRail ? .infinity : 96)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}
#endif
