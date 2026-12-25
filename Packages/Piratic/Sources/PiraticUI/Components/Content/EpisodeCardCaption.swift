//
//  EpisodeCardCaption.swift
//  PiraticUI
//
//  The words under a large episode card (Settings › Appearance › Episode cards): which
//  episode, its name, what it is about, then length, date and score (Sasha, 2026-12-23,
//  after Zaply on the Mac).
//

import SwiftUI
import PiraticMedia

/// What a large episode card says. Built by the season rail; `MediaCard.episodeCaption`.
public struct EpisodeCardCaption: Hashable, Sendable {
  public enum Summary: Hashable, Sendable {
    case text(String)
    /// The episode list is still being asked: its two lines are kept, so the line under
    /// them does not move when the words land.
    case awaited
    /// No synopsis, or Settings › Spoilers hides it: the line under it moves up.
    case none
  }

  /// «1 сезон, 3 серия» over a name; the season alone when the number is the title.
  public let reference: String
  /// The name, else «3 серия».
  public let title: String
  public let summary: Summary
  /// «24 мин · 18 дек. 1989».
  public let facts: String?
  /// 0…10.
  public let score: Double?

  public init(season: Int, number: Int, seasonCount: Int? = nil, name: String?,
              summary: Summary, durationSeconds: Int?, dateLabel: String?, score: Double?,
              language: MediaLanguage = .current) {
    if let name = EpisodeTitle.meaningful(name, number: number) {
      reference = EpisodeText(season: season, number: number, seasonCount: seasonCount)
        .formatted(.short, language: language)
      title = name
    } else {
      reference = SeasonText(season).formatted(.long, language: language)
      title = EpisodeText(season: nil, number: number).listItem(language: language)
    }
    self.summary = summary
    let runtime = durationSeconds.flatMap { RuntimeText(seconds: $0).formatted(.medium, language: language) }
    let parts = [runtime, dateLabel].compactMap { $0 }.filter { !$0.isEmpty }
    facts = parts.isEmpty ? nil : parts.joined(separator: " · ")
    self.score = score.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
  }

  /// A card with no words yet: only the room they take.
  public static let blank = EpisodeCardCaption()

  private init() {
    reference = " "
    title = " "
    summary = .awaited
    facts = " "
    score = nil
  }

  var scoreText: String? { score.map(EpisodeScoreLabel.text) }

  /// Everything but the title, for VoiceOver.
  var spoken: [String] {
    var parts: [String] = []
    if case .text(let text) = summary { parts.append(text) }
    if let facts { parts.append(facts) }
    if let scoreText {
      parts.append(String(format: MediaActionCopy.localized("EpisodeCard_SpokenScore"), scoreText))
    }
    return parts
  }
}

public extension MediaCard {
  func withEpisodeCaption(_ caption: EpisodeCardCaption?) -> MediaCard {
    var card = self
    card.episodeCaption = caption
    return card
  }
}

/// «★ 8.4»: an episode's one score (`EpisodeScore`), on the large card and in the list.
public struct EpisodeScoreLabel: View {
  let score: Double

  public init(_ score: Double) { self.score = score }

  public nonisolated static func text(_ score: Double) -> String { String(format: "%.1f", score) }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 3) {
      Image(systemName: "star.fill")
        .imageScale(.small)
      Text(verbatim: Self.text(score))
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: String(format: MediaActionCopy.localized("EpisodeCard_SpokenScore"),
                                              Self.text(score))))
  }
}

/// Leading-aligned, and always as tall as a caption with every line, so the cards of a
/// rail are one height whatever each episode has.
struct EpisodeCardCaptionView: View {
  let caption: EpisodeCardCaption
  @Environment(\.mediaCardDateHelp) private var dateHelp

  private static let titleFont = TypeScale.episodeCardTitle.weight(.semibold)

  var body: some View {
    ZStack(alignment: .topLeading) {
      lines(.blank)
        .hidden()
        .accessibilityHidden(true)
      lines(caption)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  private func lines(_ caption: EpisodeCardCaption) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(caption.reference)
        .secondaryLabelStyle()
        .lineLimit(1)
      MarqueeText(caption.title, font: Self.titleFont, alignment: .leading, fillsWidth: true, style: .title)
#if !os(tvOS)
        .help(caption.title)
#endif
      switch caption.summary {
      case .text(let text):
        Text(text)
          .secondaryLabelStyle()
          .lineLimit(2)
          .multilineTextAlignment(.leading)
      case .awaited:
        Text(verbatim: " ")
          .lineLimit(2, reservesSpace: true)
      case .none:
        EmptyView()
      }
      factsLine(caption)
    }
    .font(TypeScale.cardMeta)
  }

  @ViewBuilder
  private func factsLine(_ caption: EpisodeCardCaption) -> some View {
    if caption.facts != nil || caption.score != nil {
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        if let facts = caption.facts {
          Text(facts)
            .lineLimit(1)
            .help(dateHelp ?? "")
        }
        if let score = caption.score {
          // Never the part that is cut: a long date gives way first.
          HStack(alignment: .firstTextBaseline, spacing: 3) {
            if caption.facts != nil { Text(verbatim: "·") }
            EpisodeScoreLabel(score)
          }
          .fixedSize()
        }
      }
      .fontWeight(.medium)
      .foregroundStyle(Color.Piratic.text)
    }
  }
}
