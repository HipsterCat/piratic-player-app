//
//  RememberedTitleNames.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMedia

/// **What to call the titles in Settings › Playback › Remembered tracks.** The memory is
/// keyed by kino.pub's id and arrives from the viewer's other devices too, so a title may
/// never have been opened on this one, and its section was headed «#129352».
///
/// The name comes from what this device already holds; only a title nothing here knows is
/// asked for, once, and its name is kept.
@MainActor
final class RememberedTitleNames {
  static let shared = RememberedTitleNames()

  private struct Name: Codable {
    let localized: String
    let original: String
  }

  static let storageKey = "rememberedTitleNames.v1"
  /// Requests one run of the app may spend on names, one after another; the heaviest titles
  /// come first, and the names found stay for the next run.
  static let requestLimit = 24

  private let defaults: UserDefaults
  private let known: @MainActor (Int) -> MediaItem?
  private var kept: [String: Name]
  /// Asked this run without an answer: not asked again on every redraw.
  private var missed: Set<Int> = []
  private var requestsLeft = RememberedTitleNames.requestLimit
  private var isLoading = false

  init(defaults: UserDefaults = .standard, known: @escaping @MainActor (Int) -> MediaItem? = RememberedTitleNames.onDevice) {
    self.defaults = defaults
    self.known = known
    kept = defaults.data(forKey: Self.storageKey)
      .flatMap { try? JSONDecoder().decode([String: Name].self, from: $0) } ?? [:]
  }

  static func onDevice(_ id: Int) -> MediaItem? {
    AppContext.shared.localProgressStore.snapshot(for: id)
      ?? ListedItemCache.shared.item(id: id)
      ?? ContinueWatchingDetailCache.shared.anyItem(id: id)
  }

  /// A section's heading. A title nobody can name is said to be one, never numbered.
  func heading(for section: TrackPreferenceDigest.Section) -> String {
    guard let id = section.titleID else { return "Anime".localized }
    return name(for: id) ?? "Settings_RememberedTitleUnnamed".localized
  }

  func name(for id: Int) -> String? {
    if let item = known(id) { return item.displayTitle }
    guard let name = kept[String(id)] else { return nil }
    return MediaTitleText.preferred(localized: name.localized, original: name.original)
  }

  /// Asks for the names of the sections nothing here can name. True when one was found,
  /// i.e. the page has something to redraw.
  func loadMissing(in sections: [TrackPreferenceDigest.Section],
                   using service: VideoContentService) async -> Bool {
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
      do {
        let item = try await service.fetchDetails(for: String(id), excludeLinks: true).item
        // A stand-in answer (mocks, fixtures) must not name somebody else's section.
        guard item.id == id else { missed.insert(id); continue }
        kept[String(id)] = Name(localized: item.localizedTitle, original: item.originalTitle)
        found = true
      } catch {
        missed.insert(id)
      }
    }
    if found, let data = try? JSONEncoder().encode(kept) {
      defaults.set(data, forKey: Self.storageKey)
    }
    return found
  }
}
