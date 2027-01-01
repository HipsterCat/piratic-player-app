#if os(tvOS)
//
//  TVPageCells.swift
//  PiraticUI
//
//  The cells a `TVPageCollectionViewController` dequeues, and the section header.
//
//  Poster: `TVPosterView` as the cell's lockup, **without a footer**, and our overlays
//  inside its image view's `overlayContentView`, which floats and grows with the focused
//  picture ("Views added directly to the lockup view have undefined behaviors"). A captioned cover's two
//  lines are `TVPageCaptionView`, a sibling under the lockup that follows the cover down
//  on focus: the system footer came out one line or two depending on a first layout we do
//  not control (see that file). The earlier cell (`TVUIKitPosterCell`) put its overlay
//  *beside* the lockup and mirrored the focus scale by hand; that is the pile of
//  constraints this replaces.
//
//  Still and person cells are the existing system-configuration cells
//  (`TVUIKitMediaItemCell`, `TVUIKitPersonCell`) — nothing new to draw. The wide card
//  is a `TVCardView` with a thumbnail and text in its `contentView`.
//

import PiraticMedia
import TVUIKit
import UIKit

// MARK: - Poster lockup

@MainActor
final class TVPageLockupPosterCell: UICollectionViewCell, TVContextMenuPreviewSource {
  /// Air between the art and the caption. `TVLockupView.contentViewInsets` takes negative
  /// values for positive spacing; the probe in `TVPageCellMetrics` applies the same, so the
  /// envelope it measures includes this.
  nonisolated static let footerGap: CGFloat = 12

  /// Non-focusable lockup (`isUserInteractionEnabled = false` on the whole subtree).
  /// The **cell** is the focused leaf — same shape as Continue Watching /
  /// `TVPageWideCardCell` — so the collection's context-menu delegate sees Play-Pause.
  /// `canBecomeFocused = false` alone left focus on `_TVPosterContentView`
  /// (7a8bd62): lift looked right, PCM never opened.
  let posterView = TVUIKitNonFocusablePosterView(image: nil)
  /// Two lines under a captioned cover, one under a focused `.onFocus` one; hidden for a cover without.
  let captionView = TVPageCaptionView()
  var usesArtWidth = false
  private var lockupLeading: NSLayoutConstraint!
  private var lockupTrailing: NSLayoutConstraint!
  private var lockupHeight: NSLayoutConstraint!
  private var lockupTop: NSLayoutConstraint!
  /// The poster stands opened out to its wide picture (`open`).
  private var opening: Opening?
  /// The one folding back: what it drew stays over the poster until the motion ends.
  private var closing: Opening?
  var isOpened: Bool { opening != nil }
  private let watchedGlyph = UIImageView()
  /// The title's scores, top-trailing, when the viewer turned the badge on (`TVPosterLook.badge`).
  let ratingChip = TVPageRatingChip()

  private var currentURL: URL?
  /// The title this cell stands for; nil for a tile, a skeleton and a cell in the reuse pool.
  private var cardID: Int?
  /// The cover on show and what it was asked for with. It belongs to one title: nil as soon as
  /// the cell stands for another, or shows a plate.
  private var shownCover: (request: CoverRequest, image: UIImage)?
  private var loadingCover: CoverRequest?
  private struct CoverRequest: Equatable {
    let url: URL
    let decodeSize: CGSize
  }
  /// The picture behind the address may be a new one: the next load asks even for the same URL.
  private var coverIsStale = false
  private var recipe: TVPageCellRecipe?
  var focusLift: CGFloat { recipe?.artInsets.top ?? 0 }
  private var caption: TVPageCaption = .never
  /// The caption fades in and out with the focus; else it is there at rest too.
  private var captionReveals = false
  /// The same for the badge in the corner.
  private var badgeReveals = false
  /// The scores on the poster now, to draw again when their marks change colour with the focus.
  private var shownTitleFacts: [TVPageFact] = []
  private var shownDetailFacts: [TVPageFact] = []
  private var shownBadgeFacts: [TVPageFact] = []
  private var marks: TVPosterLook.Marks = .color
  private var marksLookFocused = false
  /// The settings' sample is drawn as if focused, without the lockup's own growth.
  private var showsFocusedSample = false
  private var looksFocused: Bool { isFocused || showsFocusedSample }
  /// What the recipe was measured for — a cover or a square — so a resize can measure again.
  var kind: TVPageCellKind = .poster

  override init(frame: CGRect) {
    super.init(frame: frame)
    setUp()
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Under an open menu the system lifts a picture of this lockup, focused (see `TVUIKitContextMenuBuilder.highlightPreview`).
  var contextMenuPreviewView: UIView? { posterView }
  var contextMenuPreviewCornerRadius: CGFloat {
    posterView.imageView.layer.cornerRadius > 0
      ? posterView.imageView.layer.cornerRadius : TVUIKitPosterMetrics.cornerRadius
  }

  override var canBecomeFocused: Bool { true }

  private func setUp() {
    // The lockup's focus lift and shadow extend past the cell; the collection view is
    // unclipped for the same reason.
    clipsToBounds = false
    contentView.clipsToBounds = false

    posterView.translatesAutoresizingMaskIntoConstraints = false
    posterView.contentViewInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: -Self.footerGap, trailing: 0)
    contentView.addSubview(posterView)
    contentView.addSubview(captionView)
    captionView.isHidden = true
    // The lockup is the item minus the caption: the whole item for a cover without one.
    lockupLeading = posterView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
    lockupTrailing = posterView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
    lockupHeight = posterView.heightAnchor.constraint(equalToConstant: 0)
    lockupTop = posterView.topAnchor.constraint(equalTo: contentView.topAnchor)
    NSLayoutConstraint.activate([
      lockupTop,
      lockupLeading, lockupTrailing,
      lockupHeight
    ])

    // Overlays live in the image's own `overlayContentView`: the focused picture floats and
    // grows inside its image view (`adjustsImageWhenAncestorFocused`), and only that view goes
    // with it. In the lockup's `contentView` they stayed behind at rest size (measured on
    // the badge, tvOS 27.3, 2026-12-26). No progress bar on a poster:
    // a poster is a title, not a playable item — the bar belongs to stills.
    let host = posterView.imageView.overlayContentView

    watchedGlyph.translatesAutoresizingMaskIntoConstraints = false
    watchedGlyph.image = UIImage(systemName: "checkmark.circle.fill")
    watchedGlyph.tintColor = .white
    watchedGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
    watchedGlyph.isUserInteractionEnabled = false
//    TVUIKitChromeSupport.applyLegibilityShadow(to: watchedGlyph.layer)
    watchedGlyph.isHidden = true
    host.addSubview(watchedGlyph)

    ratingChip.translatesAutoresizingMaskIntoConstraints = false
    ratingChip.isUserInteractionEnabled = false
    ratingChip.isHidden = true
    host.addSubview(ratingChip)
    posterView.didShow = { [weak self] in self?.ratingChip.picture = $0 }

    NSLayoutConstraint.activate([
      watchedGlyph.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: 16),
      watchedGlyph.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -14),
      ratingChip.topAnchor.constraint(equalTo: host.topAnchor, constant: TVPageRatingChip.inset),
      ratingChip.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -TVPageRatingChip.inset)
    ])
  }


  func configure(card: MediaCard, recipe: TVPageCellRecipe, caption: TVPageCaption,
                 showsRating: Bool = false, omittingGenreIDs: Set<String> = [],
                 look: TVPosterLook = .current) {
    ShownCards.shared.note(card)
    // The same title's newer card: an opened poster stays open, and takes the recipe as it closes.
    if let opening, cardID == card.id, opening.resting == recipe {
      self.recipe = recipe
    } else {
      // The same title folding back goes on folding.
      if opening != nil || cardID != card.id { dropOpening() }
      place(recipe: recipe)
    }
    applyCaption(for: card, caption: caption, look: look, omittingGenreIDs: omittingGenreIDs)

    let posterID = "piratic.poster.\(card.id)"
    accessibilityIdentifier = posterID
    accessibilityLabel = card.title
    posterView.accessibilityIdentifier = posterID
    posterView.accessibilityLabel = card.title

    watchedGlyph.isHidden = !card.isWatched
    applyBadge(for: card, look: look, always: showsRating)
    marks = look.marks
    marksLookFocused = false
    setMarks(focused: looksFocused)

    drawnTile = nil
    plateTitle = card.title
    if cardID != card.id { forgetCover() }
    cardID = card.id
    loadImage(URL(string: card.coverURL))
  }

  /// The viewer's choice (Settings › Appearance › Posters) on what the page asked for. A
  /// collection keeps its name: that is all it has.
  private func applyCaption(for card: MediaCard, caption: TVPageCaption, look: TVPosterLook,
                            omittingGenreIDs: Set<String>) {
    let facts = card.opensCollection ? [] : look.captionFacts(for: card)
    let detail = Self.posterSubtitle(for: card, caption: caption, omittingGenreIDs: omittingGenreIDs)
    switch caption {
    case .never:
      applyCaption(.never, title: nil, detail: nil)
    case .onFocus:
      let isOff = look.caption == .none && !card.opensCollection
      applyCaption(isOff ? .never : .onFocus, title: card.title, detail: nil, titleFacts: facts,
                   reveals: look.captionMoment == .onFocus)
    case .always:
      // How many episodes are left is what a followed series stands in its grid for.
      let isFollowed = EpisodesLeftText(card.unwatchedEpisodes) != nil
      applyCaption(.always, title: card.title, detail: detail, facts: isFollowed ? [] : facts)
    case .alwaysWithPart:
      applyCaption(.alwaysWithPart, title: card.title, detail: detail, part: card.creditRole)
    }
    accessibilityValue = facts.isEmpty ? nil : facts.spoken
  }

  /// `always`: the section shows a score whatever the viewer chose (the templates gallery).
  private func applyBadge(for card: MediaCard, look: TVPosterLook, always: Bool) {
    var look = look
    if always, look.badge == .none { (look.badge, look.badgeMoment) = (.star, .always) }
    let facts = look.badgeFacts(for: card)
    shownBadgeFacts = facts
    ratingChip.marksTrail = look.badgeSide == .trailing
    ratingChip.show(facts)
    ratingChip.isHidden = facts.isEmpty
    badgeReveals = look.badgeMoment == .onFocus
    ratingChip.alpha = badgeReveals && !looksFocused ? 0 : 1
    if accessibilityValue == nil, !facts.isEmpty { accessibilityValue = facts.spoken }
  }

  /// `.colorOnFocus`: grey marks take their colours with the focus and give them back.
  /// `fades`: as a cross-fade beside the system's focus motion. Two posters at most take part
  /// in a focus move.
  private func setMarks(focused: Bool, fades: Bool = false) {
    guard marks == .colorOnFocus, focused != marksLookFocused else { return }
    marksLookFocused = focused
    let style = marks.style(focused: focused)
    captionView.remark(titleFacts: shownTitleFacts.marked(style), facts: shownDetailFacts.marked(style),
                       fades: fades)
    if !shownBadgeFacts.isEmpty { ratingChip.show(shownBadgeFacts.marked(style), fades: fades) }
  }

  /// Settings' sample: this poster as it looks with focus or without.
  func configureSample(card: MediaCard, recipe: TVPageCellRecipe, look: TVPosterLook, focused: Bool) {
    showsFocusedSample = focused
    configure(card: card, recipe: recipe, caption: .onFocus, look: look)
  }

  /// The title on the plate a missing cover shows (`TVUIKitTileArtwork.posterPlate`).
  /// Blank on a skeleton, which has no name yet.
  private var plateTitle = ""

  /// A drawn tile in the lockup: its picture, else the tint and glyph are the artwork, the name
  /// is the caption like any poster's, and the detail line is the tile's subtitle.
  func configure(tile: TVPageTile, recipe: TVPageCellRecipe, caption: TVPageCaption) {
    plateTitle = ""
    dropOpening()
    place(recipe: recipe)
    applyCaption(caption, title: tile.title, detail: tile.subtitle)
    accessibilityValue = tile.badge
    accessibilityIdentifier = "piratic.tile.\(tile.id)"
    accessibilityLabel = tile.title
    posterView.accessibilityIdentifier = accessibilityIdentifier
    posterView.accessibilityLabel = tile.title
    watchedGlyph.isHidden = true
    ratingChip.isHidden = true
    showMark(tile.isMarked)
    TVPageTileHeading.show(tile.heading, in: contentView, held: &tileHeading)
    placeTileMarks()
    if let picture = tile.picture {
      drawnTile = nil
      let id = tile.id.hashValue
      if cardID != id { forgetCover() }
      cardID = id
      loadImage(picture)
      return
    }
    forgetCover()
    TVUIKitRemoteImage.cancel(into: posterView)
    drawnTile = tile
    drawTile(tile)
  }

  /// The tile this cell draws, to draw again at another size.
  private var drawnTile: TVPageTile?

  /// `TVPageTile.isMarked`: a ring outside the picture, under the lockup, and as much larger
  /// with focus as the lockup's picture gets.
  private var markRing: UIView?
  private var tileHeading: TVPageTileHeading?
  private static let ringWidth: CGFloat = 5
  private static let ringGap: CGFloat = 6

  private func showMark(_ shown: Bool) {
    guard shown || markRing != nil else { return }
    let ring = markRing ?? {
      let ring = UIView()
      ring.isUserInteractionEnabled = false
      ring.layer.borderWidth = Self.ringWidth
      ring.layer.cornerRadius = TVUIKitPosterMetrics.cornerRadius + Self.ringGap + Self.ringWidth
      ring.layer.cornerCurve = .continuous
      ring.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (ring: UIView, _) in
        ring.layer.borderColor = UIColor.label.resolvedColor(with: ring.traitCollection).cgColor
      }
      contentView.insertSubview(ring, belowSubview: posterView)
      markRing = ring
      return ring
    }()
    ring.layer.borderColor = UIColor.label.resolvedColor(with: traitCollection).cgColor
    ring.isHidden = !shown
  }

  /// The picture at rest, in the cell.
  private var restingArt: CGRect {
    guard let recipe else { return contentView.bounds }
    return CGRect(x: usesArtWidth ? 0 : recipe.artInsets.leading, y: recipe.artInsets.top,
                  width: recipe.artSize.width, height: recipe.artSize.height)
  }

  private func placeTileMarks() {
    let art = restingArt
    tileHeading?.place(over: art)
    guard let markRing else { return }
    let outset = Self.ringGap + Self.ringWidth
    markRing.bounds = CGRect(x: 0, y: 0, width: art.width + outset * 2, height: art.height + outset * 2)
    markRing.center = CGPoint(x: art.midX, y: art.midY)
    markRing.transform = markTransform(focused: isFocused)
  }

  private func markTransform(focused: Bool) -> CGAffineTransform {
    guard focused, let recipe, recipe.artSize.width > 0 else { return .identity }
    let scale = recipe.posterContentSize.width / recipe.artSize.width
    return CGAffineTransform(scaleX: scale, y: scale)
  }

  private func drawTile(_ tile: TVPageTile) {
    setImage(TVUIKitTileArtwork.image(tint: tile.resolvedTint,
                                      symbol: tile.symbol,
                                      size: recipe?.posterContentSize ?? CGSize(width: 260, height: 390),
                                      cornerRadius: Self.placeholderCornerRadius,
                                      style: tile.style,
                                      traits: traitCollection))
  }

  func configurePlaceholder(recipe: TVPageCellRecipe) {
    plateTitle = ""
    dropOpening()
    place(recipe: recipe)
    applyCaption(.never, title: nil, detail: nil)
    watchedGlyph.isHidden = true
    ratingChip.isHidden = true
    forgetCover()
    drawnTile = nil
    TVUIKitRemoteImage.cancel(into: posterView)
    setImage(placeholder)
  }

  private func forgetCover() {
    plateDrawing?.cancel()
    currentURL = nil
    cardID = nil
    shownCover = nil
    loadingCover = nil
    coverIsStale = false
  }

  /// The title's picture changed behind an address that may be the same: the next `configure`
  /// loads it again, over the cover on show.
  func coverMayHaveChanged() { coverIsStale = true }

  /// What a captioned cover says under its title: a followed series says how many of its
  /// episodes are still unwatched (the Library's *Following* — «2 серии»); everything else
  /// `Год Жанр` / `2019–2024 Жанр`, a concert's tour in place of the genre.
  /// `omittingGenreIDs` is the section's own genre. A title with neither says nothing —
  /// the line is still there, empty, so a grid never mixes one-line and two-line cells.
  /// Original title is reserved for search's wide cards (match highlighting).
  static func posterSubtitle(for card: MediaCard, caption: TVPageCaption,
                             omittingGenreIDs: Set<String> = []) -> String? {
    switch caption {
    case .never, .onFocus:
      return nil
    case .always, .alwaysWithPart:
      return EpisodesLeftText(card.unwatchedEpisodes)?.formatted()
        ?? card.catalogCaption(omittingGenreIDs: omittingGenreIDs)
    }
  }

  /// Accepted adapter (tvOS 27.2, measured 2026-09-21). Image assignment for
  /// `focusSizeIncrease` is deferred inside `TVUIKitDeferredPosterView` (and
  /// `setImage` for drawn tiles / placeholders that skip Nuke).
  private func setImage(_ image: UIImage) {
    TVUIKitRemoteImage.display(image, on: posterView)
  }

  /// Always an image of the content size, never nil: the lockup computes its focus
  /// envelope from the image, and a nil image means a different (zero) envelope until
  /// the real art lands.
  /// Rounded like the art the lockup will round itself, and resolved for this cell's
  /// appearance — the lockup rounds a real image but draws a bitmap placeholder as is.
  private var placeholder: UIImage {
    TVUIKitTileArtwork.posterPlate(size: recipe?.posterContentSize ?? CGSize(width: 260, height: 390),
                                   cornerRadius: Self.placeholderCornerRadius,
                                   traits: traitCollection)
  }

  /// A titled card's cover while it loads, and for good when there is none: the name, over
  /// the cover's own colours when they are known.
  private var coverPlaceholder: UIImage {
    TVUIKitTileArtwork.posterPlate(title: plateTitle,
                                   colors: currentURL.flatMap { Artwork.colors(for: $0) },
                                   size: recipe?.posterContentSize ?? CGSize(width: 260, height: 390),
                                   cornerRadius: Self.placeholderCornerRadius,
                                   traits: traitCollection)
  }

  private static let placeholderCornerRadius: CGFloat = 14

  /// `coverPlaceholder` for a cell coming in: the plate at once, its name as soon as it is drawn off
  /// the main thread. Set in type for every card a held Down passes, it took a seventh of the
  /// scroll (2026-12-26).
  private func incomingPlate(for id: Int) -> UIImage {
    let title = plateTitle, colors = currentURL.flatMap { Artwork.colors(for: $0) }, traits = traitCollection
    let size = recipe?.posterContentSize ?? CGSize(width: 260, height: 390)
    let radius = Self.placeholderCornerRadius
    if let drawn = TVUIKitTileArtwork.drawnPosterPlate(title: title, colors: colors, size: size,
                                                       cornerRadius: radius, traits: traits) { return drawn }
    plateDrawing = Task.detached(priority: .userInitiated) { [weak self] in
      guard !Task.isCancelled else { return }
      let plate = TVUIKitTileArtwork.posterPlate(title: title, colors: colors, size: size,
                                                 cornerRadius: radius, traits: traits)
      await self?.showPlate(plate, for: id)
    }
    return placeholder
  }

  private func showPlate(_ plate: UIImage, for id: Int) {
    guard !Task.isCancelled, cardID == id, shownCover == nil else { return }
    setImage(plate)
  }

  private var plateDrawing: Task<Void, Never>?

  /// The layout gave this cell another size after it was configured: the page's width moved
  /// under visible cells — the Library's sidebar measures itself after the grid's first pass,
  /// and a grid of five columns becomes four. The lockup kept the old recipe, so its art was
  /// the old height in the new cell: taller than a narrower cell, over the caption (Sasha, on
  /// opening the Library, 2026-10-17), or short of a wider one. Measure for the new width.
  override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
    super.apply(layoutAttributes)
    guard let recipe else { return }
    let width = usesArtWidth ? recipe.artSize.width : recipe.itemSize.width
    guard abs(layoutAttributes.size.width - width) >= 1
      || abs(layoutAttributes.size.height - recipe.itemSize.height) >= 1 else { return }
    refreshRecipe(itemWidth: layoutAttributes.size.width)
  }

  /// Takes the recipe there is now for this width. The first grid of a width is laid out on an
  /// estimate, and the measured recipe that follows can be just as wide: the cells kept the
  /// estimate, and under a focused cover the caption did not move (Sasha, 2026-12-25).
  func refreshRecipe(itemWidth: CGFloat? = nil) {
    guard let recipe else { return }
    let current = usesArtWidth
      ? TVPageCellMetrics.recipe(kind: kind, artWidth: itemWidth ?? recipe.artSize.width, caption: caption)
      : TVPageCellMetrics.recipe(kind: kind, itemWidth: itemWidth ?? recipe.itemSize.width, caption: caption)
    guard current != recipe else { return }
    let resized = current.posterContentSize != recipe.posterContentSize
    dropOpening()
    place(recipe: current)
    if isFocused { captionView.setFocusedLook(drop: focusDrop) }
    // The lockup takes its focus envelope from the image, so the image is handed over again.
    if let currentURL {
      if resized, let shownCover { setImage(shownCover.image) }
      loadImage(currentURL)
    } else if let drawnTile {
      drawTile(drawnTile)
    } else {
      setImage(coverPlaceholder)
    }
  }

  /// Sizes the lockup to the recipe: the item minus the caption's two lines.
  private func place(recipe: TVPageCellRecipe) {
    self.recipe = recipe
    placeLockup()
  }

  /// The lockup and what hangs on it where the recipe has them, or the opening.
  private func placeLockup() {
    guard let recipe else { return }
    if let opening {
      let opened = opening.recipe
      // The wide picture's leading edge where the poster's was, less `leftward`; its top the same.
      let leading = restingArt.minX - opening.leftward - opened.artInsets.leading
      posterView.contentSize = opened.posterContentSize
      lockupLeading.constant = leading
      lockupTrailing.constant = leading + opened.itemSize.width - contentView.bounds.width
      lockupTop.constant = recipe.artInsets.top - opened.artInsets.top
      lockupHeight.constant = opened.itemSize.height
    } else {
      posterView.contentSize = recipe.posterContentSize
      lockupLeading.constant = usesArtWidth ? -recipe.artInsets.leading : 0
      lockupTrailing.constant = usesArtWidth ? recipe.artInsets.trailing : 0
      lockupTop.constant = 0
      lockupHeight.constant = recipe.lockupHeight
    }
    placeCaption()
    placeTileMarks()
  }

  /// Where the caption sits is the recipe's, not the cell's bounds: set here, at once, so it
  /// never waits for a layout pass the cell might not get before it is on screen.
  /// `bounds` + `center`, not `frame`: the caption carries a transform while focused.
  /// An `.onFocus` line has no room in the recipe: it hangs under the item, in the row's gap.
  private func placeCaption() {
    guard let recipe else { return }
    let height = caption == .onFocus
      ? TVPageCaptionView.height(category: TVPageCellMetrics.contentSizeCategory, lines: caption.lineCount)
      : recipe.captionHeight
    guard height > 0 else { return }
    let size = CGSize(width: opening?.recipe.artSize.width ?? recipe.artSize.width, height: height)
    captionView.bounds = CGRect(origin: .zero, size: size)
    captionView.center = CGPoint(
      x: restingArt.minX - (opening?.leftward ?? 0) + size.width / 2,
      y: recipe.artInsets.top + recipe.artSize.height + Self.footerGap + size.height / 2)
  }

  /// The caption is ours — one to three lines in `TVPageCaptionView` — and the lockup never has a
  /// footer. `.onFocus` shows it only while the cover is focused.
  /// `titleFacts` stand in the title's place, `facts` in the detail's. `reveals`: the
  /// `.onFocus` line waits for the focus, or stands in the row's gap at rest too.
  private func applyCaption(_ caption: TVPageCaption, title: String?, detail: String?, part: String? = nil,
                            titleFacts: [TVPageFact] = [], facts: [TVPageFact] = [], reveals: Bool = true) {
    self.caption = caption
    captionReveals = caption == .onFocus && reveals
    shownTitleFacts = titleFacts
    shownDetailFacts = facts
    placeCaption()
    switch caption {
    case .never:
      captionView.isHidden = true
      captionView.configure(title: nil, detail: nil, category: TVPageCellMetrics.contentSizeCategory)
    case .always, .alwaysWithPart, .onFocus:
      captionView.configure(title: title, detail: detail, part: part, lines: caption.lineCount,
                            facts: facts, titleFacts: titleFacts, category: TVPageCellMetrics.contentSizeCategory)
      captionView.isHidden = false
      captionView.alpha = captionReveals && !looksFocused ? 0 : 1
      if looksFocused {
        captionView.setFocusedLook(drop: isFocused ? focusDrop : 0)
        captionView.startScrolling()
      }
    }
  }

  /// How far the cover's bottom edge moves out when it grows for focus: the caption follows.
  var focusDrop: CGFloat {
    opening?.recipe.focusDrop ?? recipe?.focusDrop ?? 0
  }

  /// A cover on show stays until this title's next one is decoded: a new size, a new address
  /// or a fresh answer never puts the plate back over it. The first grid of the Library is laid
  /// out on an estimate, and the measurement 0.2 s later blinked every cover that had come in
  /// (Sasha, 2026-12-26).
  private func loadImage(_ url: URL?) {
    // Its wide picture is up: the poster is asked for again as it closes.
    guard opening == nil else { return }
    plateDrawing?.cancel()
    currentURL = url
    let decodeSize = coverDecodeSize
    guard let url, let cardID else {
      shownCover = nil
      loadingCover = nil
      _ = TVUIKitRemoteImage.load(into: posterView, url: url, size: decodeSize, placeholder: coverPlaceholder)
      return
    }
    let request = CoverRequest(url: url, decodeSize: decodeSize)
    if !coverIsStale {
      if shownCover?.request == request {
        loadingCover = nil
        TVUIKitRemoteImage.stopLoading(into: posterView)
        return
      }
      // On its way already: the wait goes on under a plate of the present size and name.
      if loadingCover == request {
        if shownCover == nil { setImage(coverPlaceholder) }
        return
      }
    }
    coverIsStale = false
    loadingCover = request
    var plate: UIImage?
    if shownCover == nil {
      // A cover already in memory is shown on this pass: no plate is drawn for it.
      let inMemory = TVUIKitRemoteImage.cached(url: url, size: decodeSize, mode: .fit) != nil
      plate = inMemory ? placeholder : incomingPlate(for: cardID)
    }
    // Nuke's `TVPosterView` path — lockup owns aspect / focus scale. No extra
    // UIImageView crop/fill stack.
    _ = TVUIKitRemoteImage.load(into: posterView, url: url, size: decodeSize, placeholder: plate) { [weak self] image in
      guard let self, self.cardID == cardID else { return }
      self.loadingCover = nil
      if let image {
        self.shownCover = (request, image)
      } else if self.shownCover == nil {
        // The failed load has just put the bare plate back over the name.
        self.plateDrawing?.cancel()
        self.setImage(self.coverPlaceholder)
      }
    }
  }

  /// What a cover is decoded to: the lockup's width at the cover's own shape. The lockup's
  /// height comes out a few points different on the estimate and on the measurement, and the
  /// height is part of the memory key: one cover was decoded twice.
  private var coverDecodeSize: CGSize {
    let aspect: CardAspect = kind == .square ? .square : .poster
    let box = Artwork.bucketedSize(CGSize(width: recipe?.posterContentSize.width ?? 260, height: 1), mode: .fit)
    return CGSize(width: box.width, height: (box.width / aspect.ratio).rounded())
  }

  /// The caption's response to focus is ours: it follows the cover down by the focus room,
  /// its title turns primary, and under `.onFocus` it appears. The cover's own motion, lift
  /// and tilt stay the lockup's.
  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let leafIsSelf = context.nextFocusedView === self
    let focused = leafIsSelf
      || context.nextFocusedView?.isDescendant(of: self) == true
    if focused {
      PosterContextMenuLog.log(
        "poster cell focus title=\(accessibilityLabel ?? "?") id=\(accessibilityIdentifier ?? "?") leafIsCell=\(leafIsSelf) posterUserInteraction=\(posterView.isUserInteractionEnabled) chain=\(PosterContextMenuLog.focusedChainDescription(startingFrom: context.nextFocusedView))"
      )
    }
    setMarks(focused: focused, fades: true)
    if !captionView.isHidden {
      captionView.setFocused(focused, drop: focusDrop, reveals: captionReveals, in: coordinator)
    }
    tileHeading?.setFocused(focused, lift: focusDrop, in: coordinator)
    if let markRing, !markRing.isHidden {
      let transform = markTransform(focused: focused)
      coordinator.addCoordinatedAnimations({ markRing.transform = transform })
    }
    let badgeShift = focused ? TVPageRatingChip.focusShift(in: posterView.imageView.bounds.size) : .identity
    coordinator.addCoordinatedAnimations({ [weak self] in self?.ratingChip.transform = badgeShift })
    if badgeReveals, !ratingChip.isHidden {
      coordinator.addCoordinatedAnimations({ [weak self] in self?.ratingChip.alpha = focused ? 1 : 0 })
    }
    coordinator.addCoordinatedAnimations(nil, completion: { [weak self] in
      guard let self, !focused else { return }
      self.resetStaleFocusAppearance()
    })
  }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    for press in presses {
      PosterContextMenuLog.log(
        "poster cell pressesBegan \(PosterContextMenuLog.pressTypeName(press.type)) id=\(accessibilityIdentifier ?? "?") isFocused=\(isFocused) leaf=\(PosterContextMenuLog.focusedChainDescription(startingFrom: PosterContextMenuLog.focusedView(in: self)))"
      )
    }
    // The menu's picture of this card, before the press dip (see `cardPressBegan`).
    if presses.contains(where: { $0.type == .playPause || $0.type == .select }) {
      TVUIKitContextMenuBuilder.cardPressBegan(self)
    }
    super.pressesBegan(presses, with: event)
  }

  /// Accepted adapter, carried over from `TVUIKitPosterCell`: `TVPosterView`'s
  /// coordinated *unfocus* animation sometimes never runs — a tab switched mid-motion
  /// leaves every lockup of the row lifted, tilting and captioned while nothing is
  /// focused. This undoes the system's stranded motion; it runs no motion of its own.
  func resetStaleFocusAppearance() {
    guard !looksFocused else { return }
    func clear(_ view: UIView) {
      if !view.transform.isIdentity { view.transform = .identity }
      if !CATransform3DIsIdentity(view.layer.transform) { view.layer.transform = CATransform3DIdentity }
      view.motionEffects.forEach { view.removeMotionEffect($0) }
      view.subviews.forEach(clear)
    }
    clear(posterView)
    captionView.resetToRest(reveals: captionReveals)
    markRing?.transform = .identity
    tileHeading?.transform = .identity
    if badgeReveals { ratingChip.alpha = 0 }
    setMarks(focused: false)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    dropOpening()
    shiftInRow(by: 0, animated: false)
    TVUIKitRemoteImage.cancel(into: posterView)
    forgetCover()
    plateTitle = ""
    posterView.image = nil
    ratingChip.picture = nil
    caption = .never
    captionReveals = false
    badgeReveals = false
    marks = .color
    marksLookFocused = false
    (shownTitleFacts, shownDetailFacts, shownBadgeFacts) = ([], [], [])
    captionView.configure(title: nil, detail: nil, category: TVPageCellMetrics.contentSizeCategory)
    captionView.isHidden = true
    watchedGlyph.isHidden = true
    ratingChip.isHidden = true
    markRing?.isHidden = true
    tileHeading?.isHidden = true
    resetStaleFocusAppearance()
    accessibilityIdentifier = nil
    accessibilityLabel = nil
    accessibilityValue = nil
    posterView.accessibilityIdentifier = nil
    posterView.accessibilityLabel = nil
  }
}

// MARK: - Opened poster

extension TVPageLockupPosterCell {
  /// What the cell holds while it stands open.
  struct Opening {
    /// The wide lockup, and the poster's own it goes back to.
    let recipe: TVPageCellRecipe
    let resting: TVPageCellRecipe
    /// How far the picture's leading edge moved out, so that the whole of it is on screen.
    let leftward: CGFloat
    /// The poster over the wide picture, fading as the lockup widens and back as it narrows.
    let cover: UIImageView
    var video: TrailerCropHostView?
  }

  /// Nil while the poster has no cover of its own to open from.
  var openingArt: CGRect? { shownCover == nil || recipe == nil || opening != nil ? nil : restingArt }

  /// Widens the system lockup to `wide`, as tall as the poster. The cell itself keeps its
  /// size: the layout, the row's scroll and the focus engine know nothing of it.
  func open(_ wide: UIImage, recipe opened: TVPageCellRecipe, leftward: CGFloat) {
    guard let recipe, let shownCover, opening == nil else { return }
    plateDrawing?.cancel()
    loadingCover = nil
    TVUIKitRemoteImage.stopLoading(into: posterView)
    let host = posterView.imageView.overlayContentView
    let cover = UIImageView(image: shownCover.image)
    cover.contentMode = .scaleAspectFill
    cover.clipsToBounds = true
    cover.frame = host.bounds
    cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.insertSubview(cover, at: 0)
    opening = Opening(recipe: opened, resting: recipe, leftward: leftward, cover: cover)
    setImage(wide)
    contentView.layoutIfNeeded()
    TVPagePosterOpening.animate {
      self.placeLockup()
      if self.isFocused, !self.captionView.isHidden { self.captionView.setFocusedLook(drop: self.focusDrop) }
      self.contentView.layoutIfNeeded()
      cover.alpha = 0
    }
  }

  /// The trailer over the wide picture, under the badges; nil takes it off.
  func showTrailer(_ playback: HeroVideoPlayback?) {
    guard opening != nil else { return }
    if let playback, opening?.video?.video.playerLayer.player === playback.player { return }
    removeVideo()
    guard let playback else { return }
    let host = posterView.imageView.overlayContentView
    let view = TrailerCropHostView(video: TrailerLayerHostView(player: playback.player, gravity: .resizeAspectFill),
                                   player: playback.player, gravity: .resizeAspectFill)
    view.frame = host.bounds
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    host.insertSubview(view, at: 0)
    opening?.video = view
  }

  private func removeVideo() {
    guard let opening else { return }
    self.opening?.video = nil
    removeVideo(of: opening)
  }

  private func removeVideo(of opening: Opening) {
    opening.video?.removeFromSuperview()
    opening.video?.video.playerLayer.player = nil
  }

  private func dropClosing() {
    guard let closing else { return }
    self.closing = nil
    removeVideo(of: closing)
    closing.cover.layer.removeAllAnimations()
    closing.cover.removeFromSuperview()
  }

  /// Back to the poster, as the focus leaves.
  func close(animated: Bool) {
    guard let opening else { return }
    guard animated, window != nil else {
      dropOpening()
      if let url = currentURL { loadImage(url) }
      return
    }
    dropClosing()
    let cover = opening.cover
    self.opening = nil
    closing = opening
    TVPagePosterOpening.animate {
      self.placeLockup()
      self.contentView.layoutIfNeeded()
      cover.alpha = 1
    } completion: { [weak self] in
      // Dropped meanwhile: the cell stands for another title.
      guard let self, self.closing?.cover === cover else { return }
      self.removeVideo(of: opening)
      // Opened again before it had closed: that opening has a cover of its own.
      if self.opening == nil { self.showCoverAgain() }
      // The lockup takes its picture on the next turn (`TVUIKitDeferredPosterView`).
      DispatchQueue.main.async { DispatchQueue.main.async {
        if self.closing?.cover === cover { self.dropClosing() }
      } }
    }
  }

  private func showCoverAgain() {
    guard let url = currentURL else { return }
    if let shownCover { setImage(shownCover.image) }
    loadImage(url)
  }

  /// At once and without motion: the cell is for another title, or another size.
  private func dropOpening() {
    dropClosing()
    guard let opening else { return }
    removeVideo()
    self.opening = nil
    opening.cover.layer.removeAllAnimations()
    opening.cover.removeFromSuperview()
    placeLockup()
    if let shownCover { setImage(shownCover.image) }
  }

  /// A neighbour of an opened poster makes room. On `sublayerTransform`, which neither the
  /// layout nor the focus engine reads: both go on with the row as it is at rest.
  func shiftInRow(by x: CGFloat, animated: Bool) {
    TVPagePosterOpening.shift(layer, by: x, animated: animated)
  }
}

/// The motion of a poster opening out to 16:9 and of the row making room for it.
@MainActor
enum TVPagePosterOpening {
  static let duration: TimeInterval = 0.5

  static func animate(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
    guard !UIAccessibility.isReduceMotionEnabled else {
      UIView.performWithoutAnimation(changes)
      completion?()
      return
    }
    UIView.animate(springDuration: duration, bounce: 0, options: [
      .beginFromCurrentState, .allowUserInteraction, .overrideInheritedDuration, .overrideInheritedCurve
    ], animations: changes, completion: { _ in completion?() })
  }

  static func shift(_ layer: CALayer, by x: CGFloat, animated: Bool) {
    let target = CATransform3DMakeTranslation(x, 0, 0)
    guard !CATransform3DEqualToTransform(layer.sublayerTransform, target) else { return }
    let from = layer.presentation()?.sublayerTransform ?? layer.sublayerTransform
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.sublayerTransform = target
    CATransaction.commit()
    layer.removeAnimation(forKey: key)
    guard animated, !UIAccessibility.isReduceMotionEnabled else { return }
    let spring = CASpringAnimation(perceptualDuration: duration, bounce: 0)
    spring.keyPath = "sublayerTransform"
    spring.fromValue = NSValue(caTransform3D: from)
    spring.toValue = NSValue(caTransform3D: target)
    spring.duration = spring.settlingDuration
    layer.add(spring, forKey: key)
  }

  private static let key = "piratic.posterOpening"
}

// MARK: - Chip

/// A system button that says when its menu opens and closes — the two
/// `UIContextMenuInteractionDelegate` calls `UIControl` already implements for the menu
/// it presents (tvOS 17).
@MainActor
class TVPageMenuButton: UIButton {
  var onMenuWillShow: (() -> Void)?
  var onMenuDidEnd: (() -> Void)?

  override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                       willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                       animator: (any UIContextMenuInteractionAnimating)?) {
    super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
    onMenuWillShow?()
    guard menuOpensUpward else { return }
    if let animator {
      animator.addCompletion { [weak self] in self?.enableRows() }
    } else {
      enableRows()
    }
  }

  /// The menu stands over the button and should open on its last row, the one next to the
  /// button. The system focuses the first row it can, and neither `preferredMenuElementOrder`
  /// nor `.singleSelection` changes that (tvOS 27.3 and 26.5, 2026-12-27): the rows above come
  /// disabled (`BookmarkFolderMenu.elements(opensUpward:)`) and are enabled once it is open.
  var menuOpensUpward = false

  private func enableRows() {
    contextMenuInteraction?.updateVisibleMenu { Self.enablingRows(in: $0) }
  }

  private static func enablingRows(in menu: UIMenu) -> UIMenu {
    menu.replacingChildren(menu.children.map { element in
      if let submenu = element as? UIMenu { return enablingRows(in: submenu) }
      if let action = element as? UIAction, action.identifier != BookmarkFolderMenu.emptyRow {
        action.attributes.remove(.disabled)
      }
      return element
    })
  }

  override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                       willEndFor configuration: UIContextMenuConfiguration,
                                       animator: (any UIContextMenuInteractionAnimating)?) {
    super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
    // After the dismissal, not at its start: a pick's handler runs while the menu is
    // still animating away, and a `menu` set then was dropped — «По категориям» picked
    // and its checkmark never came (2026-12-03). The cell holds that chip until here.
    guard let animator else {
      onMenuDidEnd?()
      return
    }
    animator.addCompletion { [weak self] in self?.onMenuDidEnd?() }
  }

  /// The open menu's checkmark for a row just toggled (`UIAction.identifier`): the menu on
  /// screen is updated through its interaction, the way the page's filter chips keep theirs.
  func flipCheck(_ id: String) {
    contextMenuInteraction?.updateVisibleMenu { visible in
      Self.flippingCheck(id, in: visible)
    }
  }

  private static func flippingCheck(_ id: String, in menu: UIMenu) -> UIMenu {
    menu.replacingChildren(menu.children.map { element in
      if let action = element as? UIAction, action.identifier.rawValue == id {
        BookmarkFolderMenu.flipCheck(of: action)
        return action
      }
      if let submenu = element as? UIMenu { return flippingCheck(id, in: submenu) }
      return element
    })
  }
}

/// A pill of text: a plain view around a system button. The button is what takes focus,
/// which gives the pill the stock tvOS button focus (lift, white fill) with no focus
/// code here. A plain `UIView`, not a cell, so a row header can hold it too — a
/// `UICollectionViewCell` outside its collection view made UIKit log "Changing the
/// translatesAutoresizingMaskIntoConstraints property of a UICollectionViewCell…" and
/// "Attempted to move focus into a view with an invalid index path" for every header
/// pill (Sasha's tvOS log, 2026-12-17). A chip with a `menu` is the system pull-down: `UIButton.menu` shown as
/// the primary action, the current pick checked — the same control a SwiftUI `Menu`
/// becomes on tvOS, with no menu chrome of ours.
///
/// A multi-select menu keeps a draft while it is open: a pick flips checkmarks in the
/// visible menu (`updateVisibleMenu`) and nothing else happens until it closes, when the
/// whole selection goes out once. Rebuilding the menu per pick reloaded the results
/// under it and sent a long list (countries) back to the top.
@MainActor
final class TVPageChipView: UIView {
  private let button = TVPageMenuButton(configuration: .bordered())
  private lazy var restingFill = TVRestingFill(button) { [weak self] in
    self?.chip?.isActive == true || self?.chip?.isLabel == true
  }
  var onSelect: (() -> Void)?
  var onOption: ((String) -> Void)?
  var onSelection: ((Set<String>) -> Void)?

  private var chip: TVPageChip?
  private var menuOpen = false
  private var pending: TVPageChip?
  private var draft: Set<String> = []
  private var openedWith: Set<String> = []

  override init(frame: CGRect) {
    super.init(frame: frame)
    button.translatesAutoresizingMaskIntoConstraints = false
    button.addAction(UIAction { [weak self] _ in self?.onSelect?() }, for: .primaryActionTriggered)
    button.onMenuWillShow = { [weak self] in self?.menuWillShow() }
    button.onMenuDidEnd = { [weak self] in self?.menuDidEnd() }
    addSubview(button)
    NSLayoutConstraint.activate([
      button.topAnchor.constraint(equalTo: topAnchor),
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TVPageChipView, _) in
      guard let chip = view.chip else { return }
      view.button.configuration = Self.configuration(for: chip)
      view.restingFill.update()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(chip: TVPageChip) {
    // Never rebuild a menu that is on screen — the page may repaint under it (results
    // arriving); the newest chip is applied when it closes.
    guard !menuOpen else {
      pending = chip
      return
    }
    self.chip = chip
    button.configuration = Self.configuration(for: chip)
    button.isEnabled = chip.isEnabled
    // A label takes no focus: there is nothing to press.
    button.isUserInteractionEnabled = !chip.isLabel
    restingFill.update()
    button.accessibilityLabel = chip.showsTitle ? nil : chip.title
    if let menu = chip.menu {
      draft = menu.selectedIDs
      button.menu = Self.menu(for: menu) { [weak self] id in self?.picked(id) }
      button.showsMenuAsPrimaryAction = true
    } else {
      button.menu = nil
      button.showsMenuAsPrimaryAction = false
    }
    button.accessibilityIdentifier = "piratic.chip.\(chip.id)"
  }

  private func picked(_ id: String) {
    guard let menu = chip?.menu else { return }
    guard menu.keepsPresented else {
      onOption?(id)
      return
    }
    draft = menu.toggling(id, in: draft)
    let selection = draft
    button.contextMenuInteraction?.updateVisibleMenu { visible in
      Self.applyingChecks(selection, to: visible)
    }
  }

  private func menuWillShow() {
    menuOpen = true
    openedWith = draft
  }

  private func menuDidEnd() {
    menuOpen = false
    if chip?.menu?.keepsPresented == true, draft != openedWith {
      onSelection?(draft)
    }
    if let pending {
      self.pending = nil
      configure(chip: pending)
    }
  }

  /// The visible menu with each action's checkmark set from `selection`, submenus
  /// included — actions carry their option id as `identifier`.
  private static func applyingChecks(_ selection: Set<String>, to menu: UIMenu) -> UIMenu {
    menu.replacingChildren(menu.children.map { element in
      if let action = element as? UIAction {
        action.state = selection.contains(action.identifier.rawValue) ? .on : .off
        return action
      }
      if let submenu = element as? UIMenu {
        return applyingChecks(selection, to: submenu)
      }
      return element
    })
  }

  /// The button, by name. Left to the engine's inference from layout, a chip cell off
  /// screen offered nothing: Menu deep in a grid asked for the filter row and focus went
  /// to the nearest visible card instead, one row up per press (2026-10-25).
  override var preferredFocusEnvironments: [UIFocusEnvironment] { [button] }

  /// System tvOS buttons. `.gray()` is white on white in light mode on a real Apple TV.
  /// An active filter is the filled one (`.borderedProminent`); the rest are
  /// `.bordered`. Focus, fill and padding stay the system's, except the fill at rest in
  /// light mode (`TVRestingFill`).
  /// The title is `.body`, so the button's own height follows Dynamic Type. No fixed
  /// insets and no fixed symbol point size: both would pin the row.
  static func configuration(for chip: TVPageChip) -> UIButton.Configuration {
    var configuration = chip.isActive
      ? UIButton.Configuration.borderedProminent()
      : chip.isLabel ? UIButton.Configuration.plain() : UIButton.Configuration.bordered()
    if chip.isLabel {
      configuration.contentInsets.leading = 0
      configuration.contentInsets.trailing = 0
      configuration.baseForegroundColor = .secondaryLabel
    }
    configuration.cornerStyle = .capsule
    // One line: the row measures each pill at its full title (`fittingWidth`).
    configuration.titleLineBreakMode = .byTruncatingTail
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = UIFont.preferredFont(forTextStyle: .body)
      return outgoing
    }
    let symbol = UIImage.SymbolConfiguration(textStyle: .body)
    if chip.showsTitle {
      configuration.title = chip.title
      if let picture = chip.picture {
        configuration.image = Self.picture(picture)
        configuration.imagePlacement = .leading
        configuration.imagePadding = 14
      } else if let systemImage = chip.systemImage {
        configuration.image = UIImage(systemName: systemImage)
        configuration.imagePlacement = .leading
        configuration.preferredSymbolConfigurationForImage = symbol
        // The button has one image: a pull-down with a symbol of its own carries the chevron
        // at the end of its title.
        if chip.menu != nil { configuration.attributedTitle = titleWithChevron(chip.title) }
      } else if chip.menu != nil {
        configuration.image = UIImage(systemName: "chevron.down")
        configuration.imagePlacement = .trailing
        configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .caption1, scale: .small)
      }
    } else {
      configuration.image = chip.systemImage.flatMap { UIImage(systemName: $0) }
      configuration.preferredSymbolConfigurationForImage = symbol
      if chip.showsChevron { configuration.attributedTitle = titleWithChevron("") }
    }
    return configuration
  }

  private static var pictures: [String: UIImage] = [:]

  /// A chip's colour picture, as tall as a line of its title.
  private static func picture(_ name: String) -> UIImage? {
    let height = ceil(UIFont.preferredFont(forTextStyle: .body).lineHeight)
    let key = "\(name)@\(height)"
    if let drawn = pictures[key] { return drawn }
    guard let source = UIImage(named: name) ?? ProviderMark.uiImage(named: name), source.size.height > 0 else { return nil }
    let size = CGSize(width: ceil(source.size.width * height / source.size.height), height: height)
    let drawn = UIGraphicsImageRenderer(size: size).image { _ in source.draw(in: CGRect(origin: .zero, size: size)) }
      .withRenderingMode(.alwaysOriginal)
    pictures[key] = drawn
    return drawn
  }

  private static func titleWithChevron(_ title: String) -> AttributedString {
    let small = UIImage.SymbolConfiguration(textStyle: .caption1, scale: .small)
    guard let chevron = UIImage(systemName: "chevron.down", withConfiguration: small) else {
      return AttributedString(title)
    }
    // A template, so it takes the title's colour, dark under focus.
    let attachment = NSTextAttachment(image: chevron.withRenderingMode(.alwaysTemplate))
    let capHeight = UIFont.preferredFont(forTextStyle: .body).capHeight
    attachment.bounds = CGRect(x: 0, y: (capHeight - chevron.size.height) / 2,
                               width: chevron.size.width, height: chevron.size.height)
    let text = NSMutableAttributedString(string: title.isEmpty ? "" : title + "\u{00A0}\u{00A0}")
    text.append(NSAttributedString(attachment: attachment))
    return AttributedString(text)
  }

  /// The system menu for a chip's `Menu`: options become `UIAction`s (checked ones
  /// `.on`), sections inline `UIMenu`s, submenus nested `UIMenu`s with a subtitle.
  static func menu(for menu: TVPageChip.Menu, onOption: @escaping (String) -> Void) -> UIMenu {
    func element(_ node: TVPageChip.MenuNode) -> UIMenuElement {
      switch node {
      case let .option(option, isSelected):
        var attributes: UIMenuElement.Attributes = []
        if !option.isEnabled { attributes.insert(.disabled) }
        if option.isDestructive { attributes.insert(.destructive) }
        if menu.keepsPresented { attributes.insert(.keepsMenuPresented) }
        let action = UIAction(title: option.title, image: option.systemImage.flatMap { UIImage(systemName: $0) },
                              identifier: UIAction.Identifier(option.id),
                              attributes: attributes,
                              state: isSelected ? .on : .off) { _ in onOption(option.id) }
        action.subtitle = option.subtitle
        return action
      case let .section(title, children):
        return UIMenu(title: title ?? "", options: .displayInline, children: children.map(element))
      case let .submenu(title, subtitle, children):
        let submenu = UIMenu(title: title, children: children.map(element))
        submenu.subtitle = subtitle
        return submenu
      }
    }
    return UIMenu(children: menu.nodes.map(element))
  }

  /// What the pill's width depends on — not its menu (a genre menu is 115 options).
  private struct WidthKey: Hashable {
    let title: String
    let systemImage: String?
    let picture: String?
    let isActive: Bool
    let hasMenu: Bool
    let showsTitle: Bool
    let isLabel: Bool
    let category: UIContentSizeCategory
  }

  private static var widthCache: [WidthKey: CGFloat] = [:]
  private static var heightByCategory: [UIContentSizeCategory: CGFloat] = [:]
  private static let prototype = UIButton(configuration: .bordered())

  /// The row's height: a system button with a `.body` title at the current content
  /// size. Prominent and bordered can differ by a point; the row takes the taller.
  static var rowHeight: CGFloat {
    let category = TVPageCellMetrics.contentSizeCategory
    if let cached = heightByCategory[category] { return cached }
    let plain = measuredSize(for: TVPageChip(id: "row", title: "Ag")).height
    let active = measuredSize(for: TVPageChip(id: "row", title: "Ag", isActive: true)).height
    let height = ceil(max(plain, active))
    heightByCategory[category] = height
    return height
  }

  /// The pill's own width, measured on a prototype system button with the same
  /// configuration — what a filter row needs to push its trailing pills to the edge
  /// exactly (a flexible edge over estimated widths lands short). An icon-only pill
  /// is a circle: as wide as the row is tall.
  static func fittingWidth(for chip: TVPageChip) -> CGFloat {
    if !chip.showsTitle, !chip.showsChevron { return rowHeight }
    let category = TVPageCellMetrics.contentSizeCategory
    let key = WidthKey(title: chip.title, systemImage: chip.systemImage, picture: chip.picture, isActive: chip.isActive,
                       hasMenu: chip.menu != nil, showsTitle: chip.showsTitle, isLabel: chip.isLabel,
                       category: category)
    if let cached = widthCache[key] { return cached }
    let width = ceil(measuredSize(for: chip).width)
    widthCache[key] = width
    return width
  }

  private static func measuredSize(for chip: TVPageChip) -> CGSize {
    prototype.traitOverrides.preferredContentSizeCategory = TVPageCellMetrics.contentSizeCategory
    prototype.configuration = configuration(for: chip)
    return prototype.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
  }

  /// A reused cell's pill forgets its handlers and any chip waiting on a closed menu.
  func prepareForReuse() {
    onSelect = nil
    onOption = nil
    onSelection = nil
    pending = nil
  }
}

/// The chip as a collection item (filter rows, strips): the cell only hosts a
/// `TVPageChipView` in its content view. Not focusable itself; the pill's button is.
@MainActor
final class TVPageChipCell: UICollectionViewCell {
  private let chipView = TVPageChipView()

  var onSelect: (() -> Void)? {
    get { chipView.onSelect }
    set { chipView.onSelect = newValue }
  }
  var onOption: ((String) -> Void)? {
    get { chipView.onOption }
    set { chipView.onOption = newValue }
  }
  var onSelection: ((Set<String>) -> Void)? {
    get { chipView.onSelection }
    set { chipView.onSelection = newValue }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    chipView.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(chipView)
    NSLayoutConstraint.activate([
      chipView.topAnchor.constraint(equalTo: contentView.topAnchor),
      chipView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      chipView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      chipView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(chip: TVPageChip) { chipView.configure(chip: chip) }

  override var canBecomeFocused: Bool { false }
  override var preferredFocusEnvironments: [UIFocusEnvironment] { [chipView] }

  override func prepareForReuse() {
    super.prepareForReuse()
    chipView.prepareForReuse()
  }
}

// MARK: - Wide card

/// A `TVCardView` — the system's floating platter, the UIKit side of SwiftUI's `.card`
/// button style — holding a thumbnail and up to three lines of text. The platter, its
/// focus lift, tilt and white fill are the card view's; the cell fills the
/// `contentView`, the container `TVLockupView` says subviews belong in.
///
/// A title's poster fills the platter's leading edge top to bottom; a person gets a
/// circle — their photo, or initials on a quiet disc — inset by the padding. Text: title in `.body` (two lines), then in
/// `.caption2` the original title when that is what matched, and year · genres.
@MainActor
final class TVPageWideCardCell: UICollectionViewCell, TVContextMenuPreviewSource {
  private let cardView = TVCardView()
  private lazy var cardLeading = cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)
  private lazy var cardTrailing = cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
  private let platterShadow = TVPagePlatterShadow()
  private let thumbnail = UIImageView()
  /// A person's photo or initials in a circle — a still image, like the poster
  /// thumbnail. Not a monogram content view: that lockup is focusable and lifts
  /// itself, layer by layer, inside the focused card, and it kept stale initials
  /// across reuse ("KT" on Stephen Robert Morse, 2026-09-26).
  private let avatar = UIImageView()
  private let titleLabel = UILabel()
  private let originalLabel = UILabel()
  private let detailLabel = UILabel()
  private let text = UIStackView()
  private var textLeading: NSLayoutConstraint!

  private var imageTask: Task<Void, Never>?
  private var currentURL: URL?
  /// Whose circle `avatar` holds.
  private var avatarPersonID: String?
  /// The role's face `avatar` holds; nil for the person's own photo or initials.
  private var avatarRoleURL: URL?

  private static let textGap: CGFloat = 24

  private static var thumbnailSize: CGSize {
    let height = TVPageLayout.cardHeight
    return CGSize(width: (height * CardAspect.poster.ratio).rounded(), height: height)
  }

  private static var avatarDiameter: CGFloat { TVPageLayout.cardHeight - TVPageLayout.cardPadding * 2 }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false

    cardView.translatesAutoresizingMaskIntoConstraints = false
    // Focus stays on the cell. On the card itself a long press opened no menu: the collection
    // view was never asked for one.
    cardView.isUserInteractionEnabled = false
    contentView.addSubview(platterShadow)
    contentView.addSubview(cardView)

    let host = cardView.contentView
    // The system platter (default `cardBackgroundColor`) is clear at rest in dark mode
    // and white under focus. The look at rest is ours (`TVPagePlatter`).
    // The content view clips to the platter's corners, which is what rounds the poster's
    // leading edge.
    host.layer.cornerRadius = TVPagePlatter.cornerRadius
    host.layer.cornerCurve = .continuous
    host.clipsToBounds = true

    thumbnail.translatesAutoresizingMaskIntoConstraints = false
    thumbnail.contentMode = .scaleAspectFill
    thumbnail.clipsToBounds = true
    host.addSubview(thumbnail)

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.contentMode = .scaleAspectFill
    avatar.clipsToBounds = true
    avatar.layer.cornerRadius = Self.avatarDiameter / 2
    host.addSubview(avatar)

    titleLabel.font = Self.font(.body, weight: .medium)
    titleLabel.numberOfLines = 2
    originalLabel.font = UIFont.preferredFont(forTextStyle: .caption2)
    originalLabel.numberOfLines = 1
    detailLabel.font = UIFont.preferredFont(forTextStyle: .caption2)
    detailLabel.numberOfLines = 1
    for label in [titleLabel, originalLabel, detailLabel] {
      label.adjustsFontForContentSizeCategory = true
      text.addArrangedSubview(label)
    }
    text.axis = .vertical
    text.spacing = 4
    text.setCustomSpacing(10, after: originalLabel)
    text.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(text)
    applyFocusColors(false)

    let size = Self.thumbnailSize
    textLeading = text.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: size.width + Self.textGap)
    NSLayoutConstraint.activate([
      cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
      cardLeading, cardTrailing,
      cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      thumbnail.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      thumbnail.topAnchor.constraint(equalTo: host.topAnchor),
      thumbnail.bottomAnchor.constraint(equalTo: host.bottomAnchor),
      thumbnail.widthAnchor.constraint(equalTo: thumbnail.heightAnchor, multiplier: CardAspect.poster.ratio),

      avatar.leadingAnchor.constraint(equalTo: host.leadingAnchor, constant: TVPageLayout.cardPadding * 1.5),
      avatar.centerYAnchor.constraint(equalTo: host.centerYAnchor),
      avatar.heightAnchor.constraint(equalToConstant: Self.avatarDiameter),
      avatar.widthAnchor.constraint(equalToConstant: Self.avatarDiameter),

      textLeading,
      text.trailingAnchor.constraint(lessThanOrEqualTo: host.trailingAnchor, constant: -Self.textGap),
      text.centerYAnchor.constraint(equalTo: host.centerYAnchor)
    ])
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: TVPageWideCardCell, _) in
      cell.redrawMonogramIfNeeded()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    platterShadow.surround(cardView, in: bounds)
  }

  /// Under an open menu the system lifts a picture of the focused card: the menu takes focus,
  /// and the live card's text would turn white on the still white platter.
  var contextMenuPreviewView: UIView? { cardView }
  var contextMenuPreviewCornerRadius: CGFloat { TVPagePlatter.cornerRadius(of: cardView) }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if presses.contains(where: { $0.type == .playPause || $0.type == .select }) {
      TVUIKitContextMenuBuilder.cardPressBegan(self)
    }
    super.pressesBegan(presses, with: event)
  }

  /// Colour only, like the poster caption: the platter's lift, tilt and white fill are
  /// the card view's. `TVLockupViewComponent` would be the lockup's own hook for this,
  /// but the lockup only calls it for its *own* focus — here the cell holds focus (so
  /// selection, focus memory and the context menu stay the collection view's) and the
  /// card only follows it as an ancestor (measured 2026-09-25: never called).
  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
      || context.nextFocusedView?.isDescendant(of: self) == true
    coordinator.addCoordinatedAnimations({ [weak self] in
      self?.applyFocusColors(focused)
    })
  }

  /// The name behind a monogram on screen (no photo): redrawn in the platter's colours.
  private var monogramName: String?
  private var isFocusedLook = false

  private func applyFocusColors(_ focused: Bool) {
    isFocusedLook = focused
    if let monogramName {
      // Light ink on the white focused platter, like the text beside it.
      let traits = focused ? UITraitCollection(userInterfaceStyle: .light) : traitCollection
      avatar.image = TVUIKitTileArtwork.monogram(name: monogramName, diameter: Self.avatarDiameter,
                                                         traits: traits, photoURL: currentURL)
    }
    TVPagePlatter.dress(cardView.contentView, focused: focused)
    setNeedsLayout()
    platterShadow.alpha = focused ? 0 : 1
    titleLabel.textColor = focused ? .black : .label
    let secondary = focused ? UIColor.black.withAlphaComponent(0.6) : .secondaryLabel
    originalLabel.textColor = secondary
    detailLabel.textColor = secondary
  }

  private func redrawMonogramIfNeeded() {
    applyFocusColors(isFocusedLook)
  }

  /// The card view sizes its platter from `contentSize` (a system default otherwise,
  /// ~500 wide whatever the frame). `TVPageCellMetrics` measured which content size
  /// puts the resting platter on the HIG column.
  func apply(recipe: TVPageCellRecipe, usesArtWidth: Bool = false) {
    cardLeading.constant = usesArtWidth ? -recipe.artInsets.leading : 0
    cardTrailing.constant = usesArtWidth ? recipe.artInsets.trailing : 0
    setNeedsLayout()
    if cardView.contentSize != recipe.posterContentSize {
      cardView.contentSize = recipe.posterContentSize
    }
  }

  func configure(card: MediaCard, match: String?, omittingGenreIDs: Set<String> = []) {
    ShownCards.shared.note(card)
    monogramName = nil
    thumbnail.isHidden = false
    avatar.isHidden = true
    textLeading.constant = Self.thumbnailSize.width + Self.textGap
    titleLabel.text = card.title
    let original = Self.matchedOriginal(card, match: match)
    originalLabel.text = original
    originalLabel.isHidden = original == nil
    detailLabel.text = Self.detail(for: card, omittingGenreIDs: omittingGenreIDs)
    detailLabel.isHidden = detailLabel.text == nil
    // The cell takes focus; the card inside carries the same id and label for XCUI.
    let cardID = "piratic.card.\(card.id)"
    accessibilityIdentifier = cardID
    cardView.accessibilityIdentifier = cardID
    let label = [card.title, original, detailLabel.text].compactMap { $0 }.joined(separator: ", ")
    accessibilityLabel = label
    cardView.accessibilityLabel = label
    loadThumbnail(URL(string: card.coverURL))
  }

  func configure(person: TVUIKitPerson) {
    thumbnail.isHidden = true
    avatar.isHidden = false
    textLeading.constant = TVPageLayout.cardPadding * 1.5 + Self.avatarDiameter + Self.textGap
    loadAvatar(person)
    titleLabel.text = person.name
    originalLabel.text = nil
    originalLabel.isHidden = true
    detailLabel.text = person.caption
    detailLabel.isHidden = person.caption == nil
    let personID = "piratic.card.person.\(person.id)"
    accessibilityIdentifier = personID
    cardView.accessibilityIdentifier = personID
    let label = [person.name, person.caption].compactMap { $0 }.joined(separator: ", ")
    accessibilityLabel = label
    cardView.accessibilityLabel = label
  }

  func configurePlaceholder() {
    thumbnail.isHidden = false
    avatar.isHidden = true
    titleLabel.text = nil
    originalLabel.isHidden = true
    detailLabel.isHidden = true
    thumbnail.image = placeholder
  }

  /// The original title, when the search matched it and it says something the local
  /// title does not.
  private static func matchedOriginal(_ card: MediaCard, match: String?) -> String? {
    guard let match, !match.isEmpty,
          let original = card.subtitle?.trimmingCharacters(in: .whitespaces), !original.isEmpty,
          original.caseInsensitiveCompare(card.title) != .orderedSame,
          original.range(of: match, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    else { return nil }
    return original
  }

  /// "2021  Боевик" / "2019–2024  Драма" — year then genre, same words as a
  /// catalog cover (`catalogCaption`). No running time: in a result list those two
  /// are what tell two same-named titles apart. A collection has neither, so its
  /// counters (items, views) take the line instead.
  private static func detail(for card: MediaCard, omittingGenreIDs: Set<String> = []) -> String? {
    if let caption = card.catalogCaption(omittingGenreIDs: omittingGenreIDs) { return caption }
    let stats = card.captionStats.map(\.value).filter { !$0.isEmpty }
    return stats.isEmpty ? nil : stats.joined(separator: "\u{2003}")
  }

  private var placeholder: UIImage {
    TVUIKitTileArtwork.placeholder(size: Self.thumbnailSize, cornerRadius: 0, traits: traitCollection)
  }

  /// The person's photo, or their face in the role (`TVUIKitPerson.characterArt`) once it is
  /// here: until then, and where it does not load, the photo stays.
  private func loadAvatar(_ person: TVUIKitPerson) {
    imageTask?.cancel()
    imageTask = nil
    let art = person.characterArt
    let url = art ?? person.photoURL
    currentURL = url
    let diameter = Self.avatarDiameter
    avatar.layer.cornerRadius = diameter / 2
    // The same card asked again (its role's face arrived): what it shows is not taken away.
    // A role's face the person no longer has is: it goes back to the photo or the initials.
    let keepsPhoto = avatarPersonID == person.id && avatar.image != nil && monogramName == nil
      && (avatarRoleURL == nil || avatarRoleURL == art)
    avatarPersonID = person.id
    let size = CGSize(width: diameter, height: diameter)
    // A role's face sits at the top of its 2:3 picture: decoded whole, cut by `displayable`.
    let artSize = CGSize(width: diameter, height: diameter * 1.5)
    if let art, let face = TVUIKitPersonPhoto.displayable(TVUIKitRemoteImage.cached(url: art, size: artSize), url: art) {
      monogramName = nil
      avatarRoleURL = art
      avatar.image = face
      return
    }
    let photo = person.photoURL.flatMap { TVUIKitRemoteImage.cached(url: $0, size: size) }
    if let photo {
      monogramName = nil
      avatarRoleURL = nil
      avatar.image = photo
      if art == nil { return }
    } else if !keepsPhoto {
      let traits = isFocusedLook ? UITraitCollection(userInterfaceStyle: .light) : traitCollection
      monogramName = person.name
      avatarRoleURL = nil
      avatar.image = TVUIKitTileArtwork.monogram(name: person.name, diameter: diameter, traits: traits, photoURL: url)
    }
    guard let url else { return }
    let photoURL = photo == nil ? person.photoURL : nil
    imageTask = Task { [weak self] in
      if let art {
        let image = await TVUIKitRemoteImage.load(url: art, size: artSize)
        guard let self, !Task.isCancelled, self.currentURL == url else { return }
        if let face = TVUIKitPersonPhoto.displayable(image, url: art) {
          self.monogramName = nil
          self.avatarRoleURL = art
          UIView.transition(with: self.avatar, duration: 0.2, options: .transitionCrossDissolve) {
            self.avatar.image = face
          }
          return
        }
      }
      guard let photoURL else { return }
      let image = await TVUIKitRemoteImage.load(url: photoURL, size: size)
      guard let self, !Task.isCancelled, self.currentURL == url, let image else { return }
      self.monogramName = nil
      self.avatarRoleURL = nil
      self.avatar.image = image
    }
  }

  private func loadThumbnail(_ url: URL?) {
    imageTask?.cancel()
    imageTask = nil
    currentURL = url
    let size = Self.thumbnailSize
    guard let url else {
      thumbnail.image = placeholder
      return
    }
    if let hit = TVUIKitRemoteImage.cached(url: url, size: size) {
      thumbnail.image = hit
      return
    }
    thumbnail.image = placeholder
    imageTask = Task { [weak self] in
      let image = await TVUIKitRemoteImage.load(url: url, size: size)
      guard let self, !Task.isCancelled, self.currentURL == url, let image else { return }
      self.thumbnail.image = image
    }
  }

  private static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
    let descriptor = UIFont.preferredFont(forTextStyle: style).fontDescriptor
      .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
    return UIFont(descriptor: descriptor, size: 0)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    imageTask?.cancel()
    imageTask = nil
    currentURL = nil
    thumbnail.image = nil
    avatarPersonID = nil
    avatarRoleURL = nil
    avatar.image = nil
    monogramName = nil
    titleLabel.text = nil
    originalLabel.text = nil
    detailLabel.text = nil
    accessibilityIdentifier = nil
    cardView.accessibilityIdentifier = nil
    applyFocusColors(false)
  }
}

// MARK: - Layout debug

/// `-PIRATICLayoutDebug`: a translucent fill per section (the decoration background the
/// layout adds behind each), cycling colours by section index, so a section's content
/// insets show as the coloured margin around its cells.
final class TVPageDebugSectionBackground: UICollectionReusableView {
  static let palette: [UIColor] = [.systemBlue, .systemGreen, .systemRed, .systemYellow, .systemPurple, .systemOrange, .systemTeal]

  override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
    super.apply(layoutAttributes)
    let color = Self.palette[layoutAttributes.indexPath.section % Self.palette.count]
    backgroundColor = color.withAlphaComponent(0.22)
    layer.borderColor = color.cgColor
    layer.borderWidth = 2
  }
}

// MARK: - Header

/// A row's title that opens the row whole: a system button drawn as the title is. It takes
/// focus only while its own row or itself has it, so Down goes from row to row past the titles.
/// The title, count and chevron share the same system focus plate.
@MainActor
final class TVPageTitleButton: UIButton {
  static let inset: CGFloat = 20

  private let heading = UILabel()
  private let countLabel = TVPageCountLabel()
  private let chevron = UIImageView(image: UIImage(systemName: "chevron.forward.circle.fill"))

  var isReachable = false {
    didSet {
      guard isReachable != oldValue else { return }
      let update = { self.chevron.alpha = self.isReachable ? 1 : 0 }
      if window != nil {
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction],
                       animations: update)
      } else {
        update()
      }
    }
  }

  override var canBecomeFocused: Bool { isReachable && super.canBecomeFocused }

  init() {
    super.init(frame: .zero)
    var configuration = UIButton.Configuration.plain()
    configuration.cornerStyle = .capsule
    self.configuration = configuration

    heading.font = TVPageHeaderView.titleFont
    heading.adjustsFontForContentSizeCategory = true
    heading.lineBreakMode = .byTruncatingTail
    // The button's configuration has no title of its own. Size it from the stack
    // instead of letting its intrinsic width compress the visible heading to zero.
    setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
    heading.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
    chevron.alpha = 0

    let content = UIStackView(arrangedSubviews: [heading, countLabel, chevron])
    content.alignment = .center
    content.spacing = 12
    content.isUserInteractionEnabled = false
    content.accessibilityElementsHidden = true
    content.translatesAutoresizingMaskIntoConstraints = false
    addSubview(content)
    let trailing = content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
    trailing.priority = .defaultHigh
    NSLayoutConstraint.activate([
      content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
      trailing,
      content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
      content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
    ])
    configurationUpdateHandler = { button in
      guard let button = button as? TVPageTitleButton else { return }
      let ink: UIColor = button.isFocused ? .black : .secondaryLabel
      button.heading.textColor = ink
      button.countLabel.textColor = ink
      button.countLabel.backgroundColor = button.isFocused
        ? UIColor.black.withAlphaComponent(0.10) : TVPagePlatter.quietFill
      button.chevron.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline, scale: .large)
        .applying(UIImage.SymbolConfiguration(hierarchicalColor: ink))
    }
  }

  func configure(title: String, count: String?) {
    heading.text = title
    countLabel.text = count
    countLabel.isHidden = count == nil
    accessibilityLabel = count.map { "\(title), \($0)" } ?? title
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Row title, leading on the same column as the first card: `.headline` in secondary.
/// Trailing actions are the same system pills Search uses (`TVPageChip`), at the
/// filter row's own size (`chipHeight` × `fittingWidth`) — not a scaled-down copy.
@MainActor
final class TVPageHeaderView: UICollectionReusableView {
  private let titleLabel = UILabel()
  private let countLabel = TVPageCountLabel()
  /// Fits the header's fixed height.
  private static let markSide: CGFloat = 48
  private let markView = UIImageView()
  private var mark: ServiceMark?
  private let titlePlate = UIView()
  private(set) lazy var titles = UIStackView(arrangedSubviews: [markView, titleLabel, countLabel, titlePlate])
  private let actionsStack = UIStackView()
  private var actionCells: [TVPageChipView] = []
  private var actionWidth: [NSLayoutConstraint] = []
  private var actionHeight: [NSLayoutConstraint] = []
  private var chips: [TVPageChip] = []
  /// The pills stand at the trailing edge, so nothing is straight above the cards of the
  /// other columns: Up from them had nowhere to go. This covers the header beside the pills.
  private let pillsGuide = UIFocusGuide()
  /// Beside the pills, as tall as the header.
  private lazy var guideToPills = [
    pillsGuide.trailingAnchor.constraint(equalTo: actionsStack.leadingAnchor),
    pillsGuide.bottomAnchor.constraint(equalTo: bottomAnchor),
  ]
  /// To the title of a row without pills: a line across the whole row, along the header's top.
  /// The lifted card grows into the header, and focus passes by a guide the card overlaps.
  private lazy var guideToTitle = [
    pillsGuide.trailingAnchor.constraint(equalTo: trailingAnchor),
    pillsGuide.heightAnchor.constraint(equalToConstant: 1),
  ]
  /// The way back, under the pills: a short first row has no card there.
  private let cardsGuide = UIFocusGuide()
  private let titleButton = TVPageTitleButton()
  var focusableTitle: UIView? { opensWhole ? titleButton : nil }
  private var opensWhole = false
  /// The way back from the title, across the whole row.
  private let rowGuide = UIFocusGuide()
  var onTitleSelect: (() -> Void)?
  var onChipOption: ((String, String) -> Void)?
  var onChipSelection: ((String, Set<String>) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    // `TypeScale.rowHeader` in UIKit terms: headline **semibold**, secondary. The
    // bare headline text style on tvOS renders regular, which is not the shelf title.
    titleLabel.font = Self.font(.headline, weight: .semibold)
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = .secondaryLabel
    titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    titleLabel.lineBreakMode = .byTruncatingTail
    countLabel.setContentHuggingPriority(.required, for: .horizontal)
    countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    titles.axis = .horizontal
    titles.alignment = .center
    titles.spacing = 12
    // The focused title's plate stands out by its inset and grows a few points more; the mark stays clear of it.
    titles.setCustomSpacing(TVPageTitleButton.inset + 12, after: markView)
    markView.isHidden = true
    markView.setContentHuggingPriority(.required, for: .horizontal)
    markView.setContentCompressionResistancePriority(.required, for: .horizontal)
    let spacer = UIView()
    titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)

    actionsStack.axis = .horizontal
    actionsStack.alignment = .center
    actionsStack.spacing = 12
    actionsStack.setContentHuggingPriority(.required, for: .horizontal)

    let stack = UIStackView(arrangedSubviews: [titles, spacer, actionsStack])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 24
    stack.setCustomSpacing(0, after: titles)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])
    // The plate extends left of the text column and rises with the other header content.
    titleButton.translatesAutoresizingMaskIntoConstraints = false
    titleButton.isHidden = true
    titleButton.addAction(UIAction { [weak self] _ in self?.onTitleSelect?() }, for: .primaryActionTriggered)
    titlePlate.isHidden = true
    titlePlate.addSubview(titleButton)
    addLayoutGuide(rowGuide)
    rowGuide.isEnabled = false
    NSLayoutConstraint.activate([
      titleButton.leadingAnchor.constraint(equalTo: titlePlate.leadingAnchor, constant: -TVPageTitleButton.inset),
      titleButton.trailingAnchor.constraint(equalTo: titlePlate.trailingAnchor),
      titleButton.topAnchor.constraint(equalTo: titlePlate.topAnchor),
      titleButton.bottomAnchor.constraint(equalTo: titlePlate.bottomAnchor),
      rowGuide.leadingAnchor.constraint(equalTo: leadingAnchor),
      rowGuide.trailingAnchor.constraint(equalTo: trailingAnchor),
      rowGuide.topAnchor.constraint(equalTo: titleButton.bottomAnchor),
      rowGuide.heightAnchor.constraint(equalToConstant: 1)
    ])
    pillsGuide.isEnabled = false
    cardsGuide.isEnabled = false
    addLayoutGuide(pillsGuide)
    addLayoutGuide(cardsGuide)
    NSLayoutConstraint.activate([
      pillsGuide.leadingAnchor.constraint(equalTo: leadingAnchor),
      pillsGuide.topAnchor.constraint(equalTo: topAnchor),
      cardsGuide.leadingAnchor.constraint(equalTo: actionsStack.leadingAnchor),
      cardsGuide.trailingAnchor.constraint(equalTo: actionsStack.trailingAnchor),
      cardsGuide.topAnchor.constraint(equalTo: bottomAnchor),
      cardsGuide.heightAnchor.constraint(equalToConstant: 1)
    ] + guideToPills)
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TVPageHeaderView, _) in
      for (cell, chip) in zip(view.actionCells, view.chips) {
        cell.configure(chip: chip)
      }
      view.applyActionSizes()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// A Dynamic Type text style with a weight — the style's descriptor plus the trait,
  /// so it keeps tracking the content size category.
  private static func font(_ style: UIFont.TextStyle, weight: UIFont.Weight) -> UIFont {
    let descriptor = UIFont.preferredFont(forTextStyle: style).fontDescriptor
      .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
    return UIFont(descriptor: descriptor, size: 0)
  }

  /// The row title's face, for whatever else has to draw one in the same type — the
  /// titles over a strip's groups.
  static var titleFont: UIFont { font(.headline, weight: .semibold) }

  /// What a lifted card must clear, in `titles`' own coordinates: the words and the chevron.
  var titleSpan: CGRect { titles.bounds }

  func configure(id: String, title: String, count: String?, actions: [TVPageChip] = [], opensWhole: Bool = false,
                 mark: ServiceMark? = nil) {
    self.opensWhole = opensWhole
    if mark != self.mark {
      self.mark = mark
      markView.image = mark?.image(side: Self.markSide)
      markView.isHidden = mark == nil
    }
    titleLabel.text = title
    titleLabel.isHidden = opensWhole
    titlePlate.isHidden = !opensWhole
    titleButton.isHidden = !opensWhole
    if opensWhole { titleButton.configure(title: title, count: count) }
    titleButton.accessibilityIdentifier = "piratic.rowTitle.\(id)"
    countLabel.text = count
    countLabel.isHidden = opensWhole || count == nil
    accessibilityLabel = count.map { "\(title), \($0)" } ?? title
    rebuildActions(actions)
  }

  /// The row under a hero stands on the picture's black foot while the page is at the top:
  /// in light appearance its title is drawn for dark there, like the hero's own words, and
  /// goes back to the page's appearance once the picture has cleared it.
  func setOverPicture(_ over: Bool, animated: Bool) {
    let style: UIUserInterfaceStyle = over ? .dark : .unspecified
    guard overrideUserInterfaceStyle != style else { return }
    guard animated, window != nil else {
      overrideUserInterfaceStyle = style
      return
    }
    UIView.transition(with: self, duration: 0.2,
                      options: [.transitionCrossDissolve, .allowUserInteraction, .beginFromCurrentState]) {
      self.overrideUserInterfaceStyle = style
    }
  }

  /// Joins the pills and the cards under them. Each guide is on only while focus is on the
  /// other side of it, so neither catches a move from the tab bar or the sidebar.
  /// - Parameters:
  ///   - cardsFocused: focus is on a card of this header's own section.
  ///   - headerFocused: focus is in this header, on a pill or on the title.
  ///   - returningToTitle: the navigation stack can restore the selected title.
  ///   - returnCard: the card Down from a pill goes to; nil unless a pill has focus.
  func updateFocusGuides(cardsFocused: Bool, headerFocused: Bool, returningToTitle: Bool, returnCard: UIView?) {
    let spansRow = opensWhole && actionCells.isEmpty
    NSLayoutConstraint.deactivate(spansRow ? guideToPills : guideToTitle)
    NSLayoutConstraint.activate(spansRow ? guideToTitle : guideToPills)
    pillsGuide.preferredFocusEnvironments = opensWhole ? [titleButton] : actionCells
    pillsGuide.isEnabled = cardsFocused && (opensWhole || !actionCells.isEmpty)
    for guide in [cardsGuide, rowGuide] {
      guide.preferredFocusEnvironments = returnCard.map { [$0] } ?? []
    }
    cardsGuide.isEnabled = returnCard != nil && !opensWhole
    rowGuide.isEnabled = returnCard != nil && opensWhole
    titleButton.isReachable = opensWhole && (cardsFocused || headerFocused || returningToTitle)
  }

  /// The Search filter pill's size: same cell, same measured width, same height.
  static func actionSize(for chip: TVPageChip) -> CGSize {
    CGSize(width: max(TVPageChipView.fittingWidth(for: chip), TVPageLayout.chipHeight),
           height: TVPageLayout.chipHeight)
  }

  private func rebuildActions(_ actions: [TVPageChip]) {
    // Same pills, maybe a different `isActive` (Following's Unwatched/All): keep the
    // cells so Select on a segment does not rebuild the header and drop focus.
    if chips.map(\.id) == actions.map(\.id), actionCells.count == actions.count {
      chips = actions
      zip(actionCells, actions).forEach { $0.configure(chip: $1) }
      applyActionSizes()
      return
    }
    chips = actions
    actionCells.forEach { $0.removeFromSuperview() }
    actionCells.removeAll()
    actionWidth.removeAll()
    actionHeight.removeAll()
    actionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
    for chip in actions {
      let cell = TVPageChipView()
      cell.translatesAutoresizingMaskIntoConstraints = false
      cell.configure(chip: chip)
      cell.onOption = { [weak self] option in self?.onChipOption?(chip.id, option) }
      cell.onSelection = { [weak self] selection in self?.onChipSelection?(chip.id, selection) }
      cell.onSelect = { [weak self] in self?.onChipOption?(chip.id, chip.id) }
      cell.setContentCompressionResistancePriority(.required, for: .horizontal)
      let size = Self.actionSize(for: chip)
      let width = cell.widthAnchor.constraint(equalToConstant: size.width)
      let height = cell.heightAnchor.constraint(equalToConstant: size.height)
      NSLayoutConstraint.activate([width, height])
      actionsStack.addArrangedSubview(cell)
      actionCells.append(cell)
      actionWidth.append(width)
      actionHeight.append(height)
    }
  }

  /// Header pills keep the measured system-button size. A content-size change does not
  /// rebuild the cells (that would drop focus), so the constants move with the font.
  private func applyActionSizes() {
    for (index, chip) in chips.enumerated() where actionWidth.indices.contains(index) {
      let size = Self.actionSize(for: chip)
      actionWidth[index].constant = size.width
      actionHeight[index].constant = size.height
    }
  }
}
#endif
