#if os(tvOS)
//
//  TVPageFact.swift
//  PiraticUI
//
//  A number or a name with a symbol in place of its word: how many titles a list has, its views
//  and saves (Sasha, 2026-12-25). Under a list's card and in a page's header.
//

import UIKit

public struct TVPageFact: Hashable, Sendable {
  /// An SF Symbol; nil where the value speaks for itself.
  public let symbol: String?
  public let value: String
  /// What VoiceOver says: the symbol's word with the value.
  public let spoken: String

  public init(symbol: String? = nil, value: String, spoken: String? = nil) {
    self.symbol = symbol
    self.value = value
    self.spoken = spoken ?? value
  }
}

extension [TVPageFact] {
  var spoken: String { map(\.spoken).joined(separator: ", ") }

  /// The facts in one line. The symbols are templates and take the text's colour.
  func line(font: UIFont, color: UIColor) -> NSAttributedString {
    let line = NSMutableAttributedString()
    let configuration = UIImage.SymbolConfiguration(font: font, scale: .small)
    for fact in self {
      if line.length > 0 { line.append(NSAttributedString(string: "\u{2003}")) }
      if let image = fact.symbol.flatMap({ UIImage(systemName: $0, withConfiguration: configuration) })?
        .withRenderingMode(.alwaysTemplate) {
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

#endif
