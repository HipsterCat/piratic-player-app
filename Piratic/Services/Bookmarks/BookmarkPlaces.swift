//
//  BookmarkPlaces.swift
//  Piratic
//
//  The connected services' own lists in «Изменить закладку» (Sasha, 2027-01-01: «мб я хочу в
//  другую папку отправить, на плекс например»): the ones the Library shows, Plex's Watchlist and
//  Jellyfin's Favourites. Each is on or off by itself, beside the one folder the title is in.
//  Only where the title can really be kept: Plex has to know it, a Jellyfin server to have it.
//

import Foundation
import Observation
import OSLog
import ProviderJellyfin
import ProviderPlex

@MainActor
@Observable
final class BookmarkPlaces {
  struct Place: Identifiable {
    let source: SavedTitlesSource
    var isSaved: Bool
    var isSaving = false
    let save: @Sendable (Bool) async throws -> Void

    var id: SavedTitlesSource { source }
  }

  private(set) var places: [Place] = []

  @ObservationIgnored private static let log = Logger(subsystem: "com.soda.kinopub", category: "bookmarks")

  func load(itemID: Int) async {
#if DEBUG
    // Both lists without an account, for a look at the sheet; nothing is sent.
    if UserDefaults.standard.bool(forKey: "PIRATICBookmarkPlacesFixture") {
      places = SavedTitlesSource.allCases.map { source in
        Place(source: source, isSaved: source == .jellyfin) { _ in try await Task.sleep(for: .seconds(1)) }
      }
      return
    }
#endif
    let sources = SavedTitlesSource.connected
    guard places.isEmpty, !sources.isEmpty, let title = await Self.title(itemID) else { return }
    // A bookmark kept on the device goes to these lists by itself, perhaps right now.
    await BookmarkSourceMirror.settle(itemID)
    let token = PlexAccount.storedToken
    let servers = TVSourceStore.shared.servers
      .filter { $0.kind == .jellyfin && $0.accountID != nil && $0.token != nil }
      .map { JellyfinClient($0) }
    await withTaskGroup(of: Place?.self) { group in
      for source in sources {
        group.addTask {
          switch source {
          case .plex: await Self.plex(title, token: token)
          case .jellyfin: await Self.jellyfin(title, servers: servers)
          }
        }
      }
      for await place in group {
        guard let place, !Task.isCancelled else { continue }
        places = (places + [place]).sorted { Self.order($0) < Self.order($1) }
      }
    }
  }

  /// At once, not on the sheet's ✓; put back if the service refuses.
  func toggle(_ source: SavedTitlesSource, onError: @escaping @MainActor (Error) -> Void) {
    guard let index = places.firstIndex(where: { $0.source == source }), !places[index].isSaving else { return }
    let isSaved = !places[index].isSaved
    let save = places[index].save
    places[index].isSaved = isSaved
    places[index].isSaving = true
    Task {
      do {
        try await save(isSaved)
        AppContext.shared.contentStore.invalidate(family: .savedTitles)
      } catch {
        Self.log.error("\(source.rawValue, privacy: .public) list failed: \(error.localizedDescription, privacy: .public)")
        places[index].isSaved = !isSaved
        onError(error)
      }
      places[index].isSaving = false
    }
  }

  private static func order(_ place: Place) -> Int { SavedTitlesSource.allCases.firstIndex(of: place.source) ?? 0 }

  /// The title's TMDB id: both services file theirs by it.
  private static func title(_ itemID: Int) async -> ExternalTitle? {
    if let external = ExternalTitle(itemID: itemID) { return external }
    return await AppContext.shared.metadataService.catalogTitles?.byKinopub(itemID)?
      .ids["tmdb"].flatMap(ExternalTitle.init(tmdbKey:))
  }

  nonisolated private static func plex(_ title: ExternalTitle, token: String?) async -> Place? {
    guard let token else { return nil }
    let watchlist = PlexServerClient.Watchlist(accountToken: token)
    guard let key = try? await watchlist.key(tmdbID: title.tmdbID, isSeries: title.isSeries),
          let isSaved = try? await watchlist.contains(key) else { return nil }
    return Place(source: .plex, isSaved: isSaved) { try await watchlist.set(key, $0) }
  }

  /// Every server that has the title, as the Library shows their favourites in one list.
  nonisolated private static func jellyfin(_ title: ExternalTitle, servers: [JellyfinClient]) async -> Place? {
    var found: [(client: JellyfinClient, id: String)] = []
    var isSaved = false
    for client in servers {
      guard let item = try? await client.libraryItem(tmdbID: title.tmdbID, isSeries: title.isSeries) else { continue }
      found.append((client, item.id))
      isSaved = isSaved || item.isFavorite
    }
    guard !found.isEmpty else { return nil }
    return Place(source: .jellyfin, isSaved: isSaved) { [found] isOn in
      for (client, id) in found { try await client.setFavorite(id, isOn) }
    }
  }
}
