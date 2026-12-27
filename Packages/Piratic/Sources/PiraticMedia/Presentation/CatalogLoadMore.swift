//
//  CatalogLoadMore.swift
//
//

import Foundation

/// Shared "scrolled to last loaded card" check for paginated catalog grids.
///
/// Call sites must use this (or an equivalent `item.id == items.last?.id` check)
/// rather than `items.firstIndex(of: item)`. A catalogue item's synthesized `==` walks
/// nested arrays (seasons, videos, cast, …), so a linear `firstIndex` from every
/// card's `.onAppear` is O(n²) deep comparisons on the main thread.
public enum CatalogLoadMore {
  /// `lastID`: the last loaded card's.
  public static func isThresholdID(_ id: Int, lastID: Int?) -> Bool {
    id == lastID
  }
}
