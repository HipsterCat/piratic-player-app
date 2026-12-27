import CryptoKit
import Foundation
import PiraticMetadata

/// soap4.me with the viewer's OWN account, straight from the device (Sasha 2026-12-13: friends
/// watch through their soap4.me while Кинопаб is down). The calls are the ones soap4.me's TVML
/// app makes (a-ignatov-parc/tvos-soap4.me, src/request/soap.js) and our worker makes with the
/// owner's account (`soap4meauth.js`): the account token in `X-Api-Token` AND the PHPSESSID
/// cookie on every call; an episode's stream from `POST play/episode/{eid}/` with
/// `hash = md5(token + eid + sid + file hash)`. Nothing here goes through the worker, so the
/// viewer's password and token never leave the device.
public struct Soap4meAccountClient: Sendable {
  /// What a sign-in answered: kept in the Keychain on this device by the app.
  public struct Session: Codable, Sendable, Equatable {
    public var token: String
    public var cookies: [String: String]

    public init(token: String, cookies: [String: String]) {
      self.token = token
      self.cookies = cookies
    }
  }

  public enum Failure: Error, Equatable {
    /// soap4.me no longer takes the token (signed out elsewhere, password changed).
    case signedOut
    /// The account has no subscription for this video, or soap4.me refused it.
    case refused(String?)
    case notFound
    case unreachable
  }

  public static let api = URL(string: "https://api.soap4uand.me/v2/")!
  static let userAgent = "ATV: soap4atv 1.0"

  public let session: Session
  private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

  public init(session: Session,
              transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
                try await URLSession.shared.data(for: $0)
              }) {
    self.session = session
    self.transport = transport
  }

  // MARK: Episodes

  /// One episode's stream with this account: the file `eid`, else the best by
  /// `Soap4meSource.pick` (the remembered voice and quality). Numbered as soap4.me numbers it
  /// (TMDB / TVmaze numbering for nearly every series).
  public func playback(sid: Int, season: Int, episode: Int, eid: Int? = nil,
                       translate: Int? = nil, quality: Int? = nil) async throws -> Soap4mePlayback {
    let list = try await call("episodes/\(sid)/")
    let rows = Self.episodes(list)
    guard let row = rows.first(where: { $0.season == season && $0.episode == episode }) else { throw Failure.notFound }
    let files = row.files.map(\.file)
    guard let chosen = eid.flatMap({ eid in row.files.first { $0.file.eid == eid } })
            ?? Soap4meSource.pick(files, translate: translate, quality: quality)
              .flatMap({ picked in row.files.first { $0.file.eid == picked.eid } })
    else { throw Failure.refused(nil) }
    let hash = Self.streamHash(token: session.token, eid: chosen.file.eid, sid: sid, fileHash: chosen.hash)
    let answer = try await call("play/episode/\(chosen.file.eid)/", method: "POST",
                                form: ["eid": String(chosen.file.eid), "hash": hash])
    guard let stream = (answer["stream"] as? String).flatMap(URL.init(string:)) else {
      throw Failure.refused(Self.message(answer))
    }
    return Soap4mePlayback(sid: sid, season: season, episode: episode, eid: chosen.file.eid, streamURL: stream,
                           files: files, startFrom: Self.int(answer["start_from"]) ?? 0, title: row.title,
                           subtitles: Self.subtitles(answer["subs"]))
  }

  /// Where the account stopped in `eid` and, with `watched`, the episode marked seen.
  public func saveProgress(sid: Int, season: Int, episode: Int, eid: Int, time: TimeInterval,
                           watched: Bool) async throws {
    _ = try await call("play/episode/\(eid)/savets/", method: "POST",
                       form: ["eid": String(eid), "time": String(Int(time))])
    if watched { _ = try await call("episodes/watch/\(sid)/\(season)/\(episode)/", method: "POST") }
  }

  // MARK: Films

  /// A film's stream (`movies/description/{id}/` carries `stream_url` outright, no hash).
  public func moviePlayback(id: Int) async throws -> Soap4meMoviePlayback {
    let answer = try await call("movies/description/\(id)/")
    guard let stream = (answer["stream_url"] as? String).flatMap(URL.init(string:)) else {
      throw Failure.refused(Self.message(answer))
    }
    let title = (answer["title_ru"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? answer["title"] as? String
    return Soap4meMoviePlayback(id: id, streamURL: stream,
                                startFrom: Double(Self.int(answer["start_from"]) ?? 0), title: title,
                                subtitles: Self.subtitles(answer["subs"]))
  }

  public func saveMovieProgress(id: Int, time: TimeInterval, watched: Bool) async throws {
    _ = try await call("movies/savets/\(id)/", method: "POST", form: ["time": String(Int(time))])
    if watched { _ = try await call("movies/watch/\(id)/", method: "POST") }
  }

  // MARK: Parsing

  struct EpisodeRow {
    struct HashedFile {
      let file: Soap4mePlayback.File
      let hash: String
    }
    let season: Int
    let episode: Int
    let title: String?
    let files: [HashedFile]
  }

  /// `/episodes/{sid}/` as soap4.me answers a signed-in account: `{episodes: [{season,
  /// episode, title_ru, title_en, files: [{eid, quality, translate, hash}]}]}`.
  static func episodes(_ answer: [String: Any]) -> [EpisodeRow] {
    let raw = answer["episodes"] as? [[String: Any]] ?? []
    var seen = Set<String>()
    return raw.compactMap { row in
      guard let season = int(row["season"]), let episode = int(row["episode"]),
            seen.insert("\(season)x\(episode)").inserted else { return nil }
      let files = (row["files"] as? [[String: Any]] ?? []).compactMap { file -> EpisodeRow.HashedFile? in
        guard let eid = int(file["eid"]), let hash = file["hash"] as? String, !hash.isEmpty else { return nil }
        let quality = int(file["quality"]) ?? 0
        return EpisodeRow.HashedFile(
          file: Soap4mePlayback.File(eid: eid, quality: quality, qualityName: qualityNames[quality],
                                     translate: int(file["translate"]) ?? 0),
          hash: hash)
      }
      let title = [row["title_ru"], row["title_en"]].compactMap { $0 as? String }.first { !$0.isEmpty }
      return EpisodeRow(season: season, episode: episode, title: title, files: files)
    }
  }

  static let qualityNames = [1: "SD", 2: "HD", 3: "Full HD", 4: "4K"]

  /// soap4.me's `subs` as the worker reads them (`subtitleFiles`): `{lang: url, available}`, or
  /// a list of links or `{lang|language, url|file|src}`. http(s) links only.
  static func subtitles(_ subs: Any?) -> [Soap4meSubtitle] {
    func link(_ value: Any?) -> URL? {
      guard let text = value as? String, text.hasPrefix("http://") || text.hasPrefix("https://") else { return nil }
      return URL(string: text)
    }
    if let list = subs as? [Any] {
      return list.compactMap { item in
        if let url = link(item) { return Soap4meSubtitle(language: nil, url: url) }
        guard let object = item as? [String: Any],
              let url = link(object["url"]) ?? link(object["file"]) ?? link(object["src"]) else { return nil }
        return Soap4meSubtitle(language: (object["lang"] ?? object["language"]) as? String, url: url)
      }
    }
    guard let object = subs as? [String: Any] else { return [] }
    return object.compactMap { key, value in
      key == "available" ? nil : link(value).map { Soap4meSubtitle(language: key, url: $0) }
    }.sorted { ($0.language ?? "") < ($1.language ?? "") }
  }

  /// md5(token + eid + sid + file hash), lowercase hex: what `play/episode/{eid}/` checks.
  static func streamHash(token: String, eid: Int, sid: Int, fileHash: String) -> String {
    Insecure.MD5.hash(data: Data("\(token)\(eid)\(sid)\(fileHash)".utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  static func int(_ value: Any?) -> Int? {
    switch value {
    case let number as NSNumber: number.intValue
    case let text as String: Int(text)
    default: nil
    }
  }

  static func message(_ answer: [String: Any]) -> String? {
    (answer["msg"] as? String).flatMap { $0.isEmpty ? nil : $0 }
  }

  // MARK: HTTP

  private func call(_ path: String, method: String = "GET", form: [String: String]? = nil) async throws -> [String: Any] {
    var request = URLRequest(url: Self.api.appending(path: path))
    request.httpMethod = method
    request.timeoutInterval = 20
    request.httpShouldHandleCookies = false
    request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue(Self.userAgent, forHTTPHeaderField: "X-User-Agent")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue(session.token, forHTTPHeaderField: "X-Api-Token")
    if !session.cookies.isEmpty {
      request.setValue(session.cookies.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: "; "),
                       forHTTPHeaderField: "Cookie")
    }
    if let form {
      var components = URLComponents()
      components.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }.sorted { $0.name < $1.name }
      request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
      request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    }
    let data: Data
    let response: URLResponse
    do {
      (data, response) = try await transport(request)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      throw Failure.unreachable
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    // `/episodes/` answers a bare array on some series; wrap it as the object form.
    let answer = object ?? ((try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]).map { ["episodes": $0] } ?? [:]
    switch status {
    case 200: return answer
    case 401: throw Failure.signedOut
    case 404: throw Failure.notFound
    default: throw Failure.refused(Self.message(answer))
    }
  }
}
