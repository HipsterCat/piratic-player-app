import XCTest
@testable import PiraticUI

/// «Где смотреть»: a service's mark comes from the app, whatever id the worker lists it under.
final class WatchServiceMarkTests: XCTestCase {

  func testServicesUnderForeignIDsFindTheirBundledMark() {
    let expected: [(id: String, name: String, asset: String)] = [
      ("tvoe", "TVOE", "tvoe"), ("kp:Иви", "Иви", "ivi"), ("557", "Wink", "wink"),
      ("115", "Okko", "okko"), ("kp:KION", "KION", "kion"), ("kp:START", "START", "start"),
      ("570", "Premier", "premier"), ("kp:PREMIER", "PREMIER", "premier"),
      ("116", "Amediateka", "amediateka"), ("117", "Кинопоиск", "kinopoisk_big_colorful"),
      ("kp:Смотрёшка", "Смотрёшка", "smotreshka"), ("283", "Crunchyroll", "crunchyroll"),
      ("8", "Netflix", "netflix"), ("kinoflex", "Flex", "kinoflex"),
    ]
    for service in expected {
      XCTAssertEqual(WatchServiceMark.assetName(id: service.id, name: service.name), service.asset, service.name)
    }
  }

  func testAnotherServiceKeepsItsOwnLogo() {
    for name in ["Premiere Max", "Starz", "Кино Старт", "HBO Max", "Официальный сайт"] {
      XCTAssertNil(WatchServiceMark.assetName(id: "1", name: name), name)
    }
  }
}
