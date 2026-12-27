import Foundation

/// **A plugin the viewer added**, as it is kept: the link and what the plugin said of itself,
/// so the list and the trackers need no network. The link may hold a key: keychain only.
public struct SavedAddon: Hashable, Sendable, Codable {
  let link: String
  let manifest: AddonManifest

  public init(_ addon: Addon) {
    link = addon.address.manifestURL.absoluteString
    manifest = addon.manifest
  }

  /// Nil for a link this version does not take.
  public func addon(send: @escaping Addon.Send = Addon.network) -> Addon? {
    (try? AddonAddress(link)).map { Addon(address: $0, manifest: manifest, send: send) }
  }
}

/// The plugins of one viewer, in the order they were added.
public struct AddonList: Hashable, Sendable, Codable {
  public private(set) var items: [SavedAddon] = []

  public init() {}

  /// One that can't be read is left out, the others stay.
  public init(from decoder: Decoder) throws { items = try Lossy<SavedAddon>(from: decoder).values }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(items)
  }

  /// A plugin added again (another link of its own page) takes its old place.
  public mutating func add(_ addon: Addon) { insert(SavedAddon(addon)) }

  public mutating func remove(_ addon: Addon) { items.removeAll { $0.manifest.id == addon.manifest.id } }

  /// Two devices' lists, when they first meet: everything of both. `other`'s link wins.
  public func merged(with other: AddonList) -> AddonList {
    var all = self
    other.items.forEach { all.insert($0) }
    return all
  }

  private mutating func insert(_ item: SavedAddon) {
    if let index = items.firstIndex(where: { $0.manifest.id == item.manifest.id }) {
      items[index] = item
    } else {
      items.append(item)
    }
  }
}
