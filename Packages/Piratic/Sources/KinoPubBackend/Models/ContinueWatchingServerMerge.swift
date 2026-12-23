//
//  ContinueWatchingServerMerge.swift
//

import Foundation

/// How the places of the viewer's own servers (Plex, Jellyfin, Emby) join Continue Watching,
/// after `ContinueWatchingLocalOverlay` has painted it: one card a title, whichever source
/// it is in, at the place it was watched to last. With no server the row is left as it is.
public enum ContinueWatchingServerMerge {

  /// A card of the row as painted.
  public struct Card: Equatable, Sendable {
    public var itemID: Int
    public var season: Int?
    public var video: Int?
    public var progress: Double?
    /// What it ranks by.
    public var date: Date?

    public init(itemID: Int, season: Int? = nil, video: Int? = nil, progress: Double? = nil, date: Date? = nil) {
      self.itemID = itemID
      self.season = season
      self.video = video
      self.progress = progress
      self.date = date
    }
  }

  /// Where a server would go on with a title.
  public struct Place: Equatable, Sendable {
    public var itemID: Int
    public var season: Int?
    public var episode: Int?
    /// Nil for an episode not begun.
    public var progress: Double?
    public var date: Date

    public init(itemID: Int, season: Int? = nil, episode: Int? = nil, progress: Double? = nil, date: Date) {
      self.itemID = itemID
      self.season = season
      self.episode = episode
      self.progress = progress
      self.date = date
    }
  }

  /// This device's last play of a title, in any source.
  public struct Play: Equatable, Sendable {
    public var date: Date
    public var season: Int?
    public var episode: Int?
    public var isFinished: Bool

    public init(date: Date, season: Int? = nil, episode: Int? = nil, isFinished: Bool) {
      self.date = date
      self.season = season
      self.episode = episode
      self.isFinished = isFinished
    }
  }

  public struct Plan: Equatable, Sendable {
    /// Item ids, first to last.
    public var order: [Int]
    /// The titles whose card shows a server's place: its index in `places`.
    public var taken: [Int: Int]
  }

  /// A play in our player is reported to the server too: a place this much newer is still
  /// that same play.
  static let sameViewing: TimeInterval = 120

  public static func plan(cards: [Card], places: [Place], plays: [Int: Play]) -> Plan {
    var newest: [Int: Int] = [:]
    for (index, place) in places.enumerated() {
      if let other = newest[place.itemID], !isNewer(place, than: places[other]) { continue }
      newest[place.itemID] = index
    }
    let cardByID = Dictionary(cards.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    var plan = Plan(order: cards.map(\.itemID), taken: [:])
    var dates = cardByID.compactMapValues(\.date)
    // Oldest first, so that of two of one date the first in `places` ends up ahead.
    for (id, index) in newest.sorted(by: { (places[$0.value].date, $1.value) < (places[$1.value].date, $0.value) }) {
      let place = places[index]
      let card = cardByID[id]
      let isOwnPlay = plays[id].map { place.date <= $0.date + sameViewing } ?? false
      if isOwnPlay {
        // What this device played last is on the row already. Off it: watched to the end,
        // and only an episode after that one is still to go on with.
        guard card == nil, let play = plays[id], play.isFinished, isAfter(place, season: play.season, episode: play.episode)
        else { continue }
        plan.taken[id] = index
      } else if card.map({ isAhead(place, of: $0) }) ?? true {
        plan.taken[id] = index
      }
      if let shown = dates[id], shown >= place.date { continue }
      // Watched there last: it goes up, past the cards with an older date alone.
      dates[id] = place.date
      plan.order.removeAll { $0 == id }
      let spot = plan.order.firstIndex { (dates[$0] ?? .distantPast) < place.date } ?? plan.order.endIndex
      plan.order.insert(id, at: spot)
    }
    return plan
  }

  private static func isNewer(_ place: Place, than other: Place) -> Bool {
    if place.date != other.date { return place.date > other.date }
    return (place.progress ?? 0) > (other.progress ?? 0)
  }

  private static func isAfter(_ place: Place, season: Int?, episode: Int?) -> Bool {
    guard let offered = place.episode, let episode else { return false }
    return (place.season ?? 0, offered) > (season ?? 0, episode)
  }

  /// A further episode, or further into the same one or the same film: a server that knows
  /// less never takes the viewer back.
  private static func isAhead(_ place: Place, of card: Card) -> Bool {
    if let offered = place.episode {
      // A bookmarked series names no episode.
      guard let video = card.video else { return true }
      let theirs = (place.season ?? 0, offered), ours = (card.season ?? 0, video)
      if theirs != ours { return theirs > ours }
    }
    return (place.progress ?? 0) > (card.progress ?? 0) + 0.001
  }
}
