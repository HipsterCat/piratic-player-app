//
//  EpisodeScoresGrid.swift
//  Piratic
//
//  The season × episode grid: a column per season under its number and average, a row per
//  episode, each cell printed with its score over the score's colour. The episode numbers
//  stay put while the seasons scroll sideways. A season longer than a column reads in
//  (a daily show, a long anime) is laid out in rows of ten instead.
//

import SwiftUI
import PiraticMedia
import PiraticUI

#if !os(tvOS)
struct EpisodeScoresGrid: View {
  let board: EpisodeScoreBoard
  let model: EpisodeScoresModel

  @State private var selected: EpisodeScoreBoard.Position?
  @State private var width: CGFloat = 0

  private typealias M = CellMetrics

  /// Follows the text, so a score is never cut at a large size.
  private struct CellMetrics: DynamicProperty {
    @ScaledMetric(relativeTo: .footnote) var cellWidth: CGFloat = 42
    @ScaledMetric(relativeTo: .footnote) var cellHeight: CGFloat = 32
    @ScaledMetric(relativeTo: .footnote) var numberWidth: CGFloat = 26
    @ScaledMetric(relativeTo: .footnote) var rangeWidth: CGFloat = 58
    static let widestCell: CGFloat = 160
    static let gap: CGFloat = 3
    /// How far a mark hangs over its cell's corner: the scroll view would cut the last one's.
    static let markOverhang: CGFloat = 4
  }

  private var metrics = CellMetrics()

  init(board: EpisodeScoreBoard, model: EpisodeScoresModel) {
    self.board = board
    self.model = model
  }

  private var extremes: (best: Int, worst: Int)? {
    board.seasonExtremes.map { ($0.best.number, $0.worst.number) }
  }

  var body: some View {
    Group {
      if board.longestSeason > EpisodeScoreBoard.longestColumn {
        longSeasons
      } else {
        columns
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width = $0 }
  }

  // MARK: Columns

  /// The seasons share the width where they all fit, up to a cell no wider than it is worth.
  private var columnWidth: CGFloat {
    let count = CGFloat(board.seasons.count)
    let room = (width - metrics.numberWidth - M.gap * count - M.markOverhang) / count
    return min(max(room.rounded(.down), metrics.cellWidth), M.widestCell)
  }

  private var columns: some View {
    let rows = Array(1...max(board.longestSeason, 1))
    let extremes = extremes
    return HStack(alignment: .top, spacing: M.gap) {
      VStack(spacing: M.gap) {
        Color.clear.frame(height: metrics.cellHeight)
        Text("EpisodeScores_AverageShort")
          .minimumScaleFactor(0.7)
          .frame(height: metrics.cellHeight)
        ForEach(rows, id: \.self) { row in
          Text(verbatim: "\(row)").frame(height: metrics.cellHeight)
        }
      }
      .font(.footnote.monospacedDigit())
      .lineLimit(1)
      .foregroundStyle(.secondary)
      .frame(width: metrics.numberWidth)
      .accessibilityHidden(true)
      ScrollView(.horizontal) {
        LazyHStack(alignment: .top, spacing: M.gap) {
          ForEach(board.seasons) { season in
            column(season, rows: rows, extremes: extremes)
          }
        }
        .padding(.trailing, M.markOverhang)
      }
      .scrollIndicators(.automatic)
      .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      // A lazy row takes any height it is given; the rows' own is known.
      .frame(height: (metrics.cellHeight + M.gap) * CGFloat(rows.count + 2) - M.gap)
    }
  }

  private func column(_ season: EpisodeScoreBoard.Season, rows: [Int], extremes: (best: Int, worst: Int)?) -> some View {
    let cells = Dictionary(season.cells.map { ($0.position.episode, $0) }, uniquingKeysWith: { first, _ in first })
    return VStack(spacing: M.gap) {
      Text(verbatim: "\(season.number)")
        .font(.footnote.weight(.semibold).monospacedDigit())
        .frame(height: metrics.cellHeight)
        .accessibilityLabel(Text(verbatim: SeasonText(season.number).formatted(.long)))
        .accessibilityAddTraits(.isHeader)
      average(season, extremes: extremes)
        .frame(height: metrics.cellHeight)
      ForEach(rows, id: \.self) { row in
        if let cell = cells[row] {
          scoreCell(cell)
        } else {
          Color.clear.frame(height: metrics.cellHeight)
        }
      }
    }
    .frame(width: columnWidth)
  }

  /// The season's average: outlined, so it does not read as one more episode.
  private func average(_ season: EpisodeScoreBoard.Season, extremes: (best: Int, worst: Int)?) -> some View {
    let value = season.average.value
    return Text(verbatim: EpisodeScoreLabel.text(value))
      .font(.footnote.weight(.semibold).monospacedDigit())
      .lineLimit(1)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .overlay {
        EpisodeScoreCell.shape.strokeBorder(EpisodeScoreTint.color(value), lineWidth: 2)
      }
      .overlay(alignment: .topTrailing) {
        if let extremes {
          if season.number == extremes.best { EpisodeScoreMark(.highestRated) }
          if season.number == extremes.worst { EpisodeScoreMark(.lowestRated) }
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("EpisodeScores_Average"))
      .accessibilityValue(Text(verbatim: EpisodeScoreLabel.text(value)))
  }

  private func scoreCell(_ cell: EpisodeScoreBoard.Cell) -> some View {
    EpisodeScoreCell(cell: cell,
                     badge: board.highest == cell.position ? .highestRated
                       : board.lowest == cell.position ? .lowestRated : nil,
                     height: metrics.cellHeight,
                     model: model,
                     selected: $selected)
  }

  // MARK: Long seasons

  /// Ten to a row, or five where ten do not fit.
  private var perRow: Int {
    let room = width - metrics.rangeWidth
    return room >= (metrics.cellWidth * 0.75 + M.gap) * 10 ? 10 : 5
  }

  private struct Row: Identifiable {
    let season: Int
    let first: Int
    var id: String { "\(season)-\(first)" }
  }

  private var longSeasons: some View {
    let perRow = perRow
    let extremes = extremes
    return LazyVStack(alignment: .leading, spacing: M.gap) {
      ForEach(board.seasons) { season in
        if board.seasons.count > 1 {
          HStack(spacing: 10) {
            Text(verbatim: model.payload.seasonName(season.number))
              .font(.headline)
            average(season, extremes: extremes)
              .frame(width: metrics.cellWidth * 1.3, height: metrics.cellHeight)
          }
          .padding(.top, season.id == board.seasons.first?.id ? 0 : 14)
          .padding(.bottom, 4)
        }
        ForEach(rows(of: season, perRow: perRow)) { row in
          longRow(row, of: season, perRow: perRow)
        }
      }
    }
  }

  private func rows(of season: EpisodeScoreBoard.Season, perRow: Int) -> [Row] {
    let starts = Set(season.cells.map { ($0.position.episode - 1) / perRow * perRow + 1 })
    return starts.sorted().map { Row(season: season.number, first: $0) }
  }

  private func longRow(_ row: Row, of season: EpisodeScoreBoard.Season, perRow: Int) -> some View {
    let numbers = row.first..<(row.first + perRow)
    let cells = Dictionary(season.cells.filter { numbers.contains($0.position.episode) }.map { ($0.position.episode, $0) },
                           uniquingKeysWith: { first, _ in first })
    return HStack(spacing: M.gap) {
      Text(verbatim: "\(row.first)–\(row.first + perRow - 1)")
        .font(.caption.monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .foregroundStyle(.secondary)
        .frame(width: metrics.rangeWidth - 6, alignment: .trailing)
        .padding(.trailing, 3)
        .accessibilityHidden(true)
      ForEach(numbers, id: \.self) { number in
        if let cell = cells[number] {
          scoreCell(cell)
        } else {
          Color.clear.frame(height: metrics.cellHeight)
        }
      }
    }
    .frame(maxWidth: metrics.rangeWidth + (M.widestCell + M.gap) * CGFloat(perRow), alignment: .leading)
  }
}

// MARK: - Cell

/// One episode's score. Pressed, it says which episode that is.
private struct EpisodeScoreCell: View {
  let cell: EpisodeScoreBoard.Cell
  let badge: EpisodeListBadge?
  let height: CGFloat
  let model: EpisodeScoresModel
  @Binding var selected: EpisodeScoreBoard.Position?

  static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

  private var isSelected: Binding<Bool> {
    Binding { selected == cell.position } set: { shown in
      if shown {
        selected = cell.position
      } else if selected == cell.position {
        selected = nil
      }
    }
  }

  var body: some View {
    Button { selected = cell.position } label: {
      Text(verbatim: EpisodeScoreLabel.text(cell.score.value))
        .font(.footnote.weight(.medium).monospacedDigit())
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        // The colours are the same bright ones in Light and Dark.
        .foregroundStyle(.black)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(EpisodeScoreTint.color(cell.score.value), in: Self.shape)
        .overlay(alignment: .topTrailing) {
          if let badge { EpisodeScoreMark(badge) }
        }
        .contentShape(Self.shape)
    }
    .buttonStyle(CardPressStyle())
    .popover(isPresented: isSelected) {
      EpisodeScoreDetails(cell: cell, badge: badge, model: model)
        .presentationCompactAdaptation(.popover)
        // Glass took the cells' colours, and the grey text was lost on them. The `.background`
        // style is still see-through in Dark; the colour is not.
        .presentationBackground(Color.Piratic.background)
    }
    .accessibilityLabel(Text(verbatim: model.reference(cell.position)))
    .accessibilityValue(Text(verbatim: EpisodeScoreLabel.text(cell.score.value)))
  }
}

/// The episode list's best and worst marks, small enough for a cell's corner.
private struct EpisodeScoreMark: View {
  let badge: EpisodeListBadge

  init(_ badge: EpisodeListBadge) { self.badge = badge }

  var body: some View {
    Image(systemName: badge == .highestRated ? "trophy.fill" : "hand.thumbsdown.fill")
      .font(.caption2)
      .imageScale(.small)
      .foregroundStyle(badge == .highestRated ? .black : .white)
      .padding(2)
      .background(badge == .highestRated ? Color.yellow : Color.red, in: Circle())
      .overlay { Circle().strokeBorder(.background, lineWidth: 1) }
      .offset(x: 3, y: -4)
      .accessibilityLabel(Text(badge == .highestRated ? "EpisodeList_HighestRated" : "EpisodeList_LowestRated"))
  }
}

/// What a pressed cell says: the episode, its date and its score.
private struct EpisodeScoreDetails: View {
  let cell: EpisodeScoreBoard.Cell
  let badge: EpisodeListBadge?
  let model: EpisodeScoresModel
  @Environment(\.appContext) private var appContext

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let badge { EpisodeListBadgeView(badge) }
      Text(verbatim: model.reference(cell.position))
        .font(.subheadline)
        .foregroundStyle(.secondary)
      if let name = model.name(cell.position) {
        Text(verbatim: name)
          .font(.headline)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let date = model.episode(cell.position)?.airDate {
        Text(verbatim: date.formattedForDisplay(.dateTime.day().month(.wide).year()))
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      EpisodeScoreLine(score: cell.score)
    }
    // A popover blends the system's grey as on glass, too faint over a solid colour.
    .foregroundStyle(Color.primary, Color.primary.opacity(0.65))
    .padding()
    .frame(minWidth: 180, maxWidth: 300, alignment: .leading)
    .task { await model.loadDetails(season: cell.position.season, from: appContext.metadataService) }
  }
}

/// «★ 9.9 · 318K оценок».
struct EpisodeScoreLine: View {
  let score: EpisodeScore
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 6))
    layout {
      EpisodeScoreLabel(score.value).fontWeight(.semibold)
      if let votes = EpisodeVotesText.string(score.votes) {
        Text(verbatim: votes).foregroundStyle(.secondary)
      }
    }
    .font(.subheadline)
    .lineLimit(1)
  }
}
#endif
