//
//  ServiceListStore.swift
//  Piratic
//
//  Which lists of TMDB, MyAnimeList and TheTVDB the pages show, in what order, and whether
//  a signed-in viewer sees them in place of kino.pub's shelves.
//

import Foundation
import KinoPubBackend

/// The viewer's choice of the other services' lists (Sasha, 2026-12-22: «как минимум для
/// незалогиненного пользователя, как максимум предлагать в настройках и ограниченным»).
@MainActor
final class ServiceListStore: ObservableObject {
  static let shared = ServiceListStore()

  /// A page whose lists are chosen, and the streaming services under Movies and Series.
  enum Page: String, CaseIterable, Identifiable {
    case home, movies, series, anime, cartoons, documentaries, tvShows, streaming

    var id: String { rawValue }

    var title: String {
      switch self {
      case .home: "Home".localized
      case .movies: "Movies".localized
      case .series: "Series".localized
      case .anime: SidebarPlace.anime.title
      case .cartoons: SidebarPlace.cartoons.title
      case .documentaries: SidebarPlace.documentaries.title
      case .tvShows: SidebarPlace.tvShows.title
      case .streaming: "Service_Streaming".localized
      }
    }

    init?(contentType: MediaType?, kind: CatalogKind?) {
      if let kind {
        switch kind {
        case .anime: self = .anime
        case .cartoons: self = .cartoons
        case .documentaries: self = .documentaries
        case .tvShows: self = .tvShows
        default: return nil
        }
        return
      }
      switch contentType {
      case .movie: self = .movies
      case .serial: self = .series
      default: self = .home
      }
    }

    /// Everything the page can show, in the default order.
    @MainActor var items: [Item] {
      switch self {
      case .home: Self.items(nil, nil)
      case .movies: Self.items(.movie, nil)
      case .series: Self.items(.serial, nil)
      case .anime: Self.items(nil, .anime)
      case .cartoons: Self.items(nil, .cartoons)
      case .documentaries: Self.items(nil, .documentaries)
      case .tvShows: Self.items(nil, .tvShows)
      case .streaming: StreamingService.all.map { Item(id: $0.id, title: $0.name, source: nil) }
      }
    }

    @MainActor private static func items(_ contentType: MediaType?, _ kind: CatalogKind?) -> [Item] {
      HomeCatalog.guestLists(contentType: contentType, kind: kind)
        .map { Item(id: $0.id, title: $0.titleKey.localized, source: $0.source) }
    }
  }

  struct Item: Identifiable, Hashable {
    let id: String
    let title: String
    /// «MyAnimeList», «TMDB», «TheTVDB»; nil for a streaming service.
    let source: String?
  }

  private static let replacesKinopubKey = "serviceLists.replaceKinopub"
  private static let digitalOnlyKey = "serviceLists.digitalOnly"
  private static func hiddenKey(_ page: Page) -> String { "serviceLists.hidden.\(page.rawValue)" }
  private static func orderKey(_ page: Page) -> String { "serviceLists.order.\(page.rawValue)" }

  private let defaults: UserDefaults

  /// Signed in to kino.pub, Movies, Series and the kind pages show these lists instead of
  /// kino.pub's shelves. Off by default; Home stays kino.pub's either way.
  @Published var replacesKinopub: Bool {
    didSet {
      guard replacesKinopub != oldValue else { return }
      defaults.set(replacesKinopub, forKey: Self.replacesKinopubKey)
      changed()
    }
  }
  /// Without a source connected, only films already out to be watched at home: none that is
  /// just in cinemas or still to come (Sasha, 2026-12-23, «попробовать в настройках»). Off by
  /// default.
  @Published var digitalOnly: Bool {
    didSet {
      guard digitalOnly != oldValue else { return }
      defaults.set(digitalOnly, forKey: Self.digitalOnlyKey)
      changed()
    }
  }
  @Published private var hidden: [Page: Set<String>] = [:]
  @Published private var order: [Page: [String]] = [:]

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    replacesKinopub = defaults.bool(forKey: Self.replacesKinopubKey)
    digitalOnly = defaults.bool(forKey: Self.digitalOnlyKey)
    for page in Page.allCases {
      hidden[page] = Set(defaults.stringArray(forKey: Self.hiddenKey(page)) ?? [])
      order[page] = defaults.stringArray(forKey: Self.orderKey(page)) ?? []
    }
  }

  /// The page's items in the viewer's order. One added by an update goes to its default
  /// place's end, never lost.
  func ordered(_ page: Page) -> [Item] { arranged(page.items, on: page, id: \.id) }

  func isVisible(_ id: String, on page: Page) -> Bool { hidden[page]?.contains(id) != true }

  /// `items` as the viewer arranged them, the hidden ones left out.
  func visible<T>(_ items: [T], on page: Page?, id: (T) -> String) -> [T] {
    guard let page else { return items }
    return arranged(items, on: page, id: id).filter { isVisible(id($0), on: page) }
  }

  private func arranged<T>(_ items: [T], on page: Page, id: (T) -> String) -> [T] {
    let saved = order[page] ?? []
    guard !saved.isEmpty else { return items }
    let rank = Dictionary(saved.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    return items.enumerated()
      .sorted { (rank[id($0.element)] ?? saved.count, $0.offset) < (rank[id($1.element)] ?? saved.count, $1.offset) }
      .map(\.element)
  }

  func setVisible(_ visible: Bool, id: String, on page: Page) {
    guard isVisible(id, on: page) != visible else { return }
    if visible { hidden[page]?.remove(id) } else { hidden[page, default: []].insert(id) }
    defaults.set(Array(hidden[page] ?? []).sorted(), forKey: Self.hiddenKey(page))
    changed()
  }

  func setOrder(_ ids: [String], on page: Page) {
    order[page] = ids
    defaults.set(ids, forKey: Self.orderKey(page))
    changed()
  }

  /// One place up (`-1`) or down (`1`).
  func move(_ id: String, by step: Int, on page: Page) {
    var ids = ordered(page).map(\.id)
    guard let from = ids.firstIndex(of: id), ids.indices.contains(from + step) else { return }
    ids.swapAt(from, from + step)
    setOrder(ids, on: page)
  }

  func resetToDefaults() {
    for page in Page.allCases {
      hidden[page] = []
      order[page] = []
      defaults.removeObject(forKey: Self.hiddenKey(page))
      defaults.removeObject(forKey: Self.orderKey(page))
    }
    replacesKinopub = false
    digitalOnly = false
  }

  private func changed() {
    NotificationCenter.default.post(name: .serviceListsDidChange, object: nil)
  }
}

extension Notification.Name {
  /// The lists the pages show changed (`ServiceListStore`).
  static let serviceListsDidChange = Notification.Name("serviceListsDidChange")
}
