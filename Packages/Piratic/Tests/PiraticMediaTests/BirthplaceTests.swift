import XCTest
@testable import PiraticMedia

/// TMDB's own strings (2026-12-26).
final class BirthplaceTests: XCTestCase {
  func testShortForms() {
    let cases: [(String, String)] = [
      ("New York City, New York, USA", "🇺🇸 New York City, NY"),
      ("Brooklyn, New York City, New York, USA", "🇺🇸 New York City, NY"),
      ("Owensboro, Kentucky, USA ", "🇺🇸 Owensboro, KY"),
      ("Hammersmith, London, England, UK", "🇬🇧 Hammersmith, London"),
      ("Consett, County Durham, UK", "🇬🇧 Consett, County Durham"),
      ("Vancouver, British Columbia, Canada", "🇨🇦 Vancouver, BC"),
      ("Sydney, New South Wales, Australia", "🇦🇺 Sydney, NSW"),
      ("Gimhae, South Gyeongsang, South Korea", "🇰🇷 Gimhae, South Gyeongsang"),
      ("Beirut, Lebanon", "🇱🇧 Beirut"),
      ("Moscow, RSFSR, USSR [now Russia]", "🇷🇺 Moscow"),
      ("Tbilisi, Georgia", "🇬🇪 Tbilisi"),
      ("Leningrad, USSR", "Leningrad, USSR"),
    ]
    for (raw, short) in cases { XCTAssertEqual(Birthplace.short(raw, language: .ru), short) }
    XCTAssertEqual(Birthplace.short("USA", language: .ru), "🇺🇸 США")
    XCTAssertNil(Birthplace.short(" "))
    XCTAssertNil(Birthplace.short(nil))
  }
}
