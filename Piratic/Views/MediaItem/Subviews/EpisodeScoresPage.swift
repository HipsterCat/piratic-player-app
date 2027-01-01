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
              Text(verbatim: (board.seasons.count > 1 ? "EpisodeScores_ByEpisode" : "Episodes").localized(model.payload.noun))
                .font(ScoreSummaryMetrics.titleFont)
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
    .platformNavigationTitle(LocalizedStringKey(model.payload.noun.key("EpisodeScores_Title")))
    .background(Color.Piratic.background.ignoresSafeArea())
  }

  /// The best on the left and the worst on the right: by height alone the two seasons changed
  /// places when an episode's name came.
  @ViewBuilder
  private func highlights(_ board: EpisodeScoreBoard) -> some View {
    if let highest = board.highest, let cell = board.cell(highest) {
      EpisodeHighlightCard(badge: .highestRated, title: LocalizedStringKey(model.payload.noun.key("EpisodeScores_BestEpisode")),
                           cell: cell, model: model)
        .columnFlow(.leading)
    }
    if let lowest = board.lowest, let cell = board.cell(lowest) {
      EpisodeHighlightCard(badge: .lowestRated, title: LocalizedStringKey(model.payload.noun.key("EpisodeScores_WorstEpisode")),
                           cell: cell, model: model)
        .columnFlow(.trailing)
    }
    if let seasons = board.seasonExtremes {
      SeasonHighlightCard(badge: .highestRated, title: "EpisodeScores_BestSeason", season: seasons.best, model: model)
        .columnFlow(.leading)
      SeasonHighlightCard(badge: .lowestRated, title: "EpisodeScores_WorstSeason", season: seasons.worst, model: model)
        .columnFlow(.trailing)
    }
  }
}

// MARK: - Chart card

private struct EpisodeScoresChartCard: View {
  let board: EpisodeScoreBoard
  let model: EpisodeScoresModel
  @State private var selected: Int?
  @Environment(\.appContext) private var appContext
  @Environment(\.dynamicTypeSize) private var typeSize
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
        EpisodeScoresChart(board: board, noun: model.payload.noun, selected: $selected)
          .frame(height: min(height, 340))
        Text(verbatim: board.seasons.count > 1 ? "EpisodeScores_AxisSeasons".localized
          : "EpisodeScores_AxisEpisodes".localized(model.payload.noun))
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .accessibilityHidden(true)
      }
    }
    .task(id: cell?.position.season) { await loadNames() }
  }

  /// The names of the season the finger rests in; one swept past is not asked for.
  private func loadNames() async {
    guard let season = cell?.position.season else { return }
    try? await Task.sleep(for: .milliseconds(200))
    guard !Task.isCancelled else { return }
    await model.loadDetails(season: season, from: appContext.metadataService)
  }

  /// The series' average; the episode under the pointer or the finger while there is one.
  /// Always two lines, so the chart never moves under the finger.
  private var header: some View {
    let score = cell?.score ?? board.average
    let votes = EpisodeVotesText.string(score.votes)
    // The name has the line to itself: after «6 сезон, 4 серия» a phone had no room for it.
    let name = cell.flatMap { model.name($0.position) }
    let reference = cell.map { model.reference($0.position) }
    let title = name ?? reference ?? "EpisodeScores_Average".localized
    let detail = [cell == nil ? EpisodesLeftText(board.cells.count, noun: model.payload.noun)?.formatted() : name == nil ? nil : reference, votes]
      .compactMap { $0 }.joined(separator: " · ")
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
    return layout {
      EpisodeScoreLabel(score.value)
        .font(.title.weight(.bold))
        .monospacedDigit()
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(.headline)
        Text(verbatim: detail.isEmpty ? " " : detail).font(.subheadline).foregroundStyle(.secondary)
      }
      .lineLimit(typeSize.isAccessibilitySize ? 2 : 1, reservesSpace: true)
      .minimumScaleFactor(0.75)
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
  let cell: EpisodeScoreBoard.Cell
  let model: EpisodeScoresModel
  @Environment(\.appContext) private var appContext
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.displayScale) private var displayScale

  private static let size = CGSize(width: 136, height: 76.5)

  private var stills: [URL] {
    guard model.loaded?.isIMDbNumbered == false else { return [] }
    let position = cell.position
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
    ScoreHighlightCard(badge: badge, title: title, score: cell.score) {
      ScoreHighlightPicture(urls: stills, size: Self.size)
    } details: {
      Text(verbatim: [model.reference(cell.position), model.name(cell.position)].compactMap { $0 }.joined(separator: ": "))
        .font(.headline)
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
      if let date = model.episode(cell.position)?.airDate {
        Text(verbatim: date.formattedForDisplay(.dateTime.day().month(.wide).year()))
          .font(.subheadline)
          .foregroundStyle(.secondary)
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
    // TMDB's poster of a season IMDb counts another way would be another season's.
    let isMisnumbered = model.payload.kinopub == nil && model.loaded?.isIMDbNumbered != false
    let worker = isMisnumbered ? nil : appContext.metadataService.images.seasonPoster(
      itemID: model.payload.kinopub ?? model.payload.item.id, imdb: model.payload.item.imdb,
      width: Int(Self.size.width * displayScale / 100 + 1) * 100, season: season.number)
    return [worker, model.payload.seasons.first { $0.seasonNumber == season.number }?.poster].compactMap { $0 }
  }

  var body: some View {
    ScoreHighlightCard(badge: badge, title: title, score: season.average) {
      ScoreHighlightPicture(urls: posters, size: Self.size)
    } details: {
      Text(verbatim: model.payload.seasonName(season.number))
        .font(.headline)
        .lineLimit(2)
      if let count = EpisodesLeftText(season.cells.count, noun: model.payload.noun)?.formatted() {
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
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let board = loaded.board
    // The largest text has no room for the score and the count side by side.
    let scoreLayout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(spacing: 6))
    BlockCard(.link(value: Route.episodeScores(payload)),
              width: isInRail ? ScoreSummaryMetrics.cardWidth : nil, fillsHeight: isInRail) {
      VStack(alignment: .leading, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: "EpisodeScores_Title".localized(payload.noun))
            .font(ScoreSummaryMetrics.titleFont)
            .foregroundStyle(Color.primary)
          scoreLayout {
            EpisodeScoreLabel(board.average.value)
              .fontWeight(.semibold)
              .foregroundStyle(Color.primary)
            Text(verbatim: EpisodesLeftText(board.cells.count, noun: payload.noun)?.formatted() ?? "")
              .foregroundStyle(Color.secondary)
          }
          .font(TypeScale.detailBody)
        }
        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
        EpisodeScoresChart(board: board, noun: payload.noun, isPlain: true, selected: .constant(nil))
          .frame(minHeight: 72, maxHeight: isInRail ? .infinity : 96)
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
  }
}
#endif
