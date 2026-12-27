//
//  CatalogLoadMore+KinoPub.swift
//  KinoPubBackend
//
//  The last-card check for a list of kino.pub titles.
//

import Foundation
import PiraticMedia

public extension CatalogLoadMore {
  static func isThresholdItem(_ item: MediaItem, in items: [MediaItem]) -> Bool {
    isThresholdID(item.id, lastID: items.last?.id)
  }
}
