//
//  SeasonCountStore.swift
//  Piratic
//
//  How many seasons a series has, for one Кинопаб gave no seasons of: played on the viewer's
//  own server, soap4.me, Filmix. With one season a card says «1 серия», not «1 сезон,
//  1 серия», whichever source it goes on from (Sasha, 2026-12-25, «Слово пацана» beside
//  «Пираты XXI века»). The numbers come from our catalogue's rows (`/v2/titles`) and are kept
//  on disk, so the caption does not change after launch.
//

import Foundation
import PiraticMetadata

@MainActor
final class SeasonCountStore {
  static let shared = SeasonCountStore()

  /// By TMDB key, `tv/234763`.
  private var counts: [String: Int] = [:]
  private let file: URL?

  init(directory: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first) {
    file = directory?.appending(path: "SeasonCounts.json")
    if let file, let data = try? Data(contentsOf: file),
       let kept = try? JSONDecoder().decode([String: Int].self, from: data) {
      counts = kept
    }
  }

  func count(tmdb key: String?) -> Int? { key.flatMap { counts[$0] } }

  /// By the stand-in id of a title Кинопаб lacks; nil for a Кинопаб id.
  func count(of itemID: Int) -> Int? { count(tmdb: ExternalTitle(itemID: itemID)?.tmdbKey) }

  /// Whether the rows said anything new.
  @discardableResult
  func learn(_ rows: [String: CatalogTitlesClient.ListTitle]) -> Bool {
    learn(rows.compactMapValues { $0.row?.series?.seasons })
  }

  @discardableResult
  func learn(_ found: [String: Int]) -> Bool {
    let fresh = found.filter { $0.value > 0 && counts[$0.key] != $0.value }
    guard !fresh.isEmpty else { return false }
    counts.merge(fresh) { _, new in new }
    if let file, let data = try? JSONEncoder().encode(counts) { try? data.write(to: file, options: .atomic) }
    return true
  }

  /// Asks about the series among `itemIDs` that Кинопаб lacks. The client keeps an answer for
  /// hours, so mostly nothing is sent.
  func refresh(for itemIDs: some Sequence<Int>) async {
    let keys = Set(itemIDs.compactMap(ExternalTitle.init(itemID:)).filter(\.isSeries).map(\.tmdbKey))
    guard !keys.isEmpty, let titles = AppContext.shared.metadataService.catalogTitles,
          let rows = await titles.rows(tmdb: Array(keys)), learn(rows) else { return }
    NotificationCenter.default.post(name: .continueWatchingReplaced, object: nil)
  }
}
