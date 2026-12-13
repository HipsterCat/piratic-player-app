//
//  ActorImageProvider.swift
//  Piratic
//
//  kino.pub-adjacent actor/director portraits from a CDN keyed by the MD5 of the
//  (Russian) name — the scheme the kpapp.link web app uses:
//    https://m.pushbr.com/actors/<md5(name)>.jpg
//  Ported from dungeon-master-xx/kinopub-apple-client. Missing photos return HTTP
//  403; callers fall back to a placeholder via the async image loader.
//
//  Prefer TMDB photos when `PiraticMetadata` already resolved one; use this as a
//  no-key fallback for names that never hit TMDB.
//

import Foundation
import CryptoKit
import PiraticUI
import PiraticMetadata

enum ActorImageProvider {
  /// Portrait URL for a cast/crew member by their exact name string (as returned by kino.pub).
  static func photoURL(for name: String) -> URL? {
    // A fixture page is drawn with no network (`-PIRATICFixtureRealArt YES` says otherwise): a
    // person it has no photo for shows the monogram, as in search.
    if DebugLaunch.detailFixture != nil, !DebugLaunch.fixtureRealArt { return nil }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let digest = Insecure.MD5.hash(data: Data(trimmed.utf8))
    let hex = digest.map { String(format: "%02x", $0) }.joined()
    return URL(string: "https://m.pushbr.com/actors/\(hex).jpg")
  }

  /// The metadata worker, set once at launch (`AppContext`). Without it faces come from
  /// pushbr directly.
  nonisolated(unsafe) static var workerBase: URL?

  /// Every face in the app is drawn at about this many pixels wide (a 96–100 pt avatar at
  /// 3×): one URL per person, so the rail, the cast page and the person page share bytes.
  static let portraitPixelWidth = 300

  /// The face through the worker's `/img/person` (Sasha, 2026-12-13): the md5 of the
  /// Russian name first, as kino.pub's own clients do, checked against Kinopoisk's «no
  /// photo» card and a minimum size; TMDB's profile only when that fails or there is no
  /// Russian name. WebP at `portraitPixelWidth`. Nil when neither a Cyrillic name nor a
  /// TMDB id gives the worker anything to look up.
  static func portraitURL(name: String, tmdbPersonId: Int?) -> URL? {
    if DebugLaunch.detailFixture != nil, !DebugLaunch.fixtureRealArt { return nil }
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let russian = trimmed.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    guard let workerBase else { return russian ? photoURL(for: trimmed) : nil }
    guard russian || tmdbPersonId != nil,
          var components = URLComponents(url: workerBase.appendingPathComponent("img/person"),
                                         resolvingAgainstBaseURL: false) else { return nil }
    var items: [URLQueryItem] = []
    if russian { items.append(URLQueryItem(name: "name", value: trimmed)) }
    if let tmdbPersonId { items.append(URLQueryItem(name: "tmdb", value: String(tmdbPersonId))) }
    items.append(URLQueryItem(name: "w", value: String(portraitPixelWidth)))
    components.queryItems = items
    return components.url
  }

  static func portraitURL(for member: CastMember) -> URL? {
    portraitURL(name: member.name, tmdbPersonId: member.tmdbPersonId)
  }

  static func photoURLString(for name: String) -> String? {
    photoURL(for: name)?.absoluteString
  }
}
