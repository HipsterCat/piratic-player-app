import XCTest
@testable import PiraticMetadata

/// What a press on the title page's picture looks through (`StillImage.gallery`).
final class HeroGalleryTests: XCTestCase {
  private let hero = URL(string: "https://img.piratic.app/img/backdrop/by/tmdb/movie/27205?w=1280")!

  private func backdrop(_ file: String) -> StillImage {
    StillImage(url: URL(string: "https://img.piratic.app/t/p/w1920/\(file).jpg")!, source: "TMDB", aspect: 1.778,
               originalWidth: 3840)
  }

  /// The worker's own answer for «Inception», read live 2026-12-30.
  func testTheWorkersNameForATMDBFile() {
    XCTAssertEqual(StillImage.workerFileName(of: backdrop("8ZTVqvKDQ8emSGUEMjsS4yHAwrp").url), "ivskor")
  }

  func testTheHerosOwnBackdropIsNotShownTwice() {
    let twin = backdrop("8ZTVqvKDQ8emSGUEMjsS4yHAwrp")
    let pages = StillImage.gallery(from: hero, servedFile: "ivskor",
                                   backdrops: [backdrop("a"), twin, backdrop("b")], stills: [])
    XCTAssertEqual(pages.map(\.url), [twin.url, backdrop("a").url, backdrop("b").url])
    XCTAssertEqual(pages.first?.previewURL, hero)
    XCTAssertEqual(pages.first?.source, "TMDB")
    XCTAssertEqual(pages.first?.originalWidth, 3840)
  }

  func testAPictureFromElsewhereLeadsTheBackdrops() {
    let pages = StillImage.gallery(from: hero, servedFile: "other", backdrops: [backdrop("a")], stills: [backdrop("s")])
    XCTAssertEqual(pages.map(\.url), [hero, backdrop("a").url])
    XCTAssertNil(pages.first?.source)
  }

  func testStillsStandInWithoutBackdrops() {
    let pages = StillImage.gallery(from: hero, servedFile: nil, backdrops: [], stills: [backdrop("s")])
    XCTAssertEqual(pages.map(\.url), [hero, backdrop("s").url])
  }

  func testTextlessBackdropsComeFirst() throws {
    let json = Data("""
    {"backdrops":[{"file_path":"/ru.jpg","iso_639_1":"ru","vote_average":9},
                  {"file_path":"/low.jpg","iso_639_1":null,"vote_average":1,"aspect_ratio":1.778,"width":2560},
                  {"file_path":"/top.jpg","iso_639_1":null,"vote_average":5}]}
    """.utf8)
    let images = try JSONDecoder().decode(TMDBImages.self, from: json)
    XCTAssertEqual(images.backdropsForGallery().map(\.filePath), ["/top.jpg", "/low.jpg", "/ru.jpg"])
    XCTAssertEqual(images.backdropsForGallery()[1].aspectRatio, 1.778)
    XCTAssertEqual(images.backdropsForGallery()[1].width, 2560)
  }
}
