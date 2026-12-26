#if os(tvOS)
//
//  TVPagePlatter.swift
//  PiraticUI
//
//  What the page's cards wear at rest: Apple's see-through card, measured on the TV app's
//  «How to Watch» and «About» (Sasha's screenshots, 2026-12-26). In both appearances it is
//  a veil of white, a hairline a little lighter than the veil, and a soft shadow that stops
//  at the card's edge, so nothing dark shows through. The black wash we had in light looked dirty.
//

import TVUIKit
import UIKit

@MainActor
enum TVPagePlatter {
  /// At least this. Liquid Glass rounds the system's card by more (`cornerRadius(of:)`).
  static let cornerRadius: CGFloat = 12

  /// The corners the card shows. The system clips its platter by a radius of its own, 20 pt
  /// on tvOS 27 and no public property for it: our edge and shadow follow what it set.
  static func cornerRadius(of card: TVCardView) -> CGFloat {
    var radius = cornerRadius
    var layer = card.contentView.layer.superlayer
    while let current = layer, current !== card.layer {
      if current.masksToBounds { radius = max(radius, current.cornerRadius) }
      layer = current.superlayer
    }
    return radius
  }

  /// White on a white page says nothing, so Increase Contrast gets the label's wash.
  static let restingFill = UIColor { traits in
    traits.accessibilityContrast == .high
      ? UIColor.label.resolvedColor(with: traits).withAlphaComponent(0.18)
      : UIColor(white: 1, alpha: 0.11)
  }

  /// Focus on a card that has no system platter (score summaries): the same veil, plainly
  /// denser. White 16 % read weaker than the resting cards beside it on a light page.
  static let focusedVeil = UIColor { traits in
    UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.24 : 0.55)
  }

  /// Small marks with no edge of their own: a heading's count, a portrait still loading.
  static let quietFill = UIColor.label.withAlphaComponent(0.1)

  /// `view` is the floating content view, so the look moves with it. Under focus it steps
  /// aside for the system's white.
  static func dress(_ view: UIView, focused: Bool, fill: UIColor = restingFill) {
    view.backgroundColor = focused ? .clear : fill
    view.layer.borderWidth = 1
    view.layer.borderColor = UIColor(white: 1, alpha: focused ? 0 : 0.05).cgColor
  }
}

/// The shadow around a resting card, with the card's own area left empty. A sibling under the
/// card, because its content view clips. One stretched bitmap for all: a layer's shadow with
/// a mask is an offscreen pass per card. Focus hides it, the system draws its own.
@MainActor
final class TVPagePlatterShadow: UIImageView {
  private static let blur: CGFloat = 7
  private static let drop: CGFloat = 8
  private static let opacity: CGFloat = 0.16
  /// How far it reaches past the card.
  private static let reach: CGFloat = 32
  private static var drawn: [CGFloat: UIImage] = [:]

  private var cornerRadius: CGFloat {
    didSet { if cornerRadius != oldValue { image = Self.image(cornerRadius: cornerRadius) } }
  }

  init(cornerRadius: CGFloat = TVPagePlatter.cornerRadius) {
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
    image = Self.image(cornerRadius: cornerRadius)
    isUserInteractionEnabled = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func surround(_ card: CGRect) {
    let wanted = card.insetBy(dx: -Self.reach, dy: -Self.reach)
    if frame != wanted { frame = wanted }
  }

  /// By the card's own size and corners, in the middle of `cell`, where the system rests it.
  /// Not by the cell's recipe: a cell set up before the recipe was measured has no room in
  /// it, and its shadow stood 20 pt outside the card. Nor by the content view's place, which
  /// the system settles only after the cell's layout.
  func surround(_ card: TVCardView, in cell: CGRect) {
    card.layoutIfNeeded()
    cornerRadius = TVPagePlatter.cornerRadius(of: card)
    card.contentView.layer.cornerRadius = cornerRadius
    let size = card.contentView.bounds.size
    surround(cell.insetBy(dx: (cell.width - size.width) / 2, dy: (cell.height - size.height) / 2))
  }

  private static func image(cornerRadius: CGFloat) -> UIImage {
    if let image = drawn[cornerRadius] { return image }
    let cap = reach + cornerRadius * 2
    let side = cap * 2 + 1
    let bounds = CGRect(x: 0, y: 0, width: side, height: side)
    let card = UIBezierPath(roundedRect: bounds.insetBy(dx: reach, dy: reach), cornerRadius: cornerRadius)
    let image = UIGraphicsImageRenderer(size: bounds.size).image { renderer in
      let context = renderer.cgContext
      context.addRect(bounds)
      context.addPath(card.cgPath)
      context.clip(using: .evenOdd)
      // The card itself is drawn above the picture and only its shadow falls in: its fill
      // would leave a dark line along the smoothed edge of the hole.
      let away = side * 2
      // Core Graphics' blur is twice the layer's radius.
      context.setShadow(offset: CGSize(width: 0, height: drop + away), blur: blur * 2,
                        color: UIColor.black.withAlphaComponent(opacity).cgColor)
      context.translateBy(x: 0, y: -away)
      UIColor.black.setFill()
      card.fill()
    }.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
    drawn[cornerRadius] = image
    return image
  }
}
#endif
