import Foundation

/// A title's ids in the catalogues a server files it under. A film and a series share TMDB
/// numbers, so an id only ever meets its own kind.
public struct MediaServerIDs: Hashable, Sendable {
  public var imdb: String?
  public var tmdb: Int?
  public var tvdb: Int?
  /// Plex's own id of the title, the same on every server (24 hex characters).
  public var plex: String?
  public let isSeries: Bool

  /// `linkedTMDB` is «movie/550» or «tv/1396»; one of the other kind is not this title.
  public init(imdb: String?, linkedTMDB: String?, tmdb: Int? = nil, tvdb: Int? = nil, plex: String? = nil, isSeries: Bool) {
    self.imdb = imdb.flatMap { $0.hasPrefix("tt") ? $0 : nil }
    let parts = linkedTMDB?.split(separator: "/") ?? []
    let linked = parts.count == 2 && parts[0] == (isSeries ? "tv" : "movie") ? Int(parts[1]) : nil
    self.tmdb = linked ?? tmdb
    self.tvdb = tvdb
    self.plex = plex.flatMap { $0.count == 24 && $0.allSatisfy(\.isHexDigit) ? $0.lowercased() : nil }
    self.isSeries = isSeries
  }

  /// The index's keys, the surest catalogue first.
  public var keys: [String] {
    [imdb.map { "imdb:\($0)" }, tmdb.map { "tmdb:\($0)" }, tvdb.map { "tvdb:\($0)" }].compactMap { $0 }
  }

  /// The key a server's own id makes; nil for a catalogue we hold no ids of.
  public static func key(catalogue: String, value: String) -> String? {
    let value = value.trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty else { return nil }
    switch catalogue.lowercased() {
    case "imdb": return value.hasPrefix("tt") ? "imdb:\(value)" : nil
    case "tmdb", "themoviedb": return Int(value).map { "tmdb:\($0)" }
    case "tvdb", "thetvdb": return Int(value).map { "tvdb:\($0)" }
    default: return nil
    }
  }
}

/// A server's films or series by catalogue id. Several items for one id: the same film in a
/// 4K library and an HD one.
public struct MediaServerIndex: Codable, Equatable, Sendable {
  public private(set) var items: [String: [String]] = [:]

  public init() {}

  public mutating func add(_ itemID: String, keys: [String]) {
    for key in keys where items[key]?.contains(itemID) != true { items[key, default: []].append(itemID) }
  }

  /// The items under the first catalogue that knows the title.
  public func items(for ids: MediaServerIDs) -> [String] {
    ids.keys.lazy.compactMap { items[$0] }.first ?? []
  }
}

/// A film or series listed in a viewer's Watchlist or favourites.
public struct MediaServerSavedTitle: Sendable {
  public let id: String
  public let title: String
  public let year: Int?
  public let isSeries: Bool
  public let keys: [String]
  public let poster: URL?

  public init(id: String, title: String, year: Int?, isSeries: Bool, keys: [String], poster: URL? = nil) {
    self.id = id
    self.title = title
    self.year = year
    self.isSeries = isSeries
    self.keys = keys
    self.poster = poster
  }
}
