#if os(tvOS)
//
//  TVPageMastheadCell.swift
//  PiraticUI
//
//  The header of a collection's, a list's or a studio's page, as a cell in the same collection as
//  the grid so the two scroll together. The whole band is one focus stop: Up from the grid lands
//  here. Entry focus still prefers the first poster — see `prefersFirstPosterFocus`. A person's
//  header is `TVPagePersonHeaderCell`.
//
//  No fake focus chrome: the Focus Engine lights the cell; we do not scale or move
//  siblings to "show" focus, and focus never changes the band's height.
//

import TVUIKit
import UIKit

@MainActor
final class TVPageMastheadCell: UICollectionViewCell {
  static let reuseID = "TVPageMastheadCell"

  private let collectionColumn = UIStackView()
  private let symbolView = UIImageView()
  private let companyLogo = CompanyMarkView()
  private let collectionTitle = UILabel()
  private let collectionSubtitle = UILabel()
  private let statsRow = UIStackView()

  private var collectionTop: NSLayoutConstraint?
  private var collectionBottom: NSLayoutConstraint?

  /// With the line under it about 200 pt: a taller band pushes the first poster, which
  /// takes focus, off the screen, and the page opens scrolled past the logo.
  private static let companyLogoSize = CGSize(width: 520, height: 110)
  /// The whole header is one focus stop so Up from the grid can reach the
  /// collection's detail. Select is the page's (`onSelect` with the masthead).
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

    let top = collectionColumn.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 12)
    let bottom = collectionColumn.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
    collectionTop = top
    collectionBottom = bottom
    NSLayoutConstraint.activate([
      top,
      collectionColumn.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      collectionColumn.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      bottom,
      collectionTitle.widthAnchor.constraint(lessThanOrEqualTo: collectionColumn.widthAnchor, multiplier: 0.8),
      statsRow.widthAnchor.constraint(lessThanOrEqualTo: collectionColumn.widthAnchor)
    ])
    accessibilityIdentifier = "piratic.masthead"
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: TVPageMastheadCell, _) in
      cell.setNeedsUpdateConfiguration()
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ header: TVPageMasthead) {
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
    // Under a logo the line already begins with the name.
    let spokenTitle = header.companyLogoURL != nil && header.subtitle != nil ? nil : header.title
    accessibilityLabel = [spokenTitle, header.subtitle].compactMap { $0 }.joined(separator: ", ")
    setNeedsLayout()
  }

  /// Measure the height from Auto Layout so Dynamic Type and long titles fit. Focus
  /// does not change it.
  override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes) -> UICollectionViewLayoutAttributes {
    let attributes = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
    let width = layoutAttributes.size.width
    let fitting = contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    attributes.size = CGSize(width: width, height: max(ceil(fitting.height), 1))
    return attributes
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
}
#endif
