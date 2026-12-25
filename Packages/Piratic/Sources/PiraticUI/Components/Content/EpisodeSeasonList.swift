//
//  EpisodeSeasonList.swift
//  PiraticUI
//
//  Seasons and their episodes as one list: a rounded block per season (its poster, name,
//  years and count, a mark for all of it), the episodes under it, each block folding down
//  to its head. One look for the three places that list episodes — all episodes of a
//  series, picking what to download, «Загружено» (Sasha, 2026-12-23: «серии с сезонами
//  очень похожи (и должны быть…) на наш список при загрузке и в загрузках»). What a row
//  does and what trails it is the caller's.
//
//  iPhone / iPad: the system's inset grouped list. Mac: its plain list with the blocks
//  drawn behind the rows, since the Mac's list has no such style; rows stay list rows, so
//  swipes work on both.
//

import SwiftUI

#if !os(tvOS)

// MARK: - Model

/// One block of the list: a season, a downloaded series, or rows with no head of their own.
public struct EpisodeListBlock<Row: Identifiable>: Identifiable where Row.ID == String {
  public let id: String
  public let title: String
  public let subtitle: String?
  /// The head's picture: the first that loads.
  public let posters: [URL]
  public let rows: [Row]
  /// Off: the rows alone (films in «Загружено»), nothing to fold.
  public let showsHeader: Bool

  public init(id: String, title: String, subtitle: String? = nil, posters: [URL] = [],
              rows: [Row], showsHeader: Bool = true) {
    self.id = id
    self.title = title
    self.subtitle = subtitle
    self.posters = posters
    self.rows = rows
    self.showsHeader = showsHeader
  }
}

/// Where the list is asked to go: a block or a row, by id.
public struct EpisodeListTarget: Equatable {
  public let id: String
  private let request = UUID()
  public init(_ id: String) { self.id = id }
}

public enum EpisodeListMetrics {
  /// Around a row's content, inside its block.
  public static let rowInsets = EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12)
  /// Between the picture and the text.
  public static let pictureSpacing: CGFloat = 12
  /// The picture is what a row is read by: as wide as the text beside it can spare.
#if os(macOS)
  public static let pictureWidth: CGFloat = 150
#else
  public static let pictureWidth: CGFloat = 120
#endif
  /// The Mac's blocks; iOS has the system's.
  static let blockCornerRadius: CGFloat = 14
  static let blockSpacing: CGFloat = 16
  /// Between the sheet's bar and the first block.
  static let topMargin: CGFloat = 8
  /// A sheet's side margin on the Mac, as every picker sheet's.
  static let sheetMargin: CGFloat = 16
  /// A trailing mark or control, whatever it is.
  public static let markSide: CGFloat = 26
  /// A finger's room around a mark.
  public static let markTouchInset: CGFloat = 9
}

/// The list's side margin on the Mac. iOS keeps the inset grouped list's own.
public enum EpisodeListMargin {
  case sheet
  /// The window's scene padding, where the card grids stand.
  case page
}

// MARK: - List

public struct EpisodeBlockList<Row: Identifiable, Top: View, RowContent: View,
                               Trailing: View, BlockMenu: View>: View where Row.ID == String {
  private let blocks: [EpisodeListBlock<Row>]
  @Binding private var collapsed: Set<String>
  @Binding private var target: EpisodeListTarget?
  private let initialID: String?
  private let margin: EpisodeListMargin
  private let top: Top
  private let row: (Row) -> RowContent
  private let trailing: (EpisodeListBlock<Row>) -> Trailing
  private let menu: (EpisodeListBlock<Row>) -> BlockMenu

#if os(macOS)
  /// The row under the pointer: lit, its separators gone.
  @State private var hovered: String?
  @State private var listFrame: CGRect = .zero
  @State private var cellInset = EdgeInsets()
#endif

  /// - Parameters:
  ///   - initialID: the block or row the list opens on.
  ///   - top: rows above the blocks (a note, tips), on the page itself.
  ///   - trailing: a block's own mark or button.
  ///   - menu: a block head's long press / right click.
  public init(blocks: [EpisodeListBlock<Row>],
              collapsed: Binding<Set<String>>,
              target: Binding<EpisodeListTarget?> = .constant(nil),
              initialID: String? = nil,
              margin: EpisodeListMargin = .sheet,
              @ViewBuilder top: () -> Top = { EmptyView() },
              @ViewBuilder row: @escaping (Row) -> RowContent,
              @ViewBuilder trailing: @escaping (EpisodeListBlock<Row>) -> Trailing,
              @ViewBuilder menu: @escaping (EpisodeListBlock<Row>) -> BlockMenu) {
    self.blocks = blocks
    self._collapsed = collapsed
    self._target = target
    self.initialID = initialID
    self.margin = margin
    self.top = top()
    self.row = row
    self.trailing = trailing
    self.menu = menu
  }

  public var body: some View {
    ScrollViewReader { proxy in
      List {
        if Top.self != EmptyView.self {
          Section {
            top
              .listRowBackground(Color.clear)
              .listRowSeparator(.hidden)
              .modifier(topCell)
          }
        }
        ForEach(blocks) { block in
          Section { cells(of: block) }
#if os(macOS)
            // The blocks draw their own: the table's ran past the plate to the list's edge.
            .listSectionSeparator(.hidden)
#endif
        }
      }
      .modifier(ListLook())
      // The note and the tips are rows that are often empty: at the system's 44 pt minimum
      // they left a gap (Sasha, 2026-12-13).
      .environment(\.defaultMinListRowHeight, 0)
#if os(macOS)
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { listFrame = $0 }
#endif
      .onChange(of: target) { _, new in
        guard let new else { return }
        target = nil
        go(to: new.id, proxy: proxy, animated: true)
      }
      .task {
        guard let initialID else { return }
        go(to: initialID, proxy: proxy, animated: false)
      }
    }
  }

  @ViewBuilder
  private func cells(of block: EpisodeListBlock<Row>) -> some View {
    let folded = block.showsHeader && collapsed.contains(block.id)
    let rows = folded ? [] : block.rows
    let nextIDs = Dictionary(zip(rows, rows.dropFirst()).map { ($0.id, $1.id) }, uniquingKeysWith: { first, _ in first })
    if block.showsHeader {
      EpisodeBlockHeader(title: block.title, subtitle: block.subtitle, posters: block.posters,
                         isCollapsed: folded, canCollapse: !block.rows.isEmpty,
                         toggle: { toggle(block.id) }) {
        trailing(block)
      }
      .contextMenu { DeferredMenuContent { menu(block) } }
      .modifier(cell(id: Self.headerID(block.id), in: block, next: rows.first?.id,
                     isFirst: true, isLast: rows.isEmpty, separatorInset: 0))
      .id(Self.headerID(block.id))
    }
    ForEach(rows) { item in
      row(item)
        .modifier(cell(id: item.id, in: block, next: nextIDs[item.id],
                       isFirst: !block.showsHeader && item.id == rows.first?.id,
                       isLast: item.id == rows.last?.id,
                       separatorInset: EpisodeListMetrics.pictureWidth + EpisodeListMetrics.pictureSpacing))
        .id(item.id)
    }
  }

  private static func headerID(_ blockID: String) -> String { "head-\(blockID)" }

  private func toggle(_ id: String) {
    withAnimation(.snappy(duration: 0.3)) {
      if collapsed.remove(id) == nil { collapsed.insert(id) }
    }
  }

  /// Opens the block a row is folded in first.
  private func go(to id: String, proxy: ScrollViewProxy, animated: Bool) {
    let isBlock = blocks.contains { $0.id == id }
    // Opened on one of the first cells it is there already, with the margin over the list.
    if !animated, isAtTop(id) { return }
    if let holder = blocks.first(where: { block in
      block.id == id || block.rows.contains { $0.id == id }
    }), collapsed.contains(holder.id) {
      collapsed.remove(holder.id)
    }
    let anchorID = isBlock ? Self.headerID(id) : id
    Task { @MainActor in
      // The rows of a block just opened, or of a list just shown, are in place first.
      try? await Task.sleep(for: .milliseconds(50))
      withAnimation(animated ? .smooth(duration: 0.35) : nil) {
        // A block stops a little short of the bar, as the first one stands.
        proxy.scrollTo(anchorID, anchor: isBlock ? UnitPoint(x: 0.5, y: 0.012) : .center)
      }
    }
  }

  /// Among the cells every sheet shows unscrolled.
  private func isAtTop(_ id: String) -> Bool {
    let cells = blocks.prefix(3).flatMap { block in
      (block.showsHeader ? [block.id] : [])
        + (block.showsHeader && collapsed.contains(block.id) ? [] : block.rows.prefix(3).map(\.id))
    }
    return cells.prefix(3).contains(id)
  }

  // MARK: Cells

  /// - Parameter next: the cell below in the block, which shares this one's separator.
  private func cell(id: String, in block: EpisodeListBlock<Row>, next: String?,
                    isFirst: Bool, isLast: Bool, separatorInset: CGFloat) -> some ViewModifier {
#if os(macOS)
    MacBlockCell(id: id, next: next, isFirst: isFirst, isLast: isLast,
                 gap: isFirst ? gap(above: block) : 0,
                 bottomGap: isLast && block.id == blocks.last?.id ? EpisodeListMetrics.sheetMargin : 0,
                 separatorInset: separatorInset, margin: margin, list: listFrame,
                 hovered: $hovered, cellInset: $cellInset)
#else
    SystemBlockCell()
#endif
  }

#if os(macOS)
  /// A sheet's first block stands off the bar over it, as iOS's does.
  private func gap(above block: EpisodeListBlock<Row>) -> CGFloat {
    guard block.id == blocks.first?.id else { return EpisodeListMetrics.blockSpacing }
    return margin == .sheet && Top.self == EmptyView.self ? EpisodeListMetrics.topMargin : 0
  }
#endif

  private var topCell: some ViewModifier {
#if os(macOS)
    MacListMargin(margin: margin, list: listFrame, cellInset: $cellInset, measures: false)
#else
    PlainTopCell()
#endif
  }
}

private struct ListLook: ViewModifier {
  func body(content: Content) -> some View {
#if os(macOS)
    content.listStyle(.plain).scrollContentBackground(.hidden)
#else
    content
      .listStyle(.insetGrouped)
      .listSectionSpacing(16)
      // The first block stands under the bar as the blocks do under each other.
      .contentMargins(.top, EpisodeListMetrics.topMargin, for: .scrollContent)
#endif
  }
}

#if os(macOS)
/// A row of a block on the Mac: the piece of the block behind it, the hairline to the next
/// row from the text's edge, the light under the pointer.
private struct MacBlockCell: ViewModifier {
  let id: String
  let next: String?
  let isFirst: Bool
  let isLast: Bool
  /// Above the block, outside its plate.
  let gap: CGFloat
  /// Below the last block: it ends off the sheet's edge, as far as it stands from the sides.
  let bottomGap: CGFloat
  let separatorInset: CGFloat
  let margin: EpisodeListMargin
  let list: CGRect
  @Binding var hovered: String?
  @Binding var cellInset: EdgeInsets

  private var isLit: Bool { hovered == id }
  /// Neither over nor under the lit row, as in the system's lists.
  private var showsSeparator: Bool { !isLit && (next == nil || hovered != next) }

  func body(content: Content) -> some View {
    let radius = EpisodeListMetrics.blockCornerRadius
    let piece = UnevenRoundedRectangle(topLeadingRadius: isFirst ? radius : 0,
                                       bottomLeadingRadius: isLast ? radius : 0,
                                       bottomTrailingRadius: isLast ? radius : 0,
                                       topTrailingRadius: isFirst ? radius : 0,
                                       style: .continuous)
    content
      .environment(\.episodeListRowIsLit, isLit)
      .padding(EpisodeListMetrics.rowInsets)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background { piece.fill(.fill.quaternary) }
      .background { piece.fill(.primary.opacity(isLit ? 0.05 : 0)) }
      .overlay(alignment: .bottom) {
        if !isLast {
          Divider()
            .padding(.leading, EpisodeListMetrics.rowInsets.leading + separatorInset)
            .padding(.trailing, EpisodeListMetrics.rowInsets.trailing)
            .opacity(showsSeparator ? 1 : 0)
        }
      }
      .contentShape(Rectangle())
      .onHover { inside in
        if inside { hovered = id } else if hovered == id { hovered = nil }
      }
      .macRowMenuRing(in: piece)
      .padding(.top, gap)
      .padding(.bottom, bottomGap)
      .modifier(MacListMargin(margin: margin, list: list, cellInset: $cellInset, measures: true))
      .macRowMenuOnlyOnPlate()
      .listRowSeparator(.hidden)
      .listRowSeparatorTint(.clear)
  }
}

/// Rows on the margin the list was given: the Mac's table lays its cells some way in from
/// its sides, which no row inset takes away, so that is measured and taken off.
private struct MacListMargin: ViewModifier {
  let margin: EpisodeListMargin
  let list: CGRect
  @Binding var cellInset: EdgeInsets
  /// The note and the tips are often empty: they only read what the rows measured.
  let measures: Bool
  /// The window's scene padding, read off a probe: the system's margin, not a number of ours.
  @State private var scenePadding: CGFloat = 0

  func body(content: Content) -> some View {
    let wanted = margin == .page ? scenePadding : EpisodeListMetrics.sheetMargin
    let leading = max(0, wanted - cellInset.leading)
    let trailing = max(0, wanted - cellInset.trailing)
    content
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { row in
        guard measures, list.width > 0 else { return }
        let inset = EdgeInsets(top: 0, leading: max(0, (row.minX - list.minX - leading).rounded()),
                               bottom: 0, trailing: max(0, (list.maxX - row.maxX - trailing).rounded()))
        if inset != cellInset { cellInset = inset }
      }
      .background {
        if margin == .page {
          Color.clear.frame(width: 0, height: 0)
            .scenePadding(.horizontal)
            .onGeometryChange(for: CGFloat.self) { $0.size.width / 2 } action: { scenePadding = $0 }
            .hidden()
        }
      }
      .listRowInsets(EdgeInsets(top: 0, leading: leading, bottom: 0, trailing: trailing))
  }
}
#else
private struct SystemBlockCell: ViewModifier {
  func body(content: Content) -> some View {
    content.listRowInsets(EpisodeListMetrics.rowInsets)
  }
}

private struct PlainTopCell: ViewModifier {
  func body(content: Content) -> some View {
    content.listRowInsets(EdgeInsets())
  }
}
#endif

public extension EnvironmentValues {
  /// The row of an `EpisodeBlockList` under the pointer (Mac).
  @Entry var episodeListRowIsLit = false
}

// MARK: - Block head

/// Poster, name with its chevron, years and count; pressing it folds the block. The
/// trailing mark is a control of its own.
private struct EpisodeBlockHeader<Trailing: View>: View {
  let title: String
  let subtitle: String?
  let posters: [URL]
  let isCollapsed: Bool
  let canCollapse: Bool
  let toggle: () -> Void
  @ViewBuilder let trailing: () -> Trailing

  @ScaledMetric(relativeTo: .headline) private var artWidth: CGFloat = 46

  var body: some View {
    HStack(spacing: EpisodeListMetrics.pictureSpacing) {
      Button(action: toggle) {
        HStack(spacing: EpisodeListMetrics.pictureSpacing) {
          picture
            .frame(width: artWidth, height: artWidth * 3 / 2)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .piraticGlassRim(in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(verbatim: title)
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.Piratic.text)
                .multilineTextAlignment(.leading)
              if canCollapse {
                Image(systemName: "chevron.down")
                  .font(.footnote.weight(.semibold))
                  .foregroundStyle(.tertiary)
                  .rotationEffect(.degrees(isCollapsed ? -90 : 0))
                  .accessibilityHidden(true)
              }
            }
            if let subtitle {
              Text(verbatim: subtitle)
                .font(.subheadline)
                .foregroundStyle(Color.Piratic.subtitle)
                .multilineTextAlignment(.leading)
                .contentTransition(.opacity)
            }
          }
          Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .disabled(!canCollapse)
      .accessibilityAddTraits(.isHeader)
      .accessibilityValue(canCollapse
        ? Text(isCollapsed ? "EpisodeList_Collapsed" : "EpisodeList_Expanded", bundle: .main) : Text(verbatim: ""))
      trailing()
    }
#if os(iOS) || os(visionOS)
    .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
#endif
  }

  private var picture: some View {
    ZStack {
      ArtworkPlate()
      FallbackRemoteImage(urls: posters,
                          size: CGSize(width: artWidth, height: artWidth * 3 / 2))
    }
  }
}

// MARK: - Row

/// What stands out about an episode, over its name.
public enum EpisodeListBadge: String, Hashable, Sendable, CaseIterable, Identifiable {
  case highestRated
  case lowestRated
  case seasonFinale

  public var id: String { rawValue }

  var title: LocalizedStringKey {
    switch self {
    case .highestRated: "EpisodeList_HighestRated"
    case .lowestRated: "EpisodeList_LowestRated"
    case .seasonFinale: "EpisodeList_SeasonFinale"
    }
  }

  var systemImage: String? {
    switch self {
    case .highestRated: "trophy.fill"
    case .lowestRated: "hand.thumbsdown.fill"
    case .seasonFinale: nil
    }
  }
}

public struct EpisodeListBadgeView: View {
  let badge: EpisodeListBadge

  public init(_ badge: EpisodeListBadge) { self.badge = badge }

  public var body: some View {
    HStack(spacing: 3) {
      if let image = badge.systemImage {
        Image(systemName: image).imageScale(.small)
      }
      Text(badge.title, bundle: .main)
    }
    .font(.caption2.weight(.semibold))
    .lineLimit(1)
    .fixedSize()
    .foregroundStyle(ink)
    .padding(.horizontal, 7)
    .padding(.vertical, 2)
    .background(plate, in: Capsule())
  }

  /// Black on the system's yellow, white on its red: both read in Light and Dark.
  private var ink: AnyShapeStyle {
    switch badge {
    case .highestRated: AnyShapeStyle(.black)
    case .lowestRated: AnyShapeStyle(.white)
    case .seasonFinale: AnyShapeStyle(.primary)
    }
  }

  private var plate: AnyShapeStyle {
    switch badge {
    case .highestRated: AnyShapeStyle(.yellow)
    case .lowestRated: AnyShapeStyle(.red)
    case .seasonFinale: AnyShapeStyle(.fill.secondary)
    }
  }
}

/// One episode: its still, the badges, number and name, the date, the score and runtime,
/// and whatever trails it. At the accessibility text sizes the still stands over the text.
public struct EpisodeListRow<Picture: View, Detail: View, Trailing: View>: View {
  private let badges: [EpisodeListBadge]
  private let eyebrow: String?
  private let title: String
  private let date: String?
  private let score: Double?
  private let runtime: String?
  private let onPicture: (() -> Void)?
  private let onText: (() -> Void)?
  private let picture: Picture
  private let detail: Detail
  private let trailing: Trailing

  @Environment(\.dynamicTypeSize) private var typeSize

  /// - Parameters:
  ///   - score: 0…10, every service's together (`EpisodeScore`).
  ///   - detail: a line in place of the score and runtime (a download's size, its progress).
  ///   - onPicture / onText: the halves' own presses; nil leaves the press to the row.
  public init(badges: [EpisodeListBadge] = [], eyebrow: String? = nil, title: String,
              date: String? = nil, score: Double? = nil, runtime: String? = nil,
              onPicture: (() -> Void)? = nil, onText: (() -> Void)? = nil,
              @ViewBuilder picture: () -> Picture,
              @ViewBuilder detail: () -> Detail = { EmptyView() },
              @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
    self.badges = badges
    self.eyebrow = eyebrow
    self.title = title
    self.date = date
    self.score = score
    self.runtime = runtime
    self.onPicture = onPicture
    self.onText = onText
    self.picture = picture()
    self.detail = detail()
    self.trailing = trailing()
  }

  public var body: some View {
    HStack(spacing: EpisodeListMetrics.pictureSpacing) {
      if typeSize.isAccessibilitySize {
        VStack(alignment: .leading, spacing: 8) {
          still
          text
        }
      } else {
        still
        text
      }
      trailing
    }
#if os(iOS) || os(visionOS)
    .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
#endif
  }

  @ViewBuilder
  private var still: some View {
    // Over the text it has the row's width, and a still small beside huge letters says nothing.
    let shown = picture.frame(width: EpisodeListMetrics.pictureWidth * (typeSize.isAccessibilitySize ? 1.8 : 1))
    if let onPicture {
      Button(action: onPicture) { shown.contentShape(Rectangle()) }
        .buttonStyle(.plain)
    } else {
      shown
    }
  }

  @ViewBuilder
  private var text: some View {
    if let onText {
      Button(action: onText) { lines.contentShape(Rectangle()) }
        .buttonStyle(.plain)
#if os(iOS) || os(visionOS)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
#endif
    } else {
      lines
#if os(iOS) || os(visionOS)
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
#endif
    }
  }

  private var lines: some View {
    VStack(alignment: .leading, spacing: 2) {
      if !badges.isEmpty {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 4) { badgeViews }
          VStack(alignment: .leading, spacing: 3) { badgeViews }
        }
        .padding(.bottom, 1)
      }
      if let eyebrow {
        Text(verbatim: eyebrow)
          .font(.caption)
          .foregroundStyle(Color.Piratic.subtitle)
          .lineLimit(1)
      }
      Text(verbatim: title)
        .font(.body)
        .foregroundStyle(Color.Piratic.text)
        .lineLimit(2)
        .multilineTextAlignment(.leading)
      if let date {
        Text(verbatim: date)
          .font(.subheadline)
          .foregroundStyle(Color.Piratic.subtitle)
          .lineLimit(1)
      }
      if Detail.self != EmptyView.self {
        detail
      } else {
        facts
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var badgeViews: some View {
    ForEach(badges) { EpisodeListBadgeView($0) }
  }

  /// «★ 8.4 · 58 мин».
  @ViewBuilder
  private var facts: some View {
    if score != nil || runtime != nil {
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        if let score { EpisodeScoreLabel(score).fixedSize() }
        if score != nil, runtime != nil { Text(verbatim: "·") }
        if let runtime { Text(verbatim: runtime) }
      }
      .font(.subheadline)
      .foregroundStyle(Color.Piratic.subtitle)
      .lineLimit(1)
    }
  }
}

// MARK: - Marks

/// Where the viewing of an episode, or of a whole season, stands: the row's trailing mark.
public enum EpisodeListMark: Equatable {
  case watched
  case unwatched
  /// 0…1: a place mid-way, or the watched part of a season.
  case partly(Double)
  /// Not out yet.
  case upcoming
}

public struct EpisodeListMarkView: View {
  let mark: EpisodeListMark
  @ScaledMetric(relativeTo: .body) private var side = EpisodeListMetrics.markSide

  public init(_ mark: EpisodeListMark) { self.mark = mark }

  public var body: some View {
    ZStack {
      switch mark {
      case .watched:
        Circle().fill(.fill.secondary)
        glyph("checkmark").foregroundStyle(.primary)
      case .unwatched:
        Circle().strokeBorder(.secondary.opacity(0.4), lineWidth: 1.5)
      case .partly(let fraction):
        CircularProgressRing(progress: fraction, lineWidth: 2.5, color: .primary,
                             track: .secondary.opacity(0.3))
          .padding(1.25)
      case .upcoming: glyph("clock").foregroundStyle(.secondary)
      }
    }
    .frame(width: side, height: side)
    // A finger's room around it, without moving the row.
    .contentShape(Rectangle().inset(by: -EpisodeListMetrics.markTouchInset))
    .animation(.easeOut(duration: 0.2), value: mark)
  }

  private func glyph(_ name: String) -> some View {
    Image(systemName: name)
      .font(.system(size: side * (name == "checkmark" ? 0.45 : 0.62), weight: .semibold))
  }
}

// MARK: - Bottom bar

/// The list's floating controls: «Перейти к…» and «Свернуть все», glass circles with their
/// words under them.
public struct EpisodeListBar<GoTo: View>: View {
  private let isAllCollapsed: Bool
  private let toggleAll: (() -> Void)?
  private let goTo: GoTo

  /// - Parameter toggleAll: nil with nothing to fold (one block).
  public init(isAllCollapsed: Bool, toggleAll: (() -> Void)?, @ViewBuilder goTo: () -> GoTo) {
    self.isAllCollapsed = isAllCollapsed
    self.toggleAll = toggleAll
    self.goTo = goTo()
  }

  @ScaledMetric(relativeTo: .title3) private var glyphSide: CGFloat = 24

  public var body: some View {
    HStack(alignment: .top, spacing: 12) {
      item("EpisodeList_GoTo") {
        Menu { goTo } label: { glyph("scope") }
          .menuIndicator(.hidden)
          .menuStyle(.button)
          .accessibilityLabel(Text("EpisodeList_GoTo", bundle: .main))
          .accessibilityIdentifier("piratic.episodeList.goTo")
      }
      if let toggleAll {
        item(isAllCollapsed ? "EpisodeList_ExpandAll" : "EpisodeList_CollapseAll") {
          Button(action: toggleAll) {
            glyph(isAllCollapsed ? "arrow.up.and.line.horizontal.and.arrow.down"
                                 : "arrow.down.and.line.horizontal.and.arrow.up")
              .contentTransition(.symbolEffect(.replace))
          }
          .accessibilityLabel(Text(isAllCollapsed ? "EpisodeList_ExpandAll" : "EpisodeList_CollapseAll", bundle: .main))
          .accessibilityIdentifier("piratic.episodeList.collapseAll")
        }
      }
    }
    .padding(.vertical, 8)
    .frame(maxWidth: .infinity)
    // Floats over the rows: past this it covered what it is there to find.
    .dynamicTypeSize(...DynamicTypeSize.xLarge)
  }

  private func glyph(_ name: String) -> some View {
    Image(systemName: name)
      .font(.title3)
      .frame(width: glyphSide, height: glyphSide)
  }

  private func item(_ caption: LocalizedStringKey, @ViewBuilder control: () -> some View) -> some View {
    VStack(spacing: 4) {
      control()
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .modifier(GlassButton())
      Text(caption, bundle: .main)
        .font(.caption)
        .lineLimit(1)
        .contentTransition(.opacity)
        .accessibilityHidden(true)
    }
    .frame(minWidth: 84)
  }
}

private struct GlassButton: ViewModifier {
  func body(content: Content) -> some View {
#if os(visionOS)
    content.buttonStyle(.bordered)
#elseif os(macOS)
    // The Mac fills a glass button with the app's `.tint(.primary)`: solid black.
    content.buttonStyle(.glass).tint(nil)
#else
    content.buttonStyle(.glass)
#endif
  }
}

public extension View {
  /// `EpisodeListBar` over the list's end, the rows blurring out under it.
  func episodeListBar(isShown: Bool = true, @ViewBuilder _ bar: () -> some View) -> some View {
    let bar = bar()
    return safeAreaBar(edge: .bottom, spacing: 0) {
      if isShown { bar }
    }
#if !os(visionOS)
    // visionOS has no scroll edge effect.
    .scrollEdgeEffectStyle(.soft, for: .bottom)
#endif
  }
}

#endif
