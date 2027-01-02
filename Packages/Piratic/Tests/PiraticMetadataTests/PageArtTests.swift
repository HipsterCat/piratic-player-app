import Foundation
import XCTest
@testable import PiraticMetadata

final class PageArtTests: XCTestCase {
  func testTheWorkersListIsRead() throws {
    let body = #"{"art":{"company/2":{"logo":{"url":"https://image.tmdb.org/t/p/original/a.png","width":900,"height":300}},"tmdb-collection/10":{"picture":{"url":"https://api.piratic.app/p/b.jpg"}}}}"#
    let art = try XCTUnwrap(PageArt.decoded(Data(body.utf8)))
    XCTAssertEqual(art["company/2"]?[.logo]?.width, 900)
    XCTAssertNil(art["company/2"]?[.picture])
    XCTAssertNotNil(art[PageArtSubject(kind: .tmdbCollection, id: "10").key]?.picture)
    XCTAssertNil(PageArt.decoded(Data("{}".utf8)))
  }

  func testOneFileUnderAnyWidthAndHost() {
    XCTAssertEqual(PageArtFile.fileKey("https://image.tmdb.org/t/p/original/a.svg"),
                   PageArtFile.fileKey("https://api.piratic.app/t/p/w500/a.png"))
    XCTAssertEqual(PageArtFile.fileKey("https://example.com/a.png"), "https://example.com/a.png")
  }
}
