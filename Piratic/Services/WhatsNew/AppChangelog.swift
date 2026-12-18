//
//  AppChangelog.swift
//  Piratic
//
//  User-facing What's New. One marketing-version group, ru + en bullets.
//
//  Hybrid source of truth:
//  - `Resources/whats-new.json` — frozen legacy archive (do not add new bullets here).
//  - `Resources/WhatsNew/entries/<id>.json` — one new contribution per file; PRs only
//    add a file under entries/. The directory listing is the index.
//  Loader merges both; fragments sort by date (then id) and prepend onto their version.
//  An entry's marketing version comes from its date and `WhatsNew/versions.json` (the day
//  each version began), not from the entry: hand-written versions went stale after a bump.
//  There is no CHANGELOG.md — this catalog is the only release-notes surface.
//  TestFlight "What to Test" reads the same sources (Fastlane).
//

import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// The launch popup's content: the bullets this device has not shown yet.
struct WhatsNew: Equatable, Sendable {
  var version: String
  var bullets: [AppChangelog.Note]
}

struct AppChangelog: Equatable, Sendable {
  /// One bullet: short text, what kind of change it is, and the devices it is about.
  /// Sasha 2026-12-17: notes are one short plain line, grouped New / Improved / Fixed, and a
  /// device lists only its own notes (no iPhone notes on Apple TV), with no platform marks.
  struct Note: Equatable, Hashable, Sendable, ExpressibleByStringLiteral {
    enum Kind: String, CaseIterable, Sendable, Decodable {
      case new, improved, fixed

      /// The heading over this kind's notes, in the notes' language.
      func title(languageCode: String) -> String {
        let russian = languageCode.lowercased().hasPrefix("ru")
        switch self {
        case .new: return russian ? "Новое" : "New"
        case .improved: return russian ? "Улучшено" : "Improved"
        case .fixed: return russian ? "Исправлено" : "Fixed"
        }
      }
    }

    enum Platform: String, CaseIterable, Sendable, Decodable {
      case iphone, ipad, mac, tv, vision

      /// The device this runs on: its notes are the ones it lists.
      @MainActor static var current: Platform {
#if os(tvOS)
        .tv
#elseif os(macOS)
        .mac
#elseif os(visionOS)
        .vision
#else
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
#endif
      }
    }

    var text: String
    /// Nil for the legacy archive, which has no kinds.
    var kind: Kind?
    /// Empty = every device.
    var platforms: [Platform]

    init(_ text: String, kind: Kind? = nil, platforms: [Platform] = []) {
      self.text = text
      self.kind = kind
      self.platforms = platforms
    }

    init(stringLiteral value: String) {
      self.init(value)
    }

    func applies(to platform: Platform?) -> Bool {
      guard let platform, !platforms.isEmpty else { return true }
      return platforms.contains(platform)
    }

    /// Notes under their kind, New → Improved → Fixed, then notes without a kind; catalog
    /// order kept inside each group.
    static func grouped(_ notes: [Note]) -> [(kind: Kind?, notes: [Note])] {
      let kinds: [Kind?] = Kind.allCases.map(Optional.some) + [nil]
      return kinds.compactMap { kind in
        let matching = notes.filter { $0.kind == kind }
        return matching.isEmpty ? nil : (kind, matching)
      }
    }

    /// Plain text for a text-only surface: kind headings, then «• note» lines.
    static func plainText(_ notes: [Note], languageCode: String) -> String {
      grouped(notes).map { group in
        let lines = group.notes.map { "• \($0.text)" }
        guard let kind = group.kind else { return lines.joined(separator: "\n") }
        return ([kind.title(languageCode: languageCode)] + lines).joined(separator: "\n")
      }
      .joined(separator: "\n\n")
    }
  }

  struct Entry: Equatable, Sendable, Identifiable, Hashable {
    var version: String
    var date: String?
    var ru: [Note]
    var en: [Note]

    var id: String { version }

    /// The notes in this language for `platform` (nil = every device's notes).
    func bullets(languageCode: String, platform: Note.Platform? = nil) -> [Note] {
      let notes: [Note]
      if languageCode.lowercased().hasPrefix("ru") {
        notes = ru.isEmpty ? en : ru
      } else {
        notes = en.isEmpty ? ru : en
      }
      return notes.filter { $0.applies(to: platform) }
    }
  }

  /// One PR-sized contribution under `WhatsNew/entries/`. Arrays allow several
  /// related bullets in the same file without touching a shared mega-file.
  struct Fragment: Equatable, Sendable, Identifiable, Hashable {
    var id: String
    var version: String
    var date: String?
    var ru: [Note]
    var en: [Note]
  }

  var entries: [Entry]
  /// A reworded bullet's digest → its old wording's digest (`WhatsNew/reworded.json`), so a
  /// wording fix does not bring an old note back as new.
  var reworded: [UInt64: UInt64] = [:]

  /// The longest a note may be (characters, either language): one plain sentence that makes
  /// sense on that device, no details (Sasha 2026-12-18: too short is unclear too).
  static let maxNoteLength = 100
  static let lastSeenVersionKey = "whatsNew.lastSeenVersion"
  /// 8-byte digests of the bullets shown (`bulletDigest`), packed into one `Data`: about
  /// 3 KB for 400 bullets. tvOS keeps app data in UserDefaults only, so this stays small
  /// (the text list was 110 KB by 2026-11-29).
  static let seenBulletsKey = "whatsNew.seenBulletHashes"
  /// Earlier forms, read once and removed: the full-text list, then hex digests.
  static let legacySeenBulletsKey = "whatsNew.seenBullets"
  static let legacySeenDigestsKey = "whatsNew.seenBulletDigests"
  /// Legacy archive still shipped for historical bullets.
  static let legacyResourceName = "whats-new"
  /// Folder-reference subdirectory inside the app bundle (blue folder in Xcode).
  static let entriesSubdirectory = "WhatsNew/entries"
  /// `WhatsNew/versions.json`: the first day of each marketing version.
  static let versionsSubdirectory = "WhatsNew"
  static let versionsResourceName = "versions"
  static let rewordedResourceName = "reworded"
  /// `bundleStamp` of the catalog whose bullets were all shown: an unchanged bundle needs no
  /// decoding at launch (125+ files and a 70 KB archive, Sasha 2026-12-14).
  static let seenStampKey = "whatsNew.seenCatalogStamp"

  /// Decoded once per process, for the history pages and the popup.
  static let cached = load()

  /// The day a marketing version began: entries dated on or after it belong to it.
  struct VersionStart: Equatable, Sendable, Decodable {
    var version: String
    var since: String
  }

  static let empty = AppChangelog(entries: [])

  func entry(for version: String) -> Entry? {
    entries.first { $0.version == version }
  }

  /// Newest first. File order is kept if versions do not parse.
  var newestFirst: [Entry] {
    entries.sorted { lhs, rhs in
      let compared = AppChangelog.compareVersions(lhs.version, rhs.version)
      return compared == .orderedDescending
    }
  }

  /// What the viewer has not been shown yet, in their language, newest first.
  ///
  /// The marketing version can stay the same across TestFlight builds, and a build's number is
  /// not known when its notes are written, so "new" is per bullet: any bullet this
  /// device has not shown is new. A reworded bullet counts as new. A fresh install
  /// records everything as seen and stays quiet; an install from before this rule — it
  /// has `lastSeenVersionKey` but no seen list — was never shown anything.
  func pendingWhatsNew(
    currentVersion: String,
    languageCode: String,
    platform: Note.Platform? = nil,
    defaults: UserDefaults = .standard
  ) -> WhatsNew? {
    let version = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !version.isEmpty else { return nil }

    let seen: Set<UInt64>
    if let stored = defaults.data(forKey: Self.seenBulletsKey) {
      seen = Self.unpack(stored)
    } else if let legacy = Self.legacySeen(defaults) {
      seen = legacy
      Self.storeSeen(seen, defaults: defaults)
    } else if defaults.string(forKey: Self.lastSeenVersionKey) != nil {
      seen = []
    } else {
      markSeen(currentVersion: version, defaults: defaults)
      return nil
    }

    var listed = Set<String>()
    let bullets = newestFirst
      .flatMap { $0.bullets(languageCode: languageCode, platform: platform) }
      .filter { bullet in
        !wasShown(Self.bulletDigest(bullet.text), seen: seen) && listed.insert(bullet.text).inserted
      }
    guard !bullets.isEmpty else { return nil }
    return WhatsNew(version: version, bullets: bullets)
  }

  /// Seen as is, or under any earlier wording (`reworded` can chain: a bullet reworded twice).
  private func wasShown(_ digest: UInt64, seen: Set<UInt64>) -> Bool {
    var current = digest
    for _ in 0..<8 {
      if seen.contains(current) { return true }
      guard let older = reworded[current], older != current else { return false }
      current = older
    }
    return false
  }

  /// Every bullet in both languages and on every device, so switching the app's language does not bring
  /// the same notes back.
  func markSeen(currentVersion: String, defaults: UserDefaults = .standard) {
    Self.storeSeen(Set(entries.flatMap { $0.ru + $0.en }.map { Self.bulletDigest($0.text) }), defaults: defaults)
    let version = currentVersion.trimmingCharacters(in: .whitespacesAndNewlines)
    if !version.isEmpty {
      defaults.set(version, forKey: Self.lastSeenVersionKey)
    }
  }

  /// The first 8 bytes of SHA-256 over the bullet's text. Stable across launches (unlike
  /// `hashValue`), and any rewording still reads as a new bullet.
  static func bulletDigest(_ bullet: String) -> UInt64 {
    SHA256.hash(data: Data(bullet.utf8)).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
  }

  static func storeSeen(_ seen: Set<UInt64>, defaults: UserDefaults) {
    var data = Data(capacity: seen.count * 8)
    for digest in seen.sorted() {
      withUnsafeBytes(of: digest.bigEndian) { data.append(contentsOf: $0) }
    }
    defaults.set(data, forKey: seenBulletsKey)
    defaults.removeObject(forKey: legacySeenBulletsKey)
    defaults.removeObject(forKey: legacySeenDigestsKey)
  }

  static func unpack(_ data: Data) -> Set<UInt64> {
    let bytes = [UInt8](data)
    return Set(stride(from: 0, to: bytes.count - bytes.count % 8, by: 8).map { start in
      bytes[start..<start + 8].reduce(0) { $0 << 8 | UInt64($1) }
    })
  }

  private static func legacySeen(_ defaults: UserDefaults) -> Set<UInt64>? {
    if let hex = defaults.stringArray(forKey: legacySeenDigestsKey) {
      return Set(hex.compactMap { UInt64($0, radix: 16) })
    }
    return defaults.stringArray(forKey: legacySeenBulletsKey).map { Set($0.map(bulletDigest)) }
  }

  static func load(from bundle: Bundle = .main) -> AppChangelog {
    let legacy = loadLegacy(from: bundle)
    let fragments = loadFragments(from: bundle)
    var catalog = merge(legacy: legacy, fragments: fragments)
    catalog.reworded = loadReworded(from: bundle)
    return catalog
  }

  /// `WhatsNew/reworded.json`: `[[new digest, old digest], …]` in hex.
  static func loadReworded(from bundle: Bundle = .main) -> [UInt64: UInt64] {
    guard let url = bundle.url(forResource: rewordedResourceName, withExtension: "json",
                               subdirectory: versionsSubdirectory),
          let data = try? Data(contentsOf: url) else { return [:] }
    return (try? decodeReworded(data)) ?? [:]
  }

  static func decodeReworded(_ data: Data) throws -> [UInt64: UInt64] {
    struct Payload: Decodable { var reworded: [[String]] }
    var map: [UInt64: UInt64] = [:]
    for pair in try JSONDecoder().decode(Payload.self, from: data).reworded where pair.count == 2 {
      if let new = UInt64(pair[0], radix: 16), let old = UInt64(pair[1], radix: 16) {
        map[new] = old
      }
    }
    return map
  }

  /// Names and sizes of the bundled changelog files, hashed: read from the file system
  /// without decoding any JSON. Any added, removed or edited entry changes it.
  static func bundleStamp(_ bundle: Bundle = .main) -> String? {
    guard let root = bundle.resourceURL else { return nil }
    let entries = root.appendingPathComponent(entriesSubdirectory, isDirectory: true)
    var files = (try? FileManager.default.contentsOfDirectory(
      at: entries, includingPropertiesForKeys: [.fileSizeKey])) ?? []
    guard !files.isEmpty else { return nil }
    files += [
      root.appendingPathComponent("\(legacyResourceName).json"),
      root.appendingPathComponent("\(versionsSubdirectory)/\(versionsResourceName).json"),
      root.appendingPathComponent("\(versionsSubdirectory)/\(rewordedResourceName).json"),
    ]
    let lines = files.map { url in
      "\(url.lastPathComponent):\((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1)"
    }
    return String(bulletDigest(lines.sorted().joined(separator: "\n")), radix: 16)
  }

  /// True when every bullet of this bundle was already shown here: skip decoding at launch.
  static func bundleAlreadyShown(_ bundle: Bundle = .main, defaults: UserDefaults = .standard) -> Bool {
    guard let stamp = bundleStamp(bundle) else { return false }
    return defaults.string(forKey: seenStampKey) == stamp
  }

  static func recordBundleShown(_ bundle: Bundle = .main, defaults: UserDefaults = .standard) {
    guard let stamp = bundleStamp(bundle) else { return }
    defaults.set(stamp, forKey: seenStampKey)
  }

  static func loadLegacy(from bundle: Bundle = .main) -> AppChangelog {
    guard let url = bundle.url(forResource: legacyResourceName, withExtension: "json") else {
      return .empty
    }
    return (try? loadLegacy(from: url)) ?? .empty
  }

  static func loadLegacy(from url: URL) throws -> AppChangelog {
    try decodeLegacy(Data(contentsOf: url))
  }

  /// `WhatsNew/versions.json`, oldest first. Empty when missing or unreadable.
  static func loadVersionStarts(from bundle: Bundle = .main) -> [VersionStart] {
    guard let url = bundle.url(forResource: versionsResourceName, withExtension: "json",
                               subdirectory: versionsSubdirectory),
          let data = try? Data(contentsOf: url) else { return [] }
    return (try? decodeVersionStarts(data)) ?? []
  }

  static func decodeVersionStarts(_ data: Data) throws -> [VersionStart] {
    struct Payload: Decodable { var versions: [VersionStart] }
    return try JSONDecoder().decode(Payload.self, from: data).versions
      .sorted { $0.since < $1.since }
  }

  /// The marketing version an entry dated `date` shipped in: the latest version that
  /// began on or before that day. Before the first start → the first version; no date →
  /// the newest.
  static func version(forDate date: String?, versions: [VersionStart]) -> String? {
    let ordered = versions.sorted { $0.since < $1.since }
    guard let date, !date.isEmpty else { return ordered.last?.version }
    return ordered.last { $0.since <= date }?.version ?? ordered.first?.version
  }

  /// Discovers `*.json` under `WhatsNew/entries` in the bundle (folder reference).
  static func loadFragments(from bundle: Bundle = .main) -> [Fragment] {
    let urls = bundle.urls(
      forResourcesWithExtension: "json",
      subdirectory: entriesSubdirectory
    ) ?? []
    return loadFragments(from: urls, versions: loadVersionStarts(from: bundle))
  }

  static func loadFragments(from urls: [URL], versions: [VersionStart] = []) -> [Fragment] {
    let fragments = urls.compactMap { url -> Fragment? in
      guard let data = try? Data(contentsOf: url) else { return nil }
      return try? decodeFragment(data, fallbackID: url.deletingPathExtension().lastPathComponent,
                                 versions: versions)
    }
    return sortedFragments(fragments)
  }

  static func decodeLegacy(_ data: Data) throws -> AppChangelog {
    let payload = try JSONDecoder().decode(LegacyPayload.self, from: data)
    let entries = payload.entries.map {
      Entry(version: $0.version, date: $0.date,
            ru: ($0.ru ?? []).map { Note($0) }, en: ($0.en ?? []).map { Note($0) })
    }
    return AppChangelog(entries: entries.filter { !$0.version.isEmpty })
  }

  /// Back-compat alias used by unit tests that still pass a legacy mega-file blob.
  static func decode(_ data: Data) throws -> AppChangelog {
    try decodeLegacy(data)
  }

  /// `version` in the file wins (kept only for an entry whose date falls on the wrong
  /// side of a bump); otherwise the version comes from `date` and `versions`.
  static func decodeFragment(_ data: Data, fallbackID: String,
                             versions: [VersionStart] = []) throws -> Fragment {
    let payload = try JSONDecoder().decode(FragmentPayload.self, from: data)
    let id = payload.id?.trimmingCharacters(in: .whitespacesAndNewlines)
    let resolvedID = (id?.isEmpty == false ? id! : fallbackID)
    let explicit = payload.version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let version = explicit.isEmpty
      ? (Self.version(forDate: payload.date, versions: versions) ?? "")
      : explicit
    guard !version.isEmpty, !resolvedID.isEmpty else {
      throw DecodeError.invalidFragment
    }
    let note = { (text: String) in Note(text, kind: payload.kind, platforms: payload.platforms ?? []) }
    return Fragment(
      id: resolvedID,
      version: version,
      date: payload.date,
      ru: (payload.ru ?? []).map(note),
      en: (payload.en ?? []).map(note)
    )
  }

  /// Fragments newest-first: ISO date descending, then id descending (stable unique names).
  static func sortedFragments(_ fragments: [Fragment]) -> [Fragment] {
    fragments.sorted { lhs, rhs in
      switch compareOptionalDates(lhs.date, rhs.date) {
      case .orderedAscending: return false
      case .orderedDescending: return true
      case .orderedSame:
        return lhs.id.localizedStandardCompare(rhs.id) == .orderedDescending
      }
    }
  }

  /// Prepend fragment bullets (already newest-first) onto each marketing-version group.
  static func merge(legacy: AppChangelog, fragments: [Fragment]) -> AppChangelog {
    let ordered = sortedFragments(fragments)
    guard !ordered.isEmpty else { return legacy }

    var byVersion: [String: Entry] = [:]
    var versionOrder: [String] = []

    for entry in legacy.entries {
      byVersion[entry.version] = entry
      versionOrder.append(entry.version)
    }

    var fragmentRU: [String: [Note]] = [:]
    var fragmentEN: [String: [Note]] = [:]
    var fragmentDate: [String: String?] = [:]

    for fragment in ordered {
      fragmentRU[fragment.version, default: []].append(contentsOf: fragment.ru)
      fragmentEN[fragment.version, default: []].append(contentsOf: fragment.en)
      if fragmentDate[fragment.version] == nil {
        fragmentDate[fragment.version] = fragment.date
      }
      if byVersion[fragment.version] == nil {
        versionOrder.append(fragment.version)
        byVersion[fragment.version] = Entry(
          version: fragment.version,
          date: fragment.date,
          ru: [],
          en: []
        )
      }
    }

    for version in versionOrder {
      guard var entry = byVersion[version] else { continue }
      let extraRU = fragmentRU[version] ?? []
      let extraEN = fragmentEN[version] ?? []
      entry.ru = extraRU + entry.ru
      entry.en = extraEN + entry.en
      if let newer = fragmentDate[version] ?? nil {
        entry.date = newerDate(existing: entry.date, candidate: newer)
      }
      byVersion[version] = entry
    }

    return AppChangelog(entries: versionOrder.compactMap { byVersion[$0] })
  }

  static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
    let left = lhs.split(separator: ".").compactMap { Int($0) }
    let right = rhs.split(separator: ".").compactMap { Int($0) }
    guard !left.isEmpty, !right.isEmpty else {
      return lhs.compare(rhs, options: [.numeric])
    }
    let count = max(left.count, right.count)
    for index in 0..<count {
      let a = index < left.count ? left[index] : 0
      let b = index < right.count ? right[index] : 0
      if a != b { return a < b ? .orderedAscending : .orderedDescending }
    }
    return .orderedSame
  }
}

private extension AppChangelog {
  enum DecodeError: Error {
    case invalidFragment
  }

  struct LegacyPayload: Decodable {
    var entries: [PayloadEntry]
  }

  struct PayloadEntry: Decodable {
    var version: String
    var date: String?
    var ru: [String]?
    var en: [String]?
  }

  struct FragmentPayload: Decodable {
    var id: String?
    var version: String?
    var date: String?
    /// new / improved / fixed.
    var kind: Note.Kind?
    /// iphone / ipad / mac / tv / vision; missing = every device.
    var platforms: [Note.Platform]?
    var ru: [String]?
    var en: [String]?
  }

  static func compareOptionalDates(_ lhs: String?, _ rhs: String?) -> ComparisonResult {
    switch (lhs, rhs) {
    case let (l?, r?):
      return l.compare(r)
    case (_?, nil):
      return .orderedDescending
    case (nil, _?):
      return .orderedAscending
    case (nil, nil):
      return .orderedSame
    }
  }

  static func newerDate(existing: String?, candidate: String) -> String {
    guard let existing else { return candidate }
    return compareOptionalDates(candidate, existing) == .orderedDescending ? candidate : existing
  }
}
