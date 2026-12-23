//
//  MergedTitleLists.swift
//  Piratic
//
//  Several TMDB lists read as one, in one order: TMDB keeps films and series apart, and a
//  studio makes both.
//

import Foundation
import PiraticMetadata

@MainActor
final class MergedTitleLists {
  typealias Title = CatalogTitlesClient.ListTitle

  enum Order: Equatable {
    case popularity
    case date(descending: Bool)
    case rating(descending: Bool)
  }

  private struct Source {
    let path: String
    var nextPage = 1
    var waiting: ArraySlice<Title> = []
    var isDone = false
    var total: Int?
    var given = 0
  }

  private var sources: [Source]
  private let order: Order
  private let page: @MainActor (_ path: String, _ number: Int) async -> CatalogTitlesClient.ListPage?
  private var seen = Set<String>()

  init(paths: [String], order: Order,
       page: @escaping @MainActor (_ path: String, _ number: Int) async -> CatalogTitlesClient.ListPage?) {
    sources = paths.map { Source(path: $0) }
    self.order = order
    self.page = page
  }

  var reachedEnd: Bool { sources.allSatisfy { $0.isDone && $0.waiting.isEmpty } }

  /// TMDB's own count over all the lists, once each has answered.
  var total: Int? {
    let totals = sources.compactMap(\.total)
    return totals.count == sources.count ? totals.reduce(0, +) : nil
  }

  /// The next titles in order, at least `count` while there are that many. Nil when a list did
  /// not answer: nothing is lost, the next call asks that page again.
  func next(_ count: Int = 20) async -> [Title]? {
    var out: [Title] = []
    while out.count < count, !reachedEnd {
      // The first of a list not read yet may come before everything on hand.
      guard await fill(), !Task.isCancelled else { return out.isEmpty ? nil : out }
      while sources.allSatisfy({ $0.isDone || !$0.waiting.isEmpty }), let index = leading() {
        guard let title = sources[index].waiting.popFirst() else { break }
        sources[index].given += 1
        if seen.insert(title.key).inserted { out.append(title) }
      }
    }
    return out
  }

  private func fill() async -> Bool {
    let hungry = sources.indices.filter { !sources[$0].isDone && sources[$0].waiting.isEmpty }
    let answers = await withTaskGroup(of: (Int, CatalogTitlesClient.ListPage?).self) { group in
      for index in hungry {
        let path = sources[index].path, number = sources[index].nextPage, page = page
        group.addTask { (index, await page(path, number)) }
      }
      var out: [Int: CatalogTitlesClient.ListPage] = [:]
      for await (index, answer) in group { out[index] = answer }
      return out
    }
    for (index, answer) in answers {
      sources[index].nextPage += 1
      sources[index].waiting = answer.titles[...]
      sources[index].isDone = answer.isLast
      sources[index].total = answer.totalResults ?? sources[index].total
    }
    return answers.count == hungry.count
  }

  private func leading() -> Int? {
    sources.indices.filter { !sources[$0].waiting.isEmpty }.min { a, b in
      guard let first = sources[a].waiting.first, let second = sources[b].waiting.first else { return false }
      if precedes(first, second) { return true }
      if precedes(second, first) { return false }
      // Nothing tells them apart: take turns.
      return sources[a].given < sources[b].given
    }
  }

  private func precedes(_ a: Title, _ b: Title) -> Bool {
    switch order {
    case .popularity: (a.row?.popularity ?? 0) > (b.row?.popularity ?? 0)
    case .date(let descending):
      descending ? (a.releaseDay ?? "") > (b.releaseDay ?? "") : (a.releaseDay ?? "") < (b.releaseDay ?? "")
    case .rating(let descending):
      descending ? (a.voteAverage ?? 0) > (b.voteAverage ?? 0) : (a.voteAverage ?? 0) < (b.voteAverage ?? 0)
    }
  }
}
