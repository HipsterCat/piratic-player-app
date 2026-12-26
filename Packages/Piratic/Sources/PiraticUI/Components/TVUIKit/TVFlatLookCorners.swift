#if os(tvOS)
//
//  TVFlatLookCorners.swift
//  PiraticUI
//
//  Round corners drawn into a card's picture on the Apple TVs that tvOS 26 leaves on the
//  flat look (`DevicePower.drawsFlatLook`). There the system rounds a poster by 6 pt, not
//  the 20 pt of Liquid Glass, and a wide still sometimes by nothing after focus leaves it
//  (tvOS 26.5 simulator, 2026-12-26). The focus shadow follows the picture's own outline,
//  so a rounded picture is all it takes: no mask, no transform, no second view.
//  Adapter, see `docs/engineering/adapters.md`. Elsewhere pictures pass through untouched.
//

import ObjectiveC
import UIKit

enum TVFlatLookCorners {
  /// Corner radius as a part of the drawn width, since a picture is decoded larger than its
  /// card: 14 pt on a 264 pt poster, 12 pt on a 410 pt still (`stillCornerRadius`).
  private static let posterRadius: CGFloat = 14 / 264
  private static let stillRadius: CGFloat = 12 / 410

  static func poster(_ image: UIImage) -> UIImage {
    guard DevicePower.drawsFlatLook else { return image }
    return rounded(image, aspect: CardAspect.poster.ratio, radius: posterRadius)
  }

  static func still(_ image: UIImage) -> UIImage {
    guard DevicePower.drawsFlatLook else { return image }
    return rounded(image, aspect: CardAspect.landscape.ratio, radius: stillRadius)
  }

  /// The rounded copy made before for this picture, if any.
  static func cachedPoster(_ image: UIImage) -> UIImage? {
    DevicePower.drawsFlatLook ? copy(of: image) : image
  }

  /// The copy lives as long as its picture does, so the artwork cache drops both together.
  private nonisolated(unsafe) static let copyKey = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)

  private static func copy(of image: UIImage) -> UIImage? {
    objc_getAssociatedObject(image, copyKey) as? UIImage
  }

  /// The part of `image` that a card of `aspect` shows, its corners cut: the system fills
  /// the card, so a picture of another shape loses its sides (or its top and bottom), and
  /// corners cut at its own edges would go with them. Only that part, with no clear margins:
  /// with them the focus highlight kept the system's 6 pt corners and lit the ones cut here.
  static func rounded(_ image: UIImage, aspect: CGFloat, radius: CGFloat) -> UIImage {
    if let copy = copy(of: image) { return copy }
    let size = image.size
    guard size.width > 0, size.height > 0 else { return image }
    let shown = CGSize(width: min(size.width, size.height * aspect),
                       height: min(size.height, size.width / aspect))
    let frame = CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2,
                       width: shown.width, height: shown.height)
    let canvas = CGSize(width: (shown.width * image.scale).rounded() / image.scale,
                        height: (shown.height * image.scale).rounded() / image.scale)
    let drawn = TVUIKitTileArtwork.render(size: canvas, scale: image.scale) { _ in
      UIBezierPath(roundedRect: CGRect(origin: .zero, size: canvas),
                   cornerRadius: canvas.width * radius).addClip()
      image.draw(in: CGRect(x: -frame.minX, y: -frame.minY, width: size.width, height: size.height))
    }
    objc_setAssociatedObject(image, copyKey, drawn, .OBJC_ASSOCIATION_RETAIN)
    return drawn
  }
}
#endif
