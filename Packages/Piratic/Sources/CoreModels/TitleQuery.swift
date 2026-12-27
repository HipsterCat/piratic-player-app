import Foundation
import PiraticMedia

/// **What a provider is asked about**: everything we know that identifies one title, so each
/// provider can match it its own way — by an id it knows (kino.pub by its item id, soap4.me
/// by IMDb, Filmix by name and year), else by names and year.
///
/// Built from our own title entity (the worker's `/v1/title`), never from one provider's
/// payload: a feature that asks «where can I watch this» does not know who will answer.
public struct TitleQuery: Hashable, Codable, Sendable {
  public var kind: MediaKind
  /// Every id we hold for the title, in any namespace.
  public var ids: Set<ExternalID>
  /// Names in the languages we know them in, the original first when known.
  public var names: [String]
  public var year: Int?
  /// The title's key in a provider's own terms, where one is known already (soap4.me's
  /// series id comes with its score).
  public var keys: [ProviderID: String]

  public init(kind: MediaKind, ids: Set<ExternalID> = [], names: [String] = [], year: Int? = nil,
              keys: [ProviderID: String] = [:]) {
    self.kind = kind
    self.ids = ids
    self.names = names
    self.year = year
    self.keys = keys
  }

  /// The title's id in one namespace, if we hold one.
  public func id(_ namespace: ExternalID.Namespace) -> String? {
    ids.first { $0.namespace == namespace }?.value
  }

  /// Whether a provider that matches only by `namespaces` can be asked at all. A provider
  /// that also searches by name can always be asked while a name is known.
  public func canBeMatched(byIDs namespaces: Set<ExternalID.Namespace>, orByName: Bool) -> Bool {
    if ids.contains(where: { namespaces.contains($0.namespace) }) { return true }
    return orByName && !names.isEmpty
  }
}

/// **Which part of a title** to play: the title (a film), one episode, or one version of a
/// multi-version film. The same three shapes as `MediaRef`, without kino.pub's item id:
/// the title itself is the `TitleQuery`.
public enum PlayTarget: Hashable, Codable, Sendable {
  case title
  case episode(season: Int, number: Int)
  case version(Int)
}
