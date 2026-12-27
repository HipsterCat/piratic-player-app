@testable import PiraticMetadata
import XCTest

final class LampacVoiceLabelTests: XCTestCase {
  /// Labels Lampac's sources gave a Russian series (2026-12-23), and real dubs beside them.
  func testVoiceLabelsThatNameNoDub() {
    for label in ["Не требуется", "не требуется ", "По умолчанию", "По умолчанию (1080p)", "1080p", "HEVC 4K", "Озвучка 2", ""] {
      XCTAssertTrue(LampacVoiceLabel.isPlaceholder(label), label)
    }
    for label in ["LostFilm", "Дубляж", "Рус. Оригинальный", "Оригинал", "1+1", "HD Rezka"] {
      XCTAssertFalse(LampacVoiceLabel.isPlaceholder(label), label)
    }
    XCTAssertEqual(LampacVoiceLabel.originalLanguage("Рус. Оригинальный"), "ru")
    XCTAssertEqual(LampacVoiceLabel.originalLanguage("Не требуется", titleOriginal: "ru"), "ru")
    XCTAssertNil(LampacVoiceLabel.originalLanguage("Не требуется"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("По умолчанию", titleOriginal: "ru"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("Оригинал", titleOriginal: "en"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("Русский дубляж", titleOriginal: "en"))
    XCTAssertNil(LampacVoiceLabel.originalLanguage("LostFilm", titleOriginal: "en"))
  }
}
