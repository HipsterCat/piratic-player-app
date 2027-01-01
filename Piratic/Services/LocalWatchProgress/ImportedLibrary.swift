//
//  ImportedLibrary.swift
//  Piratic
//
//  What the viewer watched under Кинопаб accounts they no longer have, put into iCloud once
//  (Sasha, 2026-12-27). The account in use knows nothing of it, so the app lists it itself:
//  the plays go into «История» under Кинопаб's own by date, the titles left unfinished at
//  the end of «Недосмотрено».
//
//  Two keys of the iCloud key-value store, read here and never written:
//  - `watchProgress.v1.<importID>`: the plays, in a device's format, so
//    `WatchProgressCloudSync` marks episodes and resumes from them as from another device;
//  - `importedLibrary.v1`: the titles' names. Positions alone draw no card, and a payload per
//    title would not fit the store and would put each of them into «Продолжить».
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI
import Synchronization

struct ImportedLibrary: Equatable, Sendable {
  struct Title: Codable, Equatable, Sendable {
    var id: Int
    var title: String
    /// Кинопаб's own type (`movie`, `serial`, …).
    var type: String
    /// Started and not finished, whether or not the place is known.
    var isUnfinished = false
  }

  static let titlesKey = "importedLibrary.v1"
  static let importID = "import-2026-12-27"
  /// When it was put together: anything newer is the viewer's word since.
  static let importedAt = Date(timeIntervalSince1970: 1_798_315_200) // 2026-12-27 00:00 in Dubai

  var titles: [Int: Title] = [:]
  /// Newest first.
  var plays: [WatchRecordValue] = []

  init(titles: [Title] = [], plays: [WatchRecordValue] = []) {
    self.titles = Dictionary(titles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    self.plays = plays.sorted { $0.updatedAt > $1.updatedAt }
  }

  init(titlesData: Data?, playsData: Data?) {
    let decoder = JSONDecoder()
    self.init(titles: titlesData.flatMap { try? decoder.decode([Title].self, from: $0) } ?? [],
              plays: playsData.flatMap { try? decoder.decode(WatchProgressCloudSync.Payload.self, from: $0) }?
                .records ?? [])
  }

  // MARK: - История

  private struct Video: Hashable {
    let itemID: Int
    let season: Int?
    let episode: Int?

    /// A film's one video has a number in Кинопаб's history and none here.
    init(itemID: Int, season: Int?, episode: Int?) {
      self.itemID = itemID
      self.season = season
      self.episode = season == nil ? nil : episode
    }
  }

  /// `cards` (newest first) with the imported plays between them by date. Until `isComplete`,
  /// only the ones newer than the last card loaded: an older one would stand ahead of plays
  /// the next page brings. A play Кинопаб lists too stays its own.
  func joined(to cards: [MediaCard], isComplete: Bool, clearedAt: (Int) -> Date?) -> [MediaCard] {
    guard !plays.isEmpty else { return cards }
    let oldest = isComplete ? Date.distantPast : cards.last?.watchedAt ?? .distantFuture
    let listed = Set(cards.map { Video(itemID: $0.itemID, season: $0.season, episode: $0.video) })
    let older = visiblePlays(clearedAt: clearedAt).filter {
      $0.updatedAt > oldest && !listed.contains(Video(itemID: $0.itemID, season: $0.season, episode: $0.episode))
    }.compactMap { card(for: $0, id: Self.cardID(for: $0), primaryAction: .play) }
    return Self.byDate(cards, older)
  }

  /// The guest «История» has one card a title: the newest imported play of each one that
  /// `cards` lacks. Its page, not Play: nothing here plays a Кинопаб title without the account.
  func joinedByTitle(to cards: [MediaCard], clearedAt: (Int) -> Date?) -> [MediaCard] {
    guard !plays.isEmpty else { return cards }
    var seen = Set(cards.map(\.itemID))
    let older = visiblePlays(clearedAt: clearedAt).compactMap { play -> MediaCard? in
      guard seen.insert(play.itemID).inserted else { return nil }
      return card(for: play, id: play.itemID, primaryAction: .openDetail)
    }
    return Self.byDate(cards, older)
  }

  private func visiblePlays(clearedAt: (Int) -> Date?) -> [WatchRecordValue] {
    plays.filter { $0.updatedAt > (clearedAt($0.itemID) ?? .distantPast) }
  }

  /// Both newest first; a card without a date keeps its place among `cards`.
  private static func byDate(_ cards: [MediaCard], _ older: [MediaCard]) -> [MediaCard] {
    var result: [MediaCard] = []
    var rest = older[...]
    for card in cards {
      if let date = card.watchedAt {
        while let next = rest.first, let played = next.watchedAt, played > date {
          result.append(next)
          rest.removeFirst()
        }
      }
      result.append(card)
    }
    return result + rest
  }

  private static func cardID(for play: WatchRecordValue) -> Int {
    var hasher = Hasher()
    hasher.combine(play.key)
    hasher.combine(play.updatedAt)
    // Positive, as `HistoryView.syntheticID`: negative ids are the rails' placeholders.
    return Int(hasher.finalize().magnitude >> 1)
  }

  private func card(for play: WatchRecordValue, id: Int, primaryAction: MediaCardPrimaryAction) -> MediaCard? {
    guard let title = titles[play.itemID] else { return nil }
    let item = WatchingItem(title)
    var name = item.localizedTitle
    if let season = play.season, let episode = play.episode {
      name += " · " + EpisodeText(season: season, number: episode, noun: .of(item.id)).text(for: .historyRow)
    }
    var card = MediaCard(
      id: id,
      posterURL: item.posters.medium,
      title: name,
      subtitle: HistoryEventText(play.updatedAt)?.formatted(),
      watchedAt: play.updatedAt,
      progress: play.watch.resumeFraction,
      landscapeImageURL: ExternalTitle.wideCover(itemID: play.itemID),
      itemID: play.itemID,
      video: play.season == nil ? nil : play.episode,
      season: play.season,
      isSeries: play.season != nil || item.isEpisodicType,
      isInHistory: true,
      primaryAction: primaryAction
    )
    card.catalogType = item.type
    return card
  }

  // MARK: - Недосмотрено

  /// The titles left unfinished, latest played first, the ones with no known place last.
  /// One taken off since, or played since (Кинопаб's lists have it, or it is finished), is not
  /// here. Nor is a film this account or device knows as watched, whenever that was: nothing
  /// but this list still calls it unfinished, so no mark on Кинопаб could take it off
  /// («Динк»; Sasha, 2027-01-01).
  func unfinished(clearedAt: (Int) -> Date?, lastPlayed: (Int) -> WatchRecordValue?,
                  isWatched: (Int) -> Bool = { _ in false }) -> [WatchingItem] {
    var newest: [Int: Date] = [:]
    for play in plays where newest[play.itemID] == nil { newest[play.itemID] = play.updatedAt }
    return titles.values
      .filter { title in
        guard title.isUnfinished, clearedAt(title.id) == nil else { return false }
        let last = lastPlayed(title.id)
        guard (last?.updatedAt ?? .distantPast) < Self.importedAt else { return false }
        // A finished episode is not a finished series.
        guard !WatchingItem(title).isEpisodicType else { return true }
        return last?.watch.isFinished != true && !isWatched(title.id)
      }
      .sorted { (newest[$0.id] ?? .distantPast, $0.id) > (newest[$1.id] ?? .distantPast, $1.id) }
      .map(WatchingItem.init)
  }
}

private extension WatchingItem {
  init(_ title: ImportedLibrary.Title) {
    func poster(_ size: String) -> String { "https://m.staticpop.net/poster/item/\(size)/\(title.id).jpg" }
    self.init(id: title.id, type: title.type, title: title.title,
              posters: Posters(small: poster("small"), medium: poster("medium"), big: poster("big"),
                               wide: poster("wide")))
  }
}

// MARK: - iCloud

@MainActor
extension ImportedLibrary {
  /// Nil until iCloud was read once.
  nonisolated private static let loaded = Mutex<ImportedLibrary?>(nil)
  private static var reader: CloudKeyValueStore.Reader?
  nonisolated private static let playsKey = WatchProgressCloudSync.cloudKeyPrefix + importID

  /// At launch, so that the first lists do not wait for it.
  static func load() {
    guard reader == nil, !CloudKeyValueStore.isTestHost else { return }
    reader = CloudKeyValueStore.shared.reader(.keys([titlesKey, playsKey]), isOn: { true }, decode: { values in
      let library = ImportedLibrary(titlesData: values[titlesKey] as? Data, playsData: values[playsKey] as? Data)
      loaded.withLock { $0 = library }
    }, deliver: { _ in })
    reader?.read()
  }

  /// What iCloud has now; empty with the sync off, and in unit tests (the test host on a Mac
  /// has the viewer's own iCloud).
  static var current: ImportedLibrary {
    guard !CloudKeyValueStore.isTestHost, CloudDevice.isSyncEnabled(in: .standard) else { return ImportedLibrary() }
    if let library = loaded.withLock({ $0 }) { return library }
    load()
    CloudKeyValueStore.shared.flush()
    return loaded.withLock { $0 } ?? ImportedLibrary()
  }

  /// The mark made on this device, else what Кинопаб said of the film when last asked.
  private static func isFilmWatched(_ id: Int) -> Bool {
    AppContext.shared.libraryState.watched(.title(id))
      ?? (ContinueWatchingDetailCache.shared.anyItem(id: id)?.playbackAction == .playAgain)
  }

  /// «Недосмотрено»'s share of it now, without the series «Подписки» has from the device's
  /// own follows.
  static var currentUnfinished: [WatchingItem] {
    let library = current
    guard !library.titles.isEmpty else { return [] }
    let store = AppContext.shared.localProgressStore
    let played = store.lastPlayedByItemID()
    let followed = Set(LocalFollowCopies.shared.copies.filter { LocalFollowStore.isFollowed($0.key) }
      .map(\.value.kinopubID))
    return library.unfinished(clearedAt: store.clearedAt, lastPlayed: { played[$0] }, isWatched: isFilmWatched)
      .filter { !followed.contains($0.id) }
  }
}
