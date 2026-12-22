//
//  VersionSourceMemoryTests.swift
//  PiraticTests
//
//  Per-title source and voice: Continue and the next episode open the same copy.
//

import XCTest
import KinoPubBackend
@testable import PiraticMetadata
@testable import Piratic

final class VersionSourceMemoryTests: XCTestCase {

  private var suiteNames: [String] = []

  override func tearDown() {
    for name in suiteNames { UserDefaults.standard.removePersistentDomain(forName: name) }
    suiteNames = []
  }

  private func suite() -> DefaultsSuite {
    let name = "VersionSourceMemoryTests.\(UUID().uuidString)"
    suiteNames.append(name)
    return .suite(name)
  }

  private func picks(_ source: String, title: Int, at date: Date) -> VersionSourceStore.Picks {
    .init(sources: [String(title): .init(value: source, date: date)])
  }

  func testSourceAndVoiceArePerTitle() {
    let store = VersionSourceStore(defaults: suite())
    store.record("filmix", for: 10)
    store.recordVoice("lostfilm", for: 10)
    store.record("soap4me", for: 20)
    store.recordVoice("4", for: 20)

    XCTAssertEqual(store.source(for: 10), "filmix")
    XCTAssertEqual(store.voice(for: 10), "lostfilm")
    XCTAssertEqual(store.source(for: 20), "soap4me")
    XCTAssertEqual(store.voice(for: 20), "4")
    XCTAssertNil(store.source(for: 30))
    XCTAssertNil(store.voice(for: 30))
  }

  func testALaterPickReplacesTheEarlierOneAndSurvivesALaunch() {
    let suite = suite()
    let store = VersionSourceStore(defaults: suite)
    store.record("filmix", for: 1)
    store.record("kinopub", for: 1)
    XCTAssertEqual(VersionSourceStore(defaults: suite).source(for: 1), "kinopub")
  }

  func testTheLatestPickOfAnyDeviceWins() {
    let store = VersionSourceStore(defaults: suite())
    let now = Date()
    store.record("kinopub", for: 1, at: now)
    store.record("kinopub", for: 2, at: now)
    store.receive(["ipad": picks("soap4me", title: 1, at: now.addingTimeInterval(60)),
                   "mac": picks("filmix", title: 2, at: now.addingTimeInterval(-60))])
    XCTAssertEqual(store.source(for: 1), "soap4me")
    XCTAssertEqual(store.source(for: 2), "kinopub")
  }

  /// Cards used to write kino.pub over the viewer's pick, with no date to tell which was last.
  func testUndatedPicksPreferTheOtherSource() {
    let suite = suite()
    suite.defaults.set(["1": "kinopub", "2": "filmix"], forKey: "versionSourceLast.v1")
    suite.defaults.set(["2": "lostfilm"], forKey: "versionSourceVoice.v1")
    let store = VersionSourceStore(defaults: suite)
    XCTAssertEqual(store.source(for: 1), "kinopub")
    XCTAssertEqual(store.source(for: 2), "filmix")
    XCTAssertEqual(store.voice(for: 2), "lostfilm")
    store.receive(["ipad": picks("soap4me", title: 1, at: Date(timeIntervalSince1970: 0))])
    XCTAssertEqual(store.source(for: 1), "soap4me")
  }

  func testAStandInDoesNotReplaceThePick() {
    let store = VersionSourceStore(defaults: suite())
    store.record("soap4me", for: 1)
    store.noteStandIn("kinopub", for: 1)
    store.recordPlayed("kinopub", for: 1)
    XCTAssertEqual(store.source(for: 1), "soap4me")
    // Picked by hand: now it is the viewer's choice, and stays one.
    store.record("kinopub", for: 1)
    store.record("soap4me", for: 1)
    store.recordPlayed("kinopub", for: 1)
    XCTAssertEqual(store.source(for: 1), "kinopub")
  }

  func testOnlyTheOldestPickGoesPastTheLimit() {
    let store = VersionSourceStore(defaults: suite())
    let start = Date()
    for title in 0...VersionSourceStore.limit {
      store.record("filmix", for: title, at: start.addingTimeInterval(Double(title)))
    }
    XCTAssertNil(store.source(for: 0))
    XCTAssertEqual(store.source(for: 1), "filmix")
    XCTAssertEqual(store.source(for: VersionSourceStore.limit), "filmix")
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

  /// A Russian series' rows (Sasha 2026-12-23): «Не требуется» and «Рус. Оригинальный» had
  /// become the names of Alloha, HDVB and Lift; a real studio still names its row.
  @MainActor
  func testOnlyARealStudioNamesALampacRow() throws {
    let url = try XCTUnwrap(URL(string: "http://lampac.example/lite/x"))
    let alloha = LampacBalancer(name: "Alloha", id: "alloha", url: url)
    let lift = LampacBalancer(name: "Lift", id: "lift", url: url)
    func found(_ label: String) -> LampacSourceFacts {
      LampacSourceFacts(state: .found, voices: 1, voiceNames: [label])
    }
    for label in ["Не требуется", "По умолчанию", "Рус. Оригинальный", "Оригинал", "Дубляж"] {
      XCTAssertNil(MediaItemView.lampacSoleStudio(found(label), balancer: alloha), label)
    }
    XCTAssertEqual(MediaItemView.lampacSoleStudio(found("LostFilm"), balancer: alloha), "LostFilm")
    XCTAssertEqual(MediaItemView.lampacStudiosLine(found("Рус. Оригинальный"), balancer: lift), "Рус")
    XCTAssertEqual(MediaItemView.lampacStudiosLine(found("Не требуется"), balancer: alloha, originalLanguage: "ru"), "Рус")
    XCTAssertNil(MediaItemView.lampacStudiosLine(found("Не требуется"), balancer: alloha))
    XCTAssertNil(MediaItemView.lampacStudiosLine(found("По умолчанию"), balancer: alloha, originalLanguage: "ru"))
  }
}
