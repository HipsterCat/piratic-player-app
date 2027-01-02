//
//  SearchSuggestions.swift
//  Piratic
//
//  The Mac field's drop-down while somebody types (Sasha, 2026-12-23: «слева то должны быть
//  подсказки быстрые по вводу… а справа и по ентеру бы искать»). Two light sources, never the
//  full search: kino.pub's keyless type-ahead (`SearchAutocomplete`) and the worker's
//  `/v1/search/suggest`. The full search runs on Return or «Показать все» (`SearchView`).
//

import Foundation
import KinoPubBackend
import PiraticMetadata
import PiraticUI

/// One title of the drop-down.
struct SearchSuggestion: Identifiable, Hashable {
  enum Source: Hashable {
    case kinopub(Int)
    /// `movie/603`.
    case tmdb(String)
  }

  let source: Source
  let title: String
  let originalTitle: String?
  let year: Int?
  let isSeries: Bool
  var posterURL: URL?
  var id: Source { source }

  init(source: Source, title: String, originalTitle: String?, year: Int?, isSeries: Bool, posterURL: URL? = nil) {
    self.source = source
    self.title = title
    self.originalTitle = originalTitle
    self.year = year
    self.isSeries = isSeries
    self.posterURL = posterURL
  }

  /// "Матрица / The Matrix (1999)", or "Матч (2012)" for a title with one name.
  init(entry: SearchAutocompleteEntry, posterURL: URL? = nil) {
    var names = entry.value
    var year: Int?
    if names.hasSuffix(")"), let open = names.range(of: " (", options: .backwards),
       let typed = Int(names[open.upperBound...].dropLast()) {
      year = typed
      names = String(names[..<open.lowerBound])
    }
    let original = names.range(of: " / ").map { String(names[$0.upperBound...]).trimmingCharacters(in: .whitespaces) }
    self.init(source: .kinopub(entry.id), title: entry.title,
              originalTitle: original.flatMap { $0.isEmpty ? nil : $0 }, year: year,
              isSeries: ["serial", "docuserial", "tvshow"].contains(entry.type ?? ""), posterURL: posterURL)
  }

  /// «Home Sweet Hell · 2014», «2010 · Сериал»: the original name only when it is what the
  /// typed text matched, or «Север ада» under «home sweet» reads as a mistake.
  func caption(for query: String) -> String? {
    let original = Self.matches(query, in: [title]) ? nil
      : originalTitle.flatMap { Self.matches(query, in: [$0]) ? $0 : nil }
    let parts = [original, year.map(String.init), isSeries ? "Kind_series_One".localized : nil].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// A title of the viewer's own (`KnownTitles`).
  init(known: KnownTitles.Title, images: TitleImageRoute, posterWidth: Int) {
    let external = ExternalTitle(itemID: known.itemID)
    let poster = external.map { images.url(.poster, tmdb: $0.tmdbKey, width: posterWidth) }
      ?? images.url(.poster, kinopubID: known.itemID, imdb: nil, width: posterWidth)
    self.init(source: external.map { .tmdb($0.tmdbKey) } ?? .kinopub(known.itemID), title: known.title,
              originalTitle: known.originalTitle.flatMap { $0.isEmpty || $0 == known.title ? nil : $0 },
              year: known.year, isSeries: known.isSeries,
              posterURL: CoverArtwork.editedURL(poster, titleID: known.itemID))
  }

  /// Its page's id: a TMDB title's is the stand-in one.
  var itemID: Int? {
    switch source {
    case .kinopub(let id): id
    case .tmdb(let key): ExternalTitle(tmdbKey: key)?.itemID
    }
  }

  private var names: [String] { [title, originalTitle].compactMap { $0 } }

  /// Every typed word begins a word of one of the names. kino.pub's type-ahead is fuzzy:
  /// «нолан» answers «Ноль».
  static func matches(_ query: String, in names: [String]) -> Bool {
    let typed = UnifiedSearch.normalize(query).split(separator: " ")
    guard !typed.isEmpty else { return false }
    return names.contains { name in
      let words = UnifiedSearch.normalize(name).split(separator: " ")
      return typed.allSatisfy { part in words.contains { $0.hasPrefix(part) } }
    }
  }

  func isSameTitle(as other: SearchSuggestion) -> Bool {
    guard let year, let otherYear = other.year, abs(year - otherYear) <= 1 else { return false }
    return !Set(names.map(UnifiedSearch.normalize)).isDisjoint(with: other.names.map(UnifiedSearch.normalize))
  }

  /// What each source shows at most until the other has answered.
  static let firstLimit = 4
  static let limit = 7

  /// kino.pub's answer cut to real matches, a title named exactly so first, a film's 3D copy
  /// folded into the film.
  static func relevant(_ rows: [SearchSuggestion], for query: String) -> [SearchSuggestion] {
    let kept = unique(rows.filter { matches(query, in: $0.names) })
    return kept.filter { $0.isNamed(query) } + kept.filter { !$0.isNamed(query) }
  }

  func isNamed(_ query: String) -> Bool {
    let wanted = UnifiedSearch.normalize(query)
    return names.contains { UnifiedSearch.normalize($0) == wanted }
  }

  /// Which of several titles of one name matters now is TMDB's to say: kino.pub's type-ahead has
  /// no dates, and a premiere of tomorrow is not on it yet («Спасатели Малибу», Sasha 2027-01-02).
  static func waitsForTMDB(_ rows: [SearchSuggestion], for query: String) -> Bool {
    rows.contains { $0.isNamed(query) }
  }

  /// A source's answer with the viewer's own titles in it: those it missed are added, and all of
  /// them go over strangers that match as well.
  static func withKnown(_ rows: [SearchSuggestion], known: KnownTitles, own: [SearchSuggestion],
                        for query: String) -> [SearchSuggestion] {
    KnownTitles.first(unique(rows + own), isKnown: { row in
      known.contains(row.itemID ?? 0, names: row.names, year: row.year)
    }, isExact: { $0.isNamed(query) }, matches: { matches(query, in: $0.names) })
  }

  /// How many of the viewer's own titles are added to a source's answer.
  static let ownLimit = 3

  /// Both answers at once: the titles named so, TMDB's order first, then TMDB's share of the rest.
  static func together(tmdb: [SearchSuggestion], kinopub: [SearchSuggestion], for query: String) -> [SearchSuggestion] {
    let named = tmdb.filter { $0.isNamed(query) } + kinopub.filter { $0.isNamed(query) }
    let rest = tmdb.filter { !$0.isNamed(query) }
    return adding(rest.prefix(firstLimit) + kinopub.filter { !$0.isNamed(query) } + rest.dropFirst(firstLimit), to: named)
  }

  /// `shown` with what a later source found. Rows on screen never move: a click is on its way.
  static func adding(_ later: [SearchSuggestion], to shown: [SearchSuggestion]) -> [SearchSuggestion] {
    Array(unique(shown + later).prefix(limit))
  }

  private static func unique(_ rows: [SearchSuggestion]) -> [SearchSuggestion] {
    rows.reduce(into: []) { kept, row in
      if !kept.contains(where: { $0.id == row.id || $0.isSameTitle(as: row) }) { kept.append(row) }
    }
  }
}

#if os(macOS)
@MainActor
@Observable
final class SearchSuggestions {
  static let shared = SearchSuggestions()

  private(set) var query = ""
  /// The last answer, for `answeredQuery`: it stays up while the next one is on its way.
  private(set) var titles: [SearchSuggestion] = []
  private(set) var people: [TitleSearch.Person] = []
  private(set) var answeredQuery = ""
  /// Every source has been heard, found or not.
  private(set) var isFinished = true

  @ObservationIgnored private var items: [String: MediaItem] = [:]
  /// The picked row as the item its page opens on, by its Kinopub id. Kept by `shared`
  /// whichever field it was picked in: that is where the page looks (`standIn`).
  @ObservationIgnored private var picked: (id: Int, title: SearchSuggestion, found: CatalogTitle?)?
  @ObservationIgnored private var task: Task<Void, Never>?

  /// Long enough that a word typed at speed is one question, short enough not to be felt.
  private static let pause: Swift.Duration = .milliseconds(150)
  /// How long kino.pub's rows wait for TMDB's order (`waitsForTMDB`).
  private static let tmdbPatience: Swift.Duration = .milliseconds(700)
  /// One letter is every title there is.
  private static let minimumLength = 2
  /// The row's picture is under 20 pt wide.
  private static let posterPixelWidth = 92

  /// Follows the field; a new letter cancels the question before it.
  func update(query raw: String, signedIn: Bool) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != query else { return }
    query = trimmed
    task?.cancel()
    guard trimmed.count >= Self.minimumLength else {
      titles = []
      people = []
      answeredQuery = ""
      isFinished = true
      return
    }
    isFinished = false
    task = Task { [weak self] in
      try? await Task.sleep(for: Self.pause)
      guard !Task.isCancelled else { return }
      await self?.load(trimmed, signedIn: signedIn)
    }
  }

  private enum Answer: Sendable {
    case kinopub([SearchAutocompleteEntry])
    case tmdb(CatalogTitlesClient.SearchPage?)
    /// `tmdbPatience` is over.
    case waited
  }

  private func load(_ asked: String, signedIn: Bool) async {
    let metadata = AppContext.shared.metadataService
    let lookup = metadata.catalogTitles
    let images = metadata.images
    // Its type-ahead knows names, not links.
    let asksKinopub = signedIn && !ServiceCatalog.namesOneTitle(asked)
    var fuzzy: [SearchSuggestion] = []
    let known = KnownTitles.current()
    let own = known.named(asked, limit: SearchSuggestion.ownLimit)
      .map { SearchSuggestion(known: $0, images: images, posterWidth: Self.posterPixelWidth) }
    let withKnown = { (rows: [SearchSuggestion]) in
      SearchSuggestion.withKnown(rows, known: known, own: own, for: asked)
    }
    var answers = 0
    var first: [SearchSuggestion] = []
    var isHeld = false
    await withTaskGroup(of: Answer.self) { group in
      // Its titles open on kino.pub, so without an account it is not asked.
      if asksKinopub {
        group.addTask { .kinopub((try? await SearchAutocomplete.fetch(asked)) ?? []) }
      }
      group.addTask { .tmdb(await lookup?.search(asked, source: "suggest")) }
      for await answer in group {
        guard !Task.isCancelled, asked == query else { return }
        let found: [SearchSuggestion]
        switch answer {
        case .waited:
          guard isHeld else { continue }
          isHeld = false
          show(first, people: [], for: asked)
          continue
        case .kinopub(let entries):
          let rows = entries.map { entry in
            SearchSuggestion(entry: entry, posterURL: CoverArtwork.editedURL(
              images.url(.poster, kinopubID: entry.id, imdb: nil, width: Self.posterPixelWidth), titleID: entry.id))
          }
          fuzzy = rows
          found = withKnown(SearchSuggestion.relevant(rows, for: asked))
        case .tmdb(let page):
          found = withKnown((page?.catalog ?? []).compactMap { Self.row($0, images: images) }
                            + (page?.titles ?? []).map { row($0, images: images) })
          if let page {
            people = page.people.prefix(3).map { TitleSearch.person($0, images: images) }
          } else {
            people = []
          }
        }
        answers += 1
        let isLast = answers == (asksKinopub ? 2 : 1)
        if isLast {
          if isHeld {
            // Nothing of it is on screen yet: TMDB's order from the first row.
            isHeld = false
            titles = withKnown(SearchSuggestion.together(tmdb: found, kinopub: first, for: asked))
          } else {
            // The first source's rows past its share fill what the second left free.
            let shown = Array(first.prefix(SearchSuggestion.firstLimit))
            titles = SearchSuggestion.adding(found + first.dropFirst(shown.count), to: shown)
          }
          if titles.isEmpty, people.isEmpty {
            titles = SearchSuggestion.adding(fuzzy, to: [])
          }
          answeredQuery = asked
          isFinished = true
          group.cancelAll()
          return
        }
        first = found
        // Nothing yet is no answer: the last one stays until the other source is heard.
        guard !found.isEmpty else { continue }
        if case .kinopub = answer {
          if SearchSuggestion.waitsForTMDB(found, for: asked) {
            isHeld = true
            let patience = Self.tmdbPatience
            group.addTask {
              try? await Task.sleep(for: patience)
              return .waited
            }
          } else {
            show(found, people: [], for: asked)
          }
        } else {
          show(found, people: people, for: asked)
        }
      }
    }
  }

  /// The first source's share, until the other has answered.
  private func show(_ rows: [SearchSuggestion], people: [TitleSearch.Person], for asked: String) {
    titles = Array(rows.prefix(SearchSuggestion.firstLimit))
    self.people = people
    answeredQuery = asked
  }

  /// A title of Кинопаб that TMDB does not have.
  private static func row(_ title: CatalogTitle, images: TitleImageRoute) -> SearchSuggestion? {
    guard let id = title.kinopubIDs.first, let name = title.title?.ru ?? title.title?.original else { return nil }
    return SearchSuggestion(source: .kinopub(id), title: name, originalTitle: title.title?.original, year: title.year,
                            isSeries: title.kind == "show",
                            posterURL: CoverArtwork.editedURL(
                              images.url(.poster, kinopubID: id, imdb: nil, width: posterPixelWidth), titleID: id))
  }

  private func row(_ title: CatalogTitlesClient.ListTitle, images: TitleImageRoute) -> SearchSuggestion {
    let entry = HomeCatalog.guestEntry(title, images: images)
    items[title.key] = entry.item
    return SearchSuggestion(source: .tmdb(title.key), title: title.title, originalTitle: title.originalTitle,
                            year: title.year, isSeries: title.isSeries,
                            posterURL: CoverArtwork.editedURL(
                              images.url(.poster, tmdb: title.key, width: Self.posterPixelWidth), titleID: entry.card.id)
                              ?? URL(string: entry.card.posterURL))
  }

  /// The page a row opens: kino.pub's when it has the title and is connected.
  func route(for suggestion: SearchSuggestion, signedIn: Bool) async -> Route? {
    switch suggestion.source {
    case .kinopub(let id):
      Self.shared.picked = (id, suggestion, nil)
      return .detailsById(id)
    case .tmdb(let key):
      let item = items[key]
      if signedIn, let found = await AppContext.shared.metadataService.catalogTitles?.byTMDB([key])?[key],
         let id = found.kinopubIDs.first {
        Self.shared.picked = (id, suggestion, found)
        return .detailsById(id)
      }
      if let item { return .details(item) }
      // One of the viewer's own, in no answer of TMDB's.
      return suggestion.itemID.map { id in
        .detailsById(id, card: MediaCard(id: id, posterURL: suggestion.posterURL?.absoluteString ?? "",
                                         title: suggestion.title, isSeries: suggestion.isSeries, year: suggestion.year,
                                         originalTitle: suggestion.originalTitle))
      }
    }
  }

  func standIn(for itemID: Int, images: TitleImageRoute) -> MediaItem? {
    guard let picked, picked.id == itemID else { return nil }
    return picked.found.flatMap { MediaItemModel.standIn(for: itemID, title: $0, images: images) }
      ?? MediaItemModel.standIn(for: itemID, title: picked.title.title, originalTitle: picked.title.originalTitle,
                                year: picked.title.year, isSeries: picked.title.isSeries, images: images)
  }
}
#endif
