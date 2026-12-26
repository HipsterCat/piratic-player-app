import XCTest
@testable import PiraticMetadata

final class SeriesTotalsTests: XCTestCase {
  /// `/v2/titles?kinopub=8894,2` as the worker answers it (2026-12-26): a film has no `tv`.
  func testTotalsComeBackByKinopubID() {
    let json = #"""
    {"results":[
      {"query":"kinopub:8894","type":"tv","ids":{"tmdb":"tv/1668"},"tv":{"status":"ended","seasons":10,"episodes":228}},
      {"query":"kinopub:2","type":"movie","ids":{"tmdb":"movie/603"}},
      {"query":"kinopub:3","type":"tv","tv":{"status":"planned","seasons":0,"episodes":null}}
    ]}
    """#
    XCTAssertEqual(CatalogTitlesClient.seriesTotals(Data(json.utf8)), [8894: .init(seasons: 10, episodes: 228)])
    XCTAssertNil(CatalogTitlesClient.seriesTotals(Data("<html>".utf8)))
  }
}
