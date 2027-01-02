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
  struct Mark: Hashable, Sendable {
    let source: MediaScoreLogo.Source
    let style: MediaScoreStyle
  }

  /// An SF Symbol; nil where the value speaks for itself.
  public let symbol: String?
  /// A rating service's mark in the symbol's place, in its colours or in one.
  fileprivate(set) var mark: Mark?
  public let value: String
  /// «/5» after a score out of five, smaller and fainter.
  fileprivate(set) var scale: String?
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

  /// The same facts with the services' marks in another style.
  func marked(_ style: MediaScoreStyle) -> [TVPageFact] {
    map { fact in
      guard let mark = fact.mark else { return fact }
      var fact = fact
      fact.mark = .init(source: mark.source, style: style)
      return fact
    }
  }

  /// The facts in one line. The symbols are templates and take the text's colour, a rating
  /// service's one-colour mark too; its colour mark keeps its own.
  @MainActor
  func line(font: UIFont, color: UIColor) -> NSAttributedString {
    joined(by: "\u{2003}", markWidth: 0, font: font, color: color)
  }

  /// The facts one under another: the marks centred in one column, the numbers in the next.
  /// `marksTrail`: the marks' column last, the numbers against it.
  @MainActor
  func stack(font: UIFont, color: UIColor, marksTrail: Bool = false) -> NSAttributedString {
    let height = TVScoreMarks.height(for: font)
    let widest = compactMap { fact in
      fact.mark.flatMap { TVScoreMarks.image($0.source, height: height, style: $0.style)?.size.width }
    }.max() ?? 0
    return joined(by: "\n", markWidth: widest, marksTrail: marksTrail, font: font, color: color)
  }

  @MainActor
  private func joined(by separator: String, markWidth: CGFloat, marksTrail: Bool = false,
                      font: UIFont, color: UIColor) -> NSAttributedString {
    let line = NSMutableAttributedString()
    var scales: [NSRange] = []
    let configuration = UIImage.SymbolConfiguration(font: font, scale: .small)
    func add(_ text: String) { line.append(NSAttributedString(string: text, attributes: [.font: font])) }
    for fact in self {
      if line.length > 0 { add(separator) }
      let symbol = fact.symbol.flatMap { UIImage(systemName: $0, withConfiguration: configuration) }?
        .withRenderingMode(.alwaysTemplate)
      let mark = fact.mark.flatMap {
        TVScoreMarks.image($0.source, height: TVScoreMarks.height(for: font), style: $0.style, width: markWidth)
      }
      let picture = (mark ?? symbol).map { image in
        let attachment = NSTextAttachment(image: image)
        attachment.bounds = CGRect(x: 0, y: (font.capHeight - image.size.height) / 2,
                                   width: image.size.width, height: image.size.height)
        let picture = NSMutableAttributedString(attachment: attachment)
        picture.addAttribute(.font, value: font, range: NSRange(location: 0, length: picture.length))
        return picture
      }
      if let picture, !marksTrail {
        line.append(picture)
        add("\u{2009}\u{00A0}")
      }
      // «87%»: the sign smaller than the digits, as every other score has it.
      line.append(ScoreValueTypography.nsAttributed(fact.value, font: font))
      if let scale = fact.scale {
        scales.append(NSRange(location: line.length, length: (scale as NSString).length))
        line.append(NSAttributedString(string: scale, attributes: [
          .font: font.withSize(font.pointSize * ScoreValueTypography.lineScaleSize)
        ]))
      }
      if let picture, marksTrail {
        add("\u{00A0}\u{2009}")
        line.append(picture)
      }
    }
    line.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: line.length))
    for range in scales { line.addAttribute(.foregroundColor, value: color.withAlphaComponent(0.6), range: range) }
    return line
  }
}

extension TVPageFact {
  /// One service's score behind its mark.
  init(score item: MediaScoreItem, style: MediaScoreStyle) {
    self.init(symbol: nil, value: item.displayScore,
              spoken: "\(item.source.spokenName) \(item.displayScore)\(item.scale ?? "")")
    scale = item.scale
    mark = Mark(source: item.source, style: style)
  }

  /// The services' scores as one number.
  init(star rating: Rating) {
    self.init(symbol: "star.fill", value: rating.formatted, spoken: rating.formatted)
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
    case .scores: scoreFacts(for: card, mostVotedFirst: true)
    case .star: starFacts(for: card)
    }
  }

  private func scoreFacts(for card: MediaCard, mostVotedFirst: Bool? = nil) -> [TVPageFact] {
    scores(of: card.scores, mostVotedFirst: mostVotedFirst).map { TVPageFact(score: $0, style: marks.style(focused: false)) }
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
    let width: CGFloat
  }
  private static var drawn: [Key: UIImage] = [:]

  static func height(for font: UIFont) -> CGFloat { font.capHeight.rounded() + 2 }

  /// `width`: the column the mark is centred in, when it is wider than the mark.
  static func image(_ source: MediaScoreLogo.Source, height: CGFloat, style: MediaScoreStyle,
                    width: CGFloat = 0) -> UIImage? {
    let key = Key(source: source, height: height, style: style, width: width)
    if let hit = drawn[key] { return hit }
    let ink = source.inkImage
    let takesInk = ink != nil && (style == .monochrome || source.isInkOnly)
    guard let mark = takesInk ? ink : source.uiImage(style: .line), mark.size.height > 0 else { return nil }
    let size = CGSize(width: (height * mark.size.width / mark.size.height).rounded(), height: height)
    let column = CGSize(width: max(width, size.width), height: height)
    let place = CGRect(origin: CGPoint(x: (column.width - size.width) / 2, y: 0), size: size)
    let sized = UIGraphicsImageRenderer(size: column).image { _ in mark.draw(in: place) }
    // A service without a one-colour mark is drawn grey until it has one.
    let image = takesInk ? sized.withRenderingMode(.alwaysTemplate)
      : (style == .monochrome ? sized.greyScoreMark() : sized).withRenderingMode(.alwaysOriginal)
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
#endif
