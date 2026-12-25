//
//  LampacClient.swift
//  PiraticMetadata
//
//  The viewer's own Lampac server (lampac-nextgen/lampac) as a playback source (Sasha
//  2026-12-11: Rezka, Kodik, Collaps «все это полезно»). Lampac does the per-site work
//  (tokens, proxies, decoding) in its own config on the viewer's server; the app only speaks
//  its JSON contract, read from Lampac's sources (Online/OnlineApi.cs, Shared/Models/Templates):
//
//  - `GET /lite/events?kinopoisk_id=&imdb_id=&title=&original_title=&year=&serial=0|1&original_language=`
//    → `[{name, url, balanser}]`: which sources ("balancers") answer this title, each with the
//    URL of its page.
//  - A page with `rjson=true` → `{type, voice?, data}`:
//    `movie`   data = files `{method, url, stream?, quality{label: url}, subtitles[{label, url}],
//              translate, maxquality, voice_name, details, title, headers?}`;
//    `season`  data = `{id, name, url}` (url = that season's page);
//    `episode` data = files plus `s`, `e`, `name`;
//    `similar` data = `{url, title, year, details, img}` (the source wasn't sure which entry);
//    `voice`   = `[{name, url, active}]`, each url the same page in that voice.
//  - A file's `method`: `play` = `url` is the stream; `call` = GET `url` answers a file
//    (`{method: "play", url, quality, subtitles, headers}`); `link` = another page.
//  - With `accsdb` on (a private server), requests carry the viewer's `uid`.
//

import Foundation

/// A Lampac server the viewer connected: its address and, for a private server, the id it
/// knows the viewer by (`accsdb` → `uid`).
public struct LampacServer: Sendable, Equatable, Codable {
  public let baseURL: URL
  public let uid: String?

  public init(baseURL: URL, uid: String? = nil) {
    self.baseURL = baseURL
    let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.uid = (trimmed?.isEmpty ?? true) ? nil : trimmed
  }

  /// `url` with `rjson=true` (and `uid` when set) in its query, so any Lampac page answers JSON.
  func page(_ url: URL) -> URL {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    var items = (parts.queryItems ?? []).filter { $0.name != "rjson" }
    items.append(URLQueryItem(name: "rjson", value: "true"))
    // The viewer's id goes only to their own server, never to a host a page links to.
    if let uid, isOwn(url), !items.contains(where: { $0.name == "uid" }) {
      items.append(URLQueryItem(name: "uid", value: uid))
    }
    parts.queryItems = items
    return parts.url ?? url
  }

  /// A stream URL to hand the player: the server's own proxy (`/proxy/…`, `/lite/…/video.m3u8`)
  /// wants the viewer's `uid` like any page; other hosts get the URL unchanged.
  public func playable(_ url: URL) -> URL {
    guard let uid, isOwn(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    var items = parts.queryItems ?? []
    guard !items.contains(where: { $0.name == "uid" }) else { return url }
    items.append(URLQueryItem(name: "uid", value: uid))
    parts.queryItems = items
    return parts.url ?? url
  }

  /// Whether `url` is on this server (same scheme, host and port).
  func isOwn(_ url: URL) -> Bool {
    url.scheme?.lowercased() == baseURL.scheme?.lowercased()
      && url.host?.lowercased() == baseURL.host?.lowercased() && Self.port(url) == Self.port(baseURL)
  }

  private static func port(_ url: URL) -> Int? {
    url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil)
  }

  /// A Lampac URL that may name the server relatively (`/lite/…`), made absolute.
  func absolute(_ string: String) -> URL? {
    if let url = URL(string: string), url.scheme != nil { return url }
    return URL(string: string, relativeTo: baseURL)?.absoluteURL
  }
}

/// What the app knows of a title to ask Lampac about it.
public struct LampacQuery: Sendable, Equatable {
  public var kinopoiskID: Int?
  public var imdbID: String?
  public var tmdbID: Int?
  public var title: String?
  public var originalTitle: String?
  public var year: Int?
  public var isSeries: Bool
  public var originalLanguage: String?
  /// The title's own page at a source, by module id (`ServiceCatalog.lampacPages`).
  public var pages: [String: URLQueryItem]

  public init(kinopoiskID: Int? = nil, imdbID: String? = nil, tmdbID: Int? = nil, title: String? = nil,
              originalTitle: String? = nil, year: Int? = nil, isSeries: Bool, originalLanguage: String? = nil,
              pages: [String: URLQueryItem] = [:]) {
    self.kinopoiskID = kinopoiskID
    self.imdbID = imdbID
    self.tmdbID = tmdbID
    self.title = title
    self.originalTitle = originalTitle
    self.year = year
    self.isSeries = isSeries
    self.originalLanguage = originalLanguage
    self.pages = pages
  }

  var queryItems: [URLQueryItem] {
    var items: [URLQueryItem] = []
    if let kinopoiskID, kinopoiskID > 0 { items.append(.init(name: "kinopoisk_id", value: String(kinopoiskID))) }
    if let imdbID, !imdbID.isEmpty { items.append(.init(name: "imdb_id", value: imdbID)) }
    // Lampac checks which sources have the title only when `id` is there (OnlineApi.cs:
    // `checkOnlineSearch && id`); Lampa sends TMDB's. Without it, Kinopoisk's as `cub`.
    if let tmdbID, tmdbID > 0 {
      items.append(.init(name: "id", value: String(tmdbID)))
      items.append(.init(name: "source", value: "tmdb"))
    } else if let kinopoiskID, kinopoiskID > 0 {
      items.append(.init(name: "id", value: String(kinopoiskID)))
      items.append(.init(name: "source", value: "cub"))
    }
    if let title, !title.isEmpty { items.append(.init(name: "title", value: title)) }
    if let originalTitle, !originalTitle.isEmpty { items.append(.init(name: "original_title", value: originalTitle)) }
    if let year, year > 0 { items.append(.init(name: "year", value: String(year))) }
    items.append(.init(name: "serial", value: isSeries ? "1" : "0"))
    if let originalLanguage, !originalLanguage.isEmpty {
      items.append(.init(name: "original_language", value: originalLanguage))
    }
    return items
  }
}

/// One source Lampac offers for a title (`/lite/events`).
public struct LampacBalancer: Sendable, Equatable, Hashable {
  /// Lampac's display name, e.g. «Rezka» or «Kodik (Аниме)».
  public let name: String
  /// Its module id, e.g. `rezka`, `kodik`, `collaps`.
  public let id: String
  public let url: URL
  /// The quality Lampac's online check put after the name: « - 1080p» measured from the
  /// source's answer, « ~ 1080p» what the module declares (OnlineApi.cs). «4K», «4K HDR».
  public var quality: String? = nil
  /// `rch`: the source answers only through Lampa's own client on the viewer's device.
  public var needsDevice = false
}

/// A choice Lampac lists that opens another page: a voice, a season, or a possible match.
public struct LampacLink: Sendable, Equatable, Hashable {
  public let name: String
  public let url: URL
  /// The voice this page is in (`voice[].active`).
  public var active: Bool = false
  /// Season number (`season` pages), or the match's year (`similar`).
  public var number: Int?
  public var details: String?
}

/// A subtitle file Lampac hands with a video.
public struct LampacSubtitle: Sendable, Equatable, Hashable {
  public let label: String
  public let url: URL

  public init(label: String, url: URL) {
    self.label = label
    self.url = url
  }

  /// Signs and foreign phrases only («Форсированные», «Forced»).
  public var isForced: Bool {
    let text = label.lowercased()
    return text.contains("forced") || text.contains("форс")
  }

  /// Captions for the hard of hearing («English SDH», «Русские (CC)»).
  public var isCaptions: Bool {
    label.lowercased().split { !$0.isLetter }.contains { ["sdh", "cc"].contains($0) || $0.hasPrefix("глух") || $0.hasPrefix("слабослыш") }
  }

  /// The label's language, ISO 639-1. Sources write it freely: «Русские», «Русский (полные)»,
  /// «English SDH», «eng». Nil when it names none we know.
  public var language: String? {
    let words = label.lowercased().split { !$0.isLetter }.map(String.init)
    for word in words {
      if let code = Self.languages.first(where: { $0.codes.contains(word) || $0.stems.contains(where: word.hasPrefix) })?.id {
        return code
      }
    }
    return nil
  }

  private static let languages: [(id: String, codes: Set<String>, stems: [String])] = [
    ("ru", ["ru", "rus", "рус"], ["русск", "russian"]),
    ("en", ["en", "eng", "англ"], ["английск", "english"]),
    ("uk", ["uk", "ua", "ukr", "укр"], ["украин", "україн", "ukrain"]),
    ("de", ["de", "ger", "deu"], ["немецк", "german", "deutsch"]),
    ("fr", ["fr", "fre", "fra"], ["французск", "french", "français"]),
    ("es", ["es", "spa"], ["испанск", "spanish", "español"]),
    ("it", ["it", "ita"], ["итальянск", "italian"]),
    ("pt", ["pt", "por"], ["португальск", "portug"]),
    ("pl", ["pl", "pol"], ["польск", "polish", "polski"]),
    ("tr", ["tr", "tur"], ["турецк", "turkish"]),
    ("kk", ["kk", "kaz"], ["казахск", "kazakh"]),
    ("he", ["he", "heb"], ["иврит", "hebrew"]),
    ("ja", ["ja", "jpn"], ["японск", "japanese"]),
    ("ko", ["ko", "kor"], ["корейск", "korean"]),
    ("zh", ["zh", "chi", "zho"], ["китайск", "chinese"]),
  ]
}

/// One playable file: a film in one voice, or an episode.
public struct LampacFile: Sendable, Equatable, Hashable {
  public enum Method: String, Sendable { case play, call, link }

  public let method: Method
  public let url: URL
  /// For a `call` file, the stream Lampac would answer (`…/video.m3u8?…`), when it gives one.
  public var stream: URL? = nil
  /// Label → URL, Lampac's order (best first, as its templates write them).
  public let qualities: [(label: String, url: URL)]
  public let subtitles: [LampacSubtitle]
  /// Headers the stream wants (Referer/Origin of the source), as Lampac gives them.
  public let headers: [String: String]
  /// Voice or quality label of the row (`translate` / `name`).
  public let label: String?
  public let voiceName: String?
  public let maxQuality: String?
  public let season: Int?
  public let episode: Int?
  /// The row's own title (Rutube / VK Видео name the video they found here).
  public var title: String? = nil

  public static func == (lhs: LampacFile, rhs: LampacFile) -> Bool {
    lhs.method == rhs.method && lhs.url == rhs.url && lhs.season == rhs.season && lhs.episode == rhs.episode
      && lhs.label == rhs.label && lhs.voiceName == rhs.voiceName && lhs.maxQuality == rhs.maxQuality
      && lhs.qualities.map(\.label) == rhs.qualities.map(\.label)
      && lhs.qualities.map(\.url) == rhs.qualities.map(\.url)
      && lhs.subtitles == rhs.subtitles && lhs.headers == rhs.headers
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(method.rawValue)
    hasher.combine(url)
    hasher.combine(season)
    hasher.combine(episode)
  }

  /// The best stream: Lampac's first quality, else `url`.
  public var bestURL: URL { qualities.first?.url ?? url }
}

/// A Lampac page as `rjson=true` answers it.
public enum LampacPage: Sendable, Equatable {
  case movie(voices: [LampacLink], files: [LampacFile])
  case seasons(voices: [LampacLink], seasons: [LampacLink])
  case episodes(voices: [LampacLink], files: [LampacFile])
  case similar([LampacLink])
  /// `{}`: the source has nothing for this title.
  case empty
}

public enum LampacClient {
  static let timeout: TimeInterval = 15

  // MARK: Requests

  /// Which sources the server has for a title. An unreachable server throws; no source is `[]`.
  public static func balancers(for query: LampacQuery, server: LampacServer,
                               session: URLSession = .shared) async throws -> [LampacBalancer] {
    guard var parts = URLComponents(url: server.baseURL.appendingPathComponent("lite/events"),
                                    resolvingAgainstBaseURL: false) else { return [] }
    var items = query.queryItems
    if let uid = server.uid { items.append(.init(name: "uid", value: uid)) }
    parts.queryItems = items
    guard let url = parts.url else { return [] }
    // With `id` Lampac checks every source before answering (up to 10 s each, in parallel).
    let data = try await get(url, session: session, timeout: 30)
    return parseBalancers(try JSONSerialization.jsonObject(with: data), server: server, query: query.queryItems, pages: query.pages)
  }

  /// Which sources have the title, as Lampac's check finds them (`life=true`): `/lite/events`
  /// answers `{life, memkey}` at once, then `/lifeevents?memkey=&seen=` (long poll, ≤1.5 s)
  /// grows `online` until `ready`. Only this way the names carry the checked quality
  /// («Phantom ~ 2160p»; OnlineApi.cs `checkSearch`: `if (work && life)`). `update` gets the
  /// whole list each time it grows. A server answering the list at once is taken as is.
  public static func liveBalancers(for query: LampacQuery, server: LampacServer, budget: TimeInterval = 30,
                                   session: URLSession = .shared,
                                   update: @MainActor @Sendable ([LampacBalancer]) -> Void) async throws {
    guard var parts = URLComponents(url: server.baseURL.appendingPathComponent("lite/events"),
                                    resolvingAgainstBaseURL: false) else { return }
    var items = query.queryItems + [URLQueryItem(name: "life", value: "true")]
    if let uid = server.uid { items.append(.init(name: "uid", value: uid)) }
    parts.queryItems = items
    guard let url = parts.url else { return }
    let first = try JSONSerialization.jsonObject(with: try await get(url, session: session, timeout: 30))
    guard let head = first as? [String: Any], let memkey = head["memkey"] as? String else {
      await update(parseBalancers(first, server: server, query: query.queryItems, pages: query.pages))
      return
    }
    let deadline = Date().addingTimeInterval(budget)
    var seen = 0
    var last: [LampacBalancer] = []
    while Date() < deadline, !Task.isCancelled {
      guard var poll = URLComponents(url: server.baseURL.appendingPathComponent("lifeevents"),
                                     resolvingAgainstBaseURL: false) else { return }
      var pollItems = [URLQueryItem(name: "memkey", value: memkey), URLQueryItem(name: "seen", value: String(seen))]
      if let uid = server.uid { pollItems.append(.init(name: "uid", value: uid)) }
      poll.queryItems = pollItems
      guard let pollURL = poll.url,
            let answer = try? JSONSerialization.jsonObject(with: try await get(pollURL, session: session)) as? [String: Any]
      else { try? await Task.sleep(for: .milliseconds(500)); continue }
      let online = answer["online"] as? [[String: Any]] ?? []
      seen = online.count
      let found = parseBalancers(online, server: server, query: query.queryItems, pages: query.pages)
      if found != last {
        last = found
        await update(found)
      }
      if (answer["ready"] as? Bool) == true { return }
      if online.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
    }
  }

  /// A source's page (a balancer's `url`, a voice, a season).
  public static func page(_ url: URL, server: LampacServer, session: URLSession = .shared) async throws -> LampacPage {
    let data = try await get(server.page(url), session: session)
    return parsePage(try JSONSerialization.jsonObject(with: data), server: server)
  }

  /// A `call` file resolved to the file it stands for (`method: play`).
  public static func resolve(_ file: LampacFile, server: LampacServer,
                             session: URLSession = .shared) async throws -> LampacFile? {
    guard file.method == .call else { return file.method == .play ? file : nil }
    let data = try await get(server.page(file.url), session: session)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let resolved = parseFile(object, server: server) else { return nil }
    return LampacFile(method: resolved.method, url: resolved.url, qualities: resolved.qualities,
                      subtitles: resolved.subtitles.isEmpty ? file.subtitles : resolved.subtitles,
                      headers: resolved.headers.isEmpty ? file.headers : resolved.headers,
                      label: file.label, voiceName: file.voiceName, maxQuality: resolved.maxQuality ?? file.maxQuality,
                      season: file.season, episode: file.episode, title: file.title)
  }

  static func get(_ url: URL, session: URLSession, timeout: TimeInterval = timeout) async throws -> Data {
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await session.data(for: request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw URLError(http.statusCode == 401 || http.statusCode == 403 ? .userAuthenticationRequired : .badServerResponse)
    }
    return data
  }

  // MARK: Parsing

  /// `query`: the title's items asked with. Lampac lists each source's page bare
  /// (`…/lite/phantom`); without the title's ids and names the source answers 503, so they
  /// are added to every page that doesn't carry them (seen 2026-12-11, «Раскопки»).
  /// HDRezka's modules open a title by themselves when its long name merely contains ours
  /// («Команды» gave an anime «…из команды героя…», 2026-12-23). `similar` makes them list what
  /// they found instead, and `LampacTitleMatch.pick` decides.
  private static let loose: Set<String> = ["rezka", "pizdatoehd"]

  /// `pages`: a source whose page of the title is known is asked for that page, and stays
  /// listed when Lampac's own check, which goes by the name, found nothing.
  static func parseBalancers(_ object: Any, server: LampacServer, query: [URLQueryItem] = [],
                             pages: [String: URLQueryItem] = [:]) -> [LampacBalancer] {
    guard let rows = object as? [[String: Any]] else { return [] }
    var seen = Set<URL>()
    return rows.compactMap { row in
      guard let name = (row["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
            let link = row["url"] as? String, let url = server.absolute(link),
            seen.insert(url).inserted else { return nil }
      let id = ((row["balanser"] as? String) ?? url.lastPathComponent).lowercased()
      let page = pages[id]
      // With Lampac's online check on, a source it found empty comes as `show: false`.
      guard page != nil || (row["show"] as? Bool) != false else { return nil }
      let (bare, quality) = splitQuality(name)
      let own = page ?? (loose.contains(id) ? URLQueryItem(name: "similar", value: "true") : nil)
      return LampacBalancer(name: bare, id: id, url: withItems(url, query + (own.map { [$0] } ?? [])),
                            quality: quality, needsDevice: (row["rch"] as? Bool) == true)
    }
  }

  /// «Filmix - 2160p» → «Filmix» and «4K»; «Zetflix ~ 1080p» → «Zetflix» and no quality.
  static func splitQuality(_ name: String) -> (name: String, quality: String?) {
    guard let match = name.range(of: #"\s+[-~]\s+(4K HDR|4K|\d{3,4}p)$"#, options: .regularExpression) else {
      return (name, nil)
    }
    let bare = String(name[..<match.lowerBound])
    // « ~ » is what the module claims without looking (every Zetflix «~ 1080p»), not kept.
    guard !name[match].contains("~") else { return (bare, nil) }
    let quality = name[match].drop { $0 == " " || $0 == "-" }
    return (bare, quality == "2160p" ? "4K" : String(quality))
  }

  static func parsePage(_ object: Any, server: LampacServer) -> LampacPage {
    guard let object = object as? [String: Any], let type = object["type"] as? String else { return .empty }
    let rows = object["data"] as? [[String: Any]] ?? []
    let voices = links(object["voice"] as? [[String: Any]] ?? [], server: server)
    switch type {
    case "movie":
      let files = rows.compactMap { parseFile($0, server: server) }
      return files.isEmpty && voices.isEmpty ? .empty : .movie(voices: voices, files: files)
    case "episode":
      let files = rows.compactMap { parseFile($0, server: server) }
      return files.isEmpty && voices.isEmpty ? .empty : .episodes(voices: voices, files: files)
    case "season":
      let seasons = rows.compactMap { row -> LampacLink? in
        guard let link = row["url"] as? String, let url = server.absolute(link) else { return nil }
        let id = int(row["id"])
        let name = (row["name"] as? String) ?? id.map { "\($0)" } ?? ""
        return LampacLink(name: name, url: url, number: id ?? firstNumber(in: name))
      }
      return seasons.isEmpty ? .empty : .seasons(voices: voices, seasons: seasons)
    case "similar":
      let matches = rows.compactMap { row -> LampacLink? in
        guard let link = row["url"] as? String, let url = server.absolute(link),
              let title = row["title"] as? String else { return nil }
        let year = int(row["year"])
        return LampacLink(name: title, url: url, number: (year ?? 0) > 0 ? year : nil, details: row["details"] as? String)
      }
      return matches.isEmpty ? .empty : .similar(matches)
    default:
      return .empty
    }
  }

  static func withItems(_ url: URL, _ extra: [URLQueryItem]) -> URL {
    guard !extra.isEmpty, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    var items = parts.queryItems ?? []
    let names = Set(items.map(\.name))
    items += extra.filter { !names.contains($0.name) }
    parts.queryItems = items
    return parts.url ?? url
  }

  static func links(_ rows: [[String: Any]], server: LampacServer) -> [LampacLink] {
    rows.compactMap { row in
      guard let name = row["name"] as? String, let link = row["url"] as? String,
            let url = server.absolute(link) else { return nil }
      return LampacLink(name: name, url: url, active: row["active"] as? Bool ?? false)
    }
  }

  static func parseFile(_ row: [String: Any], server: LampacServer) -> LampacFile? {
    guard let link = row["url"] as? String, let url = server.absolute(link) else { return nil }
    // Filmix's stand-in for what the right holder closed («Заблокировано правообладателем!»), as
    // in `FilmixClient.parsePost`: a notice, not a voice («Дюна: Часть вторая», 2026-12-25).
    let names = [row["translate"], row["name"], row["voice_name"]].compactMap { $0 as? String }
    if link.contains("/abuse_") || names.contains(where: { $0.lowercased().hasPrefix("заблокировано") }) { return nil }
    let method = (row["method"] as? String).flatMap(LampacFile.Method.init(rawValue:)) ?? .play
    var qualities: [(label: String, url: URL)] = []
    if let map = row["quality"] as? [String: Any] {
      // JSONSerialization drops key order: sort by the number in the label, best first.
      qualities = map.compactMap { label, value in
        (value as? String).flatMap { server.absolute($0) }.map { (label: label, url: $0) }
      }
      .sorted { (firstNumber(in: $0.label) ?? 0) > (firstNumber(in: $1.label) ?? 0) }
    }
    let subtitles = (row["subtitles"] as? [[String: Any]] ?? []).compactMap { sub -> LampacSubtitle? in
      guard let link = sub["url"] as? String, let url = server.absolute(link) else { return nil }
      return LampacSubtitle(label: (sub["label"] as? String) ?? "", url: url)
    }
    let headers = (row["headers"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
    let voice = (row["voice_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    return LampacFile(method: method, url: url,
                      stream: (row["stream"] as? String).flatMap { server.absolute($0) },
                      qualities: qualities, subtitles: subtitles, headers: headers,
                      label: (row["translate"] as? String) ?? (row["name"] as? String),
                      voiceName: voice, maxQuality: row["maxquality"] as? String,
                      season: int(row["s"]), episode: int(row["e"]),
                      title: (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 })
  }

  static func int(_ value: Any?) -> Int? {
    if let value = value as? Int { return value }
    if let value = value as? NSNumber { return value.intValue }
    if let value = value as? String { return Int(value) }
    return nil
  }

  static func firstNumber(in text: String) -> Int? {
    guard let range = text.range(of: #"\d+"#, options: .regularExpression) else { return nil }
    return Int(text[range])
  }
}

/// Reads the voice labels Lampac's sources write where there is no dub to name: Alloha and
/// HDVB put «Не требуется» on a film already in Russian, others «По умолчанию», Lift
/// «Рус. Оригинальный» (seen 2026-12-23 on a Russian series).
public enum LampacVoiceLabel {
  private static let placeholders: Set<String> = [
    "не требуется", "перевод не требуется", "без перевода", "по умолчанию", "default", "неизвестно",
    "unknown", "озвучка", "перевод", "delete",
  ]
  private static let qualityWords: Set<String> = ["p", "k", "hd", "fhd", "uhd", "fullhd", "hevc", "avc", "hdr", "sdr"]
  private static let notNeeded: Set<String> = ["не требуется", "перевод не требуется", "без перевода"]
  private static let originalWords: Set<String> = ["оригинал", "оригинальный", "оригинальная", "ориг", "original"]
  private static let soundWords: Set<String> = ["озвучка", "дорожка", "звук", "язык"]
  private static let languages = ["рус": "ru", "русский": "ru", "русская": "ru", "rus": "ru", "russian": "ru",
                                  "англ": "en", "английский": "en", "английская": "en", "eng": "en", "english": "en"]

  private static func split(_ label: String) -> [String] {
    label.lowercased().split { !$0.isLetter }.map(String.init)
  }

  /// The label says nothing about who voiced it («Не требуется», «По умолчанию», «Озвучка 2»).
  public static func isPlaceholder(_ label: String) -> Bool {
    // «1+1» is a channel: only a label with nothing in it is empty.
    if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
    let words = split(label)
    // «По умолчанию (1080p)», «HD»: the picture's quality names no voice either.
    let voiced = words.filter { !qualityWords.contains($0) }
    return !words.isEmpty && voiced.isEmpty || placeholders.contains(voiced.joined(separator: " "))
  }

  /// The language of the original sound a label stands for: named by it («Рус. Оригинальный»),
  /// or the title's own (`titleOriginal`) where it says no translation is needed. Nil for a dub.
  public static func originalLanguage(_ label: String, titleOriginal: String? = nil) -> String? {
    let words = split(label)
    if notNeeded.contains(words.joined(separator: " ")) { return titleOriginal }
    guard words.contains(where: originalWords.contains),
          words.allSatisfy({ originalWords.contains($0) || soundWords.contains($0) || languages[$0] != nil })
    else { return nil }
    return words.lazy.compactMap { languages[$0] }.first
  }

  /// The language a dub is in: Russian unless its label names another one («Українська»,
  /// «LostFilm (Укр)») or is written in Georgian.
  public static func dubLanguage(_ label: String) -> String {
    if label.unicodeScalars.contains(where: { (0x10A0...0x10FF).contains($0.value) }) { return "ka" }
    let words = split(label)
    let others: [(id: String, codes: Set<String>, stems: [String])] = [
      ("uk", ["ukr", "ua", "укр"], ["украин", "україн", "ukrain"]),
      ("ka", ["geo", "груз"], ["грузин", "georgia"]),
      ("kk", ["kaz", "каз"], ["казах", "қазақ", "kazakh"]),
      ("en", ["eng", "англ"], ["английск", "english"]),
    ]
    return others.first { other in
      words.contains { word in other.codes.contains(word) || other.stems.contains { word.hasPrefix($0) } }
    }?.id ?? "ru"
  }

  /// «DUB», «MVO», «DVO», «VO», «AVO» where the label says the kind, by whole words: «Network»
  /// is no two-voice dub.
  public static func kindTag(_ label: String) -> String? {
    for word in split(label) {
      if word == "dub" || word.hasPrefix("дублир") || word == "дубляж" { return "DUB" }
      if word == "mvo" || word.hasPrefix("многоголос") { return "MVO" }
      if word == "dvo" || word.hasPrefix("двухголос") || word.hasPrefix("двуголос") { return "DVO" }
      if word == "avo" || word.hasPrefix("авторск") { return "AVO" }
      if word == "vo" || word.hasPrefix("одноголос") { return "VO" }
    }
    return nil
  }
}

/// Whether a video Rutube / VK Видео found by «название год» is the film itself: its name,
/// without the year, qualities and words like «фильм» / «часть 1», is the film's Russian or
/// original title and nothing more (Lampac's own filter lets «Золотая дюна» and a two-hour
/// «[КиноПозор] Дюна — анализ сюжета» through for «Дюна 2021»).
public enum LampacTitleMatch {
  static let filler: Set<String> = ["фильм", "film", "movie", "часть", "part", "1", "4k", "uhd", "hd", "fhd",
                                    "fullhd", "hdr", "mp4", "mkv", "full", "полный", "полная", "версия"]

  static func words(_ text: String, year: Int) -> [String] {
    let years = Set([year - 1, year, year + 1].map(String.init))
    return text.lowercased().replacingOccurrences(of: "ё", with: "е")
      // «часть1» → «часть 1»; «2160p», «4k» and «mp4» stay whole.
      .replacingOccurrences(of: "(\\p{L}{3})(\\d)", with: "$1 $2", options: .regularExpression)
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .filter { word in
        guard !word.isEmpty, !filler.contains(word), !years.contains(word) else { return false }
        // 2160p, 1080p…
        if word.hasSuffix("p"), word.dropLast().allSatisfy(\.isNumber), word.count > 3 { return false }
        return true
      }
  }

  public static func matches(_ name: String, titles: [String], year: Int) -> Bool {
    let found = Set(words(name, year: year))
    guard !found.isEmpty else { return false }
    let wanted = titles.map { Set(words($0, year: year)) }.filter { !$0.isEmpty }
    let allowed = wanted.reduce(into: Set<String>()) { $0.formUnion($1) }
    return found.isSubset(of: allowed) && wanted.contains { $0.isSubset(of: found) }
  }

  /// The entry of a source's «not sure which» list that is this title, by name and year; nil
  /// when none is. A year alone is no match: Rezka answered «Команды» with an anime of the same
  /// year whose long name only mentions a team (2026-12-23).
  public static func pick(_ entries: [LampacLink], titles: [String], year: Int) -> LampacLink? {
    let wanted = titles.map(nameWords).filter { !$0.isEmpty }
    guard !wanted.isEmpty else { return nil }
    var near: LampacLink?
    for entry in entries {
      let distance = (year > 0 ? entry.number : nil).map { abs($0 - year) }
      if let distance, distance > 1 { continue }
      // «Фоллаут / Fallout»: each name on its own.
      let names = entry.name.components(separatedBy: CharacterSet(charactersIn: "/|"))
      if ([entry.name] + names).map(nameWords).contains(where: wanted.contains) {
        if distance == 0 { return entry }
        near = near ?? entry
      } else if distance == 0, near == nil, names.contains(where: { name in titles.contains { isSubtitled(name, $0) } }) {
        // «Дюна: Часть первая» for «Дюна», or the other way round, only in the very year.
        near = entry
      }
    }
    return near
  }

  /// A name's words without its seasons («(1-3 Сезон)», «2 сезон») and years in brackets.
  private static func nameWords(_ text: String) -> [String] {
    text.lowercased().replacingOccurrences(of: "ё", with: "е")
      .replacingOccurrences(of: #"\d+(\s*[-–—,]\s*\d+)?\s*сезон\p{L}*|сезон\p{L}*\s*\d+(\s*[-–—,]\s*\d+)?"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"[(\[]\s*(19|20)\d{2}(\s*[-–—]\s*((19|20)\d{2})?)?\s*[)\]]"#, with: " ", options: .regularExpression)
      .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
  }

  /// One name is the other with a subtitle after a colon or a dash.
  private static func isSubtitled(_ one: String, _ other: String) -> Bool {
    func head(_ text: String) -> [String]? {
      text.range(of: #":|\s[-–—]\s"#, options: .regularExpression).map { nameWords(String(text[..<$0.lowerBound])) }
    }
    let (a, b) = (nameWords(one), nameWords(other))
    return !a.isEmpty && !b.isEmpty && (head(one) == b || head(other) == a)
  }
}
