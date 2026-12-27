import Foundation

/// **What a plugin says of itself**: its name and what it can be asked. The add-on protocol's
/// `manifest.json` (docs/providers/addons.md), only the parts the app uses.
public struct AddonManifest: Hashable, Sendable, Codable {
  public enum Resource: String, Sendable { case stream, player, library }

  /// Of a film or a series, in the protocol's words.
  enum Kind: String { case movie, series }

  struct Entry: Hashable, Sendable, Encodable {
    let name: String
    let types: [String]
    /// Nil: any id.
    let idPrefixes: [String]?
  }

  public let id: String
  public let name: String
  public let about: String?
  public let version: String?
  public let logo: URL?
  /// Its own word that it holds films for adults.
  public let isAdult: Bool
  /// It plays nothing until set up on its page, which then gives another link.
  public let needsSetup: Bool
  let entries: [Entry]

  /// Whether it can be asked for this at all, whatever the title.
  public func offers(_ resource: Resource) -> Bool {
    entries.contains { $0.name == resource.rawValue && ($0.types.contains("movie") || $0.types.contains("series")) }
  }

  func answers(_ resource: Resource, _ kind: Kind, id: String) -> Bool {
    entries.contains { entry in
      entry.name == resource.rawValue && entry.types.contains(kind.rawValue)
        && entry.idPrefixes?.contains(where: id.hasPrefix) != false
    }
  }

  private enum CodingKeys: String, CodingKey {
    case id, name, description, version, logo, types, idPrefixes, resources, behaviorHints
  }

  private struct Hints: Codable {
    var adult: Bool?
    var configurationRequired: Bool?
  }

  /// `"stream"`, or an object with its own types and prefixes.
  private struct RawEntry: Decodable {
    let name: String
    let types: [String]?
    let idPrefixes: [String]?

    private enum CodingKeys: String, CodingKey { case name, types, idPrefixes }

    init(from decoder: Decoder) throws {
      if let name = try? decoder.singleValueContainer().decode(String.self) {
        self.name = name
        (types, idPrefixes) = (nil, nil)
      } else {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        types = try container.decodeIfPresent([String].self, forKey: .types)
        idPrefixes = try container.decodeIfPresent([String].self, forKey: .idPrefixes)
      }
    }
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    name = try container.decode(String.self, forKey: .name)
    guard !id.isEmpty, !name.isEmpty else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "no id or name"))
    }
    about = try? container.decode(String.self, forKey: .description)
    version = try? container.decode(String.self, forKey: .version)
    logo = (try? container.decode(String.self, forKey: .logo)).flatMap(URL.init(string:))
    let hints = try? container.decode(Hints.self, forKey: .behaviorHints)
    isAdult = hints?.adult ?? false
    needsSetup = hints?.configurationRequired ?? false
    let types = (try? container.decode([String].self, forKey: .types)) ?? []
    let prefixes = try? container.decode([String].self, forKey: .idPrefixes)
    entries = try container.decode(Lossy<RawEntry>.self, forKey: .resources).values.map { raw in
      // The object form stands on its own: without prefixes it takes any id.
      let own = raw.types == nil ? prefixes : raw.idPrefixes
      return Entry(name: raw.name, types: raw.types ?? types, idPrefixes: own?.isEmpty == true ? nil : own)
    }
  }

  /// As it is kept with the link (`SavedAddon`): only what is read above.
  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(name, forKey: .name)
    try container.encodeIfPresent(about, forKey: .description)
    try container.encodeIfPresent(version, forKey: .version)
    try container.encodeIfPresent(logo?.absoluteString, forKey: .logo)
    try container.encode(Hints(adult: isAdult, configurationRequired: needsSetup), forKey: .behaviorHints)
    try container.encode(entries, forKey: .resources)
  }
}

/// A list where an element that can't be read is left out instead of losing the others.
struct Lossy<Element: Decodable>: Decodable {
  let values: [Element]

  private struct Slot: Decodable {
    let value: Element?
    init(from decoder: Decoder) throws { value = try? Element(from: decoder) }
  }

  init(from decoder: Decoder) throws {
    values = try decoder.singleValueContainer().decode([Slot].self).compactMap(\.value)
  }
}
