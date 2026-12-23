//
//  ShelfTileIdentity.swift
//  PiraticUI
//
//  Tile identity on a shelf is the card's `id`, not its progress, caption or
//  artwork URL. A refresh that only updates those fields must reconfigure the cell
//  in place — `reloadData` / a SwiftUI teardown jumps focus on tvOS.
//

import Foundation

enum ShelfTileIdentity {
  /// `MediaCard.id` in shelf order. Progress / watched / poster URL are not part of it.
  static func tileIDs(of cards: [MediaCard]) -> [Int] {
    cards.map(\.id)
  }

  /// `reloadData` only when the tiles themselves moved (or the layout did). Same ids
  /// with new chrome is a reconfigure of the cells that are on screen.
  static func shouldReloadData(previousIDs: [Int], nextIDs: [Int], layoutChanged: Bool) -> Bool {
    layoutChanged || previousIDs != nextIDs
  }
}
