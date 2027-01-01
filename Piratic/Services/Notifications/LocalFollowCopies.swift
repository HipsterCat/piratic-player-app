//
//  LocalFollowCopies.swift
//  Piratic
//
//  Кинопаб's own card of a series followed on its TMDB page (`LocalFollowStore`). Followed
//  before Кинопаб had it, or from a page opened without it, and then watched on Кинопаб's:
//  the two have different ids, so the follow never heard of the episodes watched there and
//  «Подписки» kept all of them as new (Sasha, 2026-12-25: «Король Фриско», three episodes).
//

import Foundation
import KinoPubBackend
import Observation
import PiraticMetadata

@MainActor
@Observable
final class LocalFollowCopies {
  static let shared = LocalFollowCopies()

  struct Copy: Codable, Equatable {
    var kinopubID: Int
    /// What Кинопаб said is watched, from any device.
    var watched: Set<EpisodeNumber> = []
    /// When it said so. Nil: only the id is known yet.
    var askedAt: Date?
    /// Handed over by an account that left at `askedAt`: how many episodes it still had to
    /// watch. Which ones is settled once the calendar says what was out then (`settle`).
    var left: Int?
  }

  /// By the follow's stand-in item id. Kept, so the first count of a launch is right already.
  private(set) var copies: [Int: Copy]

  static let storageKey = "localFollows.kinopubCopies.v1"
  /// How long Кинопаб's word on a series stands, and how many are asked in one go.
  static let answerTTL: TimeInterval = 2 * 60 * 60
  static let askedAtOnce = 5

  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private var running: Task<Void, Never>?

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    copies = defaults.data(forKey: Self.storageKey)
      .flatMap { try? JSONDecoder().decode([Int: Copy].self, from: $0) } ?? [:]
  }

  /// Every episode of the follow watched here or on Кинопаб: marked in an episode list or
  /// played to the end under either id, or watched by Кинопаб's own word.
  func watched(itemID: Int, marks: EpisodeMarkStore = .shared,
               progress: LocalWatchProgressStore) -> Set<EpisodeNumber> {
    let copy = copies[itemID]
    var watched = copy?.watched ?? []
    for id in [itemID, copy?.kinopubID].compactMap({ $0 }) {
      watched.formUnion(marks.watched(itemID: id))
      for record in progress.records(forItem: id) {
        guard let season = record.season, let episode = record.episode else { continue }
        let number = EpisodeNumber(season: season, episode: episode)
        if record.watch.isFinished {
          watched.insert(number)
        } else if record.watch.state == .unwatched, let askedAt = copy?.askedAt, record.updatedAt > askedAt {
          // The mark was taken back here after Кинопаб was asked.
          watched.remove(number)
        }
      }
    }
    return watched
  }

  /// Finds the follows' cards on Кинопаб (the worker's catalogue) and, signed in, asks it
  /// what is watched of the ones in `released`.
  func refresh(_ follows: [LocalFollow], released: Set<Int>, client: CatalogTitlesClient,
               service: VideoContentService?, force: Bool = false, now: Date = Date()) async {
    // Its own task: «Подписки» asks anew, and cancels, as its list loads.
    if let running { return await running.value }
    let task = Task { await run(follows, released: released, client: client, service: service, force: force, now: now) }
    running = task
    await task.value
    running = nil
  }

  private func run(_ follows: [LocalFollow], released: Set<Int>, client: CatalogTitlesClient,
                   service: VideoContentService?, force: Bool, now: Date) async {
    let before = copies
    let keys = follows.compactMap { follow in follow.external.map { (follow.itemID, $0.tmdbKey) } }
    // No answer keeps what was known.
    if let found = await client.byTMDB(keys.map(\.1)) {
      // Handed over while the worker was asked: not among the follows it was asked about.
      let asked = Set(keys.map(\.0))
      let newer = copies.filter { !asked.contains($0.key) && $0.value.left != nil }.mapValues(\.kinopubID)
      place(newer.merging(Dictionary(keys.compactMap { itemID, key in
        // Кинопаб can have several cards of one series: the one known here stays.
        found[key].flatMap { title in
          title.kinopubIDs.first { $0 == copies[itemID]?.kinopubID } ?? title.kinopubIDs.first
        }.map { (itemID, $0) }
      }, uniquingKeysWith: { first, _ in first })) { _, placed in placed })
    }
    if let service {
      for itemID in due(among: released, force: force, now: now) {
        guard let id = copies[itemID]?.kinopubID,
              let item = try? await service.fetchDetails(for: "\(id)", excludeLinks: true).item else { break }
        // A mark made while this was out has a newer answer (`take`).
        guard copies[itemID]?.kinopubID == id, copies[itemID]?.askedAt.map({ $0 <= now }) ?? true else { continue }
        note(item, for: itemID, at: now)
      }
    }
    if copies != before { save() }
  }

  private func save() {
    defaults.set(try? JSONEncoder().encode(copies), forKey: Self.storageKey)
  }

  /// A series followed on Кинопаб becomes the device's own (`KinoPubKeptLibrary`).
  func handOver(_ itemID: Int, kinopubID: Int, left: Int?, at leftAt: Date) {
    var copy = copies[itemID].flatMap { $0.kinopubID == kinopubID ? $0 : nil } ?? Copy(kinopubID: kinopubID)
    if let left {
      copy.left = left
      copy.askedAt = leftAt
    }
    copies[itemID] = copy
    save()
  }

  /// How many were left, until the calendar says which; and when that was.
  func unsettled(_ itemID: Int) -> (left: Int, at: Date)? {
    guard let copy = copies[itemID], let left = copy.left, let askedAt = copy.askedAt else { return nil }
    return (left, askedAt)
  }

  /// Кинопаб said only how many were left: everything out before those counts as watched.
  /// `released`: what was out on the day it said so, not today.
  /// Without it a series followed for years came over with all of its episodes as new.
  func settle(_ itemID: Int, released: [Int: Int]) {
    guard let left = copies[itemID]?.left else { return }
    let out = released.sorted { $0.key < $1.key }.flatMap { season, count in
      (0..<max(0, count)).map { EpisodeNumber(season: season, episode: $0 + 1) }
    }
    let watched = out.prefix(max(0, out.count - left))
    // Кинопаб named the very episodes before: better than counting from the first.
    if (copies[itemID]?.watched.count ?? 0) < watched.count { copies[itemID]?.watched = Set(watched) }
    copies[itemID]?.left = nil
    save()
  }

  /// A mark landed on Кинопаб's page and `item` has the flags after it. A season's mark leaves
  /// one finished record on the device, so nine seasons of «Футурама» took nine episodes off
  /// the count until Кинопаб was asked again, two hours later (Sasha, 2027-01-01).
  func take(_ item: MediaItem, at now: Date = Date()) {
    guard item.seasons?.isEmpty == false else { return }
    let follows = copies.filter { $0.value.kinopubID == item.id }.keys
    guard !follows.isEmpty else { return }
    for itemID in follows { note(item, for: itemID, at: now) }
    save()
  }

  /// The same after a mark from a card or the player's list, which hold no flags. Only a
  /// followed series is asked about.
  func marksChanged(on kinopubID: Int, using service: VideoContentService) async {
    guard copies.values.contains(where: { $0.kinopubID == kinopubID }),
          let item = try? await service.fetchDetails(for: "\(kinopubID)", excludeLinks: true).item else { return }
    take(item)
  }

  /// Which follow is which Кинопаб card. One that is not there any more, or is another card
  /// now, loses what the old one said.
  func place(_ kinopubIDs: [Int: Int]) {
    copies = Dictionary(uniqueKeysWithValues: kinopubIDs.map { itemID, id in
      (itemID, copies[itemID].flatMap { $0.kinopubID == id ? $0 : nil } ?? Copy(kinopubID: id))
    })
  }

  func note(_ item: MediaItem, for itemID: Int, at now: Date) {
    copies[itemID]?.askedAt = now
    copies[itemID]?.left = nil
    copies[itemID]?.watched = Set((item.seasons ?? []).flatMap { season in
      season.episodes.filter(\.isWatched).map {
        EpisodeNumber(season: KinoPubMediaMapping.seasonNumber(season), episode: $0.number)
      }
    })
  }

  /// Never asked first, then the longest ago.
  func due(among itemIDs: Set<Int>, force: Bool = false, now: Date) -> [Int] {
    copies.filter { itemID, copy in
      itemIDs.contains(itemID)
        && (force || copy.askedAt.map { now.timeIntervalSince($0) >= Self.answerTTL } ?? true)
    }
    .sorted { ($0.value.askedAt ?? .distantPast, $0.key) < ($1.value.askedAt ?? .distantPast, $1.key) }
    .prefix(Self.askedAtOnce).map(\.key)
  }
}
