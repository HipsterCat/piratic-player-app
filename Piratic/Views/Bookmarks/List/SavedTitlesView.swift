import CoreMediaServers
import Foundation
import KinoPubBackend
import PiraticMetadata
import PiraticUI
import ProviderJellyfin
import ProviderPlex
import SwiftUI

enum SavedTitlesSource: String, CaseIterable, Hashable, Codable, Identifiable {
  case plex, jellyfin

  var id: String { rawValue }

  var title: String { titleKey.localized }

  var titleKey: String {
    switch self {
    case .plex: "Library_PlexWatchlist"
    case .jellyfin: "Library_JellyfinFavorites"
    }
  }

  var systemImage: String { self == .plex ? "bookmark" : "heart" }

  @MainActor static var connected: [Self] {
    var sources: [Self] = []
    if PlexAccount.shared.isSignedIn { sources.append(.plex) }
    if TVSourceStore.shared.servers.contains(where: { $0.kind == .jellyfin }) { sources.append(.jellyfin) }
    return sources
  }
}

struct SavedTitlesView: View {
  let source: SavedTitlesSource

  @Environment(\.appContext) private var appContext
  @EnvironmentObject private var authState: AuthState
  @State private var outcome: Outcome?

  private struct Input: Equatable {
    var listIDs: [String]
    var usesKinoPub: Bool
  }

  private struct Outcome {
    let input: Input
    let cards: [MediaCard]
    let failed: Bool
  }

  private var input: Input {
    Input(listIDs: listIDs, usesKinoPub: authState.usesKinopub)
  }

  private var jellyfinServers: [TVSource] {
    TVSourceStore.shared.servers.filter { $0.kind == .jellyfin && $0.accountID != nil && $0.token != nil }
  }

  private var listIDs: [String] {
    switch source {
    case .plex:
      PlexAccount.shared.username.map { ["plex:\($0)"] } ?? []
    case .jellyfin:
      jellyfinServers.map { "jellyfin:\($0.id):\($0.accountID ?? "")" }
    }
  }

  var body: some View {
    let selected = input
    let result = outcome?.input == selected ? outcome : nil
    let cards = result?.cards ?? []
    return Group {
      if !cards.isEmpty {
        grid(cards)
      } else if selected.listIDs.isEmpty {
        status(message: "Library_SavedTitlesDisconnected".localized)
      } else if let result {
        status(message: result.failed ? "Library_SavedTitlesLoadFailed".localized
                                       : "Library_SavedTitlesEmpty".localized)
      } else {
        LoadingIndicatorView()
          .pageStateScrollRoot()
      }
    }
    .platformNavigationTitle(LocalizedStringKey(source.titleKey))
    .background(Color.Piratic.background)
    .task(id: selected) { await load(selected) }
    .pullToRefresh { await load(input, force: true) }
  }

  fileprivate func grid(_ cards: [MediaCard]) -> some View {
    MediaCardsListView(
      cards: cards,
      onLoadMoreContent: { _ in },
      navigationLinkProvider: { Route.detailsById($0.itemID, card: $0) },
      pagination: PaginationState(phase: .complete, loadedCount: cards.count)
    )
#if os(tvOS)
    .environment(\.usesTVUIKitPosters, true)
#endif
  }

  private func status(message: String) -> some View {
    let retry: (() -> Void)? = listIDs.isEmpty ? nil : { Task { await load(input, force: true) } }
    return UnavailableView(title: LocalizedStringKey(source.titleKey), systemImage: source.systemImage,
                           message: message, retryTitle: retry == nil ? nil : "Retry", onRetry: retry, takesFocus: true)
      .pageStateScrollRoot()
  }

  @MainActor private func load(_ requested: Input, force: Bool = false) async {
    guard !requested.listIDs.isEmpty, requested == input else { return }
    let store = appContext.contentStore
    let metadata = appContext.metadataService
    let usesKinoPub = requested.usesKinoPub
    let keys = requested.listIDs.map { RowKey.savedTitles("\($0):\(usesKinoPub)") }
    func publish(finished: Bool) {
      guard !Task.isCancelled, requested == input else { return }
      var seen = Set<Int>()
      let cards = keys.flatMap { store.cards($0) }.filter { seen.insert($0.itemID).inserted }
      guard finished || !cards.isEmpty else { return }
      outcome = Outcome(input: requested, cards: cards, failed: keys.contains { store.lastError($0) != nil })
    }
    publish(finished: false)
    switch source {
    case .plex:
      guard let token = PlexAccount.storedToken else {
        outcome = Outcome(input: requested, cards: [], failed: true)
        return
      }
      await Self.load(keys[0], store: store, metadata: metadata, usesKinoPub: usesKinoPub, force: force) {
        try await PlexServerClient.watchlist(accountToken: token)
      }
    case .jellyfin:
      await withTaskGroup(of: Void.self) { group in
        for (key, server) in zip(keys, jellyfinServers) {
          let client = JellyfinClient(server)
          group.addTask {
            await Self.load(key, store: store, metadata: metadata, usesKinoPub: usesKinoPub, force: force) {
              try await client.favorites()
            }
          }
        }
        for await _ in group { publish(finished: false) }
      }
    }
    publish(finished: true)
  }

  private static func load(_ key: RowKey, store: ContentStore, metadata: MetadataService,
                           usesKinoPub: Bool, force: Bool,
                           fetch: @escaping @Sendable () async throws -> [MediaServerSavedTitle]) async {
    let fetchRow: @Sendable () async throws -> [RowItem] = {
      let saved = try await fetch()
      let queries = saved.flatMap { ServerContinue.queries(keys: $0.keys, isSeries: $0.isSeries) }
      let titles: [String: CatalogTitle]
      if !queries.isEmpty, let catalog = metadata.catalogTitles {
        guard let found = await catalog.byAny(queries) else { throw URLError(.cannotLoadFromNetwork) }
        titles = found
      } else {
        titles = [:]
      }
      return saved.compactMap { item in
        let title = ServerContinue.title(keys: item.keys, isSeries: item.isSeries, in: titles)
        let tmdbID = title.tmdb?.split(separator: "/").last.flatMap { Int($0) }
        let external = tmdbID.flatMap { id in
          id > 0 && id < (Int.max - ExternalTitle.idBase) / 2
            ? ExternalTitle(tmdbID: id, isSeries: item.isSeries) : nil
        }
        let kinoPubID = usesKinoPub ? title.kinopubIDs.first : nil
        guard let id = kinoPubID ?? external?.itemID else { return nil }
        let poster = kinoPubID.flatMap { metadata.images.url(.poster, kinopubID: $0, imdb: nil, width: PersonFilmography.posterPixelWidth) }
          ?? external.flatMap { metadata.images.url(.poster, tmdb: $0.tmdbKey, width: PersonFilmography.posterPixelWidth) }
          ?? item.poster
        let imdb = item.keys.first { $0.hasPrefix("imdb:tt") }.flatMap { Int($0.dropFirst(7)) }
        return .card(MediaCard(id: id, posterURL: poster?.absoluteString ?? "", title: title.name ?? item.title,
                               isSeries: item.isSeries, year: item.year, imdbID: imdb, originalTitle: title.original))
      }
    }
    if force {
      await store.refresh(key, fetch: fetchRow)
    } else {
      await store.refreshIfStale(key, fetch: fetchRow)
    }
  }
}


#Preview {
  NavigationStack {
    SavedTitlesView(source: .plex).grid([
      MediaCard(id: 1, posterURL: "", title: "An Example Film", year: 2024),
      MediaCard(id: 2, posterURL: "", title: "An Example Series", isSeries: true, year: 2025),
    ])
    .navigationTitle("Library_PlexWatchlist")
  }
}
