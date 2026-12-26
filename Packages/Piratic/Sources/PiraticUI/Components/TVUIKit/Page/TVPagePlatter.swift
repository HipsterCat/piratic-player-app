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
  /// The score summaries' corners on every card (Sasha, 2026-12-26).
  static let cornerRadius: CGFloat = ScoreSummaryMetrics.cornerRadius

  /// The system rounds its card by a radius of its own, 20 pt on tvOS 27, with no public
  /// property for it. Set on the view that draws the card, ours holds for all of it: the clip,
  /// the white, the rim and the shadow, also as they grow under focus. The system puts its own
  /// back with every focus change (measured 2026-12-26), so a cell asks for layout with each:
  /// this runs before that frame is drawn.
  static func round(_ card: TVCardView) {
    guard let floating = floatingView(of: card),
          floating.value(forKey: "cornerRadius") as? CGFloat != cornerRadius else { return }
    floating.setValue(cornerRadius, forKey: "cornerRadius")
  }

  /// The corners the card shows at rest: ours, or where the system has no such setter its own.
  static func cornerRadius(of card: TVCardView) -> CGFloat {
    if floatingView(of: card) != nil { return cornerRadius }
    var radius = cornerRadius
    var layer = card.contentView.layer.superlayer
    while let current = layer, current !== card.layer {
      if current.masksToBounds { radius = max(radius, current.cornerRadius) }
      layer = current.superlayer
    }
    return radius
  }

  /// `_UIFloatingContentView`, by what it can do.
  private static func floatingView(of card: TVCardView) -> UIView? {
    var view = card.contentView.superview
    while let current = view, current !== card {
      if current.responds(to: NSSelectorFromString("setCornerRadius:")),
         current.responds(to: NSSelectorFromString("cornerRadius")) { return current }
      view = current.superview
    }
    return nil
  }

  /// White on a white page says nothing, so Increase Contrast gets the label's wash.
  static let restingFill = UIColor { traits in
    traits.accessibilityContrast == .high
      ? UIColor.label.resolvedColor(with: traits).withAlphaComponent(0.18)
      // Apple's 11 % leans on a colourful page; on our pale one it was no lighter than the page.
      : UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.11 : 0.6)
  }

  /// Focus on a card that has no system platter (score summaries): the same veil, plainly
  /// denser. White 16 % read weaker than the resting cards beside it on a light page.
  static let focusedVeil = UIColor { traits in
    UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.24 : 0.88)
  }

  /// Small marks with no edge of their own: a heading's count, a portrait still loading.
  static let quietFill = UIColor.label.withAlphaComponent(0.1)

  private static let edge = UIColor { traits in
    UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.05 : 0.45)
  }

  /// `view` is the floating content view, so the look moves with it. Under focus it steps
  /// aside for the system's white.
  static func dress(_ view: UIView, focused: Bool, fill: UIColor = restingFill) {
    view.backgroundColor = focused ? .clear : fill
    view.layer.borderWidth = focused ? 0 : 1
    resolveEdge(of: view)
  }

  /// A layer's colour does not follow the appearance: asked again from the cell's layout, which
  /// also runs once a cell made before it had a page is in one.
  static func resolveEdge(of view: UIView) {
    view.layer.borderColor = edge.resolvedColor(with: view.traitCollection).cgColor
  }
}

/// The shadow around a resting card, with the card's own area left empty. A sibling under the
/// card, because its content view clips. One stretched bitmap for all: a layer's shadow with
/// a mask is an offscreen pass per card. Focus hides it, the system draws its own.
@MainActor
final class TVPagePlatterShadow: UIImageView {
  private static let blur: CGFloat = 6
  private static let drop: CGFloat = 4
  private static let opacity: CGFloat = 0.07
  /// How far it reaches past the card.
  private static let reach: CGFloat = 32
  /// What a cell keeps on each side of its card for the lift.
  private static let focusRoom: CGFloat = 20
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
    TVPagePlatter.round(card)
    TVPagePlatter.resolveEdge(of: card.contentView)
    cornerRadius = TVPagePlatter.cornerRadius(of: card)
    card.contentView.layer.cornerRadius = cornerRadius
    let size = card.contentView.bounds.size
    // A card has at most its focus room around it. A row that lays its cells out again, animated,
    // first gives them a far larger frame: the card stretches to it, and the shadow with it.
    surround(cell.insetBy(dx: min((cell.width - size.width) / 2, Self.focusRoom),
                          dy: min((cell.height - size.height) / 2, Self.focusRoom)))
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
