//
//  CatalogFilterCheck.swift
//  KinoPubBackend
//
//  Which of the website's filters does `/v1/items` obey? Sasha, 2027-01-01: the site filters by
//  voice, language, subtitles and age, and the API may differ from host to host. Temporary: goes,
//  with its button in Settings › Advanced, once the answer is in piratic-watch's search-filters.md.
//

import Foundation

public struct CatalogFilterCheck: Sendable {

  /// One page of `/v1/items` at one named host: no other host is asked when it is silent.
  public struct Request: Endpoint, Sendable {
    let host: URL
    let filters: [URLQueryItem]

    public var baseURLOverride: URL? { host }
    public var path: String { "/v1/items" }
    public var method: String { "GET" }
    public var headers: [String: String]? { nil }
    public var forceSendAsGetParams: Bool { false }
    public var parameters: [String: Any]? {
      var all: [String: Any] = ["type": "movie", "sort": "-created", "perpage": 5]
      for filter in filters { all[filter.name] = filter.value ?? "" }
      return all
    }
  }

  public struct Page: Decodable, Equatable, Sendable {
    struct Item: Decodable { let id: Int }
    struct Count: Decodable { let total_items: Int }
    public let total: Int
    public let first: [Int]

    public init(total: Int, first: [Int]) {
      self.total = total
      self.first = first
    }

    public init(from decoder: Decoder) throws {
      let page = try decoder.container(keyedBy: CodingKeys.self)
      first = try page.decode([Item].self, forKey: .items).map(\.id)
      // The server's own count or nothing: one made of pages is no proof.
      total = try page.decode(Count.self, forKey: .pagination).total_items
    }

    private enum CodingKeys: String, CodingKey { case items, pagination }
  }

  /// The API's own hosts. Never the website (`kino.watch/api`), never the viewer's own mirror.
  public static let hosts = APIHostPool.defaultHostURLs.filter { $0.host != "kino.watch" }

  /// Obeyed for certain: without it a list of «ignored» would prove nothing.
  static let control = URLQueryItem(name: "year", value: "2020")

  /// As they stand in the addresses of the website's pages.
  static let site = [
    ("subtitle", "fre"), ("lang", "fre"), ("voiceType", "1"), ("voiceAuthor", "2053"), ("age", "18"),
    ("period", "week"), ("years", "2020"), ("kinopoisk", "8"), ("imdb", "8"),
    ("4k", "1"), ("ac3", "1"), ("noadvert", "1")
  ].map { URLQueryItem(name: $0.0, value: $0.1) }

  /// Not on the site, and not tried before.
  static let others = [
    ("force[]", "advert"), ("force[]", "erotic"),
    ("conditions[]", "age_rating>=18"), ("conditions[]", "subtitles>0"), ("conditions[]", "duration>10000")
  ].map { URLQueryItem(name: $0.0, value: $0.1) }

  let ask: @Sendable (Request) async throws -> Page
  let pause: Swift.Duration

  public init(pause: Swift.Duration = .milliseconds(400), ask: @escaping @Sendable (Request) async throws -> Page) {
    self.pause = pause
    self.ask = ask
  }

  /// The report, a line for each thing asked. Every filter at the first host that answers; at the
  /// rest all of the site's at once, which tells whether any of them is obeyed there.
  public func run() async throws -> String {
    var lines: [String] = []
    var isFirst = true
    for host in Self.hosts {
      let name = host.host ?? host.absoluteString
      let whole: Page
      do {
        whole = try await ask(Request(host: host, filters: []))
      } catch {
        try Task.checkCancellation()
        lines.append("\(name): не ответил (\(Self.reason(error)))")
        continue
      }
      lines.append("\(name): всего \(whole.total)")
      let asked = isFirst ? ([Self.control] + Self.site + Self.others).map { [$0] } : [Self.site]
      isFirst = false
      for filters in asked {
        try await Task.sleep(for: pause)
        let label = filters.count == 1 ? "\(filters[0].name)=\(filters[0].value ?? "")" : "все фильтры сайта сразу"
        do {
          let page = try await ask(Request(host: host, filters: filters))
          lines.append("  \(label): \(Self.verdict(page, whole: whole))")
        } catch {
          try Task.checkCancellation()
          lines.append("  \(label): ошибка (\(Self.reason(error)))")
        }
      }
      try await Task.sleep(for: pause)
    }
    return lines.joined(separator: "\n")
  }

  /// A film or two may be added while the check runs.
  static func verdict(_ page: Page, whole: Page) -> String {
    if abs(page.total - whole.total) > 3 { return "ДЕЙСТВУЕТ, \(page.total)" }
    return page.first == whole.first ? "не действует" : "итог тот же (\(page.total)), фильмы другие"
  }

  /// A status or a code only: an error's own text may carry the address asked.
  static func reason(_ error: Error) -> String {
    switch error {
    case APIClientError.httpStatus(let code, _): "HTTP \(code)"
    case APIClientError.networkError(let inner as URLError): "сеть \(inner.code.rawValue)"
    case APIClientError.networkError(let inner as BackendError): "\(inner.status)"
    case APIClientError.decodingError: "ответ не по форме"
    default: "сбой"
    }
  }
}
