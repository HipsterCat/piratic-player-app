//
//  ServerContinue.swift
//  Piratic
//
//  What the viewer started on their Plex, Jellyfin and Emby servers, for «Продолжить»: the
//  servers' places, whose titles they are in our catalogue, and the cards of the ones no
//  other source has on the row (`ContinueWatchingServerMerge` decides which those are).
//  Asks the servers and our worker alone, never kino.pub.
//

import Combine
import CoreMediaServers
import Foundation
import KinoPubBackend
import Observation
import PiraticMedia
import PiraticMetadata
import PiraticUI

@MainActor
final class ServerContinue {
  static let shared = ServerContinue()

  /// The title in our catalogue, found by the server's ids.
  struct Title: Codable, Hashable, Sendable {
    /// `movie/603`, `tv/1396`.
    var tmdb: String?
    /// The title's kino.pub cards.
    var kinopubIDs: [Int] = []
    /// Its names in our catalogue. A server's are in the language its library is kept in
    /// (Sasha, 2026-12-25: «Слово пацана» stood in English in the Russian app).
    var name: String?
    var original: String?
  }

  struct Entry: Codable, Hashable, Sendable {
    let sourceID: UUID
    let place: MediaServerPlace
    /// Nil until the worker has been asked about it.
    var title: Title?
    /// The episode's name in the app's language, when we know one.
    var episodeName: String?

    /// The stand-in of a title kino.pub lacks.
    var external: ExternalTitle? {
      let parts = title?.tmdb?.split(separator: "/") ?? []
      guard parts.count == 2, let id = Int(parts[1]) else { return nil }
      return ExternalTitle(tmdbID: id, isSeries: parts[0] == "tv")
    }

    /// The server's own name only until ours is known.
    var name: String { title?.name ?? place.title }

    /// The title's card, whichever source has it. `known`: the titles that are on the row or
    /// were played here, one of whose cards it must be to meet them.
    func itemID(known: Set<Int>, usesKinoPub: Bool) -> Int? {
      guard let title else { return nil }
      guard usesKinoPub, let first = title.kinopubIDs.first else { return external?.itemID }
      return title.kinopubIDs.first(where: known.contains) ?? first
    }

    func isTitle(_ itemID: Int) -> Bool {
      title?.kinopubIDs.contains(itemID) == true || external?.itemID == itemID
    }

    /// What a title page or the player opens with when kino.pub has nothing to say of it.
    @MainActor var item: MediaItem? {
      guard let external else { return nil }
      let poster = AppContext.shared.metadataService.images
        .url(.poster, tmdb: external.tmdbKey, width: PersonFilmography.posterPixelWidth)
      return external.item(title: name, originalTitle: title?.name == nil ? nil : title?.original, year: place.year,
                           posterURL: poster?.absoluteString,
                           imdb: place.keys.first { $0.hasPrefix("imdb:") }.map { String($0.dropFirst(5)) })
    }
  }

  /// Signed in to kino.pub: a title it has goes by its card there (`HomeCatalog.fetch`).
  lazy var usesKinoPub = (AppContext.shared.accessTokenService.token() as AccessToken?) != nil

  private var places: [UUID: [Entry]] = [:]
  private var askedAt: [UUID: Date] = [:]
  private var refreshing: Task<Void, Never>?
  private var watching: AnyCancellable?
  /// Titles taken off the row by hand, by their ids: off until they are played there again.
  private var dismissed: [String: Date]
  private let defaults: UserDefaults
  private let file: URL?

  private static let dismissedKey = "serverContinue.dismissed.v1"
  /// The row is asked for on every visit; a server, no more often than this.
  static let freshness: TimeInterval = 60

  init(defaults: UserDefaults = .standard,
       directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) {
    self.defaults = defaults
    file = directory?.appending(path: "ServerContinue.json")
    dismissed = defaults.dictionary(forKey: Self.dismissedKey) as? [String: Date] ?? [:]
    if let file, let data = try? Data(contentsOf: file),
       let kept = try? JSONDecoder().decode([Entry].self, from: data) {
      places = Dictionary(grouping: kept, by: \.sourceID)
    }
  }

  // MARK: - Asking the servers

  /// Reads the servers again, those asked longer than `age` ago. Not while something plays:
  /// nobody sees the row then.
  func refresh(olderThan age: TimeInterval = freshness) async {
    startWatching()
    await MediaServers.shared.readKept()
    if let refreshing { return await refreshing.value }
    guard PlaybackSession.shared.currentManager == nil else { return }
    let sources = TVSourceStore.shared.servers
    let due = sources.filter { source in askedAt[source.id].map { Date().timeIntervalSince($0) >= age } ?? true }
    let gone = Set(places.keys).subtracting(sources.map(\.id))
    guard !due.isEmpty || !gone.isEmpty else { return }
    let task = Task { await read(due, forgetting: gone) }
    refreshing = task
    await task.value
    refreshing = nil
  }

  private func read(_ sources: [TVSource], forgetting gone: Set<UUID>) async {
    let before = places
    for id in gone { places[id] = nil }
    for source in sources { askedAt[source.id] = Date() }
    await withTaskGroup(of: (UUID, [MediaServerPlace]?).self) { group in
      for source in sources { group.addTask { (source.id, await MediaServers.shared.places(on: source)) } }
      // One that did not answer keeps what it said last.
      for await (id, found) in group {
        guard let found else { continue }
        let known = Dictionary((places[id] ?? []).map { ($0.place.keys, $0) }, uniquingKeysWith: { first, _ in first })
        places[id] = found.map { place in
          let kept = known[place.keys]
          let sameEpisode = kept?.place.season == place.season && kept?.place.episode == place.episode
          return Entry(sourceID: id, place: place, title: kept?.title, episodeName: sameEpisode ? kept?.episodeName : nil)
        }
      }
    }
    let counted = await nameTitles()
    await nameEpisodes()
    readAhead()
    guard places != before || counted else { return }
    save()
    // Home repaints as it does for a fresher list: once the player is gone, if one is up.
    NotificationCenter.default.post(name: .continueWatchingReplaced, object: nil)
  }

  /// The latest places' episodes and files, behind the row.
  private func readAhead() {
    let latest = TVSourceStore.shared.servers.flatMap { source in
      (places[source.id] ?? []).filter { !isDismissed($0.place) }.map { (source: source, place: $0.place) }
    }.sorted { $0.place.playedAt > $1.place.playedAt }
    Task { await MediaServers.shared.readAhead(latest) }
  }

  /// Every read asks: a title kino.pub got since goes by its card there. The client keeps an
  /// answer for hours, so mostly nothing is sent. True when a series' season count is news.
  private func nameTitles() async -> Bool {
    let keys = places.values.flatMap { $0 }.flatMap { Self.queries(for: $0.place) }
    guard !keys.isEmpty, let titles = AppContext.shared.metadataService.catalogTitles,
          let found = await titles.byAny(keys) else { return false }
    var matched = places.mapValues { entries in
      entries.map { entry in
        var entry = entry
        entry.title = Self.title(of: entry.place, in: found)
        return entry
      }
    }
    // Those kino.pub lacks have no name in that answer; how many seasons there are, none has.
    let asked = matched.values.flatMap { $0 }.compactMap { $0.title?.name == nil || $0.place.isSeries ? $0.title?.tmdb : nil }
    let rows = asked.isEmpty ? [:] : await titles.rows(tmdb: asked) ?? [:]
    for (id, entries) in matched {
      let before = Dictionary((places[id] ?? []).map { ($0.place.itemID, $0.title) }, uniquingKeysWith: { first, _ in first })
      matched[id] = entries.map { entry in
        var entry = entry
        entry.title = entry.title.map { Self.named($0, by: rows, before: before[entry.place.itemID] ?? nil) }
        return entry
      }
    }
    places = matched
    return SeasonCountStore.shared.learn(rows)
  }

  /// The title with our row's names, when it has none of its own; not answered this time, it
  /// keeps the names it had.
  nonisolated static func named(_ title: Title, by rows: [String: CatalogTitlesClient.ListTitle], before: Title?) -> Title {
    guard title.name == nil, let tmdb = title.tmdb else { return title }
    var title = title
    if let row = rows[tmdb] {
      title.name = row.title
      title.original = row.originalTitle
    } else if before?.tmdb == tmdb {
      title.name = before?.name
      title.original = before?.original
    }
    return title
  }

  /// The row shows a dozen cards: the older places are not asked about.
  private static let namedEpisodes = 20

  /// The episodes' names in the app's language, a season at a time (TMDB's list, the title
  /// page's own cache).
  private func nameEpisodes() async {
    struct Season: Hashable {
      let tmdb: String
      let number: Int
    }
    func seasonKey(_ entry: Entry) -> Season? {
      guard let tmdb = entry.title?.tmdb, tmdb.hasPrefix("tv/"), let number = entry.place.season else { return nil }
      return Season(tmdb: tmdb, number: number)
    }
    let latest = places.values.flatMap { $0 }.sorted { $0.place.playedAt > $1.place.playedAt }.prefix(Self.namedEpisodes)
    let seasons = Set(latest.compactMap(seasonKey))
    guard !seasons.isEmpty else { return }
    let service = AppContext.shared.metadataService
    let language = MediaLanguage.current.rawValue
    var names: [Season: [Int: String]] = [:]
    await withTaskGroup(of: (Season, [EpisodeSchedule]).self) { group in
      for season in seasons {
        let identity = MediaIdentity(kinopubId: 0, imdb: nil, kinopoisk: nil, title: "", originalTitle: "", year: 0,
                                     isSeries: true, linkedTMDB: season.tmdb)
        group.addTask { (season, await service.schedule(for: identity, season: season.number, language: language)) }
      }
      for await (season, episodes) in group where !episodes.isEmpty {
        names[season] = Dictionary(episodes.compactMap { episode in episode.name.map { (episode.episodeNumber, $0) } },
                                   uniquingKeysWith: { first, _ in first })
      }
    }
    for (id, entries) in places {
      places[id] = entries.map { entry in
        guard let season = seasonKey(entry), let answered = names[season], let number = entry.place.episode else { return entry }
        var entry = entry
        entry.episodeName = Self.episodeName(ours: answered[number], server: entry.place.episodeTitle, number: number)
        return entry
      }
    }
  }

  /// Our name of the episode; the server's only when it is in the app's language too.
  nonisolated static func episodeName(ours: String?, server: String?, number: Int? = nil,
                                      language: MediaLanguage = .current) -> String? {
    let names = [ours, server].compactMap { EpisodeTitle.meaningful($0, number: number) }
    return names.first { EpisodeTitle.isWritten($0, in: language) }
  }

  /// The place's ids as the worker names them, the surest first.
  nonisolated static func queries(for place: MediaServerPlace) -> [String] {
    queries(keys: place.keys, isSeries: place.isSeries)
  }

  nonisolated static func queries(keys: [String], isSeries: Bool) -> [String] {
    ["imdb:", "tmdb:", "tvdb:"].flatMap { catalogue in
      keys.filter { $0.hasPrefix(catalogue) }.compactMap { key in
        let value = key.dropFirst(catalogue.count)
        switch catalogue {
        case "tmdb:": return "tmdb:\(isSeries ? "tv" : "movie")/\(value)"
        // TheTVDB numbers films apart from series, and the worker holds the series'.
        case "tvdb:": return isSeries ? key : nil
        default: return key
        }
      }
    }
  }

  nonisolated static func title(of place: MediaServerPlace, in found: [String: CatalogTitle]) -> Title {
    title(keys: place.keys, isSeries: place.isSeries, in: found)
  }

  nonisolated static func title(keys: [String], isSeries: Bool, in found: [String: CatalogTitle]) -> Title {
    let queries = queries(keys: keys, isSeries: isSeries)
    let kind = isSeries ? "tv/" : "movie/"
    let match = queries.lazy.compactMap { found[$0] }.first { $0.ids["tmdb"]?.hasPrefix(kind) ?? true }
    let own = queries.first { $0.hasPrefix("tmdb:") }.map { String($0.dropFirst(5)) }
    return Title(tmdb: match?.ids["tmdb"] ?? own, kinopubIDs: match?.kinopubIDs ?? [],
                 name: match?.title?.ru.flatMap { $0.isEmpty ? nil : $0 },
                 original: match?.title?.original.flatMap { $0.isEmpty ? nil : $0 })
  }

  /// A server connected or removed, and the player closed: what was just watched there has
  /// moved on.
  private func startWatching() {
    guard watching == nil else { return }
    watching = PlaybackSession.shared.managerChanges
      .map { $0 != nil }
      .removeDuplicates()
      .dropFirst()
      .filter { !$0 }
      // The last report of the place goes out as the player closes.
      .debounce(for: .seconds(3), scheduler: RunLoop.main)
      .sink { [weak self] _ in Task { await self?.refresh(olderThan: 0) } }
    watchServers()
  }

  private func watchServers() {
    withObservationTracking {
      _ = TVSourceStore.shared.servers.map(\.id)
    } onChange: { [weak self] in
      Task { @MainActor in
        self?.watchServers()
        await self?.refresh()
      }
    }
  }

  private func save() {
    guard let file, let data = try? JSONEncoder().encode(places.values.flatMap { $0 }) else { return }
    try? data.write(to: file, options: .atomic)
  }

  // MARK: - The row

  /// The places to show, by the same rules a play on this device goes by.
  func entries(rules: ContinueWatchingOrder.Rules, now: Date = Date()) -> [Entry] {
    let connected = Set(TVSourceStore.shared.servers.map(\.id))
    return places.filter { connected.contains($0.key) }.values.flatMap { $0 }
      .filter { entry in
        let place = entry.place
        guard entry.title != nil, !isDismissed(place) else { return false }
        return ContinueWatchingOrder.qualifyingPlayDate(
          place.playedAt, position: place.position > 0 ? place.position : nil, rules: rules, now: now) != nil
      }
      .sorted { ($0.place.playedAt, $0.place.itemID) > ($1.place.playedAt, $1.place.itemID) }
  }

  /// The place a card shows (`MediaCard.serverID`).
  func entry(for card: MediaCard) -> Entry? {
    guard let serverID = card.serverID else { return nil }
    return places[serverID]?.first {
      $0.isTitle(card.itemID) && $0.place.season == card.season && $0.place.episode == card.video
    }
  }

  /// The page of a title that is on the row from a server alone.
  func item(for itemID: Int) -> MediaItem? {
    guard ExternalTitle(itemID: itemID) != nil else { return nil }
    return places.values.lazy.flatMap { $0 }.first { $0.external?.itemID == itemID }?.item
  }

  // MARK: - Taken off by hand

  /// The title left Continue Watching by the viewer's hand (hidden, marked watched). Only a
  /// watched mark is sent to the server, by `MediaServers.setWatched`.
  func dismiss(itemID: Int, at date: Date = Date()) {
    let keys = places.values.flatMap { $0 }.filter { $0.isTitle(itemID) }.flatMap { Self.queries(for: $0.place) }
    guard !keys.isEmpty else { return }
    // Past the row's longest window a dismissed place is off it by its date.
    let oldest = date.addingTimeInterval(-ContinueWatchingOrder.Rules(weeks: ContinueWatchingOrder.Rules.weekOptions.max() ?? 52).window)
    dismissed = dismissed.filter { $0.value > oldest }
    for key in keys { dismissed[key] = date }
    defaults.set(dismissed, forKey: Self.dismissedKey)
  }

  func isDismissed(_ place: MediaServerPlace) -> Bool {
    Self.queries(for: place).contains { key in dismissed[key].map { place.playedAt <= $0 } ?? false }
  }
}

/// The server a card goes on from gave nothing, and no other source has the title.
struct ServerPlaceError: LocalizedError {
  let kind: TVSource.Kind
  var errorDescription: String? { String(format: String(localized: "MediaItem_ServerPlayFailed"), kind.title) }
}
