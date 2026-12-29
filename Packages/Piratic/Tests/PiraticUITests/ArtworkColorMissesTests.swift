import XCTest
@testable import PiraticUI

final class ArtworkColorMissesTests: XCTestCase {
  private func misses() -> ArtworkColorMisses {
    ArtworkColorMisses(memo: ArtworkStampMemo<ArtworkColorMisses.Day>(
      file: nil, queueLabel: "test.color-misses", key: { Artwork.colorsKey(for: $0) }))
  }

  /// A poster the worker has no colours for is not asked again that day, at any size or
  /// day stamp; the next day it is.
  func testMissHoldsForTheDayAcrossSizes() throws {
    let misses = misses()
    let now = Date(timeIntervalSince1970: 1_797_300_000)
    let card = try XCTUnwrap(URL(string: "https://img.test/img/poster/by/kinopub/1?w=382&lang=ru"))
    let page = try XCTUnwrap(URL(string: "https://img.test/img/poster/by/kinopub/1?w=2400&lang=ru&d=20802"))
    XCTAssertFalse(misses.missed(card, now: now))
    misses.note(card, now: now)
    XCTAssertTrue(misses.missed(card, now: now))
    XCTAssertTrue(misses.missed(page, now: now))
    XCTAssertFalse(misses.missed(card, now: now.addingTimeInterval(WorkerArtwork.refreshInterval)))
  }

  func testProviderArtworkKeepsItsFullURLAsThePaletteKey() throws {
    let backdrop = try XCTUnwrap(URL(string: "https://images.example.com/photo?art=background"))
    let portrait = try XCTUnwrap(URL(string: "https://images.example.com/photo?art=portrait"))
    XCTAssertNotEqual(Artwork.colorsKey(for: backdrop), Artwork.colorsKey(for: portrait))
  }

  /// A picked picture carries a new edit token: it is asked at once.
  func testEditedPictureIsAskedAgain() throws {
    let misses = misses()
    let now = Date(timeIntervalSince1970: 1_797_300_000)
    let before = try XCTUnwrap(URL(string: "https://img.test/img/poster/by/kinopub/1?w=382&lang=ru"))
    let edited = try XCTUnwrap(URL(string: "https://img.test/img/poster/by/kinopub/1?w=382&lang=ru&edit=w1"))
    misses.note(before, now: now)
    XCTAssertFalse(misses.missed(edited, now: now))
    misses.remove([before])
    XCTAssertFalse(misses.missed(before, now: now))
  }
}
