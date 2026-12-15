import XCTest
@testable import PiraticMetadata

final class EmojiTextTests: XCTestCase {
  func testTemplatedRussianBio() {
    // Uma Thurman's ru bio on TMDB (Sasha, 2026-12-15).
    let raw = "💥Ума Каруна Турман. Родилась в 1970-ом году в Бостоне\n\n"
      + "🏆Главные награды🏆: Золотой глобус (2003)\n\n"
      + "🎬Главные проекты🎬: «Криминальное чтиво» (1994)\n\n"
      + "⭐️Интересный факт⭐️: Ума получила имя в честь индуистской богини"
    XCTAssertEqual(EmojiText.stripped(raw),
                   "Ума Каруна Турман. Родилась в 1970-ом году в Бостоне\n\n"
                   + "Главные награды: Золотой глобус (2003)\n\n"
                   + "Главные проекты: «Криминальное чтиво» (1994)\n\n"
                   + "Интересный факт: Ума получила имя в честь индуистской богини")
  }

  func testSequencesAndTextSymbols() {
    XCTAssertEqual(EmojiText.stripped("👩🏽‍🎤 Певица 🇺🇸 США"), "Певица США")
    XCTAssertEqual(EmojiText.stripped("🏆: награды"), "награды")
    XCTAssertEqual(EmojiText.stripped("1️⃣ первый"), "1 первый")
    XCTAssertEqual(EmojiText.stripped("Marvel™ © 2020 ★ — тире"), "Marvel™ © 2020 ★ — тире")
    XCTAssertEqual(EmojiText.stripped("क्\u{200D}ष"), "क्\u{200D}ष")
    let plain = "  Обычный текст\n\n\n\nбез эмодзи "
    XCTAssertEqual(EmojiText.stripped(plain), plain)
  }
}
