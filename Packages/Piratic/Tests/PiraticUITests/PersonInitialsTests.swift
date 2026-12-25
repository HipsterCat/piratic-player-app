import XCTest
@testable import PiraticUI

final class PersonInitialsTests: XCTestCase {
  func testInitials() {
    let expected = [
      "Селена Гомес": "СГ",
      "Samuel L. Jackson": "SJ",
      "Robert Downey Jr.": "RD",
      "Роберт Дауни мл.": "РД",
      "Phoebe Waller-Bridge": "PW",
      "  zendaya ": "Z",
      "«Weird Al» Yankovic": "WY",
      "50 Cent": "C",
      "": "",
    ]
    for (name, initials) in expected {
      XCTAssertEqual(PersonInitials.of(name), initials, name)
    }
  }
}
