//
//  CatalogMediaRow.swift
//  PiraticUI
//
//  Poster + everything a list knows of a title: the «Список» layout of every page of titles.
//

import SwiftUI
import KinoPubBackend

/// A full-width list row for a media title: the poster, both names, and everything the
/// source's list said of it (`MediaCardListText`). Never poorer than a captioned poster
/// (Sasha, 2026-12-26). What can be done with it stands beside the row (`catalogRowActions`).
public struct CatalogMediaRow: View {
  public let card: MediaCard
  /// Invalidate when Appearance › Covers changes — same key `MediaCardView` reads so
  /// list rows follow the poster grid's Russian / English cover pick.
  @AppStorage(CoverArtworkPreferences.languageKey) private var coverLanguage = ""
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass

  public init(card: MediaCard) {
    self.card = card
  }

  public init(item: MediaItem) {
    self.card = .listRow(item)
  }

  public var body: some View {
    let _ = coverLanguage
    let _ = ShownCards.shared.note(card)
    let text = MediaCardListText(card)
    HStack(alignment: .top, spacing: Metrics.spacing) {
      poster
        .frame(width: Metrics.posterWidth, height: Metrics.posterHeight)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.posterCorner, style: .continuous))

      VStack(alignment: .leading, spacing: Metrics.lineSpacing) {
        // One text, so a long second name goes on under the first and neither is cut.
        Text(names(text))
          .lineLimit(3)
          .fixedSize(horizontal: false, vertical: true)

        if let facts = text.facts {
          line(facts, limit: isCompact ? 3 : 2)
        }
        scoresAndQuality(text)
        if let overview = text.overview {
          line(overview, limit: isCompact ? 3 : 2, color: Color.Piratic.text)
        }
        if !isCompact, let people = text.people {
          line(people, limit: 1)
        }

        // A filmography row: every part they had, one per line.
        ForEach(creditLines, id: \.self) { credit in
          line("• " + credit, limit: 2)
        }
      }
      .multilineTextAlignment(.leading)
      .frame(maxWidth: .infinity, minHeight: Metrics.posterHeight, alignment: .leading)
    }
    .padding(.vertical, Metrics.verticalPadding)
    .contentShape(Rectangle())
  }

  private var isCompact: Bool { horizontalSizeClass == .compact }

  private func names(_ text: MediaCardListText) -> AttributedString {
    var names = AttributedString(text.title)
    names.font = TypeScale.detailSection
    names.foregroundColor = Color.Piratic.text
    if let other = text.otherTitle {
      var second = AttributedString("  " + other)
      second.font = TypeScale.cardMeta
      second.foregroundColor = Color.Piratic.subtitle
      names += second
    }
    return names
  }

  private func line(_ text: String, limit: Int, color: Color = Color.Piratic.subtitle) -> some View {
    Text(verbatim: text)
      .font(TypeScale.cardMeta)
      .foregroundStyle(color)
      .lineLimit(limit)
  }

  /// Side by side where there is room; on an iPhone the scores drop their votes to fit and
  /// the copy's quality goes under them.
  @ViewBuilder
  private func scoresAndQuality(_ text: MediaCardListText) -> some View {
    if isCompact {
      if scores.hasDisplayableScore { scoresLine(fitting: true) }
      if let quality = text.quality { line(quality, limit: 2) }
    } else if scores.hasDisplayableScore || text.quality != nil {
      HStack(spacing: Metrics.spacing) {
        if scores.hasDisplayableScore {
          scoresLine(fitting: false).fixedSize()
        }
        if let quality = text.quality { line(quality, limit: 1) }
      }
    }
  }

  private func scoresLine(fitting: Bool) -> some View {
    MediaScoresView(
      scores,
      showsVotes: settings.showVoteCount,
      collapsesVotesToFit: fitting,
      sortByVotes: settings.sortRatingsByVotes,
      fadedIcons: settings.fadedRatingIcons,
      fitAlignment: .leading
    )
    .font(TypeScale.cardMeta)
    .foregroundStyle(Color.Piratic.subtitle)
  }

  private var settings: MediaCardDisplaySettings.Snapshot { MediaCardDisplaySettings.shared.snapshot }

  /// Same pick as the grid caption: the chosen source when the aggregate is on, every
  /// score under its own logo when it is off.
  private var scores: MediaScores {
    let base: MediaScores
    if RatingFeature.combinedEnabled {
      let source = MediaCardRatingSource(rawValue: settings.ratingSourceRaw)
        ?? MediaCardDisplayPreferences.defaultRatingSource
      base = card.displayScores(source: source)
    } else {
      base = card.scores
    }
    return base.filteringPosterSources(imdb: settings.showIMDbRating,
                                       kinopoisk: settings.showKinopoiskRating)
  }

  private var creditLines: [String] {
    if !card.creditLines.isEmpty { return card.creditLines }
    if let role = card.creditRole, !role.isEmpty { return [role] }
    return []
  }

  /// Same ladder as the poster grid (`coverURL` → kino.pub), every step of it, decoded at
  /// the row's size: two `CachedRemoteImage`s without a size left rows blank when both
  /// first picks failed, while the grid's loader went on down the ladder.
  private var poster: some View {
    let ladder = card.artworkLadder
    // The cover's colours, once any launch has seen them, instead of the grey plate
    // (the poster grid's plate does the same, `MediaCardView`).
    let colors = ladder.lazy.compactMap { Artwork.colors(for: $0) }.first
    return ZStack {
      if let colors {
        ArtworkColorMesh(colors: colors, brightness: ArtworkColorMesh.placeholderBrightness)
      } else {
        ArtworkPlate()
        Image(systemName: card.isSeries ? "tv" : "film")
          .font(.system(size: 18, weight: .regular))
          .foregroundStyle(.tertiary)
          .accessibilityHidden(true)
      }
      if !ladder.isEmpty {
        FallbackRemoteImage(
          urls: ladder,
          size: CGSize(width: Metrics.posterWidth, height: Metrics.posterHeight),
          keepsImageWhileReloading: true
        )
      }
    }
  }

  fileprivate enum Metrics {
    static let spacing: CGFloat = 14
    static let lineSpacing: CGFloat = 4
    static let posterWidth: CGFloat = 80
    static let posterHeight: CGFloat = 120
    static let posterCorner: CGFloat = 8
    static let verticalPadding: CGFloat = 12
  }
}

extension CatalogMediaRow {
  /// How tall a row is at least: the cover and its padding.
  nonisolated static var rowHeight: CGFloat { Metrics.posterHeight + Metrics.verticalPadding * 2 }
}

/// A row still loading, as tall as a real one.
public struct CatalogMediaRowPlaceholder: View {
  public init() {}

  public var body: some View {
    HStack(spacing: CatalogMediaRow.Metrics.spacing) {
      ArtworkPlate()
        .frame(width: CatalogMediaRow.Metrics.posterWidth, height: CatalogMediaRow.Metrics.posterHeight)
        .clipShape(RoundedRectangle(cornerRadius: CatalogMediaRow.Metrics.posterCorner, style: .continuous))
      VStack(alignment: .leading, spacing: 10) {
        Color.Piratic.placeholder.frame(height: 14).frame(maxWidth: 220)
        Color.Piratic.placeholder.frame(height: 12).frame(maxWidth: 320)
        Color.Piratic.placeholder.frame(height: 12).frame(maxWidth: 160)
        Color.Piratic.placeholder.frame(height: 12)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, CatalogMediaRow.Metrics.verticalPadding)
    .accessibilityHidden(true)
  }
}

public extension MediaCard {
  /// "Series · 2024 Drama" — same facts the poster caption already carries. The one
  /// line a title gets in the system's lists (Spotlight, Siri) through `TitleEntity`.
  var listMetaLine: String? {
    var parts: [String] = []
    if isSeries, !captionSaysSeriesKind() {
      parts.append(String(localized: String.LocalizationValue("Kind_series_One")))
    }
    if let caption = catalogCaption() {
      parts.append(caption)
    }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Every name the title goes by — the catalogue's and the original — for matching
  /// a typed query (Spotlight finds «Dexter» under «Декстер»).
  var searchNames: [String] {
    var names = [catalogTitle]
    if let originalTitle, !originalTitle.isEmpty, originalTitle != catalogTitle { names.append(originalTitle) }
    // A title card's subtitle is its original name; an episode card's is the episode.
    if video == nil, let subtitle, !subtitle.isEmpty, !names.contains(subtitle) { names.append(subtitle) }
    return names
  }
}

#if DEBUG
#Preview("Catalog list row") {
  VStack(spacing: 0) {
    CatalogMediaRow(card: MediaCard(
      id: 1,
      posterURL: "",
      title: "Insidious: Out of the Further",
      isSeries: false,
      year: 2026
    ))
    Divider()
    CatalogMediaRow(card: MediaCard(
      id: 2,
      posterURL: "",
      title: "The Last Airbender",
      isSeries: true,
      year: 2010
    ))
  }
  .padding(.horizontal)
  .background(Color.Piratic.background)
}
#endif
