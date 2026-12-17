//
//  OfflineArtworkTests.swift
//  PiraticUITests
//

import XCTest
@testable import PiraticUI

/// A download's kept picture answers for the same picture at any size or request hints.
final class OfflineArtworkTests: XCTestCase {

  func testThePictureKeyIgnoresSizeAndRequestHints() {
    let card = URL(string: "https://img.piratic.app/img/thumbnail/by/kinopub/42?w=450&s=2&e=7&lang=ru&src=https://cdn.staticpop.net/x.jpg&d=20261217")!
    let kept = URL(string: "https://img.example.app/img/thumbnail/by/kinopub/42?lang=ru&e=7&s=2&w=720&imdb=tt1")!
    XCTAssertEqual(OfflineArtwork.key(for: card), OfflineArtwork.key(for: kept))
  }

  func testOtherEpisodesAndKindsStayApart() {
    let seventh = URL(string: "https://img.piratic.app/img/thumbnail/by/kinopub/42?s=2&e=7")!
    let eighth = URL(string: "https://img.piratic.app/img/thumbnail/by/kinopub/42?s=2&e=8")!
    let cover = URL(string: "https://img.piratic.app/img/cover/by/kinopub/42?wide=1")!
    let plainCover = URL(string: "https://img.piratic.app/img/cover/by/kinopub/42")!
    XCTAssertNotEqual(OfflineArtwork.key(for: seventh), OfflineArtwork.key(for: eighth))
    XCTAssertNotEqual(OfflineArtwork.key(for: cover), OfflineArtwork.key(for: plainCover))
  }
}
