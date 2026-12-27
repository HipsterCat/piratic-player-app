//
//  SavedTitles.swift
//  Piratic
//
//  The titles the viewer keeps (the device's «Закладки» and follows, Кинопаб's followed
//  series, downloads) and their one record. Their stores say what the viewer did; what a title is
//  called comes from `MediaRecordStore`, the record every other screen reads
//  (docs/media-model.md, step 4). The name stored beside a bookmark is only what a device
//  shows before it has the record.
//

import Foundation
import Observation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata

@MainActor
enum SavedTitles {
  /// How long a name stands before the worker is asked again.
  nonisolated static let maxAge: TimeInterval = 7 * 24 * 60 * 60
  /// A title the worker did not name is not asked for again sooner.
  static let retryAfter: TimeInterval = 60 * 60
  /// The most titles one look asks for, the latest saved first.
  static let limit = 200

  /// The records and the downloads, handed over by `AppContext` while it is being built.
  /// Never read off `AppContext.shared` here: the downloads list sorts by name inside that
  /// initializer, and asking for it again there stops the launch (2026-12-27).
  private static var store: ContentStore?
  private static var center: DownloadsCenter?

  /// Moves when a record is called something else, so a row on screen that read its name
  /// through `facts` draws again.
  @Observable
  final class Renames { fileprivate(set) var count = 0 }
  private static let renames = Renames()
  static func renamed() { renames.count += 1 }

  static func use(_ store: ContentStore?) { self.store = store }
  static func use(_ center: DownloadsCenter) { self.center = center }

  /// Whose records stay although no row shows them (`ContentStore`).
  static func refs() -> Set<MediaRef> {
    Set((external + downloads + FollowedSeriesStore.shared.series.keys).map(MediaRef.title))
  }

  /// What the record says of a saved title, for the stores that list them.
  static func facts(for itemID: Int) -> TitleFacts? {
    _ = renames.count
    guard var facts = store?.records.facts(for: .title(itemID)) else { return nil }
    if let name = WorkerTitles.name(of: itemID, shown: facts.title) { facts.title = name }
    return facts
  }

  /// The saved titles without a Кинопаб id, the latest first.
  private static var external: [Int] {
    let saved = LocalBookmarkStore.shared.records.values.filter { !$0.removed }.map { ($0.itemID, $0.changedAt) }
      + LocalFollowStore.shared.records.values.filter { !$0.removed }.map { ($0.itemID, $0.changedAt) }
    var seen: Set<Int> = []
    return saved.sorted { $0.1 > $1.1 }.map(\.0).filter { seen.insert($0).inserted }
  }

  private static var downloads: [Int] {
    guard let center else { return [] }
    return center.downloaded.map(\.meta.id) + center.activities.map(\.meta.id)
  }

  private static var running = false
  private static var asked: [String: Date] = [:]

  /// Asks our worker what the saved titles are called, those without a record, with an old
  /// one or one in another language, and repaints the lists when a name changed.
  static func refresh(now: Date = Date()) async {
    guard !running, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
#if DEBUG && (os(tvOS) || os(iOS))
    if LibraryFixture.isActive { return }
#endif
    let language = MediaLanguage.current
    guard let store else { return }
    let due = (external + Set(downloads).subtracting(external)).filter { itemID in
      guard ExternalTitle(itemID: itemID) != nil,
            isDue(store.records.record(for: .title(itemID)), language: language, now: now) else { return false }
      return asked["\(language.rawValue)/\(itemID)"].map { now.timeIntervalSince($0) >= retryAfter } ?? true
    }.prefix(limit)
    guard !due.isEmpty, let client = AppContext.shared.metadataService.catalogTitles else { return }
    running = true
    defer { running = false }
    guard let rows = await client.rows(tmdb: due.compactMap { ExternalTitle(itemID: $0)?.tmdbKey },
                                       language: language) else { return }
    for itemID in due { asked["\(language.rawValue)/\(itemID)"] = now }
    if store.learn(fragments(of: rows, language: language), at: now) {
      LocalBookmarkStore.shared.titlesChanged()
      LocalFollowStore.shared.titlesChanged()
    }
  }

  nonisolated static func fragments(of rows: [String: CatalogTitlesClient.ListTitle],
                                    language: MediaLanguage) -> [MediaRef: MediaFragment] {
    Dictionary(rows.values.map { row in
      (MediaRef.title(ExternalTitle(tmdbID: row.tmdbID, isSeries: row.isSeries).itemID),
       row.mediaFragment(language: language))
    }, uniquingKeysWith: { first, _ in first })
  }

  nonisolated static func isDue(_ record: MediaRecord?, language: MediaLanguage, now: Date) -> Bool {
    guard let record, let said = record.entity.claims.first(where: { $0.source == .tmdb }) else { return true }
    return said.language != language.rawValue || now.timeIntervalSince(record.updatedAt) > maxAge
  }
}
