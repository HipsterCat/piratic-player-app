import XCTest
@testable import KinoPubBackend

final class OfflineTracksTests: XCTestCase {

  private struct Audio: AudioRendition {
    var renditionName: String
    var renditionLanguageCode: String
    var describesVideoForAccessibility = false
  }

  private struct Text: SubtitleRendition {
    var renditionLanguageCode: String
    var isForcedRendition = false
    var isCaptioningRendition = false
  }

  private let audio = [Audio(renditionName: "01. Многоголосый. Rezka (RUS)", renditionLanguageCode: "ru"),
                       Audio(renditionName: "02. Дубляж. Red Head Sound (RUS)", renditionLanguageCode: "ru"),
                       Audio(renditionName: "03. Оригинал (ENG)", renditionLanguageCode: "en")]
  private let rows = [AudioTrackInfo(lang: "rus", typeId: 2, typeTitle: "Многоголосый", authorTitle: "Rezka", index: 1),
                      AudioTrackInfo(lang: "rus", typeId: 1, typeTitle: "Дубляж", authorTitle: "Red Head Sound", index: 2),
                      AudioTrackInfo(lang: "eng", typeId: 6, typeTitle: "Оригинал", index: 3)]
  private let text = [Text(renditionLanguageCode: "en"),
                      Text(renditionLanguageCode: "ru", isForcedRendition: true),
                      Text(renditionLanguageCode: "ru"),
                      Text(renditionLanguageCode: "en", isForcedRendition: true)]

  private func best(apiTracks: [AudioTrackInfo], ledgers: [ScopedLedger] = []) -> OfflineTracks.Choice {
    OfflineTracks.best(audio: audio, subtitles: text, apiTracks: apiTracks) {
      TrackResolver.resolve(audio: $0, subtitles: $1, ledgers: ledgers, systemLanguages: ["ru"])
    }
  }

  func testTakesOneDubAndItsForcedSubtitles() {
    let choice = best(apiTracks: rows)
    XCTAssertEqual(choice.audio, 1)
    XCTAssertTrue(choice.subtitle == 1 || choice.forced == [1])
    XCTAssertFalse(choice.forced.contains(3))
  }

  func testNamesAreEnoughWithoutTheApiRows() {
    XCTAssertEqual(best(apiTracks: []).audio, 1)
  }

  func testTheDubPickedForTheTitleWins() {
    var ledger = TrackPreferenceLedger()
    ledger.recordAudio(rows[0].signature, at: Date(), picked: true)
    let scope = TrackMemoryScope.chain(titleID: 7, season: nil, isAnime: false)[0]
    XCTAssertEqual(best(apiTracks: rows, ledgers: [ScopedLedger(scope: scope, ledger: ledger)]).audio, 0)
  }

  func testNothingToChooseFrom() {
    let choice = OfflineTracks.best(audio: [Audio](), subtitles: [Text](), apiTracks: rows) {
      TrackResolver.resolve(audio: $0, subtitles: $1)
    }
    XCTAssertEqual(choice, OfflineTracks.Choice())
  }
}
