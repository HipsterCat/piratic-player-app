//
//  FollowedSeriesStore.swift
//  Piratic
//
//  The followed series this device has seen, kept for «Календарь». Кинопаб's followed list
//  holds only the ones with episodes left to watch (piratic-watch docs/player-app/providers/kinopub/watching.md): one
//  watched to the end drops out of it, and that is the one whose next episode is waited for.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import Observation
import PiraticUI

@MainActor
@Observable
final class FollowedSeriesStore {
  static let shared = FollowedSeriesStore()

  struct Series: Codable, Equatable {
    let itemID: Int
    var title: String
    var originalTitle: String?
    var posterURL: String
    var wideURL: String?
    var isFollowed: Bool
    /// When Кинопаб last said of this very series that it is followed. Nil while the followed
    /// list says it: once it drops out of the list, the series itself has to be asked.
    var confirmedAt: Date?
    /// When it was first listed, or last followed, unfollowed or opened here.
    var seenAt: Date

    var card: MediaCard {
      MediaCard(id: itemID, posterURL: posterURL, title: title, subtitle: originalTitle,
                backdropURL: wideURL, isSeries: true, viewerState: ViewerState(isFollowing: true),
                originalTitle: originalTitle)
    }
  }

  private(set) var series: [Int: Series]
  @ObservationIgnored private let fileURL: URL?
  @ObservationIgnored private let facts: @MainActor (Int) -> TitleFacts?

  /// How long Кинопаб's word on a series that left the list stands.
  static let confirmationTTL: TimeInterval = 24 * 60 * 60
  private static let limit = 300

  init(fileURL: URL? = FollowedSeriesStore.defaultURL,
       facts: @escaping @MainActor (Int) -> TitleFacts? = { SavedTitles.facts(for: $0) }) {
    self.facts = facts
    self.fileURL = fileURL
    let stored = fileURL.flatMap { try? Data(contentsOf: $0) }
      .flatMap { try? JSONDecoder().decode([Series].self, from: $0) } ?? []
    series = Dictionary(stored.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
  }

  /// The followed series, the newest first.
  var followed: [Series] {
    series.values.filter(\.isFollowed).sorted { ($0.seenAt, $0.itemID) > ($1.seenAt, $1.itemID) }
      .map(named)
  }

  /// As the title's one record calls it (`SavedTitles`); as it was listed until there is one.
  func named(_ entry: Series) -> Series {
    guard let known = facts(entry.itemID) else { return entry }
    var entry = entry
    entry.title = known.title
    entry.originalTitle = known.originalTitle ?? entry.originalTitle
    return entry
  }

  /// Unfollowed here, and the list on screen may not have heard yet.
  func isUnfollowed(_ itemID: Int) -> Bool { series[itemID]?.isFollowed == false }

  // MARK: - Learning

  /// Кинопаб's followed list. `isFollowed`: the local mark, which outlives a list that left
  /// before an unfollow (`MediaLibraryStore.reconcileWatchlist`).
  func observe(_ items: [WatchingItem], now: Date = Date(), isFollowed: (Int) -> Bool = { _ in true }) {
    var next = series
    for item in items {
      let entry = Series(itemID: item.id, title: item.localizedTitle, originalTitle: item.originalTitle,
                         posterURL: item.posters.medium,
                         wideURL: item.posters.wideURL ?? item.posters.big,
                         isFollowed: isFollowed(item.id), confirmedAt: nil,
                         seenAt: next[item.id]?.seenAt ?? now)
      next[item.id] = entry
    }
    store(next)
  }

  /// A series' own details, or a follow made from its page or card.
  func observe(_ card: MediaCard, isFollowed: Bool, now: Date = Date()) {
    guard card.isSeries else { return }
    // Nothing to keep of a series never followed.
    guard isFollowed || series[card.itemID] != nil else { return }
    var next = series
    next[card.itemID] = Series(itemID: card.itemID, title: card.title, originalTitle: card.originalTitle,
                               posterURL: card.posterURL,
                               wideURL: card.backdropURL.flatMap { $0.isEmpty ? nil : $0 }
                                 ?? next[card.itemID]?.wideURL,
                               isFollowed: isFollowed, confirmedAt: now, seenAt: now)
    store(next)
  }

  /// A follow mark changed for a series already kept: it leaves, or returns, at once.
  func mark(_ itemID: Int, isFollowed: Bool, now: Date = Date()) {
    guard let kept = series[itemID], kept.isFollowed != isFollowed else { return }
    var next = series
    next[itemID]?.isFollowed = isFollowed
    next[itemID]?.confirmedAt = now
    next[itemID]?.seenAt = now
    store(next)
  }

  // MARK: - Checking

  /// The series among `candidates` whose follow has to be asked: gone from the list and not
  /// confirmed within a day. Unfollowed on the site and watched to the end look the same there.
  func unconfirmed(among candidates: Set<Int>, listed: Set<Int>, now: Date = Date()) -> [Int] {
    followed.filter { entry in
      guard candidates.contains(entry.itemID), !listed.contains(entry.itemID) else { return false }
      return entry.confirmedAt.map { now.timeIntervalSince($0) >= Self.confirmationTTL } ?? true
    }.map(\.itemID)
  }

  func confirm(_ itemID: Int, now: Date = Date()) {
    guard series[itemID] != nil else { return }
    var next = series
    next[itemID]?.confirmedAt = now
    store(next)
  }

  /// Another account's series are not this one's.
  func clear() { store([:]) }

  // MARK: - Storage

  private nonisolated static var defaultURL: URL? {
#if os(tvOS)
    // The only directory an Apple TV app may keep files in.
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
#else
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
#endif
    return base?.appendingPathComponent("followed_series.json")
  }

  private func store(_ next: [Int: Series]) {
    guard next != series else { return }
    series = next.count <= Self.limit ? next : Dictionary(
      uniqueKeysWithValues: next.values.sorted { ($0.isFollowed ? 1 : 0, $0.seenAt) > ($1.isFollowed ? 1 : 0, $1.seenAt) }
        .prefix(Self.limit).map { ($0.itemID, $0) })
    guard let fileURL else { return }
    try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(series.values.sorted { $0.itemID < $1.itemID }).write(to: fileURL, options: .atomic)
  }
}
