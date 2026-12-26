//
//  CompanyMarkProcessor.swift
//  PiraticUI
//

import CoreGraphics
import Foundation
import Nuke
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Makes a studio's or a network's logo a one-ink stencil: black where there is ink, clear
/// elsewhere, with no empty margin round it. TMDB's files come in every shape, and filling
/// their transparency alone lost some of them (Sasha, 2026-12-25):
/// - a margin in the file is cut off;
/// - a logo on white or black paper loses the paper;
/// - a badge drawn in two tones (DC, Warner Bros.) keeps its lettering as holes instead of
///   becoming a blot;
/// - a photograph (Gran Via) is no logo to ink: it stays a picture, trimmed.
///
/// It is also made small here, to the very pixels it is drawn with. Nuke's resize keeps
/// CoreGraphics' default interpolation, which skips pixels when a file shrinks several
/// times: «Экран»'s thin tower came out torn.
struct CompanyMarkProcessor: ImageProcessing, Sendable {
  /// The room for the mark, in points.
  let box: CGSize
  let scale: CGFloat

  var identifier: String { "com.piratic.artwork.company-mark/2?\(box.width)x\(box.height)@\(scale)" }

  func process(_ image: PlatformImage) -> PlatformImage? {
    guard let source = LogoContrastProcessor.cgImage(of: image),
          let canvas = Self.mark(source),
          let mark = canvas.reduced(toFit: box, scale: scale).image() else { return image }
    // Its size in points is the size to draw it at.
#if canImport(UIKit)
    return UIImage(cgImage: mark, scale: scale, orientation: image.imageOrientation)
#else
    return NSImage(cgImage: mark, size: NSSize(width: CGFloat(mark.width) / scale,
                                               height: CGFloat(mark.height) / scale))
#endif
  }

  /// The size for a mark of this shape: marks take about the same area, so a wide one is
  /// not larger than a square one, inside `box`.
  static func size(aspectRatio: CGFloat, in box: CGSize) -> CGSize {
    let area = box.width * box.height * 0.46
    let height = min((area / aspectRatio).squareRoot(), box.height, box.width / aspectRatio)
    return CGSize(width: height * aspectRatio, height: height)
  }

  /// The coverage that is drawn neither smaller nor larger. A picture has it: all of its frame
  /// is inked, but it is no heavier than the logos beside it.
  static let evenCoverage: CGFloat = 0.4

  /// The size for a mark in a row of others with nothing round them: solid ones are drawn
  /// smaller and thin lettering larger, so that they look alike. `coverage` is the inked share
  /// of the mark's own frame. A long line of letters is never thinner than a third of the box,
  /// while it fits its width.
  static func balancedSize(aspectRatio: CGFloat, coverage: CGFloat, in box: CGSize) -> CGSize {
    guard aspectRatio > 0 else { return .zero }
    let weight = min(max((evenCoverage / max(coverage, 0.01)).squareRoot(), 0.75), 1.3)
    let area = box.width * box.height * 0.42 * weight
    let height = min(max((area / aspectRatio).squareRoot(), box.height / 3), box.height, box.width / aspectRatio)
    return CGSize(width: height * aspectRatio, height: height)
  }

  /// How much of the frame is inked, 0 to 1.
  static func coverage(_ image: CGImage) -> CGFloat {
    guard let canvas = Canvas(image, longestSide: 64) else { return 1 }
    let sum = stride(from: 3, to: canvas.pixels.count, by: 4).reduce(0) { $0 + Int(canvas.pixels[$1]) }
    return CGFloat(sum) / CGFloat(255 * canvas.width * canvas.height)
  }

  static func mark(_ image: CGImage) -> Canvas? {
    guard let canvas = Canvas(image)?.trimmed() else { return nil }
    guard let ink = canvas.ink() else { return canvas }
    return canvas.inked(ink).trimmed()
  }

  /// A stencil has no colour at all; a picture has some.
  static func isStencil(_ image: CGImage) -> Bool {
    guard let canvas = Canvas(image, longestSide: 32) else { return false }
    return stride(from: 0, to: canvas.pixels.count, by: 4).allSatisfy {
      max(canvas.pixels[$0], canvas.pixels[$0 + 1], canvas.pixels[$0 + 2]) <= 4
    }
  }

  // MARK: - Pixels

  /// Premultiplied RGBA8, sRGB.
  struct Canvas {
    let width: Int
    let height: Int
    var pixels: [UInt8]

    private static let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
      | CGBitmapInfo.byteOrder32Big.rawValue
    private static let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    init(width: Int, height: Int, pixels: [UInt8]) {
      self.width = width
      self.height = height
      self.pixels = pixels
    }

    init?(_ image: CGImage, longestSide: Int = 1000) {
      guard image.width > 0, image.height > 0 else { return nil }
      let scale = min(1, Double(longestSide) / Double(max(image.width, image.height)))
      let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
      var pixels = [UInt8](repeating: 0, count: width * height * 4)
      let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
        guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: Self.space, bitmapInfo: Self.bitmapInfo) else { return false }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
      }
      guard drawn else { return nil }
      self.init(width: width, height: height, pixels: pixels)
    }

    func image() -> CGImage? {
      guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
      return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                     bytesPerRow: width * 4, space: Self.space,
                     bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider,
                     decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Without its clear margin; nil when nothing is drawn.
    func trimmed() -> Canvas? {
      var left = width, right = -1, top = height, bottom = -1
      for y in 0..<height {
        for x in 0..<width where pixels[(y * width + x) * 4 + 3] > 25 {
          left = min(left, x)
          right = max(right, x)
          top = min(top, y)
          bottom = y
        }
      }
      guard right >= left else { return nil }
      if left == 0, top == 0, right == width - 1, bottom == height - 1 { return self }
      var out: [UInt8] = []
      out.reserveCapacity((right - left + 1) * (bottom - top + 1) * 4)
      for y in top...bottom {
        out.append(contentsOf: pixels[((y * width + left) * 4)..<((y * width + right + 1) * 4)])
      }
      return Canvas(width: right - left + 1, height: bottom - top + 1, pixels: out)
    }

    func reduced(toFit box: CGSize, scale: CGFloat) -> Canvas {
      let size = CompanyMarkProcessor.size(aspectRatio: CGFloat(width) / CGFloat(height), in: box)
      return reduced(width: max(1, Int((size.width * scale).rounded())),
                     height: max(1, Int((size.height * scale).rounded())))
    }

    /// Every pixel is the mean of all it covers, so a thin line fades and never breaks.
    /// Never enlarges.
    func reduced(width newWidth: Int, height newHeight: Int) -> Canvas {
      guard newWidth < width, newHeight < height else { return self }
      let columns = Self.shares(from: width, to: newWidth), rows = Self.shares(from: height, to: newHeight)
      var narrow = [Float](repeating: 0, count: newWidth * height * 4)
      for y in 0..<height {
        for (x, column) in columns.enumerated() {
          for (source, share) in column {
            for channel in 0..<4 {
              narrow[(y * newWidth + x) * 4 + channel] += Float(pixels[(y * width + source) * 4 + channel]) * share
            }
          }
        }
      }
      var out = [UInt8](repeating: 0, count: newWidth * newHeight * 4)
      for (y, row) in rows.enumerated() {
        for index in 0..<(newWidth * 4) {
          let sum = row.reduce(Float(0)) { $0 + narrow[$1.source * newWidth * 4 + index] * $1.share }
          out[y * newWidth * 4 + index] = UInt8(min(255, max(0, sum.rounded())))
        }
      }
      return Canvas(width: newWidth, height: newHeight, pixels: out)
    }

    /// Which old pixels each new one covers, and how much of it each one is.
    private static func shares(from old: Int, to new: Int) -> [[(source: Int, share: Float)]] {
      let step = Double(old) / Double(new)
      return (0..<new).map { index in
        let start = Double(index) * step, end = start + step
        return (Int(start)..<min(old, Int(end.rounded(.up)))).map { source in
          (source, Float((min(end, Double(source + 1)) - max(start, Double(source))) / step))
        }
      }
    }

    func inked(_ ink: [UInt8]) -> Canvas {
      var out = [UInt8](repeating: 0, count: pixels.count)
      for index in ink.indices { out[index * 4 + 3] = ink[index] }
      return Canvas(width: width, height: height, pixels: out)
    }

    // MARK: Ink

    /// How much ink each pixel gets, or nil for a photograph.
    func ink() -> [UInt8]? {
      let count = width * height
      let solid = (0..<count).reduce(0) { $0 + (pixels[$1 * 4 + 3] > 240 ? 1 : 0) }
      if Double(solid) > 0.995 * Double(count) {
        guard let paper = flatBorder() else { return nil }
        // White, black or grey paper goes; a coloured plate is part of the logo.
        if (paper.max() ?? 0) - (paper.min() ?? 0) < 0.15 { return ink(on: paper) }
      }
      let ink = stencil()
      // Next to no holes: a picture with its corners rounded, not a logo.
      let covered = ink.reduce(0.0) { $0 + Double($1) } / 255
      return covered > 0.93 * Double(count) ? nil : ink
    }

    /// The colour along the edges when they are all of one.
    private func flatBorder() -> [Double]? {
      var edge = (0..<width).flatMap { [$0, (height - 1) * width + $0] }
      edge += (0..<height).flatMap { [$0 * width, $0 * width + width - 1] }
      let median = (0..<3).map { channel in
        Double(edge.map { pixels[$0 * 4 + channel] }.sorted()[edge.count / 2]) / 255
      }
      let same = edge.reduce(0) { $0 + (distance($1, from: median) < 0.1 ? 1 : 0) }
      return Double(same) >= 0.9 * Double(edge.count) ? median : nil
    }

    private func distance(_ index: Int, from color: [Double]) -> Double {
      (0..<3).reduce(0) { max($0, abs(Double(pixels[index * 4 + $1]) / 255 - color[$1])) }
    }

    /// The further from the paper, the more ink; grey lettering gets full ink too.
    private func ink(on paper: [Double]) -> [UInt8]? {
      let distances = (0..<(width * height)).map { distance($0, from: paper) }
      let drawn = distances.filter { $0 > 0.1 }.sorted()
      guard !drawn.isEmpty else { return nil }
      let full = drawn[min(drawn.count - 1, drawn.count * 9 / 10)] * 0.8
      let floor = min(0.06, full / 2)
      return distances.map { Self.byte(($0 - floor) / (full - floor)) }
    }

    /// The file's own transparency, and the lesser of two tones cut out of it where the
    /// drawing is inside the shape and not in its outline.
    private func stencil() -> [UInt8] {
      let count = width * height
      let luma = (0..<count).map { index -> Double in
        let alpha = Double(pixels[index * 4 + 3])
        guard alpha > 0 else { return 0 }
        return min(1, (0.2126 * Double(pixels[index * 4]) + 0.7152 * Double(pixels[index * 4 + 1])
          + 0.0722 * Double(pixels[index * 4 + 2])) / alpha)
      }
      let opaque = (0..<count).map { pixels[$0 * 4 + 3] > 230 }
      let alpha = (0..<count).map { pixels[$0 * 4 + 3] }

      var inner = 0, outline = 0
      func compare(_ one: Int, _ other: Int) {
        if opaque[one] != opaque[other] {
          outline += 1
        } else if opaque[one], abs(luma[one] - luma[other]) > 0.25 {
          inner += 1
        }
      }
      for y in 0..<height {
        for x in 0..<width {
          let index = y * width + x
          if x + 2 < width { compare(index, index + 2) }
          if y + 2 < height { compare(index, index + 2 * width) }
        }
      }
      guard Double(inner) > 0.3 * Double(max(outline, 1)),
            let tones = Self.twoTones((0..<count).lazy.filter { opaque[$0] }.map { luma[$0] })
      else { return alpha }
      return (0..<count).map { index in
        // 0 at the ink's tone, 1 at the other one; the middle half is the soft edge.
        let share = (luma[index] - tones.ink) / (tones.other - tones.ink)
        return Self.byte((1 - (share - 0.25) / 0.5).clamped(to: 0...1) * Double(alpha[index]) / 255)
      }
    }

    /// Otsu's split of the lightness into two tones; the one with more pixels is the ink.
    private static func twoTones(_ values: some Sequence<Double>) -> (ink: Double, other: Double)? {
      let bins = 64
      var histogram = [Double](repeating: 0, count: bins)
      for value in values { histogram[min(bins - 1, Int(value * Double(bins)))] += 1 }
      let total = histogram.reduce(0, +)
      let sum = histogram.indices.reduce(0.0) { $0 + (Double($1) + 0.5) / Double(bins) * histogram[$1] }
      var best = 0.0
      var tones: (ink: Double, other: Double)?
      var darkCount = 0.0, darkSum = 0.0
      for bin in 0..<(bins - 1) {
        darkCount += histogram[bin]
        darkSum += (Double(bin) + 0.5) / Double(bins) * histogram[bin]
        let lightCount = total - darkCount
        guard darkCount > 0, lightCount > 0 else { continue }
        let dark = darkSum / darkCount, light = (sum - darkSum) / lightCount
        let spread = darkCount * lightCount * (light - dark) * (light - dark)
        if spread > best {
          best = spread
          tones = darkCount >= lightCount ? (dark, light) : (light, dark)
        }
      }
      return tones
    }

    private static func byte(_ share: Double) -> UInt8 {
      UInt8((share.clamped(to: 0...1) * 255).rounded())
    }
  }
}

private extension Double {
  func clamped(to range: ClosedRange<Double>) -> Double {
    Swift.min(range.upperBound, Swift.max(range.lowerBound, self))
  }
}

// MARK: - For views

/// A studio's or a network's logo, ready to draw: a stencil takes the text's colour, a
/// photograph is drawn as it came.
public struct CompanyMark {
  public let isStencil: Bool
  /// The size to draw it at in a line of text: one of its pixels to one of the screen's.
  public let size: CGSize
  private let picture: Image
  private let source: PlatformImage

  init(_ image: PlatformImage) {
    picture = Image(platformImage: image)
    source = image
    isStencil = LogoContrastProcessor.cgImage(of: image).map(CompanyMarkProcessor.isStencil) ?? false
    size = image.size
  }

  public var image: Image {
    picture.renderingMode(isStencil ? .template : .original).interpolation(.high).resizable()
  }

  /// How much of its frame is inked (`CompanyMarkProcessor.balancedSize`).
  var coverage: CGFloat { LogoContrastProcessor.cgImage(of: source).map(CompanyMarkProcessor.coverage) ?? 1 }

#if canImport(UIKit)
  /// The same for a `UIImageView`: a stencil takes its tint.
  var uiImage: UIImage { source.withRenderingMode(isStencil ? .alwaysTemplate : .alwaysOriginal) }
#endif
}

extension Artwork {
  /// One decode for a company's tile and its own page, so the page opens with it drawn.
  public static let companyMarkSize = CGSize(width: 440, height: 240)

  public static func cachedCompanyMark(for url: URL, size: CGSize = companyMarkSize) -> CompanyMark? {
    cachedImage(for: url, size: size, mode: .companyMark).map(CompanyMark.init)
  }

  public static func companyMark(for url: URL, size: CGSize = companyMarkSize) async throws -> CompanyMark {
    CompanyMark(try await image(for: url, size: size, mode: .companyMark))
  }
}
