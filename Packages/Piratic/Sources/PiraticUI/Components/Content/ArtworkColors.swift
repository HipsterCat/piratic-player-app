//
//  ArtworkColors.swift
//  PiraticUI
//
//  The four quadrant colours the worker sends with a poster, backdrop or cover
//  (`X-Piratic-Colors: tl,tr,bl,br`, piratic-watch src/imagecolors.js), and the mesh they
//  draw. Plex's UltraBlur works the same way (four corner colours from the server, the
//  gradient drawn by the client): a background in the picture's colours costs a 3×3
//  `MeshGradient` — one GPU pass, no bitmap, no blur — and is known the moment the picture
//  is (Sasha, 2026-12-03).
//

import SwiftUI

public struct ArtworkColors: Hashable, Sendable, RawRepresentable {
  /// The response header carrying them.
  public static let header = "X-Piratic-Colors"
  /// Settings › Appearance › «Фон детальной страницы» = «Цвета картинки» (the app's
  /// `ArtworkColorBackdropPreference`). The coloured stand-ins for loading pictures do
  /// not depend on it.
  public static let preferenceKey = "artwork.colorBackdrop"

  public struct RGB: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
      self.red = red
      self.green = green
      self.blue = blue
    }

    /// Relative luminance (Rec. 709 weights on the sRGB values), 0 black … 1 white: how
    /// light the picture is there, for choosing ink over it.
    public var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }

    /// The average of `colors` (an empty list is black).
    public static func average(_ colors: [RGB]) -> RGB {
      let n = Double(max(colors.count, 1))
      return RGB(red: colors.map(\.red).reduce(0, +) / n,
                 green: colors.map(\.green).reduce(0, +) / n,
                 blue: colors.map(\.blue).reduce(0, +) / n)
    }

    init?(hex: Substring) {
      guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
      red = Double((value >> 16) & 0xff) / 255
      green = Double((value >> 8) & 0xff) / 255
      blue = Double(value & 0xff) / 255
    }

    var hex: String {
      [red, green, blue]
        .map { String(format: "%02x", Int(($0 * 255).rounded()).clamped(0, 255)) }
        .joined()
    }

    static func mix(_ colors: [RGB]) -> RGB {
      let n = Double(max(colors.count, 1))
      return RGB(red: colors.map(\.red).reduce(0, +) / n,
                 green: colors.map(\.green).reduce(0, +) / n,
                 blue: colors.map(\.blue).reduce(0, +) / n)
    }
  }

  public var topLeading: RGB
  public var topTrailing: RGB
  public var bottomLeading: RGB
  public var bottomTrailing: RGB

  public init(topLeading: RGB, topTrailing: RGB, bottomLeading: RGB, bottomTrailing: RGB) {
    self.topLeading = topLeading
    self.topTrailing = topTrailing
    self.bottomLeading = bottomLeading
    self.bottomTrailing = bottomTrailing
  }

  /// A calm slate for a page none of whose pictures has come yet: it stood black for as long
  /// as the first one took (8 s on a slow line, 2026-12-30).
  public static let unknownPicture = ArtworkColors(
    topLeading: RGB(red: 0.42, green: 0.46, blue: 0.54), topTrailing: RGB(red: 0.32, green: 0.35, blue: 0.42),
    bottomLeading: RGB(red: 0.24, green: 0.26, blue: 0.32), bottomTrailing: RGB(red: 0.18, green: 0.20, blue: 0.25))

  /// The quadrant averages of a decoded picture, as the worker measures them.
  init?(measuring image: CGImage) {
    let side = 16
    guard image.width > 1, image.height > 1, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                    bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return nil }
    func quadrant(_ column: Int, _ row: Int) -> RGB {
      let half = side / 2
      var pixels: [RGB] = []
      for y in row * half..<(row + 1) * half {
        for x in column * half..<(column + 1) * half {
          let i = (y * side + x) * 4
          pixels.append(RGB(red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255,
                            blue: Double(bytes[i + 2]) / 255))
        }
      }
      return .average(pixels)
    }
    self.init(topLeading: quadrant(0, 0), topTrailing: quadrant(1, 0),
              bottomLeading: quadrant(0, 1), bottomTrailing: quadrant(1, 1))
  }

  /// `tl,tr,bl,br`, lowercase hex without `#` — the header's own form.
  public init?(rawValue: String) {
    let parts = rawValue.trimmingCharacters(in: .whitespaces).lowercased().split(separator: ",")
    guard parts.count == 4 else { return nil }
    let rgb = parts.compactMap { RGB(hex: $0.trimmingCharacters(in: .whitespaces)[...]) }
    guard rgb.count == 4 else { return nil }
    self.init(topLeading: rgb[0], topTrailing: rgb[1], bottomLeading: rgb[2], bottomTrailing: rgb[3])
  }

  public var rawValue: String {
    [topLeading, topTrailing, bottomLeading, bottomTrailing].map(\.hex).joined(separator: ",")
  }

  /// The colours as a background: each one kept to a dark brightness (text over it is
  /// forced dark, as over the blurred backdrop), a touch more saturated, and the hue
  /// nudged a little — Plex's look, where a greenish poster gives a dark green page.
  /// `brightness` is the ceiling; Increase Contrast passes a lower one.
  public func backdrop(brightness: Double = 0.34, saturation: Double = 1.15, hueShift: Double = 0.015) -> ArtworkColors {
    func tone(_ c: RGB) -> RGB {
      var (h, s, b) = c.hsb
      h = (h + hueShift).truncatingRemainder(dividingBy: 1)
      s = min(1, s * saturation)
      // Keep the order of light and dark between corners, inside the ceiling.
      b = min(brightness, 0.08 + b * (brightness - 0.08) / 0.75)
      return RGB(hue: h, saturation: s, brightness: b)
    }
    return ArtworkColors(topLeading: tone(topLeading), topTrailing: tone(topTrailing),
                         bottomLeading: tone(bottomLeading), bottomTrailing: tone(bottomTrailing))
  }

  /// 3×3 mesh colours, row by row: the corners, edge midpoints mixed from their two
  /// corners, and the centre from all four.
  public var meshColors: [Color] {
    grid.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }
  }

  fileprivate var grid: [RGB] {
    let tl = topLeading, tr = topTrailing, bl = bottomLeading, br = bottomTrailing
    return [
      tl, .mix([tl, tr]), tr,
      .mix([tl, bl]), .mix([tl, tr, bl, br]), .mix([tr, br]),
      bl, .mix([bl, br]), br,
    ]
  }
}

/// A full-bleed mesh in a picture's colours. `colors` changing animates in place under
/// the caller's animation (a `MeshGradient`'s colours are animatable), so a new title's
/// colours cross-fade without a second layer.
///
/// It takes touches as the picture it stands in for does: with hit testing off, a card whose
/// poster was still loading had no menu under the finger, and holding it opened the title
/// (iPad Home on a slow network, 2026-12-30). A page background turns hit testing off itself.
public struct ArtworkColorMesh: View {
  public let colors: ArtworkColors
  /// The brightness ceiling (`ArtworkColors.backdrop`). The page background keeps it dark;
  /// a stand-in for the picture itself (`placeholder`) stays close to the picture.
  private let brightness: Double
  @Environment(\.colorSchemeContrast) private var contrast

  public init(colors: ArtworkColors, brightness: Double = Self.pageBrightness) {
    self.colors = colors
    self.brightness = brightness
  }

  /// Brightness for a page background under white text.
  public nonisolated static let pageBrightness = 0.34

  /// Brightness for a mesh standing in for a picture that is still loading.
  public nonisolated static let placeholderBrightness = 0.7

  /// The same with the title's name over it. White on the lightest grey this lets
  /// through is 4.7:1; at `placeholderBrightness` names on pale covers were lost.
  public nonisolated static let titledBrightness = 0.45

  public var body: some View {
    let toned = colors.backdrop(brightness: contrast == .increased ? brightness * 0.65 : brightness)
    MeshGradient(
      width: 3, height: 3,
      points: Self.points,
      colors: toned.meshColors,
      background: .black,
      smoothsColors: true
    )
    .accessibilityHidden(true)
  }

  /// Centre pulled a little up and to the leading side: most posters and backdrops are
  /// lit there, and an even grid reads as four flat tiles.
  private static let points: [SIMD2<Float>] = [
    [0, 0], [0.5, 0], [1, 0],
    [0, 0.5], [0.45, 0.45], [1, 0.5],
    [0, 1], [0.5, 1], [1, 1],
  ]
}

/// A picture as a 3×3 mesh in its own light: dark for a dark picture, light for a light one,
/// and what is drawn over it takes its scheme from `isLight` (Sasha, 2026-12-25: «чтобы
/// элементы поверх были dark/light не от аппеаранса а от фона»). `ArtworkColorMesh` keeps every
/// picture under one dark ceiling and has only the four quadrant averages, which come out
/// grey where a picture is many-coloured; here each cell leans to its vivid pixels.
public struct ArtworkMesh: Equatable, Sendable {
  typealias RGB = ArtworkColors.RGB

  /// Row by row.
  var cells: [RGB]
  /// Most of the picture is lighter than mid-grey.
  public var isLight: Bool

  /// The worker's quadrant colours, until the picture itself is here.
  public init(colors: ArtworkColors) {
    cells = colors.grid
    isLight = Self.mean(cells) > Self.lightThreshold
  }

  /// Of a small bitmap: every pixel is read.
  init?(image: CGImage) {
    let width = image.width, height = image.height
    guard width >= 3, height >= 3, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    var sums = [(red: Double, green: Double, blue: Double, weight: Double)](repeating: (0, 0, 0, 0), count: 9)
    var luminance = 0.0
    for y in 0..<height {
      for x in 0..<width {
        let i = (y * width + x) * 4
        let color = RGB(red: Double(bytes[i]) / 255, green: Double(bytes[i + 1]) / 255,
                        blue: Double(bytes[i + 2]) / 255)
        luminance += color.luminance
        let weight = 0.12 + max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue)
        let cell = (y * 3 / height) * 3 + x * 3 / width
        sums[cell].red += color.red * weight
        sums[cell].green += color.green * weight
        sums[cell].blue += color.blue * weight
        sums[cell].weight += weight
      }
    }
    cells = sums.map { RGB(red: $0.red / $0.weight, green: $0.green / $0.weight, blue: $0.blue / $0.weight) }
    isLight = luminance / Double(width * height) > Self.lightThreshold
  }

  private static let lightThreshold = 0.5

  private static func mean(_ cells: [RGB]) -> Double {
    cells.map(\.luminance).reduce(0, +) / Double(max(cells.count, 1))
  }

  /// The cells as a background for white text (dark) or black text (`light`): more
  /// saturated, the whole mesh brought into that range, and no cell past the luminance at
  /// which the text over it stops reading.
  func toned(light: Bool, increasedContrast: Bool = false) -> [RGB] {
    let vivid = cells.map { cell in
      let (hue, saturation, brightness) = cell.hsb
      return RGB(hue: hue, saturation: min(1, saturation * 1.35), brightness: brightness)
    }
    if light {
      let floor = increasedContrast ? 0.78 : 0.66
      return vivid.map { cell in
        let white = max(0, (floor - cell.luminance) / max(1 - cell.luminance, 0.001))
        return cell.mapped { $0 + (1 - $0) * white }
      }
    }
    let mean = max(Self.mean(vivid), 0.001)
    let gain = min(2.5, min(max(mean, 0.17), 0.26) / mean)
    // Measured as contrast is, not by `luminance`: a red passes for darker than it is there,
    // and the grey words over «The Grand Budapest Hotel» stood at 2.5:1.
    let ceiling = increasedContrast ? 0.03 : 0.042
    return vivid.map { cell in
      let lit = cell.mapped { min(1, $0 * gain) }
      let cut = min(1, pow(ceiling / max(lit.contrastLuminance, 0.0001), 1 / 2.4))
      return lit.mapped { $0 * cut }
    }
  }
}

extension ArtworkMesh {
  /// What the picture lends a plate it lies on: its upper and lower rows, each a clean colour
  /// and how far to lean to it. Grey lends next to nothing: mixed into white it reads as dirt.
  func plateTints(dark: Bool) -> (top: (color: RGB, strength: Double), bottom: (color: RGB, strength: Double)) {
    func tint(_ row: ArraySlice<RGB>) -> (color: RGB, strength: Double) {
      let (hue, saturation, brightness) = RGB.mix(Array(row)).hsb
      let color = RGB(hue: hue, saturation: min(1, saturation * 1.35),
                      brightness: dark ? min(max(brightness, 0.4), 0.6) : max(brightness, 0.9))
      return (color, min(1, saturation / 0.35))
    }
    return (tint(cells[0..<3]), tint(cells[6..<9]))
  }
}

/// Full-bleed `ArtworkMesh`. A new mesh or tone animates in place.
struct ArtworkMeshView: View {
  let mesh: ArtworkMesh
  let light: Bool
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    MeshGradient(
      width: 3, height: 3,
      points: [[0, 0], [0.5, 0], [1, 0], [0, 0.5], [0.5, 0.5], [1, 0.5], [0, 1], [0.5, 1], [1, 1]],
      colors: mesh.toned(light: light, increasedContrast: contrast == .increased)
        .map { Color(red: $0.red, green: $0.green, blue: $0.blue) },
      smoothsColors: true
    )
  }
}

extension ArtworkColors.RGB {
  /// WCAG's relative luminance, on linear light: what a contrast ratio is made of.
  var contrastLuminance: Double {
    func linear(_ value: Double) -> Double {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }
}

private extension ArtworkColors.RGB {
  func mapped(_ transform: (Double) -> Double) -> Self {
    Self(red: transform(red), green: transform(green), blue: transform(blue))
  }

  var hsb: (Double, Double, Double) {
    let maxC = max(red, green, blue), minC = min(red, green, blue)
    let delta = maxC - minC
    var hue = 0.0
    if delta > 0 {
      if maxC == red { hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6) }
      else if maxC == green { hue = (blue - red) / delta + 2 }
      else { hue = (red - green) / delta + 4 }
      hue /= 6
      if hue < 0 { hue += 1 }
    }
    return (hue, maxC == 0 ? 0 : delta / maxC, maxC)
  }

  init(hue: Double, saturation: Double, brightness: Double) {
    let h = (hue * 6).truncatingRemainder(dividingBy: 6)
    let c = brightness * saturation
    let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
    let m = brightness - c
    let (r, g, b): (Double, Double, Double)
    switch h {
    case ..<1: (r, g, b) = (c, x, 0)
    case ..<2: (r, g, b) = (x, c, 0)
    case ..<3: (r, g, b) = (0, c, x)
    case ..<4: (r, g, b) = (0, x, c)
    case ..<5: (r, g, b) = (x, 0, c)
    default: (r, g, b) = (c, 0, x)
    }
    self.init(red: r + m, green: g + m, blue: b + m)
  }
}

private extension Int {
  func clamped(_ low: Int, _ high: Int) -> Int { Swift.min(Swift.max(self, low), high) }
}

#if DEBUG
#Preview("Plex sample") {
  ArtworkColorMesh(colors: ArtworkColors(rawValue: "3f280a,6b4713,1c425d,0f2a43")!)
    .ignoresSafeArea()
}
#endif

/// The colour mesh of the first of `urls` whose colours are known, in place of
/// `fallback` (a plain page: a blurred copy here is the very thing «Цвета картинки» turns
/// off, Sasha, 2026-12-30). Colours remembered, or of a picture some card has drawn, paint
/// on the first frame; otherwise the smallest copy is fetched and measured, then the
/// pictures in order. Colours once up stay until better ones are known: the view belongs to
/// one title, whose addresses change as its page learns more.
public struct ArtworkColorBackdrop<Fallback: View>: View {
  public let urls: [URL]
  /// Colours known before any picture: the title's card carries them
  /// (`TitleMetadata.pictureColors`). Used only while none of `urls` has its own.
  public let seed: ArtworkColors?
  private let onOutcome: ((Bool) -> Void)?
  private let fallback: Fallback
  @State private var colors: ArtworkColors?

  /// `onOutcome`: whether there are colours to draw, once that is known.
  public init(urls: [URL], seed: ArtworkColors? = nil, onOutcome: ((Bool) -> Void)? = nil,
              @ViewBuilder fallback: () -> Fallback) {
    self.urls = urls
    self.seed = seed
    self.onOutcome = onOutcome
    self.fallback = fallback()
    _colors = State(initialValue: Self.known(urls) ?? seed)
  }

  public var body: some View {
    ZStack {
      if let colors {
        ArtworkColorMesh(colors: colors)
          .allowsHitTesting(false)
          .transition(.opacity)
      } else {
        fallback
      }
    }
    .animation(Self.crossfade, value: colors)
    // The card's colours arriving later only repaint while nothing better is up; they never
    // restart (and so never cancel) the look-up of the picture's own.
    .onChange(of: seed) { old, new in
      if let known = Self.known(urls) {
        colors = known
        return
      }
      guard colors == nil || colors == old else { return }
      colors = new
    }
    .task(id: urls) {
      if let known = Self.known(urls) {
        colors = known
        onOutcome?(true)
        return
      }
      // The card's colours paint now; the picture's own replace them once it is here.
      if let seed { colors = seed }
      if colors != nil {
        onOutcome?(true)
      } else if let small = urls.last.flatMap(Artwork.smallestURL(for:)) {
        // Nothing to paint yet: a few KB of the poster come long before the picture.
        _ = try? await Artwork.image(for: small, size: Self.probe)
        guard !Task.isCancelled else { return }
        if let measured = Artwork.colorsOnHand(for: small) {
          colors = measured
          onOutcome?(true)
        }
      }
      for url in urls {
        _ = try? await Artwork.image(for: url, size: Self.probe)
        guard !Task.isCancelled else { return }
        if let measured = Artwork.colorsOnHand(for: url) {
          colors = measured
          onOutcome?(true)
          return
        }
      }
      if colors == nil { onOutcome?(false) }
    }
  }

  private static func known(_ urls: [URL]) -> ArtworkColors? {
    for url in urls {
      if let colors = Artwork.colorsOnHand(for: url) { return colors }
    }
    return nil
  }

  /// Enough to measure four colours from.
  private static var probe: CGSize { CGSize(width: 160, height: 90) }
  /// One title's colours to the next, and the fallback giving way.
  static var crossfade: Animation { .easeInOut(duration: 0.6) }
}
