//
//  VersionSourceMemoryTests.swift
//  PiraticTests
//
//  Per-title source and voice: Continue and the next episode open the same copy.
//

import XCTest
@testable import Piratic

final class VersionSourceMemoryTests: XCTestCase {

  private var defaults: UserDefaults!
  private var suiteName: String!

  override func setUpWithError() throws {
    suiteName = "VersionSourceMemoryTests.\(UUID().uuidString)"
    defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
  }

  override func tearDownWithError() throws {
    defaults.removePersistentDomain(forName: suiteName)
  }

  func testSourceAndVoiceArePerTitle() {
    VersionSourceMemory.record("filmix", for: 10, defaults: defaults)
    VersionSourceMemory.recordVoice("lostfilm", for: 10, defaults: defaults)
    VersionSourceMemory.record("soap4me", for: 20, defaults: defaults)
    VersionSourceMemory.recordVoice("4", for: 20, defaults: defaults)

    XCTAssertEqual(VersionSourceMemory.last(for: 10, defaults: defaults), "filmix")
    XCTAssertEqual(VersionSourceMemory.voice(for: 10, defaults: defaults), "lostfilm")
    XCTAssertEqual(VersionSourceMemory.last(for: 20, defaults: defaults), "soap4me")
    XCTAssertEqual(VersionSourceMemory.voice(for: 20, defaults: defaults), "4")
    XCTAssertNil(VersionSourceMemory.last(for: 30, defaults: defaults))
    XCTAssertNil(VersionSourceMemory.voice(for: 30, defaults: defaults))
  }

  func testALaterPickReplacesTheEarlierOne() {
    VersionSourceMemory.record("filmix", for: 1, defaults: defaults)
    VersionSourceMemory.record("kinopub", for: 1, defaults: defaults)
    XCTAssertEqual(VersionSourceMemory.last(for: 1, defaults: defaults), "kinopub")
  }

  func testSourceKeyMapsToThePickerRow() {
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "filmix-12-1-2-lostfilm"), "filmix")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "soap4me-99"), "soap4me")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "online-vk-1"), "vkvideo")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "online-rutube-1"), "rutube")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-rezka-10-1-1"), "hdrezka")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-anilibria-10"), "anilibria")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-collaps-10"), "collaps")
    XCTAssertEqual(VersionSourceMemory.id(forSourceKey: "lampac-phantom-10"), "alloha")
    XCTAssertNil(VersionSourceMemory.id(forSourceKey: "youtube-abc"))
  }
}
