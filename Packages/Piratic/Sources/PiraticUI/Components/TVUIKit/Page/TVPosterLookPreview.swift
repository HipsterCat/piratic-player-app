#if os(tvOS)
//
//  TVPosterLookPreview.swift
//  PiraticUI
//
//  Settings › Appearance › Posters: two posters as the rails draw them, one as with focus,
//  one at rest. The rails' own cell, so the sample cannot differ from the page.
//

import UIKit

@MainActor
public final class TVPosterLookPreview: UIView {
  /// Small enough for the whole sample, caption included, over the row's description.
  private static let artWidth: CGFloat = 200
  private static let gap: CGFloat = 80

  private let cards: [MediaCard]
  private let titles: [String]
  private var cells: [TVPageLockupPosterCell] = []
  private var labels: [UILabel] = []
  /// TVSettingKit's preview goes by constraints, not by the intrinsic size.
  private lazy var width = widthAnchor.constraint(equalToConstant: 0)
  private lazy var height = heightAnchor.constraint(equalToConstant: 0)
  private var observers: [NSObjectProtocol] = []

  /// `focused` and `atRest` name the two samples.
  public init(cards: [MediaCard], focused: String, atRest: String) {
    self.cards = Array(cards.prefix(2))
    titles = [focused, atRest]
    super.init(frame: .zero)
    isUserInteractionEnabled = false
    translatesAutoresizingMaskIntoConstraints = false
    for (index, card) in self.cards.enumerated() {
      let label = UILabel()
      label.text = titles[index]
      label.font = .preferredFont(forTextStyle: .caption1)
      label.textColor = .secondaryLabel
      label.textAlignment = .center
      addSubview(label)
      labels.append(label)
      let cell = TVPageLockupPosterCell(frame: .zero)
      cell.accessibilityLabel = card.title
      addSubview(cell)
      cells.append(cell)
    }
    apply()
    for name in [TVPosterLook.didChange, TVPageCellMetrics.didMeasureNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.apply() }
      })
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { nil }

  deinit {
    MainActor.assumeIsolated { observers.forEach(NotificationCenter.default.removeObserver) }
  }

  private var recipe: TVPageCellRecipe {
    TVPageCellMetrics.recipe(kind: .poster, artWidth: Self.artWidth, caption: .onFocus)
  }

  private func apply() {
    let recipe = recipe
    let look = TVPosterLook.current
    for (index, cell) in cells.enumerated() {
      cell.configureSample(card: cards[index], recipe: recipe, look: look, focused: index == 0)
    }
    let size = sampleSize
    width.constant = size.width
    height.constant = size.height
    NSLayoutConstraint.activate([width, height])
    setNeedsLayout()
  }

  private var labelHeight: CGFloat {
    (labels.first?.font.lineHeight ?? 0).rounded(.up) + 16
  }

  private var sampleSize: CGSize {
    let item = recipe.itemSize
    let caption = TVPageLockupPosterCell.footerGap
      + TVPageCaptionView.height(category: TVPageCellMetrics.contentSizeCategory, lines: 1)
    return CGSize(width: item.width * 2 + Self.gap, height: labelHeight + item.height + caption)
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    let item = recipe.itemSize
    let left = (bounds.width - item.width * 2 - Self.gap) / 2
    for (index, cell) in cells.enumerated() {
      let x = left + CGFloat(index) * (item.width + Self.gap)
      labels[index].frame = CGRect(x: x, y: 0, width: item.width, height: labelHeight - 16)
      cell.frame = CGRect(x: x, y: labelHeight, width: item.width, height: item.height)
    }
  }
}
#endif
