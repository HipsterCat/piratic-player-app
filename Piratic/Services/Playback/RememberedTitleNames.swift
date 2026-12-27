//
//  RememberedTitleNames.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata

/// **What to call the titles in Settings › Playback › Remembered tracks.** The memory is
/// keyed by kino.pub's id and arrives from the viewer's other devices too, so a title may
/// never have been opened on this one, and its section was headed «#129352».
///
/// The name comes from what this device already holds, else from the worker's catalogue,
/// once, and is kept. Never from kino.pub: it answers 404 for a title it has taken down
/// (129352 is one, 2026-12-25), and the worker still knows it.
@MainActor
final class RememberedTitleNames {
  static let shared = RememberedTitleNames()

  struct Name: Codable, Equatable, Sendable {
    /// The Russian name.
    var ru: String?
    var original: String?

    var shown: String? { MediaTitleText.preferred(localized: ru, original: original) }
  }

  static let storageKey = "rememberedTitleNames.v1"
  /// Requests one run of the app may spend on names, one after another; the heaviest titles
  /// come first, and the names found stay for the next run.
  static let requestLimit = 24

  private let defaults: UserDefaults
  private let known: @MainActor (Int) -> String?
  private let fetch: @Sendable (Int) async -> Name?
  private var kept: [String: Name]
  /// Asked this run without an answer: not asked again on every redraw.
  private var missed: Set<Int> = []
  private var requestsLeft = RememberedTitleNames.requestLimit
  private var isLoading = false

  init(defaults: UserDefaults = .standard,
       known: @escaping @MainActor (Int) -> String? = { RememberedTitleNames.onDevice($0) },
       fetch: @escaping @Sendable (Int) async -> Name? = { await RememberedTitleNames.fromWorker($0) }) {
    self.defaults = defaults
    self.known = known
    self.fetch = fetch
    kept = defaults.data(forKey: Self.storageKey)
      .flatMap { try? JSONDecoder().decode([String: Name].self, from: $0) } ?? [:]
  }

  /// A section's heading. A title nobody can name is said to be one, never numbered.
  func heading(for section: TrackPreferenceDigest.Section) -> String {
    guard let id = section.titleID else { return "Anime".localized }
    return name(for: id) ?? "Settings_RememberedTitleUnnamed".localized
  }

  func name(for id: Int) -> String? {
    kept[String(id)]?.shown ?? known(id).flatMap { $0.isEmpty ? nil : $0 }
  }

  /// Asks for the names of the sections nothing here can name. True when one was found,
  /// i.e. the page has something to redraw.
  func loadMissing(in sections: [TrackPreferenceDigest.Section]) async -> Bool {
    guard !isLoading else { return false }
    let ids = sections.compactMap(\.titleID)
      .filter { $0 > 0 && !missed.contains($0) && name(for: $0) == nil }
      .prefix(requestsLeft)
    guard !ids.isEmpty else { return false }
    isLoading = true
    defer { isLoading = false }

    var found = false
    for id in ids {
      requestsLeft -= 1
      if let name = await fetch(id), name.shown != nil {
        kept[String(id)] = name
        found = true
      } else {
        missed.insert(id)
      }
    }
    if found, let data = try? JSONEncoder().encode(kept) {
      defaults.set(data, forKey: Self.storageKey)
    }
    return found
  }

  // MARK: - Sources

  private static func onDevice(_ id: Int) -> String? {
    let context = AppContext.shared
    if let title = context.contentStore.records.facts(for: .title(id))?.title { return title }
    if let item = context.localProgressStore.snapshot(for: id)
        ?? ListedItemCache.shared.item(id: id)
        ?? ContinueWatchingDetailCache.shared.anyItem(id: id) {
      return item.displayTitle
    }
    let watched = context.contentStore.cards(.continueWatching) + context.contentStore.cards(.history)
    return watched.first { $0.itemID == id }?.title
  }

  /// `GET /v1/title?kinopub=`, open to every build.
  private nonisolated static func fromWorker(_ id: Int) async -> Name? {
    struct Answer: Decodable {
      struct Title: Decodable { let title: Name? }
      let results: [Title]
    }
    guard let base = BundleConfiguration().tmdbProxyBaseURL.flatMap(URL.init(string:)),
          var components = URLComponents(url: base.appending(path: "v1/title"), resolvingAgainstBaseURL: false)
    else { return nil }
    components.queryItems = [URLQueryItem(name: "kinopub", value: String(id))]
    guard let url = components.url else { return nil }
    return try? await MetadataHTTPClient().get(Answer.self, url: url).results.first?.title
  }
}
