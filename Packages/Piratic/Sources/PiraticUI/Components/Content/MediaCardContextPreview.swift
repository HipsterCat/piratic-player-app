//
//  MediaCardContextPreview.swift
//  PiraticUI
//
//  Apple TV–style sneak peek for poster / video long-press: native art aspect
//  (poster 2:3, wide 16:9), plate hugs the loaded bitmap (no letterbox gutters),
//  and a metadata footer with the title and subtitle.
//  iOS / macOS only in practice: tvOS menus show no sneak peek (the focused
//  card is the preview, as in Apple TV apps).
//

import SwiftUI
import PiraticMedia
import PiraticMetadata
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Artwork + metadata for a card's long-press sneak peek.
public struct MediaCardContextPreviewSpec: Equatable, Sendable {
  public let artworkURLs: [URL]
  public var url: URL? { artworkURLs.first }
  public let aspect: CardAspect
  public let title: String
  /// Secondary line under the title — `2026 · Drama`, `В закладках`, `1h 55m`, …
  public let subtitle: String?
  let reusesShelfArtwork: Bool
  /// A trailer's peek: the title's cover, already on the card, stands in while the video's
  /// own picture is on its way, so a slow connection never leaves a spinner there.
  let waitsWithCover: Bool
  /// A poster or banner title: the footer says what the card under the finger said, by
  /// the same Settings › Карточки switches (original title, year, genre, country, scores),
  /// not a line of its own (Sasha, 2026-12-18: «упускает то что было на карточке»).
  let captionCard: MediaCard?

  public init(url: URL?, aspect: CardAspect, title: String, subtitle: String? = nil) {
    self.init(artworkURLs: [url].compactMap { $0 }, aspect: aspect, title: title,
              subtitle: subtitle, reusesShelfArtwork: false, captionCard: nil)
  }

  private init(artworkURLs: [URL], aspect: CardAspect, title: String, subtitle: String?,
               reusesShelfArtwork: Bool, waitsWithCover: Bool = false, captionCard: MediaCard?) {
    self.waitsWithCover = waitsWithCover
    self.captionCard = captionCard
    self.artworkURLs = artworkURLs
    self.aspect = aspect
    self.title = title
    self.reusesShelfArtwork = reusesShelfArtwork
    self.subtitle = subtitle.flatMap { line in
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed.isEmpty ? nil : trimmed
    }
  }

  /// Decoded already, nothing is fetched for it.
  @MainActor var standIn: PlatformImage? {
    guard waitsWithCover else { return nil }
    return artworkURLs.lazy.compactMap { Artwork.standIn(for: $0) }.first
  }

  /// Max art box while loading / before we know the bitmap's ratio.
  public var artSize: CGSize {
    switch aspect {
    case .poster: return CGSize(width: 280, height: 420)
    case .landscape: return CGSize(width: 340, height: 191)
    case .square: return CGSize(width: 280, height: 280)
    }
  }

  /// Full peek including the metadata footer (preferredContentSize for UIKit).
  public var preferredSize: CGSize {
    preferredSize(art: artSize)
  }

  public func preferredSize(art: CGSize) -> CGSize {
    CGSize(width: art.width, height: art.height + footerHeight)
  }

  var footerHeight: CGFloat {
    // An estimate for UIKit's preferredContentSize; the SwiftUI footer hugs its lines
    // (a minimum height here centred them in a tall plate: Sasha 2026-12-18 «что за отступ»).
    46 + (subtitle == nil ? 0 : 18) + (captionCard == nil ? 0 : 40)
  }

  /// Shrink the max box so it matches the bitmap's aspect — no letterbox gutters.
  public func artDisplaySize(forImageSize imageSize: CGSize) -> CGSize {
    let maxBox = artSize
    guard imageSize.width > 1, imageSize.height > 1 else { return maxBox }
    let scale = min(maxBox.width / imageSize.width, maxBox.height / imageSize.height)
    let width = max(1, (imageSize.width * scale).rounded(.toNearestOrAwayFromZero))
    let height = max(1, (imageSize.height * scale).rounded(.toNearestOrAwayFromZero))
    return CGSize(width: width, height: height)
  }

  public static func from(card: MediaCard,
                          surface: MediaCardContextSurface,
                          images: TitleImageRoute = TitleImageRoute(baseURL: nil),
                          scale: CGFloat = 2) -> MediaCardContextPreviewSpec {
    if let trailer = card.trailer, !trailer.stills.isEmpty, card.isLandscape {
      // The video under the finger, not its title: its picture and name (Sasha, 2027-01-01).
      let name = trailer.youTubeName.flatMap { $0.isEmpty ? nil : $0 }
      return MediaCardContextPreviewSpec(
        artworkURLs: trailer.stills + card.artworkLadder.filter { !trailer.stills.contains($0) },
        aspect: .landscape,
        title: name ?? card.title,
        subtitle: [name == nil ? nil : card.title, card.overlayLabel].compactMap { $0 }.joined(separator: " · "),
        reusesShelfArtwork: false,
        waitsWithCover: true,
        captionCard: nil)
    }

    let aspect: CardAspect
    switch surface {
    case .banner, .episodeRail:
      aspect = .landscape
    case .shelf:
      aspect = card.isLandscape ? .landscape : .poster
    }

    let language = MediaLanguage.current
    let caption = card.sneakPeekSubtitle(surface: surface, language: language)
    let showsPlaybackTime = surface == .episodeRail || (surface == .shelf && card.isLandscape)
    let time = showsPlaybackTime ? card.peekTime(language: language) : nil
    let subtitle = [caption, time].compactMap { $0 }.joined(separator: " · ")

    return MediaCardContextPreviewSpec(
      artworkURLs: card.sneakPeekArtwork(surface: surface, images: images, scale: scale),
      aspect: aspect,
      title: card.title,
      subtitle: subtitle,
      reusesShelfArtwork: surface == .shelf && card.isLandscape && !card.isSeries,
      captionCard: surface == .banner || (surface == .shelf && !card.usesStillChrome) ? card : nil
    )
  }
}

public extension MediaCard {
  /// Artwork URL for the long-press peek — same language ladder as the cell for
  /// posters (`coverURL`), and the same still as macOS hover for series/episodes.
  func sneakPeekArtworkURL(surface: MediaCardContextSurface,
                           images: TitleImageRoute = TitleImageRoute(baseURL: nil),
                           scale: CGFloat = 2) -> URL? {
    sneakPeekArtwork(surface: surface, images: images, scale: scale).first
  }

  fileprivate func sneakPeekArtwork(surface: MediaCardContextSurface,
                                    images: TitleImageRoute, scale: CGFloat) -> [URL] {
    switch surface {
    case .shelf where isLandscape && isSeries && video != nil:
      guard let still = pointerArtwork(images: images, points: 340, scale: scale)
      else { return artworkLadder }
      let urls = [still.primary, still.fallback].compactMap { $0 }
      return urls + artworkLadder.filter { !urls.contains($0) }
    case .shelf, .episodeRail:
      return artworkLadder
    case .banner:
      let urls = [backdropURL, landscapeArtworkURL].compactMap { raw -> URL? in
        guard let raw, !raw.isEmpty else { return nil }
        return URL(string: raw)
      }
      return urls + coverLadder
    }
  }

  /// Secondary line for the context-menu sneak peek — more than the cell caption.
  func sneakPeekSubtitle(surface: MediaCardContextSurface,
                         language: MediaLanguage = .current) -> String? {
    switch surface {
    case .episodeRail:
      return episodePeekReference(language: language)
    case .banner:
      return catalogPeekSubtitle(language: language)
    case .shelf:
      if isLandscape {
        let reference = episodePeekReference(language: language).map { reference in
          let caption = nonEmpty(overlayLabel)
          // A bookmark-only caption may still have an episode resolved for Play.
          // Older snapshots stored the translated caption without the reason.
          return caption == continuePeekHint || caption == "Bookmarked" || caption == "В закладках"
            ? reference : (caption ?? reference)
        }
        return reference ?? nonEmpty(overlayLabel) ?? nonEmpty(continuePeekHint)
          ?? nonEmpty(offeredName) ?? catalogPeekSubtitle(language: language, includesDuration: false)
      }
      return catalogPeekSubtitle(language: language)
    }
  }

  /// Poster / search / library style: `year · genre`, else duration, else one of them.
  private func catalogPeekSubtitle(language: MediaLanguage, includesDuration: Bool = true) -> String? {
    let year = yearLabel
    // Only cartoon / anime genres: name the primary as the kind («Мультфильм»), as the poster does.
    let primary = primaryGenre(language: language)
    let useful = usefulGenre(language: language)
    let genre = useful == primary ? genres.first.map { genreWord($0, language: language) } : useful
    let duration = includesDuration
      ? durationSeconds.flatMap { $0 >= 60 ? RuntimeText(seconds: $0).formatted(.short, language: language) : nil }
      : nil
    switch (year, genre) {
    case let (year?, genre?):
      return "\(year) · \(genre)"
    case let (nil, genre?):
      if let duration, !isSeries { return duration }
      return genre
    case let (year?, nil):
      if let duration, !isSeries { return "\(year) · \(duration)" }
      return year
    case (nil, nil):
      return duration
    }
  }

  private func episodePeekReference(language: MediaLanguage) -> String? {
    guard isSeries, let video else { return nil }
    return EpisodeText(season: season, number: video, seasonCount: seasonCount)
      .text(for: .continueWatchingCard, language: language)
  }

  private func nonEmpty(_ text: String?) -> String? {
    guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines),
          !trimmed.isEmpty else { return nil }
    return trimmed
  }

  fileprivate func peekTime(language: MediaLanguage) -> String? {
    guard let durationSeconds, durationSeconds >= 60,
          let total = RuntimeText(seconds: durationSeconds).text(for: .timeBadge, language: language)
    else { return nil }
    guard !isWatched, let progress, progress.isFinite, progress > 0 else { return total }
    let remaining = RemainingText(progress: progress, durationSeconds: durationSeconds)
      .formatted(MediaSurface.timeBadge.runtimeLength, language: language)
    return remaining
  }
}

/// Sneak peek card: plate hugs the loaded art's aspect + title / secondary footer.
public struct MediaCardContextPreview: View {
  private let spec: MediaCardContextPreviewSpec
  @State private var image: Image?
  @State private var artFrame: CGSize
  @State private var loadFailed = false
  @State private var isLoaded = false

  public init(spec: MediaCardContextPreviewSpec) {
    self.spec = spec
    _artFrame = State(initialValue: spec.artSize)
    _image = State(initialValue: spec.standIn.map(Image.init(platformImage:)))
  }

  public var body: some View {
    VStack(spacing: 0) {
      // The system may give the peek less than it asks for (iPad: about 490 pt of height).
      // The picture gives way, not the words: with a fixed picture the plate was cut on
      // every side and lost its last line, the scores (Sasha's screenshot, 2026-12-24).
      Color.primary.opacity(image == nil ? 0.08 : 0)
        .overlay {
          if let image {
            image
              .resizable()
              .scaledToFill()
              // The cover cross-fades into the video's picture.
              .id(isLoaded)
              .transition(.opacity)
          } else if !loadFailed {
            ProgressView()
              .controlSize(.regular)
          }
        }
        .frame(minWidth: 0, idealWidth: artFrame.width, maxWidth: artFrame.width,
               minHeight: 0, idealHeight: artFrame.height, maxHeight: artFrame.height)
        .clipped()

      VStack(alignment: .leading, spacing: 2) {
        Text(spec.title)
          .font(.headline)
          .foregroundStyle(.primary)
          .lineLimit(2)
          .multilineTextAlignment(.leading)
        if let card = spec.captionCard {
          MediaCardPeekCaption(card: card)
        } else if let subtitle = spec.subtitle {
          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
        }
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 12)
      .frame(minWidth: 0, idealWidth: artFrame.width, maxWidth: artFrame.width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .layoutPriority(1)
      // Peek footer rides the system surface (Apple TV: white / dark plate under art).
      .background(footerBackground)
    }
    .frame(minWidth: 0, idealWidth: artFrame.width, maxWidth: artFrame.width)
    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
#if os(iOS) || os(visionOS) || os(macOS)
    .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
#endif
    .task(id: spec.artworkURLs) {
      await loadArt()
    }
  }

  @MainActor
  private func loadArt() async {
    image = spec.standIn.map(Image.init(platformImage:))
    loadFailed = false
    isLoaded = false
    artFrame = spec.artSize
    let loaded = await spec.loadImage()
    guard !Task.isCancelled else { return }
    if let loaded {
      artFrame = spec.artDisplaySize(forImageSize: loaded.size)
      withAnimation(spec.waitsWithCover ? .easeInOut(duration: 0.25) : nil) {
        isLoaded = true
        image = Image(platformImage: loaded)
      }
    } else {
      loadFailed = true
    }
  }

  private var footerBackground: Color {
#if os(macOS)
    Color(nsColor: .windowBackgroundColor)
#elseif os(tvOS)
    // tvOS has no systemBackground; `Color.Piratic.background` is clear (page fill).
    Color.Piratic.glassSubstitute
#else
    Color(uiColor: .systemBackground)
#endif
  }
}

/// What a peek knows of a title beyond its card: TMDB's country and genres, from the
/// metadata the title-page prefetch already warmed for the cards on screen (Sasha
/// 2026-12-18: «страну у субтайтла оригинального названия … после даты жанры»). Set once
/// at launch by the app; nil leaves the peek with the card's own words.
public enum MediaCardPeekFacts {
  public struct Facts: Equatable, Sendable {
    public var country: String?
    public var genres: [Genre]
    public init(country: String?, genres: [Genre]) {
      self.country = country
      self.genres = genres
    }
  }

  @MainActor public static var fetch: ((MediaCard) async -> Facts?)?
}

/// The peek's lines under its title. The peek is the card opened up, so it says more than
/// the card whatever Settings › Cards hides there: the other name · country, the date or
/// year · genres, then the scores (those by the card settings). A score placed on the
/// artwork is said here too: the peek's footer is its only words.
private struct MediaCardPeekCaption: View {
  let card: MediaCard
  @State private var facts: MediaCardPeekFacts.Facts?

  private var settings: MediaCardDisplaySettings.Snapshot { MediaCardDisplaySettings.shared.snapshot }

  /// The other name, always (Sasha 2026-12-18: «всегда показывать название в оригинале …
  /// под заголовком»): the original when the card's title is the translation, the
  /// translation when the reader prefers originals. The card's own second line otherwise,
  /// as the card draws it under Settings › Cards.
  private var originalTitle: String? {
    if let other = card.otherTitle { return other }
    guard settings.showOriginalTitle, let subtitle = card.subtitle,
          !subtitle.isEmpty, subtitle != card.title else { return nil }
    return subtitle
  }

  private var country: String? {
    if let country = card.country?.trimmingCharacters(in: .whitespacesAndNewlines), !country.isEmpty {
      return country
    }
    return facts?.country
  }

  /// «Одиссея» · «The Odyssey · США», as the title page's caption under the logo.
  private var nameLine: String? {
    TitleLogoCaption.withCountry(originalTitle, country: country)
  }

  private var genres: [Genre] {
    card.genres.isEmpty ? (facts?.genres ?? []) : card.genres
  }

  /// «15 июля 2026 · Боевик, Приключения»; one genre when two don't fit (no «Бо…»).
  private func metaLine(genreLimit: Int) -> String? {
    if let tour = card.concertContinuation {
      return [card.yearLabel, tour].compactMap { $0 }.joined(separator: " · ")
    }
    var words: [String] = []
    for genre in genres {
      let word = card.genreWord(genre)
      if !words.contains(word) { words.append(word) }
      if words.count == genreLimit { break }
    }
    let parts = [card.yearLabel, words.isEmpty ? nil : words.joined(separator: ", ")].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var scores: MediaScores? {
    let placement = MediaCardChromePlacement(rawValue: settings.ratingPlacementRaw)
      ?? MediaCardDisplayPreferences.defaultRatingPlacement
    let base: MediaScores
    if RatingFeature.combinedEnabled {
      guard placement != .hidden else { return nil }
      let source = MediaCardRatingSource(rawValue: settings.ratingSourceRaw)
        ?? MediaCardDisplayPreferences.defaultRatingSource
      base = card.displayScores(source: source)
    } else {
      base = card.scores
    }
    let shown = base.filteringPosterSources(imdb: settings.showIMDbRating,
                                            kinopoisk: settings.showKinopoiskRating)
    return shown.hasDisplayableScore ? shown : nil
  }

  private func metaText(_ line: String) -> some View {
    Text(line)
      .font(.subheadline)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: true, vertical: false)
  }

  private var needsFacts: Bool {
    card.genres.isEmpty || (card.country ?? "").isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      if let nameLine {
        // The country goes when the name leaves it no room: no «Guardians… Vol. 3 ·…».
        ViewThatFits(in: .horizontal) {
          metaText(nameLine)
          Text(originalTitle ?? nameLine)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      if let full = metaLine(genreLimit: 2) {
        ViewThatFits(in: .horizontal) {
          metaText(full)
          if let short = metaLine(genreLimit: 1), short != full { metaText(short) }
          // Neither fits whole: the shorter one, cut at the end.
          Text(metaLine(genreLimit: 1) ?? full)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      if let scores {
        MediaScoresView(scores,
                        limit: 2,
                        showsVotes: settings.showVoteCount,
                        collapsesVotesToFit: true,
                        sortByVotes: settings.sortRatingsByVotes,
                        fadedIcons: settings.fadedRatingIcons,
                        fitAlignment: .leading)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .task(id: card.id) {
      guard needsFacts, let fetch = MediaCardPeekFacts.fetch else { return }
      let found = await fetch(card)
      guard !Task.isCancelled, found != facts else { return }
      facts = found
    }
  }
}

#if DEBUG
#Preview("Sneak peek portrait") {
  MediaCardContextPreview(spec: .from(card: PreviewSample.film.card(), surface: .shelf))
    .padding(40)
    .background(Color.gray.opacity(0.35))
}

#Preview("Sneak peek landscape") {
  MediaCardContextPreview(spec: .from(card: PreviewSample.episodes[2], surface: .shelf))
    .padding(40)
    .background(Color.gray.opacity(0.35))
}
#endif
