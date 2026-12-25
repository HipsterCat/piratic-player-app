import XCTest
@testable import PiraticMetadata

/// The title page's videos rail: which TMDB videos it keeps and in what order.
final class TrailerRefOrderingTests: XCTestCase {
  private func video(_ key: String, _ type: String = "Trailer", lang: String?, site: String = "YouTube",
                     official: Bool = true, daysAgo: Double = 0) -> TrailerRef {
    TrailerRef(site: site, key: key, type: type, official: official, language: lang,
               name: key, publishedAt: Date(timeIntervalSinceNow: -daysAgo * 86_400))
  }

  func testKeepsAppEnglishAndOriginalLanguagesOnly() {
    let videos = [video("de", lang: "de"), video("ko", lang: "ko"), video("en", lang: "en"),
                  video("ru", lang: "ru"), video("none", lang: nil)]
    let kept = TrailerRef.forTitlePage(videos, appLanguage: "ru", originalLanguage: "ko")
    XCTAssertEqual(kept.map(\.key), ["ru", "en", "ko"])
  }

  /// A late source changes the list and every video is checked again. The row stays through
  /// it: gone for a moment, it took focus with it, up to Play (Sasha, 2026-12-25).
  func testTheRowStaysWhileALongerListIsChecked() {
    let old = [video("a", lang: "en"), video("b", lang: "en")]
    XCTAssertEqual(TrailerRef.shownWhileChecking(old, checked: [], needsCheck: true).map(\.key), ["a", "b"])
    let new = [video("c", lang: "ru")] + old
    XCTAssertEqual(TrailerRef.shownWhileChecking(old, checked: new, needsCheck: false).map(\.key), ["c", "a", "b"])
  }

  func testTheRowGoesOnceEveryVideoIsKnownToBeGone() {
    XCTAssertEqual(TrailerRef.shownWhileChecking([video("a", lang: "en")], checked: [], needsCheck: false), [])
  }

  func testTheFirstVideosShowBeforeTheRestAreChecked() {
    let first = [video("a", lang: "en")]
    XCTAssertEqual(TrailerRef.shownWhileChecking([], checked: first, needsCheck: true), first)
  }

  func testDropsNonYouTubeAndDuplicates() {
    let videos = [video("a", lang: "en", site: "Vimeo"), video("b", lang: "en"), video("b", lang: "en")]
    XCTAssertEqual(TrailerRef.forTitlePage(videos, appLanguage: "ru", originalLanguage: nil).map(\.key), ["b"])
  }

  func testTrailersBeforeTeasersBeforeClipsThenOfficialThenNewest() {
    let videos = [video("clip", "Clip", lang: "en"),
                  video("teaser", "Teaser", lang: "en"),
                  video("fan", "Trailer", lang: "en", official: false),
                  video("old", "Trailer", lang: "en", daysAgo: 30),
                  video("new", "Trailer", lang: "en", daysAgo: 1)]
    XCTAssertEqual(TrailerRef.forTitlePage(videos, appLanguage: "ru", originalLanguage: "en").map(\.key),
                   ["new", "old", "fan", "teaser", "clip"])
  }

  func testYouTubeLinks() {
    let ref = video("abc", lang: "en")
    XCTAssertEqual(ref.webURL?.absoluteString, "https://www.youtube.com/watch?v=abc")
    XCTAssertEqual(ref.appURL?.absoluteString, "youtube://www.youtube.com/watch?v=abc")
    XCTAssertEqual(ref.thumbnailURL?.absoluteString, "https://i.ytimg.com/vi/abc/hqdefault.jpg")
  }
}
