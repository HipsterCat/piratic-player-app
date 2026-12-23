//
//  MediaServerPlaces.swift
//  Piratic
//
//  What a Plex, Jellyfin or Emby server would go on with (docs/providers/media-servers.md,
//  «Continue Watching»): films and episodes stopped midway, and the next episode of a series.
//

import Foundation

/// One title of a server's own Continue Watching.
struct MediaServerPlace: Codable, Hashable, Sendable {
  /// The film or the episode.
  let itemID: String
  /// The series the episode is of.
  var seriesID: String?
  /// The episode, as the server numbers it.
  var season: Int?
  var episode: Int?
  var episodeTitle: String?
  /// The film's or the series' ids (`MediaServerIDs.key`), never the episode's own.
  var keys: [String] = []
  /// The film or the series, as the server names it.
  var title: String
  var year: Int?
  /// Where the viewer stopped; 0 for an episode not begun.
  var position: TimeInterval = 0
  var duration: TimeInterval?
  /// The title's last play there: for an episode not begun, the one before it.
  var playedAt: Date

  var isSeries: Bool { seriesID != nil }

  /// How far into the film or the episode; nil when it is not begun.
  var progress: Double? {
    guard position > 0, let duration, duration > 0 else { return nil }
    return min(position / duration, 1)
  }

  /// One place a title: the last one played, and of two played together the one begun.
  static func onePerTitle(_ places: [MediaServerPlace]) -> [MediaServerPlace] {
    var kept: [String: MediaServerPlace] = [:]
    for place in places {
      let title = place.seriesID ?? place.itemID
      if let other = kept[title], (other.playedAt, other.position) >= (place.playedAt, place.position) { continue }
      kept[title] = place
    }
    return kept.values.sorted { ($0.playedAt, $0.itemID) > ($1.playedAt, $1.itemID) }
  }

  /// A server's list is as long as its library is old; the row shows a dozen.
  static let limit = 50
}

extension PlexServerClient {
  func places() async throws -> [MediaServerPlace] {
    let query = [
      URLQueryItem(name: "excludeElements", value: "Media,Image,Genre,Country,Director,Writer,Role"),
      URLQueryItem(name: "excludeFields", value: "summary,tagline"),
      URLQueryItem(name: "X-Plex-Container-Start", value: "0"),
      URLQueryItem(name: "X-Plex-Container-Size", value: String(MediaServerPlace.limit)),
    ]
    let answer: [String: Any]
    do {
      answer = try await json("hubs/continueWatching/items", query: query)
    } catch ClientError.http(let code) where code == 400 || code == 404 {
      // A server from before the hub.
      answer = try await json("library/onDeck", query: query)
    }
    let found = Self.places(in: answer)
    guard !found.isEmpty else { return [] }
    // An episode comes with its own ids; the series' are its own item's.
    let titles = Set(found.map { $0.seriesID ?? $0.itemID }).sorted().joined(separator: ",")
    let items = try await json("library/metadata/\(titles)", query: query.prefix(2) + [URLQueryItem(name: "includeGuids", value: "1")])
    return Self.adding(titles: items, to: found)
  }

  static func places(in answer: [String: Any]) -> [MediaServerPlace] {
    MediaServerPlace.onePerTitle(dictionaries(answer["Metadata"]).compactMap { item in
      guard let id = string(item["ratingKey"]), let seen = double(item["lastViewedAt"]) else { return nil }
      var place: MediaServerPlace
      switch string(item["type"]) {
      case "movie":
        place = MediaServerPlace(itemID: id, title: string(item["title"]) ?? "", playedAt: Date(timeIntervalSince1970: seen))
        place.year = double(item["year"]).map { Int($0) }
      case "episode":
        guard let series = string(item["grandparentRatingKey"]), let season = double(item["parentIndex"]),
              let episode = double(item["index"]) else { return nil }
        // The year here is the episode's.
        place = MediaServerPlace(itemID: id, seriesID: series, season: Int(season), episode: Int(episode),
                                 episodeTitle: string(item["title"]), title: string(item["grandparentTitle"]) ?? "",
                                 playedAt: Date(timeIntervalSince1970: seen))
      default:
        return nil
      }
      place.position = (double(item["viewOffset"]) ?? 0) / 1000
      place.duration = double(item["duration"]).map { $0 / 1000 }
      return place
    })
  }

  static func adding(titles answer: [String: Any], to places: [MediaServerPlace]) -> [MediaServerPlace] {
    var titles: [String: [String: Any]] = [:]
    for item in dictionaries(answer["Metadata"]) {
      if let id = string(item["ratingKey"]) { titles[id] = item }
    }
    return places.map { place in
      guard let item = titles[place.seriesID ?? place.itemID] else { return place }
      var place = place
      place.keys = catalogueKeys(item)
      place.year = double(item["year"]).map { Int($0) } ?? place.year
      return place
    }
  }
}

extension JellyfinClient {
  struct PlacePage: Decodable {
    let items: [PlaceItem]
    private enum CodingKeys: String, CodingKey { case items = "Items" }
  }

  struct PlaceItem: Decodable {
    struct UserData: Decodable {
      let positionTicks: Int64?
      let lastPlayed: String?
      private enum CodingKeys: String, CodingKey {
        case positionTicks = "PlaybackPositionTicks", lastPlayed = "LastPlayedDate"
      }
    }
    let id: String
    let type: String?
    let name: String?
    let year: Int?
    let ticks: Int64?
    let providerIDs: [String: String]?
    let season: Int?
    let episode: Int?
    let seriesID: String?
    let seriesName: String?
    let userData: UserData?
    private enum CodingKeys: String, CodingKey {
      case id = "Id", type = "Type", name = "Name", year = "ProductionYear", ticks = "RunTimeTicks"
      case providerIDs = "ProviderIds", season = "ParentIndexNumber", episode = "IndexNumber"
      case seriesID = "SeriesId", seriesName = "SeriesName", userData = "UserData"
    }

    var lastPlayed: Date? { userData?.lastPlayed.flatMap(JellyfinClient.date) }
  }

  func places() async throws -> [MediaServerPlace] {
    async let resumable = startedItems()
    async let upcoming = page(["Shows", "NextUp"], [
      URLQueryItem(name: "EnableResumable", value: "false"),
      // Emby answers with nothing without it.
      URLQueryItem(name: "LegacyNextUp", value: "true"),
    ])
    // An episode not begun has no date: the series' is that of the last one watched.
    async let watched = page(["Items"], [
      URLQueryItem(name: "Recursive", value: "true"),
      URLQueryItem(name: "IncludeItemTypes", value: "Episode"),
      URLQueryItem(name: "Filters", value: "IsPlayed"),
      URLQueryItem(name: "SortBy", value: "DatePlayed"),
      URLQueryItem(name: "SortOrder", value: "Descending"),
    ], limit: 200)
    let found = Self.places(resumable: try await resumable, upcoming: try await upcoming, watched: try await watched)
    let series = Set(found.compactMap(\.seriesID))
    guard !series.isEmpty else { return found }
    let titles = try await page(["Items"], [URLQueryItem(name: "Ids", value: series.sorted().joined(separator: ","))])
    return Self.adding(titles: titles, to: found)
  }

  private func startedItems() async throws -> [PlaceItem] {
    if product != .emby {
      do {
        // `IsResumable` looks at a film's main file alone here: one watched in another of its
        // files is only in the server's own list.
        return try await page(["UserItems", "Resume"], [URLQueryItem(name: "IncludeItemTypes", value: "Movie,Episode")])
      } catch ClientError.http(404) {
        // Before 10.9, as with favourites.
      }
    }
    return try await page(["Items"], [
      URLQueryItem(name: "Recursive", value: "true"),
      URLQueryItem(name: "IncludeItemTypes", value: "Movie,Episode"),
      URLQueryItem(name: "Filters", value: "IsResumable"),
      URLQueryItem(name: "SortBy", value: "DatePlayed"),
      URLQueryItem(name: "SortOrder", value: "Descending"),
    ])
  }

  private func page(_ path: [String], _ query: [URLQueryItem], limit: Int = MediaServerPlace.limit) async throws -> [PlaceItem] {
    var query = query + [
      // The last one is Emby's, which leaves the date out unasked.
      URLQueryItem(name: "Fields", value: "ProviderIds,ProductionYear,UserDataLastPlayedDate"),
      URLQueryItem(name: "EnableImages", value: "false"),
      URLQueryItem(name: "Limit", value: String(limit)),
    ]
    if let userID { query.append(URLQueryItem(name: "userId", value: userID)) }
    let page: PlacePage = try await get(path, query: query)
    return page.items
  }

  static func places(resumable: [PlaceItem], upcoming: [PlaceItem], watched: [PlaceItem]) -> [MediaServerPlace] {
    var watchedAt: [String: Date] = [:]
    for item in watched {
      guard let series = item.seriesID, let date = item.lastPlayed else { continue }
      watchedAt[series] = max(watchedAt[series] ?? date, date)
    }
    return MediaServerPlace.onePerTitle(
      resumable.compactMap { place($0, playedAt: $0.lastPlayed) }
        + upcoming.compactMap { place($0, playedAt: $0.seriesID.flatMap { watchedAt[$0] }) })
  }

  private static func place(_ item: PlaceItem, playedAt: Date?) -> MediaServerPlace? {
    guard let playedAt else { return nil }
    var place: MediaServerPlace
    if item.type == "Episode" {
      guard let series = item.seriesID, let season = item.season, let episode = item.episode else { return nil }
      place = MediaServerPlace(itemID: item.id, seriesID: series, season: season, episode: episode,
                               episodeTitle: item.name, title: item.seriesName ?? "", playedAt: playedAt)
    } else {
      place = MediaServerPlace(itemID: item.id, keys: keys(item), title: item.name ?? "", year: item.year, playedAt: playedAt)
    }
    place.position = TimeInterval(item.userData?.positionTicks ?? 0) / 10_000_000
    place.duration = item.ticks.map { TimeInterval($0) / 10_000_000 }
    return place
  }

  static func adding(titles: [PlaceItem], to places: [MediaServerPlace]) -> [MediaServerPlace] {
    let titles = Dictionary(titles.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return places.map { place in
      guard let item = place.seriesID.flatMap({ titles[$0] }) else { return place }
      var place = place
      place.keys = keys(item)
      place.year = item.year
      return place
    }
  }

  private static func keys(_ item: PlaceItem) -> [String] {
    (item.providerIDs ?? [:]).compactMap { MediaServerIDs.key(catalogue: $0.key, value: $0.value) }.sorted()
  }
}
