#if os(tvOS)
//
//  TVPosterBadge.swift
//  PiraticUI
//
//  The scores in a poster's top corner, over the picture's own blur.
//
//  The blur is a still, made once per picture off the main thread: the poster drawn 40 px
//  wide, blurred and darkened, with the badge showing its own piece of it. A
//  `UIVisualEffectView` here would be sampled again on every frame of a scroll, by dozens of
//  badges at once, and the old boxes pay for that (Sasha asked for a blur without losing
//  smoothness, 2026-12-26). One opaque layer costs what the plain plate did.
//

import Accelerate
import UIKit

@MainActor
final class TVPageRatingChip: UIView {
  /// From the poster's edges (Sasha, 2026-12-26: half of the 16 it had).
  static let inset: CGFloat = 8

  /// A focused picture grows more than the frame that crops it: about 1.16 times to the frame's
  /// 1.11 (measured, tvOS 27.3, 2026-12-26), so the frame eats this share of the poster at each
  /// edge, and with it nearly all of `inset`. The badge steps in by as much. The Apple TVs
  /// without glass crop less (measured on tvOS 26.5).
  private static let focusCrop: CGFloat = DevicePower.drawsFlatLook ? 0.014 : 0.0215

  static func focusShift(in poster: CGSize) -> CGAffineTransform {
    CGAffineTransform(translationX: -poster.width * focusCrop, y: poster.height * focusCrop)
  }

  private let label = UILabel()
  /// The blur, or a plain dark plate until there is one. A leaf: it rounds its own picture,
  /// and the label over it needs no mask.
  private let backdrop = UIView()
  /// The scores' marks stand after the numbers, at the trailing edge.
  var marksTrail = false {
    didSet { label.textAlignment = marksTrail ? .right : .left }
  }

  /// The poster under the badge.
  var picture: UIImage? {
    didSet { if picture !== oldValue { frost() } }
  }

  override var isHidden: Bool {
    didSet { if oldValue, !isHidden { frost() } }
  }

  /// The numbers with their marks, one under another, as one string.
  func show(_ facts: [TVPageFact], fades: Bool = false) {
    if fades { label.fadeNextContents() }
    label.attributedText = facts.isEmpty ? nil : facts.stack(font: label.font, color: .white, marksTrail: marksTrail)
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backdrop.layer.cornerCurve = .continuous
    // The poster's corner, one inset further in.
    backdrop.layer.cornerRadius = TVUIKitPosterMetrics.cornerRadius - Self.inset
    backdrop.clipsToBounds = true
    addSubview(backdrop)
    label.translatesAutoresizingMaskIntoConstraints = false
    label.font = UIFont.preferredFont(forTextStyle: .caption1)
    label.adjustsFontForContentSizeCategory = true
    label.textColor = .white
    label.numberOfLines = 0
    addSubview(label)
    NSLayoutConstraint.activate([
      label.topAnchor.constraint(equalTo: topAnchor, constant: 4),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -4),
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10)
    ])
    setFrost(nil)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func layoutSubviews() {
    super.layoutSubviews()
    backdrop.frame = bounds
    placeFrost()
  }

  private func frost() {
    guard !isHidden, let picture, !UIAccessibility.isReduceTransparencyEnabled else { return setFrost(nil) }
    if let ready = TVPosterFrost.ready(for: picture) { return setFrost(ready) }
    setFrost(nil)
    Task { [weak self] in
      let made = await TVPosterFrost.make(for: picture)
      guard let self, self.picture === picture, !self.isHidden else { return }
      self.setFrost(made)
    }
  }

  private func setFrost(_ image: UIImage?) {
    backdrop.layer.contents = image?.cgImage
    backdrop.backgroundColor = image == nil
      ? UIColor.black.withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 0.85 : 0.6) : nil
    placeFrost()
  }

  /// The piece of the poster the badge covers. The picture fills the poster, so it is cut the
  /// same way here.
  private func placeFrost() {
    guard backdrop.layer.contents != nil, let picture, let host = superview?.bounds.size,
          let rect = Self.piece(of: picture.size, filling: host, under: frame) else { return }
    backdrop.layer.contentsRect = rect
  }

  /// `frame` in unit coordinates of a picture that fills `host`.
  static func piece(of picture: CGSize, filling host: CGSize, under frame: CGRect) -> CGRect? {
    guard picture.width > 0, picture.height > 0, host.width > 0, host.height > 0, !frame.isEmpty else { return nil }
    let scale = max(host.width / picture.width, host.height / picture.height)
    let drawn = CGSize(width: picture.width * scale, height: picture.height * scale)
    return CGRect(x: (frame.minX + (drawn.width - host.width) / 2) / drawn.width,
                  y: (frame.minY + (drawn.height - host.height) / 2) / drawn.height,
                  width: frame.width / drawn.width, height: frame.height / drawn.height)
  }
}

/// Posters blurred and darkened for their badges, kept as long as the posters themselves.
@MainActor
enum TVPosterFrost {
  private static let made = NSMapTable<UIImage, UIImage>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

  static func ready(for picture: UIImage) -> UIImage? { made.object(forKey: picture) }

  static func make(for picture: UIImage) async -> UIImage? {
    if let ready = ready(for: picture) { return ready }
    let frosted = await Task.detached(priority: .userInitiated) { blurred(picture) }.value
    if let frosted { made.setObject(frosted, forKey: picture) }
    return frosted
  }

  private nonisolated static let width = 40
  /// In pixels of the small picture: about 12 pt of blur on a 260 pt poster.
  private nonisolated static let kernel: UInt32 = 5
  /// White digits stay readable over a white poster.
  private nonisolated static let shade: CGFloat = 0.5

  nonisolated static func blurred(_ picture: UIImage) -> UIImage? {
    guard let source = picture.cgImage, source.width > 0, source.height > 0 else { return nil }
    let height = max(1, width * source.height / source.width)
    let bounds = CGRect(x: 0, y: 0, width: width, height: height)
    func canvas() -> CGContext? {
      CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    guard let small = canvas(), let soft = canvas(), let from = small.data, let to = soft.data else { return nil }
    small.setFillColor(gray: 0, alpha: 1)
    small.fill(bounds)
    small.interpolationQuality = .medium
    small.draw(source, in: bounds)
    var input = vImage_Buffer(data: from, height: vImagePixelCount(height), width: vImagePixelCount(width),
                              rowBytes: small.bytesPerRow)
    var output = vImage_Buffer(data: to, height: vImagePixelCount(height), width: vImagePixelCount(width),
                               rowBytes: soft.bytesPerRow)
    guard vImageTentConvolve_ARGB8888(&input, &output, nil, 0, 0, kernel, kernel, nil,
                                      vImage_Flags(kvImageEdgeExtend)) == kvImageNoError else { return nil }
    soft.setFillColor(gray: 0, alpha: shade)
    soft.fill(bounds)
    return soft.makeImage().map { UIImage(cgImage: $0) }
  }
}
#endif
