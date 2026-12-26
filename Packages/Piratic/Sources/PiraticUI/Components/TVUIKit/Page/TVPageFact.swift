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
    /// A rating service's mark, in its colours or grey.
    case score(MediaScoreLogo.Source, MediaScoreStyle)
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

  /// The facts in one line. The symbols are templates and take the text's colour; a rating
  /// service's mark keeps its own.
  @MainActor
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

extension TVPageFact {
  /// One service's score behind its mark.
  init(score item: MediaScoreItem, style: MediaScoreStyle) {
    self.init(symbol: .score(item.source, style), value: item.displayScore,
              spoken: "\(item.source.spokenName) \(item.displayScore)")
  }

  /// The services' scores as one number.
  init(star rating: Rating) {
    self.init(symbol: .system("star.fill"), value: rating.formatted, spoken: rating.formatted)
  }
}

private extension MediaScoreLogo.Source {
  var spokenName: String {
    switch self {
    case .imdb: "IMDb"
    case .kinopoisk: String(localized: "Kinopoisk")
    case .tmdb: "TMDB"
    case .myAnimeList: "MyAnimeList"
    case .shikimori: "Shikimori"
    default: rawValue
    }
  }
}

extension TVPosterLook {
  /// What the line under a poster says instead of its title. Empty: the title, also for a
  /// poster nobody has rated yet.
  func captionFacts(for card: MediaCard) -> [TVPageFact] {
    switch caption {
    case .title, .none: []
    case .scores: scoreFacts(for: card)
    case .star: starFacts(for: card)
    }
  }

  func badgeFacts(for card: MediaCard) -> [TVPageFact] {
    switch badge {
    case .none: []
    case .scores: scoreFacts(for: card)
    case .star: starFacts(for: card)
    }
  }

  private func scoreFacts(for card: MediaCard) -> [TVPageFact] {
    scores(of: card.scores).map { TVPageFact(score: $0, style: markStyle) }
  }

  private func starFacts(for card: MediaCard) -> [TVPageFact] {
    card.rating.map { [TVPageFact(star: $0)] } ?? []
  }
}

/// The services' marks, drawn once at each height: a row of posters asks for the same few.
@MainActor
private enum TVScoreMarks {
  private struct Key: Hashable {
    let source: MediaScoreLogo.Source
    let height: CGFloat
    let style: MediaScoreStyle
  }
  private static var drawn: [Key: UIImage] = [:]

  static func image(_ source: MediaScoreLogo.Source, height: CGFloat, style: MediaScoreStyle) -> UIImage? {
    let key = Key(source: source, height: height, style: style)
    if let hit = drawn[key] { return hit }
    guard let mark = source.uiImage(style: .line), mark.size.height > 0 else { return nil }
    let size = CGSize(width: (height * mark.size.width / mark.size.height).rounded(), height: height)
    let sized = UIGraphicsImageRenderer(size: size).image { _ in mark.draw(in: CGRect(origin: .zero, size: size)) }
    let image = (style == .monochrome ? sized.greyScoreMark() : sized).withRenderingMode(.alwaysOriginal)
    drawn[key] = image
    return image
  }
}

extension UIImage {
  /// A service's mark without its colours (`MediaScoreStyle.monochrome`), at the size it has.
  func greyScoreMark() -> UIImage {
    let bounds = CGRect(origin: .zero, size: size)
    return UIGraphicsImageRenderer(size: size).image { context in
      draw(in: bounds)
      // Saturation blending with grey over the mark, then its own alpha back.
      UIColor.gray.setFill()
      context.fill(bounds, blendMode: .saturation)
      // Lifted like `MediaScoreLogo` on a dark page: dark brand colours vanish as plain greys.
      UIColor.white.withAlphaComponent(0.35).setFill()
      context.fill(bounds, blendMode: .normal)
      draw(in: bounds, blendMode: .destinationIn, alpha: 1)
    }
  }
}

@MainActor
private extension TVPageFact.Symbol {
  func image(font: UIFont) -> UIImage? {
    switch self {
    case .score(let source, let style):
      return TVScoreMarks.image(source, height: font.capHeight.rounded() + 2, style: style)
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
