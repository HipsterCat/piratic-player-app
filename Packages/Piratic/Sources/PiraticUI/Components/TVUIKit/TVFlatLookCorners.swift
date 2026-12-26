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

  /// `lockup` is the poster view's `contentSize`: a square lockup (festivals) takes the
  /// same path as a cover and must not be cut to 2:3.
  static func poster(_ image: UIImage, lockup: CGSize = .zero) -> UIImage {
    guard DevicePower.drawsFlatLook else { return image }
    return rounded(image, aspect: aspect(of: lockup), radius: posterRadius)
  }

  static func still(_ image: UIImage) -> UIImage {
    guard DevicePower.drawsFlatLook else { return image }
    return rounded(image, aspect: CardAspect.landscape.ratio, radius: stillRadius)
  }

  /// The rounded copy made before for this picture, if any.
  static func cachedPoster(_ image: UIImage, lockup: CGSize) -> UIImage? {
    guard DevicePower.drawsFlatLook else { return image }
    return copy(of: image, size: shownFrame(of: image, aspect: aspect(of: lockup)).size)
  }

  /// `contentSize` includes the focus room, so its own ratio is only near the art's.
  private static func aspect(of lockup: CGSize) -> CGFloat {
    let square = lockup.height > 0 && lockup.width / lockup.height > 0.9
    return (square ? CardAspect.square : .poster).ratio
  }

  /// The copy lives as long as its picture does, so the artwork cache drops both together.
  private nonisolated(unsafe) static let copyKey = UnsafeMutableRawPointer.allocate(byteCount: 1, alignment: 1)

  /// One picture can stand in cards of two shapes: only a copy of this shape counts.
  private static func copy(of image: UIImage, size: CGSize) -> UIImage? {
    guard let copy = objc_getAssociatedObject(image, copyKey) as? UIImage,
          abs(copy.size.width - size.width) < 1, abs(copy.size.height - size.height) < 1 else { return nil }
    return copy
  }

  /// The part of `image` a card of `aspect` shows, on whole pixels in size.
  private static func shownFrame(of image: UIImage, aspect: CGFloat) -> CGRect {
    let size = image.size
    let scale = max(image.scale, 1)
    let width = (min(size.width, size.height * aspect) * scale).rounded() / scale
    let height = (min(size.height, size.width / aspect) * scale).rounded() / scale
    return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
  }

  /// The part of `image` that a card of `aspect` shows, its corners cut: the system fills
  /// the card, so a picture of another shape loses its sides (or its top and bottom), and
  /// corners cut at its own edges would go with them. Only that part, with no clear margins:
  /// with them the focus highlight kept the system's 6 pt corners and lit the ones cut here.
  static func rounded(_ image: UIImage, aspect: CGFloat, radius: CGFloat) -> UIImage {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return image }
    let frame = shownFrame(of: image, aspect: aspect)
    if let copy = copy(of: image, size: frame.size) { return copy }
    let drawn = TVUIKitTileArtwork.render(size: frame.size, scale: image.scale) { _ in
      UIBezierPath(roundedRect: CGRect(origin: .zero, size: frame.size),
                   cornerRadius: frame.width * radius).addClip()
      image.draw(in: CGRect(x: -frame.minX, y: -frame.minY, width: size.width, height: size.height))
    }
    objc_setAssociatedObject(image, copyKey, drawn, .OBJC_ASSOCIATION_RETAIN)
    return drawn
  }
}
#endif
