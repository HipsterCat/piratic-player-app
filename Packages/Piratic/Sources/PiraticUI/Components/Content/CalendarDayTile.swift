import SwiftUI
import PiraticMedia

/// What a series puts out next, for a card that stands for it (`MediaCard.release`).
public struct MediaCardRelease: Hashable, Sendable {
  public let day: Date
  /// «2 сезон, 3 серия», or «2 сезон, 1–8 серии» for several in one day.
  public let episode: String
  /// What the episode is called, when it has a name and is the only one of the day.
  public let name: String?
  /// The same without the season, for a caption that also has to say the day: «3 серия».
  public let shortEpisode: String

  /// The card's line: the episode, and its name in its place under the pointer or in focus.
  public func caption(engaged: Bool) -> String { engaged ? name ?? episode : episode }

  /// «2 сезон, 3 серия: Свежая кровь», for VoiceOver.
  public var titledEpisode: String { [episode, name].compactMap { $0 }.joined(separator: ": ") }

  public init(day: Date, episode: String, name: String? = nil, shortEpisode: String) {
    self.day = day
    self.episode = episode
    self.name = name
    self.shortEpisode = shortEpisode
  }
}

#if !os(tvOS)
/// A calendar leaf in the corner of a card, as Apple Music's upcoming concerts have it: the
/// short month in red over the day (Sasha, 2026-12-23).
struct CalendarDayTile: View {
  let day: Date

  @Environment(\.colorScheme) private var colorScheme

  private static let side: CGFloat = 40
  private static let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

  var body: some View {
    VStack(spacing: -2) {
      Text(verbatim: Self.month(day))
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.red)
      Text(verbatim: Self.number(day))
        .font(.system(size: 22))
        .foregroundStyle(.primary)
    }
    .lineLimit(1)
    .minimumScaleFactor(0.8)
    .frame(width: Self.side, height: Self.side)
    .background(colorScheme == .dark ? Color(white: 0.11) : Color(white: 0.95), in: Self.shape)
    .piraticGlassRim(in: Self.shape)
    .allowsHitTesting(false)
    // The card says the whole date itself.
    .accessibilityHidden(true)
  }

  /// «дек», with no abbreviation dot: the tile is a label, not a sentence.
  static func month(_ day: Date, locale: Locale = .current) -> String {
    day.formattedForDisplay(Date.FormatStyle(locale: locale).month(.abbreviated))
      .trimmingCharacters(in: .punctuationCharacters)
  }

  static func number(_ day: Date, locale: Locale = .current) -> String {
    day.formattedForDisplay(Date.FormatStyle(locale: locale).day())
  }
}
#endif
