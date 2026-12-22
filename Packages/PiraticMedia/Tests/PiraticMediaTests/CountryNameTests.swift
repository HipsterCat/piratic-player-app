import XCTest
@testable import PiraticMedia

final class CountryNameTests: XCTestCase {
  func testSortFormReadsNaturally() {
    XCTAssertEqual(CountryName.display("Корея Южная"), "Южная Корея")
    XCTAssertEqual(CountryName.display("Корея Северная"), "Северная Корея")
    XCTAssertEqual(CountryName.display("Гвинея Экваториальная"), "Экваториальная Гвинея")
    XCTAssertEqual(CountryName.display("Судан Южный"), "Южный Судан")
    XCTAssertEqual(CountryName.display("Македония Северная"), "Северная Македония")
  }

  func testNaturalNamesStayAsTheyAre() {
    for name in ["США", "Южная Корея", "Новая Зеландия", "Саудовская Аравия", "Великобритания",
                 "Босния-Герцеговина", "Коста-Рика", "Виргинские Острова", "Острова Кука",
                 "Объединённые Арабские Эмираты", "Конго (ДР)", "ЮАР", "СССР", "Китай", ""] {
      XCTAssertEqual(CountryName.display(name), name, name)
    }
  }
}

final class CountryNameLocalizedTests: XCTestCase {
  func testRussianStaysAsKinopubWritesIt() {
    XCTAssertEqual(CountryName.localized("США", language: .ru), "США")
    XCTAssertEqual(CountryName.localized("Корея Южная", language: .ru), "Южная Корея")
  }

  func testEnglishGoesThroughTheCode() {
    XCTAssertEqual(CountryName.localized("США", language: .en), "USA")
    XCTAssertEqual(CountryName.localized("Великобритания", language: .en), "UK")
    XCTAssertEqual(CountryName.localized("Франция", language: .en), "France")
    XCTAssertEqual(CountryName.localized("Корея Южная", language: .en), "South Korea")
  }

  /// TMDB gives codes; the system's words for some are official ones nobody says.
  func testCodesReadShort() {
    let russian = ["ZA": "ЮАР", "CN": "Китай", "US": "США", "KR": "Южная Корея", "CF": "ЦАР",
                   "PS": "Палестина", "DO": "Доминикана", "FR": "Франция"]
    for (code, name) in russian { XCTAssertEqual(CountryName.name(forCode: code, language: .ru), name) }
    XCTAssertEqual(CountryName.name(forCode: "CN", language: .en), "China")
    XCTAssertEqual(CountryName.name(forCode: "ZA", language: .en), "South Africa")
  }

  /// A title saved before the short form was known carries the system's name in words.
  func testOfficialNameInWordsReadsShort() throws {
    for code in ["ZA", "KR", "CF", "PS"] {
      let official = try XCTUnwrap(Locale(identifier: "ru_RU").localizedString(forRegionCode: code))
      XCTAssertEqual(CountryName.localized(official, language: .ru),
                     CountryName.name(forCode: code, language: .ru))
    }
  }

  func testShortNamesHaveCodes() {
    XCTAssertEqual(CountryName.isoCode("ЮАР"), "ZA")
    XCTAssertEqual(CountryName.localized("ЮАР", language: .en), "South Africa")
  }

  func testUnknownStays() {
    XCTAssertEqual(CountryName.localized("СССР", language: .en), "СССР")
  }
}
