#if os(tvOS)
//
//  TVPageFact.swift
//  PiraticUI
//
//  A number or a name with a symbol in place of its word: how many titles a list has, its views
//  and saves, who made it (Sasha, 2026-12-25). Under a list's card and in the list's own header.
//

import UIKit

public struct TVPageFact: Hashable, Sendable {
  public enum Symbol: Hashable, Sendable {
    case system(String)
    /// A one-colour mark of ours, by its name in `Media.xcassets`.
    case mark(String)
  }

  public let symbol: Symbol?
  public let value: String
  /// What VoiceOver says: the symbol's word with the value.
  public let spoken: String

  public init(symbol: Symbol?, value: String, spoken: String) {
    self.symbol = symbol
    self.value = value
    self.spoken = spoken
  }
}

extension [TVPageFact] {
  var spoken: String { map(\.spoken).joined(separator: ", ") }

  /// The facts in one line. The symbols are templates and take the text's colour.
  func line(font: UIFont, color: UIColor) -> NSAttributedString {
    let line = NSMutableAttributedString()
    for fact in self {
      if line.length > 0 { line.append(NSAttributedString(string: "\u{2003}")) }
      if let symbol = fact.symbol, let image = symbol.image(font: font) {
        let attachment = NSTextAttachment(image: image)
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2,
                                   width: image.size.width, height: image.size.height)
        line.append(NSAttributedString(attachment: attachment))
        line.append(NSAttributedString(string: "\u{2009}\u{00A0}"))
      }
      line.append(NSAttributedString(string: fact.value))
    }
    line.addAttributes([.font: font, .foregroundColor: color], range: NSRange(location: 0, length: line.length))
    return line
  }
}

private extension TVPageFact.Symbol {
  func image(font: UIFont) -> UIImage? {
    switch self {
    case .system(let name):
      return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font, scale: .small))?
        .withRenderingMode(.alwaysTemplate)
    case .mark(let name):
      guard let mark = UIImage(named: name, in: .module, compatibleWith: nil) else { return nil }
      // As tall as the system's symbols beside it.
      let side = font.pointSize * 0.86
      return UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
        mark.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
      }.withRenderingMode(.alwaysTemplate)
    }
  }
}
#endif
