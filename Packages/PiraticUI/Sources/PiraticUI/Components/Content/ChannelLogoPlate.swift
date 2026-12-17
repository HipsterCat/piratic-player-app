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
/// - A light mark gets a dark plate, tinted with the mark's own colour when it has one
///   (a white-and-red logo on deep red), neutral otherwise.
/// - A mid-tone colourful mark (red «360», green «sci-fi») reads best on the light plate.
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
  }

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
    var border = 0
    var clear = 0
    for y in 0..<side {
      for x in 0..<side where x < 2 || y < 2 || x >= side - 2 || y >= side - 2 {
        border += 1
        if alpha(x, y) < 0.5 { clear += 1 }
      }
    }
    guard border > 0, Double(clear) / Double(border) >= 0.4 else { return nil }

    var weight = 0.0
    var luma = 0.0
    var hueBins = [Double](repeating: 0, count: 12)
    var hueColor = [(Double, Double, Double)](repeating: (0, 0, 0), count: 12)
    for index in 0..<(side * side) {
      let a = Double(pixels[index * 4 + 3]) / 255
      guard a > 0.5 else { continue }
      let r = Double(pixels[index * 4]) / 255 / a
      let g = Double(pixels[index * 4 + 1]) / 255 / a
      let b = Double(pixels[index * 4 + 2]) / 255 / a
      weight += a
      luma += a * (0.2126 * r + 0.7152 * g + 0.0722 * b)
      let maxC = max(r, g, b)
      let minC = min(r, g, b)
      let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
      guard saturation > 0.35, maxC > 0.25 else { continue }
      let hue = Self.hue(r: r, g: g, b: b, maxC: maxC, minC: minC)
      let bin = min(Int(hue * 12), 11)
      hueBins[bin] += a
      hueColor[bin].0 += a * r
      hueColor[bin].1 += a * g
      hueColor[bin].2 += a * b
    }
    guard weight > 0 else { return nil }
    luma /= weight

    if luma < 0.62 { return .light }
    // A light mark: deep plate in its own colour when a real share of it is coloured.
    guard let bin = hueBins.indices.max(by: { hueBins[$0] < hueBins[$1] }),
          hueBins[bin] / weight > 0.12 else { return .dark }
    let total = hueBins[bin]
    return deepened(Color(red: hueColor[bin].0 / total, green: hueColor[bin].1 / total,
                          blue: hueColor[bin].2 / total))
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
