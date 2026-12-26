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

import UIKit

@MainActor
enum TVPagePlatter {
  static let cornerRadius: CGFloat = 12

  /// White on a white page says nothing, so Increase Contrast gets the label's wash.
  static let restingFill = UIColor { traits in
    traits.accessibilityContrast == .high
      ? UIColor.label.resolvedColor(with: traits).withAlphaComponent(0.18)
      : UIColor(white: 1, alpha: 0.11)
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

  init(cornerRadius: CGFloat = TVPagePlatter.cornerRadius) {
    super.init(frame: .zero)
    image = Self.image(cornerRadius: cornerRadius)
    isUserInteractionEnabled = false
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func surround(_ card: CGRect) {
    let wanted = card.insetBy(dx: -Self.reach, dy: -Self.reach)
    if frame != wanted { frame = wanted }
  }

  /// The card inside `cell`, without the room it keeps for its lift.
  func surround(_ cell: CGRect, room: NSDirectionalEdgeInsets) {
    surround(cell.inset(by: UIEdgeInsets(top: room.top, left: room.leading, bottom: room.bottom, right: room.trailing)))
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
      // Core Graphics' blur is twice the layer's radius.
      context.setShadow(offset: CGSize(width: 0, height: drop), blur: blur * 2,
                        color: UIColor.black.withAlphaComponent(opacity).cgColor)
      UIColor.black.setFill()
      card.fill()
    }.resizableImage(withCapInsets: UIEdgeInsets(top: cap, left: cap, bottom: cap, right: cap), resizingMode: .stretch)
    drawn[cornerRadius] = image
    return image
  }
}
#endif
