import XCTest
@testable import PiraticUI

final class ShelfTileIdentityTests: XCTestCase {

  func testTileIDsIgnoreProgressWatchedAndArtwork() {
    let rest = MediaCard(id: 42, posterURL: "https://a.example/p.jpg", title: "Silo",
                         progress: 0.1, isWatched: false)
    let refreshed = MediaCard(id: 42, posterURL: "https://b.example/p.jpg", title: "Silo",
                              progress: 0.8, isWatched: true)
    XCTAssertEqual(ShelfTileIdentity.tileIDs(of: [rest]), [42])
    XCTAssertEqual(ShelfTileIdentity.tileIDs(of: [rest]),
                   ShelfTileIdentity.tileIDs(of: [refreshed]))
    XCTAssertNotEqual(rest, refreshed, "chrome changed; identity did not")
  }

  func testAProgressOnlyRefreshDoesNotReloadTheCollection() {
    let ids = [1, 2, 3]
    XCTAssertFalse(ShelfTileIdentity.shouldReloadData(previousIDs: ids, nextIDs: ids,
                                                      layoutChanged: false))
  }

  func testANewTileOrLayoutChangeDoesReload() {
    XCTAssertTrue(ShelfTileIdentity.shouldReloadData(previousIDs: [1, 2], nextIDs: [1, 2, 3],
                                                     layoutChanged: false))
    XCTAssertTrue(ShelfTileIdentity.shouldReloadData(previousIDs: [1, 2], nextIDs: [2, 1],
                                                     layoutChanged: false))
    XCTAssertTrue(ShelfTileIdentity.shouldReloadData(previousIDs: [1], nextIDs: [1],
                                                     layoutChanged: true))
  }
}
