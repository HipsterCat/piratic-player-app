//
//  TitleLogoShadow.swift
//  PiraticUI
//
//  The shadow under a title logo. A dark one parts a light logo from a bright picture; under
//  a dark coloured logo (deep green, maroon) it only sinks it further, so such a logo gets a
//  light glow instead (Sasha, 2026-12-30: an anime's dark green logo over a dark forest).
//  Its colours stay: only a black or near-black logo is repainted (`LogoContrastProcessor`).
//

import CoreGraphics
import Foundation
import Nuke
import ObjectiveC

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

@MainActor
enum TitleLogoShadow: Int {
  case dark
  case light

  /// Read off the decoded logo once and kept on it: every slot draws the same cached image.
  init(for logo: PlatformImage) {
    if let known = objc_getAssociatedObject(logo, &Self.key) as? Int, let shadow = Self(rawValue: known) {
      self = shadow
      return
    }
    let needsLight = LogoContrastProcessor.cgImage(of: logo).map(Self.isDim) ?? false
    self = needsLight ? .light : .dark
    objc_setAssociatedObject(logo, &Self.key, rawValue, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
  }

  private static var key: UInt8 = 0

  /// The tight part of the light glow, by how big the platform draws a logo.
  nonisolated static var edgeRadius: CGFloat {
#if os(tvOS)
    3
#else
    2
#endif
  }

#if canImport(UIKit)
  func apply(to layer: CALayer, darkOpacity: Float) {
    let isLight = self == .light
    layer.shadowColor = (isLight ? UIColor.white : .black).cgColor
    layer.shadowOpacity = isLight ? 1 : darkOpacity
    layer.shadowRadius = isLight ? 3 : 14
    layer.shadowOffset = isLight ? .zero : CGSize(width: 0, height: 2)
  }
#endif

  // MARK: - Decision

  /// Most of the logo is dim and hardly any of it is light. Bright red or blue is not dim
  /// whatever its luma, and a logo with more than a sliver of white already reads.
  nonisolated static func isDim(_ logo: CGImage) -> Bool {
    // An opaque picture has no letters to put a glow round.
    switch logo.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return false
    default: break
    }
    guard logo.width > 0, logo.height > 0 else { return false }
    // A small copy is enough for shares, and cheap on the main thread.
    let scale = min(1, 240 / CGFloat(max(logo.width, logo.height)))
    let width = max(1, Int(CGFloat(logo.width) * scale)), height = max(1, Int(CGFloat(logo.height) * scale))
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                    bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                      | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
      context.interpolationQuality = .medium
      context.draw(logo, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return false }
    var total = 0.0, dim = 0.0, light = 0.0
    for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] >= 64 {
      let alpha = Double(pixels[index + 3])
      let r = Double(pixels[index]), g = Double(pixels[index + 1]), b = Double(pixels[index + 2])
      let luma = (0.2126 * r + 0.7152 * g + 0.0722 * b) / alpha
      total += alpha
      if luma > LogoContrastProcessor.lightLuma {
        light += alpha
      } else if luma < 0.45, max(r, g, b) / alpha < 0.65 {
        dim += alpha
      }
    }
    return total > 0 && dim / total >= 0.6 && light / total <= 0.1
  }
}
