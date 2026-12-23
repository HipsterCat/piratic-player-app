//
//  ArtworkSRGBProcessor.swift
//  PiraticUI
//
//  ImageIO keeps 16-bit HDR / Display P3 rasters as they arrived. A Home of those
//  posters is twice the RAM of 8-bit sRGB on an Apple TV 4K 1st gen. Every decoded
//  poster, backdrop, thumbnail and title logo is redrawn once into 8-bit sRGB
//  (`CGColorSpace.sRGB`, 8 bits a component). Alpha is kept so a transparent title
//  logo still cuts out.
//

import CoreGraphics
import Foundation
import Nuke

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Nuke processor: the last step of every artwork request, including `.zero` (full
/// resolution) and ``Artwork/ResizeMode/logo``. Identifier is part of the memory key.
struct ArtworkSRGBProcessor: ImageProcessing, Sendable {
  var identifier: String { ArtworkSRGB.identifier }

  func process(_ image: PlatformImage) -> PlatformImage? {
    ArtworkSRGB.convert(image)
  }
}

enum ArtworkSRGB {
  static let identifier = "com.piratic.artwork.srgb8/1"

  static func convert(_ image: PlatformImage) -> PlatformImage {
    guard let cgImage = cgImage(of: image), needsConvert(cgImage),
          let converted = render(cgImage) else { return image }
#if canImport(UIKit)
    return UIImage(cgImage: converted, scale: image.scale, orientation: image.imageOrientation)
#else
    return NSImage(cgImage: converted, size: image.size)
#endif
  }

  /// Already 8-bit sRGB: skip the extra blit. Display P3, extended sRGB, 16-bit
  /// and float HDR all convert.
  static func needsConvert(_ image: CGImage) -> Bool {
    if image.bitsPerComponent != 8 { return true }
    if image.bitmapInfo.contains(.floatComponents) { return true }
    return image.colorSpace?.name != CGColorSpace.sRGB
  }

  static func hasAlpha(_ image: CGImage) -> Bool {
    switch image.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: return false
    default: return true
    }
  }

  /// 32-bit BGRA, premultiplied when the source has alpha, opaque otherwise — the
  /// same layout `TVUIKitTileArtwork.render` uses so `TVPosterView` never reads
  /// past a grey-alpha bitmap.
  static func render(_ image: CGImage) -> CGImage? {
    let width = image.width
    let height = image.height
    guard width > 0, height > 0, width <= 8192, height <= 8192 else { return image }
    guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let alpha: CGImageAlphaInfo = hasAlpha(image) ? .premultipliedFirst : .noneSkipFirst
    let bitmapInfo = alpha.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    guard let context = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: space,
      bitmapInfo: bitmapInfo
    ) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()
  }

  static func cgImage(of image: PlatformImage) -> CGImage? {
#if canImport(UIKit)
    return image.cgImage
#else
    var rect = CGRect(origin: .zero, size: image.size)
    return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
#endif
  }
}

extension Artwork {
  /// Decode-time conversion used by the pipeline: HDR / Display P3 → 8-bit sRGB.
  public static func srgb8(_ image: PlatformImage) -> PlatformImage {
    ArtworkSRGB.convert(image)
  }
}
