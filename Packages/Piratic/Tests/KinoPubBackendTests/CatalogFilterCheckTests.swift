import XCTest
@testable import KinoPubBackend

final class CatalogFilterCheckTests: XCTestCase {

  func testTheTokenGoesToTheAPIHostsOnly() {
    XCTAssertEqual(CatalogFilterCheck.hosts.first?.host, "api.service-kp.com")
    XCTAssertTrue(CatalogFilterCheck.hosts.allSatisfy { $0.host?.hasPrefix("api.") == true })
  }

  func testAnIgnoredFilterIsToldFromAnObeyedOneAndASilentHostIsPassed() async throws {
    let check = CatalogFilterCheck(pause: .zero) { request in
      if request.host.host == "api.service-kp.com" { throw APIClientError.networkError(URLError(.timedOut)) }
      let names = Set(request.filters.map(\.name))
      if names == ["ac3"] { throw APIClientError.httpStatus(502, data: nil) }
      if names.contains("year") { return .init(total: 900, first: [7]) }
      if names.contains("voiceAuthor") { return .init(total: 40, first: [9]) }
      return .init(total: 32_000, first: [1, 2])
    }
    let lines = try await check.run().components(separatedBy: "\n")
    XCTAssertEqual(lines[0], "api.service-kp.com: не ответил (сеть -1001)")
    XCTAssertEqual(lines[1], "api.srvkp.com: всего 32000")
    XCTAssertTrue(lines.contains("  year=2020: ДЕЙСТВУЕТ, 900"))
    XCTAssertTrue(lines.contains("  voiceAuthor=2053: ДЕЙСТВУЕТ, 40"))
    XCTAssertTrue(lines.contains("  lang=fre: не действует"))
    XCTAssertTrue(lines.contains("  ac3=1: ошибка (HTTP 502)"))
    XCTAssertEqual(lines.filter { $0.contains("все фильтры сайта сразу: ДЕЙСТВУЕТ") }.count, CatalogFilterCheck.hosts.count - 2)
  }

  func testTheRequestNamesItsHostAndReadsTheAnswer() throws {
    let request = CatalogFilterCheck.Request(host: CatalogFilterCheck.hosts[1], filters: [.init(name: "conditions[]", value: "age_rating>=18")])
    let url = try XCTUnwrap(RequestBuilder(baseURL: CatalogFilterCheck.hosts[0]).build(with: request)?.url)
    XCTAssertEqual(url.host, "api.srvkp.com")
    XCTAssertEqual(url.path, "/v1/items")
    XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == "conditions[]" }?.value, "age_rating>=18")
    let json = #"{"items":[{"id":5}],"pagination":{"total":9,"current":1,"perpage":5,"total_items":41}}"#
    XCTAssertEqual(try JSONDecoder().decode(CatalogFilterCheck.Page.self, from: Data(json.utf8)), .init(total: 41, first: [5]))
  }
}
