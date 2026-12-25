#if os(tvOS)
//
//  TVPageBiographyView.swift
//  PiraticUI
//
//  A person's biography in the header of their page: two lines whose end fades into «ЕЩЁ», and
//  Select opens the whole. The look is the title page's synopsis (`MediaItemPlotView`), its plate
//  under focus too: a paragraph has no picture for a system button to light.
//

import UIKit

@MainActor
final class TVPageBiographyView: UIView {
  private static let lines = 2
  private static let fadeWidth: CGFloat = 60
  private static let plateInset = CGSize(width: 20, height: 12)
  private static let moreInset = CGSize(width: 14, height: 2)

  var onSelect: (() -> Void)?

  var preferredMaxLayoutWidth: CGFloat {
    get { label.preferredMaxLayoutWidth }
    set { label.preferredMaxLayoutWidth = newValue }
  }

  private let label = UILabel()
  private let more = UILabel()
  private let moreCapsule = UIView()
  private let plate = UIView()
  /// The label without the end of its last line.
  private let cutout = CALayer()
  private let linesAbove = CALayer()
  private let lastLine = CAGradientLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    label.font = UIFont.preferredFont(forTextStyle: .body)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .secondaryLabel
    label.numberOfLines = Self.lines
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    more.textColor = .label
    moreCapsule.backgroundColor = UIColor { traits in
      UIColor.label.resolvedColor(with: traits)
        .withAlphaComponent(traits.accessibilityContrast == .high ? 0.35 : 0.2)
    }
    moreCapsule.addSubview(more)

    plate.backgroundColor = UIColor { traits in
      traits.userInterfaceStyle == .dark ? .white.withAlphaComponent(0.16) : .black.withAlphaComponent(0.08)
    }
    plate.layer.cornerRadius = 20
    plate.layer.cornerCurve = .continuous
    plate.alpha = 0

    linesAbove.backgroundColor = UIColor.black.cgColor
    lastLine.colors = [UIColor.black.cgColor, UIColor.black.cgColor, UIColor.clear.cgColor, UIColor.clear.cgColor]
    lastLine.startPoint = CGPoint(x: 0, y: 0.5)
    lastLine.endPoint = CGPoint(x: 1, y: 0.5)
    cutout.addSublayer(linesAbove)
    cutout.addSublayer(lastLine)

    addSubview(plate)
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    addSubview(moreCapsule)
    NSLayoutConstraint.activate([
      label.topAnchor.constraint(equalTo: topAnchor),
      label.leadingAnchor.constraint(equalTo: leadingAnchor),
      label.trailingAnchor.constraint(equalTo: trailingAnchor),
      label.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    let press = UITapGestureRecognizer(target: self, action: #selector(selected))
    press.allowedPressTypes = [NSNumber(value: UIPress.PressType.select.rawValue)]
    addGestureRecognizer(press)
    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityIdentifier = "piratic.person-header.biography"
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// The paragraphs run together here; the popup keeps them.
  func configure(text: String?, more: String?) {
    let words = (text ?? "").split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    isHidden = words.isEmpty
    label.text = words
    accessibilityLabel = words
    self.more.text = more?.uppercased()
    setNeedsLayout()
  }

  @objc private func selected() { onSelect?() }

  override func accessibilityActivate() -> Bool {
    onSelect?()
    return true
  }

  override var canBecomeFocused: Bool { !isHidden }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
    coordinator.addCoordinatedAnimations({ self.plate.alpha = focused ? 1 : 0 })
  }

  // MARK: - «ЕЩЁ»

  override func layoutSubviews() {
    super.layoutSubviews()
    plate.frame = bounds.insetBy(dx: -Self.plateInset.width, dy: -Self.plateInset.height)
    let isCut = self.isCut
    moreCapsule.isHidden = !isCut
    guard isCut, let font = label.font else {
      label.layer.mask = nil
      return
    }
    let size = label.bounds.size
    more.font = .systemFont(ofSize: font.pointSize, weight: .semibold)
    let word = more.sizeThatFits(size)
    let capsule = CGSize(width: ceil(word.width) + Self.moreInset.width * 2,
                         height: ceil(word.height) + Self.moreInset.height * 2)
    // On the middle of the last line's small letters, not of its box (as `MediaItemPlotView`).
    let middle = size.height + font.descender - font.xHeight / 2
    moreCapsule.frame = CGRect(x: size.width - capsule.width, y: middle - capsule.height / 2,
                               width: capsule.width, height: capsule.height)
    moreCapsule.layer.cornerRadius = capsule.height / 2
    more.frame = moreCapsule.bounds.insetBy(dx: Self.moreInset.width, dy: Self.moreInset.height)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let lastTop = size.height - font.lineHeight
    cutout.frame = label.bounds
    linesAbove.frame = CGRect(x: 0, y: 0, width: size.width, height: lastTop)
    lastLine.frame = CGRect(x: 0, y: lastTop, width: size.width, height: font.lineHeight)
    let end = moreCapsule.frame.minX
    lastLine.locations = [0, NSNumber(value: Double((end - Self.fadeWidth) / size.width)),
                          NSNumber(value: Double(end / size.width)), 1]
    label.layer.mask = cutout
    CATransaction.commit()
  }

  private var isCut: Bool {
    guard label.bounds.width > 0, more.text?.isEmpty == false else { return false }
    let room = CGRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude)
    return label.textRect(forBounds: room, limitedToNumberOfLines: 0).height
      > label.textRect(forBounds: room, limitedToNumberOfLines: Self.lines).height + 1
  }
}
#endif
