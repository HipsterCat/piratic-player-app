//
//  SimilarTitles.swift
//  Piratic
//
//  «Похожие названия»: a search that found little is often a typing error («матрца»), which
//  neither TMDB nor our catalogue forgives. kino.pub's keyless type-ahead does (no account, no
//  token), so its near misses stand under what was found, as in kino.pub's own Mac app.
//

import Foundation
import KinoPubBackend
import PiraticMetadata
import PiraticUI

@MainActor
@Observable
final class SimilarTitles {
  /// More results than this and the query was understood.
  nonisolated static let fewResults = 5
  private static let limit = 12
  /// Two letters are close to everything.
  private static let minimumLength = 4

  private var rows: [SearchSuggestion] = []
  private var query = ""

  /// Runs under `.task(id:)`: the next letter cancels it. A request that failed is repeated
  /// after each of `retries`: kino.pub's type-ahead goes silent now and then, and the page
  /// would say «Нет результатов» until the text changes.
  func load(_ asked: String, pause: Swift.Duration, retries: [Swift.Duration] = [.seconds(1), .seconds(3)],
            fetch: (String) async throws -> [SearchAutocompleteEntry] = { try await SearchAutocomplete.fetch($0) }) async {
    guard asked.count >= Self.minimumLength else { return take([], for: asked) }
    for wait in [pause] + retries {
      if wait > .zero { try? await Task.sleep(for: wait) }
      guard !Task.isCancelled else { return }
      let entries = try? await fetch(asked)
      guard !Task.isCancelled else { return }
      if let entries { return take(entries, for: asked) }
    }
  }

  /// An answer somebody already has: the Apple TV asks for its completions anyway.
  func take(_ entries: [SearchAutocompleteEntry], for asked: String) {
    query = asked
    rows = asked.count < Self.minimumLength ? [] : SearchSuggestion.similar(entries.map { SearchSuggestion(entry: $0) }, to: asked)
  }

  /// The near misses not among `shown`; none once `shown` is more than a few.
  func cards(for asked: String, besides shown: [MediaCard], images: TitleImageRoute) -> [MediaCard] {
    guard asked == query, !rows.isEmpty, shown.count <= Self.fewResults else { return [] }
    return Array(SearchSuggestion.missing(rows, from: shown).prefix(Self.limit)).compactMap { row in
      guard case .kinopub(let id) = row.source else { return nil }
      let poster = images.url(.poster, kinopubID: id, imdb: nil, width: PersonFilmography.posterPixelWidth)
      return MediaCard(id: id, posterURL: poster?.absoluteString ?? "", title: row.title, isSeries: row.isSeries,
                       year: row.year, primaryAction: .openDetail, originalTitle: row.originalTitle)
    }
  }
}

extension SearchSuggestion {
  /// The rows named almost as typed, in the order they came, one per title. The type-ahead
  /// answers twenty whatever is typed: «матрца» is «Матрица», then «Мать» and «Матч».
  static func similar(_ rows: [SearchSuggestion], to query: String) -> [SearchSuggestion] {
    rows.reduce(into: []) { kept, row in
      guard resembles(query, in: [row.title, row.originalTitle].compactMap { $0 }),
            !kept.contains(where: { $0.id == row.id || $0.isSameTitle(as: row) }) else { return }
      kept.append(row)
    }
  }

  /// `rows` without the titles on screen: the same id, or the same name and year (TMDB's card,
  /// a film's other copy).
  static func missing(_ rows: [SearchSuggestion], from shown: [MediaCard]) -> [SearchSuggestion] {
    let onScreen = shown.map { card in
      SearchSuggestion(source: .kinopub(card.itemID), title: card.title, originalTitle: card.originalTitle,
                       year: card.year, isSeries: card.isSeries)
    }
    return rows.filter { row in !onScreen.contains { $0.id == row.id || $0.isSameTitle(as: row) } }
  }

  /// Every typed word is a word of one of the names, give or take a letter; two in a long word.
  static func resembles(_ query: String, in names: [String]) -> Bool {
    let typed = UnifiedSearch.normalize(query).split(separator: " ").map(Array.init)
    guard !typed.isEmpty else { return false }
    return names.contains { name in
      let words = UnifiedSearch.normalize(name).split(separator: " ").map(Array.init)
      return typed.allSatisfy { part in
        let allowed = part.count < 4 ? 0 : part.count < 8 ? 1 : 2
        return words.contains { abs($0.count - part.count) <= allowed && typingErrors(part, $0) <= allowed }
      }
    }
  }

  /// Letters missed, added, mistaken or swapped with the next one.
  private static func typingErrors(_ first: [Character], _ second: [Character]) -> Int {
    guard !first.isEmpty, !second.isEmpty else { return max(first.count, second.count) }
    var beforeLast: [Int] = []
    var last = Array(0...second.count)
    for i in 1...first.count {
      var row = [i] + Array(repeating: 0, count: second.count)
      for j in 1...second.count {
        row[j] = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (first[i - 1] == second[j - 1] ? 0 : 1))
        if i > 1, j > 1, first[i - 1] == second[j - 2], first[i - 2] == second[j - 1] {
          row[j] = min(row[j], beforeLast[j - 2] + 1)
        }
      }
      (beforeLast, last) = (last, row)
    }
    return last[second.count]
  }
}
