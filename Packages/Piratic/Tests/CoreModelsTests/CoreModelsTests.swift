import XCTest
import PiraticMedia
@testable import CoreModels

final class OfferRankingTests: XCTestCase {
  private func offer(_ provider: ProviderID, _ access: [Offer.Access], qualities: Set<Offer.Quality> = [],
                     countries: [String] = []) -> Offer {
    Offer(provider: provider, key: provider.rawValue, access: access, qualities: qualities, countries: countries)
  }

  func testInAppComesFirst() {
    let netflix = offer("8", [.subscription])
    let kinopub = offer(.kinopub, [.inApp])
    XCTAssertEqual(OfferRanking().ranked([netflix, kinopub]).map(\.provider), [.kinopub, "8"])
  }

  func testViewersOrderBeatsWayIn() {
    let soap = offer(.soap4me, [.inApp])
    let kinopub = offer(.kinopub, [.inApp])
    let ranking = OfferRanking(preferred: [.soap4me, .kinopub])
    XCTAssertEqual(ranking.ranked([kinopub, soap]).map(\.provider), [.soap4me, .kinopub])
  }

  func testUnlistedProvidersGoAfterListed() {
    let filmix = offer(.filmix, [.inApp])
    let kinopub = offer(.kinopub, [.inApp])
    let ranking = OfferRanking(preferred: [.kinopub])
    XCTAssertEqual(ranking.ranked([filmix, kinopub]).map(\.provider), [.kinopub, .filmix])
  }

  func testWayInThenQuality() {
    let rent = offer("2", [.rent], qualities: [.uhd])
    let free = offer("3", [.free], qualities: [.sd])
    let freeHD = offer("4", [.free], qualities: [.hd])
    XCTAssertEqual(OfferRanking().ranked([rent, free, freeHD]).map(\.provider), ["4", "3", "2"])
  }

  func testOffersOutsideTheCountryGoLast() {
    let usOnly = offer("8", [.inApp], countries: ["US"])
    let everywhere = offer("9", [.search])
    let ranking = OfferRanking(country: "ru")
    XCTAssertEqual(ranking.ranked([usOnly, everywhere]).map(\.provider), ["9", "8"])
  }

  func testTiesKeepTheOrderGiven() {
    let a = offer("a", [.free]), b = offer("b", [.free]), c = offer("c", [.free])
    XCTAssertEqual(OfferRanking().ranked([b, c, a]).map(\.provider), ["b", "c", "a"])
  }

  func testAccessIsSortedBestFirst() {
    XCTAssertEqual(offer("x", [.buy, .subscription, .rent]).access, [.subscription, .rent, .buy])
  }
}

final class TitleQueryTests: XCTestCase {
  func testMatchingByIDOrName() {
    let query = TitleQuery(kind: .movie, ids: [ExternalID(.imdb, "tt0133093")], names: [], year: 1999)
    XCTAssertTrue(query.canBeMatched(byIDs: [.imdb], orByName: false))
    XCTAssertFalse(query.canBeMatched(byIDs: [.kinopub], orByName: true))
    XCTAssertEqual(query.id(.imdb), "tt0133093")
    XCTAssertNil(query.id(.tmdb))
    let named = TitleQuery(kind: .movie, names: ["Матрица"])
    XCTAssertTrue(named.canBeMatched(byIDs: [.kinopub], orByName: true))
  }

  func testCodableRoundTrip() throws {
    let query = TitleQuery(kind: .show, ids: [ExternalID(.tmdb, "1399")], names: ["Игра престолов"], year: 2011)
    let data = try JSONEncoder().encode(query)
    XCTAssertEqual(try JSONDecoder().decode(TitleQuery.self, from: data), query)
    let offer = Offer(provider: .kinopub, key: "8150", access: [.inApp], qualities: [.uhd], audioLanguages: ["ru"])
    XCTAssertEqual(try JSONDecoder().decode(Offer.self, from: JSONEncoder().encode(offer)), offer)
    XCTAssertEqual(String(data: try JSONEncoder().encode(ProviderID.kinopub), encoding: .utf8), "\"kinopub\"")
  }
}

final class OfferSearchTests: XCTestCase {
  private struct Stub: PlaybackProvider {
    let id: ProviderID
    var displayName: String { id.rawValue }
    let result: Result<[Offer], StubError>
    let delay: Duration

    func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
      try await Task.sleep(for: delay)
      return try result.get()
    }

    func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
      try result.get().map { PlaybackStream(provider: id, key: $0.key, target: target) }
    }

    func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
      PlaybackRequest(stream: stream, url: URL(string: "https://example.com/\(stream.key).m3u8")!)
    }
  }

  private struct StubError: Error {}

  func testEveryProviderAnswersAndFailuresAreKept() async {
    let query = TitleQuery(kind: .movie, names: ["Матрица"])
    let found = Offer(provider: .kinopub, key: "1", access: [.inApp])
    let search = OfferSearch(providers: [
      Stub(id: .kinopub, result: .success([found]), delay: .milliseconds(5)),
      Stub(id: .filmix, result: .failure(StubError()), delay: .zero)
    ])
    var answers: [ProviderID: OfferSearch.Answer] = [:]
    for await (id, answer) in search.answers(for: query) { answers[id] = answer }
    XCTAssertEqual(answers[.kinopub]?.offers, [found])
    if case .failed = answers[.filmix] {} else { XCTFail("Filmix's failure was lost") }
  }

  func testOffersKeepProviderOrderWhateverAnswersFirst() async {
    let query = TitleQuery(kind: .movie, names: ["x"])
    let slow = Offer(provider: "slow", key: "1", access: [.free])
    let fast = Offer(provider: "fast", key: "1", access: [.free])
    let search = OfferSearch(providers: [
      Stub(id: "slow", result: .success([slow]), delay: .milliseconds(20)),
      Stub(id: "fast", result: .success([fast]), delay: .zero)
    ])
    let offers = await search.offers(for: query)
    XCTAssertEqual(offers.map(\.provider), ["slow", "fast"])
  }
}
