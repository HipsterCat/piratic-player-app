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

  func testUnknownStays() {
    XCTAssertEqual(CountryName.localized("СССР", language: .en), "СССР")
  }
}
