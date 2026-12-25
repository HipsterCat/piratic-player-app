#if os(tvOS)
//
//  TVPageMastheadCell.swift
//  PiraticUI
//
//  The header of a catalog page, as a cell in the same collection as the grid so the
//  two scroll together. The whole band is one focus stop: Up from the grid lands here,
//  Select opens the page's Info (a person's whole biography). Entry focus still prefers the first poster — see
//  `prefersFirstPosterFocus`. The photo is an image, not a monogram lockup.
//
//  No fake focus chrome: the Focus Engine lights the cell; we do not scale or move
//  siblings to "show" focus. The biography's first lines are always there, and focus
//  never changes the band's height: it used to open the bio under focus by growing
//  the cell, and the whole page jumped (Sasha, 2026-12-16).
//

import TVUIKit
import UIKit

@MainActor
final class TVPageMastheadCell: UICollectionViewCell {
  static let reuseID = "TVPageMastheadCell"

  private let personRow = UIStackView()
  private let avatar = UIImageView()
  private let personText = UIStackView()
  private let nameLabel = UILabel()
  private let subtitleLabel = UILabel()
  private let detailLabel = UILabel()
  private let bioLabel = UILabel()

  private let collectionColumn = UIStackView()
  private let symbolView = UIImageView()
  private let companyLogo = CompanyMarkView()
  private let collectionTitle = UILabel()
  private let collectionSubtitle = UILabel()
  private let statsRow = UIStackView()

  private var personConstraints: [NSLayoutConstraint] = []
  private var collectionConstraints: [NSLayoutConstraint] = []
  private var collectionTop: NSLayoutConstraint?
  private var collectionBottom: NSLayoutConstraint?

  private var imageTask: Task<Void, Never>?
  private var currentURL: URL?
  private var monogramName: String?
  private var monogramDiameter: CGFloat = 0
  private var biography: String?
  private var isPerson = true

  private static let avatarSide: CGFloat = 180
  /// With the line under it about a person's band: a taller one pushes the first poster, which
  /// takes focus, off the screen, and the page opens scrolled past the logo.
  private static let companyLogoSize = CGSize(width: 520, height: 110)
  /// The biography's lines in the band; the rest is in the Info Select opens.
  private static let bioLines = 3

  /// The whole header is one focus stop so Up from the grid can reach person /
  /// collection detail. Select is the page's (`onSelect` with the masthead).
  override var canBecomeFocused: Bool { true }

  override func updateConfiguration(using state: UICellConfigurationState) {
    var background = UIBackgroundConfiguration.clear()
    if state.isFocused {
      // UIKit stand-in for `.buttonStyle(.card)` on a header that is not a lockup.
      // `tertiarySystemFill` and `cornerCurve` are iOS-only; tvOS has no semantic
      // fill token, so a light white plate plus `cornerRadius` is the public surface.
      // In light that much white is lost on the page: there it is a focused card's white,
      // with its shadow.
      let isLight = traitCollection.userInterfaceStyle == .light
      background.backgroundColor = UIColor.white.withAlphaComponent(isLight ? 0.9 : 0.14)
      if isLight {
        background.shadowProperties.color = .black
        background.shadowProperties.opacity = 0.2
        background.shadowProperties.radius = 24
        background.shadowProperties.offset = CGSize(width: 0, height: 12)
      }
      background.cornerRadius = 24
    }
    backgroundConfiguration = background
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = true
    automaticallyUpdatesBackgroundConfiguration = true
    backgroundColor = .clear
    contentView.backgroundColor = .clear
    clipsToBounds = false
    contentView.clipsToBounds = false

    avatar.translatesAutoresizingMaskIntoConstraints = false
    avatar.contentMode = .scaleAspectFill
    avatar.clipsToBounds = true
    avatar.backgroundColor = .clear
    avatar.isUserInteractionEnabled = false
    // The floating image treatment is a focus effect. This photo is not a control.
    avatar.adjustsImageWhenAncestorFocused = false
    NSLayoutConstraint.activate([
      avatar.widthAnchor.constraint(equalToConstant: Self.avatarSide),
      avatar.heightAnchor.constraint(equalToConstant: Self.avatarSide)
    ])

    nameLabel.font = UIFont.preferredFont(forTextStyle: .title2)
    nameLabel.adjustsFontForContentSizeCategory = true
    nameLabel.textColor = .label
    nameLabel.numberOfLines = 2

    subtitleLabel.font = UIFont.preferredFont(forTextStyle: .title3)
    subtitleLabel.adjustsFontForContentSizeCategory = true
    subtitleLabel.textColor = .secondaryLabel
    subtitleLabel.numberOfLines = 2

    detailLabel.font = UIFont.preferredFont(forTextStyle: .headline)
    detailLabel.adjustsFontForContentSizeCategory = true
    detailLabel.textColor = .secondaryLabel
    detailLabel.numberOfLines = 2

    // Biography opens with focus. Empty or collapsed, it takes no space — so a late
    // metadata paint does not shove the grid under an unfocused header. Capped at
    // eight lines; a More / info-popup path is not wired yet.
    bioLabel.font = UIFont.preferredFont(forTextStyle: .body)
    bioLabel.adjustsFontForContentSizeCategory = true
    bioLabel.textColor = .secondaryLabel
    bioLabel.numberOfLines = Self.bioLines
    bioLabel.lineBreakMode = .byTruncatingTail
    bioLabel.isHidden = true

    personText.axis = .vertical
    personText.alignment = .leading
    personText.spacing = 6
    for label in [nameLabel, subtitleLabel, detailLabel, bioLabel] {
      personText.addArrangedSubview(label)
    }
    personText.setCustomSpacing(12, after: detailLabel)

    // Top-aligned: when the bio opens, growth is downward into a taller cell.
    // `.center` cropped the expanded bio against the rest-height frame (and shoved
    // the name upward out of view) — the "focused header shows bio but it's invisible"
    // report on person pages.
    personRow.axis = .horizontal
    personRow.alignment = .top
    personRow.spacing = 28
    personRow.translatesAutoresizingMaskIntoConstraints = false
    personRow.addArrangedSubview(avatar)
    personRow.addArrangedSubview(personText)
    contentView.addSubview(personRow)

    symbolView.translatesAutoresizingMaskIntoConstraints = false
    symbolView.contentMode = .scaleAspectFit
    symbolView.tintColor = .secondaryLabel
    symbolView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .title2)
    symbolView.backgroundColor = .clear
    NSLayoutConstraint.activate([
      symbolView.heightAnchor.constraint(equalToConstant: 44),
      symbolView.widthAnchor.constraint(equalToConstant: 44)
    ])

    companyLogo.translatesAutoresizingMaskIntoConstraints = false
    companyLogo.tintColor = .label
    companyLogo.nameColor = .label
    companyLogo.nameFont = UIFont.preferredFont(forTextStyle: .title1)
    companyLogo.isHidden = true
    NSLayoutConstraint.activate([
      companyLogo.heightAnchor.constraint(equalToConstant: Self.companyLogoSize.height),
      companyLogo.widthAnchor.constraint(equalToConstant: Self.companyLogoSize.width)
    ])

    collectionTitle.font = UIFont.preferredFont(forTextStyle: .title1)
    collectionTitle.adjustsFontForContentSizeCategory = true
    collectionTitle.textColor = .label
    collectionTitle.textAlignment = .center
    collectionTitle.numberOfLines = 3

    collectionSubtitle.font = UIFont.preferredFont(forTextStyle: .body)
    collectionSubtitle.adjustsFontForContentSizeCategory = true
    collectionSubtitle.textColor = .secondaryLabel
    collectionSubtitle.textAlignment = .center
    collectionSubtitle.numberOfLines = 1

    statsRow.axis = .horizontal
    statsRow.alignment = .top
    statsRow.distribution = .fillEqually
    statsRow.spacing = 28

    collectionColumn.axis = .vertical
    collectionColumn.alignment = .center
    collectionColumn.spacing = 18
    collectionColumn.translatesAutoresizingMaskIntoConstraints = false
    collectionColumn.addArrangedSubview(symbolView)
    collectionColumn.addArrangedSubview(companyLogo)
    collectionColumn.addArrangedSubview(collectionTitle)
    collectionColumn.addArrangedSubview(collectionSubtitle)
    collectionColumn.addArrangedSubview(statsRow)
    contentView.addSubview(collectionColumn)

    personConstraints = [
      personRow.topAnchor.constraint(equalTo: contentView.topAnchor),
      personRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      personRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      personRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
    ]
    let top = collectionColumn.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12)
    let bottom = collectionColumn.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
    collectionTop = top
    collectionBottom = bottom
    collectionConstraints = [
      top,
      collectionColumn.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      collectionColumn.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      bottom,
      collectionTitle.widthAnchor.constraint(lessThanOrEqualTo: collectionColumn.widthAnchor, multiplier: 0.8),
      statsRow.widthAnchor.constraint(lessThanOrEqualTo: collectionColumn.widthAnchor)
    ]
    accessibilityIdentifier = "piratic.masthead"
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: TVPageMastheadCell, _) in
      cell.redrawMonogramIfNeeded()
      cell.setNeedsUpdateConfiguration()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ header: TVPageMasthead) {
    isPerson = header.style == .person
    personRow.isHidden = !isPerson
    collectionColumn.isHidden = isPerson
    NSLayoutConstraint.deactivate(personConstraints + collectionConstraints)
    NSLayoutConstraint.activate(isPerson ? personConstraints : collectionConstraints)

    if isPerson {
      nameLabel.text = header.title
      set(subtitleLabel, header.subtitle)
      set(detailLabel, header.detail)
      biography = header.biography?.trimmingCharacters(in: .whitespacesAndNewlines)
      if biography?.isEmpty == true { biography = nil }
      applyBiography()
      loadAvatar(name: header.title, url: header.photoURL)
    } else {
      collectionTitle.text = header.title
      set(collectionSubtitle, header.subtitle)
      collectionColumn.setCustomSpacing(collectionSubtitle.isHidden ? collectionColumn.spacing : 6, after: collectionTitle)
      if let symbolName = header.symbolName {
        symbolView.image = UIImage(systemName: symbolName)
        symbolView.isHidden = symbolView.image == nil
      } else {
        symbolView.isHidden = true
      }
      // The logo is the title; the name stands in its box until it is there, or for good.
      let hasLogo = header.companyLogoURL != nil
      companyLogo.isHidden = !hasLogo
      collectionTitle.isHidden = hasLogo
      companyLogo.configure(url: header.companyLogoURL, name: header.title)
      collectionTop?.constant = hasLogo ? 24 : 12
      collectionBottom?.constant = hasLogo ? -24 : -8
      // Stats live in the focus band itself — always part of the header, not a
      // second row that appears later and jumps the grid.
      rebuildStats(header.stats)
      cancelImage()
    }
    // Under a logo the line already begins with the name.
    let spokenTitle = header.companyLogoURL != nil && header.subtitle != nil ? nil : header.title
    accessibilityLabel = isPerson ? header.title : [spokenTitle, header.subtitle].compactMap { $0 }.joined(separator: ", ")
    setNeedsLayout()
  }

  /// Person: the biography's first lines, focused or not — the band's height is the
  /// same either way. Collection: stats are in the band; the focused
  /// `UIBackgroundConfiguration` is the affordance.
  private func applyBiography() {
    guard isPerson else { return }
    set(bioLabel, biography)
    if !bioLabel.isHidden {
      bioLabel.preferredMaxLayoutWidth = max(contentView.bounds.width - Self.avatarSide - 28, 200)
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let diameter = avatar.bounds.width
    avatar.layer.cornerRadius = diameter / 2
    if !bioLabel.isHidden {
      bioLabel.preferredMaxLayoutWidth = max(contentView.bounds.width - Self.avatarSide - 28, 200)
    }
    guard let monogramName, diameter > 1, abs(diameter - monogramDiameter) > 0.5 else { return }
    monogramDiameter = diameter
    avatar.image = TVUIKitTileArtwork.monogram(name: monogramName, diameter: diameter, traits: traitCollection)
  }

  private func redrawMonogramIfNeeded() {
    guard monogramName != nil else { return }
    monogramDiameter = 0
    setNeedsLayout()
  }

  /// Measure the height from Auto Layout so Dynamic Type and long titles fit. Focus
  /// does not change it.
  override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
    let attributes = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
    let width = layoutAttributes.size.width
    if isPerson, !bioLabel.isHidden {
      bioLabel.preferredMaxLayoutWidth = max(width - Self.avatarSide - 28, 200)
    }
    let fitting = contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    attributes.size = CGSize(width: width, height: max(ceil(fitting.height), 1))
    return attributes
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    cancelImage()
    monogramName = nil
    monogramDiameter = 0
    avatar.image = nil
    biography = nil
    bioLabel.text = nil
    bioLabel.isHidden = true
  }

  private func set(_ label: UILabel, _ text: String?) {
    let value = text?.trimmingCharacters(in: .whitespacesAndNewlines)
    label.text = value
    label.isHidden = value?.isEmpty != false
  }

  private func rebuildStats(_ stats: [TVPageMasthead.Stat]) {
    statsRow.arrangedSubviews.forEach {
      statsRow.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }
    statsRow.isHidden = stats.isEmpty
    for stat in stats {
      let value = UILabel()
      value.font = UIFont.preferredFont(forTextStyle: .title3)
      value.adjustsFontForContentSizeCategory = true
      value.textColor = .label
      value.textAlignment = .center
      value.text = stat.value
      let caption = UILabel()
      caption.font = UIFont.preferredFont(forTextStyle: .caption1)
      caption.adjustsFontForContentSizeCategory = true
      caption.textColor = .secondaryLabel
      caption.textAlignment = .center
      caption.text = stat.caption
      let column = UIStackView(arrangedSubviews: [value, caption])
      column.axis = .vertical
      column.alignment = .center
      column.spacing = 2
      statsRow.addArrangedSubview(column)
    }
  }

  private func cancelImage() {
    imageTask?.cancel()
    imageTask = nil
    currentURL = nil
  }

  private func loadAvatar(name: String, url: URL?) {
    imageTask?.cancel()
    imageTask = nil
    currentURL = url
    let cached = TVUIKitRemoteImage.cached(url: url)
    if let photo = TVUIKitPersonPhoto.displayable(cached, url: url) {
      monogramName = nil
      avatar.image = photo
      return
    }
    monogramName = name
    monogramDiameter = 0
    avatar.image = TVUIKitTileArtwork.monogram(name: name, diameter: Self.avatarSide, traits: traitCollection)
    guard let url else { return }
    imageTask = Task { [weak self] in
      let image = await TVUIKitRemoteImage.load(url: url)
      await MainActor.run {
        guard let self, !Task.isCancelled, self.currentURL == url else { return }
        if let photo = TVUIKitPersonPhoto.displayable(image, url: url) {
          self.monogramName = nil
          self.avatar.image = photo
        }
      }
    }
  }
}
#endif
