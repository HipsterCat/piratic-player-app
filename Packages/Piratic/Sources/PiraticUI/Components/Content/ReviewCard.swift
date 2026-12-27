import Foundation
import PiraticMedia
import PiraticMetadata
import SwiftUI

/// The review fields shared by the SwiftUI card, the TVUIKit card and the sheet.
public struct ReviewPresentation: Hashable, Sendable {
  enum Tone: String, Hashable, Sendable {
    case positive, neutral, negative

    var asset: String { "review_\(rawValue)" }

    var color: Color {
      switch self {
      case .positive: .green
      case .neutral: .secondary
      case .negative: .red
      }
    }

    func title(locale: Locale) -> String {
      switch self {
      case .positive: String(localized: "Positive", locale: locale)
      case .neutral: String(localized: "Neutral", locale: locale)
      case .negative: String(localized: "Negative", locale: locale)
      }
    }
  }

  /// A review's reactions. Drawn hollow: the viewer has not reacted to it, and the app
  /// cannot say otherwise (Sasha, 2026-11-30).
  struct Counter: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable {
      /// Replies under a comment.
      case replies
      /// Likes only (Trakt, Must): the count, then the source's own like glyph.
      case likes
      /// Likes and dislikes as one signed sum between a thumb up and a thumb down, as
      /// MyShows draws it («+16», «−12»): Kinopoisk, MyShows, Yandex, Okko, soap4.me.
      case votes
    }

    var id: Kind { kind }
    let kind: Kind
    let value: String
    let label: String
    /// The glyph after the value; for `.votes`, the thumb down.
    let symbol: String
    /// The glyph before the value: the thumb up of `.votes`.
    let leadingSymbol: String?
    /// The sign of a `.votes` sum: 1 green, −1 red, 0 plain.
    let sign: Int

    var tint: Color? {
      switch sign {
      case 1: .green
      case -1: .red
      default: nil
      }
    }
  }

  public let review: Review
  let title: String?
  let excerpt: AttributedString
  let date: String?
  let tone: Tone?
  let toneTitle: String?
  /// The author's score on `scale` stars.
  let score: Double?
  let scoreText: String?
  /// Stars in the author's scale: ten for Must and Yandex, whose users rate out of ten
  /// (Sasha, 2026-11-30, 2026-12-25); five elsewhere, Trakt's ten halved as before.
  let scale: Int
  let source: MediaScoreLogo.Source
  public let sourceName: String
  let counters: [Counter]
  /// A critic's publication, whose name or logo stands across from the score.
  var publication: String? { review.publication }
  var publicationScore: String? { review.publicationScore }
  /// The critic, where the site names one: without a name `author` is the publication again.
  var critic: String? {
    publication != nil && !review.author.isEmpty && review.author != publication ? review.author : nil
  }
  /// The verdict of a critic who gave no score, unless the tomato before it says it already.
  var publicationFace: Tone? {
    publicationScore == nil && review.source != .rottenTomatoes ? tone : nil
  }
  /// Replies, likes or votes to show (`ReviewCounters`).
  public var hasCounters: Bool { !counters.isEmpty }
  /// A card or a row in a list leaves out what nobody has pressed yet; the opened review
  /// keeps its glyphs, without a zero (Sasha, 2026-12-25).
  var countedCounters: [Counter] { counters.filter { !$0.value.isEmpty } }
  public var hasCountedCounters: Bool { !countedCounters.isEmpty }

  public var body: AttributedString { Self.text(review.body, isMarkdown: Self.isMarkdown(review)) }

  /// The comment as one paragraph, links inert: a preview row's text.
  public var previewText: AttributedString { Self.styled(excerpt, linksEnabled: false) }

  /// Trakt's and MyShows' comments are Markdown («~~шоссе~~», Sasha 2026-11-29).
  private static func isMarkdown(_ review: Review) -> Bool {
    review.isFromTrakt || review.source == .myShows
  }

  @MainActor public var sheetTitle: Text {
    if let title { return Text(verbatim: title) }
    if let score, let scoreText {
      let stars = (0..<scale).reduce(Text(verbatim: "")) { line, index in
        Text("\(line)\(Image(systemName: StarRatingRow.symbol(at: index, rating: score, count: scale)))")
      }
      return Text("\(stars) \(scoreText)/\(scale)")
    }
    return Text("MediaItem_ReviewTitle")
  }

  /// `sheetTitle` without the star images: `navigationTitle(_:)` traps on styled text.
  @MainActor public var sheetPlainTitle: Text {
    if let title { return Text(verbatim: title) }
    return Text("MediaItem_ReviewTitle")
  }

  /// Without `excerpt`, which is the review's own words: comparing two styled strings took
  /// 16 ms of every pass of the Apple TV's title page (Debug, 2026-12-27).
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.review == rhs.review && lhs.date == rhs.date && lhs.toneTitle == rhs.toneTitle
      && lhs.scoreText == rhs.scoreText && lhs.sourceName == rhs.sourceName && lhs.counters == rhs.counters
  }

  public func hash(into hasher: inout Hasher) { hasher.combine(review) }

  public init(_ review: Review, locale: Locale) {
    self.review = review
    let title = review.title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = title.isEmpty ? nil : title
    let singleParagraph = review.body.replacingOccurrences(of: #"\s*\n+\s*"#, with: " ", options: .regularExpression)
    excerpt = Self.text(singleParagraph, isMarkdown: Self.isMarkdown(review))
    date = Self.date(review, locale: locale)
    tone = review.sentiment.map { $0.lowercased() }.flatMap(Tone.init(rawValue:))
    toneTitle = tone?.title(locale: locale)
    let scale = review.source == .must || review.source == .yandex ? 10 : 5
    self.scale = scale
    score = review.authorRating.flatMap { rating in
      guard (1...10).contains(rating) else { return nil }
      return Double(rating) * Double(scale) / 10
    }
    scoreText = score.map { $0.formatted(.number.locale(locale)) }
    switch review.source {
    case .trakt:
      source = .trakt
      sourceName = "Trakt"
    case .myShows:
      source = .myShows
      sourceName = "MyShows"
    case .must:
      source = .must
      sourceName = "Must"
    case .yandex:
      source = .yandex
      sourceName = String(localized: "MediaItem_ReviewSourceYandex", locale: locale)
    case .soap4me:
      source = .soap4me
      sourceName = "soap4.me"
    case .okko:
      source = .okko
      sourceName = "Okko"
    case .shikimori:
      source = .shikimori
      sourceName = "Shikimori"
    case .criticsLive:
      source = .metacritic
      sourceName = "Metacritic"
    case .rottenTomatoes:
      source = tone == .negative ? .rottenTomatoesRotten : .rottenTomatoesFresh
      sourceName = "Rotten Tomatoes"
    default:
      source = .kinopoisk
      sourceName = String(localized: "MediaItem_ReviewSourceKinopoisk", locale: locale)
    }
    counters = Self.counters(review, locale: locale)
  }

  private static func counters(_ review: Review, locale: Locale) -> [Counter] {
    var list: [Counter] = []
    if review.replyCount > 0 {
      list.append(Counter(kind: .replies, value: review.replyCount.formatted(.number.locale(locale)),
                          label: String(localized: "MediaItem_ReviewReplies", locale: locale),
                          symbol: "text.bubble", leadingSymbol: nil, sign: 0))
    }
    switch review.source {
    // A critic's review has no votes to show.
    case .criticsLive, .rottenTomatoes: break
    // Its comments cannot be voted on; its reviews show their votes below.
    case .shikimori where review.helpfulVotes == 0 && review.unhelpfulVotes == 0: break
    case .trakt, .must:
      // Likes only. Must's like is a raised hand, not a thumb (Sasha, 2026-11-30). No likes
      // yet still shows the hollow glyph, without a number.
      list.append(Counter(kind: .likes,
                          value: review.helpfulVotes > 0 ? review.helpfulVotes.formatted(.number.locale(locale)) : "",
                          label: String(localized: "MediaItem_ReviewLikes", locale: locale),
                          symbol: review.source == .must ? "hand.raised" : "hand.thumbsup",
                          leadingSymbol: nil, sign: 0))
    default:
      // As MyShows draws it: the hollow thumbs say the viewer has not voted either way.
      let up = review.helpfulVotes
      let down = review.unhelpfulVotes
      let sum = up - down
      let number = abs(sum).formatted(.number.locale(locale))
      let value = sum > 0 ? "+\(number)" : sum < 0 ? "\u{2212}\(number)" : ""
      // MyShows publishes only the sum; the others both counts, read out in full.
      let label: String
      if review.source == .myShows {
        label = String(localized: "MediaItem_ReviewLikes", locale: locale)
      } else {
        let helpful = String(localized: "MediaItem_ReviewHelpful", locale: locale)
        let unhelpful = String(localized: "MediaItem_ReviewUnhelpful", locale: locale)
        label = "\(helpful) \(up.formatted(.number.locale(locale))), \(unhelpful) \(down.formatted(.number.locale(locale)))"
      }
      list.append(Counter(kind: .votes, value: value, label: label, symbol: "hand.thumbsdown",
                          leadingSymbol: "hand.thumbsup", sign: sum.signum()))
    }
    return list
  }

  fileprivate static func text(_ body: String, isMarkdown: Bool) -> AttributedString {
    guard isMarkdown, let parsed = try? AttributedString(
      markdown: body,
      options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    ) else { return AttributedString(body) }
    return parsed
  }

  /// Only underline a tag where it opens a web link.
  static func styled(_ text: AttributedString, linksEnabled: Bool) -> AttributedString {
    var styled = text
    for run in text.runs {
      guard let link = run.link else { continue }
      if linksEnabled, ["http", "https"].contains(link.scheme?.lowercased() ?? ""), link.host != nil {
        styled[run.range].underlineStyle = .single
      } else {
        styled[run.range].link = nil
      }
    }
    return styled
  }

  private static func date(_ review: Review, locale: Locale) -> String? {
    if let date = review.postedAt {
      let calendar = Calendar.current
      if calendar.isDateInToday(date) { return String(localized: "Today", locale: locale) }
      if calendar.isDateInYesterday(date) { return String(localized: "Yesterday", locale: locale) }
      return date.formattedForDisplay(.dateTime.day().month(.abbreviated).year().locale(locale))
    }
    return review.date.map { String($0.prefix(10)) }
  }
}

// MARK: - Publications

/// The logo of a publication critics write for: a one-colour wordmark drawn in the text's own
/// colour, so it reads on the green and the red card alike. The rest are named in text.
struct PublicationLogo: Equatable {
  let asset: String
  /// Width over height.
  let aspect: CGFloat

  /// The name as Metacritic and Rotten Tomatoes print it: «The Telegraph (UK)», «TheWrap».
  init?(_ publication: String) {
    var name = publication.lowercased()
    if let bracket = name.range(of: " (") { name = String(name[..<bracket.lowerBound]) }
    if name.hasPrefix("the ") { name.removeFirst(4) }
    name = name.filter { $0.isLetter || $0.isNumber }
    guard let logo = Self.logos[name] else { return nil }
    asset = "publications/\(logo.0)"
    aspect = logo.1
  }

  /// The height that gives every wordmark about the same area: a long one is lower, one in
  /// two or three lines taller. 1 at five to one.
  var relativeHeight: CGFloat { min(max((5 / aspect).squareRoot(), 0.65), 1.35) }

  /// Media.xcassets/publications, each with its own proportions: a replaced file needs its
  /// new width over height here, or the logo is squeezed into the old one's box.
  static let logos: [String: (String, CGFloat)] = [
    "ap": ("associatedpress", 1.13),
    "associatedpress": ("associatedpress", 1.13),
    "avclub": ("avclub", 2.53),
    "bbc": ("bbc", 3.50),
    "bbccom": ("bbc", 3.50),
    "bbcculture": ("bbc", 3.50),
    "chicagosuntimes": ("chicagosuntimes", 12.05),
    "collider": ("collider", 3.07),
    "commonsensemedia": ("commonsensemedia", 9.21),
    "dailytelegraph": ("telegraph", 6.11),
    "empire": ("empire", 3.79),
    "entertainmentweekly": ("entertainmentweekly", 4.71),
    "esquire": ("esquire", 6.81),
    "guardian": ("theguardian", 3.04),
    "hollywoodreporter": ("hollywoodreporter", 4.29),
    "ign": ("ign", 3.32),
    "indiewire": ("indiewire", 5.24),
    "losangelestimes": ("latimes", 8.41),
    "mashable": ("mashable", 6.28),
    "newsweek": ("newsweek", 6.48),
    "newyorker": ("thenewyorker", 8.87),
    "newyorkmagazine": ("vulture", 4.35),
    "newyorktimes": ("newyorktimes", 7.61),
    "rollingstone": ("rollingstone", 5.66),
    "sanfranciscochronicle": ("sfchronicle", 9.75),
    "screendaily": ("screendaily", 3.53),
    "screeninternational": ("screendaily", 3.53),
    "slant": ("slantmagazine", 4.49),
    "slantmagazine": ("slantmagazine", 4.49),
    "telegraph": ("telegraph", 6.11),
    "thewrap": ("thewrap", 7.60),
    "time": ("time", 3.28),
    "timemagazine": ("time", 3.28),
    "times": ("thetimes", 8.49),
    "usatoday": ("usatoday", 6.68),
    "variety": ("variety", 3.53),
    "vulture": ("vulture", 4.35),
    "wallstreetjournal": ("wsj", 11.80),
    "washingtonpost": ("washingtonpost", 6.53),
    "wrap": ("thewrap", 7.60),
  ]
}

public extension Review {
  /// The card carries its publication's logo, not just the name.
  var hasPublicationLogo: Bool { publication.flatMap(PublicationLogo.init) != nil }
}

// MARK: - Card

#if !os(tvOS)
public struct ReviewCard: View {
  let review: Review
  let width: CGFloat?
  let height: CGFloat?
  /// Set: the card is as tall as its text, up to this many lines, unless its place gives it a
  /// height (`ColumnFlow.rowHeight`). Nil: it fills the height it is given.
  let maximumLines: Int?
  let action: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  /// A review no taller than this in larger type is short enough for it.
  @ScaledMetric(relativeTo: .title2) private var grownHeight: CGFloat = 88
  @Environment(\.locale) private var locale

  public init(review: Review, width: CGFloat? = BlockMetrics.textCardWidth, height: CGFloat? = nil,
              maximumLines: Int? = nil, action: @escaping () -> Void) {
    self.review = review
    self.width = width
    self.height = height
    self.maximumLines = maximumLines
    self.action = action
  }

  public var body: some View {
    let presentation = ReviewPresentation(review, locale: locale)
    let excerpt = ReviewPresentation.styled(presentation.excerpt, linksEnabled: false)
    BlockCard(.interactive(action: action), width: width, height: height, fillsHeight: true,
              tint: presentation.tone == .neutral ? nil : presentation.tone?.color) {
      VStack(alignment: .leading, spacing: 8) {
        ReviewHeading(review: presentation)
          .lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
        Group {
          if let maximumLines {
            NaturalHeight {
              ViewThatFits(in: .vertical) {
                OnlyIfShort(limit: grownHeight) { grown(excerpt, font: .title2) }
                OnlyIfShort(limit: grownHeight) { grown(excerpt, font: .title3) }
                Text(excerpt)
                  .font(TypeScale.detailBody)
                  .lineLimit(maximumLines)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          } else if typeSize > .large {
            Text(excerpt)
              .font(TypeScale.detailBody)
              .lineLimit(4)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            ViewThatFits(in: .vertical) {
              grown(excerpt, font: .title2)
              grown(excerpt, font: .title3)
              FillingText(excerpt, font: TypeScale.detailBody)
            }
          }
        }
        .foregroundStyle(Color.Piratic.text)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        ReviewFooter(review: presentation)
          .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .combine)
    }
  }

  private func grown(_ excerpt: AttributedString, font: Font) -> some View {
    Text(excerpt)
      .font(font)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Lets a `ViewThatFits` take the height it needs. Asked for its ideal height it always
/// answers with its first view; here it is offered more than any card has instead, and the
/// views rule themselves out (`OnlyIfShort`).
private struct NaturalHeight: Layout {
  static let unlimited: CGFloat = 5_000

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    subviews.first?.sizeThatFits(offer(proposal)) ?? .zero
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: offer(ProposedViewSize(width: bounds.width, height: proposal.height)))
  }

  /// Half a point more than given: a text offered exactly the height it asked for must not
  /// lose its last line to rounding.
  private func offer(_ proposal: ProposedViewSize) -> ProposedViewSize {
    ProposedViewSize(width: proposal.width, height: proposal.height.map { min($0 + 0.5, Self.unlimited) } ?? Self.unlimited)
  }
}

/// A `ViewThatFits` choice that fits only while it is no taller than `limit`.
private struct OnlyIfShort: Layout {
  let limit: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) else { return .zero }
    return size.height <= limit ? size : CGSize(width: size.width, height: NaturalHeight.unlimited * 2)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: nil))
  }
}
#endif

// MARK: - Reading

/// A review read in full, laid out as an episode's Info: who wrote it and where, the date,
/// the review's own title (or its stars) as the heading, the text, the reactions. The sheet
/// itself is titled «Отзыв», so a long author name or ten stars no longer fight the close
/// button for the bar (Sasha, 2026-11-30).
public struct ReviewReadingContent: View {
  let review: ReviewPresentation
  /// The author's picture, or the caller's initials disc: drawn left of the byline.
  var avatar: AnyView?

  @Environment(\.locale) private var locale
  @ScaledMetric(relativeTo: .footnote) private var markHeight: CGFloat = 16

  public init(review: ReviewPresentation, avatar: AnyView? = nil) {
    self.review = review
    self.avatar = avatar
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      byline
      heading
      ReviewReadingText(text: review.body)
        .accessibilityIdentifier("piratic.review.sheet.body")
      footer
    }
  }

  /// Who wrote it and when: the date and time sit under the name (Sasha, 2026-11-30).
  private var byline: some View {
    HStack(spacing: 12) {
      if let avatar { avatar }
      VStack(alignment: .leading, spacing: 2) {
        if !review.review.author.isEmpty {
          Text(verbatim: review.review.author)
            .font(InfoPopupMetrics.bodyFont.weight(.semibold))
            .foregroundStyle(Color.Piratic.text)
            .lineLimit(2)
        }
        if let date {
          Text(verbatim: date)
            .font(InfoPopupMetrics.captionFont)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  /// Where it was posted in the left corner, the reactions in the right one.
  private var footer: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      source
      Spacer(minLength: 0)
      if !review.counters.isEmpty {
        ReviewCounters(review: review)
      }
    }
    .font(InfoPopupMetrics.captionFont)
    .foregroundStyle(.secondary)
  }

  private var source: some View {
    HStack(spacing: 6) {
      // A critic's review carries the mark in its heading.
      if review.publication == nil {
        MediaScoreLogo(review.source, height: markHeight, style: .color)
          .accessibilityHidden(true)
      }
      Text(verbatim: review.sourceName)
    }
  }

  @ViewBuilder
  private var heading: some View {
    if review.publication != nil {
      PublicationHeading(review: review, textStyle: .title3)
    } else if review.title != nil || review.score != nil || (review.toneTitle != nil && review.tone != .neutral) {
      headingStack
    }
  }

  private var headingStack: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let title = review.title {
        Text(verbatim: title)
          .font(InfoPopupMetrics.titleFont)
          .foregroundStyle(Color.Piratic.text)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let score = review.score, let text = review.scoreText {
        ReviewStars(score: score, text: text, scale: review.scale,
                    font: review.scale > 5 ? InfoPopupMetrics.bodyFont : InfoPopupMetrics.titleFont)
      } else if review.title == nil, let tone = review.toneTitle, review.tone != .neutral {
        Text(verbatim: tone)
          .font(InfoPopupMetrics.titleFont)
          .foregroundStyle(review.tone?.color ?? Color.Piratic.text)
      }
    }
  }

  /// «10 августа 2022 в 14:32»; the time is left out where the source gave a day only.
  private var date: String? {
    guard let postedAt = review.review.postedAt else { return review.date }
    let time = Calendar.current.dateComponents([.hour, .minute], from: postedAt)
    // The time on the viewer's own clock (12/24 h from System Settings), the words in
    // the interface language.
    let style: Date.FormatStyle = time.hour == 0 && time.minute == 0
      ? .dateTime.day().month(.wide).year().locale(locale)
      : .dateTime.day().month(.wide).year().hour().minute().locale(locale.systemClock)
    return postedAt.formattedForDisplay(style)
  }
}

/// Keep the numeric score on one line. When the full star strip cannot fit,
/// use one star beside the value and its original denominator.
struct ReviewStars: View {
  let score: Double
  let text: String
  let scale: Int
  let font: Font

  var body: some View {
    HStack(spacing: 6) {
      ViewThatFits(in: .horizontal) {
        StarRatingRow(value: score, tint: Color.Piratic.text, font: font, count: scale,
                      spacing: scale > 5 ? 0 : 2)
          .fixedSize()
        Image(systemName: "star.fill")
      }
      .accessibilityHidden(true)
      Text(verbatim: "\(text)/\(scale)")
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
    }
    .font(font)
    .foregroundStyle(Color.Piratic.text)
  }
}

public struct ReviewReplyList: View {
  let replies: [TraktCommentReply]
  @Environment(\.locale) private var locale

  public init(replies: [TraktCommentReply]) {
    self.replies = replies
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      ForEach(replies) { reply in
        VStack(alignment: .leading, spacing: 6) {
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            if let author = reply.author {
              Text(verbatim: author)
                .fontWeight(.medium)
                .foregroundStyle(Color.Piratic.text)
            }
            if let date = reply.postedAt {
              Text(verbatim: date.formattedForDisplay(.dateTime.day().month(.wide).year().locale(locale)))
                .foregroundStyle(.secondary)
            }
          }
          .font(InfoPopupMetrics.captionFont)
          if reply.isSpoiler {
            Text("MediaItem_ReviewReplySpoiler")
              .font(InfoPopupMetrics.bodyFont)
              .foregroundStyle(.secondary)
          } else {
            ReviewReadingText(text: ReviewPresentation.text(reply.text, isMarkdown: true))
              .accessibilityIdentifier("piratic.review.reply.\(reply.id)")
          }
        }
      }
    }
  }
}

private struct ReviewReadingText: View {
  let text: AttributedString

  var body: some View {
    Text(ReviewPresentation.styled(text, linksEnabled: linksEnabled))
      .font(InfoPopupMetrics.bodyFont)
      .foregroundStyle(Color.Piratic.text)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var linksEnabled: Bool {
#if os(tvOS)
    false
#else
    true
#endif
  }
}

private extension ReviewPresentation {
  /// How the review was meant, as a glyph of the line it stands in.
  var face: Text? {
    tone.map {
      Text(Image($0.asset, bundle: .module, label: Text(verbatim: toneTitle ?? "")))
        .foregroundStyle($0.color)
    }
  }
}

/// A critic's review is headed as Rotten Tomatoes heads it: the site's mark and the score in
/// bold, and across from them the publication's logo, or its name where we have none (Sasha,
/// 2026-12-25).
private struct PublicationHeading: View {
  let review: ReviewPresentation
  let textStyle: Font.TextStyle

  @ScaledMetric private var logoHeight: CGFloat

  init(review: ReviewPresentation, textStyle: Font.TextStyle) {
    self.review = review
    self.textStyle = textStyle
    _logoHeight = ScaledMetric(wrappedValue: textStyle == .subheadline ? 16 : 24, relativeTo: textStyle)
  }

  var body: some View {
    HStack(spacing: 8) {
      MediaScoreLogo(review.source, height: logoHeight * 1.35, style: .color)
        .accessibilityLabel(Text(verbatim: review.sourceName))
      if let score = review.publicationScore {
        Text(verbatim: score)
          .font(.system(textStyle == .subheadline ? .title2 : .title).bold())
          .monospacedDigit()
          .lineLimit(1)
          .fixedSize()
      } else if review.publicationFace != nil, let face = review.face {
        face.font(.system(textStyle == .subheadline ? .title2 : .title))
      }
      Spacer(minLength: 8)
      name
    }
    // One height for logos and names, so the texts under them start level.
    .frame(height: logoHeight * 1.5)
    .foregroundStyle(Color.Piratic.text)
  }

  @ViewBuilder
  private var name: some View {
    let publication = review.publication ?? ""
    if let logo = PublicationLogo(publication) {
      Image(logo.asset, bundle: .module)
        .renderingMode(.template)
        .resizable()
        .scaledToFit()
        .frame(maxWidth: logoHeight * logo.relativeHeight * logo.aspect, maxHeight: logoHeight * logo.relativeHeight,
               alignment: .trailing)
        .accessibilityLabel(Text(verbatim: publication))
    } else {
      Text(verbatim: publication)
        .font(.system(textStyle).weight(.semibold))
        .lineLimit(1)
        .truncationMode(.tail)
    }
  }
}

private struct ReviewHeading: View {
  let review: ReviewPresentation

  var body: some View {
    if review.publication != nil {
      PublicationHeading(review: review, textStyle: .subheadline)
    } else if let score = review.score, let text = review.scoreText {
      ReviewStars(score: score, text: text, scale: review.scale,
                  font: review.scale > 5 ? InfoPopupMetrics.captionFont : TypeScale.detailBody)
    } else if review.title != nil || review.tone != nil {
      heading
        // Heavier than the review under it, which is set in the same size (Sasha, 2026-12-26).
        .font(TypeScale.detailBody.weight(.medium))
        .foregroundStyle(Color.Piratic.text)
    }
  }

  /// The face is the first glyph of the headline, not a column beside it: a custom symbol
  /// (`review_*.symbolset`, made from `face.smiling`'s template) takes the text's size,
  /// weight and baseline, and a second line starts under it at the card's edge (Sasha,
  /// 2026-12-08). The no-break space keeps it on the first word's line.
  private var heading: Text {
    let title = review.title.map { Text(verbatim: $0) }
    guard let face = review.face else { return title ?? Text(verbatim: "") }
    guard let title else { return face }
    return Text("\(face)\u{00A0}\(title)")
  }
}

private struct ReviewFooter: View {
  let review: ReviewPresentation
  var showsByline = false
  var sourceURL: URL?

  @Environment(\.locale) private var locale
  /// On an iPhone no smaller than the face in the heading (Sasha, 2026-12-26).
  @ScaledMetric(relativeTo: .footnote) private var previewMarkHeight: CGFloat = {
#if os(iOS)
    UIDevice.current.userInterfaceIdiom == .phone ? 20 : 14
#else
    14
#endif
  }()
  @ScaledMetric(relativeTo: .body) private var sheetMarkHeight: CGFloat = {
#if os(tvOS)
    36
#else
    22
#endif
  }()

  var body: some View {
    Group {
      if review.hasCountedCounters {
        ViewThatFits(in: .horizontal) {
          HStack {
            attribution.fixedSize()
            Spacer(minLength: 8)
            counters.fixedSize()
          }
          VStack(alignment: .leading, spacing: 6) {
            attribution
            counters.frame(maxWidth: .infinity, alignment: .trailing)
          }
        }
      } else {
        // No reactions to move to a second line: a critic's long name is cut.
        attribution
      }
    }
    .font(InfoPopupMetrics.captionFont)
    .foregroundStyle(.secondary)
  }

  private var attribution: some View {
    HStack(spacing: showsByline ? 8 : 6) {
      if let sourceURL {
        Link(destination: sourceURL) { source }
      } else if showsByline || review.publication == nil {
        source
      } else if let critic = review.critic {
        // A critic's card carries the mark in its heading: the critic's name stands here.
        Text(verbatim: critic)
          .fontWeight(.medium)
          .lineLimit(1)
          .truncationMode(.tail)
      }
      if showsByline, !review.review.author.isEmpty {
        Text(verbatim: "•")
          .accessibilityHidden(true)
        Text(verbatim: review.review.author)
          .fontWeight(.medium)
          .foregroundStyle(Color.Piratic.text)
      }
      if let date {
        Text(verbatim: date)
          .lineLimit(1)
          .layoutPriority(1)
      }
    }
  }

  private var date: String? {
    guard showsByline, let postedAt = review.review.postedAt else { return review.date }
    return postedAt.formattedForDisplay(.dateTime.day().month(.wide).year().locale(locale))
  }

  @ViewBuilder
  private var source: some View {
    if showsByline {
      HStack(spacing: 8) {
        mark.accessibilityHidden(true)
        Text(verbatim: review.sourceName)
      }
    } else {
      mark.accessibilityLabel(Text(verbatim: review.sourceName))
    }
  }

  private var mark: some View {
    MediaScoreLogo(review.source, height: showsByline ? sheetMarkHeight : previewMarkHeight, style: .color)
  }

  private var counters: some View {
    ReviewCounters(review: review, countedOnly: true)
  }
}

/// A review's reactions: replies, likes, the signed sum of likes and dislikes.
public struct ReviewCounters: View {
  let review: ReviewPresentation
  /// A list's cards and rows: only the reactions someone has left.
  let countedOnly: Bool
  /// A comment's whole line: the replies at its start, the votes at its end.
  let spread: Bool

  public init(review: ReviewPresentation, countedOnly: Bool = false, spread: Bool = false) {
    self.review = review
    self.countedOnly = countedOnly
    self.spread = spread
  }

  @Environment(\.dynamicTypeSize) private var typeSize

  public var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: spread ? .leading : .trailing, spacing: 6))
      : AnyLayout(HStackLayout(spacing: 10))
    return layout {
      ForEach(countedOnly ? review.countedCounters : review.counters) { counter in
        if spread, counter.kind != .replies, !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
        HStack(spacing: counter.kind == .votes ? 6 : 4) {
          if let leading = counter.leadingSymbol {
            Image(systemName: leading)
              .imageScale(.large)
          }
          if !counter.value.isEmpty {
            Text(verbatim: counter.value)
              .monospacedDigit()
              .foregroundStyle(counter.tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.secondary))
          }
          Image(systemName: counter.symbol)
            .imageScale(.large)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: counter.label))
        .accessibilityValue(Text(verbatim: counter.value))
      }
    }
  }
}
