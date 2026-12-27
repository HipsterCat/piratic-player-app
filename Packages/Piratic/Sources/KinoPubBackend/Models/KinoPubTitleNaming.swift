//
//  KinoPubTitleNaming.swift
//  KinoPubBackend
//

/// kino.pub's cards under our server's Russian name (`KinoPubBilingualTitle.named`). A nil
/// name leaves the card's own.
public extension MediaItem {
  func named(russian: String?) -> MediaItem {
    var copy = self
    copy.title = KinoPubBilingualTitle.named(title, russian: russian)
    return copy
  }
}

public extension WatchingItem {
  func named(russian: String?) -> WatchingItem {
    var copy = self
    copy.title = KinoPubBilingualTitle.named(title, russian: russian)
    return copy
  }
}

public extension HistoryEntry {
  func named(russian: String?) -> HistoryEntry {
    var copy = self
    copy.item.title = item.title.map { KinoPubBilingualTitle.named($0, russian: russian) } ?? russian
    return copy
  }
}
