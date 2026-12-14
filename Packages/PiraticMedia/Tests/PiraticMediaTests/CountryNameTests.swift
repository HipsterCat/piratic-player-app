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
