//
//  KnownTitles.swift
//  Piratic
//
//  The titles the viewer has to do with: pages opened and trailers played lately, what was watched
//  on this device, subscriptions and bookmarks. Search puts them over strangers of the same match
//  (Sasha, 2027-01-02: «я искал то что недавно открывал… или что у меня в истории или что у меня в
//  подписках закладках»). All of it is already on the device: nothing is asked for.
//

import Foundation
import KinoPubBackend
import PiraticUI

/// A copy taken once for a query's answer, so a bookmark added meanwhile never moves a row that
/// is on screen.
struct KnownTitles {
  struct Title: Codable, Equatable {
    /// Кинопаб's id, or a TMDB title's stand-in (`ExternalTitle`).
    var itemID: Int
    /// `movie/603`, when a Кинопаб title's page knew it.
    var tmdbKey: String?
    var title: String
    var originalTitle: String?
    var year: Int?
    var isSeries: Bool

    var names: [String] { [title, originalTitle].compactMap { $0 }.filter { !$0.isEmpty } }
  }

  /// Those whose names are known, the latest opened first.
  private(set) var titles: [Title] = []
  private var ids: Set<Int> = []
  /// Normalized name → the years of the titles called so. TMDB's row of a Кинопаб title is often
  /// told by nothing else until the worker links them.
  private var years: [String: Set<Int>] = [:]

  init() {}

  @MainActor
  init(titles: [Title], ids: Set<Int> = []) {
    self.ids = ids
    var listed: Set<Int> = []
    for title in titles {
      if let key = title.tmdbKey, let external = ExternalTitle(tmdbKey: key) { self.ids.insert(external.itemID) }
      self.ids.insert(title.itemID)
      if listed.insert(title.itemID).inserted { self.titles.append(title) }
      guard let year = title.year else { continue }
      for name in title.names { years[Self.normalized(name), default: []].insert(year) }
    }
  }

  func contains(_ itemID: Int) -> Bool { ids.contains(itemID) }

  /// By id, or by a name within a year (Кинопаб and TMDB date a series a year apart now and then).
  func contains(_ itemID: Int, names: [String], year: Int?) -> Bool {
    if ids.contains(itemID) { return true }
    guard let year, !years.isEmpty else { return false }
    return names.contains { name in
      years[UnifiedSearch.normalize(name)]?.contains { abs($0 - year) <= 1 } ?? false
    }
  }

  /// The viewer's own titles whose name holds every typed word, the latest opened first.
  func named(_ query: String, limit: Int) -> [Title] {
    Array(titles.lazy.filter { SearchSuggestion.matches(query, in: $0.names) }.prefix(limit))
  }

  /// The same title under another id, learned before its answer was shown.
  mutating func add(_ itemID: Int) { ids.insert(itemID) }

  /// Rows with the known ones first **among equal matches**: a known title named exactly so leads;
  /// any other whose name holds every typed word passes the strangers over it, never an exact name.
  /// The rest keep their order.
  static func first<Row>(_ rows: [Row], isKnown: (Row) -> Bool, isExact: (Row) -> Bool,
                         matches: (Row) -> Bool) -> [Row] {
    let marked = rows.map { (row: $0, known: isKnown($0), exact: isExact($0)) }
    guard marked.contains(where: \.known) else { return rows }
    var out = marked.filter { $0.known && $0.exact }.map(\.row)
    /// Where the strangers since the last exact name begin.
    var strangers = out.count
    for entry in marked where !(entry.known && entry.exact) {
      if entry.exact {
        out.append(entry.row)
        strangers = out.count
      } else if entry.known, matches(entry.row) {
        out.insert(entry.row, at: strangers)
        strangers += 1
      } else {
        out.append(entry.row)
      }
    }
    return out
  }

  /// A history of hundreds is read again for every query; its names are folded once.
  @MainActor private static var folded: [String: String] = [:]

  @MainActor private static func normalized(_ name: String) -> String {
    if let known = folded[name] { return known }
    if folded.count > 5000 { folded = [:] }
    let result = UnifiedSearch.normalize(name)
    folded[name] = result
    return result
  }

  @MainActor
  static func current() -> KnownTitles {
    let bookmarked = BookmarkMembershipStore.shared.listedTitles.values.reduce(into: Set<Int>()) { $0.formUnion($1) }
    let history = AppContext.shared.localProgressStore
    var titles = RecentTitles.shared.titles
    titles += history.allEntries().map { Title($0.item) }
    titles += FollowedSeriesStore.shared.followed.map { series in
      Title(itemID: series.itemID, title: series.title, originalTitle: series.originalTitle,
            year: SavedTitles.facts(for: series.itemID)?.year, isSeries: true)
    }
    titles += LocalFollowStore.shared.follows.map {
      Title(itemID: $0.itemID, title: $0.title, year: $0.year, isSeries: true)
    }
    titles += LocalBookmarkStore.shared.bookmarks.map {
      Title(itemID: $0.itemID, title: $0.title, year: $0.year, isSeries: $0.isSeries)
    }
    return KnownTitles(titles: titles, ids: bookmarked.union(history.lastPlayedByItemID().keys))
  }
}

extension KnownTitles.Title {
  init(_ card: MediaCard) {
    // History names the episode after the title.
    let namesEpisode = card.season != nil
    self.init(itemID: card.itemID, tmdbKey: card.trailer?.tmdbKey,
              title: namesEpisode ? card.catalogTitle.withoutEpisodeReference : card.catalogTitle,
              originalTitle: namesEpisode ? card.originalTitle?.withoutEpisodeReference : card.originalTitle,
              year: card.year, isSeries: card.isSeries)
  }

  init(_ item: MediaItem, tmdbKey: String? = nil) {
    self.init(itemID: item.id, tmdbKey: tmdbKey, title: item.localizedTitle, originalTitle: item.originalTitle,
              year: item.year > 0 ? item.year : nil, isSeries: item.isSeriesTitle)
  }
}

/// The last titles whose page was opened or whose trailer was played, latest first. This device
/// only, in `Caches/`.
@MainActor
final class RecentTitles {
  static let shared = RecentTitles()
  nonisolated static let limit = 200

  private let file: URL
  /// Written off the main actor, in order.
  private let queue = DispatchQueue(label: "Piratic.RecentTitles", qos: .utility)
  private(set) lazy var titles: [KnownTitles.Title] = (try? Data(contentsOf: file))
    .flatMap { try? JSONDecoder().decode([KnownTitles.Title].self, from: $0) } ?? []

  init(file: URL? = nil) {
    self.file = file
      ?? (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("RecentTitles.json")
  }

  func note(_ title: KnownTitles.Title) {
    guard !title.names.isEmpty, title != titles.first else { return }
    var title = title
    // A page that has just opened does not know its TMDB id yet; last time it did.
    title.tmdbKey = title.tmdbKey ?? titles.first { $0.itemID == title.itemID }?.tmdbKey
    titles = Array(([title] + titles.filter { $0.itemID != title.itemID }).prefix(Self.limit))
    let kept = titles
    let file = file
    queue.async {
      guard let data = try? JSONEncoder().encode(kept) else { return }
      try? data.write(to: file, options: .atomic)
    }
  }

  func clear() {
    titles = []
    let file = file
    queue.async { try? FileManager.default.removeItem(at: file) }
  }

  /// Everything noted so far is on disk.
  func flush() { queue.sync {} }
}
