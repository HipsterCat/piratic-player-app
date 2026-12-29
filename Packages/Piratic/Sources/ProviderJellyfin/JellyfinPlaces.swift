import CoreMediaServers
import Foundation

/// What a Jellyfin or Emby server would go on with (docs/providers/media-servers.md,
/// «Continue Watching»): films and episodes stopped midway, and the next episode of a series.
extension JellyfinClient {
  struct PlacePage: Decodable {
    let items: [PlaceItem]
    let total: Int?
    private enum CodingKeys: String, CodingKey { case items = "Items", total = "TotalRecordCount" }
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

  public func places() async throws -> [MediaServerPlace] {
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

  public func favorites() async throws -> [MediaServerSavedTitle] {
    guard let userID, !userID.isEmpty else { throw URLError(.userAuthenticationRequired) }
    let pageSize = 100
    var path = product == .emby ? ["Users", userID, "Items"] : ["Items"]
    var start = 0
    var seen = Set<String>()
    var saved: [MediaServerSavedTitle] = []
    while start < 10_000 {
      let query = [
        URLQueryItem(name: "userId", value: userID),
        URLQueryItem(name: "Recursive", value: "true"),
        URLQueryItem(name: "IncludeItemTypes", value: "Movie,Series"),
        URLQueryItem(name: "Filters", value: "IsFavorite"),
        URLQueryItem(name: "Fields", value: "ProviderIds"),
        URLQueryItem(name: "EnableImages", value: "false"),
        URLQueryItem(name: "EnableTotalRecordCount", value: "true"),
        URLQueryItem(name: "StartIndex", value: String(start)),
        URLQueryItem(name: "Limit", value: String(pageSize)),
      ]
      let page: PlacePage
      do {
        page = try await get(path, query: query)
      } catch ClientError.http(404) where path == ["Items"] && start == 0 {
        path = ["Users", userID, "Items"]
        page = try await get(path, query: query)
      }
      guard page.items.allSatisfy({ seen.insert($0.id).inserted }) else {
        throw URLError(.cannotParseResponse)
      }
      saved += page.items.compactMap { item in
        guard let name = item.name, item.type == "Movie" || item.type == "Series" else { return nil }
        return MediaServerSavedTitle(id: item.id, title: name, year: item.year,
                                     isSeries: item.type == "Series", keys: Self.keys(item))
      }
      start += page.items.count
      if let total = page.total {
        if start >= total { return saved }
      } else if page.items.count < pageSize {
        return saved
      }
      guard !page.items.isEmpty else { throw URLError(.cannotParseResponse) }
    }
    throw URLError(.dataLengthExceedsMaximum)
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
