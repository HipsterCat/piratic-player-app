#if os(tvOS)
//
//  TVPageTileHeading.swift
//  PiraticUI
//
//  The small heading over a tile that starts a new run inside one grid (`TVPageTile.heading`):
//  «Английский» over the first English poster while the row goes on from the Russian ones. A
//  section per language gave every language a row of its own (Sasha, 2026-12-27).
//

import UIKit

/// Stands over the picture in the room `TVPageLayout.tileHeadingRoom` keeps, and rises with
/// focus by as much as the picture grows, so the lifted picture never covers it.
final class TVPageTileHeading: UILabel {
  static let gap: CGFloat = 12
  static var textFont: UIFont { TVPageFonts.font(.callout, weight: .semibold) }

  override init(frame: CGRect) {
    super.init(frame: frame)
    font = Self.textFont
    adjustsFontForContentSizeCategory = true
    textColor = .secondaryLabel
    lineBreakMode = .byTruncatingTail
    isAccessibilityElement = false
    layer.zPosition = 1
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// Puts `words` over a cell's tile, or takes the heading of its last tile away.
  static func show(_ words: String?, in host: UIView, held: inout TVPageTileHeading?) {
    guard let words, !words.isEmpty else {
      held?.isHidden = true
      return
    }
    let heading = held ?? TVPageTileHeading()
    if heading.superview == nil { host.addSubview(heading) }
    heading.text = words
    heading.isHidden = false
    held = heading
    host.setNeedsLayout()
  }

  /// `bounds` and `center`, not `frame`: the heading carries a transform while focused.
  func place(over art: CGRect) {
    let height = ceil(Self.textFont.lineHeight)
    bounds = CGRect(x: 0, y: 0, width: art.width, height: height)
    center = CGPoint(x: art.midX, y: art.minY - Self.gap - height / 2)
  }

  func setFocused(_ focused: Bool, lift: CGFloat, in coordinator: UIFocusAnimationCoordinator) {
    guard !isHidden else { return }
    coordinator.addCoordinatedAnimations({ [weak self] in
      self?.transform = focused ? CGAffineTransform(translationX: 0, y: -lift) : .identity
      self?.textColor = focused ? .label : .secondaryLabel
    })
  }
}
#endif
