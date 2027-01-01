//
//  EpisodeCardCaption.swift
//  PiraticUI
//
//  The words under a large episode card (Settings › Appearance › Episode cards): its number
//  and name as every episode card has them, what it is about, then score, length and date
//  (Sasha, 2026-12-23, after Zaply on the Mac; the order 2026-12-26).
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

  /// «3: Bart the Genius», or «3 серия» with no name.
  public let title: String
  /// Ends its season: a badge after the title.
  public let isFinale: Bool
  /// «5 сезон», where cards of different seasons stand side by side.
  public let season: String?
  public let summary: Summary
  /// 0…10.
  public let score: Double?
  /// How many comments the services hold for it.
  public let comments: Int?
  /// «24 мин».
  public let runtime: String?
  /// «18 дек. 1989».
  public let date: String?
  /// Not out yet: the date is the news, so it does not wait for the pointer.
  public let isAhead: Bool

  public init(number: Int, name: String?, noun: EpisodeNoun = .episode, isFinale: Bool = false, season: String? = nil,
              summary: Summary, score: Double?, comments: Int? = nil, durationSeconds: Int?,
              date: String?, isAhead: Bool = false, language: MediaLanguage = .current) {
    title = EpisodeText(season: nil, number: number, name: name, noun: noun).listItem(language: language)
    self.isFinale = isFinale
    self.season = season
    self.summary = summary
    self.score = score.flatMap { $0 > 0 && $0 <= 10 ? $0 : nil }
    self.comments = comments.flatMap { $0 > 0 ? $0 : nil }
    runtime = durationSeconds.flatMap { RuntimeText(seconds: $0).formatted(.medium, language: language) }
    self.date = date.flatMap { $0.isEmpty ? nil : $0 }
    self.isAhead = isAhead
  }

  /// A card with no words yet: only the room they take.
  public static let blank = EpisodeCardCaption()

  private init() {
    title = " "
    isFinale = false
    season = nil
    summary = .awaited
    score = nil
    comments = nil
    runtime = " "
    date = nil
    isAhead = false
  }

  /// The date alone has the line to itself: hidden, it would leave a hole.
  var keepsDateShown: Bool {
    isAhead || (score == nil && comments == nil && runtime == nil && season == nil)
  }

  var scoreText: String? { score.map(EpisodeScoreLabel.text) }

  /// Everything but the title, for VoiceOver.
  var spoken: [String] {
    var parts: [String] = []
    if isFinale { parts.append(MediaActionCopy.localized("EpisodeList_SeasonFinale")) }
    if case .text(let text) = summary { parts.append(text) }
    if let scoreText {
      parts.append(String(format: MediaActionCopy.localized("EpisodeCard_SpokenScore"), scoreText))
    }
    return parts + [season, runtime, date].compactMap { $0 }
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

extension EnvironmentValues {
  /// Room at the end of a large card's title line for the «…» its container draws over it.
  @Entry var episodeCardMenuWidth: CGFloat = 0
  /// The pointer or the keyboard is on the card this caption belongs to.
  @Entry var episodeCardIsActive: Bool = false
}

public extension View {
  /// On the container of a large episode card, still and words: tells the words when the
  /// pointer is anywhere on it.
  @ViewBuilder
  func episodeCardHover(_ card: MediaCard) -> some View {
#if os(macOS)
    if card.episodeCaption != nil { modifier(EpisodeCardHover()) } else { self }
#else
    self
#endif
  }
}

#if os(macOS)
private struct EpisodeCardHover: ViewModifier {
  @State private var isHovered = false

  func body(content: Content) -> some View {
    content
      .environment(\.episodeCardIsActive, isHovered)
      .onHover { isHovered = $0 }
  }
}
#endif

/// Leading-aligned, and always as tall as a caption with every line, so the cards of a
/// rail are one height whatever each episode has.
struct EpisodeCardCaptionView: View {
  let caption: EpisodeCardCaption
  @Environment(\.mediaCardDateHelp) private var dateHelp
  @Environment(\.episodeCardMenuWidth) private var menuWidth
  @Environment(\.episodeCardIsActive) private var isActive
  @Environment(\.keyboardCardFocused) private var isKeyboardFocused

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
      HStack(spacing: 6) {
        MarqueeText(caption.title, font: Self.titleFont, alignment: .leading, fillsWidth: !caption.isFinale,
                    style: .title)
#if !os(tvOS)
          .help(caption.title)
#endif
        if caption.isFinale {
          EpisodeFinaleBadge()
          Spacer(minLength: 0)
        }
      }
      .padding(.trailing, menuWidth)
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
      // A short line loses a whole fact, never the end of one: where the date stands,
      // the comments and then the length; where it waits for the pointer, the date.
      ViewThatFits(in: .horizontal) {
        factsLine(caption, showsComments: true, holdsDate: true)
        if showsDate(caption) {
          factsLine(caption, showsComments: false, holdsDate: true)
          factsLine(caption, showsComments: false, showsRuntime: false, holdsDate: true)
          factsLine(caption, showsComments: true, holdsDate: false)
        } else {
          factsLine(caption, showsComments: true, holdsDate: false)
        }
        factsLine(caption, showsComments: false, holdsDate: false)
      }
    }
    .font(TypeScale.cardMeta)
  }

  private func factsLine(_ caption: EpisodeCardCaption, showsComments: Bool, showsRuntime: Bool = true,
                         holdsDate: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      if let score = caption.score {
        EpisodeScoreLabel(score)
          .fontWeight(.medium)
          .foregroundStyle(Color.Piratic.text)
      }
      if showsComments, let comments = caption.comments {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
          Image(systemName: "bubble").imageScale(.small)
          Text(comments, format: .number.notation(.compactName))
        }
      }
      if let season = caption.season { Text(verbatim: season) }
      if showsRuntime, let runtime = caption.runtime { Text(verbatim: runtime) }
      if holdsDate, let date = caption.date {
        Spacer(minLength: 0)
        Text(verbatim: date)
          .help(dateHelp ?? "")
          .opacity(showsDate(caption) ? 1 : 0)
          .animation(.easeOut(duration: 0.2), value: showsDate(caption))
      }
    }
    .lineLimit(1)
    .foregroundStyle(Color.Piratic.subtitle)
  }

  /// On the Mac the date waits for the pointer or the keyboard (Sasha, 2026-12-26). A finger
  /// has no hover, so there it always stands.
  private func showsDate(_ caption: EpisodeCardCaption) -> Bool {
#if os(macOS)
    isActive || isKeyboardFocused || caption.keepsDateShown
#else
    true
#endif
  }
}

/// «Финал» after the name of the episode a season ends with.
private struct EpisodeFinaleBadge: View {
  var body: some View {
    Text("EpisodeCard_Finale", bundle: .main)
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary)
      .fixedSize()
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
#if os(tvOS)
      .background(Color.secondary.opacity(0.2), in: Capsule())
#else
      .background(.fill.secondary, in: Capsule())
#endif
  }
}
