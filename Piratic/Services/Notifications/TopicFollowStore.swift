//
//  TopicFollowStore.swift
//  Piratic
//
//  Following people, studios and TV networks (Sasha, 2026-12-23: «страницы компаний с
//  подписками и на актеров»). No service of ours has such a list, so it is the app's own,
//  signed in or not: kept on the device and carried by the iCloud key-value store, as the
//  series followed without an account are (`LocalFollowStore`). What came out is TMDB's word
//  (`TopicFollowCheck`).
//

import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMedia
import PiraticMetadata

/// One followed person, studio or network, with what its tile draws without a request.
struct TopicFollow: Codable, Equatable, Identifiable, Sendable {
  enum Kind: String, Codable, Sendable {
    case person, company, network, streaming
  }

  var kind: Kind
  var tmdbID: Int
  var streamingID: String?
  /// The company id of a network that is a studio too (`CatalogHub.studioKey`).
  var studioID: Int?
  var name: String
  /// A face or a logo.
  var pictureURL: URL?
  /// When it was followed, or — once `removed` — unfollowed.
  var changedAt = Date()
  var removed = false

  /// `person/31`, `company/11461`.
  var id: String { "\(kind.rawValue)/\(streamingID ?? String(tmdbID))" }

  /// Its own and the studio's it is as well: a follow made on either page is this company's.
  var ids: Set<String> {
    var ids: Set = [id]
    if let studioID { ids.insert("\(Kind.company.rawValue)/\(studioID)") }
    return ids
  }

  init(kind: Kind, tmdbID: Int, name: String, studioID: Int? = nil, pictureURL: URL? = nil) {
    self.kind = kind
    self.tmdbID = tmdbID
    self.studioID = studioID
    self.name = name
    self.pictureURL = pictureURL
  }

  /// Nil for a page nobody follows (a genre, a theme, a country).
  init?(hub: CatalogHub, logoURL: URL? = nil) {
    guard let id = hub.tmdbID else { return nil }
    self.init(kind: hub.kind == .network ? .network : .company, tmdbID: id, name: hub.name,
              studioID: hub.studioKey.flatMap(Int.init), pictureURL: logoURL ?? hub.logoURL)
  }

  /// Nil for a person TMDB does not know: nothing would tell what they are in next.
  init?(person: MediaPerson, photoURL: URL? = nil) {
    guard let id = person.tmdbPersonId else { return nil }
    self.init(kind: .person, tmdbID: id, name: person.name, pictureURL: person.photoURL ?? photoURL)
  }

  init(streaming service: StreamingService) {
    self.init(kind: .streaming, tmdbID: service.provider ?? 0, name: service.name)
    streamingID = service.id
  }

  var streamingService: StreamingService? {
    guard kind == .streaming, let streamingID else { return nil }
    return StreamingService.all.first { $0.id == streamingID }
  }

  var hub: CatalogHub? {
    switch kind {
    case .person, .streaming: nil
    case .company: CatalogHub(kind: .company, key: String(tmdbID), name: name, logoURL: pictureURL)
    case .network: CatalogHub(kind: .network, key: String(tmdbID), name: name,
                              studioKey: studioID.map(String.init), logoURL: pictureURL)
    }
  }

  var person: MediaPerson? {
    guard kind == .person else { return nil }
    return MediaPerson(name: name, role: .actor, photoURL: pictureURL, tmdbPersonId: tmdbID)
  }
}

@MainActor
final class TopicFollowStore: ObservableObject {
  static let shared = TopicFollowStore()
  static let storageKey = "topicFollows.v1"

  /// Everything ever followed here, the unfollowed as tombstones.
  @Published private(set) var records: [String: TopicFollow] = [:]

  private let defaults: UserDefaults
  private let cloudStore: CloudKeyValueStore?
  private var syncEnabled: Bool
  private var cloud: CloudKeyValueStore? { syncEnabled ? cloudStore : nil }
  private var cloudReader: CloudKeyValueStore.Reader?

  init(defaults: UserDefaults = .standard, cloud: CloudKeyValueStore? = .shared) {
    self.defaults = defaults
    cloudStore = cloud
    syncEnabled = CloudDevice.isSyncEnabled(in: defaults)
    records = Self.decode(defaults.data(forKey: Self.storageKey))
    guard let cloud else { return }
    let key = Self.storageKey
    cloudReader = cloud.reader(.key(key), isOn: { true }, decode: { Self.decode($0[key] as? Data) },
                               deliver: { [weak self] in self?.merge($0) })
    if syncEnabled { cloudReader?.read() }
  }

  /// The list, newest first.
  var follows: [TopicFollow] {
    records.values.filter { !$0.removed }.sorted { $0.changedAt > $1.changedAt }
  }

  func contains(_ topic: TopicFollow) -> Bool { !current(topic).isEmpty }

  /// What it is followed as: one record, or two where a company was followed as a studio and
  /// as a network before the two were one here.
  func current(_ topic: TopicFollow) -> [TopicFollow] {
    follows.filter { !$0.ids.isDisjoint(with: topic.ids) }
  }

  /// Followed if it was not, unfollowed if it was. Returns whether it is followed now.
  @discardableResult
  func toggle(_ topic: TopicFollow, now: Date = Date()) -> Bool {
    let followed = current(topic)
    for var next in followed.isEmpty ? [topic] : followed {
      next.changedAt = now
      next.removed = !followed.isEmpty
      records[next.id] = next
    }
    persist()
    return followed.isEmpty
  }

  /// The Settings switch (`SettingsCloudSync.setEnabled`).
  func setCloudSyncEnabled(_ enabled: Bool) {
    guard enabled != syncEnabled else { return }
    syncEnabled = enabled
    if enabled { cloudReader?.read() }
  }

  // MARK: Storage

  /// The newer change of each wins.
  nonisolated static func merged(_ mine: [String: TopicFollow], _ theirs: [String: TopicFollow]) -> [String: TopicFollow] {
    mine.merging(theirs) { a, b in a.changedAt >= b.changedAt ? a : b }
  }

  /// `theirs` was read a moment ago: what the viewer changed here since is in `records` and
  /// goes out with the rest.
  private func merge(_ theirs: [String: TopicFollow]) {
    guard let cloud else { return }
    let next = Self.merged(records, theirs)
    if next != records {
      records = next
      defaults.set(Self.encode(next), forKey: Self.storageKey)
    }
    if next != theirs { cloud.set(Self.encode(next), forKey: Self.storageKey) }
  }

  private func persist() {
    let data = Self.encode(records)
    defaults.set(data, forKey: Self.storageKey)
    cloud?.set(data, forKey: Self.storageKey)
  }

  nonisolated private static func decode(_ data: Data?) -> [String: TopicFollow] {
    guard let data, let list = try? JSONDecoder().decode([TopicFollow].self, from: data) else { return [:] }
    return merged([:], Dictionary(list.map { ($0.id, $0) }) { a, b in a.changedAt >= b.changedAt ? a : b })
  }

  private static func encode(_ records: [String: TopicFollow]) -> Data? {
    try? JSONEncoder().encode(records.values.sorted { $0.id < $1.id })
  }
}

// MARK: - What came out

#if !os(tvOS)
/// Looks at what each followed person or studio put out in the last month and tells about
/// what was not there the last time. Runs beside `LocalFollowCheck`, on the same occasions.
@MainActor
enum TopicFollowCheck {
  /// A film or a series that came out.
  struct Release: Equatable, Sendable {
    /// `movie/603`, `tv/1399`.
    let key: String
    let title: String
    let day: Date
    var isSeries: Bool { key.hasPrefix("tv/") }
    var tmdbID: Int? { key.split(separator: "/").last.flatMap { Int($0) } }
  }

  /// A person's and a studio's news are days apart: twice a day is plenty.
  private static let interval: TimeInterval = 12 * 60 * 60
  private static let window = 30
  private static let lastRunKey = "topicFollows.check.lastRun"
  private static let seenKey = "topicFollows.seen"
  private static var isRunning = false

  /// Topic id → the title keys known to be out. Kept on the device: each one that tells
  /// needs its own.
  private static var seen: [String: [String]] {
    get { UserDefaults.standard.dictionary(forKey: seenKey) as? [String: [String]] ?? [:] }
    set { UserDefaults.standard.set(newValue, forKey: seenKey) }
  }

  static func run() async {
    let follows = TopicFollowStore.shared.follows
    guard !follows.isEmpty, !isRunning else { return }
    let defaults = UserDefaults.standard
    if let last = defaults.object(forKey: lastRunKey) as? Date,
       Date().timeIntervalSince(last) < interval { return }
    isRunning = true
    defer { isRunning = false }
    defaults.set(Date(), forKey: lastRunKey)
    for topic in follows {
      guard let recent = await releases(of: topic) else { continue }
      let answer = news(in: recent, seen: seen[topic.id])
      seen[topic.id] = answer.seen
      guard !answer.fresh.isEmpty, await NotificationPermission.shared.allowsDelivery() else { continue }
      await NewEpisodesNotifier.shared.announce(topic, releases: answer.fresh)
    }
  }

  /// Just followed: what is out already is not news.
  static func seed(_ topic: TopicFollow) async {
    guard seen[topic.id] == nil, let recent = await releases(of: topic) else { return }
    seen[topic.id] = news(in: recent, seen: nil).seen
  }

  static func forget(_ topic: TopicFollow) {
    seen[topic.id] = nil
  }

  /// What of `recent` is new, the latest first, and what is known from now on. The first look
  /// only learns.
  static func news(in recent: [Release], seen: [String]?) -> (fresh: [Release], seen: [String]) {
    guard let seen else { return ([], recent.map(\.key)) }
    let known = Set(seen)
    let fresh = recent.filter { !known.contains($0.key) }.sorted { $0.day > $1.day }
    // The window moves on, so old keys never come back; a bound keeps the store small.
    return (fresh, Array((fresh.map(\.key) + seen).prefix(200)))
  }

  /// «Новый фильм: «Дюна»»; several by name, the latest three.
  static func message(_ releases: [Release]) -> String {
    if releases.count == 1, let one = releases.first {
      return String(format: (one.isSeries ? "Topic_NewSeries" : "Topic_NewMovie").localized, one.title)
    }
    let names = releases.prefix(3).map { "«\($0.title)»" }.joined(separator: ", ")
    let more = releases.count - 3
    return String(format: "Topic_NewTitles".localized, names) + (more > 0 ? " +\(more)" : "")
  }

  /// Nil when TMDB did not answer.
  private static func releases(of topic: TopicFollow) async -> [Release]? {
    let metadata = AppContext.shared.metadataService
    if topic.kind == .person {
      var person = await metadata.person(id: topic.tmdbID)
      // A new anime is on MyAnimeList before TMDB files the voice under it.
      if let voiced = await metadata.addingVoiceRoles(to: person, id: topic.tmdbID) { person = voiced.person }
      return person.name == nil && person.credits.isEmpty ? nil : releases(in: person.credits)
    }
    let paths = topic.kind == .streaming
      ? topic.streamingService?.recentPaths(days: window)
      : topic.hub?.recent(days: window).map(\.path)
    guard let paths, let client = metadata.catalogTitles else { return nil }
    var out: [Release] = []
    // A series a network both made and showed is in two lists.
    var seen = Set<String>()
    for path in paths {
      guard let page = await client.tmdbListPage(path) else { return nil }
      out += page.titles.filter(\.hasPoster).compactMap { title in
        title.releaseDate.map { Release(key: title.key, title: title.title, day: $0) }
      }.filter { seen.insert($0.key).inserted }
    }
    return out
  }

  /// The credits out in the last month that TMDB files a part under; not talk shows and
  /// award nights they came to as themselves.
  static func releases(in credits: [PersonCredit], today: Date = Date()) -> [Release] {
    let from = today.addingTimeInterval(-Double(window) * 86_400)
    return credits.compactMap { credit in
      guard credit.roles.contains(where: { $0 != .asSelf }), credit.posterURL != nil,
            let day = credit.releaseDate, day >= from, day <= today else { return nil }
      return Release(key: "\(credit.mediaType)/\(credit.tmdbId)", title: credit.title, day: day)
    }
  }
}
#endif
