import Foundation
import PiraticLogging

/// One outside service a title can have an id on, as the worker lists it (`GET /v1/services`,
/// `workers/tmdb-proxy/src/services.js` in piratic-watch): which hosts its pages live on, how a
/// page address becomes the stored id (`paths`), the page again from the id, its own search.
/// Sasha, 2026-12-19: «позволим мне вводить в поле в идентификаторах все что в теории мы
/// храним… надо банально все делать кликабельным всегда».
public struct ServiceInfo: Sendable, Hashable, Codable, Identifiable {
  public struct PathRule: Sendable, Hashable, Codable {
    /// A JavaScript regular expression on the path and query («^/media_items/(\d+)»).
    public let match: String
    /// The stored value from its groups («$1», «$1/$2»).
    public let value: String
  }

  /// How the viewer's Lampac server opens the title by this very page: its modules, the
  /// parameter they take it in, and its form (`{value}`: the stored value).
  public struct LampacPage: Sendable, Hashable, Codable {
    public let modules: [String]
    public let param: String
    public let value: String

    public init(modules: [String], param: String, value: String) {
      self.modules = modules
      self.param = param
      self.value = value
    }
  }

  public let key: String
  public let name: String
  /// base · watch · tv · ratings · anime.
  public let group: String
  public let hosts: [String]
  public let paths: [PathRule]
  /// The stored value's own pattern, when the service has one.
  public let value: String?
  /// `{value}` the stored value, `{tail}` its last path part.
  public let page: String?
  public let pageSeries: String?
  /// `{query}` the search text.
  public let search: String?
  /// What an offer from a bare key is: `flatrate`, `free`.
  public let access: String?
  /// The name «Где смотреть» lists the service under.
  public let watchName: String?
  /// The id means something else in lower case (a YouTube playlist).
  public let keepsCase: Bool?
  /// Set for a site Lampac plays from (Kinogo, HDRezka).
  public let lampac: LampacPage?

  public var id: String { key }

  enum CodingKeys: String, CodingKey {
    case key, name, group, hosts, paths, value, page, search, access, lampac
    case pageSeries = "page_series"
    case watchName = "watch_name"
    case keepsCase = "keeps_case"
  }

  public init(key: String, name: String, group: String, hosts: [String], paths: [PathRule] = [],
              value: String? = nil, page: String? = nil, pageSeries: String? = nil, search: String? = nil,
              access: String? = nil, watchName: String? = nil, keepsCase: Bool? = nil,
              lampac: LampacPage? = nil) {
    self.key = key
    self.name = name
    self.group = group
    self.hosts = hosts
    self.paths = paths
    self.value = value
    self.page = page
    self.pageSeries = pageSeries
    self.search = search
    self.access = access
    self.watchName = watchName
    self.keepsCase = keepsCase
    self.lampac = lampac
  }

  public var isWatch: Bool { group == "watch" || group == "tv" }
}

/// The viewer's search engine, for a service we hold no id on and that has no search of its own
/// (Sasha, 2026-12-19: «открывать гугл / яндекс (дефолтная поисковая система из настроек) поиск
/// с запросом site:wink.ru название фильма 2026 original title»).
public enum WebSearchEngine: String, Sendable, CaseIterable, Identifiable {
  case google, yandex

  public var id: String { rawValue }

  public var name: String {
    switch self {
    case .google: "Google"
    case .yandex: "Яндекс"
    }
  }

  public func url(for query: String) -> URL? {
    var components: URLComponents?
    switch self {
    case .google:
      components = URLComponents(string: "https://www.google.com/search")
      components?.queryItems = [URLQueryItem(name: "q", value: query)]
    case .yandex:
      components = URLComponents(string: "https://yandex.ru/search/")
      components?.queryItems = [URLQueryItem(name: "text", value: query)]
    }
    return components?.url
  }
}

/// The worker's table of services, kept on the device so links and searches are there at once
/// (asked again once a day). Empty until the first answer: then nothing falls back to it.
public final class ServiceCatalog: @unchecked Sendable {
  public static let shared = ServiceCatalog()

  private static let defaultsKey = "metadata.serviceCatalog.v2"
  private static let defaultsDateKey = "metadata.serviceCatalog.v2.date"
  private static let ttl: TimeInterval = 60 * 60 * 24

  private let defaults: UserDefaults?
  private let lock = NSLock()
  private var list: [ServiceInfo] = []
  private var byKey: [String: ServiceInfo] = [:]
  private var loadedAt: Date?
  private var inFlight: Task<Void, Never>?
  private var regexes: [String: NSRegularExpression] = [:]

  /// Without `defaults` the table starts empty and is kept nowhere (tests).
  public init(defaults: UserDefaults? = .standard) {
    self.defaults = defaults
    if let defaults, let data = defaults.data(forKey: Self.defaultsKey),
       let stored = try? JSONDecoder().decode([ServiceInfo].self, from: data) {
      install(stored, at: defaults.object(forKey: Self.defaultsDateKey) as? Date)
    }
  }

  public var services: [ServiceInfo] { lock.withLock { list } }

  public func service(_ key: String) -> ServiceInfo? { lock.withLock { byKey[key] } }

  /// Sets the table (tests, and the worker's answer).
  public func install(_ services: [ServiceInfo], at date: Date? = Date()) {
    lock.withLock {
      list = services
      byKey = Dictionary(services.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
      loadedAt = date
    }
  }

  /// Asks the worker for the table when the kept one is older than a day.
  /// A second caller while one is asking waits for that answer.
  public func refresh(baseURL: URL?, force: Bool = false) async {
    guard let baseURL else { return }
    let task = lock.withLock { () -> Task<Void, Never>? in
      if let inFlight { return inFlight }
      if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < Self.ttl, !list.isEmpty { return nil }
      let started = Task { await self.load(baseURL: baseURL) }
      inFlight = started
      return started
    }
    await task?.value
  }

  private func load(baseURL: URL) async {
    defer { lock.withLock { inFlight = nil } }
    var request = URLRequest(url: baseURL.appending(path: "v1/services"))
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.timeoutInterval = 10
    // The table is kept here with its own day; a forced ask is for a row the kept one lacks.
    request.cachePolicy = .reloadIgnoringLocalCacheData
    guard let (data, response) = try? await URLSession.shared.resolvedData(for: request),
          (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) == true,
          let body = try? JSONDecoder().decode(Answer.self, from: data), !body.services.isEmpty else { return }
    install(body.services)
    if let defaults, let encoded = try? JSONEncoder().encode(body.services) {
      defaults.set(encoded, forKey: Self.defaultsKey)
      defaults.set(Date(), forKey: Self.defaultsDateKey)
    }
  }

  private struct Answer: Decodable {
    let services: [ServiceInfo]
  }

  // MARK: - Pages and searches

  /// The title's page on the service from its stored value; `series` picks the series' page.
  public func page(_ key: String, value raw: String, series: Bool = false) -> URL? {
    guard let service = service(key), let value = valid(key, raw),
          let template = (series ? service.pageSeries : nil) ?? service.page else { return nil }
    let tail = value.split(separator: "/").last.map(String.init) ?? value
    let text = template
      .replacingOccurrences(of: "{value}", with: value.addingPercentEncoding(withAllowedCharacters: Self.pathAllowed) ?? value)
      .replacingOccurrences(of: "{tail}", with: tail.addingPercentEncoding(withAllowedCharacters: Self.componentAllowed) ?? tail)
    return URL(string: text)
  }

  /// The title's saved pages as Lampac's modules take them, by module id: the module opens that
  /// page instead of looking the name up (Sasha 2026-12-23, a pasted kinogo.li page).
  public func lampacPages(_ ids: [String: String]) -> [String: URLQueryItem] {
    var pages: [String: URLQueryItem] = [:]
    for service in services {
      guard let lampac = service.lampac, let raw = ids[service.key], let value = valid(service.key, raw) else { continue }
      let item = URLQueryItem(name: lampac.param, value: lampac.value.replacingOccurrences(of: "{value}", with: value))
      for module in lampac.modules { pages[module] = item }
    }
    return pages
  }

  /// The service's own search for the title: the Russian name on Russia's services, else the
  /// original. Nil when the service has none.
  public func search(_ key: String, ru: String?, title: String?) -> URL? {
    guard let service = service(key), let template = service.search else { return nil }
    let russian = service.isWatch && (ru ?? "").range(of: "[а-яё]", options: [.regularExpression, .caseInsensitive]) != nil
    let text = ((russian ? ru : (title?.isEmpty == false ? title : ru)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, let encoded = text.addingPercentEncoding(withAllowedCharacters: Self.componentAllowed) else { return nil }
    return URL(string: template.replacingOccurrences(of: "{query}", with: encoded))
  }

  /// «site:wink.ru Метод Фрейда 2012 Freud's Method».
  public func siteQuery(_ key: String, ru: String?, title: String?, year: Int?) -> String? {
    guard let host = service(key)?.hosts.first else { return nil }
    var words: [String] = []
    for word in [ru, year.map(String.init), title] {
      let text = (word ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty, !words.contains(text) { words.append(text) }
    }
    return words.isEmpty ? nil : "site:\(host) " + words.joined(separator: " ")
  }

  /// Where to send the viewer for a service: the page from the stored id, else the service's
  /// own search, else the search engine with `site:`.
  public func link(_ key: String, value: String?, series: Bool, ru: String?, title: String?, year: Int?,
                   engine: WebSearchEngine) -> URL? {
    if let value, let page = page(key, value: value, series: series) { return page }
    if let search = search(key, ru: ru, title: title) { return search }
    return siteQuery(key, ru: ru, title: title, year: year).flatMap(engine.url(for:))
  }

  /// A service «Где смотреть» lists with no page of the title (Sasha 2026-12-25: «где ссылки нет …
  /// вести на гугл с названием сайта»): a service of the table by its own search or `site:`, any
  /// other by its name — «CDA The Boy's Word 2023».
  public func search(watchName: String, ru: String?, title: String?, year: Int?, engine: WebSearchEngine) -> URL? {
    if let known = service(watchName: watchName),
       let url = link(known.key, value: nil, series: false, ru: ru, title: title, year: year, engine: engine) {
      return url
    }
    guard let text = [title, ru].compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
      .first(where: { !$0.isEmpty }) else { return nil }
    return engine.url(for: ([watchName, text] + (year.map { [String($0)] } ?? [])).joined(separator: " "))
  }

  /// A pasted page → the service and the id to store, or nil. `only` keeps it to one service.
  public func parse(_ text: String, only: String? = nil) -> (source: String, value: String)? {
    if only == nil, let bare = bareID(text) { return bare }
    guard let (url, host) = Self.link(text) else { return nil }
    var target = url.path.isEmpty ? "/" : url.path
    if let query = url.query, !query.isEmpty { target += "?" + query }
    let candidates = only.map { key in service(key).map { [$0] } ?? [] } ?? services
    for service in candidates where Self.hostMatches(host, service.hosts) {
      for rule in service.paths {
        guard let regex = regex(rule.match, caseInsensitive: true),
              let match = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) else { continue }
        var value = rule.value
        for index in stride(from: match.numberOfRanges - 1, through: 1, by: -1) {
          let group = Range(match.range(at: index), in: target).map { String(target[$0]) } ?? ""
          value = value.replacingOccurrences(of: "$\(index)", with: group)
        }
        value = value.removingPercentEncoding ?? value
        if service.keepsCase != true, !Self.keepsCase.contains(service.key) { value = value.lowercased() }
        if let valid = valid(service.key, value) { return (service.key, valid) }
      }
    }
    return nil
  }

  /// Ids whose form says whose they are, pasted with no address (Sasha 2027-01-01: «Q4306671» was
  /// «не ссылка»). A plain number or a slug may be anyone's.
  private static let bareForms: [(source: String, form: String)] = [
    ("imdb", #"^tt\d{5,10}$"#), ("wikidata", #"^Q\d+$"#), ("tmdb", #"^(movie|tv)/\d+$"#),
    ("yandex", #"^(ruw|enw|kin)\d{3,12}$"#), ("apple", #"^umc\.cmc\.[a-z0-9]+$"#),
  ]

  private func bareID(_ text: String) -> (source: String, value: String)? {
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let source = Self.bareForms.first(where: {
      typed.range(of: $0.form, options: [.regularExpression, .caseInsensitive]) != nil
    })?.source, service(source) != nil else { return nil }
    return valid(source, source == "wikidata" ? typed.uppercased() : typed.lowercased()).map { (source, $0) }
  }

  /// A Wikipedia article's address, in any language and on the mobile site. A title keeps the
  /// article's Wikidata item, which the worker tells (`wikidataItem`).
  public static func wikipediaPage(_ text: String) -> URL? {
    guard let url = address(unwrapped(text)), let host = url.host?.lowercased(),
          host.hasSuffix(".wikipedia.org"), host != "www.wikipedia.org" else { return nil }
    return url
  }

  /// The Wikidata item of a Wikipedia article. Nil: the page has none, or it is a list of
  /// namesakes. Throws when nobody answered.
  public static func wikidataItem(ofWikipedia page: URL, baseURL: URL) async throws -> String? {
    var components = URLComponents(url: baseURL.appending(path: "v1/wikidata"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "page", value: page.absoluteString)]
    guard let url = components?.url else { return nil }
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    let (data, response) = try await URLSession.shared.resolvedData(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    if status == 404 || status == 400 { return nil }
    guard status == 200 else { throw URLError(.badServerResponse) }
    return try JSONDecoder().decode([String: String].self, from: data)["wikidata"]
  }

  /// Why a pasted text is no title's page, to say so at once (Sasha 2026-12-23: a pasted link
  /// vanished on save without a word).
  public enum LinkProblem: Hashable, Sendable {
    case notALink
    /// No service of ours lives on this host.
    case unknownSite(String)
    /// The service is known, the address is not a title's page there.
    case notATitle(ServiceInfo)
  }

  public func problem(_ text: String) -> LinkProblem {
    guard let (_, host) = Self.link(text) else { return .notALink }
    if let service = services.first(where: { Self.hostMatches(host, $0.hosts) }) { return .notATitle(service) }
    return .unknownSite(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
  }

  /// A typed or pasted address (with or without https://) and its host, «m.» dropped.
  private static func link(_ text: String) -> (url: URL, host: String)? {
    guard let url = address(unwrapped(text)), var host = url.host?.lowercased() else { return nil }
    if host.hasPrefix("m.") { host.removeFirst(2) }
    return (url, host)
  }

  private static func address(_ text: String) -> URL? {
    var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !raw.lowercased().hasPrefix("http"), raw.range(of: #"^[a-z0-9.-]+\.[a-z]{2,}/"#, options: [.regularExpression, .caseInsensitive]) != nil {
      raw = "https://" + raw
    }
    guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
    return url
  }

  /// A link copied from Google's results (`google.com/url?q=<page>&…`, `url=` in some) → the page
  /// it leads to (Sasha 2026-12-30); a card opened in Yandex's search → that card's own page. Any
  /// other text comes back as it is.
  public static func unwrapped(_ text: String) -> String {
    if let object = yandexEntity(text) { return "https://ya.ru/video/movies/entity?onto_id=\(object)" }
    guard let url = address(text), url.path == "/url", let host = url.host?.lowercased(),
          host.range(of: #"^(www\.|m\.)?google\.(com?\.)?[a-z]{2,3}$"#, options: .regularExpression) != nil,
          let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return text }
    return items.first { ($0.name == "q" || $0.name == "url") && $0.value.flatMap(address) != nil }?.value ?? text
  }

  /// The object of a card opened in Yandex's search, `yandex.ru/search/?text=…&ento=0oCglydXc…`
  /// (Sasha 2027-01-01): «0o» and base64 of a protobuf whose first field is the object's id
  /// (`ruw385283`). Nil for any other link.
  static func yandexEntity(_ text: String) -> String? {
    guard let url = address(text), url.path.hasPrefix("/search"), let host = url.host?.lowercased(),
          host.range(of: #"^(www\.|m\.)?(ya\.ru|yandex\.[a-z]{2,3})$"#, options: .regularExpression) != nil,
          let ento = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "ento" })?.value,
          ento.hasPrefix("0o") else { return nil }
    var base64 = ento.dropFirst(2).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
      .trimmingCharacters(in: CharacterSet(charactersIn: "="))
    base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
    guard let data = Data(base64Encoded: base64) else { return nil }
    let bytes = [UInt8](data)
    guard bytes.count > 2, bytes[0] == 0x0A, bytes.count >= 2 + Int(bytes[1]),
          let object = String(bytes: bytes[2..<(2 + Int(bytes[1]))], encoding: .utf8),
          object.range(of: #"^(ruw|enw|kin)\d{3,12}$"#, options: .regularExpression) != nil else { return nil }
    return object
  }

  /// A search field's text that names one title and is no name to look for: a page's address, on
  /// its own or with the words apps share around it («Матрица https://…»), or IMDb's `tt0133093`.
  /// The worker reads which title it is (`/v1/search`, piratic-watch src/reference.js).
  public static func namesOneTitle(_ text: String) -> Bool {
    let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return typed.range(of: #"https?://\S|^tt\d{5,10}$|^[a-z0-9.-]+\.[a-z]{2,}/\S*$"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// Кинопаб's id in its page's address, on any of its mirrors: `/item/view/56`.
  public static func kinopubID(inLink text: String) -> Int? {
    guard let range = text.range(of: #"https?://[^/\s]+/item/view/\d{1,9}"#, options: [.regularExpression, .caseInsensitive]),
          let id = text[range].split(separator: "/").last.flatMap({ Int($0) }), id > 0 else { return nil }
    return id
  }

  /// The service «Где смотреть» lists under this name («Иви», «PREMIER», «Кинопоиск»).
  public func service(watchName: String) -> ServiceInfo? {
    let wanted = Self.nameKey(watchName)
    guard !wanted.isEmpty else { return nil }
    return services.first { $0.isWatch && (Self.nameKey($0.watchName ?? $0.name) == wanted || Self.nameKey($0.name) == wanted) }
  }

  /// A value the service's own pattern takes (any short value for a service with none).
  public func valid(_ key: String, _ raw: String) -> String? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, text.count <= 160 else { return nil }
    guard let pattern = service(key)?.value else {
      return text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil ? text : nil
    }
    guard let regex = regex(pattern, caseInsensitive: false) else { return text }
    return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil ? text : nil
  }

  // MARK: - Plumbing

  private static let keepsCase: Set<String> = ["imdb", "tmdb", "wikidata", "crunchyroll", "netflix", "primevideo", "notify", "nautiljon"]

  private static let componentAllowed: CharacterSet = {
    var set = CharacterSet.alphanumerics
    set.insert(charactersIn: "-._~")
    return set
  }()

  private static let pathAllowed: CharacterSet = {
    var set = componentAllowed
    set.insert(charactersIn: "/:,")
    return set
  }()

  private static func hostMatches(_ host: String, _ hosts: [String]) -> Bool {
    hosts.contains { known in
      // «kinogo.*»: the site's mirror in any zone.
      guard known.hasSuffix(".*") else { return host == known || host.hasSuffix("." + known) }
      return host.split(separator: ".").dropLast().last.map(String.init) == String(known.dropLast(2))
    }
  }

  /// «Иви» → «иви», «Apple TV+» → «appletv+»: names compared as /v1/watch compares them.
  public static func nameKey(_ name: String) -> String {
    name.lowercased().replacingOccurrences(of: "ё", with: "е")
      .filter { $0.isLetter || $0.isNumber || $0 == "+" }
  }

  private func regex(_ pattern: String, caseInsensitive: Bool) -> NSRegularExpression? {
    let key = (caseInsensitive ? "i:" : "s:") + pattern
    if let cached = lock.withLock({ regexes[key] }) { return cached }
    guard let compiled = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else {
      return nil
    }
    lock.withLock { regexes[key] = compiled }
    return compiled
  }
}

extension ExternalRating.Kind {
  /// The service (its `title_key` source) whose score this is: its page comes from the title's
  /// id there when the score came with none.
  public var serviceKey: String? {
    switch self {
    case .trakt: "trakt_slug"
    case .rottenTomatoes, .rottenTomatoesAudience: "rottentomatoes"
    case .metacritic, .metacriticUser: "metacritic"
    case .letterboxd: "letterboxd"
    case .myAnimeList: "mal"
    case .shikimori: "shikimori"
    case .douban: "douban"
    case .myShows: "myshows"
    case .must: "must"
    case .yandex: "yandex"
    case .soap4me: "soap4me"
    case .ivi: "ivi"
    case .okko: "okko"
    case .kion: "kion"
    case .wink: "wink"
    case .amediateka: "amediateka"
    case .kinopoiskCritics, .kinopoiskCriticsRussia: "kinopoisk"
    case .aniList: "anilist"
    case .aniDB: "anidb"
    case .crunchyroll: "crunchyroll"
    case .aniLibria: "anilibria"
    case .yummyAnime: "yummyanime"
    case .simkl: "simkl"
    case .wetrakr: "wetrakr"
    case .kinoMail: "kinomail"
    case .filmRu: "filmru"
    default: nil
    }
  }
}

/// A page one of the page's sources points at, read as the service and id it would be: Title
/// IDs › «Найдено», for a person to confirm or reject (Sasha 2026-12-19: «в попапе
/// идентификаторов крутить лоадер с поиском… и там я смог бы выбирать… верно ли сматчило»).
public struct TitleIDCandidate: Hashable, Sendable, Identifiable {
  public enum Origin: String, Hashable, Sendable {
    /// A score's page (the rating routes: Rotten Tomatoes from MDBList, Wink…).
    case rating
    /// A «Где смотреть» link (JustWatch, poiskkino, Wikidata, a stored key).
    case watch
    /// Trakt's page of the title.
    case trakt
    /// The site's own search by the title's name and year, asked by the worker now
    /// (`POST /admin/kinopub/{id}/find`): Must, HDRezka, Rutube, VK Видео.
    case search
    /// A site asked by an id of the title, where the title holds another value for it.
    case lookup
  }

  public let source: String
  public let value: String
  public let origin: Origin
  /// Who listed it: the score's or the service's name.
  public let via: String
  public let url: URL
  /// What the search told of the page; nil for a page the title's own sources point at.
  public let facts: TitleIDFacts?

  public var id: String { "\(source):\(value)" }

  public init(source: String, value: String, origin: Origin, via: String, url: URL, facts: TitleIDFacts? = nil) {
    self.source = source
    self.value = value
    self.origin = origin
    self.via = via
    self.url = url
    self.facts = facts
  }
}
