import Foundation

/// Whether the viewer has Wikidata switched on in Settings › Integrations.
public protocol WikidataAccessProviding: Sendable {
  var isWikidataEnabled: Bool { get }
}

/// Wikidata as a metadata source: the title's ids on every other site (Kinopoisk,
/// TMDB, Douban, Letterboxd, Metacritic, Rotten Tomatoes, Trakt, TVDB, MyAnimeList,
/// AniDB, AniList, Kitsu), its Wikipedia articles, box office and budget in dollars,
/// and how many awards and nominations it has. Public CC0 data, no key.
///
/// Found by IMDb id, as Plozz does it (`haswbstatement:P345=tt…`): one search, then one
/// `wbgetentities` for the claims and the ru/en sitelinks. Kept for a week. Wikidata asks
/// for a User-Agent that names the client and how to reach it (Sasha, 2026-11-09).
public final class WikidataSource: MetadataSource, Sendable {
  public let id: MetadataSourceID = .wikidata

  public var isConfigured: Bool { access.isWikidataEnabled }

  public static let apiURL = URL(string: "https://www.wikidata.org/w/api.php")!
  static let headers = [
    "User-Agent": "Piratic/1.0 (https://github.com/HipsterCat/piratic-player-app)",
    "Accept": "application/json",
  ]

  private let access: WikidataAccessProviding
  /// Our worker, which knows the item of a title without an IMDb id (`programme`).
  private let configuration: MetadataConfiguration?
  private let languageFallback: String
  private let client: MetadataHTTPClient
  private let cache: MetadataCache

  /// Follows in-app `selectedLanguage` after a soft remount.
  private var language: String {
    UserDefaults.standard.string(forKey: "selectedLanguage") ?? languageFallback
  }

  private static let ttl: TimeInterval = 60 * 60 * 24 * 7

  public init(access: WikidataAccessProviding,
              configuration: MetadataConfiguration? = nil,
              language: String = Locale.current.language.languageCode?.identifier ?? "ru",
              client: MetadataHTTPClient = MetadataHTTPClient(),
              cache: MetadataCache = MetadataCache()) {
    self.access = access
    self.configuration = configuration
    self.languageFallback = language
    self.client = client
    self.cache = cache
  }

  public func titleMetadata(for identity: MediaIdentity) async throws -> TitleMetadata? {
    guard isConfigured else { throw MetadataError.notConfigured }
    var meta = TitleMetadata()
    meta.attribution.insert(.wikidata)
    guard let imdb = identity.imdb, imdb.hasPrefix("tt") else {
      meta.debugLog = [Self.debug("search", "(no imdb id on this title)", false, "Skipped — no IMDb id from kino.pub.")]
      await addProgramme(identity: identity, item: nil, to: &meta)
      return meta
    }

    let searchURL = Self.url([
      "action": "query", "format": "json", "list": "search", "srlimit": "1",
      "srsearch": "haswbstatement:P345=\(imdb)",
    ])
    let search = await fetch(searchURL, key: "wikidata/search/\(imdb)")
    guard let searchData = search,
          let found = try? client.decode(WikidataSearchDTO.self, from: searchData),
          let qid = found.query?.search.first?.title, qid.hasPrefix("Q") else {
      meta.debugLog = [Self.debug("search", searchURL.absoluteString, false,
                                  search == nil ? "No response." : "Wikidata does not know this IMDb id.")]
      if search != nil { await addProgramme(identity: identity, item: nil, to: &meta) }
      return meta
    }

    let entityURL = Self.url([
      "action": "wbgetentities", "format": "json", "props": "claims|sitelinks",
      "sitefilter": "ruwiki|enwiki", "ids": qid,
    ])
    guard let entityData = await fetch(entityURL, key: "wikidata/entity/\(qid)"),
          let response = try? client.decode(WikidataEntitiesDTO.self, from: entityData),
          let entity = response.entities[qid] else {
      meta.debugLog = [Self.debug("search", searchURL.absoluteString, true, qid),
                       Self.debug("entity", entityURL.absoluteString, false, "No entity.")]
      return meta
    }
    meta.debugLog = [Self.debug("search", searchURL.absoluteString, true, qid),
                     Self.debug("entity", entityURL.absoluteString, true,
                                String(data: entityData.prefix(64 * 1024), encoding: .utf8) ?? "")]
    Self.apply(entity, qid: qid, isSeries: identity.isSeries, language: language, to: &meta)
    // Only a programme has a host (P371): a drama is not asked about.
    if entity.claims?["P371"]?.isEmpty == false { await addProgramme(identity: identity, item: qid, to: &meta) }
    return meta
  }

  // MARK: - Mapping

  static func apply(_ entity: WikidataEntityDTO, qid: String, isSeries: Bool, language: String,
                    to meta: inout TitleMetadata) {
    meta.wikidataID = qid
    let claims = entity.claims ?? [:]
    func string(_ property: String) -> String? {
      claims[property]?.lazy.compactMap { $0.mainsnak.datavalue?.value.string }.first
    }

    meta.kinopoiskID = string("P2603").flatMap(Int.init)
    meta.tmdbId = string(isSeries ? "P4983" : "P4947").flatMap(Int.init)

    // TheTVDB numbers films apart from series (P12196, P4835). Reading only the series'
    // property left a film's Title IDs without the id its item has (Sasha, 2026-12-25).
    let tvdb = string(isSeries ? "P4835" : "P12196").flatMap(Int.init)
    /// The value of a property that has just one: an anime item can carry an id per season.
    func only(_ property: String) -> String? {
      let values = Set((claims[property] ?? []).compactMap { $0.mainsnak.datavalue?.value.string })
      return values.count == 1 ? values.first : nil
    }
    var ids: [String: String] = [:]
    ids["tvdb"] = tvdb.map(String.init)
    ids["kinopoisk"] = only("P2603")
    ids["douban"] = only("P4529")
    ids["letterboxd"] = only("P6127")
    ids["metacritic"] = only("P1712")
    ids["rottentomatoes"] = only("P1258")
    ids["mal"] = only("P4086")
    ids["anidb"] = only("P5646")
    ids["anilist"] = only("P8729")
    ids["kitsu"] = only("P11495")
    if isSeries {
      ids["tvmaze"] = only("P8600")
      ids["myshows"] = only("P12035")
    }
    meta.wikidataExternalIDs = ids

    // Box office: the statement scoped to the world (P3005 = Q13780930) and the one for
    // the US (Q30); a lone unscoped figure counts as worldwide. Dollars only.
    var worldwide: Int?
    var domestic: Int?
    for statement in claims["P2142"] ?? [] {
      guard let amount = statement.mainsnak.datavalue?.value.dollars else { continue }
      let scope = statement.qualifiers?["P3005"]?.first?.datavalue?.value.entityID
      switch scope {
      case "Q30": domestic = domestic ?? amount
      case "Q13780930", nil: worldwide = worldwide ?? amount
      default: break
      }
    }
    meta.boxOfficeWorldwideUSD = worldwide
    meta.boxOfficeUSD = domestic
    meta.budget = claims["P2130"]?.lazy.compactMap { $0.mainsnak.datavalue?.value.dollars }.first

    let awards = claims["P166"]?.count ?? 0
    let nominations = claims["P1411"]?.count ?? 0
    meta.awardCounts = awards + nominations > 0 ? AwardCounts(wins: awards, nominations: nominations) : nil

    var links: [ExternalLink] = []
    func add(_ site: ExternalLink.Site, _ url: String?) {
      if let url, let parsed = URL(string: url) { links.append(ExternalLink(site: site, url: parsed)) }
    }
    // The app's language first, then English.
    let wikis = language == "ru" ? ["ruwiki", "enwiki"] : ["enwiki", "ruwiki"]
    if let wiki = wikis.first(where: { entity.sitelinks?[$0] != nil }), let title = entity.sitelinks?[wiki]?.title {
      let host = wiki == "ruwiki" ? "ru" : "en"
      let path = title.replacingOccurrences(of: " ", with: "_")
        .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
      add(.wikipedia, "https://\(host).wikipedia.org/wiki/\(path)")
    }
    // `/film/` opens series too; `/series/…/episodes/` did not (Sasha 2026-12-20).
    add(.kinopoisk, meta.kinopoiskID.map { "https://www.kinopoisk.ru/film/\($0)/" })
    add(.douban, string("P4529").map { "https://movie.douban.com/subject/\($0)/" })
    add(.letterboxd, string("P6127").map { "https://letterboxd.com/film/\($0)/" })
    add(.metacritic, string("P1712").map { "https://www.metacritic.com/\($0)" })
    add(.rottenTomatoes, string("P1258").map { "https://www.rottentomatoes.com/\($0)" })
    add(.trakt, string("P8013").map { "https://trakt.tv/\($0)" })
    add(.tvdb, tvdb.map { "https://thetvdb.com/dereferrer/\(isSeries ? "series" : "movie")/\($0)" })
    if let mal = string("P4086"), let id = Int(mal), id > 0 {
      meta.malID = id
      add(.myAnimeList, "https://myanimelist.net/anime/\(id)")
    }
    add(.aniDB, string("P5646").map { "https://anidb.net/anime/\($0)" })
    add(.aniList, string("P8729").map { "https://anilist.co/anime/\($0)" })
    add(.kitsu, string("P11495").map { "https://kitsu.app/anime/\($0)" })
    add(.wikidata, "https://www.wikidata.org/wiki/\(qid)")
    meta.externalLinks = links
  }

  // MARK: - TV programmes

  /// The names behind the item's host, director and channels, and its years, from the worker.
  /// `item` nil: the one the worker's title table holds for this title, if any.
  private func addProgramme(identity: MediaIdentity, item: String?, to meta: inout TitleMetadata) async {
    guard identity.isSeries, let base = configuration?.proxyBaseURL,
          let url = Self.programmeURL(base: base, identity: identity, item: item, language: language) else { return }
    let entry = await cache.deduped(key: "programme/\(identity.imdb ?? "-")/\(MetadataCache.kinopubKey(identity.kinopubId))/\(item ?? "-")/\(identity.linkedTMDB ?? "-")/\(language)", ttl: Self.programmeTTL, serveStale: true) { [client] in
      do {
        return MetadataCache.Entry(payload: try await client.getData(url: url))
      } catch MetadataError.httpStatus(404) {
        return MetadataCache.Entry(payload: Data(), isNegative: true)
      } catch {
        return nil
      }
    }
    guard let entry, !entry.isNegative, let facts = try? client.decode(ProgrammeFacts.self, from: entry.payload) else { return }
    meta.debugLog.append(Self.debug("programme", url.absoluteString, true, String(data: entry.payload, encoding: .utf8) ?? ""))
    if !facts.isEmpty { meta.programme = facts }
  }

  /// An item set in Title IDs shows the same day.
  private static let programmeTTL: TimeInterval = 60 * 60 * 12

  static func programmeURL(base: URL, identity: MediaIdentity, item: String?, language: String) -> URL? {
    var items: [URLQueryItem] = []
    if identity.kinopubId > 0 { items.append(URLQueryItem(name: "kinopub", value: String(identity.kinopubId))) }
    if let tmdb = identity.linkedTMDB, tmdb.hasPrefix("tv/") { items.append(URLQueryItem(name: "tmdb", value: tmdb)) }
    if let item { items.append(URLQueryItem(name: "wikidata", value: item)) }
    guard !items.isEmpty else { return nil }
    items.append(URLQueryItem(name: "lang", value: language == "ru" ? "ru" : "en"))
    var components = URLComponents(url: base.appending(path: "v1/programme"), resolvingAgainstBaseURL: false)
    components?.queryItems = items
    return components?.url
  }

  // MARK: - HTTP

  static func url(_ query: [String: String]) -> URL {
    var components = URLComponents(url: apiURL, resolvingAgainstBaseURL: false)!
    components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    return components.url!
  }

  private func fetch(_ url: URL, key: String) async -> Data? {
    let entry = await cache.deduped(key: key, ttl: Self.ttl, serveStale: true) { [client] in
      guard let data = try? await client.getData(url: url, headers: Self.headers) else { return nil }
      return MetadataCache.Entry(payload: data)
    }
    return entry?.payload
  }

  private static func debug(_ endpoint: String, _ url: String, _ ok: Bool, _ body: String) -> SourceDebugEntry {
    SourceDebugEntry(source: .wikidata, endpoint: endpoint, url: url, proxied: false, succeeded: ok, responseBody: body)
  }
}

// MARK: - DTOs (MediaWiki action API)

struct WikidataSearchDTO: Decodable {
  struct Query: Decodable {
    struct Hit: Decodable { let title: String }
    let search: [Hit]
  }
  let query: Query?
}

struct WikidataEntitiesDTO: Decodable {
  let entities: [String: WikidataEntityDTO]
}

struct WikidataEntityDTO: Decodable {
  struct Sitelink: Decodable { let title: String }
  struct Snak: Decodable {
    struct DataValue: Decodable { let value: WikidataValue }
    let datavalue: DataValue?
  }
  struct Statement: Decodable {
    let mainsnak: Snak
    let qualifiers: [String: [Snak]]?
  }
  let claims: [String: [Statement]]?
  let sitelinks: [String: Sitelink]?
}

/// A datavalue's `value`: a plain string (external ids, file names), an entity
/// reference, or a quantity. Anything else decodes as `.other`.
enum WikidataValue: Decodable {
  case string(String)
  case entity(String)
  case quantity(amount: Double, unit: String)
  case other

  private struct Object: Decodable {
    let id: String?
    let amount: String?
    let unit: String?
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let text = try? container.decode(String.self) { self = .string(text); return }
    if let object = try? container.decode(Object.self) {
      if let id = object.id { self = .entity(id); return }
      if let amount = object.amount.flatMap({ Double($0.replacingOccurrences(of: "+", with: "")) }) {
        self = .quantity(amount: amount, unit: object.unit ?? ""); return
      }
    }
    self = .other
  }

  var string: String? { if case .string(let text) = self { text } else { nil } }
  var entityID: String? { if case .entity(let id) = self { id } else { nil } }
  /// A quantity in US dollars (Q4917), whole.
  var dollars: Int? {
    guard case .quantity(let amount, let unit) = self, unit.hasSuffix("/Q4917"), amount > 0 else { return nil }
    return Int(amount)
  }
}
