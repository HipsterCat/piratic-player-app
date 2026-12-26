#if os(tvOS)
//
//  TVPageTitleRowCell.swift
//  PiraticUI
//
//  A title in the «Список» look of an Apple TV page: the other devices' `CatalogMediaRow`,
//  two across.
//

import KinoPubBackend
import TVUIKit
import UIKit

/// `TVPageWideCardCell`'s platter, taller, with everything the list said of the title
/// (`MediaCardListText`; Sasha, 2026-12-26). One stop for the remote: what can be done with
/// the title is in the menu under a long press, and here stand only the marks already made.
@MainActor
final class TVPageTitleRowCell: UICollectionViewCell, TVContextMenuPreviewSource {
  private let cardView = TVCardView()
  private let platterShadow = TVPagePlatterShadow()
  /// The room the resting platter leaves in the cell for its lift.
  private var platterRoom = NSDirectionalEdgeInsets.zero
  private let thumbnail = UIImageView()
  private let namesLabel = UILabel()
  private let factsLabel = UILabel()
  private let scoresLabel = UILabel()
  private let qualityLabel = UILabel()
  private let overviewLabel = TopAlignedLabel()

  private var imageTask: Task<Void, Never>?
  private var currentURL: URL?
  private var text: MediaCardListText?
  private var scoreFacts: [TVPageFact] = []

  private static let padding: CGFloat = 24

  private static var thumbnailSize: CGSize {
    let height = TVPageLayout.titleRowHeight
    return CGSize(width: (height * CardAspect.poster.ratio).rounded(), height: height)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false

    cardView.translatesAutoresizingMaskIntoConstraints = false
    // Focus stays on the cell, as in `TVPageWideCardCell`: on the card a long press opened
    // no menu.
    cardView.isUserInteractionEnabled = false
    contentView.addSubview(platterShadow)
    contentView.addSubview(cardView)

    let host = cardView.contentView
    host.layer.cornerRadius = TVPagePlatter.cornerRadius
    host.layer.cornerCurve = .continuous
    host.clipsToBounds = true

    thumbnail.translatesAutoresizingMaskIntoConstraints = false
    thumbnail.contentMode = .scaleAspectFill
    thumbnail.clipsToBounds = true
    host.addSubview(thumbnail)

    namesLabel.numberOfLines = 2
    factsLabel.numberOfLines = 2
    // The plot takes what the other lines leave, and is cut there.
    overviewLabel.numberOfLines = 0
    overviewLabel.lineBreakMode = .byTruncatingTail
    overviewLabel.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    let lines = [namesLabel, factsLabel, scoresLabel, qualityLabel, overviewLabel]
    let stack = UIStackView(arrangedSubviews: lines)
    stack.axis = .vertical
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(stack)
    applyFocusColors(false)

    NSLayoutConstraint.activate([
      cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
      cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      thumbnail.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      thumbnail.topAnchor.constraint(equalTo: host.topAnchor),
      thumbnail.bottomAnchor.constraint(equalTo: host.bottomAnchor),
      thumbnail.widthAnchor.constraint(equalTo: thumbnail.heightAnchor, multiplier: CardAspect.poster.ratio),

      stack.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: Self.padding),
      stack.trailingAnchor.constraint(equalTo: host.trailingAnchor, constant: -Self.padding),
      stack.topAnchor.constraint(equalTo: host.topAnchor, constant: Self.padding),
      // Less than at the top: under two lines of names there is room for two of the plot.
      stack.bottomAnchor.constraint(lessThanOrEqualTo: host.bottomAnchor, constant: 6 - Self.padding),
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    platterShadow.surround(bounds, room: platterRoom)
  }

  var contextMenuPreviewView: UIView? { cardView }
  var contextMenuPreviewCornerRadius: CGFloat { TVPagePlatter.cornerRadius }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    if presses.contains(where: { $0.type == .playPause || $0.type == .select }) {
      TVUIKitContextMenuBuilder.cardPressBegan(self)
    }
    super.pressesBegan(presses, with: event)
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext,
                               with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
      || context.nextFocusedView?.isDescendant(of: self) == true
    coordinator.addCoordinatedAnimations({ [weak self] in
      self?.applyFocusColors(focused)
    })
  }

  /// The focused platter is white in both appearances, so its text is black there.
  private func applyFocusColors(_ focused: Bool) {
    TVPagePlatter.dress(cardView.contentView, focused: focused)
    platterShadow.alpha = focused ? 0 : 1
    let primary: UIColor = focused ? .black : .label
    let secondary: UIColor = focused ? UIColor.black.withAlphaComponent(0.6) : .secondaryLabel
    let font = UIFont.preferredFont(forTextStyle: .caption2)
    for label in [factsLabel, qualityLabel, overviewLabel] {
      label.font = font
      label.textColor = secondary
    }
    overviewLabel.textColor = primary
    // The marks follow the posters' choice: colour, grey, or colour with the focus.
    let marks = TVPosterLook.current.marks.style(focused: focused)
    scoresLabel.attributedText = scoreFacts.marked(marks).line(font: font, color: secondary)

    guard let text else { return namesLabel.attributedText = nil }
    let names = NSMutableAttributedString(
      string: text.title, attributes: [.font: UIFont.preferredFont(forTextStyle: .headline), .foregroundColor: primary])
    if let other = text.otherTitle {
      names.append(NSAttributedString(string: "  " + other, attributes: [.font: font, .foregroundColor: secondary]))
    }
    namesLabel.attributedText = names
  }

  func apply(recipe: TVPageCellRecipe) {
    platterRoom = recipe.artInsets
    setNeedsLayout()
    if cardView.contentSize != recipe.posterContentSize {
      cardView.contentSize = recipe.posterContentSize
    }
  }

  func configure(card: MediaCard) {
    ShownCards.shared.note(card)
    let text = MediaCardListText(card)
    self.text = text
    scoreFacts = Self.scoreFacts(card)
    factsLabel.text = text.facts
    qualityLabel.text = text.quality
    overviewLabel.text = text.overview
    factsLabel.isHidden = text.facts == nil
    scoresLabel.isHidden = scoreFacts.isEmpty
    qualityLabel.isHidden = text.quality == nil
    overviewLabel.isHidden = text.overview == nil
    applyFocusColors(isFocused)
    // The cell takes focus; the card inside carries the same id and label for XCUI.
    let cardID = "piratic.card.\(card.id)"
    accessibilityIdentifier = cardID
    cardView.accessibilityIdentifier = cardID
    let label = [text.title, text.otherTitle, text.facts, scoreFacts.isEmpty ? nil : scoreFacts.spoken,
                 text.quality, text.overview].compactMap { $0 }.joined(separator: ", ")
    accessibilityLabel = label
    cardView.accessibilityLabel = label
    loadThumbnail(URL(string: card.coverURL))
  }

  func configurePlaceholder() {
    text = nil
    scoreFacts = []
    for label in [factsLabel, scoresLabel, qualityLabel, overviewLabel] { label.isHidden = true }
    applyFocusColors(false)
    thumbnail.image = placeholder
  }

  /// The scores, then the viewer's marks.
  private static func scoreFacts(_ card: MediaCard) -> [TVPageFact] {
    let settings = MediaCardDisplaySettings.shared.snapshot
    var facts = card.scores
      .filteringPosterSources(imdb: settings.showIMDbRating, kinopoisk: settings.showKinopoiskRating)
      .heroScores()
      .filter(\.hasKnownScore)
      .map { TVPageFact(score: $0, style: TVPosterLook.current.marks.style(focused: false)) }
    if card.listMarks?.isWatched == true {
      let watched = NSLocalizedString("Watched", comment: "A title's mark in a list")
      facts.append(TVPageFact(symbol: "checkmark.circle.fill", value: "", spoken: watched))
    }
    if card.listMarks?.isBookmarked == true {
      let bookmarked = NSLocalizedString("Bookmarked", comment: "A title's mark in a list")
      facts.append(TVPageFact(symbol: "bookmark.fill", value: "", spoken: bookmarked))
    }
    return facts
  }

  private var placeholder: UIImage {
    TVUIKitTileArtwork.placeholder(size: Self.thumbnailSize, cornerRadius: 0, traits: traitCollection)
  }

  private func loadThumbnail(_ url: URL?) {
    // The same card configured again keeps its picture until the next one is here: a mark, a
    // page of more titles, or a newer picture under the same address (`Artwork.pictureDidChange`).
    let keepsPicture = url != nil && url == currentURL && thumbnail.image != nil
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
    if !keepsPicture { thumbnail.image = placeholder }
    imageTask = Task { [weak self] in
      let image = await TVUIKitRemoteImage.load(url: url, size: size)
      guard let self, !Task.isCancelled, self.currentURL == url, let image else { return }
      self.thumbnail.image = image
    }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    imageTask?.cancel()
    imageTask = nil
    currentURL = nil
    thumbnail.image = nil
    text = nil
    scoreFacts = []
    accessibilityIdentifier = nil
    cardView.accessibilityIdentifier = nil
    applyFocusColors(false)
  }
}

/// A cut plot keeps its first line under the scores: a plain label centres what fits in the
/// height left to it, and the gap over it changed from row to row.
private final class TopAlignedLabel: UILabel {
  override func drawText(in rect: CGRect) {
    let lines = Int((rect.height + 1) / font.lineHeight)
    var text = textRect(forBounds: rect, limitedToNumberOfLines: max(lines, 1))
    text.origin.y = rect.minY
    text.size.width = rect.width
    super.drawText(in: text)
  }
}
#endif
