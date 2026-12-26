//
//  ColumnFlow.swift
//  PiraticUI
//

import SwiftUI

/// Cards of different heights in as many columns as the width reads well in: one on a phone
/// and in a narrow window, two on an iPad or a wide Mac window, three on a very large screen
/// (Sasha, 2026-12-23: «на таком лейауте в две колонки», «иногда и три влезть»).
///
/// The layout decides by the width it is offered, so a page needs no measured state and never
/// draws one column first. In one column the cards stand in their own order. In more, each goes
/// to the shortest column unless `columnFlow(…)` says which side it belongs to, a spanning one
/// takes the whole width under them, and `rank` may move a card up beside another.
public struct ColumnFlow: Layout {
  /// Two columns are as narrow as a phone's one; a third waits for roomier ones.
  static let twoColumnWidth: CGFloat = 340
  static let threeColumnWidth: CGFloat = 480

  public let maximumColumns: Int
  public let spacing: CGFloat
  /// The one height of every card where cards stand side by side, so their rows line up. One
  /// column has no rows: there each card is as tall as it needs. Nil: always as tall as it needs.
  public let rowHeight: CGFloat?

  public init(maximumColumns: Int = 3, spacing: CGFloat = BlockMetrics.spacing, rowHeight: CGFloat? = nil) {
    self.maximumColumns = maximumColumns
    self.spacing = spacing
    self.rowHeight = rowHeight
  }

  public enum Place: Sendable {
    /// The shortest column.
    case any
    /// The first column, the second one.
    case leading, trailing
    /// The whole width, under everything before it.
    case span
  }

  struct Placement: Equatable, Sendable {
    var place: Place = .any
    var rank = 0
  }

  struct PlacementKey: LayoutValueKey {
    static let defaultValue = Placement()
  }

  static func columnCount(width: CGFloat, spacing: CGFloat, maximum: Int) -> Int {
    guard width.isFinite else { return 1 }
    if maximum >= 3, width >= threeColumnWidth * 3 + spacing * 2 { return 3 }
    return maximum >= 2 && width >= twoColumnWidth * 2 + spacing ? 2 : 1
  }

  /// Frames in the original order and the total height. `height(index, width)` measures an item.
  static func frames(_ placements: [Placement], width: CGFloat, spacing: CGFloat, maximum: Int,
                     height: (Int, CGFloat) -> CGFloat) -> (frames: [CGRect], height: CGFloat) {
    var frames = [CGRect](repeating: .zero, count: placements.count)
    let count = columnCount(width: width, spacing: spacing, maximum: maximum)
    let column = (width - spacing * CGFloat(count - 1)) / CGFloat(count)
    // The next free y in each column.
    var next = [CGFloat](repeating: 0, count: count)
    let order = count > 1
      ? placements.indices.sorted { (placements[$0].rank, $0) < (placements[$1].rank, $1) }
      : Array(placements.indices)

    for index in order {
      let place = placements[index].place
      let isSpan = place == .span
      let side = switch place {
      case .leading, .span: 0
      case .trailing: min(1, count - 1)
      // The first of equally short columns.
      case .any: next.indices.min { (next[$0], $0) < (next[$1], $1) } ?? 0
      }
      let y = isSpan ? next.max() ?? 0 : next[side]
      let itemWidth = isSpan ? width : column
      let itemHeight = height(index, itemWidth)
      frames[index] = CGRect(x: CGFloat(side) * (column + spacing), y: y, width: itemWidth, height: itemHeight)
      // An item with nothing to draw takes no gap either.
      guard itemHeight > 0 else { continue }
      if isSpan {
        next = next.map { _ in y + itemHeight + spacing }
      } else {
        next[side] += itemHeight + spacing
      }
    }
    return (frames, max((next.max() ?? 0) - spacing, 0))
  }

  private func frames(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], height: CGFloat) {
    let isRow = Self.columnCount(width: width, spacing: spacing, maximum: maximumColumns) > 1
    return Self.frames(subviews.map { $0[PlacementKey.self] }, width: width, spacing: spacing, maximum: maximumColumns) {
      if isRow, let rowHeight { return rowHeight }
      return subviews[$0].sizeThatFits(ProposedViewSize(width: $1, height: nil)).height
    }
  }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let width = proposal.width, width.isFinite else {
      // Asked for its ideal size: one column of its cards' own widths.
      let ideal = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
      return CGSize(width: ideal, height: frames(subviews, width: ideal).height)
    }
    return CGSize(width: width, height: frames(subviews, width: width).height)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (index, frame) in frames(subviews, width: bounds.width).frames.enumerated() {
      subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                            proposal: ProposedViewSize(frame.size))
    }
  }
}

public extension View {
  /// Where the card goes in a `ColumnFlow` of several columns; one column ignores it.
  func columnFlow(_ place: ColumnFlow.Place, rank: Int = 0) -> some View {
    layoutValue(key: ColumnFlow.PlacementKey.self, value: ColumnFlow.Placement(place: place, rank: rank))
  }
}
