#if os(tvOS)
//
//  TVPageScoreSummaryCell.swift
//  PiraticUI
//
//  The viewers' and the critics' card on the tvOS page. Borderless, like the specification
//  columns (`TVPageSpecCell`): a quiet fill at rest, a shade lighter on focus, never the white
//  inverted platter of a `TVCardView` (Sasha, 2026-11-09).
//
//  What it draws is `ScoreSummaryCardContent`, the pointer platforms' own view, **as a still**
//  (`ImageRenderer`), rendered on the next turn of the run loop. Hosting it live
//  (`UIHostingConfiguration`) crashed at launch: the page then measured itself from inside
//  SwiftUI's update (`sizeThatFits` → `layoutIfNeeded`), the hosted cell then updated a second view graph mid-update, and
//  AttributeGraph aborted (`AG::precondition_failure`, measured on tvOS 27.2, 2026-11-09).
//

import SwiftUI
import UIKit

@MainActor
final class TVPageScoreSummaryCell: UICollectionViewCell {
  private let platterShadow = TVPagePlatterShadow(cornerRadius: ScoreSummaryMetrics.cornerRadius)
  private let highlight = UIView()
  private let imageView = UIImageView()
  private var summary: ScoreSummary?
  private var looksFocused = false
  private var renderedKey: String?
  private var renderScheduled = false

  /// The padding and what the rows need (`ScoreSummaryMetrics.cardHeight`).
  static func height(for summary: ScoreSummary) -> CGFloat {
    ScoreSummaryMetrics.cardHeight(for: summary)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = false
    dress(focused: false)
    highlight.layer.cornerRadius = ScoreSummaryMetrics.cornerRadius
    highlight.layer.cornerCurve = .continuous
    imageView.contentMode = .topLeft
    for view in [platterShadow, highlight, imageView] {
      contentView.addSubview(view)
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func configure(_ summary: ScoreSummary) {
    accessibilityIdentifier = "piratic.summary.\(summary.kind.rawValue)"
    accessibilityLabel = summary.accessibilityLabel
    accessibilityTraits = .button
    guard summary != self.summary else { return }
    self.summary = summary
    scheduleRender()
  }

  override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
    super.didUpdateFocus(in: context, with: coordinator)
    let focused = context.nextFocusedView === self
    guard focused != looksFocused else { return }
    looksFocused = focused
    coordinator.addCoordinatedAnimations({ [weak self] in
      self?.dress(focused: focused)
    })
    scheduleRender()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    for view in [highlight, imageView] where view.frame != cardFrame { view.frame = cardFrame }
    platterShadow.surround(cardFrame)
    TVPagePlatter.resolveEdge(of: highlight)
    if renderKey != renderedKey { scheduleRender() }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    looksFocused = false
    dress(focused: false)
  }

  private func dress(focused: Bool) {
    // No system platter comes up here, so the edge and the shadow stay under focus.
    TVPagePlatter.dress(highlight, focused: false,
                        fill: focused ? TVPagePlatter.focusedVeil : TVPagePlatter.restingFill)
  }

  /// The card at rest inside the envelope the row gives every info card.
  private var cardFrame: CGRect {
    guard bounds.width > 1, bounds.height > 1 else { return .zero }
    let room = TVPageCellMetrics.cardRecipe(itemSize: bounds.size).artInsets
    return bounds.inset(by: UIEdgeInsets(top: room.top, left: room.leading,
                                         bottom: room.bottom, right: room.trailing))
  }

  private var renderKey: String? {
    let size = cardFrame.size
    guard let summary, size.width > 1, size.height > 1 else { return nil }
    return "\(summary.hashValue)|\(size)|\(looksFocused)|\(traitCollection.userInterfaceStyle.rawValue)"
  }

  /// Never inside a layout pass: SwiftUI may be mid-update (see the file's header).
  private func scheduleRender() {
    guard !renderScheduled else { return }
    renderScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.renderScheduled = false
      self.render()
    }
  }

  private func render() {
    guard let summary, let key = renderKey, key != renderedKey else { return }
    let size = cardFrame.size
    let padding = ScoreSummaryMetrics.padding
    let content = ScoreSummaryCardContent(summary: summary, highlighted: looksFocused,
                                          showsChevron: true, animatesIn: false)
      .frame(width: size.width - padding * 2, height: size.height - padding * 2, alignment: .topLeading)
      .padding(padding)
      .environment(\.colorScheme, traitCollection.userInterfaceStyle == .light ? .light : .dark)
    let renderer = ImageRenderer(content: content)
    renderer.scale = traitCollection.displayScale
    renderer.proposedSize = ProposedViewSize(size)
    guard let image = renderer.uiImage else { return }
    let first = renderedKey == nil
    renderedKey = key
    if first {
      imageView.alpha = 0
      imageView.image = image
      UIView.animate(withDuration: 0.3) { self.imageView.alpha = 1 }
    } else {
      imageView.image = image
    }
  }
}
#endif
