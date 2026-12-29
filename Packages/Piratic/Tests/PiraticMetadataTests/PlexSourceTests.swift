//
//  PlexSourceTests.swift
//
//  Payloads in the shape metadata.provider.plex.tv answered `matches?guid=tmdb://157336`
//  (Interstellar, a cached answer seen 2026-11-09, trimmed) and in the shape Rivulet and
//  Plozz decode for `/commonsensemedia`.
//

import Synchronization
import XCTest
@testable import PiraticMetadata

final class PlexSourceTests: XCTestCase {

  private let matches = """
  {"MediaContainer": {"size": 1, "Metadata": [{
    "ratingKey": "5d7769cefb0d55001f530acd", "type": "movie", "title": "Interstellar",
    "contentRating": "PG-13", "rating": 7.3, "ratingImage": "rottentomatoes://image.rating.ripe",
    "audienceRating": 8.7, "audienceRatingImage": "rottentomatoes://image.rating.upright",
    "imdbRatingCount": 2631416, "publicPagesURL": "https://watch.plex.tv/movie/interstellar",
    "Rating": [{"image": "imdb://image.rating", "type": "audience", "value": 8.7},
               {"image": "rottentomatoes://image.rating.ripe", "type": "critic", "value": 7.3},
               {"image": "rottentomatoes://image.rating.upright", "type": "audience", "value": "8.7"},
               {"image": "themoviedb://image.rating", "type": "audience", "value": 8.5}],
    "CommonSenseMedia": [{"oneLiner": "Epic space adventure.", "AgeRating": [{"age": 11, "rating": 3, "type": "official"}]}]
  }]}}
  """

  private let fullCommonSense = """
  {"MediaContainer": {"CommonSenseMedia": [{
    "oneLiner": "Epic space adventure.", "parentsNeedToKnow": "Some peril and language.",
    "anyGood": "Yes.",
    "AgeRating": [{"age": "11", "rating": 3, "type": "official"}, {"age": 12, "type": "adult"}, {"age": 10, "type": "child"}],
    "ParentalAdvisoryTopic": [{"label": "Violence & Scariness", "positive": false, "rating": 2, "tag": "Peril in space."},
                              {"label": "Positive Messages", "positive": true, "rating": 4}],
    "TalkingPoint": [{"tag": "Why do the astronauts leave?"}]
  }]}}
  """

  func testItemMapsRatingsAgeAndShortCommonSense() throws {
    let item = try XCTUnwrap(JSONDecoder().decode(PlexContainerDTO.self, from: Data(matches.utf8))
      .mediaContainer?.metadata?.first)
    var meta = TitleMetadata()
    PlexSource.apply(item, to: &meta)
    XCTAssertEqual(meta.plexID, "5d7769cefb0d55001f530acd")
    XCTAssertEqual(meta.ageRating, "PG-13")
    XCTAssertEqual(meta.relayedIMDbRating, 8.7)
    XCTAssertEqual(meta.relayedIMDbVotes, 2_631_416)
    XCTAssertEqual(meta.externalRatings.map(\.kind), [.rottenTomatoes, .rottenTomatoesAudience])
    XCTAssertEqual(meta.externalRatings.map(\.value), [73, 87])
    XCTAssertEqual(meta.commonSense?.age, 11)
    XCTAssertEqual(meta.commonSense?.oneLiner, "Epic space adventure.")
    XCTAssertEqual(meta.externalLinks.first?.site, .plex)
  }

  func testDiscoverArtworkAndTitleFacts() throws {
    let data = Data("""
    {
      "title": "Example Show", "originalTitle": "Original Show", "summary": "The synopsis.",
      "tagline": "The tagline.", "duration": 2700000, "originallyAvailableAt": "2024-04-05",
      "clearLogo": "https://images.example.com/scalar.png",
      "thumb": "https://images.example.com/poster.jpg",
      "Image": [
        {"type": "clearLogo", "url": "/library/metadata/20/clearLogo"},
        {"type": "clearLogo", "url": "https://images.example.com/secret.png?X-Plex-Token=private"},
        {"type": "clearLogo", "url": "https://images.example.com/logo.png"},
        {"type": "background", "url": "https://images.example.com/background.jpg"}
      ],
      "OriginalImage": [{"type": "clearLogo", "url": "https://images.example.com/original.png"}],
      "Genre": [{"tag":"Comedy"}, {"tag":"comedy"}], "Country":[{"tag":"United States"}],
      "Role": [{"tag":"Actor", "role":"Character", "thumb":"https://images.example.com/actor.jpg"}],
      "Director": [{"tag":"Director"}], "Writer":[{"tag":"Writer"}], "Producer":[{"tag":"Producer"}],
      "studio": "Studio", "Studio":[{"tag":"Studio"}], "Network":[{"tag":"Network"}],
      "Review":[{"tag":"Critic","source":"Publication","text":"An excerpt.","link":"https://example.com/review"}]
    }
    """.utf8)
    let item = try JSONDecoder().decode(PlexMetadataDTO.self, from: data)
    var meta = TitleMetadata()
    PlexSource.apply(item, to: &meta, isSeries: true)
    XCTAssertEqual(meta.titleLogoURL?.lastPathComponent, "logo.png")
    XCTAssertEqual(meta.backdropURL?.lastPathComponent, "background.jpg")
    XCTAssertEqual(meta.artwork.poster?.lastPathComponent, "poster.jpg")
    XCTAssertEqual(meta.localizedName, "Example Show")
    XCTAssertEqual(meta.originalName, "Original Show")
    XCTAssertEqual(meta.overview, "The synopsis.")
    XCTAssertEqual(meta.tagline, "The tagline.")
    XCTAssertEqual(meta.runtime, 45)
    XCTAssertEqual(meta.firstAirDate, Date(timeIntervalSince1970: 1_712_275_200))
    XCTAssertNil(meta.releaseDate)
    XCTAssertEqual(meta.genres.map(\.id), ["comedy"])
    XCTAssertEqual(meta.productionCountries, ["US"])
    XCTAssertEqual(meta.cast.first?.character, "Character")
    XCTAssertEqual(meta.crew.map(\.department), ["Directing", "Writing", "Production"])
    XCTAssertEqual(meta.studios.map(\.name), ["Studio"])
    XCTAssertEqual(meta.productionCompanies.map(\.name), ["Network"])
    XCTAssertEqual(meta.reviews.first?.source, .plex)
    XCTAssertEqual(meta.reviews.first?.publication, "Publication")
    XCTAssertEqual(meta.reviews.first?.pageURL?.path, "/review")
  }

  func testUltraBlurColorsStayWithTheArtworkTheyDescribe() throws {
    let data = Data("""
    {
      "art":"https://images.example.com/default.jpg",
      "thumb":"https://images.example.com/poster.jpg",
      "UltraBlurColors":[{"topLeft":"001122","topRight":"#334455","bottomLeft":"667788","bottomRight":"99AABB"}],
      "Image":[
        {"type":"background","url":"https://images.example.com/background.jpg",
         "UltraBlurColors":{"topLeft":"112233","topRight":"445566","bottomLeft":"778899","bottomRight":"AABBCC"}},
        {"type":"coverPoster","url":"https://images.example.com/poster.jpg",
         "UltraBlurColors":{"topLeft":"broken","topRight":"112233"}}
      ],
      "Role":[{"tag":"Actor","thumb":"https://images.example.com/avatar.jpg",
               "UltraBlurColors":{"topLeft":"110000","topRight":"220000","bottomLeft":"330000","bottomRight":"440000"}}]
    }
    """.utf8)
    var meta = TitleMetadata()
    PlexSource.apply(try JSONDecoder().decode(PlexMetadataDTO.self, from: data), to: &meta)
    let defaultImage = try XCTUnwrap(URL(string: "https://images.example.com/default.jpg"))
    let backdrop = try XCTUnwrap(meta.backdropURL)
    let poster = try XCTUnwrap(meta.artwork.poster)
    let avatar = try XCTUnwrap(meta.cast.first?.photo)
    XCTAssertEqual(meta.artworkColors[defaultImage], "001122,334455,667788,99aabb")
    XCTAssertEqual(meta.artworkColors[backdrop], "112233,445566,778899,aabbcc")
    XCTAssertEqual(meta.artworkColors[avatar], "110000,220000,330000,440000")
    XCTAssertNil(meta.artworkColors[poster])
  }

  func testOriginalAndScalarLogoFallbacks() throws {
    let data = Data("""
    {"OriginalImage":[{"type":"clearLogo","url":"https://images.example.com/original.png"}],
     "clearLogo":"https://images.example.com/scalar.png"}
    """.utf8)
    var meta = TitleMetadata()
    PlexSource.apply(try JSONDecoder().decode(PlexMetadataDTO.self, from: data), to: &meta)
    XCTAssertEqual(meta.titleLogoURL?.lastPathComponent, "original.png")

    let scalar = Data(#"{"clearLogo":"https://images.example.com/scalar.png","Image":{"unexpected":"shape"}}"#.utf8)
    PlexSource.apply(try JSONDecoder().decode(PlexMetadataDTO.self, from: scalar), to: &meta)
    XCTAssertEqual(meta.titleLogoURL?.lastPathComponent, "scalar.png")
  }

  func testFullCommonSenseOutranksTheShortBlock() throws {
    let item = try XCTUnwrap(JSONDecoder().decode(PlexContainerDTO.self, from: Data(matches.utf8))
      .mediaContainer?.metadata?.first)
    var meta = TitleMetadata()
    PlexSource.apply(item, to: &meta)
    let dto = try XCTUnwrap(JSONDecoder().decode(PlexContainerDTO.self, from: Data(fullCommonSense.utf8))
      .mediaContainer?.commonSenseMedia?.first)
    let full = try XCTUnwrap(PlexSource.commonSense(dto))
    let merged = full.richer(than: meta.commonSense)
    XCTAssertEqual(merged.age, 11)
    XCTAssertEqual(merged.parentsAge, 12)
    XCTAssertEqual(merged.kidsAge, 10)
    XCTAssertEqual(merged.topics.map(\.label), ["Violence & Scariness", "Positive Messages"])
    XCTAssertEqual(merged.topics.last?.isPositive, true)
    XCTAssertEqual(merged.talkingPoints, ["Why do the astronauts leave?"])
    // The short block never replaces the full one.
    XCTAssertEqual(meta.commonSense?.richer(than: full).parentsNeedToKnow, "Some peril and language.")
  }

  func testTMDBMatchRetainsArtworkWhenDetailsOnlyContainText() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PlexStub.self]
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = PlexSource(access: PlexSignedIn(), session: URLSession(configuration: configuration),
                            cache: MetadataCache(directory: directory))
    let identity = MediaIdentity(kinopubId: 1, imdb: nil, kinopoisk: nil, title: "", originalTitle: "",
                                 year: 2024, isSeries: true, linkedTMDB: "tv/12")
    let answer = try await source.titleMetadata(for: identity)
    let meta = try XCTUnwrap(answer)
    XCTAssertEqual(meta.plexID, "show-key")
    XCTAssertEqual(meta.titleLogoURL?.lastPathComponent, "logo.png")
    XCTAssertEqual(meta.overview, "The detail synopsis.")
    let claims = meta.mediaFragments(kind: .show)
    XCTAssertEqual(claims.map(\.source), [.plex])
    XCTAssertEqual(claims.first?.entity.ids.first?.value, "12")
    XCTAssertEqual(claims.first?.entity.artwork.logo, meta.titleLogoURL)
    XCTAssertEqual(claims.first?.entity.release?.iso8601, "2024")
  }

  /// Common Sense Media refused without a Plex Pass: asked once, not on every title.
  func testARefusedCommonSenseIsNotAskedAgain() async throws {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [PlexStub.self]
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = PlexSource(access: PlexSignedIn(), session: URLSession(configuration: configuration),
                            cache: MetadataCache(directory: directory))
    PlexStub.commonSenseAsks.withLock { $0 = 0 }
    for imdb in ["tt0816692", "tt0133093"] {
      let identity = MediaIdentity(kinopubId: 1, imdb: imdb, kinopoisk: nil, title: "", originalTitle: "",
                                   year: 2014, isSeries: false)
      let meta = try await source.titleMetadata(for: identity)
      XCTAssertEqual(meta?.plexID, "key", "the rest of Plex's answer stays")
    }
    XCTAssertEqual(PlexStub.commonSenseAsks.withLock { $0 }, 1)
  }
}

private struct PlexSignedIn: PlexAccessProviding {
  func plexToken() -> String? { "token" }
  var plexClientIdentifier: String { "client" }
}

private final class PlexStub: URLProtocol {
  static let commonSenseAsks = Mutex(0)

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    let refused = url.path.hasSuffix("commonsensemedia")
    if refused { Self.commonSenseAsks.withLock { $0 += 1 } }
    let response = HTTPURLResponse(url: url, statusCode: refused ? 401 : 200, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    let item: String
    if URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(
      URLQueryItem(name: "guid", value: "tmdb://12")
    ) == true {
      item = #"""
      {"ratingKey":"show-key","year":2024,"Guid":[{"id":"tmdb://12"}],
       "Image":[{"type":"clearLogo","url":"https://images.example.com/logo.png"}]}
      """#
    } else if url.path.hasSuffix("/show-key") {
      item = #"{"ratingKey":"show-key","summary":"The detail synopsis."}"#
    } else {
      item = #"{"ratingKey":"key"}"#
    }
    client?.urlProtocol(self, didLoad: Data(#"{"MediaContainer":{"Metadata":["#.utf8)
      + Data(item.utf8) + Data("]}}".utf8))
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
