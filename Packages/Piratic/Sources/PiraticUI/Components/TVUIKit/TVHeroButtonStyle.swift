#if os(tvOS)
//
//  TVHeroButtonStyle.swift
//  PiraticUI
//
//  The look the hero buttons share on Apple TV: the Home banner's (`TVPageHeroCell`) and
//  the title page's row (`TVHeroActionRowView`). One row of buttons, one look (Sasha,
//  2026-12-16). Plain system glass; only focus turns a button white.
//

import UIKit

@MainActor
enum TVHeroButtonStyle {
  /// Body semibold (`MediaActionMetrics.labelFont`): UIKit's default glass type and its
  /// large-scale symbols made the banner's icons bigger than the title page's (Sasha,
  /// 2026-12-16: «у снаружи иконки больше и ужаснее чем внутри»).
  static let labelFont: UIFont = {
    let descriptor = UIFont.preferredFont(forTextStyle: .body).fontDescriptor
      .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight.semibold]])
    return UIFont(descriptor: descriptor, size: 0)
  }()

  static let symbolConfiguration = UIImage.SymbolConfiguration(font: labelFont, scale: .medium)

  /// UIKit's glass at its default size is ~6 pt lower than SwiftUI's `.glass` at
  /// `controlSize(.regular)` with the same type (pill 59 vs 66 pt, circle 58.5 vs 66 pt,
  /// measured on tvOS 27.3, 2026-12-16): the padding is grown to it.
  private static let pillExtraInset: CGFloat = 3.5
  private static let circleExtraInset: CGFloat = 3.75

  /// The circle's side at that size: the glyph slot and 15 pt round it.
  static let circleSide: CGFloat = MediaActionMetrics.circleGlyphSlot + 30

  static func sized(_ configuration: UIButton.Configuration, circle: Bool = false) -> UIButton.Configuration {
    var configuration = configuration
    let extra = circle ? circleExtraInset : pillExtraInset
    configuration.contentInsets.top += extra
    configuration.contentInsets.bottom += extra
    if circle {
      configuration.contentInsets.leading += extra
      configuration.contentInsets.trailing += extra
    }
    let font = labelFont
    configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
      var outgoing = incoming
      outgoing.font = font
      return outgoing
    }
    configuration.preferredSymbolConfigurationForImage = symbolConfiguration
    return configuration
  }

  /// Puts the glyph (and the resume bar) on a pill. A glyph that keeps its slot is centred
  /// in the circles' box by the space round it, not by a wider image: it stays a symbol, so
  /// the system can still replace it with another. `leading` is the pill's own inset.
  static func setGlyph(_ symbol: UIImage?, of look: MediaActionAppearance, leading: CGFloat,
                       drawsSymbol: Bool = true, in configuration: inout UIButton.Configuration) {
    let margin = look.glyphKeepsSlot
      ? symbol.map { (MediaActionMetrics.circleGlyphSlot - $0.size.width) / 2 } ?? 0
      : 0
    configuration.contentInsets.leading = leading + margin
    // With a bar the glyph's right side is inside the image.
    configuration.imagePadding = MediaActionMetrics.contentSpacing + (look.progress == nil ? margin : 0)
    configuration.image = image(symbol, withBar: look.progress, glyphMargin: margin, drawsSymbol: drawsSymbol)
  }

  /// The glyph and the resume bar (`MediaActionProgressTrack`: same size, same gap) as one
  /// template image, so the button tints both with its own foreground and they invert
  /// together on focus, as the SwiftUI bar does with `.primary` / `.tertiary`. UIButton has
  /// no slot for a bar of its own. `drawsSymbol` false leaves the glyph's place empty.
  static func image(_ symbol: UIImage?, withBar progress: Double?, glyphMargin: CGFloat = 0,
                    drawsSymbol: Bool = true) -> UIImage? {
    guard let symbol else { return nil }
    guard progress != nil || !drawsSymbol else { return symbol }
    let bar = progress == nil ? .zero
      : CGSize(width: MediaActionMetrics.progressWidth, height: MediaActionMetrics.progressHeight)
    let gap = progress == nil ? 0 : MediaActionMetrics.contentSpacing + glyphMargin
    let size = CGSize(width: symbol.size.width + gap + bar.width,
                      height: max(symbol.size.height, bar.height))
    let image = UIGraphicsImageRenderer(size: size).image { _ in
      if drawsSymbol {
        symbol.withTintColor(.black, renderingMode: .alwaysOriginal)
          .draw(at: CGPoint(x: 0, y: (size.height - symbol.size.height) / 2))
      }
      guard let progress else { return }
      let track = CGRect(x: symbol.size.width + gap, y: (size.height - bar.height) / 2,
                         width: bar.width, height: bar.height)
      UIColor.black.withAlphaComponent(0.3).setFill()
      UIBezierPath(roundedRect: track, cornerRadius: bar.height / 2).fill()
      var played = track
      played.size.width = max(6, bar.width * min(max(progress, 0), 1))
      UIColor.black.setFill()
      UIBezierPath(roundedRect: played, cornerRadius: bar.height / 2).fill()
    }
    return image.withRenderingMode(.alwaysTemplate)
  }
}
#endif
