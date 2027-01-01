import CoreMediaServers
import CoreModels
@testable import ProviderJellyfin
import XCTest

/// Jellyfin's and Emby's answers read, and what they are asked to stream.
final class ProviderJellyfinTests: XCTestCase {
  private let jellyfin = JellyfinClient(baseURL: URL(string: "https://jf.example/base")!, token: "secret", userID: "user")

  private func items(_ text: String) throws -> [JellyfinClient.PlaceItem] {
    try JSONDecoder().decode(JellyfinClient.PlacePage.self, from: Data(text.utf8)).items
  }

  func testJellyfinFilesOfAnItem() throws {
    let item = try JSONDecoder().decode(JellyfinClient.LibraryItem.self, from: Data(#"""
    {"Id": "abc", "ProviderIds": {"Tmdb": "550", "Imdb": "tt0137523"},
     "UserData": {"PlaybackPositionTicks": 600000000},
     "MediaSources": [{"Id": "src", "Name": "1080p", "Bitrate": 18239254, "Size": 205191613, "Container": "mkv", "RunTimeTicks": 72000000000, "DefaultAudioStreamIndex": 2,
      "MediaStreams": [
       {"Index": 0, "Type": "Video", "Codec": "h264", "Width": 1920, "Height": 800, "BitDepth": 8},
       {"Index": 1, "Type": "Audio", "Codec": "ac3", "Language": "rus", "Title": "LostFilm", "IsDefault": true},
       {"Index": 2, "Type": "Audio", "Codec": "aac", "Language": "eng"},
       {"Index": 3, "Type": "Subtitle", "Codec": "subrip", "Language": "rus", "IsTextSubtitleStream": true},
       {"Index": 4, "Type": "Subtitle", "Codec": "pgssub", "Language": "eng", "IsTextSubtitleStream": false}]}]}
    """#.utf8))
    let copy = try XCTUnwrap(jellyfin.copies(in: item).first)
    XCTAssertEqual(copy.qualityMark, "HD", "a scope film is 1920×800")
    XCTAssertEqual(copy.title, "1080p")
    XCTAssertEqual(copy.bitrate, 18_239_254)
    XCTAssertEqual(copy.resumeAt, 60)
    XCTAssertEqual(copy.voices.map(\.language), ["ru", "en"])
    XCTAssertEqual(copy.voices.map(\.isDefault), [false, true])
    XCTAssertEqual(copy.subtitles.map(\.language), ["ru"])
    XCTAssertEqual(copy.subtitles.first?.url.path, "/base/Videos/abc/src/Subtitles/3/0/Stream.srt")
    XCTAssertTrue(copy.hasSubtitles)
  }

  func testAServerIsToldByItsAnswer() throws {
    func product(_ json: String) throws -> JellyfinClient.Product? {
      try JSONDecoder().decode(JellyfinClient.PublicInfo.self, from: Data(json.utf8)).product
    }
    XCTAssertEqual(try product(#"{"ServerName": "a", "Version": "4.10.3.0", "Id": "1"}"#), .emby)
    XCTAssertEqual(try product(#"{"ProductName": "Jellyfin Server", "Version": "12.4.0", "Id": "1"}"#), .jellyfin)
    XCTAssertEqual(try product(#"{"Version": "10.8.0", "Id": "1"}"#), .jellyfin)
    XCTAssertNil(try product(#"{"Id": "1"}"#))
  }

  func testEmbyMarks() throws {
    let source = try JSONDecoder().decode(JellyfinClient.LibrarySource.self, from: Data(#"""
    {"Id": "mediasource_1", "RunTimeTicks": 1200000000, "Chapters": [
      {"StartPositionTicks": 0, "MarkerType": "Chapter"}, {"StartPositionTicks": 50000000, "MarkerType": "IntroStart"},
      {"StartPositionTicks": 200000000, "MarkerType": "IntroEnd"}, {"StartPositionTicks": 1100000000, "MarkerType": "CreditsStart"}]}
    """#.utf8))
    XCTAssertEqual(source.marks, [.init(kind: .intro, start: 5, end: 20), .init(kind: .credits, start: 110, end: 120)])
  }

  func testTheTokenIsNamedAsTheServerReadsIt() {
    let url = jellyfin.baseURL.appending(path: "Videos/1/stream.mp4")
    XCTAssertEqual(jellyfin.withToken(url).query(), "ApiKey=secret")
    let emby = JellyfinClient(baseURL: jellyfin.baseURL, token: "secret", userID: "user", product: .emby)
    XCTAssertEqual(emby.withToken(url).query(), "api_key=secret")
  }

  func testEmbyIsAskedToCopyThePicture() throws {
    func profile(_ product: JellyfinClient.Product, direct: Bool) throws -> String {
      String(decoding: try JSONEncoder().encode(JellyfinClient.LibraryProfile(product: product, direct: direct)), as: UTF8.self)
    }
    XCTAssertFalse(try profile(.emby, direct: false).contains("VideoCodecTag"))
    XCTAssertTrue(try profile(.emby, direct: false).contains(#""DirectPlayProfiles":[]"#))
    XCTAssertTrue(try profile(.emby, direct: true).contains("VideoCodecTag"))
    XCTAssertTrue(try profile(.jellyfin, direct: false).contains("VideoCodecTag"))
  }

  func testJellyfinsProfileIsLimitedToTheSmallerPicture() throws {
    var profile = JellyfinClient.LibraryProfile(product: .jellyfin, direct: false)
    profile.limit(to: MediaServerQuality(lines: 720, bitrate: 4_000_000), product: .jellyfin)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
    XCTAssertEqual(json["MaxStreamingBitrate"] as? Int, 4_000_000)
    let limit = try XCTUnwrap((json["CodecProfiles"] as? [[String: Any]])?.last)
    XCTAssertNil(limit["Codec"], "whatever the codec")
    XCTAssertEqual(((limit["Conditions"] as? [[String: Any]])?.first)?["Value"] as? String, "1280")
  }

  func testEmbysProfileIsLimitedByTheTranscodingWidth() throws {
    var profile = JellyfinClient.LibraryProfile(product: .emby, direct: false)
    profile.limit(to: MediaServerQuality(lines: 720, bitrate: 4_000_000), product: .emby)
    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any])
    XCTAssertEqual(json["MaxStreamingBitrate"] as? Int, 4_000_000)
    XCTAssertEqual((json["TranscodingProfiles"] as? [[String: Any]])?.first?["MaxWidth"] as? Int, 1280)
  }

  func testJellyfinMarks() throws {
    let page = try JSONDecoder().decode(JellyfinClient.SkipPage.self, from: Data(#"""
    {"Items": [{"Id": "1", "ItemId": "2", "Type": "Intro", "StartTicks": 50000000, "EndTicks": 200000000},
               {"Id": "3", "ItemId": "2", "Type": "Commercial", "StartTicks": 300000000, "EndTicks": 400000000},
               {"Id": "4", "ItemId": "2", "Type": "Outro", "StartTicks": 1100000000, "EndTicks": 1200000000}],
     "TotalRecordCount": 3, "StartIndex": 0}
    """#.utf8))
    XCTAssertEqual(page.marks, [.init(kind: .intro, start: 5, end: 20), .init(kind: .credits, start: 110, end: 120)])
  }

  func testFavoritesLoadsBothPagesForTheSelectedUser() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FavoritesStub.self]
    var client = jellyfin
    client.session = URLSession(configuration: configuration)

    let favorites = try await client.favorites()

    XCTAssertEqual(favorites.map(\.id), ["movie", "show"])
    XCTAssertEqual(favorites.map(\.isSeries), [false, true])
    XCTAssertEqual(favorites.map(\.keys), [["tmdb:550"], ["tmdb:550"]])
  }

  func testLibraryItemSaysWhetherItIsAFavourite() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [LibraryItemStub.self]
    var client = jellyfin
    client.session = URLSession(configuration: configuration)

    let item = try await client.libraryItem(tmdbID: 550, isSeries: false)
    XCTAssertEqual(item?.id, "movie")
    XCTAssertEqual(item?.isFavorite, true)
    let other = try await client.libraryItem(tmdbID: 551, isSeries: false)
    XCTAssertEqual(other?.isFavorite, false, "no user data")
    let missing = try await client.libraryItem(tmdbID: 1, isSeries: false)
    XCTAssertNil(missing)
  }

  func testJellyfinPlaces() throws {
    let resumable = try items(#"""
    {"Items":[{"Id":"f","Type":"Movie","Name":"Fight Club","ProductionYear":1999,"RunTimeTicks":12000000000,
      "ProviderIds":{"Imdb":"tt0137523","Tmdb":"550"},
      "UserData":{"PlaybackPositionTicks":3000000000,"LastPlayedDate":"2026-12-23T13:35:58.6458336Z"}}]}
    """#)
    let upcoming = try items(#"""
    {"Items":[{"Id":"e2","Type":"Episode","Name":"Ep 2","SeriesId":"s","SeriesName":"Breaking Bad","ParentIndexNumber":1,"IndexNumber":2,
      "RunTimeTicks":12000000000,"UserData":{"PlaybackPositionTicks":0}},
     {"Id":"x2","Type":"Episode","Name":"Ep 2","SeriesId":"undated","SeriesName":"X","ParentIndexNumber":1,"IndexNumber":2}]}
    """#)
    let watched = try items(#"""
    {"Items":[{"Id":"e1","Type":"Episode","SeriesId":"s","UserData":{"LastPlayedDate":"2026-12-23T13:36:00.0000000Z"}},
              {"Id":"e0","Type":"Episode","SeriesId":"s","UserData":{"LastPlayedDate":"2026-12-01T10:00:00Z"}}]}
    """#)
    let series = try items(#"{"Items":[{"Id":"s","Type":"Series","ProductionYear":2008,"ProviderIds":{"Tmdb":"1396"}}]}"#)
    let places = JellyfinClient.adding(titles: series, to: JellyfinClient.places(resumable: resumable, upcoming: upcoming, watched: watched))
    XCTAssertEqual(places.map(\.itemID), ["e2", "f"], "a series with no date has no turn")
    XCTAssertEqual(places[0].keys, ["tmdb:1396"])
    XCTAssertEqual(places[0].year, 2008)
    XCTAssertEqual(places[0].playedAt, JellyfinClient.date("2026-12-23T13:36:00Z"))
    XCTAssertEqual(places[1].position, 300)
    XCTAssertEqual(places[1].keys, ["imdb:tt0137523", "tmdb:550"])
  }

  func testTheTokenGoesToItsServerAlone() {
    let elsewhere = URL(string: "https://other.example/video.m3u8")!
    XCTAssertEqual(jellyfin.withToken(elsewhere), elsewhere)
  }

  func testThePluginOpensAServerItHasATokenFor() {
    for (product, id) in [(JellyfinClient.Product.jellyfin, "jellyfin"), (.emby, "emby")] {
      let plugin = JellyfinPlugin(product)
      XCTAssertEqual(plugin.id.rawValue, id)
      XCTAssertNil(plugin.library(at: MediaServerConnection(url: jellyfin.baseURL, token: nil)))
      let library = plugin.library(at: MediaServerConnection(url: jellyfin.baseURL, token: "t", accountID: "u", deviceID: "mac"))
      let client = library as? JellyfinClient
      XCTAssertEqual(client?.product, product)
      XCTAssertEqual(client?.userID, "u")
      XCTAssertEqual(client?.callingDeviceID, "mac", "the device the token was given to")
    }
  }

  func testAFailureIsToldInServersTerms() {
    XCTAssertEqual(JellyfinClient.ClientError.http(401).fault, .http(401))
    XCTAssertEqual(JellyfinClient.ClientError.playback("NotAllowed").fault, .noStream)
    XCTAssertEqual(JellyfinClient.ClientError.notJellyfin.fault, .other)
  }
}

private final class FavoritesStub: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url,
          let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
          query.contains(URLQueryItem(name: "Filters", value: "IsFavorite")),
          query.contains(URLQueryItem(name: "userId", value: "user")) else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let body: String
    switch query.first(where: { $0.name == "StartIndex" })?.value {
    case "0":
      body = #"{"TotalRecordCount":2,"Items":[{"Id":"movie","Type":"Movie","Name":"Movie","ProviderIds":{"Tmdb":"550"}}]}"#
    case "1":
      body = #"{"TotalRecordCount":2,"Items":[{"Id":"show","Type":"Series","Name":"Show","ProviderIds":{"Tmdb":"550"}}]}"#
    default:
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class LibraryItemStub: URLProtocol {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url,
          let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
    let body = #"{"TotalRecordCount":2,"Items":[{"Id":"other","ProviderIds":{"Tmdb":"551"}},{"Id":"movie","ProviderIds":{"Tmdb":"550"},"UserData":{"IsFavorite":true}}]}"#
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
