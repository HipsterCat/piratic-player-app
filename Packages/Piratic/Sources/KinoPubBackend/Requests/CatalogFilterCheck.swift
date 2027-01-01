//
//  CatalogFilterCheck.swift
//  KinoPubBackend
//
//  Which of the website's filters does the API obey? Sasha, 2027-01-01: the site filters by voice,
//  language, subtitles and age, films and series apart, and the API has a route for each kind of
//  list. So: one filter at a time, each kind by itself, on every route, and beside each list a
//  filter known to work, without which «ignored» proves nothing. Temporary: goes, with its button
//  in Settings › Advanced, once the answer is in piratic-watch's search-filters.md.
//

import Foundation

public struct CatalogFilterCheck: Sendable {

  /// One page of one list at one named host: no other host is asked when it is silent.
  public struct Request: Endpoint, Sendable {
    let host: URL
    public let path: String
    let query: [URLQueryItem]

    public var baseURLOverride: URL? { host }
    public var method: String { "GET" }
    public var headers: [String: String]? { nil }
    public var forceSendAsGetParams: Bool { false }
    public var parameters: [String: Any]? {
      Dictionary(query.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    }
  }

  public struct Page: Decodable, Equatable, Sendable {
    /// A title's id is a number, a subtitle language's may be a word.
    struct Item: Decodable {
      let id: String
      init(from decoder: Decoder) throws {
        let item = try decoder.container(keyedBy: CodingKeys.self)
        id = try (try? item.decode(Int.self, forKey: .id)).map(String.init) ?? item.decode(String.self, forKey: .id)
      }
      private enum CodingKeys: String, CodingKey { case id }
    }
    struct Count: Decodable { let total_items: Int? }
    /// The server's own count, where the list has one.
    public let total: Int?
    public let ids: [String]

    public init(total: Int?, ids: [String]) {
      self.total = total
      self.ids = ids
    }

    public init(from decoder: Decoder) throws {
      let page = try decoder.container(keyedBy: CodingKeys.self)
      ids = try page.decode([Item].self, forKey: .items).map(\.id)
      total = try page.decodeIfPresent(Count.self, forKey: .pagination)?.total_items
    }

    private enum CodingKeys: String, CodingKey { case items, pagination }
  }

  /// The API's own hosts. Never the website (`kino.watch/api`), never the viewer's own mirror.
  public static let hosts = APIHostPool.defaultHostURLs.filter { $0.host != "kino.watch" }

  static let kinds = ["movie", "serial"]

  /// As the website spells them, with values seen in its addresses. Not `period`: it is not a filter
  /// of its own here («Добавлено» goes as `created`), and it would blur the rest.
  static let site = items([
    ("lang", "spa"), ("voiceType", "4"), ("voiceAuthor", "9"), ("age", "18"), ("subtitle", "fre"),
    ("4k", "1"), ("ac3", "1"), ("noadvert", "1")
  ])

  /// As Кинопаб's own TV app and kpapp spell them: `subtitles`, and arrays with a number inside.
  static let apps = items([
    ("subtitles", "fre"), ("force[0]", "advert"), ("force[0]", "erotic"), ("force[0]", "quality"),
    ("conditions[]", "age>=18"), ("conditions[]", "age_rating>=18")
  ])

  /// Obeyed for certain in the catalogue and in search (2026-09-26): what our own filters send.
  static let control = items([("conditions[]", "year>=2020")])

  struct List: Sendable {
    let path: String
    let query: [URLQueryItem]
    let controls: [URLQueryItem]
    /// One by one from the start; otherwise all at once first, and one by one if that changes anything.
    let apart: Bool
  }

  static let catalogue = List(path: "/v1/items", query: items([("sort", "-created")]),
                              controls: control + items([("conditions[0]", "year>=2020")]), apart: true)
  static let lists = [
    catalogue,
    List(path: "/v1/items/search", query: items([("q", "ма")]), controls: control, apart: true),
    // These three obey `genre` (2026-12-01); whether they read conditions nobody has tried.
    List(path: "/v1/items/fresh", query: [], controls: items([("genre", "25")]), apart: false),
    List(path: "/v1/items/hot", query: [], controls: items([("genre", "25")]), apart: false),
    List(path: "/v1/items/popular", query: [], controls: items([("genre", "25")]), apart: false)
  ]

  let ask: @Sendable (Request) async throws -> Page
  let pause: Swift.Duration

  public init(pause: Swift.Duration = .milliseconds(400), ask: @escaping @Sendable (Request) async throws -> Page) {
    self.pause = pause
    self.ask = ask
  }

  /// The report, a line for each thing asked. Everything at the first host that answers; at the
  /// rest the catalogue of series only, with all the filters at once.
  public func run() async throws -> String {
    var lines: [String] = []
    do {
      var answered = false
      for host in Self.hosts {
        let name = host.host ?? host.absoluteString
        if answered {
          // Series: films were asked of every host in the first check, and nothing changed.
          try await check(Self.catalogue, kind: "serial", host: host, name: "\(name) serial", brief: true, into: &lines)
          continue
        }
        // The languages the server itself offers for its subtitle filter, and its spelling of them.
        do {
          let languages = try await page(Request(host: host, path: "/v1/subtitles", query: [])).ids
          lines.append("\(name): языки субтитров \(languages.prefix(6).joined(separator: ", ")), всего \(languages.count)")
          answered = true
        } catch let error where !Self.stops(error) {
          lines.append("\(name): /v1/subtitles ошибка (\(Self.reason(error)))")
        }
        for list in Self.lists {
          for kind in Self.kinds {
            let isThere = try await check(list, kind: kind, host: host, name: "\(list.path) \(kind)", brief: false, into: &lines)
            answered = answered || isThere
          }
          if !answered { break }
        }
      }
    } catch let error where Self.isTooMany(error) {
      lines.append("Остановлено: сервер просит реже (HTTP 429)")
    }
    return lines.joined(separator: "\n")
  }

  /// - Returns: whether the list itself answered.
  @discardableResult
  private func check(_ list: List, kind: String, host: URL, name: String, brief: Bool,
                     into lines: inout [String]) async throws -> Bool {
    let base = list.query + Self.items([("type", kind), ("perpage", "20")])
    func asked(_ filters: [URLQueryItem]) async throws -> Page {
      try await page(Request(host: host, path: list.path, query: base + filters))
    }
    let whole: Page
    do {
      whole = try await asked([])
    } catch let error where !Self.stops(error) {
      lines.append("\(name): не ответил (\(Self.reason(error)))")
      return false
    }
    lines.append("\(name): всего \(whole.total.map(String.init) ?? "не сказано")")

    /// - Returns: whether the filter changed the list; nil when the server refused it.
    func line(_ label: String, _ filters: [URLQueryItem]) async throws -> Bool? {
      do {
        let verdict = Self.verdict(try await asked(filters), whole: whole)
        lines.append("  \(label): \(verdict ?? "не действует")")
        return verdict != nil
      } catch let error where !Self.stops(error) {
        lines.append("  \(label): ошибка (\(Self.reason(error)))")
        return nil
      }
    }

    for filter in brief ? Self.control : list.controls {
      if try await line("сравнение, \(Self.label(filter))", [filter]) != true {
        lines.append("  ↑ заведомо рабочий фильтр не сработал, по этому списку судить нельзя")
      }
    }
    if brief || !list.apart {
      // `subtitles` beside the site's own: different names, so none replaces another.
      let together = Self.site + Self.apps.prefix(1)
      guard try await line("все сразу", together) != false, !brief else { return true }
    }
    for filter in Self.site + Self.apps { _ = try await line(Self.label(filter), [filter]) }
    return true
  }

  private func page(_ request: Request) async throws -> Page {
    try await Task.sleep(for: pause)
    return try await ask(request)
  }

  /// What the filter changed, nil for nothing. A title or two may be added while the check runs, so a
  /// close count is settled by the titles themselves.
  static func verdict(_ page: Page, whole: Page) -> String? {
    let first = page.ids.isEmpty ? "пусто" : "первые \(page.ids.prefix(3).joined(separator: ", "))"
    if let total = page.total, let all = whole.total, abs(total - all) > 3 { return "ДЕЙСТВУЕТ, \(total), \(first)" }
    let kept = Set(page.ids).intersection(whole.ids).count
    if page.ids.count == whole.ids.count, kept >= whole.ids.count - 3 { return nil }
    return "список другой (общих \(kept) из \(whole.ids.count)), \(first)"
  }

  private static func items(_ pairs: [(String, String)]) -> [URLQueryItem] {
    pairs.map { URLQueryItem(name: $0.0, value: $0.1) }
  }

  private static func label(_ filter: URLQueryItem) -> String { "\(filter.name)=\(filter.value ?? "")" }

  /// Asking on makes no sense: the check was cancelled, or the server wants fewer requests.
  private static func stops(_ error: Error) -> Bool { Task.isCancelled || error is CancellationError || isTooMany(error) }

  private static func isTooMany(_ error: Error) -> Bool {
    if case APIClientError.httpStatus(429, _) = error { true } else { false }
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
