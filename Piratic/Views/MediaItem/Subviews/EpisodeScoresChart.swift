//
//  EpisodeScoresChart.swift
//  Piratic
//
//  Every episode's score as one line, in order, with the series' average across it.
//

import SwiftUI
import Charts
import PiraticMedia
import PiraticUI

#if !os(tvOS)
struct EpisodeScoresChart: View {
  let board: EpisodeScoreBoard
  /// The title page's card: the line alone, without axes.
  var isPlain = false
  /// The episode under the pointer or the finger.
  @Binding var selected: Int?

  /// One episode, worked out before the chart so its marks stay simple to type-check.
  private struct Point: Identifiable {
    let id: Int
    let position: EpisodeScoreBoard.Position
    let score: Double
  }

  /// A number under the axis: a season's in the middle of its episodes or, in a series of
  /// one season, an episode's under its dot.
  struct AxisNumber {
    let middle: Double
    let label: String
  }

  /// Dots on every episode only while they stand apart.
  private static let dottedLimit = 80

  private var points: [Point] {
    board.cells.enumerated().map { Point(id: $0.offset, position: $0.element.position, score: $0.element.score.value) }
  }

  /// The seasons' edges, the last one's end too; none in a series of one season.
  private var edges: [Double] {
    guard board.seasons.count > 1 else { return [] }
    return board.seasons.reduce(into: [-0.5]) { $0.append($0[$0.count - 1] + Double($1.cells.count)) }
  }

  private var numbers: [AxisNumber] {
    let edges = edges
    guard !edges.isEmpty else {
      let cells = board.cells
      // Round numbers in a long season, not whichever happen to fit.
      let step = [1, 5, 10, 20, 50, 100, 200].first { cells.count / $0 <= 15 } ?? 500
      return cells.enumerated().compactMap { index, cell in
        let episode = cell.position.episode
        return episode == 1 || episode % step == 0 ? AxisNumber(middle: Double(index), label: "\(episode)") : nil
      }
    }
    return board.seasons.enumerated().map { index, season in
      AxisNumber(middle: (edges[index] + edges[index + 1]) / 2, label: "\(season.number)")
    }
  }

  var body: some View {
    let points = points
    let last = Double(points.count) - 0.5
    let floor = board.axisFloor
    Chart {
      averageMark
      ForEach(points) { lineMark($0, tint: EpisodeScoreTint.gradient(floor: floor)) }
      if !isPlain {
        if points.count <= Self.dottedLimit {
          ForEach(points) { dotMark($0, size: 22) }
        }
        if let selected, points.indices.contains(selected) {
          selectionMark(points[selected])
          dotMark(points[selected], size: 90)
        }
      }
    }
    .chartXScale(domain: -0.5...last)
    // A little room over a ten, or its dot is cut in half.
    .chartYScale(domain: floor...10.15)
    .chartLegend(.hidden)
    .modifier(Axes(isPlain: isPlain, edges: edges, numbers: numbers, floor: floor))
    .modifier(Selection(isOn: !isPlain, count: points.count, selected: $selected))
    .accessibilityElement(children: isPlain ? .ignore : .contain)
  }

  private var averageMark: some ChartContent {
    RuleMark(y: .value("Average", board.average.value))
      .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
      .foregroundStyle(Color.secondary)
      .accessibilityHidden(true)
  }

  private func lineMark(_ point: Point, tint: LinearGradient) -> some ChartContent {
    LineMark(x: .value("Episode", Double(point.id)), y: .value("Score", point.score))
      .interpolationMethod(.monotone)
      .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
      .foregroundStyle(tint)
      .alignsMarkStylesWithPlotArea()
      .accessibilityLabel(Text(verbatim: EpisodeText(season: point.position.season, number: point.position.episode)
        .accessibilityLabel()))
      .accessibilityValue(Text(verbatim: EpisodeScoreLabel.text(point.score)))
  }

  private func dotMark(_ point: Point, size: CGFloat) -> some ChartContent {
    PointMark(x: .value("Episode", Double(point.id)), y: .value("Score", point.score))
      .symbolSize(size)
      .foregroundStyle(EpisodeScoreTint.color(point.score))
      .accessibilityHidden(true)
  }

  private func selectionMark(_ point: Point) -> some ChartContent {
    RuleMark(x: .value("Episode", Double(point.id)))
      .lineStyle(StrokeStyle(lineWidth: 1))
      .foregroundStyle(Color.primary.opacity(0.35))
      .accessibilityHidden(true)
  }

  // MARK: Axes

  private struct Axes: ViewModifier {
    let isPlain: Bool
    let edges: [Double]
    let numbers: [AxisNumber]
    let floor: Double
    /// The least gap between two season numbers: «1» and «2» must never read as «12».
    @ScaledMetric(relativeTo: .caption) private var labelGap: CGFloat = 4

    func body(content: Content) -> some View {
      if isPlain {
        content.chartXAxis(.hidden).chartYAxis(.hidden)
      } else {
        content
          .chartXAxis {
            if edges.count <= 41 {
              AxisMarks(values: edges) { _ in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
              }
            }
            AxisMarks(values: numbers.map(\.middle)) { value in
              if numbers.indices.contains(value.index) { numberLabel(value) }
            }
          }
          .chartYAxis {
            AxisMarks(position: .leading, values: Array(stride(from: floor, through: 10, by: floor < 4 ? 2 : 1))) { value in
              AxisGridLine().foregroundStyle(Color.primary.opacity(0.12))
              AxisValueLabel {
                Text(verbatim: "\(Int(value.as(Double.self) ?? 0))")
                  .font(.caption)
                  .foregroundStyle(Color.secondary)
              }
            }
          }
      }
    }

    /// The ends keep their numbers first; the rest fill in where they fit. A label starts at
    /// its value whatever anchor it is given, so it steps back by half its width.
    private func numberLabel(_ value: AxisValue) -> some AxisMark {
      let isEnd = value.index == 0 || value.index == numbers.count - 1
      return AxisValueLabel(collisionResolution: .greedy(priority: isEnd ? 1 : 0, minimumSpacing: labelGap),
                            horizontalSpacing: 0) {
        Text(verbatim: numbers[value.index].label)
          .font(.caption)
          .foregroundStyle(Color.secondary)
          .visualEffect { label, frame in label.offset(x: -frame.size.width / 2) }
      }
    }
  }

  // MARK: Selection

  private struct Selection: ViewModifier {
    let isOn: Bool
    let count: Int
    @Binding var selected: Int?

    func body(content: Content) -> some View {
      if isOn {
        content.chartXSelection(value: Binding<Double?>(
          get: { selected.map(Double.init) },
          set: { selected = $0.map { min(max(Int($0.rounded()), 0), count - 1) } }))
      } else {
        content
      }
    }
  }
}
#endif
