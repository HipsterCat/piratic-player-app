#if os(tvOS)
//
//  TVPageStrip.swift
//  PiraticUI
//
//  Where the cells of a `.strip` go: a row of titled groups, side by side, in one rail.
//
//  A strip is one orthogonal section whose one group is placed by hand (as the chip rail
//  is), so the row scrolls as a single piece — Right from the last score is the first
//  review, and the row's title strip travels with the cards under it. Each group is laid
//  out the way its own kind of section would be, in the same HIG columns, with the same
//  focus room and the same envelope math (`TVPageCellMetrics`): the *art* of the first
//  card lands on the page's side inset and the next row's title is `titledRowGap` below
//  the art. The air is the strip's own — half the HIG gutter between cards, half the
//  group gap between groups (Sasha, 2026-10-06): these are cards of words, not posters,
//  and they read as one family when they are close.
//
//  A group's title stays on screen while any of the group does (`stickyShifts`).
//

import TVUIKit
import UIKit

/// The frames of a strip's cells, from sizes alone.
@MainActor
struct TVPageStripPlan {
  /// One per item of the section, in `items` order, in the group's own space: the top-left
  /// of everything the row draws — titles and focus room included — is (0, 0).
  let frames: [CGRect]
  /// What the group occupies. The row is exactly this tall.
  let size: CGSize
  /// The section's insets, which put the first card's art on the side inset and leave the
  /// art of the last one a side inset from the screen's trailing edge.
  let insets: NSDirectionalEdgeInsets
  /// Each group's title: which item it is, where it is, and how wide its words are.
  let titles: [Title]

  struct Title {
    /// The item's index in the section — the cell that draws it.
    let item: Int
    /// The cell, as wide as its group, in the same space as `frames`.
    let frame: CGRect
    /// What the words themselves take, from the label's leading edge.
    let labelWidth: CGFloat
  }

  /// What one card is: the art at rest, the envelope the cell is given, and what sits
  /// between them (focus room — the platter and the lockups draw outside their frame).
  struct Metrics {
    var art: CGSize
    var insets: NSDirectionalEdgeInsets
    var envelope: CGSize

    init(art: CGSize, insets: NSDirectionalEdgeInsets, envelope: CGSize) {
      self.art = art
      self.insets = insets
      self.envelope = envelope
    }

    init(_ recipe: TVPageCellRecipe) {
      self.init(art: recipe.artSize, insets: recipe.artInsets, envelope: recipe.itemSize)
    }
  }

  /// - Parameter infoHeight: how tall the group's info cards are — the tallest of them, so
  ///   three columns of one table are one height and their platters line up on focus.
  /// - Parameter cell: what the group says its titles are (`TVPageGroup.cell`).
  /// - Parameter share: how many equal columns the content width is shared between, a gutter
  ///   apart (`TVPageGroup.stacked`). Nil: the HIG column's width.
  static func metrics(of item: TVPageItem, columns: Int, contentWidth: CGFloat,
                      infoHeight: CGFloat? = nil, cell: TVPageCellKind? = nil,
                      share: Int? = nil, shareGap: CGFloat = TVHIGGrid.gutter) -> Metrics {
    let width = cardWidth(columns: columns, contentWidth: contentWidth, share: share, gap: shareGap)
    // A poster group is the rails' poster: its name on focus only, in the gap under the row.
    if cell == .poster {
      switch item {
      case .card, .placeholder:
        return Metrics(TVPageCellMetrics.recipe(kind: .poster, artWidth: width, caption: .onFocus))
      // A picture's own words stand under it at rest too.
      case .tile:
        return Metrics(TVPageCellMetrics.recipe(kind: .poster, artWidth: width, caption: .always))
      default: break
      }
    }
    if case .tile = item {
      return Metrics(TVPageCellMetrics.recipe(kind: .still, artWidth: width, caption: .always))
    }
    switch item {
    case .info(.spec(let spec)):
      // Borderless: nothing lifts, so an item of the table needs no room around it.
      let size = CGSize(width: width, height: infoHeight ?? TVPageSpecContent.height(for: spec, cardWidth: width))
      return Metrics(art: size, insets: .zero, envelope: size)
    case .info(.scoreSummary(let summary)):
      // Nothing lifts, but the envelope is its neighbours': Down from the hero goes to the
      // cell whose top edge is nearest, and with no room of its own the leading card started
      // 20 pt under the score beside it and lost focus to it.
      return Metrics(TVPageCellMetrics.cardRecipe(
        artWidth: width, height: infoHeight ?? TVPageScoreSummaryCell.height(for: summary)))
    case .info(.company):
      let insets = TVPageCompanyCell.insets()
      let art = CGSize(width: width, height: TVPageCompanyCell.artHeight)
      return Metrics(art: art, insets: insets,
                     envelope: CGSize(width: width, height: insets.top + art.height + insets.bottom))
    case .info(let card):
      return Metrics(TVPageCellMetrics.cardRecipe(artWidth: card.width(inColumn: width),
                                                  height: infoHeight ?? card.height(forWidth: width)))
    case .chip(let chip):
      let size = CGSize(width: TVPageChipView.fittingWidth(for: chip), height: TVPageLayout.chipHeight)
      return Metrics(art: size, insets: .zero, envelope: size)
    default:
      // Person, title, skeleton: the search page's wide card.
      return Metrics(TVPageCellMetrics.recipe(kind: .card, artWidth: width, caption: .always))
    }
  }

  /// A card's width: the HIG column's, or — for a stacked column — the content width less the
  /// gutters between its columns, over their number.
  static func cardWidth(columns: Int, contentWidth: CGFloat, share: Int?,
                        gap: CGFloat = TVHIGGrid.gutter) -> CGFloat {
    guard let share, share > 0 else {
      return TVHIGGrid.resolve(columns: max(columns, 1), contentWidth: contentWidth).cardWidth
    }
    return ((contentWidth - gap * CGFloat(share - 1)) / CGFloat(share)).rounded(.down)
  }

  /// How many equal columns a stacked group is one of: `columns`, whether or not they are all there.
  private static func share(of group: TVPageGroup) -> Int? {
    group.stacked ? max(group.columns, 1) : nil
  }

  /// Air between two cards of one column, art to art — the platters have none at rest, and lift
  /// apart when focused.
  static let stackGap: CGFloat = 12

  /// Art to art between two cards of a group: half the HIG gutter. A pill row keeps its own
  /// spacing, company logos the whole gutter.
  static let cardGap: CGFloat = TVHIGGrid.gutter / 2

  private static func gap(after item: TVPageItem, in group: TVPageGroup) -> CGFloat {
    if group.cell == .poster { return TVHIGGrid.gutter }
    if case .tile = item { return TVHIGGrid.gutter }
    if case .chip = item { return TVPageLayout.chipSpacing }
    // Nothing is drawn round a logo, so a wide one and a name beside it need more air.
    if case .info(.company) = item { return TVHIGGrid.gutter }
    return cardGap
  }

  /// Art to art between two groups. Pills have a row of their own to be told apart in, so
  /// they keep the wider gap; cards sit close. Posters are a shelf, whose covers stand the
  /// HIG gutter apart wherever they are — the groups' subheadings do the telling-apart — and
  /// stacked columns stand a gutter apart, twice what two cards of a row do (Sasha, 2026-10-11).
  private static func groupGap(after group: TVPageGroup) -> CGFloat {
    if let gridGap = group.gridGap { return gridGap }
    if group.cell == .poster || group.stacked { return TVHIGGrid.gutter }
    if case .chip? = group.items.first { return TVPageLayout.stripPillGroupGap }
    if case .tile? = group.items.first { return TVHIGGrid.gutter }
    return TVPageLayout.stripGroupGap
  }

  init(section: TVPageSection, contentWidth: CGFloat, sideInset: CGFloat) {
    let hasTitles = section.groups.contains { $0.title != nil }
    let titleHeight = TVPageLayout.headerHeight

    let metrics = section.groups.map { group -> [Metrics] in
      let share = Self.share(of: group)
      let shareGap = group.gridGap ?? TVHIGGrid.gutter
      let width = Self.cardWidth(columns: group.columns, contentWidth: contentWidth, share: share,
                                 gap: shareGap)
      // The cards of a row are one height, so their platters line up on focus; the cards of a
      // column are each as tall as what they say.
      let infoHeight = group.stacked ? nil : group.items.compactMap { item -> CGFloat? in
        if case .info(let card) = item { return card.height(forWidth: width) }
        return nil
      }.max()
      return group.items.map {
        Self.metrics(of: $0, columns: group.columns, contentWidth: contentWidth, infoHeight: infoHeight,
                     cell: group.cell, share: share, shareGap: shareGap)
      }
    }
    let roomAbove = metrics.joined().map(\.insets.top).max() ?? 0
    // Titled: the title strip, then the same air a titled row leaves under its header.
    // Untitled: just the room the focused cards need.
    let titleGap = UIAccessibility.isReduceMotionEnabled
      ? max(roomAbove, TVHIGGrid.headerToItems) : TVHIGGrid.headerToItems
    // The tiles' own headings stand between a title strip and the art.
    let hasTileHeadings = section.items.contains { if case .tile(let tile) = $0 { tile.heading != nil } else { false } }
    let artTop = (hasTitles ? titleHeight + titleGap : roomAbove)
      + (hasTileHeadings ? TVPageLayout.tileHeadingRoom : 0)

    var frames: [CGRect] = []
    var titleRecords: [(item: Int, labelWidth: CGFloat)] = []
    var cursor: CGFloat = 0
    for (index, group) in section.groups.enumerated() {
      let start = cursor
      var end = start
      var cards: [CGRect] = []
      var stackY = artTop
      for (itemIndex, item) in group.items.enumerated() {
        let card = metrics[index][itemIndex]
        if group.stacked {
          // One column: each card under the one before.
          let art = CGRect(x: start, y: stackY, width: card.art.width, height: card.art.height)
          cards.append(CGRect(x: art.minX - card.insets.leading, y: art.minY - card.insets.top,
                              width: card.envelope.width, height: card.envelope.height))
          end = max(end, art.maxX)
          stackY = art.maxY + (group.gridGap ?? Self.stackGap)
        } else {
          let art = CGRect(x: end, y: artTop, width: card.art.width, height: card.art.height)
          cards.append(CGRect(x: art.minX - card.insets.leading, y: art.minY - card.insets.top,
                              width: card.envelope.width, height: card.envelope.height))
          end = art.maxX + (itemIndex == group.items.count - 1 ? 0 : Self.gap(after: item, in: group))
        }
      }
      if let title = group.title {
        let titleFont = TVPageGroupTitleCell.font(subheading: group.isSubheading)
        let wanted = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width) + 4
        end = max(end, start + wanted)
        titleRecords.append((frames.count, wanted))
        frames.append(CGRect(x: start, y: 0, width: end - start, height: titleHeight))
      }
      frames.append(contentsOf: cards)
      cursor = end + Self.groupGap(after: group)
    }

    // Everything above is in art space — x = 0 is the first card's art, and an envelope
    // reaches left of it — so move it all to start at (0, 0) and let the insets say where
    // that lands on the page.
    let union = frames.reduce(frames.first ?? .zero) { $0.union($1) }
    let placed = frames.map { $0.offsetBy(dx: -union.minX, dy: -union.minY) }
    self.frames = placed
    self.size = union.size
    self.titles = titleRecords.map { Title(item: $0.item, frame: placed[$0.item], labelWidth: $0.labelWidth) }

    // Posters and companies are named under the row while they have focus.
    let namesOnFocus = section.groups.contains { group in
      if case .info(.company)? = group.items.first { return true }
      return group.cell == .poster
    }
    let gap = namesOnFocus
      ? TVPageLayout.rowGapUnderCovers(focusDrop: TVHIGGrid.focusRoom(cardHeight: metrics.joined().map(\.art.height).max() ?? 0))
      : TVHIGGrid.titledRowGap
    let roomBelow = metrics.joined().map(\.insets.bottom).max() ?? 0
    // Their captions stand inside the envelope, as a captioned grid's do.
    let holdsTiles = section.items.contains { if case .tile = $0 { true } else { false } }
    let trailing = metrics.last?.last?.insets.trailing ?? 0
    // A heading of the strip's own over groups with no titles of theirs (Cast & Crew's one row of
    // people): the cards stand as far under it as a rail's do.
    let headingOnly = !hasTitles && section.title != nil
    self.insets = NSDirectionalEdgeInsets(
      top: headingOnly ? max(TVHIGGrid.headerToItems - roomAbove, 0) : 0,
      leading: max(sideInset + union.minX, 0),
      bottom: max(gap - roomBelow, holdsTiles ? TVPageLayout.captionedRowGap : 0),
      trailing: max(sideInset - trailing, 0)
    )
  }
}

extension TVPageStripPlan {
  /// How far each title's label stands right of its group's leading edge when the row is
  /// scrolled `offset` points: nothing until the group has begun to slide under the page's
  /// side inset, then enough to hold the label on that line — and no more than the group
  /// has room for, so the label leaves with the last of its cards and the next group's
  /// takes the line, the way a section header is pushed out by the next one.
  ///
  /// Keyed by item index; every title is in the answer, a zero for one that is not moving.
  nonisolated func stickyShifts(offset: CGFloat, sideInset: CGFloat) -> [Int: CGFloat] {
    var shifts: [Int: CGFloat] = [:]
    for title in titles {
      let left = insets.leading + title.frame.minX - offset
      let room = max(title.frame.width - title.labelWidth, 0)
      shifts[title.item] = min(max(sideInset - left, 0), room)
    }
    return shifts
  }
}

extension TVPageLayout {
  /// Horizontal space between groups, independent of vertical shelf spacing.
  public static let stripGroupGap: CGFloat = 40
  /// Between two groups of pills: they keep the wider gap, because the spacing inside a
  /// pill row (`chipSpacing`) is already close to the half.
  public static let stripPillGroupGap: CGFloat = 80

  /// How far the titles of a strip lift when a card of their row has focus — **one number for
  /// every group of every strip**, the lift of the wide card Cast & Crew is made of. The same
  /// nesting has to look the same wherever it is (Sasha, 2026-10-11): a poster grows more than a
  /// person's card, and titles that followed the focused card's own size moved 19 pt over
  /// *Similar* and 11 over Cast & Crew, so the air between a heading, its subheading and the
  /// cards under it read differently in two rows that are built alike.
  @MainActor
  static var stripTitleLift: CGFloat {
    let recipe = TVPageCellMetrics.recipe(kind: .card, artWidth: 560, caption: .always)
    return TVHIGGrid.focusRoom(cardHeight: recipe.itemSize.height)
  }

  /// `scrolled` hears the titles' sticky shifts (`TVPageStripPlan.stickyShifts`) every
  /// time the row moves, on the main thread, and puts them on the cells.
  @MainActor
  static func strip(_ section: TVPageSection, contentWidth: CGFloat, sideInset: CGFloat,
                    scrolled: (@MainActor ([Int: CGFloat]) -> Void)? = nil) -> NSCollectionLayoutSection {
    let plan = TVPageStripPlan(section: section, contentWidth: contentWidth, sideInset: sideInset)
    let group = NSCollectionLayoutGroup.custom(
      layoutSize: NSCollectionLayoutSize(widthDimension: .absolute(max(plan.size.width, 1)),
                                         heightDimension: .absolute(max(plan.size.height, 1)))
    ) { _ in plan.frames.map { NSCollectionLayoutGroupCustomItem(frame: $0) } }
    let layoutSection = NSCollectionLayoutSection(group: group)
    layoutSection.orthogonalScrollingBehavior = .continuous
    layoutSection.contentInsets = plan.insets
    if let scrolled, !plan.titles.isEmpty {
      layoutSection.visibleItemsInvalidationHandler = { _, offset, _ in
        let shifts = plan.stickyShifts(offset: offset.x, sideInset: sideInset)
        MainActor.assumeIsolated { scrolled(shifts) }
      }
    }
    return layoutSection
  }
}

extension TVPageInfoCard {
  /// How wide this card is in a column `columnWidth` wide: the column's, unless what the card says
  /// needs more — the count of reviews and its three tones stand beside each other.
  @MainActor
  func width(inColumn columnWidth: CGFloat) -> CGFloat {
    switch self {
    case .reviews(let reviews): return max(columnWidth, TVPageReviewsContent.fittingWidth(for: reviews))
    case .rating: return max(columnWidth + TVPageRatingContent.extraWidth, TVPageRatingContent.fittingWidth)
    default: return columnWidth
    }
  }

  /// How tall this card is at the width its column gives it.
  @MainActor
  func height(forWidth width: CGFloat) -> CGFloat {
    switch self {
    case .spec(let spec): return TVPageSpecContent.height(for: spec, cardWidth: width)
    case .rating, .reviews: return TVPageRatingContent.height
    case .review, .fact, .gallery: return TVPageLayout.infoCardHeight
    case .track: return TVPageTrackContent.height
    case .company: return TVPageCompanyCell.artHeight
    case .scoreSummary(let summary): return TVPageScoreSummaryCell.height(for: summary)
    }
  }
}

extension TVPageInfoCard.Spec {
  /// Whether the card is no taller than a fact, a review or the stills (`infoCardHeight`), in a
  /// column of a full-width page. A strip is as tall as its tallest card, on screen or off.
  @MainActor
  public func fitsInfoCardHeight(columns: Int) -> Bool {
    let width = TVHIGGrid.cardWidth(columns: columns, contentWidth: TVHIGGrid.referenceContentWidth)
    return TVPageSpecContent.height(for: self, cardWidth: width) <= TVPageLayout.infoCardHeight
  }

  /// The card with its words on as few lines as that height takes (`Row.lineLimit`, never under
  /// one); itself where it fits already.
  @MainActor
  public func trimmedToInfoCardHeight(columns: Int) -> Self {
    var card = self
    var limit = 6
    while limit > 0, !card.fitsInfoCardHeight(columns: columns) {
      card.rows = rows.map { row in
        var row = row
        row.lineLimit = limit
        return row
      }
      limit -= 1
    }
    return card
  }
}
#endif
