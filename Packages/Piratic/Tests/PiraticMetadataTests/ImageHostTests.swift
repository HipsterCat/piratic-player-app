import XCTest
@testable import PiraticMetadata

final class ImageHostTests: XCTestCase {
  private let base = URL(string: "https://img.example.test")
  private let worker = URL(string: "https://api.example.test")

  func testDirectKeepsThePathAndQuery() throws {
    let url = try XCTUnwrap(URL(string: "https://img.example.test/img/poster/a%20b.jpg?w=500&v=2"))
    XCTAssertEqual(ImageHost.direct(url, base: base, worker: worker)?.absoluteString,
                   "https://api.example.test/img/poster/a%20b.jpg?w=500&v=2")
  }

  func testOtherAddressesHaveNoDirectOne() throws {
    let other = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/a.jpg"))
    XCTAssertNil(ImageHost.direct(other, base: base, worker: worker))
    let own = try XCTUnwrap(URL(string: "https://api.example.test/img/a.jpg"))
    XCTAssertNil(ImageHost.direct(own, base: base, worker: worker))
    XCTAssertNil(ImageHost.direct(own, base: worker, worker: worker))
    XCTAssertNil(ImageHost.direct(own, base: nil, worker: worker))
  }

  func testTMDBsOwnPictureGoesThroughOurHost() throws {
    let tmdb = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/a.jpg"))
    XCTAssertEqual(ImageHost.ours(tmdb, base: base, worker: worker)?.absoluteString,
                   "https://img.example.test/t/p/w500/a.jpg")
    XCTAssertEqual(ImageHost.ours(tmdb, base: nil, worker: worker)?.absoluteString,
                   "https://api.example.test/t/p/w500/a.jpg")
    XCTAssertNil(ImageHost.ours(tmdb, base: nil, worker: nil))
  }

  func testAYouTubeStillHasAnAddressOnOurHost() throws {
    let still = try XCTUnwrap(URL(string: "https://i.ytimg.com/vi/RlKr_lO45Nc/hqdefault.jpg"))
    XCTAssertEqual(ImageHost.youTubeStill(still, base: base, worker: worker)?.absoluteString,
                   "https://img.example.test/img/youtube/RlKr_lO45Nc/hqdefault.jpg")
    XCTAssertEqual(ImageHost.youTubeStill(still, base: nil, worker: worker)?.absoluteString,
                   "https://api.example.test/img/youtube/RlKr_lO45Nc/hqdefault.jpg")
    XCTAssertNil(ImageHost.youTubeStill(still, base: nil, worker: nil))
    let other = try XCTUnwrap(URL(string: "https://image.tmdb.org/t/p/w500/a.jpg"))
    XCTAssertNil(ImageHost.youTubeStill(other, base: base, worker: worker))
  }

  func testOnlyTMDBsPicturesAreRewritten() throws {
    let site = try XCTUnwrap(URL(string: "https://www.themoviedb.org/movie/603"))
    XCTAssertNil(ImageHost.ours(site, base: base, worker: worker))
    let own = try XCTUnwrap(URL(string: "https://img.example.test/t/p/w500/a.jpg"))
    XCTAssertNil(ImageHost.ours(own, base: base, worker: worker))
    let odd = try XCTUnwrap(URL(string: "https://image.tmdb.org/other/a.jpg"))
    XCTAssertNil(ImageHost.ours(odd, base: base, worker: worker))
  }
}
