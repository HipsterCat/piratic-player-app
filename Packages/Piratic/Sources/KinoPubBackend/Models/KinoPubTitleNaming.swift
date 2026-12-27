//
//  KinoPubTitleNaming.swift
//  KinoPubBackend
//

public enum KinoPubTitleNaming {
  public static func named(_ title: String, russian: String?) -> String {
    KinoPubBilingualTitle.named(title, russian: russian)
  }

  /// The Russian half of a kino.pub name, as cards show it.
  public static func localized(_ title: String) -> String {
    KinoPubBilingualTitle.parts(from: title).localized
  }
}

/// kino.pub's cards under our server's Russian name (`KinoPubBilingualTitle.named`). A nil
/// name leaves the card's own.
public extension MediaItem {
  func titled(_ title: String) -> MediaItem {
    var copy = self
    copy.title = title
    return copy
  }

  func named(russian: String?) -> MediaItem {
    var copy = self
    copy.title = KinoPubBilingualTitle.named(title, russian: russian)
    return copy
  }
}

public extension MediaItem {
  /// Under a name an admin wrote by hand: taken as it is, with the original name kept.
  func handNamed(_ name: String) -> MediaItem {
    let original = originalTitle
    return titled(original.isEmpty || original == name || !title.contains(KinoPubBilingualTitle.catalogSeparator)
                  ? name : name + KinoPubBilingualTitle.catalogSeparator + original)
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
