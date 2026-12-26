#if os(tvOS)
//
//  TVProgrammeCardCell.swift
//  PiraticUI
//
//  A programme in the live player's Schedule, or a channel in its Channels: the picture with
//  the name and the hours (or the channel) under it, all on one card, as the system player's own Chapters are drawn (Sasha, 2026-12-26). Words
//  loose over the video were lost on a white frame.
//
//  **Apple API limitation:** AVKit draws its chapter cards only for
//  `AVPlayerItem.navigationMarkerGroups`, moments of the item being played; a guide's
//  programmes are not in the stream yet. So the card is TVUIKit's `TVCardView`: the lift, the
//  tilt and the white fill in focus are the system's.
//

import TVUIKit
import UIKit

@MainActor
final class TVProgrammeCardCell: UICollectionViewCell {
  static let reuseID = "TVProgrammeCardCell"

  private let cardView = TVCardView()
  private let content = Content()
  /// Dark under the words at rest, whatever the video shows.
  private let plate = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
  private let picture = UIImageView()
  private let overlay = TVUIKitMediaItemOverlayView()
  private let titleLabel = UILabel()
  /// The hours, or the channel's name.
  private let detailLabel = UILabel()
  /// Round the card of what is on now, at rest.
  private let nowRing = UIView()

  private var item: TVUIKitMediaItem?
  private var logoTask: Task<Void, Never>?
  private var pictureTask: Task<Void, Never>?
  private var showsPicture = false

  /// `TVCardView`'s own, which TVUIKit does not publish.
  private static let cornerRadius: CGFloat = 20
  private static let ringWidth: CGFloat = 4
  private static let ringGap: CGFloat = 6
  private static let padding: CGFloat = 14
  private static let pictureAspect = CardAspect.landscape.ratio

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false

    nowRing.layer.borderWidth = Self.ringWidth
    nowRing.layer.borderColor = UIColor.white.cgColor
    nowRing.layer.cornerRadius = Self.cornerRadius + Self.ringGap + Self.ringWidth
    nowRing.layer.cornerCurve = .continuous
    nowRing.isHidden = true
    contentView.addSubview(nowRing)
    // The cell holds focus, the card follows it.
    cardView.isUserInteractionEnabled = false
    contentView.addSubview(cardView)

    let host = cardView.contentView
    host.layer.cornerRadius = Self.cornerRadius
    host.layer.cornerCurve = .continuous
    host.clipsToBounds = true
    plate.contentView.backgroundColor = UIColor.black.withAlphaComponent(0.35)
    picture.contentMode = .scaleAspectFill
    picture.clipsToBounds = true
    titleLabel.font = TVPageFonts.font(.caption1, weight: .medium)
    detailLabel.font = TVPageFonts.font(.caption2, weight: .regular)
    titleLabel.enablesMarqueeWhenAncestorFocused = true
    detailLabel.adjustsFontSizeToFitWidth = true
    detailLabel.minimumScaleFactor = 0.75
    for view in [plate, picture, overlay, titleLabel, detailLabel] { content.addSubview(view) }
    content.onLayout = { [weak self] in self?.layoutContent(in: $0) }
    content.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(content)
    NSLayoutConstraint.activate([
      content.topAnchor.constraint(equalTo: host.topAnchor),
      content.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      content.trailingAnchor.constraint(equalTo: host.trailingAnchor),
      content.bottomAnchor.constraint(equalTo: host.bottomAnchor)
    ])
    isAccessibilityElement = true
    applyFocusLook(false)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var canBecomeFocused: Bool { true }

  func configure(_ item: TVUIKitMediaItem) {
    let previous = self.item
    self.item = item
    accessibilityIdentifier = item.accessibilityID ?? "piratic.rail.item.\(item.id)"
    accessibilityLabel = [item.caption, item.timeLabel, item.spokenDetail].compactMap { $0 }.joined(separator: ", ")
    titleLabel.text = item.caption
    detailLabel.text = item.timeLabel ?? item.detail
    drawOverlay()
    nowRing.isHidden = !item.isNowPlaying
    content.setNeedsLayout()
    guard previous?.id != item.id || previous?.overPictureURL != item.overPictureURL
      || previous?.imageURL != item.imageURL else { return }
    loadPicture(for: item)
  }

  private var looksFocused = false

  /// LIVE always; in focus Play and the bar, where the item has them.
  private func drawOverlay() {
    guard let item else { return }
    overlay.apply(status: item.status, timeLabel: nil, broadcast: item.broadcast, showsTime: looksFocused)
    overlay.applyFocusGlyph(item.focusGlyph, focused: looksFocused)
    overlay.applyFocusShade(looksFocused && item.focusGlyph == .play)
  }

  // MARK: Picture

  /// The programme's own picture; the channel's logo until it is in, and where there is none.
  private func loadPicture(for item: TVUIKitMediaItem) {
    logoTask?.cancel()
    pictureTask?.cancel()
    showsPicture = false
    let size = contentView.bounds.width > 1 ? contentView.bounds.size : TVUIKitTileArtwork.wideSize
    let box = CGSize(width: size.width, height: size.width)
    if let url = item.overPictureURL {
      if let hit = TVUIKitRemoteImage.cached(url: url, size: box, mode: .fit) {
        showsPicture = true
        picture.image = TVUIKitTileArtwork.overArtwork(hit, aspectRatio: Self.pictureAspect)
        return
      }
      pictureTask = Task { [weak self] in
        guard let image = await TVUIKitRemoteImage.load(url: url, size: box, mode: .fit),
              let self, !Task.isCancelled, self.item?.overPictureURL == url else { return }
        self.showsPicture = true
        self.show(TVUIKitTileArtwork.overArtwork(image, aspectRatio: Self.pictureAspect))
      }
    }
    picture.image = TVUIKitTileArtwork.image(tint: item.tint ?? .darkGray, symbol: item.symbol,
                                             size: TVUIKitTileArtwork.wideSize, fillAlpha: 1,
                                             style: item.tileStyle, traits: traitCollection)
    if let name = item.bundledImageName {
      guard let mark = UIImage(named: name, in: .module, compatibleWith: traitCollection) else { return }
      picture.image = item.focusBackgroundName == nil
        ? TVUIKitTileArtwork.letterboxed(mark, aspectRatio: Self.pictureAspect)
        : TVUIKitTileArtwork.channelMark(mark, onPlate: item.tint ?? .darkGray, traits: traitCollection)
    } else if let url = item.imageURL {
      logoTask = Task { [weak self] in
        guard let image = await TVUIKitRemoteImage.load(url: url, size: size, mode: .fit),
              let self, !Task.isCancelled, self.item?.imageURL == url, !self.showsPicture else { return }
        self.show(TVUIKitTileArtwork.letterboxed(image, aspectRatio: Self.pictureAspect))
      }
    }
  }

  private func show(_ image: UIImage) {
    UIView.transition(with: picture, duration: 0.3, options: [.transitionCrossDissolve, .allowUserInteraction]) {
      self.picture.image = image
    }
  }

  // MARK: Layout

  /// The cell is the resting card; the room the card grows into lies outside it. A cell with
  /// that room in it reached above the player's tab, and Up found no way out of the row.
  override func layoutSubviews() {
    super.layoutSubviews()
    let bounds = contentView.bounds
    let recipe = TVPageCellMetrics.cardRecipe(artWidth: bounds.width, height: bounds.height)
    if cardView.contentSize != recipe.posterContentSize { cardView.contentSize = recipe.posterContentSize }
    cardView.frame = CGRect(x: -recipe.artInsets.leading, y: -recipe.artInsets.top,
                            width: recipe.itemSize.width, height: recipe.itemSize.height)
    let out = Self.ringGap + Self.ringWidth
    nowRing.frame = bounds.insetBy(dx: -out, dy: -out)
  }

  /// The card's content view gets its size after the cell's own layout, so what it holds is
  /// laid out by itself.
  private final class Content: UIView {
    var onLayout: ((CGRect) -> Void)?

    override func layoutSubviews() {
      super.layoutSubviews()
      onLayout?(bounds)
    }
  }

  private func layoutContent(in bounds: CGRect) {
    plate.frame = bounds
    picture.frame = CGRect(x: 0, y: 0, width: bounds.width, height: (bounds.width / Self.pictureAspect).rounded())
    overlay.frame = picture.frame
    let titleHeight = titleLabel.font.linePitch
    let detailHeight = detailLabel.text == nil ? 0 : detailLabel.font.linePitch
    let width = bounds.width - Self.padding * 2
    let top = picture.frame.maxY + max((bounds.height - picture.frame.maxY - titleHeight - detailHeight) / 2, 0)
    titleLabel.frame = CGRect(x: Self.padding, y: top.rounded(), width: width, height: titleHeight)
    detailLabel.frame = CGRect(x: Self.padding, y: titleLabel.frame.maxY, width: width, height: detailHeight)
  }

  // MARK: Focus

  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
    if !focused, let next = context.nextFocusedView, cardView.isDescendant(of: next) {
      cardView.releaseFocusedLook(with: coordinator)
    }
    coordinator.addCoordinatedAnimations({ [weak self] in self?.applyFocusLook(focused) })
  }

  /// Colour only: light words on the dark plate at rest, dark on the system's white in focus.
  private func applyFocusLook(_ focused: Bool) {
    looksFocused = focused
    drawOverlay()
    plate.alpha = focused ? 0 : 1
    nowRing.alpha = focused ? 0 : 1
    titleLabel.textColor = focused ? .black : .white
    detailLabel.textColor = focused ? UIColor.black.withAlphaComponent(0.6) : UIColor.white.withAlphaComponent(0.7)
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    logoTask?.cancel()
    pictureTask?.cancel()
    item = nil
    picture.image = nil
    applyFocusLook(false)
  }
}
#endif
