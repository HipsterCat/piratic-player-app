import CoreMediaServers
import Foundation

extension PlexServerClient {
  public func places() async throws -> [MediaServerPlace] {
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
