//
//  ShownCards.swift
//  PiraticUI
//
//  The cards the viewer has been shown, by the title they open. A title page paints its
//  first frame from what the pressed card said (name, year, scores, the very poster), from
//  whatever row, page or list it was pressed, instead of standing black until a service
//  answers (Sasha, 2026-12-25: «и нет ничего не переиспользовал»).
//

import Foundation
import Synchronization

/// Filled by the views that draw a title's card, read by the route that opens its page.
/// In memory and bounded; nothing observes it, so noting a card redraws nothing.
public final class ShownCards: Sendable {
  public static let shared = ShownCards()

  private struct State {
    var cards: [Int: MediaCard] = [:]
    var order: [Int] = []
    var observer: (@Sendable (Int) -> Void)?
  }

  private let state = Mutex(State())
  private let capacity: Int

  public init(capacity: Int = 1_000) {
    self.capacity = max(capacity, 2)
  }

  /// Keeps the card for its title's page. A card that says less than the one held (a
  /// download's poster after a shelf's, with neither year nor scores) does not replace it.
  public func note(_ card: MediaCard) {
    guard Self.names(card) else { return }
    let observer = state.withLock { state -> (@Sendable (Int) -> Void)? in
      if let held = state.cards[card.itemID] {
        if Self.detail(card) >= Self.detail(held) { state.cards[card.itemID] = card }
        return nil
      }
      state.cards[card.itemID] = card
      state.order.append(card.itemID)
      if state.order.count > capacity {
        let dropped = state.order.prefix(state.order.count - capacity / 2)
        dropped.forEach { state.cards[$0] = nil }
        state.order.removeFirst(dropped.count)
      }
      return state.observer
    }
    observer?(card.itemID)
  }

  /// Tells of every title drawn for the first time, those already on screen first: what its
  /// page will have to ask can be asked before the card is pressed. One observer; nil ends it.
  /// Called while a card draws, so it only takes the id.
  public func observe(_ observer: (@Sendable (Int) -> Void)?) {
    let shown = state.withLock { state in
      state.observer = observer
      return state.order
    }
    if let observer { shown.forEach(observer) }
  }

  public func card(for itemID: Int) -> MediaCard? {
    state.withLock { $0.cards[itemID] }
  }

  /// Whether the card speaks for a title: its id and its name are the title's own. A
  /// collection, a placeholder, an episode's still or a video's (named after the episode,
  /// some with an id of another kind) do not.
  static func names(_ card: MediaCard) -> Bool {
    // Кинопаб's ids are positive, a TMDB-only title's stand-in ids ≤ -1e9; placeholders
    // use the small negative ones between.
    guard !card.opensCollection, card.itemID > 0 || card.itemID <= -1_000_000_000,
          !card.catalogTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    guard card.isLandscape, !card.isWideTitleCard else { return true }
    if card.isInHistory || card.trailer != nil { return true }
    return card.primaryAction == .openDetail && card.season == nil && card.mediaID == nil
  }

  private static func detail(_ card: MediaCard) -> Int {
    (card.isLandscape ? 0 : 1)
      + (card.year == nil ? 0 : 1)
      + (card.scores.hasDisplayableScore ? 1 : 0)
      + (card.imdbID == nil && card.kinopoiskID == nil ? 0 : 1)
      + (card.originalTitle == nil ? 0 : 1)
  }
}
