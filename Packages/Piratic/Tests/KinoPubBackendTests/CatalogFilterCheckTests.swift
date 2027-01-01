import XCTest
@testable import KinoPubBackend

final class CatalogFilterCheckTests: XCTestCase {
  private typealias Page = CatalogFilterCheck.Page

  private static let whole = Page(total: 32_000, ids: (1...20).map(String.init))

  /// A server that obeys years and genres everywhere, and `age` for series in the catalogue only.
  private static func answer(_ request: CatalogFilterCheck.Request) -> Page {
    let query = request.parameters as? [String: String] ?? [:]
    if request.path == "/v1/subtitles" { return .init(total: nil, ids: ["rus", "eng"]) }
    if query["genre"] != nil || query.values.contains("year>=2020") { return .init(total: 900, ids: ["7"]) }
    if query["age"] != nil, query["type"] == "serial", request.path == "/v1/items" { return .init(total: 40, ids: ["9"]) }
    return whole
  }

  func testTheTokenGoesToTheAPIHostsOnly() {
    XCTAssertEqual(CatalogFilterCheck.hosts.first?.host, "api.service-kp.com")
    XCTAssertTrue(CatalogFilterCheck.hosts.allSatisfy { $0.host?.hasPrefix("api.") == true })
  }

  func testEachKindOnEachRouteIsJudgedByItself() async throws {
    let asked = Counter()
    let report = try await CatalogFilterCheck(pause: .zero) { request in
      await asked.add()
      return Self.answer(request)
    }.run()
    let parts = Self.parts(report)
    XCTAssertEqual(parts["/v1/items movie"]?.contains("  age=18: не действует"), true)
    XCTAssertEqual(parts["/v1/items serial"]?.contains("  age=18: ДЕЙСТВУЕТ, 40, первые 9"), true)
    XCTAssertEqual(parts["/v1/items serial"]?.contains("  lang=spa: не действует"), true)
    XCTAssertEqual(parts["/v1/items/search serial"]?.contains("  age=18: не действует"), true)
    XCTAssertEqual(parts["/v1/items/hot movie"], ["  сравнение, genre=25: ДЕЙСТВУЕТ, 900, первые 7", "  все сразу: не действует"])
    XCTAssertEqual(parts["api.srvkp.com serial"]?.last, "  все сразу: ДЕЙСТВУЕТ, 40, первые 9")
    XCTAssertFalse(report.contains("судить нельзя"))
    let count = await asked.count
    XCTAssertLessThan(count, 110)
  }

  func testAFailedControlIsSaidAndAGroupThatChangesAShortListIsTakenApart() async throws {
    let report = try await CatalogFilterCheck(pause: .zero) { request in
      let query = request.parameters as? [String: String] ?? [:]
      if request.path == "/v1/items/hot", query["lang"] != nil { return .init(total: nil, ids: ["3"]) }
      return .init(total: nil, ids: Self.whole.ids)
    }.run()
    let hot = try XCTUnwrap(Self.parts(report)["/v1/items/hot serial"])
    XCTAssertTrue(hot.contains { $0.contains("судить нельзя") })
    XCTAssertTrue(hot.contains("  lang=spa: список другой (общих 1 из 20), первые 3"))
    XCTAssertTrue(hot.contains("  age=18: не действует"))
  }

  func testASilentHostIsPassedARefusalIsTheFiltersOwnAndTooManyEndsTheCheck() async throws {
    let report = try await CatalogFilterCheck(pause: .zero) { request in
      if request.host.host == "api.service-kp.com" { throw APIClientError.networkError(URLError(.timedOut)) }
      let query = request.parameters as? [String: String] ?? [:]
      if query["ac3"] != nil { throw APIClientError.httpStatus(502, data: nil) }
      if request.path == "/v1/items/hot" { throw APIClientError.httpStatus(429, data: nil) }
      return Self.answer(request)
    }.run()
    let lines = report.components(separatedBy: "\n")
    XCTAssertEqual(lines.first, "api.service-kp.com: /v1/subtitles ошибка (сеть -1001)")
    XCTAssertTrue(lines.contains("api.srvkp.com: языки субтитров rus, eng, всего 2"))
    XCTAssertTrue(lines.contains("  ac3=1: ошибка (HTTP 502)"))
    XCTAssertEqual(lines.last, "Остановлено: сервер просит реже (HTTP 429)")
  }

  func testTheRequestNamesItsHostAndReadsTheAnswer() throws {
    let request = CatalogFilterCheck.Request(
      host: CatalogFilterCheck.hosts[1], path: "/v1/items", query: [.init(name: "conditions[0]", value: "age_rating>=18")])
    let url = try XCTUnwrap(RequestBuilder(baseURL: CatalogFilterCheck.hosts[0]).build(with: request)?.url)
    XCTAssertEqual(url.host, "api.srvkp.com")
    XCTAssertEqual(url.path, "/v1/items")
    XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first?.value, "age_rating>=18")
    func decoded(_ json: String) throws -> Page { try JSONDecoder().decode(Page.self, from: Data(json.utf8)) }
    XCTAssertEqual(try decoded(#"{"items":[{"id":5}],"pagination":{"total":9,"current":1,"perpage":5,"total_items":41}}"#),
                   .init(total: 41, ids: ["5"]))
    XCTAssertEqual(try decoded(#"{"items":[{"id":"rus"}]}"#), .init(total: nil, ids: ["rus"]))
  }

  /// The report's lines under each heading.
  private static func parts(_ report: String) -> [String: [String]] {
    var parts: [String: [String]] = [:]
    var heading = ""
    for line in report.components(separatedBy: "\n") {
      if line.hasPrefix("  ") { parts[heading, default: []].append(line) } else { heading = line.components(separatedBy: ":")[0] }
    }
    return parts
  }

  private actor Counter {
    var count = 0
    func add() { count += 1 }
  }
}
