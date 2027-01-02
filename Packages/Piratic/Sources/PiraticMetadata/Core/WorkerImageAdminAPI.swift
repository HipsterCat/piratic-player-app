import Foundation
import PiraticLogging
import Synchronization

public enum WorkerImageAdminKind: String, Sendable, CaseIterable {
  case logo
  /// Textless wide frame (`iso_639_1 == null`).
  case backdrop
  /// Language-tagged TMDB backdrop (`images.backdrops` with `iso_639_1`).
  case cover
  case poster
}

public struct WorkerImageAdminCandidate: Sendable, Codable, Identifiable, Hashable {
  public let url: String
  /// TMDB iso bucket from the worker (`ru`, `en`, `de`, …).
  public let lang: String?
  public let from: String?
  public let width: Int?
  public let height: Int?
  public let vote: Double?
  public let pick: Bool?
  /// Where the file comes from (`tmdb`, `fanart`, `tvdb`, `tvoe`, `kinopoisk`,
  /// `wikidata`, `upload`, `admin`). Sent when the catalog was asked with sources.
  public let source: String?
  /// A small copy for the grid, when the source has one.
  public let preview: String?
  /// Likes / score for sources without TMDB's average vote.
  public let votes: Double?

  public var id: String { url }

  public init(url: String, lang: String?, from: String?, width: Int?, height: Int?,
              vote: Double?, pick: Bool?, source: String? = nil, preview: String? = nil,
              votes: Double? = nil) {
    self.url = url
    self.lang = lang
    self.from = from
    self.width = width
    self.height = height
    self.vote = vote
    self.pick = pick
    self.source = source
    self.preview = preview
    self.votes = votes
  }

  public var sizeLabel: String {
    guard let width, let height else { return "—" }
    return "\(width)×\(height)"
  }
}

public struct WorkerImageAdminStoredAsset: Sendable, Codable, Identifiable, Hashable {
  public let url: String
  public let lang: String?
  public let pinned: Bool?
  public let width: Int?
  public let height: Int?

  public var id: String { url }
}

/// What the worker sends a card now (`served` of the images answer).
public struct WorkerImageAdminServedAsset: Sendable, Codable, Hashable {
  public let url: String
  public let source: String?
  public let lang: String?
  public let pinned: Bool?

  public init(url: String, source: String?, lang: String?, pinned: Bool?) {
    self.url = url
    self.source = source
    self.lang = lang
    self.pinned = pinned
  }
}

/// One image source of a catalog asked with sources: how many files it gave and why
/// it gave none (`no_key`, `bad_key`, `no_id`, `failed`).
public struct WorkerImageSourceStatus: Sendable, Codable, Hashable, Identifiable {
  public let id: String
  public let count: Int
  public let status: String

  public init(id: String, count: Int, status: String) {
    self.id = id
    self.count = count
    self.status = status
  }

  /// A key the admin can add (`POST /admin/keys`) would bring this source in.
  public var needsKey: Bool { status == "no_key" || status == "bad_key" }
}

public struct WorkerImageAdminCatalog: Sendable, Codable {
  public let ok: Bool
  public let id: String
  public let kind: String
  public let tmdb: String?
  public let ru: [WorkerImageAdminCandidate]
  public let en: [WorkerImageAdminCandidate]
  public let und: [WorkerImageAdminCandidate]
  public let stored: [WorkerImageAdminStoredAsset]?
  /// TMDB files bucketed by other iso codes (`de`, `fr`, …) — not ru / en / und.
  public let extra: [String: [WorkerImageAdminCandidate]]
  /// Every source asked, in the worker's order; empty from a worker without sources.
  public let sources: [WorkerImageSourceStatus]
  /// Files an admin filed under another language (`POST …/language`): their bucket is the
  /// correction, not what the source said.
  public let overridden: Set<String>
  /// The poster / cover a card in the asked language is sent now, by the image route's
  /// own chain (kino.pub's file included); nil from an older worker.
  public let served: WorkerImageAdminServedAsset?
  /// The title's original language (`pl`), so a picture can be filed under it and leave the
  /// ru / en ladder; nil from an older worker or a title TMDB does not know.
  public let originalLanguage: String?
  /// When the title's pictures last changed in the worker (ms; the `w{ms}` edit token every
  /// device puts on its addresses); nil when never, or from an older worker.
  public let editedAt: Int64?
  /// What cards in each of Russian and English get now (`served_langs`); empty from an
  /// older worker.
  public let servedByLanguage: [String: WorkerImageAdminServedAsset]

  public init(
    ok: Bool,
    id: String,
    kind: String,
    tmdb: String?,
    ru: [WorkerImageAdminCandidate],
    en: [WorkerImageAdminCandidate],
    und: [WorkerImageAdminCandidate],
    stored: [WorkerImageAdminStoredAsset]?,
    extra: [String: [WorkerImageAdminCandidate]] = [:],
    sources: [WorkerImageSourceStatus] = [],
    overridden: Set<String> = [],
    served: WorkerImageAdminServedAsset? = nil,
    originalLanguage: String? = nil,
    editedAt: Int64? = nil,
    servedByLanguage: [String: WorkerImageAdminServedAsset] = [:]
  ) {
    self.ok = ok
    self.id = id
    self.kind = kind
    self.tmdb = tmdb
    self.ru = ru
    self.en = en
    self.und = und
    self.stored = stored
    self.extra = extra
    self.sources = sources
    self.overridden = overridden
    self.served = served
    self.originalLanguage = originalLanguage
    self.editedAt = editedAt
    self.servedByLanguage = servedByLanguage
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: WorkerImageAdminJSONKey.self)
    ok = try container.decode(Bool.self, forKey: WorkerImageAdminJSONKey("ok"))
    if let idString = try? container.decode(String.self, forKey: WorkerImageAdminJSONKey("id")) {
      id = idString
    } else {
      id = String(try container.decode(Int.self, forKey: WorkerImageAdminJSONKey("id")))
    }
    kind = try container.decode(String.self, forKey: WorkerImageAdminJSONKey("kind"))
    tmdb = try container.decodeIfPresent(String.self, forKey: WorkerImageAdminJSONKey("tmdb"))
    ru = try container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: WorkerImageAdminJSONKey("ru")) ?? []
    en = try container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: WorkerImageAdminJSONKey("en")) ?? []
    und = try container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: WorkerImageAdminJSONKey("und")) ?? []
    stored = try container.decodeIfPresent([WorkerImageAdminStoredAsset].self, forKey: WorkerImageAdminJSONKey("stored"))
    sources = (try? container.decodeIfPresent([WorkerImageSourceStatus].self,
                                               forKey: WorkerImageAdminJSONKey("sources"))) ?? []
    overridden = Set((try? container.decodeIfPresent([String].self,
                                                     forKey: WorkerImageAdminJSONKey("overridden"))) ?? [])
    served = try? container.decodeIfPresent(WorkerImageAdminServedAsset.self,
                                            forKey: WorkerImageAdminJSONKey("served"))
    originalLanguage = (try? container.decodeIfPresent(String.self, forKey: WorkerImageAdminJSONKey("original_language")))
      .flatMap { $0.range(of: #"^[a-z]{2,3}$"#, options: .regularExpression) == nil ? nil : $0 }
    editedAt = try? container.decodeIfPresent(Int64.self, forKey: WorkerImageAdminJSONKey("edited_at"))
    let known = Set(["ok", "id", "kind", "tmdb", "ru", "en", "und", "stored", "sources", "overridden", "served",
                     "original_language", "edited_at", "served_langs"])
    servedByLanguage = (try? container.decodeIfPresent([String: WorkerImageAdminServedAsset].self,
                                                       forKey: WorkerImageAdminJSONKey("served_langs"))) ?? [:]
    var extras: [String: [WorkerImageAdminCandidate]] = [:]
    for key in container.allKeys where !known.contains(key.stringValue) {
      if let files = try? container.decodeIfPresent([WorkerImageAdminCandidate].self, forKey: key) {
        extras[key.stringValue] = files
      }
    }
    extra = extras
  }

  public func bucket(_ tag: WorkerArtworkLanguageTag) -> [WorkerImageAdminCandidate] {
    switch tag {
    case .ru: return ru
    case .en: return en
    case .und: return und
    }
  }

  /// Extra TMDB language buckets sorted for stable UI (`de`, `fr`, …).
  public var extraLanguageSections: [(code: String, files: [WorkerImageAdminCandidate])] {
    extra.keys.sorted().map { ($0, extra[$0] ?? []) }
  }
}

private struct WorkerImageAdminJSONKey: CodingKey {
  var stringValue: String
  var intValue: Int?

  init(_ string: String) { stringValue = string }
  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) {
    self.intValue = intValue
    stringValue = "\(intValue)"
  }
}

/// A title's external ids as the worker stores them (`GET /v1/title/by/kinopub/{id}`).
public struct WorkerTitleIDs: Sendable, Equatable {
  public struct Entry: Sendable, Equatable {
    public let value: String
    /// `manual` when an admin pinned it; otherwise how the worker found it (`fribb`, `wikidata`,
    /// `justwatch`, `poiskkino`, `tmdb`, `kp`, `title`…).
    public let method: String?
    /// Below 1: found by name alone, worth a look (Sasha 2026-12-19: «главное не ошибиться»).
    public let confidence: Double?

    public init(value: String, method: String?, confidence: Double? = nil) {
      self.value = value
      self.method = method
      self.confidence = confidence
    }
  }

  /// imdb, tmdb (`tv/123` / `movie/123`), kinopoisk, myshows, … keyed by namespace.
  public let ids: [String: Entry]
  /// `show` / `movie`, when known.
  public let kind: String?
  /// Keys rejected for this title (`source:value`): no match brings them back.
  public var rejected: Set<String> = []
  /// Every other value the title holds (`source:value`): a service may list a title twice, `ids`
  /// has one of them.
  public var also: Set<String> = []

  public init(ids: [String: Entry], kind: String?, rejected: Set<String> = [], also: Set<String> = []) {
    self.ids = ids
    self.kind = kind
    self.rejected = rejected
    self.also = also
  }
}

/// An id the worker found on a site just now (`POST /admin/kinopub/{id}/find`).
public struct WorkerFoundID: Sendable, Hashable {
  public let source: String
  public let value: String
  public let url: URL?
  /// Found by the site's own search by name and year: a person confirms it. Otherwise the site
  /// was asked by an id of the title.
  public let byName: Bool
  /// Whose answer it was: `wikidata`, `imdb`, `simkl`, `must`, `hdrezka`…
  public let via: String
  /// The worker filed it under the title already.
  public let saved: Bool
  /// What the search told of it; nil when the site gave nothing but the id.
  public let facts: TitleIDFacts?

  public init(source: String, value: String, url: URL?, byName: Bool, via: String, saved: Bool, facts: TitleIDFacts? = nil) {
    self.source = source
    self.value = value
    self.url = url
    self.byName = byName
    self.via = via
    self.saved = saved
    self.facts = facts
  }

  /// The answer of `/find`. Exported for tests.
  static func list(_ data: Data) throws -> [WorkerFoundID] {
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    let title = object["title"] as? [String: Any] ?? [:]
    return (object["found"] as? [[String: Any]] ?? []).compactMap { row in
      guard let source = row["source"] as? String, !source.isEmpty else { return nil }
      let value: String
      switch row["value"] {
      case let string as String where !string.isEmpty: value = string
      case let number as NSNumber: value = number.stringValue
      default: return nil
      }
      return WorkerFoundID(source: source, value: value, url: (row["url"] as? String).flatMap(URL.init(string:)),
                           byName: row["by"] as? String == "name", via: row["via"] as? String ?? "",
                           saved: row["saved"] as? Bool ?? false, facts: TitleIDFacts(row: row, title: title))
    }
  }
}

/// A title's name, tagline and description (`POST /admin/kinopub/{id}/details`): what the
/// sources say, untouched, and what an admin wrote over them, by language (`ru`, `en`).
public struct WorkerTitleDetails: Sendable, Equatable, Decodable {
  public let sources: [String: CatalogTitle.Texts]
  public let edits: [String: CatalogTitle.Texts]

  enum CodingKeys: String, CodingKey { case sources, edits }

  public init(sources: [String: CatalogTitle.Texts], edits: [String: CatalogTitle.Texts]) {
    self.sources = sources
    self.edits = edits
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    sources = try c.decodeIfPresent([String: CatalogTitle.Texts].self, forKey: .sources) ?? [:]
    edits = try c.decodeIfPresent([String: CatalogTitle.Texts].self, forKey: .edits) ?? [:]
  }
}

public struct WorkerImageAdminActionResponse: Sendable, Codable {
  public let ok: Bool?
  public let id: String?
  public let kind: String?
  public let art_rev: Int?
  public let count: Int?
  public let picked: [String: String]?
  public let error: String?
  public let hint: String?
  /// `upload`: where the worker now serves the file.
  public let url: String?
  /// `keys`: the sources that have a key now.
  public let configured: [String]?
  /// `language`: the files of the save that were left as they were.
  public let failed: [String]?
}

/// POST routes on the TMDB proxy (`/admin/…`). Without a valid `Authorization: Bearer`
/// token the worker answers 404 as if the route did not exist.
public struct WorkerImageAdminClient: Sendable {
  public let baseURL: URL
  /// Other names of the same worker (`WorkerFallbackBaseURLs` in Info.plist), tried in order
  /// when a network won't let us reach `baseURL` at all. Dubai Mall's public Wi‑Fi cut the
  /// TLS handshake to api.piratic.app (Sasha 2026-12-14) while the rest of the app lived
  /// on caches and img.piratic.app, so only this sheet showed it.
  public let fallbackBaseURLs: [URL]
  private let token: String
  private let session: URLSession

  public init(baseURL: URL, token: String, fallbackBaseURLs: [URL] = [], session: URLSession = .shared) {
    self.baseURL = baseURL
    self.token = token
    self.fallbackBaseURLs = fallbackBaseURLs.filter { $0.host != baseURL.host }
    self.session = session
  }

  /// The host that answered last on a network where `baseURL` didn't, kept for the launch
  /// so every later call goes straight there instead of waiting on the blocked one again.
  private static let reachableBase = Mutex<URL?>(nil)

  /// Forgets the remembered host (tests start from the main name).
  static func resetReachableBase() { reachableBase.withLock { $0 = nil } }

  /// True when the error says the host could not be reached at all (blocked name, cut
  /// TLS handshake, no route), not that the worker answered something wrong. Only then
  /// is another name of the same worker worth a try.
  public static func isHostUnreachable(_ error: Error) -> Bool {
    guard let error = error as? URLError else { return false }
    switch error.code {
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
         .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .clientCertificateRejected,
         .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
      // Each of these fails before the request is sent, so a write is never sent twice.
      // A timeout or a dropped connection may come after the worker got it: no retry.
      return true
    default:
      return false
    }
  }

  /// Sends the request built for each worker name in turn until one is reachable.
  ///
  /// The failed call on Dubai Mall Wi‑Fi never reached the worker, while the same sheet
  /// loaded a few minutes before and after (worker logs, all over HTTP/3) and Safari got
  /// through on HTTP/2. So after a failed handshake every name is tried again on a fresh
  /// session that holds no QUIC connection or learnt HTTP/3 route: it starts on TCP.
  private func send(_ build: (URL) throws -> URLRequest) async throws -> (Data, URLResponse) {
    let sticky = Self.reachableBase.withLock { $0 }
    var bases = [baseURL] + fallbackBaseURLs
    if let sticky, let index = bases.firstIndex(of: sticky) { bases.insert(bases.remove(at: index), at: 0) }
    var lastError: Error
    do {
      return try await attempt(build(bases[0]), on: session, base: bases[0], sticky: sticky)
    } catch let error where Self.isHostUnreachable(error) {
      lastError = error
    }
    // A new session object: its connections and HTTP/3 knowledge start empty.
    let fresh = URLSession(configuration: session.configuration)
    defer { fresh.finishTasksAndInvalidate() }
    for base in bases {
      do {
        return try await attempt(build(base), on: fresh, base: base, sticky: sticky)
      } catch let error where Self.isHostUnreachable(error) {
        lastError = error
      }
    }
    throw lastError
  }

  private func attempt(_ request: URLRequest, on session: URLSession, base: URL, sticky: URL?) async throws
    -> (Data, URLResponse) {
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    let result = try await session.resolvedData(for: request)
    if base != sticky { Self.reachableBase.withLock { $0 = base == baseURL ? nil : base } }
    return result
  }

  public var isConfigured: Bool {
    !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public func forget(kinopubID: Int, kind: WorkerImageAdminKind) async throws -> WorkerImageAdminActionResponse {
    try await post(
      path: "admin/kinopub/\(kinopubID)/forget",
      query: [URLQueryItem(name: "kind", value: kind.rawValue)]
    )
  }

  public func refresh(
    kinopubID: Int,
    kind: WorkerImageAdminKind,
    imdb: String?,
    kinopoisk: Int?
  ) async throws -> WorkerImageAdminActionResponse {
    var query = [URLQueryItem(name: "kind", value: kind.rawValue)]
    if let imdb, !imdb.isEmpty { query.append(URLQueryItem(name: "imdb", value: imdb)) }
    if let kinopoisk, kinopoisk > 0 {
      query.append(URLQueryItem(name: "kinopoisk", value: String(kinopoisk)))
    }
    return try await post(path: "admin/kinopub/\(kinopubID)/refresh", query: query)
  }

  /// `sources`: also fanart.tv, TheTVDB, tvoe, Kinopoisk, Wikidata and uploads, each
  /// file with its `source`; a title TMDB does not know then still answers.
  public func catalog(
    kinopubID: Int,
    kind: WorkerImageAdminKind,
    imdb: String?,
    sources: Bool = false,
    language: WorkerArtworkLanguageTag? = nil
  ) async throws -> WorkerImageAdminCatalog {
    var query = [URLQueryItem(name: "kind", value: kind.rawValue)]
    if let imdb, !imdb.isEmpty { query.append(URLQueryItem(name: "imdb", value: imdb)) }
    if sources { query.append(URLQueryItem(name: "sources", value: "1")) }
    // The language a card asks in: the worker answers `served` for it.
    if let language, language != .und { query.append(URLQueryItem(name: "lang", value: language.rawValue)) }
    let data = try await postData(path: "admin/kinopub/\(kinopubID)/images", query: query)
    return try JSONDecoder().decode(WorkerImageAdminCatalog.self, from: data)
  }

  public func pickLogo(kinopubID: Int, url: String, language: WorkerArtworkLanguageTag?) async throws
    -> WorkerImageAdminActionResponse {
    try await pick(kinopubID: kinopubID, kind: .logo, url: url, language: language)
  }

  public func pickBackdrop(kinopubID: Int, url: String) async throws -> WorkerImageAdminActionResponse {
    try await pick(kinopubID: kinopubID, kind: .backdrop, url: url, language: nil)
  }

  public func pickCover(kinopubID: Int, url: String, language: WorkerArtworkLanguageTag?) async throws
    -> WorkerImageAdminActionResponse {
    try await pick(kinopubID: kinopubID, kind: .cover, url: url, language: language)
  }

  /// Pins `url` for one kind. A logo, poster or cover replaces every file of its
  /// language (`nil` / `.und` = textless), a backdrop all backdrops; the worker also
  /// writes the pin to D1 `c2_image`. Cover pins live in `artwork.cover`; automatic
  /// covers still read language-tagged rows from `artwork.backdrop`. Any https URL
  /// is accepted. `width` / `height` are stored with the pin when known.
  public func pick(kinopubID: Int,
                   kind: WorkerImageAdminKind,
                   url: String,
                   language: WorkerArtworkLanguageTag?,
                   width: Int? = nil,
                   height: Int? = nil) async throws -> WorkerImageAdminActionResponse {
    var body: [String: Any] = [kind.rawValue: url]
    if let language, language != .und { body["\(kind.rawValue)_lang"] = language.rawValue }
    if let width, width > 0 { body["\(kind.rawValue)_width"] = width }
    if let height, height > 0 { body["\(kind.rawValue)_height"] = height }
    let data = try JSONSerialization.data(withJSONObject: body)
    return try await post(path: "admin/kinopub/\(kinopubID)/pick", body: data)
  }

  /// What language a picture really is in, whatever its source said (Kinopoisk's English
  /// one-sheet filed as Russian). The worker's ladders and the picker then read it so.
  public enum LanguageCorrection: Sendable, Equatable {
    case language(String)
    /// No lettering at all.
    case textless
    /// Forget the correction: the source's own tag counts again.
    case source

    var wireValue: String {
      switch self {
      case .language(let code): code
      case .textless: "none"
      case .source: "auto"
      }
    }
  }

  /// `POST /admin/kinopub/{id}/language`: files `urls` under `correction` for this title, in one
  /// save. A pin of such a file for another language is dropped.
  public func setLanguage(kinopubID: Int, urls: [String], correction: LanguageCorrection) async throws
    -> WorkerImageAdminActionResponse {
    let data = try JSONSerialization.data(withJSONObject: ["urls": urls, "lang": correction.wireValue])
    return try await post(path: "admin/kinopub/\(kinopubID)/language", body: data)
  }

  /// `POST /admin/kinopub/{id}/upload`: stores the bytes in the worker (KV) and pins
  /// them like `pick`. PNG, JPEG or WebP, up to 20 MB.
  public func upload(kinopubID: Int,
                     kind: WorkerImageAdminKind,
                     data: Data,
                     contentType: String,
                     language: WorkerArtworkLanguageTag?,
                     width: Int?,
                     height: Int?) async throws -> WorkerImageAdminActionResponse {
    var query = [URLQueryItem(name: "kind", value: kind.rawValue)]
    if let language, language != .und { query.append(URLQueryItem(name: "lang", value: language.rawValue)) }
    if let width, width > 0 { query.append(URLQueryItem(name: "width", value: String(width))) }
    if let height, height > 0 { query.append(URLQueryItem(name: "height", value: String(height))) }
    let response = try await postData(path: "admin/kinopub/\(kinopubID)/upload", query: query,
                                      body: data, contentType: contentType)
    return try JSONDecoder().decode(WorkerImageAdminActionResponse.self, from: response)
  }

  /// `POST /admin/keys`: saves source API keys in the worker. A `nil` key is left as
  /// it is, an empty one removed. Answers which sources have a key.
  public func saveSourceKeys(_ keys: [String: String]) async throws -> [String] {
    let data = try JSONSerialization.data(withJSONObject: keys)
    return try await post(path: "admin/keys", body: data).configured ?? []
  }

  /// What the worker stores for the title now. A public read, no token needed.
  public func titleIDs(kinopubID: Int) async throws -> WorkerTitleIDs {
    let (data, response) = try await send { base in
      var request = URLRequest(url: base.appendingPathComponent("v1/title/by/kinopub/\(kinopubID)"))
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      return request
    }
    guard let http = response as? HTTPURLResponse else { throw WorkerImageAdminError.transport }
    guard (200...299).contains(http.statusCode) else { throw WorkerImageAdminError.http(http.statusCode) }
    let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    var entries: [String: WorkerTitleIDs.Entry] = [:]
    for (namespace, raw) in object["ids"] as? [String: Any] ?? [:] {
      guard let fields = raw as? [String: Any] else { continue }
      let value: String
      switch fields["value"] {
      case let string as String: value = string
      case let number as NSNumber: value = number.stringValue
      default: continue
      }
      entries[namespace] = .init(value: value, method: fields["method"] as? String)
    }
    // A TMDB-only title's document names its stand-in (negative) here: no Кинопаб card.
    if let card = entries["kinopub"], Int(card.value) ?? 0 <= 0 { entries["kinopub"] = nil }
    // Our own title (`/v1/title`, D1 title_key) holds the ids the KV card never had:
    // TheTVDB, Wikidata, MAL, TVmaze, Wink… They fill the namespaces the card lacks, with how
    // each was found.
    let catalog = await catalogTitleKeys(kinopubID: kinopubID)
    for (namespace, entry) in catalog.keys where entries[namespace] == nil {
      entries[namespace] = entry
    }
    return WorkerTitleIDs(ids: entries, kind: object["kind"] as? String, rejected: catalog.rejected, also: catalog.held)
  }

  /// `GET /v1/title?kinopub=`: every key the worker's title holds with how it was found (`keys`,
  /// a manual one first of its source), and the keys rejected for it. Empty on any failure.
  public func catalogTitleKeys(kinopubID: Int) async
    -> (keys: [String: WorkerTitleIDs.Entry], rejected: Set<String>, held: Set<String>) {
    guard let first = await catalogTitle(kinopubID: kinopubID) else { return ([:], [], []) }
    var keys: [String: WorkerTitleIDs.Entry] = [:]
    var held = Set<String>()
    func text(_ raw: Any?) -> String? {
      switch raw {
      case let string as String where !string.isEmpty: string
      case let number as NSNumber: number.stringValue
      default: nil
      }
    }
    for row in first["keys"] as? [[String: Any]] ?? [] {
      guard let source = row["source"] as? String, source != "kinopub", let value = text(row["value"]) else { continue }
      let method = row["method"] as? String
      held.insert("\(source):\(value)")
      if keys[source] == nil || (method == "manual" && keys[source]?.method != "manual") {
        keys[source] = .init(value: value, method: method, confidence: (row["confidence"] as? NSNumber)?.doubleValue)
      }
    }
    // An older worker answers `ids` only.
    for (source, raw) in first["ids"] as? [String: Any] ?? [:] where source != "kinopub" && keys[source] == nil {
      if let value = text(raw) { keys[source] = .init(value: value, method: nil) }
    }
    var rejected = Set<String>()
    for row in first["rejected"] as? [[String: Any]] ?? [] {
      if let source = row["source"] as? String, let value = text(row["value"]) { rejected.insert("\(source):\(value)") }
    }
    return (keys, rejected, held)
  }

  /// `GET /v1/title?kinopub=`: every id the worker's title table holds for the title, by
  /// source (kino.pub's own left out). Empty on any failure.
  public func catalogTitleIDs(kinopubID: Int) async -> [String: String] {
    guard let first = await catalogTitle(kinopubID: kinopubID), let ids = first["ids"] as? [String: Any] else { return [:] }
    var result: [String: String] = [:]
    for (source, raw) in ids where source != "kinopub" {
      switch raw {
      case let string as String where !string.isEmpty: result[source] = string
      case let number as NSNumber: result[source] = number.stringValue
      default: continue
      }
    }
    return result
  }

  /// What the worker's own title table holds for the title, for the editor's «Information».
  /// Nil when the worker does not know it, or on any failure.
  public func titleReport(kinopubID: Int) async -> WorkerTitleReport? {
    await catalogTitle(kinopubID: kinopubID).map(WorkerTitleReport.init(json:))
  }

  /// The first result of `GET /v1/title?kinopub=`, as JSON. Nil on any failure.
  private func catalogTitle(kinopubID: Int) async -> [String: Any]? {
    let sent = try? await send { base in
      var components = URLComponents(url: base.appendingPathComponent("v1/title"), resolvingAgainstBaseURL: false)
      components?.queryItems = [URLQueryItem(name: "kinopub", value: String(kinopubID))]
      guard let url = components?.url else { throw WorkerImageAdminError.badURL }
      var request = URLRequest(url: url)
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      return request
    }
    guard let (data, response) = sent,
          (response as? HTTPURLResponse).map({ (200...299).contains($0.statusCode) }) == true,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let first = (object["results"] as? [[String: Any]])?.first else { return nil }
    return first
  }

  /// `POST /admin/kinopub/{id}/link`: pins the given ids (empty ones are left as they
  /// are). `tmdb` takes `tv/123`, `movie/123`, or a number with `kind` show / movie.
  public func link(kinopubID: Int, ids: [String: String], kind: String?) async throws
    -> WorkerImageAdminActionResponse {
    var body: [String: String] = ids.filter { !$0.value.isEmpty }
    if let kind { body["kind"] = kind }
    let data = try JSONSerialization.data(withJSONObject: body)
    return try await post(path: "admin/kinopub/\(kinopubID)/link", body: data)
  }

  /// `POST /admin/kinopub/{id}/unlink`: the title forgets its keys of `sources`; `reject`
  /// (`source`, `value`) also keeps those values off it for good.
  public func unlink(kinopubID: Int, sources: [String], reject: [(source: String, value: String)]) async throws
    -> WorkerImageAdminActionResponse {
    var body: [String: Any] = [:]
    if !sources.isEmpty { body["sources"] = sources }
    if !reject.isEmpty { body["reject"] = reject.map { ["source": $0.source, "value": $0.value] } }
    let data = try JSONSerialization.data(withJSONObject: body)
    return try await post(path: "admin/kinopub/\(kinopubID)/unlink", body: data)
  }

  /// `POST /admin/kinopub/{id}/find`: the sites asked now for the ids the title lacks. What a
  /// site gave by an id of the title is filed by the worker (`saved`); what its search found by
  /// name is for a person to confirm.
  public func findIDs(kinopubID: Int) async throws -> [WorkerFoundID] {
    let data = try await postData(path: "admin/kinopub/\(kinopubID)/find")
    return try WorkerFoundID.list(data)
  }

  /// The title's texts, the sources' and the hand-written ones.
  public func titleDetails(kinopubID: Int) async throws -> WorkerTitleDetails {
    try await titleDetails(kinopubID: kinopubID, body: [:])
  }

  /// Writes texts over the sources' (`["ru": ["overview": "…", "tagline": nil]]`): nil takes a
  /// hand-written one away, a field not named stays as it is.
  public func saveTitleDetails(kinopubID: Int, edits: [String: [String: String?]]) async throws -> WorkerTitleDetails {
    let written: [String: [String: Any]] = edits.mapValues { fields in
      fields.mapValues { text in text.map { $0 as Any } ?? NSNull() }
    }
    return try await titleDetails(kinopubID: kinopubID, body: ["edits": written])
  }

  private func titleDetails(kinopubID: Int, body: [String: Any]) async throws -> WorkerTitleDetails {
    let data = try await postData(path: "admin/kinopub/\(kinopubID)/details",
                                  body: try JSONSerialization.data(withJSONObject: body))
    return try JSONDecoder().decode(WorkerTitleDetails.self, from: data)
  }

  /// `POST /admin/kinopub/{id}/trailer`: which trailer the title's heroes play, everywhere
  /// (`/v1/trailers` puts it first): one of its trailers, none, or the worker's own order again.
  public func setTrailer(kinopubID: Int, choice: TrailerChoice) async throws {
    let body: [String: Any] = switch choice {
    case .automatic: ["auto": true]
    case .off: ["off": true]
    case .trailer(let url, let source): ["url": url.absoluteString, "source": source]
    }
    _ = try await postData(path: "admin/kinopub/\(kinopubID)/trailer",
                           body: try JSONSerialization.data(withJSONObject: body))
  }

  public func imageStats() async throws -> [String: Int] {
    let data = try await postData(path: "admin/stats")
    let envelope = try JSONDecoder().decode(WorkerImageAdminStatsEnvelope.self, from: data)
    var counts: [String: Int] = [:]
    if let timeout = envelope.timeout { counts["timeout"] = timeout }
    if let missing = envelope.missing { counts["missing"] = missing }
    if let waited = envelope.waited { counts["waited"] = waited }
    return counts
  }

  private func post(
    path: String,
    query: [URLQueryItem] = [],
    body: Data? = nil
  ) async throws -> WorkerImageAdminActionResponse {
    let data = try await postData(path: path, query: query, body: body)
    return try JSONDecoder().decode(WorkerImageAdminActionResponse.self, from: data)
  }

  private func postData(
    path: String,
    query: [URLQueryItem] = [],
    body: Data? = nil,
    contentType: String = "application/json"
  ) async throws -> Data {
    let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
    let (data, response) = try await send { base in
      guard var components = URLComponents(
        url: base.appendingPathComponent(trimmed),
        resolvingAgainstBaseURL: false
      ) else {
        throw WorkerImageAdminError.badURL
      }
      if !query.isEmpty { components.queryItems = query }
      guard let url = components.url else { throw WorkerImageAdminError.badURL }

      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
      request.setValue("application/json", forHTTPHeaderField: "Accept")
      if let body {
        request.httpBody = body
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
      }
      return request
    }
    guard let http = response as? HTTPURLResponse else { throw WorkerImageAdminError.transport }
    if http.statusCode == 404 {
      throw WorkerImageAdminError.unauthorizedOrMissing
    }
    guard (200...299).contains(http.statusCode) else {
      if let action = try? JSONDecoder().decode(WorkerImageAdminActionResponse.self, from: data),
         let hint = action.hint ?? action.error {
        throw WorkerImageAdminError.server(hint)
      }
      throw WorkerImageAdminError.http(http.statusCode)
    }
    return data
  }
}

private struct WorkerImageAdminStatsEnvelope: Decodable {
  let ok: Bool?
  let timeout: Int?
  let missing: Int?
  let waited: Int?
}

// MARK: - Pages that are not a title's

extension WorkerImageAdminClient {
  public func pageArtCatalog(_ subject: PageArtSubject) async throws -> PageArtCatalog {
    try JSONDecoder().decode(PageArtCatalog.self, from: try await postData(path: "admin/page/\(subject.key)/images"))
  }

  /// Makes `file` the page's own in `slot`; nil gives back what the page has without a choice.
  /// A picture from anywhere but TMDB is copied by the worker: the answer has the copy's address.
  /// `also`: the other numbers TMDB has the same company under.
  public func pickPageArt(_ subject: PageArtSubject, slot: PageArtSlot, file: PageArtFile?,
                          also: [PageArtSubject] = []) async throws -> PageArtFile? {
    var body: [String: Any] = ["slot": slot.rawValue, "url": file.map { $0.url as Any } ?? NSNull(), "also": also.map(\.key)]
    if let width = file?.width { body["width"] = width }
    if let height = file?.height { body["height"] = height }
    let data = try await postData(path: "admin/page/\(subject.key)/pick",
                                  body: try JSONSerialization.data(withJSONObject: body))
    return file == nil ? nil : try JSONDecoder().decode(PageArtFile.self, from: data)
  }

  /// PNG, JPEG or WebP, up to 20 MB.
  public func uploadPageArt(_ subject: PageArtSubject, slot: PageArtSlot, data: Data, contentType: String,
                            width: Int?, height: Int?, also: [PageArtSubject] = []) async throws -> PageArtFile {
    var query = [URLQueryItem(name: "slot", value: slot.rawValue)]
    if let width { query.append(URLQueryItem(name: "width", value: String(width))) }
    if let height { query.append(URLQueryItem(name: "height", value: String(height))) }
    query += also.map { URLQueryItem(name: "also", value: $0.key) }
    let answer = try await postData(path: "admin/page/\(subject.key)/upload", query: query, body: data,
                                    contentType: contentType)
    return try JSONDecoder().decode(PageArtFile.self, from: answer)
  }
}

public enum WorkerImageAdminError: Error, LocalizedError {
  case badURL
  case transport
  case unauthorizedOrMissing
  case http(Int)
  case server(String)

  public var errorDescription: String? {
    switch self {
    case .badURL: return "Bad worker URL"
    case .transport: return "Network error"
    case .unauthorizedOrMissing: return "404 — wrong token or route"
    case .http(let code): return "HTTP \(code)"
    case .server(let hint): return hint
    }
  }
}
