//
//  MediaCardListFacts.swift
//  PiraticUI
//
//  What a source's list says about a title beyond its poster card, and the lines the
//  «Список» rows make of it (`CatalogMediaRow`, Apple TV's `TVPageTitleRowCell`).
//

import Foundation
import KinoPubBackend
import PiraticMedia

/// The facts a list sent that only a list row has room for. A class: `MediaCard` is copied
/// by the hundred and is large already, so it carries one pointer more, not a dozen fields.
public final class MediaCardListFacts: Hashable, Sendable {
  public struct Values: Hashable, Sendable {
    /// Kept here and not in `MediaCard.overview`, which banners and heroes draw.
    public var overview: String?
    /// Every production country, by name; `MediaCard.country` is the first alone.
    public var countries: [String] = []
    /// The day it came out, however long ago (`MediaCard.releaseDate` is for recent ones).
    public var releaseDate: Date?
    /// The year a finished series ended.
    public var endYear: Int?
    /// A film's running time.
    public var runtimeMinutes: Int?
    public var seasons: Int?
    public var episodes: Int?
    /// The Russian age rating: 0, 6, 12, 16, 18.
    public var russianAge: Int?
    /// `PG-13`, `TV-MA`.
    public var americanAge: String?
    /// Comma-separated names, as Кинопаб sends them.
    public var directors: String?
    public var cast: String?
    /// The kind of dub: «Любительский многоголосый».
    public var voice: String?
    public var audioTracks: Int?
    public var hasAC3 = false

    public init() {}
  }

  public let values: Values

  public init(_ fill: (inout Values) -> Void) {
    var values = Values()
    fill(&values)
    self.values = values
  }

  /// What a Кинопаб listing sends with every title.
  public convenience init(_ item: MediaItem) {
    self.init { facts in
      facts.overview = item.plot
      facts.countries = item.countries.map(\.title)
      facts.directors = item.director
      facts.cast = item.cast
      facts.voice = item.voice
      facts.audioTracks = item.langs
      facts.hasAC3 = (item.ac3 ?? 0) > 0
      // Only a title's own page lists its seasons.
      facts.seasons = item.seasons?.count
    }
  }

  public static func == (lhs: MediaCardListFacts, rhs: MediaCardListFacts) -> Bool {
    lhs === rhs || lhs.values == rhs.values
  }

  /// The plot is compared, not hashed: cards are hashed on every diff.
  public func hash(into hasher: inout Hasher) {
    hasher.combine(values.releaseDate)
    hasher.combine(values.runtimeMinutes)
    hasher.combine(values.episodes)
  }
}

/// A list row's lines. A row says at least what a captioned poster does, whatever
/// Settings › Cards hides there (Sasha, 2026-12-26).
public struct MediaCardListText: Sendable {
  public let title: String
  /// The other name: the original, or the translation for who prefers originals.
  public let otherTitle: String?
  /// «3 марта 2013 – 2020 · Канада, Ирландия · Сериал · Боевик, Драма · 6 сезонов, 89 серий · 18+».
  public let facts: String?
  /// What the copy is: «4K · AC3 · 5 аудиодорожек · Многоголосый». Кинопаб only.
  public let quality: String?
  public let overview: String?
  /// «Режиссёр: … · В ролях: …». Кинопаб only.
  public let people: String?

  public init(_ card: MediaCard, language: MediaLanguage = .current) {
    let list = card.listFacts?.values ?? MediaCardListFacts.Values()
    title = card.title
    otherTitle = card.listOtherTitle

    facts = Self.line([
      Self.date(card, list, language: language),
      Self.countries(card, list, language: language),
      Self.genres(card, language: language),
      Self.length(card, list, language: language),
      Self.age(list, language: language),
    ])
    quality = Self.line([
      card.is4K ? "4K" : card.isHD ? "HD" : nil,
      card.is3D ? "3D" : nil,
      list.hasAC3 ? "AC3" : nil,
      AudioTrackCountText(list.audioTracks)?.formatted(language: language),
      list.voice?.listTrimmed,
    ])
    overview = (list.overview ?? card.overview)?
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .joined(separator: " ")
      .listTrimmed
    people = Self.line([
      Self.names(list.directors, limit: 2).map { names in
        Self.labelled(names.count > 1 ? "MediaItem_Directors" : "Person_Role_Director", names)
      },
      Self.names(list.cast, limit: 5).map { Self.labelled("Starring.short", $0) },
    ])
  }

  /// The dot is held to the part before it: a new line never begins with «· 18+».
  private static func line(_ parts: [String?]) -> String? {
    let parts = parts.compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: "\u{00A0}· ")
  }

  private static func date(_ card: MediaCard, _ list: MediaCardListFacts.Values, language: MediaLanguage) -> String? {
    let day = card.releaseDate ?? list.releaseDate
    guard let start = day.map({ ReleaseDayText($0).formatted(language: language) }) ?? card.year.map(String.init)
    else { return nil }
    guard card.isSeries, let year = card.year, let end = list.endYear ?? card.yearEnd, end > year else { return start }
    return day == nil ? "\(start)–\(end)" : "\(start) – \(end)"
  }

  private static func countries(_ card: MediaCard, _ list: MediaCardListFacts.Values,
                                language: MediaLanguage) -> String? {
    let names = list.countries.isEmpty ? [card.country].compactMap { $0 } : list.countries
    return names.prefix(3)
      .map { CountryName.localized($0, language: language) }
      .filter { !$0.isEmpty }
      .joined(separator: ", ")
      .listTrimmed
  }

  /// «Сериал» unless a genre says it already («Мультсериал»), then up to three genres.
  private static func genres(_ card: MediaCard, language: MediaLanguage) -> String? {
    let shown = card.genres.prefix(3)
    let words = shown.map { card.genreWord($0, language: language) }.joined(separator: ", ").listTrimmed
    let saysSeries = shown.contains { card.kindKey(forGenreID: $0.id) != nil }
    guard card.isSeries, !saysSeries else { return words }
    let series = NSLocalizedString("Kind_series_One", comment: "What the title is, in a list row")
    return line([series, words])
  }

  private static func length(_ card: MediaCard, _ list: MediaCardListFacts.Values,
                             language: MediaLanguage) -> String? {
    guard card.isSeries else {
      let seconds = list.runtimeMinutes.map { $0 * 60 } ?? card.durationSeconds ?? 0
      return RuntimeText(seconds: seconds).formatted(.short, language: language)?.unbroken
    }
    let counts = [SeasonCountText(list.seasons ?? card.seasonCount)?.formatted(language: language),
                  EpisodesLeftText(list.episodes ?? card.episodeCount)?.formatted(language: language)]
    return counts.compactMap { $0?.unbroken }.joined(separator: ", ").listTrimmed
  }

  private static func age(_ list: MediaCardListFacts.Values, language: MediaLanguage) -> String? {
    let russian = list.russianAge.map { "\($0)+" }
    let american = list.americanAge?.listTrimmed
    return language == .ru ? russian ?? american : american ?? russian
  }

  private static func names(_ list: String?, limit: Int) -> [String]? {
    let names = (list ?? "").split(separator: ",")
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .prefix(limit)
    return names.isEmpty ? nil : Array(names)
  }

  private static func labelled(_ key: String, _ names: [String]) -> String {
    "\(NSLocalizedString(key, comment: "Before names in a list row")): \(names.joined(separator: ", "))"
  }
}

public extension MediaCard {
  /// The name `title` is not: the original under a translation, the translation under an
  /// original. Nil when there is one name.
  var otherTitle: String? {
    [originalTitle, catalogTitle]
      .compactMap { $0?.listTrimmed }
      .first { $0 != title }
  }

  /// `otherTitle`, or what the source files as the second name — a concert's tour.
  fileprivate var listOtherTitle: String? {
    if let otherTitle { return otherTitle }
    guard video == nil, let subtitle = subtitle?.listTrimmed,
          subtitle.caseInsensitiveCompare(title) != .orderedSame else { return nil }
    return subtitle
  }

  /// A catalogue item's card for a «Список» row. Not every card carries the facts: a card
  /// kept on disk has none, and would differ from the fresh one on every launch.
  static func listRow(_ item: MediaItem) -> MediaCard {
    var card = MediaCard(item)
    card.listFacts = MediaCardListFacts(item)
    return card
  }
}

private extension String {
  /// «2 сезона» stays on one line: the number does not end a line without its word.
  var unbroken: String { replacingOccurrences(of: " ", with: "\u{00A0}") }

  /// Without the spaces around it; nil when nothing is left.
  var listTrimmed: String? {
    let text = trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }
}
