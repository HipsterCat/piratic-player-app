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
  var noun: EpisodeNoun = .episode
  /// The title page's card: the line alone, without axes, and in a long series averages of
  /// neighbouring episodes (`EpisodeScoreBoard.overview`).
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
    if isPlain { overview } else { full }
  }

  private var overview: some View {
    let line = board.overview
    let tint = EpisodeScoreTint.gradient(floor: line.axisFloor)
    return Chart {
      averageMark
      ForEach(line.points, id: \.middle) { point in
        scoreLine(x: point.middle, y: point.score, tint: tint)
      }
    }
    .modifier(Scales(count: board.cells.count, floor: line.axisFloor))
    .chartXAxis(.hidden)
    .chartYAxis(.hidden)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(line.isAveraged ? Text("EpisodeScores_Averaged") : Text(verbatim: ""))
  }

  private var full: some View {
    let points = points
    let floor = board.axisFloor
    return Chart {
      averageMark
      ForEach(points) { lineMark($0, tint: EpisodeScoreTint.gradient(floor: floor)) }
      if points.count <= Self.dottedLimit {
        ForEach(points) { dotMark($0, size: 22) }
      }
      if let selected, points.indices.contains(selected) {
        selectionMark(points[selected])
        dotMark(points[selected], size: 90)
      }
    }
    .modifier(Scales(count: points.count, floor: floor))
    .modifier(Axes(edges: edges, numbers: numbers, floor: floor))
    .chartXSelection(value: Binding<Double?>(
      get: { selected.map(Double.init) },
      set: { selected = $0.map { min(max(Int($0.rounded()), 0), points.count - 1) } }))
    .accessibilityElement(children: .contain)
  }

  private struct Scales: ViewModifier {
    let count: Int
    let floor: Double

    func body(content: Content) -> some View {
      content
        .chartXScale(domain: -0.5...(Double(count) - 0.5))
        // A little room over a ten, or its dot is cut in half.
        .chartYScale(domain: floor...10.15)
        .chartLegend(.hidden)
    }
  }

  private var averageMark: some ChartContent {
    RuleMark(y: .value("Average", board.average.value))
      .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
      .foregroundStyle(Color.secondary)
      .accessibilityHidden(true)
  }

  private func lineMark(_ point: Point, tint: LinearGradient) -> some ChartContent {
    scoreLine(x: Double(point.id), y: point.score, tint: tint)
      .accessibilityLabel(Text(verbatim: EpisodeText(season: point.position.season, number: point.position.episode,
                                                        noun: noun)
        .accessibilityLabel()))
      .accessibilityValue(Text(verbatim: EpisodeScoreLabel.text(point.score)))
  }

  private func scoreLine(x: Double, y: Double, tint: LinearGradient) -> some ChartContent {
    LineMark(x: .value("Episode", x), y: .value("Score", y))
      .interpolationMethod(.monotone)
      .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
      .foregroundStyle(tint)
      .alignsMarkStylesWithPlotArea()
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
    let edges: [Double]
    let numbers: [AxisNumber]
    let floor: Double
    /// The numbers' line, and the room one digit takes: «1» and «2» must never read as «12».
    @ScaledMetric(relativeTo: .caption) private var line: CGFloat = 18
    @ScaledMetric(relativeTo: .caption) private var digit: CGFloat = 8

    func body(content: Content) -> some View {
      content
        .chartXAxis {
          if edges.count <= 41 {
            AxisMarks(values: edges) { _ in
              AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
            }
          }
        }
        .chartOverlay { proxy in
          GeometryReader { geometry in
            if let plot = proxy.plotFrame.map({ geometry[$0] }) {
              ForEach(shown(proxy)) { place in
                Text(verbatim: place.label)
                  .font(.caption)
                  .foregroundStyle(Color.secondary)
                  .fixedSize()
                  .position(x: plot.minX + place.x, y: plot.maxY + line / 2 + 2)
              }
            }
          }
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        }
        .padding(.bottom, line + 2)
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

    private struct Place: Identifiable {
      let label: String
      let x: CGFloat
      var id: String { label }
    }

    /// The first and the last number always, those between where they fit. Not the axis' own
    /// labels: they start at their value, and the last one, past the plot's end, was dropped.
    private func shown(_ proxy: ChartProxy) -> [Place] {
      let places = numbers.compactMap { number in proxy.position(forX: number.middle).map { Place(label: number.label, x: $0) } }
      guard let first = places.first, let last = places.last, places.count > 1 else { return places }
      let gap = digit * CGFloat(last.label.count) + digit / 2
      var kept = [first]
      for place in places.dropFirst().dropLast()
      where place.x - kept[kept.count - 1].x >= gap && last.x - place.x >= gap {
        kept.append(place)
      }
      return kept + [last]
    }
  }
}
#endif
