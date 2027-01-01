//
//  TitleEntity.swift
//  Piratic
//
//  A kino.pub title as the system sees it: Spotlight results, Siri, Shortcuts and
//  Siri Suggestions. See docs/engineering/siri-spotlight.md for the Apple guidance
//  this follows (App Intents `IndexedEntity` + `OpenIntent`, WWDC24/25/26).
//

import AppIntents
import Foundation
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticUI
#if canImport(CoreSpotlight) && !os(tvOS)
import CoreSpotlight
import UniformTypeIdentifiers
#endif

/// One title — a film or a series — by its kino.pub id, with the poster the rows paint.
///
/// Spotlight's row and its preview show one line under the name (Sasha 2026-12-16, after
/// Apple TV's «Drama · 2022 · 4 Seasons» and Konsensus' «Dec 18 • 2 hr 32 min •
/// Watchlist»): what it is, the genre, the year, how long or how many seasons, then where
/// the viewer stands with it — never the synopsis, which said nothing a search needs.
///
/// The poster is a **local file** (`TitlePosterFiles`): Spotlight draws a result's picture
/// from its index, not from the network, so a remote URL shows a blank plate.
struct TitleEntity: AppEntity, Sendable {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(
    name: LocalizedStringResource("SystemTitle_Type", defaultValue: "Title"))
  static let defaultQuery = TitleEntityQuery()

  /// The kino.pub item id, as text: what every link and intent carries.
  let id: String
  let name: String
  /// Original and alternative names, so an English query finds a Russian card.
  let alternateNames: [String]
  /// «Сериал · Комедия · 2025 · 2 сезона» — `spotlightFacts(of:)`.
  let facts: [String]
  /// «2 сезон, 8 серия · Вы подписаны» — `spotlightStatus(...)`.
  let status: [String]
  let isSeries: Bool
  let year: Int?
  /// The card's genres as its caption words them («Мультсериал», not «Анимация»).
  let genres: [String]
  /// A film's runtime from the card; nil for a series and for a listed card without one.
  let runtimeSeconds: Int?
  /// The scores the card already holds; nothing is fetched for Spotlight.
  let imdb: Double?
  let kinopoisk: Double?
  /// The cover the catalogue paints (`MediaCard.coverURL`), copied to `posterFile`.
  let coverURL: URL?
  /// Where the poster was copied for the system; nil until it has been fetched once.
  var posterFile: URL?

  var itemID: Int? { Int(id) }

  /// The poster's bytes for the index: Spotlight runs outside the app and cannot read a
  /// file in its container, so the picture travels inside the item.
  var posterData: Data? { posterFile.flatMap { try? Data(contentsOf: $0) } }

  /// The line under the name: facts, then the viewer's status.
  var metaLine: String? {
    let parts = facts + status
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  var displayRepresentation: DisplayRepresentation {
    DisplayRepresentation(
      title: "\(name)",
      subtitle: metaLine.map { "\($0)" },
      image: posterData.map { DisplayRepresentation.Image(data: $0) })
  }

  /// A series known only from one of its episode cards: the series' name, «Сериал» and
  /// the year, never the episode.
  init(episodeCard card: MediaCard) {
    id = String(card.itemID)
    name = card.title
    alternateNames = card.searchNames.filter { $0 != card.title }
    facts = [card.isSeries ? String(localized: "Kind_series_One") : nil, card.year.map(String.init)]
      .compactMap { $0 }
    status = []
    isSeries = card.isSeries
    year = card.year
    genres = []
    runtimeSeconds = nil
    imdb = nil
    kinopoisk = nil
    coverURL = URL(string: card.coverURL)
    posterFile = TitlePosterFiles.existingFile(for: card.itemID)
  }

  init(card: MediaCard, status: [String] = [], posterFile: URL? = nil) {
    id = String(card.itemID)
    name = card.title
    alternateNames = card.searchNames.filter { $0 != card.title }
    facts = Self.spotlightFacts(of: card)
    self.status = status
    isSeries = card.isSeries
    year = card.year
    genres = card.genres.map { card.genreWord($0) }
    runtimeSeconds = card.isSeries ? nil : card.durationSeconds
    imdb = card.imdbRating
    kinopoisk = card.kinopoiskRating
    coverURL = URL(string: card.coverURL)
    self.posterFile = posterFile ?? TitlePosterFiles.existingFile(for: card.itemID)
  }

  /// «IMDb 7,8 · КП 7,5» — the scores the card holds, in the viewer's number format.
  var scoresLine: String? {
    let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
    let parts = [imdb.map { "IMDb \($0.formatted(format))" },
                 kinopoisk.map { "\(String(localized: "Filter_KP_Short")) \($0.formatted(format))" }]
      .compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Everything the index is written with, as one stable value: a title whose card
  /// brought nothing new is not written again (`TitleSpotlightIndex`). FNV-1a, so it is
  /// the same on every launch, and short, so the persisted map stays small.
  var indexSignature: String {
    let fields: [String] = [
      name, alternateNames.joined(separator: "\u{1F}"), metaLine ?? "",
      genres.joined(separator: "\u{1F}"), runtimeSeconds.map(String.init) ?? "",
      imdb.map { String($0) } ?? "", kinopoisk.map { String($0) } ?? "",
      posterFile == nil ? "0" : "1",
    ]
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in fields.joined(separator: "\u{1E}").utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01b3
    }
    return String(hash, radix: 36)
  }
}

// MARK: - The line under the name

extension TitleEntity {
  /// What it is, the genre, the year, then a series' seasons (one season: its episodes)
  /// or a film's runtime: «Сериал · Комедия · 2025 · 2 сезона», «Фильм · Боевик · 2012 ·
  /// 2ч 23м». The card's own words (`genreWord`, `yearLabel`, `bannerDurationText`), so
  /// it reads as the app does; «Мультсериал» is both kind and genre and is said once.
  static func spotlightFacts(of card: MediaCard) -> [String] {
    var parts: [String] = []
    let genre = card.catalogDetail()
    let genreSaysKind = card.genres.first.map { card.kindKey(forGenreID: $0.id) != nil } ?? false
    if !genreSaysKind {
      parts.append(String(localized: String.LocalizationValue(card.isSeries ? "Kind_series_One" : "Kind_movies_One")))
    }
    if let genre { parts.append(genre) }
    if let year = card.yearLabel { parts.append(year) }
    if let length = card.bannerDurationText() { parts.append(length) }
    return parts
  }

  /// Where the viewer stands, as the app's rows say it: the episode Continue Watching
  /// resumes («2 сезон, 8 серия») or the time a film has left («Ещё 32м»), a followed
  /// series' new episodes («3 новые серии»), «Просмотрено»; then «Вы подписаны» or
  /// «В закладках».
  static func spotlightStatus(title card: MediaCard, resuming: MediaCard?, unwatched: Int?,
                              following: Bool, bookmarked: Bool) -> [String] {
    var parts: [String] = []
    let state = card.viewerState
    if let resuming, card.isSeries, let episode = resuming.video {
      parts.append(EpisodeText(season: resuming.season, number: episode,
                               seasonCount: card.seasonCount ?? resuming.seasonCount, noun: card.episodeNoun).formatted(.short))
    } else if !card.isSeries, !state.isWatched,
              let progress = resuming?.progress ?? state.resumeFraction, progress > 0,
              let duration = card.durationSeconds ?? resuming?.durationSeconds, duration > 0 {
      parts.append(RemainingText(progress: progress, durationSeconds: duration).formatted(.short))
    } else if following, let count = NewEpisodesCountText(unwatched, noun: card.episodeNoun) {
      parts.append(count.formatted().capitalizedFirst)
    } else if state.isWatched || state.watchedEpisodes?.isComplete == true {
      parts.append(String(localized: "Watched"))
    }
    if following {
      parts.append(String(localized: "Tracking"))
    } else if bookmarked {
      parts.append(String(localized: "Bookmarked"))
    }
    return parts
  }
}

private extension String {
  var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

#if canImport(CoreSpotlight) && !os(tvOS)
extension TitleEntity: IndexedEntity {
  /// What Spotlight matches and draws. The row and its preview print `contentDescription`
  /// under the name (the display representation's subtitle is not shown there, 2026-12-16),
  /// so that is the one line of facts and status; the stars are `rating`, the scores
  /// beside them `ratingDescription`. Only what the card already holds.
  var attributeSet: CSSearchableItemAttributeSet {
    let set = CSSearchableItemAttributeSet(contentType: .movie)
    set.title = name
    set.displayName = name
    set.alternateNames = alternateNames
    set.contentDescription = metaLine
    set.keywords = alternateNames + [name]
    if !genres.isEmpty { set.genre = genres.joined(separator: ", ") }
    if let runtimeSeconds { set.duration = NSNumber(value: runtimeSeconds) }
    if let score = imdb ?? kinopoisk {
      // Core Spotlight's rating is 0…5 stars; the line says the scores themselves.
      set.rating = NSNumber(value: (score / 2 * 10).rounded() / 10)
      set.ratingDescription = scoresLine
    }
    set.thumbnailData = posterData
    if let year, let date = Calendar(identifier: .gregorian).date(from: DateComponents(year: year)) {
      set.contentCreationDate = date
    }
    return set
  }
}
#endif

// MARK: - Query

/// How the system turns an id or a spoken name back into a title. Reads what the app
/// already holds first — the personal rows and the records behind them — and asks
/// kino.pub only for what it has never seen.
struct TitleEntityQuery: EntityStringQuery {
  func entities(for identifiers: [TitleEntity.ID]) async throws -> [TitleEntity] {
    var found: [TitleEntity] = []
    for identifier in identifiers {
      guard let id = Int(identifier) else { continue }
      if let known = await TitleEntityCatalog.entity(itemID: id) {
        found.append(known)
      } else if let fetched = try? await TitleEntityCatalog.fetch(itemID: id) {
        found.append(fetched)
      }
    }
    return found
  }

  /// Siri's «Продолжить Декстер»: the viewer's own titles first, then the catalogue.
  func entities(matching string: String) async throws -> [TitleEntity] {
    let local = await TitleEntityCatalog.personal().filter { entity in
      ([entity.name] + entity.alternateNames).contains { $0.localizedStandardContains(string) }
    }
    guard local.isEmpty else { return local }
    return try await TitleEntityCatalog.search(string)
  }

  /// What Shortcuts and Siri offer before anything is typed: Continue Watching, then
  /// the watchlist.
  func suggestedEntities() async throws -> [TitleEntity] {
    Array(await TitleEntityCatalog.personal().prefix(20))
  }
}

// MARK: - Catalog

/// The titles the viewer has something to do with, read from `ContentStore` — the same
/// rows Home and Library paint, so the system offers what the app shows.
@MainActor
enum TitleEntityCatalog {
  /// Order is priority: what to resume, what is followed or bookmarked, what was watched.
  static let personalRows: [RowKey] = [.continueWatching, .watchlist, .unfinishedSerials,
                                       .allBookmarks, .history]

  /// One entity per title across the personal rows (and bookmark folders), worded from
  /// the title's record rather than an episode card.
  static func personal(context: AppContext = .shared) -> [TitleEntity] {
    let store = context.contentStore
    let folderKeys = store.rows.keys.filter { if case .folder = $0 { true } else { false } }
    // Where each title sits, for its status: the row itself is the newest word on it.
    var resuming: [Int: MediaCard] = [:]
    for card in store.cards(.continueWatching) where resuming[card.itemID] == nil {
      resuming[card.itemID] = card
    }
    var followed: [Int: MediaCard] = [:]
    for card in store.cards(.watchlist) where followed[card.itemID] == nil {
      followed[card.itemID] = card
    }
    let bookmarked = Set(([RowKey.allBookmarks] + folderKeys).flatMap { store.cards($0).map(\.itemID) })
    var seen = Set<Int>()
    var entities: [TitleEntity] = []
    for key in personalRows + folderKeys {
      for card in store.cards(key) where !card.opensCollection && card.itemID > 0 {
        guard seen.insert(card.itemID).inserted else { continue }
        if let titleCard = titleCard(for: card, context: context) {
          let follow = followed[card.itemID]
          let status = TitleEntity.spotlightStatus(
            title: titleCard, resuming: resuming[card.itemID],
            unwatched: follow?.unwatchedEpisodes ?? titleCard.unwatchedEpisodes,
            following: follow != nil || titleCard.viewerState.isFollowing == true,
            bookmarked: bookmarked.contains(card.itemID) || titleCard.viewerState.isBookmarked)
          entities.append(TitleEntity(card: titleCard, status: status))
        } else {
          // An episode card whose series nothing else holds (Continue Watching from
          // another device): its name and kind, without the episode's wording.
          entities.append(TitleEntity(episodeCard: card))
        }
      }
    }
    return entities
  }

  static func entity(itemID: Int, context: AppContext = .shared) -> TitleEntity? {
    titleCard(itemID: itemID, context: context).map { TitleEntity(card: $0) }
  }

  static func fetch(itemID: Int, context: AppContext = .shared) async throws -> TitleEntity {
    let item = try await context.contentService.fetchDetails(for: String(itemID)).item
    return TitleEntity(card: MediaCard(item))
  }

  static func search(_ query: String, context: AppContext = .shared) async throws -> [TitleEntity] {
    let page = try await context.contentService.search(query: query, page: 1, perPage: 10)
    return page.items.map { TitleEntity(card: MediaCard($0)) }
  }

  /// The title's own card for a row card: an episode card in Continue Watching words
  /// the episode, the system wants the series.
  private static func titleCard(for card: MediaCard, context: AppContext) -> MediaCard? {
    if card.video == nil, card.season == nil { return card }
    return titleCard(itemID: card.itemID, context: context)
  }

  /// A title's card from its record in the store, else from the payload the player or
  /// the title page last cached.
  private static func titleCard(itemID: Int, context: AppContext) -> MediaCard? {
    let ref = MediaRef(itemID: itemID, season: nil, number: nil)
    if let record = context.contentStore.records.record(for: ref) {
      return MediaCard(ref: ref, entity: record.entity, state: record.reported,
                       kinopubWideSpecified: record.kinopubWideSpecified)
    }
    if let listed = ListedItemCache.shared.item(id: itemID) {
      return MediaCard(listed)
    }
    return context.localProgressStore.snapshot(for: itemID).map { MediaCard($0) }
  }
}
