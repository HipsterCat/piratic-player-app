//
//  EmojiText.swift
//  PiraticMetadata
//
//  Emoji out of text we show as prose. Many popular actors' Russian TMDB biographies
//  were rewritten from one template with decorated headings: «💥Ума Каруна Турман…»,
//  «🏆Главные награды🏆: …», «🎬Главные проекты🎬: …», «⭐Интересный факт⭐: …»
//  (Sasha 2026-12-15: unacceptable). The worker cleans its relayed answers
//  (piratic-watch src/biotext.js); this is the same rule for bios that come straight
//  from TMDB or from an answer cached before the worker did it.
//

import Foundation

public enum EmojiText {
  /// The text without pictographs, their variation selectors, joiners, skin tones,
  /// keycaps and flags; the gaps they leave are closed («Награды🏆:» → «Награды:») and
  /// lines are kept. Digits, ©, ® and ™ stay. Text without emoji comes back unchanged.
  public static func stripped(_ text: String) -> String {
    let source = Array(text.unicodeScalars)
    // A zero-width joiner goes only inside an emoji sequence; scripts such as Devanagari
    // («क्‍ष») use it as text.
    func drops(_ index: Int) -> Bool {
      let scalar = source[index]
      guard scalar.value == 0x200D else { return isEmojiScalar(scalar) }
      return (index > 0 && isEmojiScalar(source[index - 1]))
        || (index + 1 < source.count && isEmojiScalar(source[index + 1]))
    }
    guard source.indices.contains(where: drops) else { return text }
    var scalars = String.UnicodeScalarView()
    for index in source.indices {
      scalars.append(drops(index) ? " " : source[index])
    }
    let lines = String(scalars).components(separatedBy: "\n").map { line in
      line
        .replacingOccurrences(of: #"[ \t\u00A0]{2,}"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #" +([:;,.!?)\]»])"#, with: "$1", options: .regularExpression)
        .replacingOccurrences(of: #"^[ \t]*:?[ \t]*"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
    }
    return lines.joined(separator: "\n")
      .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static func isEmojiScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 0xFE0E, 0xFE0F, 0x20E3, 0xE0020...0xE007F: return true
    case 0x2122: return false
    default:
      let props = scalar.properties
      // `isEmoji` alone also covers digits, #, *, © and ®; those sit below U+2000.
      return props.isEmojiPresentation || props.isEmojiModifier
        || (props.isEmoji && scalar.value >= 0x2000)
    }
  }
}
