#if os(tvOS)
//
//  TVUIKitTileArtwork.swift
//  PiraticUI
//
//  Solid-tint + SF Symbol artwork for tiles that have no photograph behind them:
//  genre / category rails, and the panel a media-item cell shows while its still
//  is in flight. `TVMediaItemContentConfiguration` only takes a `UIImage`, so a
//  "coloured placeholder" has to be a real drawn image rather than a background view.
//

import Synchronization
import SwiftUI
import UIKit

public enum TVUIKitTileArtwork {
  /// 16:9, the shape `TVMediaItemContentConfiguration.wideCell()` renders.
  public static let wideSize = CGSize(width: 640, height: 360)

  /// Tile colours. Deliberately the system palette — these read as tinted artwork on a
  /// TV rather than as brand colour, and they are what the TVUIKit gallery shows.
  public static let palette: [UIColor] = [
    .systemRed, .systemOrange, .systemYellow, .systemGreen,
    .systemTeal, .systemBlue, .systemIndigo, .systemPurple, .systemPink
  ]

  /// Same name → same colour, across launches. `String.hashValue` is seeded per
  /// process, so a genre would change colour every cold start if we used it.
  public static func tint(for name: String) -> UIColor {
    palette[Int(stableHash(name) % UInt64(palette.count))]
  }

  /// How the tint is laid down.
  public enum Style: Hashable, Sendable {
    /// One flat fill, glyph centred.
    case flat
    /// A diagonal wash from a lighter tint (top-leading) to a deeper one
    /// (bottom-trailing), glyph toward the trailing edge — genre and category tiles.
    case gradient
  }

  public static func wide(tint: UIColor, symbol: String?, style: Style = .flat) -> UIImage {
    image(tint: tint, symbol: symbol, size: wideSize, style: style)
  }

  /// A flat tint with a centred glyph, cached per (tint, symbol, size, corners,
  /// appearance) — a rail re-drawing this on every cell reuse is a renderer pass per
  /// scroll tick.
  ///
  /// `traits` resolves a dynamic tint: a `.quaternaryLabel` drawn into a bitmap keeps
  /// whatever appearance was current at draw time, which from a layout probe is light —
  /// near-white panels on a dark page. `cornerRadius` bakes the rounding in for a host
  /// that rounds real art but not this one (`TVPosterView`).
  public static func image(tint: UIColor,
                           symbol: String?,
                           size: CGSize,
                           cornerRadius: CGFloat = 0,
                           fillAlpha: CGFloat = 0.85,
                           style: Style = .flat,
                           glyphColor: UIColor? = nil,
                           traits: UITraitCollection? = nil) -> UIImage {
    let traits = traits ?? .current
    let resolved = tint.resolvedColor(with: traits)
    let ink = (glyphColor ?? UIColor.label.withAlphaComponent(0.9)).resolvedColor(with: traits)
    let key = "\(resolved.hashValue)-\(symbol ?? "-")-\(Int(size.width))x\(Int(size.height))-r\(Int(cornerRadius))-a\(fillAlpha)-\(style)-g\(ink.hashValue)-\(traits.userInterfaceStyle.rawValue)" as NSString
    if let cached = cachedImage(for: key) { return cached }

    let bounds = CGRect(origin: .zero, size: size)
    let drawn = render(size: size) { context in
      if cornerRadius > 0 {
        UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).addClip()
      }
      switch style {
      case .flat:
        context.setFillColor(resolved.withAlphaComponent(fillAlpha).cgColor)
        context.fill(bounds)
      case .gradient:
        let colors = [shade(resolved, brightness: 1.25), shade(resolved, brightness: 0.55)]
          .map { $0.withAlphaComponent(fillAlpha).cgColor } as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
          context.drawLinearGradient(gradient, start: .zero,
                                     end: CGPoint(x: size.width, y: size.height), options: [])
        }
      }
      guard let symbol else { return }
      let config = UIImage.SymbolConfiguration(
        pointSize: min(size.width, size.height) * (style == .gradient ? 0.42 : 0.32),
        weight: .semibold
      )
      guard let glyph = UIImage(systemName: symbol, withConfiguration: config)?
          .withTintColor(ink, renderingMode: .alwaysOriginal)
      else { return }
      let x = style == .gradient
        ? size.width - glyph.size.width - size.height * 0.14
        : (size.width - glyph.size.width) / 2
      glyph.draw(at: CGPoint(x: x, y: (size.height - glyph.size.height) / 2))
    }
    remember(drawn, for: key)
    return drawn
  }

  /// Neutral panel for a still that has not arrived (or does not exist) — same shape as
  /// the artwork it stands in for, so the cell never resizes when the image lands.
  ///
  /// A twelfth of the label colour: a quiet panel on either appearance. tvOS's label
  /// hierarchy in dark mode is *bright* all the way down — `.quaternaryLabel` resolves
  /// to (220, 220, 220) there — so a label-tier colour at its own alpha reads as a
  /// white card on a dark page, not as an empty slot.
  /// A person with no photo: initials on a solid disc, as a plain image — not the
  /// system monogram lockup (that paints a white plate and lifts itself). Label-tier
  /// fills wash out on tvOS (secondaryLabel on white@0.16, or light gray on glass).
  /// Solid mid/dark discs with high-contrast ink stay readable on light and dark,
  /// matching the search person cards.
  public static func monogram(name: String, diameter: CGFloat, traits: UITraitCollection? = nil,
                              photoURL: URL? = nil) -> UIImage {
    let traits = traits ?? .current
    let initials = PersonInitials.of(name)
    let size = CGSize(width: diameter, height: diameter)
    let dark = traits.userInterfaceStyle == .dark
    // Solid fills, not label@alpha. Dark page: charcoal disc + white letters.
    // Light page: medium gray disc + near-black letters. No white plate.
    let colors = photoURL.flatMap(Artwork.colors(for:))
    let fill: UIColor
    if let palette = colors?.backdrop() {
      let tint = ArtworkColors.RGB.average([palette.topLeading, palette.topTrailing,
                                            palette.bottomLeading, palette.bottomTrailing])
      fill = UIColor(red: tint.red, green: tint.green, blue: tint.blue, alpha: 1)
    } else {
      fill = dark ? UIColor(white: 0.22, alpha: 1) : UIColor(white: 0.62, alpha: 1)
    }
    let ink = dark || colors != nil ? UIColor.white : UIColor(white: 0.08, alpha: 1)
    let font = UIFont.systemFont(ofSize: diameter * 0.36, weight: .semibold)
    let paletteKey = colors?.rawValue ?? ""
    let key = "mono-v2-\(initials)-\(Int(diameter))-\(dark ? "d" : "l")-\(paletteKey)" as NSString
    if let cached = cachedImage(for: key) { return cached }
    let drawn = render(size: size) { _ in
      fill.setFill()
      UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()
      let text = initials.uppercased() as NSString
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink]
      let box = text.size(withAttributes: attributes)
      text.draw(at: CGPoint(x: (size.width - box.width) / 2, y: (size.height - box.height) / 2),
                withAttributes: attributes)
    }
    remember(drawn, for: key)
    return drawn
  }

  /// Logo mark drawn over a focus background — both authored at the still's 16:9 size
  /// in `Media.xcassets/tv`. Used while the channel tile is focused.
  public static func channelMark(_ mark: UIImage, on background: UIImage) -> UIImage {
    let size = background.size
    guard size.width > 0, size.height > 0 else { return background }
    return render(size: size, scale: max(background.scale, mark.scale)) { _ in
      background.draw(in: CGRect(origin: .zero, size: size))
      mark.draw(in: CGRect(origin: .zero, size: size))
    }
  }

  /// Logo mark on the channel's plate colour — the at-rest look for mark+focus-BG logos.
  public static func channelMark(_ mark: UIImage, onPlate plate: UIColor,
                                 size: CGSize = wideSize,
                                 traits: UITraitCollection? = nil) -> UIImage {
    let resolved = plate.resolvedColor(with: traits ?? .current)
    return render(size: size, scale: mark.scale) { _ in
      resolved.setFill()
      UIRectFill(CGRect(origin: .zero, size: size))
      mark.draw(in: CGRect(origin: .zero, size: size))
    }
  }

  /// A logo on a tile of another shape: the picture whole, as tall (or as wide) as the
  /// tile, centred, and each side carried out to the edge by the picture's own outermost
  /// column (or row). A TV channel's 4:3 card has its mark on a plate of its own colour,
  /// often a gradient; stretching that edge outward keeps it one plate on the 16:9 still,
  /// where a crop cut the mark and black bars read as a picture in a frame.
  ///
  /// Drawn at the picture's own resolution through `render`, so the bitmap is the
  /// BGRA format the system focus effect expects.
  ///
  /// A logo with nothing around it (a transparent PNG, as IPTV playlists bring) has no
  /// edge to carry out — stretching it smeared the mark's outer strokes into streaks over a
  /// grey slab. It goes on a plate chosen from the mark (`ChannelLogoPlate`), set in with a
  /// margin, as UHF does (Sasha 2026-12-17).
  public static func letterboxed(_ image: UIImage, aspectRatio: CGFloat) -> UIImage {
    // A one-colour mark (a template) in the ink its plate is chosen for, not in the page's.
    let image = image.withRenderingMode(.alwaysOriginal)
    let source = image.size
    guard source.width > 0, source.height > 0, aspectRatio > 0 else { return image }
    if let cgImage = image.cgImage, let plate = ChannelLogoPlate.plate(for: cgImage) {
      return plated(image, on: plate, aspectRatio: aspectRatio)
    }
    let canvas = source.width / source.height < aspectRatio
      ? CGSize(width: (source.height * aspectRatio).rounded(), height: source.height)
      : CGSize(width: source.width, height: (source.width / aspectRatio).rounded())
    let frame = CGRect(x: ((canvas.width - source.width) / 2).rounded(),
                       y: ((canvas.height - source.height) / 2).rounded(),
                       width: source.width, height: source.height)
    let flat = image.cgImage.flatMap { ChannelLogoPlate.flatEdge(of: $0, columns: frame.minX > 0) }
    return render(size: canvas, scale: image.scale) { _ in
      if let flat {
        UIColor(red: flat.red, green: flat.green, blue: flat.blue, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: canvas))
      } else if let cgImage = image.cgImage {
        let pixels = CGSize(width: cgImage.width, height: cgImage.height)
        let edges: [(CGRect, CGRect)] = frame.minX > 0
          ? [(CGRect(x: 0, y: 0, width: 1, height: pixels.height),
              CGRect(x: 0, y: frame.minY, width: frame.minX + 1, height: frame.height)),
             (CGRect(x: pixels.width - 1, y: 0, width: 1, height: pixels.height),
              CGRect(x: frame.maxX - 1, y: frame.minY, width: canvas.width - frame.maxX + 1, height: frame.height))]
          : [(CGRect(x: 0, y: 0, width: pixels.width, height: 1),
              CGRect(x: frame.minX, y: 0, width: frame.width, height: frame.minY + 1)),
             (CGRect(x: 0, y: pixels.height - 1, width: pixels.width, height: 1),
              CGRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: canvas.height - frame.maxY + 1))]
        for (strip, target) in edges where target.width > 0 && target.height > 0 {
          guard let edge = cgImage.cropping(to: strip) else { continue }
          UIImage(cgImage: edge).draw(in: target)
        }
      }
      image.draw(in: frame)
    }
  }

  /// A programme's picture at the tile's shape: cropped to fill it, or whole on its own
  /// plain ground when the crop would cut a logo (`ChannelLogoPlate.groundOfCutMark`).
  public static func overArtwork(_ image: UIImage, aspectRatio: CGFloat) -> UIImage {
    guard let cgImage = image.cgImage, cgImage.width > 0, cgImage.height > 0 else { return image }
    let width = CGFloat(cgImage.width), height = CGFloat(cgImage.height)
    if let ground = ChannelLogoPlate.groundOfCutMark(in: cgImage, aspectRatio: aspectRatio) {
      let canvas = CGSize(width: (image.size.height * aspectRatio).rounded(), height: image.size.height)
      return render(size: canvas, scale: image.scale) { _ in
        UIColor(red: ground.red, green: ground.green, blue: ground.blue, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: canvas))
        image.draw(in: CGRect(x: (canvas.width - image.size.width) / 2, y: 0,
                              width: image.size.width, height: image.size.height))
      }
    }
    let crop = width / height < aspectRatio
      ? CGRect(x: 0, y: (height - width / aspectRatio) / 2, width: width, height: width / aspectRatio)
      : CGRect(x: (width - height * aspectRatio) / 2, y: 0, width: height * aspectRatio, height: height)
    guard let cropped = cgImage.cropping(to: crop.integral) else { return image }
    return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
  }

  /// A transparent logo set into its plate: the plate fills the tile, the mark keeps
  /// `ChannelLogoPlate`'s margins. The canvas is at least the tile's size in pixels so a
  /// small logo is not drawn into a small bitmap.
  static func plated(_ image: UIImage, on plate: ChannelLogoPlate.Color, aspectRatio: CGFloat) -> UIImage {
    let source = image.size
    let fitWidth = source.width / (1 - 2 * ChannelLogoPlate.horizontalInset)
    let fitHeight = source.height / (1 - 2 * ChannelLogoPlate.verticalInset)
    let height = max(fitHeight, fitWidth / aspectRatio, wideSize.height)
    let canvas = CGSize(width: (height * aspectRatio).rounded(), height: height.rounded())
    let frame = ChannelLogoPlate.markFrame(for: source, in: canvas)
    return render(size: canvas, scale: 1) { _ in
      UIColor(red: plate.red, green: plate.green, blue: plate.blue, alpha: 1).setFill()
      UIRectFill(CGRect(origin: .zero, size: canvas))
      image.draw(in: frame)
    }
  }

  /// A service's card (`BrandPlate`), as `BrandPlateView` draws it elsewhere.
  static func brandPlate(_ plate: BrandPlate, traits: UITraitCollection) -> UIImage {
    let colors = plate.wash(isDark: traits.userInterfaceStyle == .dark).colors.map { UIColor($0).cgColor }
    let source = UIImage(named: plate.mark, in: .module, compatibleWith: traits)
    let mark = source?.renderingMode == .alwaysTemplate
      ? source?.withTintColor(.white, renderingMode: .alwaysOriginal) : source
    return render(size: wideSize) { context in
      if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray,
                                   locations: [0, 1]) {
        context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: wideSize.width, y: wideSize.height),
                                   options: [])
      }
      if let mark { TVUIKitCollectionFan.draw(mark, aspectFitIn: plate.markFrame(in: wideSize)) }
    }
  }

  /// The plate under a tile with no picture yet: the
  /// system's own waiting tiles, `systemGray4` in light and `systemGray5` in dark (read off
  /// Settings › Screen Saver, Sasha's screenshots, 2026-12-26; tvOS does not offer the names).
  /// Opaque, always: the system's card shadow shows through a wash of the label.
  public static func quietFill(traits: UITraitCollection? = nil) -> UIColor {
    (traits ?? .current).userInterfaceStyle == .dark
      ? UIColor(red: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1)
      : UIColor(red: 209 / 255, green: 209 / 255, blue: 214 / 255, alpha: 1)
  }

  /// Tertiary-weight ink for the SF Symbol on a quiet plate.
  public static func quietGlyph(traits: UITraitCollection? = nil) -> UIColor {
    let traits = traits ?? .current
    let dark = traits.userInterfaceStyle == .dark
    return (dark ? UIColor(white: 1.0, alpha: 0.35) : UIColor(white: 0.0, alpha: 0.35))
      .resolvedColor(with: traits)
  }

  /// An episode still nobody has, or that has not come yet: `posterPlate` without a name
  /// (the line under the tile has it) or a hairline (the system rounds the still's corners).
  public static func episodePlate(size: CGSize = wideSize, traits: UITraitCollection? = nil) -> UIImage {
    posterPlate(size: size, drawsRim: false, traits: traits)
  }

  /// Empty YouTube trailer tile: quiet plate + YouTube logo — not an SF Symbol
  /// that reads as another kind of empty still (Sasha, 2026-11-14).
  public static func youTubeStill(size: CGSize = wideSize,
                                  cornerRadius: CGFloat = 0,
                                  traits: UITraitCollection? = nil) -> UIImage {
    let traits = traits ?? .current
    let fill = quietFill(traits: traits)
    let key = "yt-still-\(Int(size.width))x\(Int(size.height))-r\(Int(cornerRadius))-\(traits.userInterfaceStyle.rawValue)" as NSString
    if let cached = cachedImage(for: key) { return cached }
    let logo = UIImage(named: "youtube-play", in: .module, with: nil)
    let bounds = CGRect(origin: .zero, size: size)
    let drawn = render(size: size) { _ in
      if cornerRadius > 0 {
        UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).addClip()
      }
      fill.setFill()
      UIBezierPath(rect: bounds).fill()
      guard let logo else { return }
      let maxWidth = size.width * 0.36
      let aspect = logo.size.height > 0 ? logo.size.width / logo.size.height : 28.57 / 20
      let width = maxWidth
      let height = width / aspect
      logo.draw(in: CGRect(x: (size.width - width) / 2,
                           y: (size.height - height) / 2,
                           width: width, height: height))
    }
    remember(drawn, for: key)
    return drawn
  }

  /// A poster nobody has, or that has not come yet: `ArtworkPlate` as a bitmap, the same
  /// stand-in iPhone, iPad and Mac show (Sasha, 2026-12-25) — its gradient, or the cover's
  /// own colours once a launch has seen them, a hairline, and the name in the middle.
  /// A blank `title` draws the bare plate. Same size as the art, so the lockup's focus
  /// envelope does not change when a real poster lands.
  public static func posterPlate(title: String = "",
                                 colors: ArtworkColors? = nil,
                                 size: CGSize,
                                 cornerRadius: CGFloat = 0,
                                 drawsRim: Bool = true,
                                 traits: UITraitCollection? = nil) -> UIImage {
    let traits = traits ?? .current
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let dark = traits.userInterfaceStyle == .dark
    let highContrast = traits.accessibilityContrast == .high
    let key = plateKey(title: title, colors: colors, size: size, cornerRadius: cornerRadius, drawsRim: drawsRim,
                       traits: traits)
    if let cached = cachedImage(for: key) { return cached }

    let bounds = CGRect(origin: .zero, size: size)
    let drawn = render(size: size) { context in
      if cornerRadius > 0 {
        UIBezierPath(roundedRect: bounds, cornerRadius: cornerRadius).addClip()
      }
      if let mesh = colors.flatMap({ colorWash($0, highContrast: highContrast) }) {
        context.interpolationQuality = .high
        // A little past the edges: scaling up softens the outermost pixels.
        mesh.draw(in: bounds.insetBy(dx: -size.width / 24, dy: -size.height / 24))
      } else {
        let stops = ArtworkPlate.stops(dark: dark)
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                     colors: stops.map { UIColor($0.color).cgColor } as CFArray,
                                     locations: stops.map(\.location)) {
          context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: size.height),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
      }
      // `piraticGlassRim`, a hair wider: a TV is watched from across the room.
      if drawsRim {
        let rim = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                               cornerRadius: max(cornerRadius - 0.5, 0))
        rim.lineWidth = 1
        UIColor(white: dark ? 1 : 0, alpha: 0.18).setStroke()
        rim.stroke()
      }

      guard !trimmed.isEmpty else { return }
      let ink = colors != nil ? UIColor.white : UIColor(white: dark ? 1 : 0, alpha: 0.6)
      drawPlateTitle(trimmed, ink: ink, in: bounds)
    }
    remember(drawn, for: key)
    return drawn
  }

  /// `posterPlate` where it has been drawn already.
  static func drawnPosterPlate(title: String, colors: ArtworkColors?, size: CGSize, cornerRadius: CGFloat,
                               traits: UITraitCollection) -> UIImage? {
    cachedImage(for: plateKey(title: title, colors: colors, size: size, cornerRadius: cornerRadius, traits: traits))
  }

  private static func plateKey(title: String, colors: ArtworkColors?, size: CGSize, cornerRadius: CGFloat,
                               drawsRim: Bool = true, traits: UITraitCollection) -> NSString {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let look = (traits.userInterfaceStyle == .dark ? "d" : "l") + (traits.accessibilityContrast == .high ? "h" : "")
      + (drawsRim ? "" : "-bare")
    return "plate-v2-\(name)-\(colors?.rawValue ?? "-")-\(Int(size.width))x\(Int(size.height))-r\(Int(cornerRadius))-\(look)" as NSString
  }

  /// The name as `ArtworkPlateTitle` sets it: semibold, centred, up to `maxLines`, always
  /// one size — a long name is cut on its last line, never shrunk (Sasha, 2026-12-25).
  private static func drawPlateTitle(_ title: String, ink: UIColor, in bounds: CGRect) {
    let area = bounds.insetBy(dx: bounds.width * 0.08, dy: bounds.width * 0.08)
    let font = UIFont.systemFont(ofSize: max(bounds.width * 0.11, 14), weight: .semibold)
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    // Not `.byTruncatingTail`: that lays the whole name on one line («Звёздный путь: Ст…»).
    // `.truncatesLastVisibleLine` below puts the ellipsis on the last line.
    paragraph.lineBreakMode = .byWordWrapping
    // Only a word wider than the plate gets hyphens: elsewhere whole words read better.
    let title = title.split(separator: " ").map { word in
      let wide = (String(word) as NSString).size(withAttributes: [.font: font]).width > area.width
      return wide ? softHyphenated(String(word)) : String(word)
    }.joined(separator: " ")
    let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink,
                                                     .paragraphStyle: paragraph]
    let limit = min(ceil(font.lineHeight * CGFloat(ArtworkPlateTitle.maxLines)) + 1, area.height)
    let needed = (title as NSString).boundingRect(
      with: CGSize(width: area.width, height: .greatestFiniteMagnitude),
      options: .usesLineFragmentOrigin, attributes: attributes, context: nil).height
    let height = min(ceil(needed), limit)
    (title as NSString).draw(
      with: CGRect(x: area.minX, y: bounds.midY - height / 2, width: area.width, height: height),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: attributes, context: nil)
  }

  /// `word` with a soft hyphen at every place it may be broken. Not the paragraph's
  /// `hyphenationFactor`: with the system in English it broke Russian words with no hyphen
  /// (tvOS 27.3 simulator, 2026-12-25), and iPhone shows one.
  static func softHyphenated(_ word: String) -> String {
    let cyrillic = word.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    let locale = Locale(identifier: cyrillic ? "ru" : "en") as CFLocale
    let source = word as CFString
    let result = NSMutableString(string: word)
    let whole = CFRange(location: 0, length: CFStringGetLength(source))
    var index = whole.length
    while index > 0 {
      index = CFStringGetHyphenationLocationBeforeIndex(source, index, whole, 0, locale, nil)
      // From the end, so the places still to come do not move. `kCFNotFound` is -1.
      if index > 0 { result.insert("\u{00AD}", at: index) }
    }
    return result as String
  }

  /// `ArtworkColorMesh` at `titledBrightness` as a small bitmap to scale up: the four
  /// corner colours mixed across it. A `MeshGradient` needs a SwiftUI render per cover.
  private static func colorWash(_ colors: ArtworkColors, highContrast: Bool) -> UIImage? {
    let brightness = ArtworkColorMesh.titledBrightness * (highContrast ? 0.65 : 1)
    let toned = colors.backdrop(brightness: brightness)
    let width = 24, height = 36
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      let v = Double(y) / Double(height - 1)
      for x in 0..<width {
        let u = Double(x) / Double(width - 1)
        func mix(_ channel: KeyPath<ArtworkColors.RGB, Double>) -> UInt8 {
          let top = toned.topLeading[keyPath: channel] * (1 - u) + toned.topTrailing[keyPath: channel] * u
          let bottom = toned.bottomLeading[keyPath: channel] * (1 - u) + toned.bottomTrailing[keyPath: channel] * u
          return UInt8((min(max(top * (1 - v) + bottom * v, 0), 1) * 255).rounded())
        }
        let offset = (y * width + x) * 4
        pixels[offset] = mix(\.red)
        pixels[offset + 1] = mix(\.green)
        pixels[offset + 2] = mix(\.blue)
      }
    }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: space,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: true,
                              intent: .defaultIntent)
    else { return nil }
    return UIImage(cgImage: image)
  }

  public static func placeholder(size: CGSize = wideSize,
                                 cornerRadius: CGFloat = 0,
                                 traits: UITraitCollection? = nil) -> UIImage {
    image(tint: quietFill(traits: traits), symbol: nil, size: size, cornerRadius: cornerRadius,
          fillAlpha: 1, traits: traits)
  }

  /// Draws `size` points into a 32-bit BGRA, premultiplied sRGB bitmap at the screen's
  /// scale, origin top-left as in UIKit, and returns it as an image.
  ///
  /// Not `UIGraphicsImageRenderer`: it picks the bitmap format from what is drawn, and
  /// content with no colour in it — the placeholder, the monogram — came back as grey
  /// with alpha, two bytes a pixel (measured on the CI tvOS 27.2 simulator,
  /// 2026-10-02). The focus effect `TVPosterView` and `adjustsImageWhenAncestorFocused`
  /// put on an image reads it as ARGB8888 regardless and ran off the end of the
  /// placeholder: EXC_BAD_ACCESS in `vImageConvert_ARGB8888toPlanar8` under
  /// `TVPosterView(image:)`, from the poster probe in `TVPageCellMetrics`.
  /// `TVUIKitTileArtworkTests` checks the format.
  static func render(size: CGSize, scale: CGFloat? = nil, _ draw: (CGContext) -> Void) -> UIImage {
    let scale = scale ?? UIGraphicsImageRendererFormat.preferred().scale
    let width = max(Int((size.width * scale).rounded(.up)), 1)
    let height = max(Int((size.height * scale).rounded(.up)), 1)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height,
                                  bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                    | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return UIImage() }
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)
    UIGraphicsPushContext(context)
    draw(context)
    UIGraphicsPopContext()
    guard let image = context.makeImage() else { return UIImage() }
    return UIImage(cgImage: image, scale: scale, orientation: .up)
  }

  /// Behind a lock rather than on the main actor: `TVUIKitMediaItem` builds tinted tiles
  /// off it.
  private static let cache = Mutex(NSCache<NSString, UIImage>())

  private static func cachedImage(for key: NSString) -> UIImage? {
    cache.withLock { [key = key as String] in $0.object(forKey: key as NSString) }
  }

  private static func remember(_ image: UIImage, for key: NSString) {
    cache.withLock { [key = key as String] in $0.setObject(image, forKey: key as NSString) }
  }

  /// The same hue at a scaled brightness, for the two ends of a gradient tile.
  private static func shade(_ color: UIColor, brightness factor: CGFloat) -> UIColor {
    var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
    guard color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) else { return color }
    return UIColor(hue: hue, saturation: saturation, brightness: min(brightness * factor, 1), alpha: alpha)
  }

  /// FNV-1a over UTF-8 — stable across processes and platforms.
  private static func stableHash(_ value: String) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in value.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x100_0000_01b3
    }
    return hash
  }
}
#endif
