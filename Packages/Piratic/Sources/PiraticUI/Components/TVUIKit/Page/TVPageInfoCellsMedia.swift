#if os(tvOS)
//
//  TVPageInfoCellsMedia.swift
//  PiraticUI
//
//  What is not text in a box: a grid of stills that opens the whole gallery, a company's
//  logo, and a column of specifications. See `TVPageInfoCells.swift` for the platter
//  they sit on.
//

import TVUIKit
import UIKit

// MARK: - Stills

@MainActor
final class TVPageGalleryCell: TVPageInfoCardCell {
  private let body = TVPageGalleryContent()

  override init(frame: CGRect) {
    super.init(frame: frame)
    install(body)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ gallery: TVPageInfoCard.Gallery, artSize: CGSize) {
    body.configure(gallery, artSize: artSize)
    accessibilityIdentifier = "piratic.gallery.\(gallery.id)"
    accessibilityLabel = gallery.accessibilityLabel
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    body.cancelLoads()
  }
}

/// Up to six stills in a grid that **adapts to how many there are** (Sasha, 2026-10-11) and fills
/// the platter edge to edge — the platter's rounded corners clip it. One is the whole platter, two
/// stand side by side, three are two over one wide, four two by two, five three over two wide,
/// six three over three: whichever way gives a still the shape closest to a still's own 16:9, and a
/// short last row's tiles widen to fill it.
@MainActor
final class TVPageGalleryContent: TVPageCardContent {
  static let stillCount = TVPageInfoCard.Gallery.stillCount
  private static let gap: CGFloat = 2
  private static let stillAspect: CGFloat = 16.0 / 9.0

  private let tiles: [UIImageView] = (0..<TVPageGalleryContent.stillCount).map { _ in UIImageView() }
  private var urls: [URL] = []
  private var tasks: [Task<Void, Never>?] = Array(repeating: nil, count: TVPageGalleryContent.stillCount)

  override init(frame: CGRect) {
    super.init(frame: frame)
    for tile in tiles {
      tile.contentMode = .scaleAspectFill
      tile.clipsToBounds = true
      tile.backgroundColor = UIColor.label.withAlphaComponent(0.08)
      tile.isHidden = true
      addSubview(tile)
    }
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Where each of `count` stills goes in a platter `size` big: the column count that makes a
  /// full row's tiles closest to a still's own shape, rows filled from the top, a short last row's
  /// tiles widened to fill it.
  static func frames(count: Int, in size: CGSize) -> [CGRect] {
    let count = min(max(count, 0), stillCount)
    guard count > 0, size.width > 0, size.height > 0 else { return [] }
    let gap = Self.gap
    func tile(columns: Int) -> CGSize {
      let rows = Int(ceil(Double(count) / Double(columns)))
      return CGSize(width: (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns),
                    height: (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
    }
    // How far a tile's shape is from a still's, as a ratio either way round; the wider split wins a tie.
    func misfit(_ tile: CGSize) -> CGFloat {
      let ratio = (tile.width / tile.height) / stillAspect
      return ratio >= 1 ? ratio : 1 / ratio
    }
    let columns = (1...count).min { lhs, rhs in
      let (left, right) = (misfit(tile(columns: lhs)), misfit(tile(columns: rhs)))
      return abs(left - right) < 0.0001 ? lhs > rhs : left < right
    } ?? 1

    let rows = Int(ceil(Double(count) / Double(columns)))
    let height = (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows)
    var frames: [CGRect] = []
    for row in 0..<rows {
      let inRow = min(columns, count - row * columns)
      let width = (size.width - gap * CGFloat(inRow - 1)) / CGFloat(inRow)
      for column in 0..<inRow {
        frames.append(CGRect(x: CGFloat(column) * (width + gap), y: CGFloat(row) * (height + gap),
                             width: width, height: height))
      }
    }
    return frames
  }

  func configure(_ gallery: TVPageInfoCard.Gallery, artSize: CGSize) {
    urls = Array(gallery.images.prefix(Self.stillCount))
    let frames = Self.frames(count: urls.count, in: artSize)
    for index in tiles.indices { load(index, size: frames.indices.contains(index) ? frames[index].size : .zero) }
    setNeedsLayout()
  }

  private func load(_ index: Int, size: CGSize) {
    tasks[index]?.cancel()
    tasks[index] = nil
    guard urls.indices.contains(index), size != .zero else {
      tiles[index].image = nil
      return
    }
    let url = urls[index]
    if let hit = TVUIKitRemoteImage.cached(url: url, size: size) {
      tiles[index].image = hit
      return
    }
    tiles[index].image = nil
    tasks[index] = Task { [weak self] in
      let image = await TVUIKitRemoteImage.load(url: url, size: size)
      guard let self, !Task.isCancelled, self.urls.indices.contains(index),
            self.urls[index] == url, let image else { return }
      self.tiles[index].image = image
    }
  }

  func cancelLoads() {
    for index in tasks.indices {
      tasks[index]?.cancel()
      tasks[index] = nil
      tiles[index].image = nil
      tiles[index].isHidden = true
    }
    urls = []
  }

  override func applyFocusLook(_ focused: Bool) {}

  override func layoutSubviews() {
    super.layoutSubviews()
    let frames = Self.frames(count: urls.count, in: bounds.size)
    for (index, tile) in tiles.enumerated() {
      tile.isHidden = !frames.indices.contains(index)
      if frames.indices.contains(index) { tile.frame = frames[index] }
    }
  }
}

// MARK: - Company

/// A studio's or a network's logo, a borderless button (Sasha, 2026-12-26): no card, no words at
/// rest, its name in one line under it with the focus, as under a poster. The lift, the growth and
/// the tilt are the system's own image effect (`adjustsImageWhenAncestorFocused`, what SwiftUI's
/// `.borderless` gives an image); nothing here moves the logo.
///
/// Every logo is drawn into a picture of the slot's size, so they all grow by the same share.
/// A company with no logo has its name drawn there instead, and no second one under it.
@MainActor
final class TVPageCompanyCell: UICollectionViewCell {
  /// The tallest a logo gets.
  static let artHeight: CGFloat = 100
  /// Clear on each side of the widest one.
  static let sidePadding: CGFloat = 8
  private static let pictureCornerRadius: CGFloat = 12
  private static let nameFont = TVPageFonts.font(.headline, weight: .semibold)

  private let logoView = UIImageView()
  private let captionView = TVPageCaptionView()
  private var company: TVPageInfoCard.Company?
  private var mark: CompanyMark?
  private var task: Task<Void, Never>?
  private var drawnSize: CGSize = .zero
  /// From the moment focus comes until the logo is back at rest.
  private var isLifted = false
  /// A logo that came while its name was lifted.
  private var awaitsRest = false

  static func insets(artHeight: CGFloat = artHeight) -> NSDirectionalEdgeInsets {
    let room = TVHIGGrid.focusRoom(cardHeight: artHeight)
    return NSDirectionalEdgeInsets(top: room, leading: 0, bottom: room, trailing: 0)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false
    logoView.contentMode = .center
    logoView.adjustsImageWhenAncestorFocused = true
    logoView.masksFocusEffectToContents = true
    captionView.alpha = 0
    contentView.addSubview(logoView)
    // Over the logo's focus shadow, which greys the words (as in `TVUIKitMediaItemCell`).
    addSubview(captionView)
    captionView.layer.zPosition = 1
    isAccessibilityElement = true
    accessibilityTraits = .button
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: Self, _) in cell.draw() }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { true }

  func configure(_ company: TVPageInfoCard.Company) {
    accessibilityIdentifier = "piratic.company.\(company.id)"
    accessibilityLabel = [company.name, company.kind].compactMap { $0 }.joined(separator: ", ")
    guard company != self.company else {
      // A logo that did not come is asked for again.
      if mark == nil, task == nil, let logo = company.logo { load(logo) }
      return
    }
    task?.cancel()
    task = nil
    self.company = company
    awaitsRest = false
    mark = company.logo.flatMap { Artwork.cachedCompanyMark(for: $0) }
    captionView.configure(title: company.name, detail: nil, lines: 1,
                          category: TVPageCellMetrics.contentSizeCategory)
    captionView.alpha = isFocused ? 1 : 0
    if isFocused { captionView.setFocusedLook(drop: focusDrop) }
    draw()
    if mark == nil, let logo = company.logo { load(logo) }
  }

  private func load(_ url: URL) {
    task = Task { [weak self] in
      let mark = try? await Artwork.companyMark(for: url)
      guard let self, !Task.isCancelled, self.company?.logo == url else { return }
      self.task = nil
      guard let mark else { return }
      self.mark = mark
      // Not under focus: the name stays until it is back at rest (`show`).
      if self.isLifted { self.awaitsRest = true } else { self.fadeIn() }
    }
  }

  private func fadeIn() {
    UIView.transition(with: logoView, duration: 0.25,
                      options: [.transitionCrossDissolve, .allowUserInteraction]) { self.draw() }
  }

  /// The logo, or the name in its place, in the page's ink.
  private func draw() {
    let size = drawnSize
    guard let company, size.width > 0, size.height > 0 else { return }
    let box = CGRect(origin: .zero, size: size).insetBy(dx: Self.sidePadding, dy: 0)
    let ink = UIColor.label.resolvedColor(with: traitCollection)
    if let mark {
      let image = mark.uiImage
      let fitted = CompanyMarkProcessor.balancedSize(
        aspectRatio: image.size.width / max(image.size.height, 1),
        coverage: mark.isStencil ? mark.coverage : CompanyMarkProcessor.evenCoverage, in: box.size)
      let frame = CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                         width: fitted.width, height: fitted.height)
      show(TVUIKitTileArtwork.render(size: size) { context in
        context.interpolationQuality = .high
        if mark.isStencil {
          image.withTintColor(ink, renderingMode: .alwaysOriginal).draw(in: frame)
        } else {
          UIBezierPath(roundedRect: frame, cornerRadius: Self.pictureCornerRadius).addClip()
          image.draw(in: frame)
        }
      })
      captionView.isHidden = false
    } else {
      let (text, frame, isWhole) = Self.name(company.name, in: box, ink: ink)
      show(TVUIKitTileArtwork.render(size: size) { _ in
        text.draw(with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
      })
      captionView.isHidden = isWhole
    }
  }

  /// The system keeps the focus shadow of the first picture it lifted: a logo that came after its
  /// name had focus stood on the shadow of the words. Asked for the mask anew, it makes another;
  /// asked while the picture is lifted, it leaves a grey card round it.
  private func show(_ picture: UIImage) {
    guard !isLifted else { return logoView.image = picture }
    logoView.masksFocusEffectToContents = false
    logoView.image = picture
    logoView.masksFocusEffectToContents = true
  }

  /// The name on two lines at most, smaller when a word or the whole does not fit.
  private static func name(_ name: String, in box: CGRect,
                           ink: UIColor) -> (text: NSAttributedString, frame: CGRect, isWhole: Bool) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.lineBreakMode = .byWordWrapping
    var share: CGFloat = 1
    while true {
      let font = nameFont.withSize(nameFont.pointSize * share)
      let text = NSAttributedString(string: name, attributes: [
        .font: font, .foregroundColor: ink, .paragraphStyle: paragraph
      ])
      let room = CGSize(width: box.width, height: .greatestFiniteMagnitude)
      let height = ceil(text.boundingRect(with: room, options: .usesLineFragmentOrigin, context: nil).height)
      let widestWord = name.split(separator: " ")
        .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
      let limit = min(ceil(font.lineHeight * 2) + 2, box.height)
      let fits = height <= limit && widestWord <= box.width
      if fits || share <= 0.65 {
        let shown = min(height, limit)
        return (text, CGRect(x: box.minX, y: box.midY - shown / 2, width: box.width, height: shown), fits)
      }
      share -= 0.1
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let insets = Self.insets()
    let art = CGRect(x: 0, y: insets.top, width: contentView.bounds.width,
                     height: max(contentView.bounds.height - insets.top - insets.bottom, 1))
    logoView.frame = art
    // Only the focused logo is named, so the line may reach under its neighbours.
    let line = CGSize(width: art.width * 1.5,
                      height: TVPageCaptionView.height(category: TVPageCellMetrics.contentSizeCategory, lines: 1))
    captionView.bounds = CGRect(origin: .zero, size: line)
    captionView.center = CGPoint(x: art.midX, y: art.maxY + TVPageLockupPosterCell.footerGap + line.height / 2)
    if drawnSize != art.size {
      drawnSize = art.size
      draw()
    }
  }

  /// How far down the system's own growth takes the logo's edge.
  private var focusDrop: CGFloat {
    max(logoView.focusedFrameGuide.layoutFrame.maxY - logoView.bounds.maxY, 0)
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let isNext = context.nextFocusedView === self
    if isNext { isLifted = true }
    captionView.setFocused(isNext, drop: focusDrop, reveals: true, in: coordinator)
    coordinator.addCoordinatedAnimations(nil) { [weak self] in
      guard let self, !self.isFocused else { return }
      self.isLifted = false
      if self.awaitsRest {
        self.awaitsRest = false
        self.fadeIn()
      }
    }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    captionView.resetToRest(reveals: true)
    accessibilityIdentifier = nil
    accessibilityLabel = nil
  }
}

/// A company's logo in the view's tint, whole; its name where there is none to show.
@MainActor
final class CompanyMarkView: UIView {
  private let imageView = UIImageView()
  private let label = UILabel()
  private var url: URL?
  private var asset: String?
  private var task: Task<Void, Never>?

  var nameFont: UIFont {
    get { label.font }
    set { label.font = newValue }
  }

  /// Where the logo stands in its box.
  enum Alignment { case center, leading }
  var alignment = Alignment.center {
    didSet { setNeedsLayout() }
  }

  var nameColor: UIColor = .secondaryLabel {
    didSet { label.textColor = nameColor }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    imageView.contentMode = .scaleAspectFit
    label.font = TVPageFonts.font(.headline, weight: .semibold)
    label.adjustsFontForContentSizeCategory = true
    label.textAlignment = .center
    label.numberOfLines = 2
    label.adjustsFontSizeToFitWidth = true
    label.minimumScaleFactor = 0.6
    label.textColor = nameColor
    for view in [imageView, label] {
      addSubview(view)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    label.frame = bounds
    var box = bounds
    if alignment == .leading, let size = imageView.image?.size, size.width > 0, size.height > 0 {
      box.size.width = min(bounds.width, bounds.height * size.width / size.height)
    }
    imageView.frame = box
  }

  func configure(url: URL?, name: String, asset: String? = nil) {
    label.text = name
    guard url != self.url || asset != self.asset || (imageView.image == nil && task == nil) else { return }
    task?.cancel()
    task = nil
    self.url = url
    self.asset = asset
    imageView.image = nil
    label.isHidden = false
    if let asset, let mark = UIImage(named: asset, in: .module, compatibleWith: nil) {
      imageView.image = mark
      label.isHidden = true
      setNeedsLayout()
      return
    }
    guard let url else { return }
    if let mark = Artwork.cachedCompanyMark(for: url) {
      imageView.image = mark.uiImage
      setNeedsLayout()
      label.isHidden = true
      return
    }
    task = Task { [weak self] in
      let mark = try? await Artwork.companyMark(for: url)
      guard let self, !Task.isCancelled, self.url == url else { return }
      self.task = nil
      UIView.transition(with: self, duration: 0.25, options: [.transitionCrossDissolve, .allowUserInteraction]) {
        self.imageView.image = mark?.uiImage
        self.setNeedsLayout()
        self.layoutIfNeeded()
        self.label.isHidden = mark != nil
      }
    }
  }
}

// MARK: - Specifications

/// An item of the table: **borderless** (Sasha, 2026-10-11) — no platter, no white. At rest it is
/// text on the page; **only an item that does something on Select can take focus** (Audio, Subtitles,
/// *Show all*), and under focus a quiet translucent plate comes up behind its words and the
/// secondary ones go primary. No lift, no tilt: the words do not move.
@MainActor
final class TVPageSpecCell: UICollectionViewCell {
  private let highlight = UIView()
  private let body = TVPageSpecContent()
  private var isActionable = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false
    highlight.backgroundColor = UIColor.white.withAlphaComponent(0.16)
    highlight.layer.cornerRadius = 12
    highlight.layer.cornerCurve = .continuous
    highlight.alpha = 0
    for view in [highlight, body] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
      NSLayoutConstraint.activate([
        view.topAnchor.constraint(equalTo: contentView.topAnchor),
        view.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
        view.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
        view.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
      ])
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { isActionable }

  func configure(_ spec: TVPageInfoCard.Spec) {
    isActionable = spec.opensInPopup
    body.configure(spec)
    accessibilityIdentifier = "piratic.spec.\(spec.id)"
    accessibilityLabel = ((spec.showsHeader ? [spec.title] : []) + spec.rows.map(\.text)).joined(separator: ", ")
    accessibilityTraits = isActionable ? .button : .staticText
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
    coordinator.addCoordinatedAnimations({ [weak self] in
      self?.highlight.alpha = focused ? 1 : 0
      self?.body.applyFocusLook(focused)
    })
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    highlight.alpha = 0
    body.applyFocusLook(false)
    accessibilityIdentifier = nil
    accessibilityLabel = nil
  }
}

/// One item of the table: a header when it has one (Audio, Subtitles) and its rows — the languages
/// and what dubs them, the resolution, a runtime, a list of genres. **Every label is body, regular**
/// (Sasha, 2026-10-11); the header and the captions are secondary. A row is one line and truncates —
/// except words (a list of genres, of names, a dub's studios), which wrap onto as many lines as
/// they need and are never cut. A card's height is therefore a function of its rows and its width
/// (`height(for:cardWidth:)`), and the layout can reserve it before a single cell exists.
@MainActor
final class TVPageSpecContent: UIView {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private var rowViews: [TVPageSpecRowView] = []
  private var rows: [TVPageInfoCard.Spec.Row] = []
  private var showsHeader = true
  private var verticalPad: CGFloat = TVPageSpecContent.blockPadding
  private var looksFocused = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    titleLabel.font = Self.titleFont
    titleLabel.adjustsFontForContentSizeCategory = true
    iconView.contentMode = .scaleAspectFit
    addSubview(iconView)
    addSubview(titleLabel)
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Every label of the table: body, regular.
  static var titleFont: UIFont { TVPageFonts.font(.body, weight: .regular) }

  /// Between a card's text and the edge: the same on every side of a block (Audio, Subtitles —
  /// things that are pressed), where the air between two blocks is right as it is.
  static let blockPadding: CGFloat = TVPageCardContent.padding
  /// Above and below an item that is only read — a type, a year, a runtime — half what a block has
  /// between its words and the next (Sasha, 2026-10-11): the sides stay, so the words line up.
  static let itemVerticalPadding: CGFloat = 11

  private static func verticalPadding(for spec: TVPageInfoCard.Spec) -> CGFloat {
    spec.opensInPopup ? blockPadding : itemVerticalPadding
  }

  func configure(_ spec: TVPageInfoCard.Spec) {
    showsHeader = spec.showsHeader
    verticalPad = Self.verticalPadding(for: spec)
    iconView.image = UIImage(systemName: spec.symbol,
                             withConfiguration: UIImage.SymbolConfiguration(textStyle: .body, scale: .medium))
    titleLabel.text = spec.title
    iconView.isHidden = !spec.showsHeader
    titleLabel.isHidden = !spec.showsHeader
    rows = spec.rows
    while rowViews.count < rows.count {
      let view = TVPageSpecRowView()
      addSubview(view)
      rowViews.append(view)
    }
    while rowViews.count > rows.count { rowViews.removeLast().removeFromSuperview() }
    for (view, row) in zip(rowViews, rows) { view.configure(row) }
    applyFocusLook(looksFocused)
    setNeedsLayout()
  }

  /// Quiet: the words never invert (there is no white plate to be dark on). Under focus the
  /// secondary ones come up to primary.
  func applyFocusLook(_ focused: Bool) {
    looksFocused = focused
    let primary = UIColor.label
    let secondary: UIColor = focused ? .label : .secondaryLabel
    titleLabel.textColor = secondary
    iconView.tintColor = secondary
    rowViews.forEach { $0.applyLook(primary: primary, secondary: secondary) }
  }

  // MARK: Geometry

  private static let headerGap: CGFloat = 18

  /// Where each row goes and how tall the card is, from the rows and the width they have.
  static func plan(for rows: [TVPageInfoCard.Spec.Row], width: CGFloat, showsHeader: Bool = true,
                   verticalPadding: CGFloat = blockPadding) -> (header: CGFloat, frames: [CGRect], height: CGFloat) {
    let header = ceil(titleFont.lineHeight)
    var y = verticalPadding + (showsHeader ? header + headerGap : 0)
    var previous: TVPageInfoCard.Spec.Row.Style?
    var frames: [CGRect] = []
    for row in rows {
      y += TVPageSpecRowView.gap(before: row.style, after: previous)
      let height = TVPageSpecRowView.height(for: row, width: width)
      frames.append(CGRect(x: 0, y: y, width: 0, height: height))
      y += height
      previous = row.style
    }
    return (header, frames, ceil(y + verticalPadding))
  }

  /// How tall a card with these rows is, `cardWidth` wide.
  static func height(for spec: TVPageInfoCard.Spec, cardWidth: CGFloat) -> CGFloat {
    plan(for: spec.rows, width: max(cardWidth - TVPageCardContent.padding * 2, 1), showsHeader: spec.showsHeader,
         verticalPadding: verticalPadding(for: spec)).height
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let side = TVPageCardContent.padding
    let width = max(bounds.width - side * 2, 1)
    let plan = Self.plan(for: rows, width: width, showsHeader: showsHeader, verticalPadding: verticalPad)
    let iconSide = ceil(Self.titleFont.lineHeight)
    iconView.frame = CGRect(x: side, y: verticalPad, width: iconSide, height: plan.header)
    titleLabel.frame = CGRect(x: side + iconSide + 12, y: verticalPad,
                              width: max(width - iconSide - 12, 0), height: plan.header)
    for (view, frame) in zip(rowViews, plan.frames) {
      view.frame = CGRect(x: side, y: frame.minY, width: width, height: frame.height)
    }
  }
}

/// One row of an item of the table.
@MainActor
final class TVPageSpecRowView: UIView {
  private let leadingSymbol = UIImageView()
  private let textLabel = UILabel()
  private let secondaryLabel = UILabel()
  private var badgeLabels: [UILabel] = []
  private var row: TVPageInfoCard.Spec.Row?
  private var primary = UIColor.label
  private var secondary = UIColor.secondaryLabel

  override init(frame: CGRect) {
    super.init(frame: frame)
    leadingSymbol.contentMode = .scaleAspectFit
    for label in [textLabel, secondaryLabel] {
      label.adjustsFontForContentSizeCategory = true
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
    }
    addSubview(leadingSymbol)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: Metrics

  /// Every label of the table is body, regular (Sasha, 2026-10-11) — captions and notes differ
  /// from values in colour, not in size.
  static func font(for style: TVPageInfoCard.Spec.Row.Style) -> UIFont {
    TVPageFonts.font(.body, weight: .regular)
  }

  static func height(for style: TVPageInfoCard.Spec.Row.Style) -> CGFloat {
    ceil(font(for: style).lineHeight) + (style == .value || style == .language ? 4 : 2)
  }

  /// Words — a value, a dub's studios — wrap onto as many lines as they need, and are never cut
  /// (but for a row with a `lineLimit`, whose card's popup reads it whole).
  /// A row with marks after it (`4K`) or a note beside it keeps to one line, which they share.
  static func wraps(_ row: TVPageInfoCard.Spec.Row) -> Bool {
    (row.style == .value || row.style == .detail || row.style == .footnote) && row.badges.isEmpty && row.secondary == nil
  }

  /// What lays words out the way a row's own label does, so the height reserved for them is the
  /// height they take.
  private static let probe = UILabel()

  private struct Measure: Hashable {
    let row: TVPageInfoCard.Spec.Row
    let width: CGFloat
    let size: UIContentSizeCategory
  }

  /// Heights already measured: every pass of a page's body asks for its cards' again, the
  /// awards' several times over (`trimmedToInfoCardHeight`).
  private static var measured: [Measure: CGFloat] = [:]

  /// How tall a row is in a card `width` wide: its style's one line, or the lines its words need.
  static func height(for row: TVPageInfoCard.Spec.Row, width: CGFloat) -> CGFloat {
    let single = height(for: row.style)
    guard wraps(row) else { return single }
    let measure = Measure(row: row, width: width, size: UIApplication.shared.preferredContentSizeCategory)
    if let known = measured[measure] { return known }
    let height = measuredHeight(for: row, width: width, single: single)
    if measured.count >= 1_000 { measured.removeAll() }
    measured[measure] = height
    return height
  }

  private static func measuredHeight(for row: TVPageInfoCard.Spec.Row, width: CGFloat, single: CGFloat) -> CGFloat {
    probe.font = font(for: row.style)
    probe.adjustsFontForContentSizeCategory = true
    probe.numberOfLines = row.lineLimit ?? 0
    probe.lineBreakMode = row.lineLimit == nil ? .byWordWrapping : .byTruncatingTail
    probe.setUnhyphenated(row.text)
    let room = max(width - leadingWidth(of: row), 1)
    return max(single, ceil(probe.sizeThatFits(CGSize(width: room, height: .greatestFiniteMagnitude)).height) + 4)
  }

  /// What a row's symbol takes before its words, with the air after it.
  private static func leadingWidth(of row: TVPageInfoCard.Spec.Row) -> CGFloat {
    switch row.leading {
    case .symbol?: return ceil(font(for: row.style).lineHeight) + 12
    case nil: return 0
    }
  }

  /// Air above a row: a caption starting a new pair and a language starting a new block stand
  /// apart; a detail hugs the language above it.
  static func gap(before style: TVPageInfoCard.Spec.Row.Style, after previous: TVPageInfoCard.Spec.Row.Style?) -> CGFloat {
    guard previous != nil else { return 0 }
    switch style {
    case .caption: return 16
    case .language: return 14
    case .more: return 14
    case .value: return previous == .caption ? 0 : 8
    case .detail: return 2
    case .footnote: return 24
    }
  }

  // MARK: Content

  func configure(_ row: TVPageInfoCard.Spec.Row) {
    self.row = row
    let font = Self.font(for: row.style)
    textLabel.font = font
    if Self.wraps(row) {
      textLabel.numberOfLines = row.lineLimit ?? 0
      textLabel.lineBreakMode = row.lineLimit == nil ? .byWordWrapping : .byTruncatingTail
    } else {
      textLabel.numberOfLines = 1
      textLabel.lineBreakMode = .byTruncatingTail
      textLabel.attributedText = nil
      textLabel.text = row.text
    }
    secondaryLabel.font = font
    secondaryLabel.text = row.secondary
    secondaryLabel.isHidden = row.secondary == nil

    switch row.leading {
    case .symbol(let name)?:
      leadingSymbol.image = UIImage(systemName: name,
                                    withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))
      leadingSymbol.isHidden = false
    case nil:
      leadingSymbol.isHidden = true
    }

    while badgeLabels.count < row.badges.count {
      let badge = UILabel()
      badge.font = TVPageFonts.font(.caption2, weight: .bold)
      badge.adjustsFontForContentSizeCategory = true
      badge.textAlignment = .center
      badge.layer.cornerRadius = 6
      badge.layer.cornerCurve = .continuous
      badge.layer.borderWidth = 2
      badge.clipsToBounds = true
      addSubview(badge)
      badgeLabels.append(badge)
    }
    while badgeLabels.count > row.badges.count { badgeLabels.removeLast().removeFromSuperview() }
    for (label, text) in zip(badgeLabels, row.badges) { label.text = text }
    applyLook(primary: primary, secondary: secondary)
    setNeedsLayout()
  }

  func applyLook(primary: UIColor, secondary: UIColor) {
    self.primary = primary
    self.secondary = secondary
    switch row?.style {
    case .caption, .detail, .more, .footnote:
      textLabel.textColor = secondary
    default:
      textLabel.textColor = primary
    }
    leadingSymbol.tintColor = secondary
    secondaryLabel.textColor = secondary
    // Words that wrap are attributed (no hyphen inside a Russian word), and the colour is
    // read from the label when they are set.
    if let row, Self.wraps(row) { textLabel.setUnhyphenated(row.text) }
    for badge in badgeLabels {
      badge.textColor = primary
      badge.layer.borderColor = primary.cgColor
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let row else { return }
    let height = bounds.height
    var x: CGFloat = 0

    if !leadingSymbol.isHidden {
      let side = ceil(Self.font(for: row.style).lineHeight)
      leadingSymbol.frame = CGRect(x: 0, y: (height - side) / 2, width: side, height: side)
      x = side + 12
    }

    // Badges sit after the words and keep their own width; the words give way.
    var badgesWidth: CGFloat = 0
    var badgeSizes: [CGSize] = []
    for badge in badgeLabels {
      let size = badge.sizeThatFits(CGSize(width: 200, height: height))
      let box = CGSize(width: ceil(size.width) + 16, height: ceil(size.height) + 4)
      badgeSizes.append(box)
      badgesWidth += box.width + 10
    }
    let secondaryWidth = secondaryLabel.isHidden ? 0 : min(secondaryLabel.sizeThatFits(CGSize(width: 400, height: height)).width, bounds.width * 0.45) + 14
    let available = max(bounds.width - x - badgesWidth - secondaryWidth, 0)
    let textWidth = Self.wraps(row)
      ? available
      : min(ceil(textLabel.sizeThatFits(CGSize(width: .greatestFiniteMagnitude, height: height)).width), available)
    textLabel.frame = CGRect(x: x, y: 0, width: textWidth, height: height)
    x = textLabel.frame.maxX

    if !secondaryLabel.isHidden {
      secondaryLabel.frame = CGRect(x: x + 14, y: 0, width: secondaryWidth - 14, height: height)
      x = secondaryLabel.frame.maxX
    }
    for (badge, box) in zip(badgeLabels, badgeSizes) {
      badge.frame = CGRect(x: x + 10, y: (height - box.height) / 2, width: box.width, height: box.height)
      x = badge.frame.maxX
    }
  }
}
#endif
