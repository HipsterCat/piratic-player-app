//
//  GuestCollectionsTVPage.swift
//  Piratic
//
//  «Подборки» of the other services on Apple TV, and the first page of such a list, which
//  every platform's cards draw from.
//

import SwiftUI
import PiraticUI
import PiraticMetadata
import KinoPubBackend

/// A list's first page (cached by the worker and here): what its card fans and its shelf shows,
/// and the counts under its name. The worker sends the whole list's size (`item_count`) and
/// kino.pub's subscribers and views; a page from before it did is sized only when it is the
/// whole list (fewer than 20 rows).
@MainActor
enum GuestListFirstPage {
  struct Loaded {
    let cards: [MediaCard]
    let total: Int?
    let watchers: Int?
    let views: Int?
  }

  static func load(_ list: CatalogTitlesClient.ListEntry) async -> Loaded? {
    let metadata = AppContext.shared.metadataService
    guard let page = await metadata.catalogTitles?.tmdbListPage(list.path, page: 1), !Task.isCancelled else { return nil }
    let cards = page.titles.filter(\.hasPoster).map { HomeCatalog.guestCard($0, images: metadata.images) }
    // Trakt pages drop people, so a short page alone proves nothing when the index has a size.
    let total = page.itemCount ?? (list.count == nil && page.titles.count < 20 ? page.titles.count : nil)
    return Loaded(cards: cards, total: total, watchers: page.watchers, views: page.views)
  }
}

#if os(tvOS)
/// The lists of TMDB, Trakt, ivi and kino.pub's own as rails of the fanned cards kino.pub's
/// page has (`CollectionsView.tvCards`), a rail per group.
struct GuestCollectionsTVPage: View {
  let groups: [GuestCollectionsView.Group]
  /// kino.pub is connected: the first row's chip leads back to its page or to another source.
  var offersSources = false

  @Environment(\.mediaNavigation) private var mediaNavigation
  @AppStorage(CollectionsSourceChoice.storageKey) private var source = ""
  @ObservedObject private var store = GuestCollectionsStore.shared
  /// Sizes by list id, known once a card's first page is in.
  @State private var totals: [String: Int] = [:]

  var body: some View {
    installFanProvider()
    return TVPage(
      sections: sections,
      accessibilityID: "piratic.page.guestCollections",
      onSelect: { _, item in
        guard case .tile(let tile) = item, let list = lists.first(where: { Self.tileID($0) == tile.id }) else { return }
        mediaNavigation?(list.route)
      },
      onChipOption: { _, option in CollectionsSourceChip.apply(option, to: $source) },
      contentID: source
    )
    .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
  }

  private var lists: [CatalogTitlesClient.ListEntry] { groups.flatMap(\.lists) }

  private var sections: [TVPageSection] {
    var out: [TVPageSection] = []
    if offersSources {
      out.append(.chips(id: "guestCollections.source", title: nil,
                        chips: [CollectionsSourceChip.chip(sources: store.sources, selected: source)]))
    }
    for group in groups {
      out.append(.tiles(id: "guestCollections.\(group.id)", title: group.title,
                        count: group.lists.count.formatted(), columns: 4, flow: .rail,
                        tiles: group.lists.map(tile)))
    }
    return out
  }

  private static func tileID(_ list: CatalogTitlesClient.ListEntry) -> String { "guestCollection.\(list.id)" }

  private func tile(_ list: CatalogTitlesClient.ListEntry) -> TVPageTile {
    TVPageTile(id: Self.tileID(list), title: list.title, symbol: "rectangle.stack",
               subtitle: (list.count ?? totals[list.id]).flatMap { $0 > 0 ? CollectionCounts.titles($0) : nil },
               fanID: Self.fanID(list))
  }

  /// The fan's key: kino.pub's lists keep their collection's id (the same covers as on its own
  /// page), the others get a range of their own, clear of kino.pub's ids.
  static func fanID(_ list: CatalogTitlesClient.ListEntry) -> Int? {
    let parts = list.id.split(separator: "/")
    guard parts.count == 2, let id = Int(parts[1]) else { return nil }
    switch parts[0] {
    case "kinopub": return id
    case "ivi": return 1_000_000_000_000 + id
    case "trakt": return 2_000_000_000_000 + id
    case "tmdb": return 4_000_000_000_000 + id
    default: return 3_000_000_000_000 + id
    }
  }

  private func installFanProvider() {
    let known = Dictionary(lists.compactMap { list in Self.fanID(list).map { ($0, list) } },
                           uniquingKeysWith: { first, _ in first })
    TVUIKitCollectionFan.provider = { id in
      if let art = UIImage(named: "collection-art-\(id)") { return .art(art) }
      if let logo = UIImage(named: "collection-logo-\(id)") { return .logo(logo) }
      guard let list = known[id], let page = await GuestListFirstPage.load(list) else { return nil }
      if list.count == nil, let total = page.total, totals[list.id] != total { totals[list.id] = total }
      return page.cards.isEmpty ? nil : .covers(page.cards.prefix(3).map(\.coverLadder))
    }
  }
}

/// «Подборки»' source as a pull-down chip, on kino.pub's page and on another source's.
@MainActor
enum CollectionsSourceChip {
  private static let prefix = "source."

  static func chip(sources: [GuestCollectionsView.Source], selected: String) -> TVPageChip {
    let names = [("", "Collection_SourceName".localized)] + sources.filter { !$0.isKinoPub }.map { ($0.title, $0.title) }
    return TVPageChip(
      id: "collections.source",
      title: names.first { $0.0 == selected }?.1 ?? "Collections_Source".localized,
      systemImage: "square.stack.3d.up",
      menu: .init(nodes: [
        .section(title: "Collections_Source".localized, children: names.map { id, title in
          .option(.init(id: prefix + id, title: title), isSelected: id == selected)
        })
      ])
    )
  }

  /// False when the option is not a source's.
  @discardableResult
  static func apply(_ option: String, to source: Binding<String>) -> Bool {
    guard option.hasPrefix(prefix) else { return false }
    source.wrappedValue = String(option.dropFirst(prefix.count))
    return true
  }
}
#endif
