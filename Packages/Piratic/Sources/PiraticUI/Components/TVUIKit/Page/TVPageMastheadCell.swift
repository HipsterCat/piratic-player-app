#if os(tvOS)
//
//  TVPageMastheadCell.swift
//  PiraticUI
//
//  The top of a person's, a studio's, a collection's and a list's page, one header for all of
//  them, from the left margin (Sasha, 2026-12-25). A person: a portrait, and beside it the name,
//  a line with the original name, the age and the birthplace, the roles, the first lines of the
//  biography. The others: a studio's logo, the name,
//  a line under it, the list's numbers. «Подписаться» in the top trailing corner. One size for
//  every name and one style for every line under it (Sasha, 2026-12-26).
//  The band itself never takes focus, its controls do: focus on the whole of it was a grey slab
//  across the screen.
//
//  The photo's size is fixed and the text hangs from its top, so what TMDB adds later moves
//  nothing: not the control under focus, not the grid.
//

import UIKit

@MainActor
final class TVPageMastheadCell: UICollectionViewCell {
  /// 2:3, a poster's shape, as the portrait has on the other platforms. As tall as the text beside
  /// it: the name, the roles, two lines of facts and the biography's lines (Sasha, 2026-12-25).
  nonisolated static let photoSize = CGSize(width: 188, height: 282)
  private static let logoSize = CGSize(width: 400, height: 84)
  private static let photoCornerRadius: CGFloat = 20
  private static let photoGap: CGFloat = 48
  private static let countGap: CGFloat = 16
  private static let actionSpacing: CGFloat = 20
  private static let actionsGap: CGFloat = 40
  /// Every line under the name.
  private static var lineFont: UIFont { UIFont.preferredFont(forTextStyle: .callout) }
  /// Past this a line of text is too long to read from the sofa.
  private static let textWidth: CGFloat = 1160

  var onAction: ((TVPageChip) -> Void)?
  /// The biography was pressed: the whole of it is the page's to show.
  var onBiography: (() -> Void)?
  /// The control under the header, for Down from the corner when there is no biography to stop at.
  var controlBelow: (() -> UIFocusEnvironment?)?

  private let picture = TVPageMastheadPictureView()
  private var pictureItemFrame: CGRect = .zero
  private var picturePageWidth: CGFloat = 0
  private var pictureTopInset: CGFloat = 0
  private var pictureLeading: CGFloat = 0
  private let photo = UIImageView()
  private let initials = UILabel()
  private let logo = CompanyMarkView()
  private let logoRow = UIView()
  private let eyebrowLabel = UILabel()
  private let nameLabel = UILabel()
  /// The sections' own counter, after the name.
  private let countView = TVPageCountLabel()
  private let countSpacer = UIView()
  private lazy var nameRow = UIStackView(arrangedSubviews: [nameLabel, countView, countSpacer])
  private let nameLineLabel = UILabel()
  private let rolesLabel = UILabel()
  private let detailsLabel = UILabel()
  private let factsLabel = UILabel()
  private let biography = TVPageBiographyView()
  private let text = UIStackView()
  private let actions = UIStackView()
  private var actionViews: [(id: String, view: TVPageChipView)] = []
  /// Up from the filters reaches the header from any column, the one under the photo too.
  private let entryGuide = UIFocusGuide()
  /// Between the biography and the button in the corner, which share neither a row nor a column:
  /// over the biography, and to its right under the button.
  private let aboveBiographyGuide = UIFocusGuide()
  private let besideBiographyGuide = UIFocusGuide()
  private weak var lastControl: UIView?

  /// Beside the portrait, or from the page's margin where there is none.
  private var besidePhoto: [NSLayoutConstraint] = []
  private var fromMargin: [NSLayoutConstraint] = []

  private var portraits: [TVPageMasthead.Portrait] = []
  private var shownPortrait: URL?
  private var imageTask: Task<Void, Never>?

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    contentView.clipsToBounds = false
    picture.isHidden = true
    // The corner's buttons lie on the picture: a light page's dark words are lost there.
    picture.onShown = { [weak self] isShown in
      self?.actions.overrideUserInterfaceStyle = isShown ? .dark : .unspecified
    }
    insertSubview(picture, belowSubview: contentView)

    photo.contentMode = .scaleAspectFill
    photo.clipsToBounds = true
    photo.backgroundColor = TVPagePlatter.quietFill
    photo.layer.cornerRadius = Self.photoCornerRadius
    photo.layer.cornerCurve = .continuous

    initials.font = UIFont.preferredFont(forTextStyle: .title1)
    initials.textColor = .secondaryLabel
    initials.textAlignment = .center

    logo.tintColor = .label
    logo.alignment = .leading
    logo.isAccessibilityElement = false
    logo.translatesAutoresizingMaskIntoConstraints = false
    logoRow.addSubview(logo)

    eyebrowLabel.font = TVPageHeaderView.titleFont
    eyebrowLabel.textColor = .secondaryLabel
    nameLabel.font = UIFont.preferredFont(forTextStyle: .title2)
    nameLabel.textColor = .label
    nameLabel.minimumScaleFactor = 0.6
    for label in [rolesLabel, detailsLabel] {
      label.font = Self.lineFont
      label.textColor = .secondaryLabel
    }
    // Between the name and the lines under it (Sasha, 2026-12-26).
    rolesLabel.textColor = UIColor.label.withAlphaComponent(0.8)
    // As light as the posters' second line, a size up: at theirs the age was too small
    // (Sasha, 2026-12-26).
    nameLineLabel.font = TVPageFonts.font(.body, weight: .regular)
    nameLineLabel.textColor = .secondaryLabel
    detailsLabel.numberOfLines = 0
    biography.onSelect = { [weak self] in self?.onBiography?() }

    factsLabel.isHidden = true

    text.axis = .vertical
    text.alignment = .fill
    text.spacing = 4
    text.addArrangedSubview(logoRow)
    text.setCustomSpacing(16, after: logoRow)
    nameRow.alignment = .center
    nameRow.spacing = Self.countGap
    // Below `fill`: a short name must not narrow the lines under it to its own width.
    nameLabel.setContentHuggingPriority(.defaultLow + 1, for: .horizontal)
    countView.setContentHuggingPriority(.required, for: .horizontal)
    countView.setContentCompressionResistancePriority(.required, for: .horizontal)
    countView.isAccessibilityElement = false
    for label in [eyebrowLabel, nameLabel, nameLineLabel, rolesLabel, detailsLabel, factsLabel] {
      label.adjustsFontForContentSizeCategory = true
      // A long name gives way to the button in the corner.
      label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      text.addArrangedSubview(label === nameLabel ? nameRow : label)
    }
    text.addArrangedSubview(biography)
    text.setCustomSpacing(24, after: nameLineLabel)
    text.setCustomSpacing(14, after: detailsLabel)

    actions.axis = .horizontal
    actions.spacing = Self.actionSpacing

    for view in [photo, initials, text, actions] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    for guide in [entryGuide, aboveBiographyGuide, besideBiographyGuide] { contentView.addLayoutGuide(guide) }

    // As tall as what is in it.
    let hug = contentView.bottomAnchor.constraint(equalTo: contentView.topAnchor)
    hug.priority = .defaultLow
    besidePhoto = [
      contentView.bottomAnchor.constraint(greaterThanOrEqualTo: photo.bottomAnchor),
      text.leadingAnchor.constraint(equalTo: photo.trailingAnchor, constant: Self.photoGap)
    ]
    fromMargin = [text.leadingAnchor.constraint(equalTo: contentView.leadingAnchor)]
    let fill = text.trailingAnchor.constraint(equalTo: contentView.trailingAnchor)
    fill.priority = .defaultHigh - 10
    let noActions = actions.widthAnchor.constraint(equalToConstant: 0)
    noActions.priority = .fittingSizeLevel
    NSLayoutConstraint.activate([
      photo.topAnchor.constraint(equalTo: contentView.topAnchor),
      photo.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      photo.widthAnchor.constraint(equalToConstant: Self.photoSize.width),
      photo.heightAnchor.constraint(equalToConstant: Self.photoSize.height),
      hug,
      fill,
      noActions,

      logo.topAnchor.constraint(equalTo: logoRow.topAnchor),
      logo.leadingAnchor.constraint(equalTo: logoRow.leadingAnchor),
      logo.bottomAnchor.constraint(equalTo: logoRow.bottomAnchor),
      logo.widthAnchor.constraint(equalToConstant: Self.logoSize.width),
      logo.heightAnchor.constraint(equalToConstant: Self.logoSize.height),

      initials.centerXAnchor.constraint(equalTo: photo.centerXAnchor),
      initials.centerYAnchor.constraint(equalTo: photo.centerYAnchor),

      text.topAnchor.constraint(equalTo: contentView.topAnchor),
      text.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -Self.actionsGap),
      text.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
      text.widthAnchor.constraint(lessThanOrEqualToConstant: Self.textWidth),

      actions.topAnchor.constraint(equalTo: contentView.topAnchor),
      actions.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      actions.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),

      entryGuide.topAnchor.constraint(equalTo: contentView.topAnchor),
      entryGuide.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      entryGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      entryGuide.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),

      aboveBiographyGuide.topAnchor.constraint(equalTo: contentView.topAnchor),
      aboveBiographyGuide.leadingAnchor.constraint(equalTo: text.leadingAnchor),
      aboveBiographyGuide.trailingAnchor.constraint(equalTo: actions.leadingAnchor),
      aboveBiographyGuide.bottomAnchor.constraint(equalTo: biography.topAnchor),

      besideBiographyGuide.topAnchor.constraint(equalTo: actions.bottomAnchor),
      besideBiographyGuide.leadingAnchor.constraint(equalTo: text.trailingAnchor),
      besideBiographyGuide.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      besideBiographyGuide.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
    ])
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Without animation: the page applies TMDB's answer inside one, and the stack slid the lines
  /// it brings out from under the name, all of them over each other.
  func configure(_ header: TVPageMasthead) {
    UIView.performWithoutAnimation {
      fill(header)
      if window != nil { contentView.layoutIfNeeded() }
    }
  }

  private func fill(_ header: TVPageMasthead) {
    let isPerson = header.style == .person
    if besidePhoto[0].isActive != isPerson || fromMargin[0].isActive == isPerson {
      NSLayoutConstraint.deactivate(isPerson ? fromMargin : besidePhoto)
      NSLayoutConstraint.activate(isPerson ? besidePhoto : fromMargin)
    }
    contentView.accessibilityIdentifier = isPerson ? "piratic.person-header" : "piratic.masthead"
    photo.isHidden = !isPerson
    // A list's name can be a sentence: it takes a second line. A person's shrinks to keep one.
    nameLabel.numberOfLines = isPerson ? 1 : 2
    nameLabel.adjustsFontSizeToFitWidth = isPerson
    logoRow.isHidden = header.companyLogoURL == nil
    // The name stands under the logo, so the box stays bare until the logo is there.
    logo.configure(url: header.companyLogoURL, name: "")
    factsLabel.attributedText = header.facts.line(font: Self.lineFont, color: .secondaryLabel)
    factsLabel.accessibilityLabel = header.facts.spoken
    factsLabel.isHidden = header.facts.isEmpty
    set(eyebrowLabel, header.eyebrow)
    set(nameLabel, header.title)
    nameLabel.accessibilityLabel = header.count.map { "\(header.title), \($0)" }
    countView.text = header.count
    countView.isHidden = header.count == nil
    countSpacer.isHidden = header.count == nil
    set(nameLineLabel, header.nameLine)
    // The roles are a person's last line before the biography.
    text.setCustomSpacing(isPerson ? 28 : UIStackView.spacingUseDefault, after: rolesLabel)
    // With these the text ends with the portrait.
    text.setCustomSpacing(isPerson ? 8 : UIStackView.spacingUseDefault, after: nameRow)
    set(rolesLabel, header.subtitle)
    set(detailsLabel, header.details.joined(separator: "\n"))
    biography.configure(text: header.biography, more: header.biographyMore)
    initials.text = isPerson ? PersonInitials.of(header.title) : nil
    configure(actions: header.actions)
    show(header.portraits)
    picture.isHidden = header.pictureURL == nil
    picture.isCompact = header.compactPicture
    layer.zPosition = picture.isHidden ? 0 : -1
    layoutPicture()
    picture.show(header.pictureURL)
  }

  private func set(_ label: UILabel, _ value: String?) {
    let value = value?.trimmingCharacters(in: .whitespacesAndNewlines)
    label.text = value
    label.isHidden = value?.isEmpty != false
  }

  // MARK: - Picture

  /// As the Home hero's: the screen's width, the inset over the first row and how far the page
  /// stands from the screen's leading edge, told by the page.
  func applyPictureGeometry(pageWidth: CGFloat, topInset: CGFloat, leading: CGFloat) {
    guard pageWidth != picturePageWidth || topInset != pictureTopInset || leading != pictureLeading else { return }
    picturePageWidth = pageWidth
    pictureTopInset = topInset
    pictureLeading = leading
    layoutPicture()
  }

  /// Under the rows: the picture's foot reaches into the next row's place.
  override func apply(_ layoutAttributes: UICollectionViewLayoutAttributes) {
    super.apply(layoutAttributes)
    layer.zPosition = picture.isHidden ? 0 : -1
    pictureItemFrame = layoutAttributes.frame
    layoutPicture()
  }

  private func layoutPicture() {
    guard !picture.isHidden, picturePageWidth > 0, !pictureItemFrame.isEmpty else { return }
    let placed = CGRect(x: -(pictureItemFrame.minX + pictureLeading), y: -(pictureItemFrame.minY + pictureTopInset),
                        width: picturePageWidth, height: picturePageWidth * picture.heightRatio)
    if picture.frame != placed { picture.frame = placed }
  }

  // MARK: - Focus

  /// The same button keeps its view, and with it focus, when its title or its neighbours change.
  private func configure(actions chips: [TVPageChip]) {
    let old = Dictionary(uniqueKeysWithValues: actionViews.map { ($0.id, $0.view) })
    let kept = Set(chips.map(\.id))
    for (id, view) in actionViews where !kept.contains(id) { view.removeFromSuperview() }
    actionViews = chips.enumerated().map { index, chip in
      let view = old[chip.id] ?? TVPageChipView()
      view.configure(chip: chip)
      view.onSelect = { [weak self] in self?.onAction?(chip) }
      if actions.arrangedSubviews.firstIndex(of: view) != index {
        actions.insertArrangedSubview(view, at: index)
      }
      return (chip.id, view)
    }
    updateFocusGuides()
  }

  /// The biography, then the buttons.
  private var controls: [UIView] {
    var controls: [UIView] = biography.isHidden ? [] : [biography]
    for action in actionViews { controls.append(action.view) }
    return controls
  }

  /// The one focus was on last, so the biography's popup closes back onto it.
  private var entryControl: UIView? {
    controls.first { $0 === lastControl } ?? controls.first
  }

  private func control(holding view: UIView?) -> UIView? {
    guard let view else { return nil }
    return controls.first { view.isDescendant(of: $0) }
  }

  private var focusedControl: UIView? {
    control(holding: UIFocusSystem.focusSystem(for: self)?.focusedItem as? UIView)
  }

  private func updateFocusGuides() {
    let focused = focusedControl
    point(entryGuide, at: focused == nil ? entryControl : nil)
    var above: UIFocusEnvironment?
    var beside: UIFocusEnvironment?
    if focused === biography {
      above = actionViews.first?.view
      beside = above
    } else if focused != nil {
      above = biography.isHidden ? nil : biography
      beside = above ?? controlBelow?()
    }
    point(aboveBiographyGuide, at: above)
    point(besideBiographyGuide, at: beside)
  }

  private func point(_ guide: UIFocusGuide, at target: UIFocusEnvironment?) {
    guide.preferredFocusEnvironments = target.map { [$0] } ?? []
    guide.isEnabled = target != nil
  }

  /// None while a control has focus: naming one then turned Up to the tab bar down.
  override var preferredFocusEnvironments: [UIFocusEnvironment] {
    guard focusedControl == nil else { return [] }
    return entryControl.map { [$0] } ?? []
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    if let next = control(holding: context.nextFocusedView) { lastControl = next }
    updateFocusGuides()
  }

  // MARK: - Portrait

  private func show(_ next: [TVPageMasthead.Portrait]) {
    guard next != portraits else { return }
    portraits = next
    // Another copy joined the list behind the one on screen.
    if let shownPortrait, next.contains(where: { $0.url == shownPortrait }) { return }
    imageTask?.cancel()
    shownPortrait = nil
    photo.image = nil
    initials.isHidden = false
    if let first = next.first, let ready = usable(TVUIKitRemoteImage.cached(url: first.url)) {
      paint(ready, of: first)
    }
    imageTask = Task { [weak self] in
      for portrait in next {
        if self?.shownPortrait != portrait.url {
          let small = await TVUIKitRemoteImage.load(url: portrait.url)
          guard let self, !Task.isCancelled else { return }
          guard let small = self.usable(small) else { continue }
          self.paint(small, of: portrait)
        }
        let large = await TVUIKitRemoteImage.load(url: portrait.largeURL, size: Self.photoSize)
        guard let self, !Task.isCancelled else { return }
        if let large = self.usable(large) { self.paint(large, of: portrait) }
        return
      }
    }
  }

  private func paint(_ image: UIImage, of portrait: TVPageMasthead.Portrait) {
    shownPortrait = portrait.url
    photo.image = image
    initials.isHidden = true
  }

  /// Nil for a source's grey «no photo» silhouette.
  private func usable(_ image: UIImage?) -> UIImage? {
    image.flatMap { PersonArtwork.isPlaceholder($0) ? nil : $0 }
  }

  /// The height from Auto Layout, for Dynamic Type; at the default size it is the photo's.
  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
    let attributes = layoutAttributes.copy() as! UICollectionViewLayoutAttributes
    let width = layoutAttributes.size.width
    let buttons = actionViews.isEmpty ? 0
      : actions.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).width
    let beside = photo.isHidden ? 0 : Self.photoSize.width + Self.photoGap
    let lineWidth = min(width - beside - buttons - Self.actionsGap, Self.textWidth)
    detailsLabel.preferredMaxLayoutWidth = lineWidth
    nameLabel.preferredMaxLayoutWidth = lineWidth
    biography.preferredMaxLayoutWidth = lineWidth
    let fitting = contentView.systemLayoutSizeFitting(
      CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
      withHorizontalFittingPriority: .required,
      verticalFittingPriority: .fittingSizeLevel
    )
    attributes.size = CGSize(width: width, height: ceil(fitting.height))
    return attributes
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    imageTask?.cancel()
    imageTask = nil
    portraits = []
    shownPortrait = nil
    photo.image = nil
    picture.show(nil)
    picture.isHidden = true
    initials.isHidden = false
    onAction = nil
    onBiography = nil
    controlBelow = nil
    lastControl = nil
  }
}

/// The picture behind a page's header: clear under the words on the left and at its foot, where
/// the page's rows begin.
@MainActor
final class TVPageMastheadPictureView: UIView {
  /// Of the screen's width.
  var heightRatio: CGFloat { isCompact ? 0.24 : 0.34 }

  var isCompact = false {
    didSet {
      guard isCompact != oldValue else { return }
      updateFade()
    }
  }

  private let imageView = UIImageView()
  /// Two masks, one in the other: a layer has one.
  private let fadeDown = UIView()
  private let acrossMask = CAGradientLayer()
  private let downMask = CAGradientLayer()
  private var url: URL?
  private var task: Task<Void, Never>?
  /// Whether there is a picture on screen now.
  var onShown: ((Bool) -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    imageView.contentMode = .scaleAspectFill
    imageView.clipsToBounds = true
    fadeDown.addSubview(imageView)
    addSubview(fadeDown)

    acrossMask.startPoint = CGPoint(x: 0, y: 0.5)
    acrossMask.endPoint = CGPoint(x: 1, y: 0.5)
    acrossMask.colors = [UIColor.black.withAlphaComponent(0.1).cgColor, UIColor.black.withAlphaComponent(0.2).cgColor,
                         UIColor.black.cgColor]
    acrossMask.locations = [0, 0.2, 0.6]
    updateFade()
    layer.mask = acrossMask
    fadeDown.layer.mask = downMask
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fadeDown.frame = bounds
    imageView.frame = bounds
    acrossMask.frame = bounds
    downMask.frame = bounds
    CATransaction.commit()
    load()
  }

  private func updateFade() {
    if isCompact {
      downMask.colors = [1.0, 1.0, 0.94, 0.72, 0.32, 0.07, 0.0].map {
        UIColor.black.withAlphaComponent($0).cgColor
      }
      downMask.locations = [0, 0.64, 0.72, 0.80, 0.89, 0.96, 1]
    } else {
      downMask.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor]
      downMask.locations = [0, 0.45, 1]
    }
  }

  func show(_ next: URL?) {
    guard next != url else { return }
    task?.cancel()
    task = nil
    url = next
    if next == nil {
      imageView.image = nil
      onShown?(false)
    }
    load()
  }

  /// Once it has its size, which the picture is decoded for.
  private func load() {
    guard let url, task == nil, bounds.width > 0 else { return }
    let size = bounds.size
    if let ready = TVUIKitRemoteImage.cached(url: url, size: size) {
      imageView.image = ready
      onShown?(true)
      task = Task {}
      return
    }
    task = Task { [weak self] in
      var image = await TVUIKitRemoteImage.load(url: url, size: size)
      // A slow network drops a picture this wide now and then, and nothing else asks for it again.
      for pause in [2, 6, 20] where image == nil {
        try? await Task.sleep(for: .seconds(pause))
        guard !Task.isCancelled else { return }
        image = await TVUIKitRemoteImage.load(url: url, size: size)
      }
      guard let self, !Task.isCancelled, self.url == url, let image else { return }
      UIView.transition(with: self.imageView, duration: 0.3, options: .transitionCrossDissolve) {
        self.imageView.image = image
      }
      self.onShown?(true)
    }
  }
}

/// `SectionCountCapsule` for a UIKit page, in its header and its rows' titles: a live hosted view
/// in a page's cell crashed at launch (`TVPageScoreSummaryCell`).
@MainActor
final class TVPageCountLabel: UILabel {
  /// Twice the capsule's own: read from the sofa.
  static var countFont: UIFont {
    let style = UIFont.preferredFont(forTextStyle: .subheadline).fontDescriptor
      .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
    return UIFont(descriptor: style, size: 0)
  }

  private static let padding = UIEdgeInsets(top: 2, left: 14, bottom: 2, right: 14)

  override init(frame: CGRect) {
    super.init(frame: frame)
    font = Self.countFont
    adjustsFontForContentSizeCategory = true
    textColor = .secondaryLabel
    textAlignment = .center
    backgroundColor = TVPagePlatter.quietFill
    clipsToBounds = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// One digit stands in a circle.
  override var intrinsicContentSize: CGSize {
    let size = super.intrinsicContentSize
    let height = size.height + Self.padding.top + Self.padding.bottom
    guard (text?.count ?? 0) > 1 else { return CGSize(width: height, height: height) }
    return CGSize(width: max(size.width + Self.padding.left + Self.padding.right, height), height: height)
  }

  override func drawText(in rect: CGRect) {
    // The text is centred: the sides need no inset, which would clip a digit in its circle.
    super.drawText(in: rect.inset(by: UIEdgeInsets(top: Self.padding.top, left: 0, bottom: Self.padding.bottom, right: 0)))
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layer.cornerRadius = bounds.height / 2
  }
}
#endif
