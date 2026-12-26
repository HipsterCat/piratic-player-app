//
//  ChannelLogoPlate.swift
//  PiraticUI
//

import CoreGraphics
import Foundation

/// The plate a TV channel's logo sits on when the logo brings none of its own — the
/// transparent PNGs of IPTV playlists (iptv-org and the like). As UHF does it (Sasha
/// 2026-12-17): the tile's background is chosen from the logo itself and the mark is set
/// into it with a margin, instead of the logo's edge columns being smeared out to the tile
/// (`TVUIKitTileArtwork.letterboxed`, right for kino.pub's opaque 4:3 cards) or a grey slab
/// showing through around it.
///
/// - A dark mark (black or deep letters) gets a light plate.
/// - A light mark gets a dark plate, tinted with the mark's own colour when that colour is
///   an accent on white (a white-and-red logo on deep red), neutral otherwise (red digits
///   in a white ring keep a grey plate: red on deep red does not read).
/// - A mid-tone colourful mark (red «360», green «sci-fi») reads best on the light plate.
/// - A mark half pale, half deep gets a mid grey plate, where both halves read.
///
/// Measured once per decoded logo on a 48 px thumbnail: no per-frame cost.
public enum ChannelLogoPlate {
  /// RGB in 0…1.
  public struct Color: Equatable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
      self.red = red
      self.green = green
      self.blue = blue
    }

    static let light = Color(red: 0.93, green: 0.93, blue: 0.94)
    static let dark = Color(red: 0.17, green: 0.17, blue: 0.18)
    /// For a mark that is half pale, half deep («Bolly» pale yellow, «wooD» dark brown):
    /// either end plate loses one half; a mid grey keeps both readable.
    static let mid = Color(red: 0.47, green: 0.47, blue: 0.48)
  }

  /// A mark's outline share (by weight) that is pale or deep enough to vanish on the
  /// light or the dark plate. Gold script («арт», luma ≈ 0.65) is already too pale for
  /// the light plate.
  static let paleLuma = 0.6
  static let deepLuma = 0.3
  /// A pale share at or under this still takes the light plate (white highlights, a white
  /// number inside a red badge); a deep share at or under this lets a pale mark take the
  /// dark plate. Both shares over: the mid plate.
  static let minorShare = 0.2

  /// The share of the outer ring that must be clear for a logo to count as a mark with no
  /// plate of its own.
  static let clearRing = 0.1

  /// Share of each side the mark keeps clear on its plate.
  public static let horizontalInset: CGFloat = 0.14
  public static let verticalInset: CGFloat = 0.18

  /// The plate for a logo whose border is mostly transparent; `nil` for a logo that is
  /// its own plate (an opaque card), which keeps its edges.
  public static func plate(for image: CGImage) -> Color? {
    let side = 48
    var pixels = [UInt8](repeating: 0, count: side * side * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: side, height: side,
                                    bitsPerComponent: 8, bytesPerRow: side * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
      return true
    }
    guard drawn else { return nil }

    func alpha(_ x: Int, _ y: Int) -> Double { Double(pixels[(y * side + x) * 4 + 3]) / 255 }

    // The outer two-pixel ring: an opaque logo fills it, a mark on nothing leaves it clear.
    // A mark that only touches the edge somewhere (a badge with a band to one side, «8»,
    // «10») is still a mark on nothing: stretching its edge smeared the band and its soft
    // shadow across the tile. Only a ring almost all opaque is a plate of its own.
    var border = 0
    var clear = 0
    for y in 0..<side {
      for x in 0..<side where x < 2 || y < 2 || x >= side - 2 || y >= side - 2 {
        border += 1
        if alpha(x, y) < 0.5 { clear += 1 }
      }
    }
    guard border > 0, Double(clear) / Double(border) >= clearRing else { return nil }

    // The mark's outline: an opaque pixel next to a clear one (or the bitmap's edge). Its
    // colour is what meets the plate — white letters inside a red badge never touch it.
    func isOutline(_ x: Int, _ y: Int) -> Bool {
      for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
        let nx = x + dx, ny = y + dy
        if nx < 0 || ny < 0 || nx >= side || ny >= side || alpha(nx, ny) <= 0.5 { return true }
      }
      return false
    }

    var weight = 0.0
    var outline = 0.0
    var pale = 0.0
    var deep = 0.0
    // Pale share of the whole mark, not just its outline: what the tinted plate is for.
    var paleBody = 0.0
    var hueBins = [Double](repeating: 0, count: 12)
    var hueColor = [(Double, Double, Double)](repeating: (0, 0, 0), count: 12)
    for index in 0..<(side * side) {
      let a = Double(pixels[index * 4 + 3]) / 255
      guard a > 0.5 else { continue }
      let r = Double(pixels[index * 4]) / 255 / a
      let g = Double(pixels[index * 4 + 1]) / 255 / a
      let b = Double(pixels[index * 4 + 2]) / 255 / a
      weight += a
      let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
      let maxC = max(r, g, b)
      let minC = min(r, g, b)
      let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
      if luma > paleLuma { paleBody += a }
      // Deep: black, grey-dark or near-black brown. A saturated red is dark by luma but
      // still reads on a deep plate of its own hue (white «360» with its red swoosh).
      if isOutline(index % side, index / side) {
        outline += a
        if luma > paleLuma {
          pale += a
        } else if luma < 0.15 || (luma < deepLuma && saturation < 0.5) {
          deep += a
        }
      }
      guard saturation > 0.35, maxC > 0.25 else { continue }
      let hue = Self.hue(r: r, g: g, b: b, maxC: maxC, minC: minC)
      let bin = min(Int(hue * 12), 11)
      hueBins[bin] += a
      hueColor[bin].0 += a * r
      hueColor[bin].1 += a * g
      hueColor[bin].2 += a * b
    }
    guard weight > 0, outline > 0 else { return nil }
    pale /= outline
    deep /= outline

    if pale <= minorShare { return .light }
    if deep > minorShare { return .mid }
    // A light mark: deep plate in its own colour when a real share of it is coloured and
    // the colour is the accent, not the body. White «360» with a red swoosh goes on deep
    // red; red «555» inside thin white rings would vanish into it, so it gets the neutral one.
    guard let bin = hueBins.indices.max(by: { hueBins[$0] < hueBins[$1] }),
          hueBins[bin] / weight > 0.12, hueBins[bin] < paleBody else { return .dark }
    let total = hueBins[bin]
    return deepened(Color(red: hueColor[bin].0 / total, green: hueColor[bin].1 / total,
                          blue: hueColor[bin].2 / total))
  }

  /// The ground of a logo that filling a wider tile would cut at the top or the bottom (a
  /// tall trophy on white): both sides of the picture are one plain colour, and something
  /// else stands in the rows the crop takes. `nil` for a photograph, and for a logo that the
  /// crop leaves whole.
  public static func groundOfCutMark(in image: CGImage, aspectRatio: CGFloat) -> Color? {
    let width = 64, height = 48
    let shape = CGFloat(image.width) / CGFloat(max(image.height, 1))
    guard aspectRatio > 0, shape < aspectRatio else { return nil }
    let cut = Int((CGFloat(height) * (1 - shape / aspectRatio) / 2).rounded())
    guard cut > 0 else { return nil }
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    func channel(_ x: Int, _ y: Int, _ index: Int) -> Double {
      Double(pixels[(y * width + x) * 4 + index]) / 255
    }

    var ground = [0.0, 0.0, 0.0]
    for index in 0..<3 {
      let side = (0..<height).flatMap { [channel(0, $0, index), channel(width - 1, $0, index)] }
      guard let low = side.min(), let high = side.max(), high - low <= 0.06 else { return nil }
      ground[index] = side.reduce(0, +) / Double(side.count)
    }
    let taken = Array(0..<cut) + Array((height - cut)..<height)
    let marked = taken.contains { y in
      (0..<width).contains { x in
        (0..<3).contains { abs(channel(x, y, $0) - ground[$0]) > 0.25 }
      }
    }
    return marked ? Color(red: ground[0], green: ground[1], blue: ground[2]) : nil
  }

  /// An opaque logo narrower (or wider) than its tile is carried out to the tile's edges by
  /// its own outermost column (or row) — right for a smooth plate, a gradient included. An
  /// edge with detail in it (scan lines, letters running off the side) would stretch into
  /// streaks: for that one, the edge's mean colour, drawn flat. `nil`: stretch the edge.
  public static func flatEdge(of image: CGImage, columns: Bool) -> Color? {
    let length = 64
    let width = columns ? 2 : length
    let height = columns ? length : 2
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      // Sampled, not averaged: scaling the column down smoothly would blur away the very
      // detail this looks for.
      context.interpolationQuality = .none
      // Only the outermost pixels of each side, squeezed to 1 px per side.
      // A named array first: the ternary inline in the `for` didn't type-check on Xcode 26.6.
      let strips: [CGRect] = columns
        ? [CGRect(x: 0, y: 0, width: 1, height: image.height),
           CGRect(x: image.width - 1, y: 0, width: 1, height: image.height)]
        : [CGRect(x: 0, y: 0, width: image.width, height: 1),
           CGRect(x: 0, y: image.height - 1, width: image.width, height: 1)]
      for (index, strip) in strips.enumerated() {
        guard let edge = image.cropping(to: strip) else { return false }
        let target = columns ? CGRect(x: index, y: 0, width: 1, height: length)
                             : CGRect(x: 0, y: index, width: length, height: 1)
        context.draw(edge, in: target)
      }
      return true
    }
    guard drawn else { return nil }
    func rgb(_ i: Int) -> (Double, Double, Double) {
      (Double(pixels[i * 4]) / 255, Double(pixels[i * 4 + 1]) / 255, Double(pixels[i * 4 + 2]) / 255)
    }
    var sum = (0.0, 0.0, 0.0)
    // How far each channel goes back and forth along the edge beyond its net drift: zero
    // for a flat plate and for a gradient, high for scan lines and letters.
    var roughness = 0.0
    for side in 0..<2 {
      var travel = [0.0, 0.0, 0.0]
      var first: (Double, Double, Double)?
      var previous: (Double, Double, Double)?
      for step in 0..<length {
        let index = columns ? step * width + side : side * width + step
        let color = rgb(index)
        sum.0 += color.0; sum.1 += color.1; sum.2 += color.2
        if let previous {
          travel[0] += abs(color.0 - previous.0)
          travel[1] += abs(color.1 - previous.1)
          travel[2] += abs(color.2 - previous.2)
        }
        if first == nil { first = color }
        previous = color
      }
      if let first, let last = previous {
        roughness += travel[0] - abs(last.0 - first.0) + travel[1] - abs(last.1 - first.1)
          + travel[2] - abs(last.2 - first.2)
      }
    }
    guard roughness / Double(2 * (length - 1)) > 0.02 else { return nil }
    let count = Double(length * 2)
    return Color(red: sum.0 / count, green: sum.1 / count, blue: sum.2 / count)
  }

  /// The colour at a fixed low brightness, so white letters on it always read.
  static func deepened(_ color: Color) -> Color {
    let maxC = max(color.red, color.green, color.blue)
    guard maxC > 0 else { return .dark }
    let scale = 0.42 / maxC
    return Color(red: color.red * scale, green: color.green * scale, blue: color.blue * scale)
  }

  private static func hue(r: Double, g: Double, b: Double, maxC: Double, minC: Double) -> Double {
    let delta = maxC - minC
    guard delta > 0 else { return 0 }
    var hue: Double
    if maxC == r {
      hue = (g - b) / delta
    } else if maxC == g {
      hue = (b - r) / delta + 2
    } else {
      hue = (r - g) / delta + 4
    }
    hue /= 6
    return hue < 0 ? hue + 1 : hue
  }

  /// Where the mark goes on a plate of `canvas` size: aspect-fit inside the insets.
  public static func markFrame(for source: CGSize, in canvas: CGSize) -> CGRect {
    let box = CGSize(width: canvas.width * (1 - 2 * horizontalInset),
                     height: canvas.height * (1 - 2 * verticalInset))
    guard source.width > 0, source.height > 0 else { return .zero }
    let scale = min(box.width / source.width, box.height / source.height)
    let size = CGSize(width: (source.width * scale).rounded(), height: (source.height * scale).rounded())
    return CGRect(x: ((canvas.width - size.width) / 2).rounded(),
                  y: ((canvas.height - size.height) / 2).rounded(),
                  width: size.width, height: size.height)
  }
}
