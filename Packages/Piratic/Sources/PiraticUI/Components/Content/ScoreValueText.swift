//
//  ScoreValueText.swift
//
//  A score string, with the percent sign smaller than the digits.
//

import SwiftUI

#if canImport(UIKit)
import UIKit
public typealias ScoreFont = UIFont
public typealias ScoreColor = UIColor
#elseif canImport(AppKit)
import AppKit
public typealias ScoreFont = NSFont
public typealias ScoreColor = NSColor
#endif

/// How a score is drawn when it carries a percent sign.
///
/// SF Pro (and Compact, and Rounded) has a superscript feature and a Small Symbols
/// set. Neither substitutes a smaller percent — probed 2026-10-26: superscript scales
/// the figures and leaves `%` at full size, Small Symbols does not touch it, and the
/// SF Symbol `percent` at `.small` is the same size as the text glyph. The sign is
/// the same character, set smaller and lifted so it centres on the digits' cap height.
public enum ScoreValueTypography {
  public static let percentScale: CGFloat = 0.75
  /// The «/5» after a five-star score, on the digits' baseline.
  public static let unusualScaleSize: CGFloat = 0.55
  /// The same in a line of text, where half the size would be too small to read.
  public static let lineScaleSize: CGFloat = 0.75

  public static func rounded(size: CGFloat, weight: ScoreFont.Weight) -> ScoreFont {
    let base = ScoreFont.systemFont(ofSize: size, weight: weight)
    let descriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
#if canImport(UIKit)
    return UIFont(descriptor: descriptor, size: size)
#else
    return NSFont(descriptor: descriptor, size: size) ?? base
#endif
  }

  /// The detail page's running text, the same styles as `TypeScale.detailBody`.
  public static var runningText: ScoreFont {
#if os(tvOS)
    // SwiftUI's `.caption` (`TypeScale.detailBody` on tvOS). UIKit has no `.caption`.
    ScoreFont.preferredFont(forTextStyle: .caption1)
#else
    ScoreFont.preferredFont(forTextStyle: .body)
#endif
  }

  public static func attributed(_ text: String, font: ScoreFont) -> AttributedString {
    var string = AttributedString(text)
    string.font = Font(font)
    guard let range = string.range(of: "%") else { return string }
    let small = smallerPercent(of: font)
    string[range].font = Font(small.font)
    string[range].baselineOffset = small.offset
    return string
  }

  public static func nsAttributed(_ text: String, font: ScoreFont) -> NSAttributedString {
    let result = NSMutableAttributedString(string: text, attributes: [.font: font])
    guard let range = text.range(of: "%") else { return result }
    let small = smallerPercent(of: font)
    let ns = NSRange(range, in: text)
    result.addAttributes([.font: small.font, .baselineOffset: small.offset], range: ns)
    return result
  }

  /// «2.8» and a smaller «/5» after it, each in its own ink.
  public static func nsAttributed(_ text: String, scale: String, font: ScoreFont,
                                  size: CGFloat = unusualScaleSize,
                                  color: ScoreColor, scaleColor: ScoreColor) -> NSAttributedString {
    let result = NSMutableAttributedString(attributedString: nsAttributed(text, font: font))
    result.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: result.length))
    result.append(NSAttributedString(string: scale, attributes: [
      .font: font.withSize(font.pointSize * size), .foregroundColor: scaleColor
    ]))
    return result
  }

  private static func smallerPercent(of font: ScoreFont) -> (font: ScoreFont, offset: CGFloat) {
    let small = font.withSize(font.pointSize * percentScale)
    let offset = (font.capHeight - small.capHeight) / 2
    return (small, offset)
  }
}

/// Digits at the surrounding score size, percent sign smaller. A string with no
/// percent is the font as given. `scale` («/5») follows smaller, in secondary ink.
public struct ScoreValueText: View {
  public let text: String
  public let font: ScoreFont
  public let scale: String?
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  public init(_ text: String, font: ScoreFont, scale: String? = nil) {
    self.text = text
    self.scale = scale
    self.font = font
  }

  public var body: some View {
    let _ = dynamicTypeSize
    Text(attributed)
      .accessibilityLabel(text + (scale ?? ""))
  }

  private var attributed: AttributedString {
    var string = ScoreValueTypography.attributed(text, font: font)
    if let scale {
      var suffix = AttributedString(scale)
      suffix.font = Font(font.withSize(font.pointSize * ScoreValueTypography.unusualScaleSize))
      suffix.foregroundColor = Color.Piratic.subtitle
      string += suffix
    }
    return string
  }
}
