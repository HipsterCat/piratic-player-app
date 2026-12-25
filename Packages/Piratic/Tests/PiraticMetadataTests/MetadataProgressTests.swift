import XCTest
@testable import PiraticMetadata

/// Each source drawn as it answers, and Kinopoisk's live score asked again by a Kinopoisk id
/// another source found (Sasha 2026-12-20, «Дар»: live ratings late, Kinopoisk «Оценок нет»).
final class MetadataProgressTests: XCTestCase {
  private let gift = MediaIdentity(kinopubId: 0, imdb: "tt1234567", kinopoisk: nil, title: "Дар",
                                   originalTitle: "Gift", year: 2026, isSeries: true)

  /// A quick live score is drawn long before a slow source answers.
  func testAQuickSourceIsDrawnBeforeTheSlowOne() async {
    let service = MetadataService(sources: [
      StubTitleSource(id: .kinopoiskLive, delay: 0.05) { _ in
        var meta = TitleMetadata()
        meta.relayedIMDbRating = 7.6
        meta.relayedIMDbVotes = 120
        return meta
      },
      StubTitleSource(id: .douban, delay: 2) { _ in TitleMetadata() },
    ])
    let drawn = Drawn()
    let started = Date()
    let result = await service.metadata(for: gift, only: nil, excluding: [], base: nil,
                                        earlyAfter: nil, earlyNeeds: [], onEarly: nil,
                                        onProgress: { meta in await drawn.note(meta, at: Date()) })
    XCTAssertEqual(result.relayedIMDbRating, 7.6)
    let first = await drawn.first
    XCTAssertEqual(first?.meta.relayedIMDbRating, 7.6)
    XCTAssertLessThan(first.map { $0.at.timeIntervalSince(started) } ?? 99, 1)
  }

  /// The page learns what a needed source said at once: not with the early step's clock, not
  /// with a slow source, and once.
  func testANeededSourceIsToldAtOnce() async {
    let service = MetadataService(sources: [
      StubTitleSource(id: .tmdb, delay: 0.05) { _ in
        var meta = TitleMetadata()
        meta.tmdbId = 7
        return meta
      },
      StubTitleSource(id: .douban, delay: 2) { _ in TitleMetadata() },
    ])
    let told = Drawn()
    let started = Date()
    _ = await service.metadata(for: gift, only: nil, excluding: [], base: nil,
                               earlyAfter: 1.5, earlyNeeds: [.tmdb],
                               onNeeds: { meta in await told.note(meta, at: Date()) }, onEarly: { _ in })
    let all = await told.all
    XCTAssertEqual(all.map(\.meta.tmdbId), [7])
    XCTAssertLessThan(all.first.map { $0.at.timeIntervalSince(started) } ?? 99, 1)
  }

  /// The live source found no Kinopoisk id by IMDb; Wikidata (or MyShows) named one: the
  /// score is asked again by it, and its votes without a score land.
  func testKinopoiskLiveIsAskedAgainByTheFoundID() async {
    let asked = Asked()
    let service = MetadataService(sources: [
      StubTitleSource(id: .kinopoiskLive) { identity in
        await asked.note(identity.kinopoisk)
        var meta = TitleMetadata()
        if identity.kinopoisk == 13_624_611 { meta.relayedKinopoiskVotes = 69 }
        return meta
      },
      StubTitleSource(id: .wikidata, delay: 0.1) { _ in
        var meta = TitleMetadata()
        meta.kinopoiskID = 13_624_611
        return meta
      },
    ])
    let result = await service.metadata(for: gift)
    XCTAssertEqual(result.kinopoiskID, 13_624_611)
    XCTAssertNil(result.relayedKinopoiskRating)
    XCTAssertEqual(result.relayedKinopoiskVotes, 69)
    let ids = await asked.ids
    XCTAssertEqual(ids, [nil, 13_624_611])
  }

  /// A title that came with its Kinopoisk id is never asked twice.
  func testNoSecondAskWhenTheTitleHadItsKinopoiskID() {
    var live = TitleMetadata()
    live.relayedKinopoiskVotes = nil
    var wikidata = TitleMetadata()
    wikidata.kinopoiskID = 13_624_611
    let known = MediaIdentity(kinopubId: 1, imdb: "tt1234567", kinopoisk: 13_624_611, title: "Дар",
                              originalTitle: "Gift", year: 2026, isSeries: true)
    XCTAssertNil(MetadataService.kinopoiskFollowUp(identity: known, liveIndex: 0, parts: [0: live, 1: wikidata],
                                                   answered: [0: 10, 1: 10]))
    XCTAssertEqual(MetadataService.kinopoiskFollowUp(identity: gift, liveIndex: 0, parts: [0: live, 1: wikidata],
                                                     answered: [0: 10, 1: 10])?.kinopoisk, 13_624_611)
    // Not before the live source has answered: it may still find the score by IMDb.
    XCTAssertNil(MetadataService.kinopoiskFollowUp(identity: gift, liveIndex: 0, parts: [1: wikidata],
                                                   answered: [1: 10]))
    var scored = TitleMetadata()
    scored.relayedKinopoiskRating = 7.1
    scored.relayedKinopoiskVotes = 900
    XCTAssertNil(MetadataService.kinopoiskFollowUp(identity: gift, liveIndex: 0, parts: [0: scored, 1: wikidata],
                                                   answered: [0: 10, 1: 10]))
  }
}

private actor Drawn {
  private(set) var all: [(meta: TitleMetadata, at: Date)] = []
  var first: (meta: TitleMetadata, at: Date)? { all.first }
  func note(_ meta: TitleMetadata, at: Date) { all.append((meta, at)) }
}

private actor Asked {
  private(set) var ids: [Int?] = []
  func note(_ id: Int?) { ids.append(id) }
}

private struct StubTitleSource: MetadataSource {
  let id: MetadataSourceID
  var delay: Double = 0
  let answer: @Sendable (MediaIdentity) async -> TitleMetadata
  var isConfigured: Bool { true }

  init(id: MetadataSourceID, delay: Double = 0,
       answer: @escaping @Sendable (MediaIdentity) async -> TitleMetadata) {
    self.id = id
    self.delay = delay
    self.answer = answer
  }

  func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
    return await answer(identity)
  }
}
