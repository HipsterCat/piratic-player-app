//
//  HomeCatalog.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI
import OSLog
import PiraticLogging
import Combine
import Observation

/// Builds Watch Now / Movies / Series poster shelves from the configured Home
/// sections. Watch Now (`contentType == nil`) also carries Continue Watching.
/// Empty rows are dropped rather than shown blank.
///
/// A rail asks for a short page: eight titles on tvOS, twelve on iOS and macOS.
/// The server's own page is about forty, and the shelf paints one screen; the
/// rest arrives when the row pages.
/// `@Observable`, not `ObservableObject`: Watch Now reads `rows`, the banner, and
/// paging state separately. As an `ObservableObject` every shelf that landed
/// invalidated the whole page.
@MainActor
@Observable
class HomeCatalog {

  private let bannerLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "HomeBanner")

  nonisolated static var shelfPageSize: Int {
#if os(tvOS)
    8
#else
    12
#endif
  }

  /// `nil` is Watch Now. `.movie` / `.serial` are the Movies and Series tabs.
  let contentType: MediaType?
  /// A kind of the catalogue as a page of its own — Anime, Documentaries… — with a hero
  /// and shelves like Series and Movies (Sasha, 2026-12-01). Its sections are fixed
  /// (`kindSections`), its hero the kind's most watched of the month.
  let kind: CatalogKind?
  /// A genre's page: that genre's lists of every service, no hero (`ServiceGenre`).
  let listPage: ListPage?
  /// A service's own page: Кинопаб's catalogue, or the service's lists (`ServicePage`).
  let service: ServicePage?

  /// Configurable Home section specification backed by `/v1/items` filters, bookmarks,
  /// live TV channels, or collections.
  struct HomeSectionSpec: Sendable, Identifiable {
    enum Source: Sendable {
      case filter(LibraryFilter)
      /// kino.pub's own lists (`/items/hot`, `/popular`, `/fresh`) narrowed by the
      /// filter's types and genre; its sort is not sent, the list has its own order.
      case shortcut(MediaShortcut, LibraryFilter)
      case topBookmarks
      case liveTV
      case collections
      /// The worker's list of what comes out at home soon, with trailers (`trailersPath`).
      case trailers
      /// One row out of every ticked service's list (`HomeMix`).
      case mixed(HomeMix)
    }

    let id: String
    /// The shelf's name as written in the curator (Russian); the key into Localizable.
    let titleKey: String
    let source: Source

    init(id: String, title: String, source: Source) {
      self.id = id
      self.titleKey = title
      self.source = source
    }

    /// In the app's interface language: an English app said «Continue Watching» over
    /// «Последние добавленные на Кинопаб» (Sasha, 2026-12-20).
    var title: String { titleKey.localized }

    /// Nothing but anime is asked for.
    var isOfAnime: Bool {
      switch source {
      case .filter(let filter), .shortcut(_, let filter): AnimeVisibility.asksForAnime(filter)
      default: false
      }
    }

    var shortcut: MediaShortcut? {
      if case .shortcut(let shortcut, _) = source { return shortcut }
      return nil
    }

    /// «See all» for the shelf: the same filter as a grid, or the shortcut list narrowed
    /// by the filter the shelf itself loads with. Every kino.pub shelf keeps its «›»
    /// (Sasha, 2026-12-07: «Горячие», «Новинки», «Популярные» had lost theirs since
    /// 2026-12-01). Both open `FilteredShelfView`, which starts from the shelf's own
    /// cards (`HomeCatalog.shelfSeed`) — one type no longer goes to `shortcutItems`,
    /// which knew nothing of the shelf and loaded the list again from zero.
    func destination(excludeConcerts: Bool) -> Route? {
      guard let filter = resolvedFilter(excludeConcerts: excludeConcerts) else { return nil }
      guard let shortcut else { return Route.filteredShelf(filter, title: title) }
      return Route.shortcutShelf(shortcut, filter, title: title)
    }

    func resolvedFilter(excludeConcerts: Bool) -> LibraryFilter? {
      var filter: LibraryFilter
      switch source {
      case .filter(let f), .shortcut(_, let f): filter = f
      default: return nil
      }
      if excludeConcerts, filter.kinds.isEmpty {
        if filter.contentTypes.isEmpty, let single = filter.contentType {
          if single != .concert {
            filter.contentTypes = [single]
          }
        } else if filter.contentTypes.isEmpty {
          filter.contentTypes = [.movie, .serial, .documovie, .docuserial, .tvshow]
        } else {
          filter.contentTypes.remove(.concert)
        }
      }
      return filter
    }
  }

  static let homeSectionSpecsByID: [String: HomeSectionSpec] = {
    var dict: [String: HomeSectionSpec] = [:]
    let specs: [HomeSectionSpec] = [
      // Shelves as Sasha picked them in tools/home-curator (draft of 2026-10-25), with
      // the `period` ones swapped for lists that are current: kino.pub ignores `period`
      // (2026-12-01, probed), so «week» / «month» were all-time lists.
      // MARK: Watch Now
      HomeSectionSpec(id: "new-arrivals", title: "Последние добавленные на Кинопаб", source: .filter(LibraryFilter(sort: .recentlyAdded))),
      HomeSectionSpec(id: "hot", title: "Горячие сериалы по мнению Кинопаба", source: .shortcut(.hot, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial, .docuserial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: trailersRowID, title: "Трейлеры и тизеры", source: .trailers),
      HomeSectionSpec(id: "fresh", title: "Новинки по мнению Кинопаба", source: .shortcut(.fresh, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.documovie, .docuserial, .movie, .serial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "popular", title: "Популярные фильмы и сериалы", source: .shortcut(.popular, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie, .serial]
          return f
        }())),
      HomeSectionSpec(id: "recently-updated", title: "Недавно обновлённые", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.serial, .docuserial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "weekly-top", title: "Топ сериалов по подпискам", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial, .docuserial, .tvshow]
          return f
        }())),
      HomeSectionSpec(id: "must-see-hits", title: "Хиты по просмотрам", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie, .serial, .documovie, .docuserial, .tvshow, .concert]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "binge-worthy", title: "Топ IMDb в 4K", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.serial, .movie]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "top-rated", title: "Топ Кинопоиска в 4K", source: .filter({
          var f = LibraryFilter(sort: .kinopoiskRating)
          f.contentTypes = [.movie, .serial]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "community-top", title: "Топ фильмов по просмотрам с 2020", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.yearFrom = 2020
          return f
        }())),
      HomeSectionSpec(id: "latest-4k", title: "Новинки в 4K", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "top-bookmarks", title: "Топовые закладки", source: .topBookmarks),
      HomeSectionSpec(id: "live-tv", title: "Спортивные трансляции", source: .liveTV),
      HomeSectionSpec(id: "tv-shows", title: "Реалити-шоу и ТВ передачи", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.tvshow]
          return f
        }())),
      HomeSectionSpec(id: "anime-hits", title: "Аниме-хиты", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.movie, .serial]
          f.genreIDs = [25]
          return f
        }())),
      HomeSectionSpec(id: "docu-picks", title: "Самые просматриваемые документалки с 2020", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.documovie, .docuserial]
          f.yearFrom = 2020
          return f
        }())),
      HomeSectionSpec(id: HomeCatalog.collectionsRowID, title: "Подборки", source: .collections),

      // MARK: Movies tab (`contentType == .movie`)
      HomeSectionSpec(id: "movies-new", title: "Новинки кино", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-hot", title: "Горячие", source: .shortcut(.hot, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-fresh", title: "Новые", source: .shortcut(.fresh, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-popular", title: "Популярные", source: .shortcut(.popular, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          return f
        }())),
      HomeSectionSpec(id: "movies-weekly-top", title: "Топ фильмов недели", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.createdWithinDays = 30
          return f
        }())),
      HomeSectionSpec(id: "movies-monthly-hits", title: "Главные хиты месяца", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.createdWithinDays = 90
          return f
        }())),
      HomeSectionSpec(id: "movies-4k", title: "Новые релизы в 4K UHD", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "movies-top-imdb", title: "Высокий рейтинг IMDb", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.movie]
          f.yearFrom = 2020
          return f
        }())),
      HomeSectionSpec(id: "movies-community", title: "Выбор зрителей Кинопаба", source: .filter({
          var f = LibraryFilter(sort: .rating)
          f.contentTypes = [.movie]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-scifi", title: "Фантастика и Фэнтези", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [4, 5]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-thriller", title: "Остросюжетные триллеры и детективы", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [7, 13, 17]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-action", title: "Экшен и Приключения", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [2, 8]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-comedy", title: "Комедии для хорошего вечера", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [1]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-drama", title: "Сильные драмы и биографии", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.movie]
          f.genreIDs = [9, 3]
          f.yearFrom = 2018
          return f
        }())),
      HomeSectionSpec(id: "movies-horror", title: "Хорроры и Мистика", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [12, 11]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-family", title: "Мультфильмы и Семейное кино", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.movie]
          f.genreIDs = [23, 6]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-docu", title: "Документальные фильмы", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.documovie]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "movies-standup", title: "Стендап-спешлы", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.movie]
          f.genreIDs = [101]
          return f
        }())),

      // MARK: Series tab (`contentType == .serial`)
      // Only kino.pub's update date, no week limit: long-ended shows («Клан Сопрано») come up
      // too, so the name promises no new episodes (Sasha, 2026-12-23).
      HomeSectionSpec(id: "series-updated", title: "Недавно обновлённые", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-new", title: "Недавно добавленные", source: .filter({
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-hot", title: "Горячие", source: .shortcut(.hot, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-fresh", title: "Новые", source: .shortcut(.fresh, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-popular", title: "Популярные", source: .shortcut(.popular, {
          var f = LibraryFilter(sort: .recentlyAdded)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-watchers", title: "Главные сериалы по подписчикам", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          return f
        }())),
      HomeSectionSpec(id: "series-weekly-top", title: "Топ сериалов недели", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.serial]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "series-finished", title: "Завершённые сериалы целиком", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.finishedOnly = true
          return f
        }())),
      HomeSectionSpec(id: "series-top-imdb", title: "Золотой фонд IMDb", source: .filter({
          var f = LibraryFilter(sort: .imdbRating)
          f.contentTypes = [.serial]
          f.yearFrom = 2015
          return f
        }())),
      HomeSectionSpec(id: "series-4k", title: "Сериалы в 4K UHD", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.serial]
          f.minimumQuality = .uhd4K
          return f
        }())),
      HomeSectionSpec(id: "series-crime", title: "Детективы, Триллеры и Криминал", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [13, 7, 17]
          return f
        }())),
      HomeSectionSpec(id: "series-scifi", title: "Фантастика и Фэнтези", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [4, 5]
          return f
        }())),
      HomeSectionSpec(id: "series-drama", title: "Престижные драмы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [9]
          return f
        }())),
      HomeSectionSpec(id: "series-comedy", title: "Комедийные сериалы и ситкомы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [1]
          return f
        }())),
      HomeSectionSpec(id: "series-anime", title: "Аниме-сериалы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [25]
          return f
        }())),
      HomeSectionSpec(id: "series-dorama", title: "Дорамы", source: .filter({
          var f = LibraryFilter(sort: .watchers)
          f.contentTypes = [.serial]
          f.genreIDs = [107]
          return f
        }())),
      HomeSectionSpec(id: "series-docu", title: "Документальные сериалы", source: .filter({
          var f = LibraryFilter(sort: .views)
          f.contentTypes = [.docuserial]
          f.yearFrom = HomeCatalog.lastYear
          return f
        }())),
      HomeSectionSpec(id: "series-tvshows", title: "Телешоу и Передачи", source: .filter({
          var f = LibraryFilter(sort: .recentlyUpdated)
          f.contentTypes = [.tvshow]
          return f
        }())),
    ]
    for spec in specs {
      dict[spec.id] = spec
    }
    for kind in HomeCatalog.pageKinds {
      for spec in HomeCatalog.kindSections(kind) { dict[spec.id] = spec }
    }
    return dict
  }()

  /// Last calendar year: «за два года» shelves are `year>=lastYear`, the working stand-in
  /// for `period=year`, which kino.pub ignores.
  nonisolated static let lastYear = Calendar.current.component(.year, from: Date()) - 1

  /// The kinds that get a page of shelves; the rest stay a grid.
  static let pageKinds: [CatalogKind] = [.anime, .cartoons, .documentaries, .tvShows, .concerts, .standup]

  /// A kind page's shelves: the same cuts as the Series and Movies pages, narrowed to
  /// the kind. Series-only cuts (new episodes, followers) only where the kind has series.
  static func kindSections(_ kind: CatalogKind) -> [HomeSectionSpec] {
    func spec(_ slot: String, _ title: String, only types: [MediaType] = [],
              shortcut: MediaShortcut? = nil,
              _ build: (inout LibraryFilter) -> Void = { _ in }) -> HomeSectionSpec {
      var filter = LibraryFilter(sort: .recentlyAdded)
      if types.isEmpty {
        filter.kinds = [kind]
      } else {
        // A kind sends its own `type` and drops `contentTypes`: narrowed to some of its
        // types, the kind is spelled out as its genre and those types instead.
        filter.contentTypes = Set(types)
        if let genre = kind.genreID { filter.genreIDs = [genre] }
      }
      build(&filter)
      return HomeSectionSpec(id: "kind.\(kind.rawValue).\(slot)", title: title,
                             source: shortcut.map { HomeSectionSpec.Source.shortcut($0, filter) } ?? .filter(filter))
    }
    let seriesTypes = kind.types.filter { [.serial, .docuserial, .tvshow].contains($0) }
    let movieTypes = kind.types.filter { [.movie, .documovie, .concert].contains($0) }
    let mixed = !seriesTypes.isEmpty && !movieTypes.isEmpty
    var specs: [HomeSectionSpec] = [
      spec("new", "Новинки") { $0.sort = .recentlyAdded },
    ]
    if !seriesTypes.isEmpty {
      specs.append(spec("updated", "Недавно обновлённые", only: mixed ? seriesTypes : []) {
        $0.sort = .recentlyUpdated
      })
    }
    // No week / month / year cuts: kino.pub ignores `period` (2026-12-01, probed). What
    // is current comes from kino.pub's own «hot» list and from `year>=` last year.
    specs.append(spec("hot", "Горячее", shortcut: .hot))
    specs.append(spec("popular", "Популярное за два года") {
      $0.sort = .views
      $0.yearFrom = HomeCatalog.lastYear
    })
    if mixed {
      specs.append(spec("series", "Сериалы по подписчикам", only: seriesTypes) { $0.sort = .watchers })
      specs.append(spec("movies", "Популярные фильмы", only: movieTypes) { $0.sort = .views })
    } else if !seriesTypes.isEmpty {
      specs.append(spec("watchers", "По подписчикам") { $0.sort = .watchers })
    }
    specs += [
      spec("imdb", "Высокий рейтинг IMDb") { $0.sort = .imdbRating },
      spec("community", "Выбор Кинопаба") { $0.sort = .rating; $0.yearFrom = HomeCatalog.lastYear },
    ]
    return specs
  }

  /// Ordered, visible section specs for this catalog (`Watch Now`, `Movies`, or `Series`)
  /// according to `SectionVisibilityStore`, windowed by `visibleSectionLimit`.
  private var allVisibleSectionMetas: [HomeSectionMeta] {
    switch contentType {
    case .movie:
      return SectionVisibilityStore.shared.visibleMovieSections
    case .serial:
      return SectionVisibilityStore.shared.visibleSeriesSections
    default:
      return SectionVisibilityStore.shared.visibleHomeSections
    }
  }

  var activeHomeSections: [HomeSectionSpec] {
    if let kind { return Array(Self.kindSections(kind).prefix(visibleSectionLimit)) }
    return Array(allVisibleSections.prefix(visibleSectionLimit))
  }

  private var allVisibleSections: [HomeSectionSpec] {
    let own = allVisibleSectionMetas.compactMap { Self.homeSectionSpecsByID[$0.id] }
      .filter { !hidesAnime || !$0.isOfAnime }
    guard contentType == nil else { return own }
    let common: Set<String> = [Self.trailersRowID, Self.topBookmarksRowID]
    if service == .kinopub {
      return own.filter { !common.contains($0.id) }.map(Self.namedOnItsOwnPage)
    }
    // Home is every service's; Кинопаб's shelves are on its own page. Apple TV's top tabs
    // have no such page, so there they stay on Home, under the common rows.
    return Self.mixedSections + own.filter { common.contains($0.id) }
      + (Self.homeKeepsKinopubShelves ? own.filter { !common.contains($0.id) } : [])
  }

  /// Settings › «Скрыть аниме», except on the Anime page.
  private var hidesAnime: Bool { AnimeVisibility.isHidden && kind != .anime }

  /// A row's cards as the page may show them. The store keeps them all: the server's pages are
  /// counted by them, and the setting is obeyed at once, both ways.
  private func shownCards(_ key: RowKey) -> [MediaCard] {
    let cards = store.cards(key)
    return hidesAnime ? cards.filter { !AnimeVisibility.isAnime($0) } : cards
  }

  private static var homeKeepsKinopubShelves: Bool {
#if os(tvOS)
    TVNavigationStyle.current == .tabBar
#else
    false
#endif
  }

  /// The page is Кинопаб's own, so its shelves do not name it again (Sasha, 2026-12-25).
  static func namedOnItsOwnPage(_ spec: HomeSectionSpec) -> HomeSectionSpec {
    let titles = ["new-arrivals": "Недавно добавленные", "hot": "Горячие сериалы", "fresh": "Новинки"]
    guard let title = titles[spec.id] else { return spec }
    return HomeSectionSpec(id: spec.id, title: title, source: spec.source)
  }

  /// Home's rows after its own (`HomeFeed`); nil on every other page.
  let feed: HomeFeed?

  /// The page whole, skeletons included: its own rows, then the feed's.
  var pageRows: [MediaRow] { ownRows + (feed?.drawnRows ?? []) }
  /// Those with something in them.
  private var loadedRows: [MediaRow] { rows + (feed?.rows ?? []) }

  var hasMoreSections: Bool { hasMoreOwnSections || (hasFetched && feed?.hasMore == true) }

  private var hasMoreOwnSections: Bool {
    if showsServiceLists { return visibleSectionLimit < serviceLists.count }
    if let kind { return visibleSectionLimit < Self.kindSections(kind).count }
    return visibleSectionLimit < allVisibleSections.count
  }

  /// Shelves are asked for a few at a time as the page scrolls down to them (Sasha,
  /// 2026-12-01: not all at once, and no «show more» button; 2026-12-26: nor on Apple TV, where
  /// each press added rows above the button that kept the focus).
#if os(tvOS)
  static let sectionBatch = (first: 8, next: 4)
#else
  static let sectionBatch = (first: 4, next: 3)
#endif
  public private(set) var visibleSectionLimit: Int = HomeCatalog.sectionBatch.first
  public private(set) var liveChannels: [TVChannel] = []
  /// More shelves are on their way (`loadMoreSections`).
  private(set) var isRevealingSections = false
  /// The lazy foot under the last shelf is in view (iOS / macOS).
  @ObservationIgnored private var sectionsFootVisible = false

  func setSectionsFootVisible(_ visible: Bool) {
    sectionsFootVisible = visible
    if visible { loadMoreSections() }
  }

  /// The next few shelves, and more while the foot stays in view: a batch whose
  /// shelves are empty or off the iPhone (live TV) adds nothing that would push it away.
  func loadMoreSections() {
    guard hasMoreSections else { return }
    guard !isRevealingSections else {
      wantsMoreSections = true
      return
    }
    isRevealingSections = true
    revealTask?.cancel()
    revealGeneration += 1
    let generation = revealGeneration
    revealTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if self.revealGeneration == generation {
          self.isRevealingSections = false
          self.revealTask = nil
        }
      }
      var before: Int
      var pause = Self.shortestPause
      repeat {
        before = loadedRows.count
        if hasMoreOwnSections {
          visibleSectionLimit += Self.sectionBatch.next
          Logger.app.info("HomeCatalog: revealing shelves up to \(self.visibleSectionLimit)")
          await fetch()
        } else if let feed {
          guard await feed.loadNext(under: rows, besides: serviceListPaths, isGuest: isGuest,
                                    isSignedIn: authState.userState == .authorized,
                                    digitalOnly: digitalOnly) else {
            // Nothing answered. While the foot is looked at it asks again, more and more seldom.
            guard sectionsFootVisible, hasMoreSections else { break }
            try? await Task.sleep(for: pause)
            pause = min(pause * 2, Self.longestPause)
            continue
          }
          pause = Self.shortestPause
        }
        // Asks made before these rows came are answered by them.
        wantsMoreSections = false
        guard hasMoreSections, !Task.isCancelled else { break }
        // Let the new rows lay out, so the foot has moved off screen if they push it.
        try? await Task.sleep(for: .milliseconds(250))
      } while hasMoreSections && !Task.isCancelled && (sectionsFootVisible || wantsMoreSections || loadedRows.count == before)
    }
  }

  /// Rows near the page's end came on screen while the ones before them were being added.
  @ObservationIgnored private var wantsMoreSections = false
  private static let shortestPause: Swift.Duration = .seconds(3)
  private static let longestPause: Swift.Duration = .seconds(30)

  /// How many rows from the page's end the next ones are asked for.
  private static let rowsAhead = 3

  /// A row came near the screen: the next ones are asked for before the foot is seen.
  func rowAppeared(_ id: String) {
    guard loadedRows.suffix(Self.rowsAhead).contains(where: { $0.id == id }) else { return }
    loadMoreSections()
  }

  /// Typed Movies / Series catalogs have their own section lists and hero banner,
  /// while Continue Watching and Collections live on Watch Now (`contentType == nil`).
  var includesWatchNowExtras: Bool { contentType == nil && kind == nil && listPage == nil && service?.showsLists != true }
  /// Every catalog shows Continue Watching under its hero; the Movies and Series tabs
  /// only their own kind (Sasha, 2026-11-10: instead of the shortcut buttons there).
  /// Not on a kind's page: Continue Watching's cards don't say which kind they are.
  /// A service's page of lists has nothing to go on with either.
  var includesContinueWatching: Bool { kind == nil && listPage == nil && service?.showsLists != true }
  /// Without kino.pub the hero fronts the page's TMDB trending row (`guestBannerCards`),
  /// with «Инфо» for Play and the connect offer beside it (Sasha, 2026-12-03: the banner
  /// was missed on guest Home). A kind page has one only where TMDB lists the kind.
  var supportsHeroBanner: Bool {
    if listPage != nil { return false }
    if showsServiceLists { return kind.map(Self.guestKinds.contains) ?? true }
    return kind != nil || contentType == nil || contentType == .movie || contentType == .serial
  }

  nonisolated static let continueWatchingRowID = "continue-watching"

  // MARK: Hero banner pool

  /// Where the hero's titles come from (Sasha, 2026-11-10): the latest 4K releases, not a
  /// draw from the shelves (that drew Harry Potter and Wednesday again and again). Films
  /// by date added, series by their last new episode; Home mixes the two, the Movies and
  /// Series tabs take their own. Kept in the store under their own keys, never shown as
  /// a shelf.
  ///
  /// `trending` (Sasha, 2026-11-30): TMDB's trending of the week that kino.pub has, ahead
  /// of the 4K lists — a film he waited for sat deep in «Новинки» and he only learned it
  /// was there from soap4.me. Only what is new on kino.pub (`isCurrent`): a summer hit stays
  /// in TMDB's chart for months. The 4K lists fill what it leaves. Off with
  /// `FeatureFlag.homeHeroTrending`.
  enum HeroSource: String, CaseIterable, Sendable {
    // One key a chart: Home, Movies and Series shared one until 2026-12-25, so whichever page
    // loaded first gave its titles to the other two («Рэй Ганн», a film, led Series). Not
    // `hero-tmdb-trending`, `hero-current-trending` or `hero-trending-all|movie|tv`: the store
    // holds those old charts (the last three in the week's order).
    case trending = "hero-trending-today-all"
    case trendingMovies = "hero-trending-today-movie"
    case trendingSeries = "hero-trending-today-tv"
    case movies = "hero-4k-movies"
    case series = "hero-4k-series"
    // A kind page's hero: what of the kind is out now (`currentLists`), any quality. Not
    // `hero-kind-…`: the store holds the all-time lists those keys drew until 2026-12-22.
    case anime = "hero-now-anime"
    case cartoons = "hero-now-cartoons"
    case documentaries = "hero-now-documentaries"
    case tvShows = "hero-now-tvShows"
    case concerts = "hero-now-concerts"
    case standup = "hero-now-standup"

    init?(kind: CatalogKind) {
      self.init(rawValue: "hero-now-\(kind.rawValue)")
    }

    var kind: CatalogKind? {
      guard rawValue.hasPrefix("hero-now-") else { return nil }
      return CatalogKind(rawValue: String(rawValue.dropFirst("hero-now-".count)))
    }

    /// The TMDB chart behind a trending source; nil for the rest.
    var trendingKind: CatalogTitlesClient.TrendingKind? {
      switch self {
      case .trending: return .all
      case .trendingMovies: return .movie
      case .trendingSeries: return .tv
      default: return nil
      }
    }

    /// The picture comes from the worker by IMDb id, not kino.pub's wide still: trending
    /// and the kinds (anime and documentaries seldom have kino.pub wide art).
    /// Concerts too: kino.pub's concerts have no IMDb id for the worker to find art by, so
    /// their hero shows kino.pub's own wide still.
    var needsKinopubWide: Bool { self == .movies || self == .series || self == .concerts }

    var filter: LibraryFilter {
      if let kind {
        // Most watched of what kino.pub added lately. `period=month` stood here, which
        // kino.pub ignores (`LibraryFilter.createdWithinDays`): the hero was the kind's
        // all-time list, the same old anime for a year (Sasha, 2026-12-22).
        var filter = LibraryFilter(sort: .views)
        filter.kinds = [kind]
        filter.createdWithinDays = 180
        // An old concert or special newly added is still news; an old anime is not.
        if kind != .concerts, kind != .standup { filter.yearFrom = HomeCatalog.lastYear }
        return filter
      }
      var filter: LibraryFilter
      switch self {
      case .trending, .trendingMovies, .trendingSeries:
        // Not a kino.pub list: `fetchTrendingHeroItems`.
        filter = LibraryFilter(sort: .recentlyAdded)
      case .movies:
        filter = LibraryFilter(sort: .recentlyAdded)
        filter.contentTypes = [.movie, .documovie]
      case .series:
        filter = LibraryFilter(sort: .recentlyUpdated)
        filter.contentTypes = [.serial, .docuserial]
      default:
        filter = LibraryFilter(sort: .recentlyAdded)
      }
      filter.minimumQuality = .uhd4K
      return filter
    }
  }

  /// The charts of what is out now behind a kind page's hero, taken in turns; empty for
  /// the kinds no other service lists (concerts, stand-up), which stay with `HeroSource.filter`.
  /// Anime: this season's most followed on MyAnimeList (the worker's `lists/mal/season`),
  /// then the year's films. The rest: TMDB's popular of the last twelve months.
  static func currentLists(_ kind: CatalogKind, now: Date = Date()) -> [String] {
    let today = guestDay(now)
    let yearAgo = guestDay(now.addingTimeInterval(-365 * 86_400))
    let popular = "sort_by=popularity.desc"
    let films = "primary_release_date.gte=\(yearAgo)&primary_release_date.lte=\(today)&\(popular)"
    let shows = "first_air_date.gte=\(yearAgo)&first_air_date.lte=\(today)&\(popular)"
    switch kind {
    case .anime:
      return ["v1/lists/mal/season", "discover/movie?with_genres=16&with_original_language=ja&\(films)"]
    case .cartoons:
      return ["discover/movie?with_genres=16&without_keywords=210024&\(films)",
              "discover/tv?with_genres=16&without_keywords=210024&\(shows)"]
    case .documentaries:
      return ["discover/tv?with_genres=99&\(shows)", "discover/movie?with_genres=99&\(films)"]
    case .tvShows:
      return ["discover/tv?with_genres=10764%7C10767&\(shows)"]
    default:
      return []
    }
  }

  /// Hero sources of this catalog.
  var heroSources: [HeroSource] {
    if let kind { return HeroSource(kind: kind).map { [$0] } ?? [] }
    // The chart is Home's; Кинопаб's page opens with what is new on Кинопаб itself.
    return Self.heroSources(contentType: contentType,
                            trending: FeatureFlags.homeHeroTrendingEnabled && service == nil)
  }

  /// Home, Movies and Series: the page's own chart ahead of its own 4K lists.
  nonisolated static func heroSources(contentType: MediaType?, trending: Bool) -> [HeroSource] {
    switch contentType {
    case .movie: return (trending ? [.trendingMovies] : []) + [.movies]
    case .serial: return (trending ? [.trendingSeries] : []) + [.series]
    default: return (trending ? [.trending] : []) + [.movies, .series]
    }
  }

  /// A title the hero may show: it has an IMDb id (the worker finds its art by it), is
  /// no concert (but on the Concerts page), and is recent — a film at most two years old, a series at most six and
  /// still running. Whether the viewer follows, bookmarked or finished it does not
  /// matter: a series watched to the end may be getting new episodes now.
  nonisolated static func isHeroWorthy(_ item: MediaItem, source: HeroSource,
                                       year now: Int = Calendar.current.component(.year, from: Date())) -> Bool {
    // The Concerts page's own hero: its most watched concerts this month, by kino.pub's wide
    // still (`needsKinopubWide`). It drew its skeleton and then nothing, because every
    // concert failed the IMDb test below (Sasha, 2026-12-06).
    if source == .concerts { return item.type == MediaType.concert.rawValue }
    guard let imdb = item.imdb, imdb > 0, item.type != MediaType.concert.rawValue else { return false }
    switch source {
    case .trending, .trendingMovies, .trendingSeries:
      // What is old in the chart is dropped by `isCurrent`, by date and not by year.
      return true
    case .movies:
      return item.year >= now - 2
    case .series:
      return item.year >= now - 6 && !item.finished
    default:
      // A kind's current charts, or the lately added: the list itself is what is recent.
      return true
    }
  }

  /// New on kino.pub: a film of this year or last that came in the last 30 days, a series
  /// with an episode in the last 14 (`updated_at`), whatever its age. TMDB's weekly trending
  /// kept July's «Человек-паук» and «Одиссея» in the banner in December, months after
  /// kino.pub had them (Sasha, 2026-12-23: «старье»). A card without dates passes.
  nonisolated static func isCurrent(_ item: MediaItem, now: Date = Date()) -> Bool {
    let isSeries = item.isEpisodicType
    let stamp = isSeries ? item.updatedAt : item.createdAt
    if !isSeries, item.year > 0, item.year < Calendar.current.component(.year, from: now) - 1 { return false }
    guard stamp > 0 else { return true }
    let days: TimeInterval = isSeries ? 14 : 30
    return now.timeIntervalSince1970 - TimeInterval(stamp) <= days * 86_400
  }

  /// The banner's titles, picked from the week's chart, with today's most watched first
  /// (`today`: TMDB's trending of the day). What today's chart lacks follows in the order
  /// it came. The week's chart kept «Рэй Ганн» ahead of «Гарри Поттер» on the day the
  /// series began (Sasha, 2026-12-25).
  nonisolated static func todaysOrder<T>(_ items: [T], today: [String], key: (T) -> String?) -> [T] {
    let ranks = Dictionary(today.enumerated().map { ($1, $0) }, uniquingKeysWith: min)
    return items.enumerated()
      .map { (rank: key($1).flatMap { ranks[$0] } ?? .max, place: $0, item: $1) }
      .sorted { ($0.rank, $0.place) < ($1.rank, $1.place) }
      .map(\.item)
  }

  /// A banner drawn from a chart this old gives way to the new one (`refreshBannerCards`).
  /// Six hours, not a day: opened once a day, the app showed yesterday's order all through
  /// a premiere (Sasha, 2026-12-25).
  nonisolated static func isBannerOutdated(drawnFrom drawn: Date?, latest: Date?) -> Bool {
    guard let drawn, let latest else { return false }
    return latest.timeIntervalSince(drawn) > 6 * 3600
  }

  /// The hero shows six and draws them once per launch from the head of each list
  /// (`refreshBannerCards`: newest first, a film and a series in turns), so titles past
  /// the first few per source are never shown. It used to ask for 50 per source
  /// (~100 KB each, more than all the shelves together) and kept 78 of them for six
  /// slots (Sasha, 2026-11-29). Now a small page, and another one only when the filter
  /// left fewer than six — an old-titles-only page, or a tab with a single source.
  private static let heroPageSize = 12
  private static let heroWanted = 6
  private static let heroMaxPages = 3

  private func fetchHeroItems(_ source: HeroSource) async throws -> [RowItem] {
    if let chart = source.trendingKind { return try await fetchTrendingHeroItems(chart, source: source) }
    if let kind = source.kind {
      let current = await fetchCurrentHeroItems(kind, source: source)
      // Too few on kino.pub, or the worker away: kino.pub's own list of the lately added.
      if current.count >= Self.heroWanted { return current.map(Self.item(for:)) }
      let own = (try? await fetchListedHeroItems(source)) ?? []
      if current.isEmpty, own.isEmpty { throw URLError(.badServerResponse) }
      var seen = Set(current.map(\.id))
      return (current + own.filter { seen.insert($0.id).inserted }).map(Self.item(for:))
    }
    return try await fetchListedHeroItems(source).map(Self.item(for:))
  }

  /// A kind's current titles (`currentLists`) that kino.pub has, in the charts' order.
  private func fetchCurrentHeroItems(_ kind: CatalogKind, source: HeroSource) async -> [MediaItem] {
    let paths = Self.currentLists(kind)
    guard !paths.isEmpty, let lookup = metadataService.catalogTitles else { return [] }
    let charts = await withTaskGroup(of: (Int, [Int]).self) { group in
      for (index, path) in paths.enumerated() {
        group.addTask {
          // Our rows say which kino.pub card a title is (`CatalogRow.sources`).
          (index, Self.newestFirst(await lookup.tmdbList(path) ?? [], year: \.year)
            .compactMap { $0.row?.sources.kinopub })
        }
      }
      var out = [[Int]](repeating: [], count: paths.count)
      for await (index, ids) in group { out[index] = ids }
      return out
    }
    return await kinopubItems(Self.inTurns(charts), source: source)
  }

  /// What began this year or last ahead of the rest, each part in the list's own order: a
  /// season's chart also holds new seasons of old series, and a banner of those reads as
  /// old (Sasha, 2026-12-22).
  nonisolated static func newestFirst<T>(_ items: [T], year: (T) -> Int?, now: Date = Date()) -> [T] {
    let since = Calendar.current.component(.year, from: now) - 1
    return items.filter { (year($0) ?? 0) >= since } + items.filter { (year($0) ?? 0) < since }
  }

  /// The lists' ids one from each in turn, every id once.
  nonisolated static func inTurns(_ lists: [[Int]]) -> [Int] {
    var seen = Set<Int>()
    return (0..<(lists.map(\.count).max() ?? 0)).flatMap { index in
      lists.compactMap { index < $0.count ? $0[index] : nil }
    }.filter { seen.insert($0).inserted }
  }

  private func fetchListedHeroItems(_ source: HeroSource) async throws -> [MediaItem] {
    var worthy: [MediaItem] = []
    var page = 1
    while true {
      let data = try await itemsService.fetchItems(filter: source.filter, page: page == 1 ? nil : page,
                                                   perPage: Self.heroPageSize)
      worthy += data.items.filter { Self.isHeroWorthy($0, source: source) }
      let total = data.pagination.total
      guard (hidesAnime ? worthy.filter { !AnimeVisibility.isAnime($0) } : worthy).count < Self.heroWanted, page < min(total, Self.heroMaxPages), !data.items.isEmpty
      else { break }
      page += 1
    }
    return worthy
  }

  /// How many trending titles are looked up on kino.pub at a time: the six slots and a few
  /// spare for the ones `isHeroWorthy` and `isCurrent` drop. A second lot only when the
  /// first left fewer than six.
  private static let trendingDetails = 9
  private static let trendingLots = 2

  /// TMDB's trending of the week on kino.pub, today's most watched first (`trendingOnKinopub`
  /// and `trendingToday`: four worker calls, edge-cached), then each title's kino.pub card without links — kino.pub
  /// has no listing by ids. Kept for `RowKey.heroTrendingTTL`, and a card already held
  /// (`ListedItemCache`) is not asked again: only titles new to the chart are looked up.
  private func fetchTrendingHeroItems(_ chart: CatalogTitlesClient.TrendingKind,
                                      source: HeroSource) async throws -> [RowItem] {
    guard let lookup = metadataService.catalogTitles else { throw URLError(.cannotConnectToHost) }
    async let todaysChart = lookup.trendingToday(chart)
    guard let titles = await lookup.trendingOnKinopub(chart) else { throw URLError(.cannotConnectToHost) }
    var seen = Set<Int>()
    let ids = titles.compactMap(\.kinopubIDs.first).filter { seen.insert($0).inserted }
    // The list already carries each title's worker numbers: the details below wear them.
    WorkerTitles.remember(titles)
    logBanner("trending \(chart.rawValue): \(titles.count) on kino.pub")
    var current: [MediaItem] = []
    var answered = false
    for lot in 0..<Self.trendingLots where current.count < Self.heroWanted {
      let next = Array(ids.dropFirst(lot * Self.trendingDetails).prefix(Self.trendingDetails))
      guard !next.isEmpty else { break }
      let worthy = await kinopubItems(next, source: source)
      answered = answered || !worthy.isEmpty
      current += worthy.filter { Self.isCurrent($0) }
    }
    // Nothing new in the chart is an answer (the 4K lists fill the banner); no card at all
    // is kino.pub not answering.
    if !answered, !ids.isEmpty { throw URLError(.badServerResponse) }
    logBanner("trending \(chart.rawValue): \(current.count) new on kino.pub")
    // The week picks the six, the day puts them in order: no answer leaves the week's.
    let keys = Dictionary(titles.compactMap { title in title.kinopubIDs.first.map { ($0, title.query) } },
                          uniquingKeysWith: { first, _ in first })
    let today = (await todaysChart ?? []).map { "tmdb:\($0)" }
    let shown = Self.todaysOrder(Array(current.prefix(Self.heroWanted)), today: today) { keys[$0.id] }
    return (shown + current.dropFirst(Self.heroWanted)).map(Self.item(for:))
  }

  /// The kino.pub cards of a chart's first titles, in its order, those the hero may show.
  private func kinopubItems(_ ids: [Int], source: HeroSource) async -> [MediaItem] {
    let wanted = Array(ids.prefix(Self.trendingDetails))
    // A title's card the app already holds — last time's banner, a shelf, search — is not
    // asked again: the banner reads only its name, year and ids (Sasha, 2026-12-20: nine
    // `/v1/items` at a launch with nothing but What's New on screen).
    var heldItems: [Int: MediaItem] = [:]
    for (index, id) in wanted.enumerated() {
      guard let held = ListedItemCache.shared.item(id: id) else { continue }
      // A series' last episode is as old as the held card: asked again before it is dropped.
      if source.trendingKind != nil, held.isEpisodicType, !Self.isCurrent(held) { continue }
      heldItems[index] = WorkerTitles.known(held)
    }
    let held = heldItems
    logBanner("\(source.rawValue): looking up \(wanted.count - held.count) of \(wanted.count)")
    let items = await withTaskGroup(of: (Int, MediaItem?).self) { group in
      for (index, id) in wanted.enumerated() where held[index] == nil {
        group.addTask { [itemsService] in
          (index, try? await itemsService.fetchDetails(for: String(id), excludeLinks: true).item)
        }
      }
      var fetched = held
      for await (index, item) in group {
        if let item { fetched[index] = item }
      }
      return fetched
    }
    return wanted.indices.compactMap { items[$0] }.filter { Self.isHeroWorthy($0, source: source) }
  }

  static let collectionsRowID = "collections"
  static let liveTVRowID = "live-tv"
  nonisolated static let topBookmarksRowID = "top-bookmarks"
  /// «Трейлеры и тизеры», signed in and without kino.pub alike.
  nonisolated static let trailersRowID = "trailers"
  nonisolated static let trailersPath = "v1/lists/trailers/upcoming"

  /// How far a horizontal shelf has been paged, per row id.
  ///
  /// Home rows used to be one page each, forever: `fetch(… page: nil)` and the
  /// `pagination` block thrown away. This is the state that was missing — without it
  /// there is nowhere to record "page 3 of 40" or "a request is already in flight",
  /// and a near-end signal has nothing to act on.
  private struct PageCursor {
    var loaded: Int
    var total: Int
    var isLoading = false
    var didFail = false
    /// When the store's copy of the row got its page 1 (`ContentStore.fetchedAt`). A
    /// different value there means the row was put back to page 1 under this cursor —
    /// by a refresh, or by another Home that shares the store — and «page `loaded` + 1»
    /// no longer follows what is on screen: appended to a fresh page 1 it left a gap of
    /// every page between (Sasha, 2026-12-13). Nil for guest rows, which the store
    /// does not hold.
    var pageOneAt: Date?

    var hasMore: Bool { loaded < total }
  }

  /// `total` from a page 1 that has just been fetched, kept for the cursor that is
  /// rebuilt once the store holds that page (`reconcileCursor`).
  @ObservationIgnored private var freshPageTotals: [String: Int] = [:]

  /// A shelf redraws its tail tile when paging starts, fails or runs out — the
  /// cursor was private state until it had something to say on screen.
  private var cursors: [String: PageCursor] = [:]

  /// What the shelf for `rowID` should be showing at its trailing edge.
  func paginationState(rowID: String, loadedCount: Int) -> PaginationState {
    if let feed, feed.owns(rowID) { return feed.paginationState(rowID: rowID, loadedCount: loadedCount) }
    guard rowID != Self.continueWatchingRowID, let cursor = cursors[rowID] else {
      // Continue Watching is not paginated, so it is never mid-load and never "all of
      // it" — it is simply a list.
      return .idle
    }
    if cursor.isLoading { return PaginationState(phase: .loading, loadedCount: loadedCount) }
    if cursor.didFail { return PaginationState(phase: .failed, loadedCount: loadedCount) }
    if !cursor.hasMore { return PaginationState(phase: .complete, loadedCount: loadedCount) }
    return .idle
  }

  /// The tail tile's retry. Clears the failure so `loadMore` stops declining.
  func retryPagination(rowID: String) {
    if let feed, feed.owns(rowID) { return feed.retry(rowID: rowID) }
    cursors[rowID]?.didFail = false
    loadMore(rowID: rowID)
  }

  /// Empty until the first fetch lands — the screen shows a spinner rather than
  /// stand-in artwork, the way the Apple TV app waits.
  public private(set) var rows: [MediaRow] = []
  /// Up to six banner cards: the latest 4K releases (`HeroSource`).
  public private(set) var bannerCards: [MediaCard] = [] {
    didSet { resolveBannerImages() }
  }
  /// What each banner title's Play button says, when this device has played it: the
  /// detail page's own Play (`MediaActionCatalog.play`) over the payload the player kept
  /// with its positions laid on it. No entry = plain Play. The banner asks the server
  /// for nothing beyond the shelves (Sasha, 2026-10-30).
  public private(set) var bannerPlay: [Int: MediaActionAppearance] = [:]
  /// Title logos for the banner cards, by card id: the worker's logo URL, whose 404 is
  /// the confirmed miss. ``.missing`` only when no worker is configured.
  public private(set) var bannerLogos: [Int: TitleLogoResolution] = [:]
  /// The worker's textless wide frame per banner card, by card id. Kept apart from the
  /// card so its own kino.pub still stays the fallback behind the worker's 404.
  public private(set) var bannerBackdrops: [Int: URL] = [:]
  public private(set) var isLoaded: Bool = false
  /// No kino.pub session, or it does not answer and the page has nothing of its to show
  /// (`wantsGuestPage`): the page shows TMDB's lists (`fetchGuestRows`). Set from the
  /// first frame, so the hero's skeleton never shows on a page that will have no hero.
  private(set) var isGuest = false

  /// The page is built from TMDB's, MyAnimeList's and TheTVDB's lists: no kino.pub session,
  /// or the viewer chose them for Movies, Series and the kinds (`ServiceListStore`). Home of
  /// a signed-in viewer is always kino.pub's.
  var showsServiceLists: Bool {
    isGuest || listPage != nil || service?.showsLists == true || (ServiceListStore.shared.replacesKinopub && !includesWatchNowExtras
                && (kind.map(Self.guestKinds.contains) ?? true))
  }
  /// The first fetch has come back from the network, not just the cache. Until then an
  /// empty banner is one still on its way: Home draws the hero's skeleton in its place.
  public private(set) var hasFetched: Bool = false
  /// Where the page was scrolled to, for coming back to the section.
  let scrollMemory = ScrollMemory()
  /// True when every shelf failed and there is nothing cached to show — the view
  /// swaps the blank screen for a retry state. Cached rows always win over this flag.
  public private(set) var loadFailed: Bool = false
  /// The failure behind `loadFailed`, so the retry state can say what actually went
  /// wrong (an expired session is not a connection problem).
  public private(set) var loadError: Error?

  @ObservationIgnored private var authState: AuthState
  @ObservationIgnored private var errorHandler: ErrorHandler
  @ObservationIgnored private var itemsService: VideoContentService
  @ObservationIgnored private var actionsService: UserActionsService
  @ObservationIgnored private var collectionsService: CollectionsService
  @ObservationIgnored private var store: ContentStore
  @ObservationIgnored private var localProgressStore: LocalWatchProgressStore
  @ObservationIgnored private let metadataService: MetadataService
  /// When the trending chart behind the banner on screen was read (`isBannerOutdated`).
  @ObservationIgnored private var bannerChartAt: Date?
  /// Banner cards whose images were already set up.
  @ObservationIgnored private var bannerLookups: Set<Int> = []

  /// The banner's trailer (`HomeHeroTrailer`), made the first time the page asks — never
  /// with the flag off. TVOE first; kino.pub's own trailer from the title's details
  /// (links left out) only when TVOE has none, once per title per launch.
  /// `@ObservationIgnored`: `@Observable` turns a tracked stored property into a
  /// computed one, and `lazy` cannot live on a computed property.
  @ObservationIgnored
  lazy var heroTrailer: HomeHeroTrailer = {
    let trailer = HomeHeroTrailer()
    trailer.resolve = { [weak self] cardID in
      guard let self, let card = self.bannerCards.first(where: { $0.id == cardID }) else { return nil }
      let stream = await self.bannerTrailerURL(itemID: card.itemID)
      if let stream { KnownTrailers.shared.note(stream, itemID: card.itemID) }
      return stream
    }
    trailer.titleFor = { [weak self] cardID in
      self?.bannerCards.first(where: { $0.id == cardID })?.title ?? ""
    }
    return trailer
  }()
  @ObservationIgnored private var bannerTrailers: [Int: HeroTrailerStream?] = [:]

  /// Plays the trailers' row (`\.railVideo`), on the same one player as the banner.
  /// `@ObservationIgnored`: same `lazy` rule as `heroTrailer`.
  @ObservationIgnored
  lazy var rowTrailer: HomeHeroTrailer = {
    Self.trailerPlayer(metadata: metadataService) { [weak self] in self?.shownTrailer($0) }
  }()

  /// Plays the cards of the trailers' row, or of its page (`TrailersListView`), over their stills.
  static func trailerPlayer(metadata: MetadataService,
                            card: @escaping @MainActor (Int) -> MediaCard?) -> HomeHeroTrailer {
    let trailer = HomeHeroTrailer(leadIn: .zero)
    trailer.model.followsSessionSound = false
    trailer.resolve = { cardID in
      guard let shown = card(cardID), let asked = shown.trailer else { return nil }
      let stream = await HeroTrailerSource.stream(tmdbKey: asked.tmdbKey, season: asked.season, metadata: metadata)
      if let stream { KnownTrailers.shared.note(stream, itemID: shown.itemID) }
      return stream
    }
    trailer.titleFor = { card($0)?.title ?? "" }
    return trailer
  }

  private func shownTrailer(_ id: Int) -> MediaCard? {
    rows.first { $0.id == Self.trailersRowID }?.cards.first { $0.id == id }
  }

  private func bannerTrailerURL(itemID: Int) async -> HeroTrailerStream? {
    // ivi's links expire within hours: those are asked again (the client keeps them 30 min).
    if let known = bannerTrailers[itemID], known?.expires != true { return known }
    // A TMDB title on the guest hero: TVOE's open stream by its TMDB id (Sasha, 2026-12-10);
    // kino.pub's own trailer needs an account.
    if let external = ExternalTitle(itemID: itemID) {
      let url = await HeroTrailerSource.stream(tmdbKey: external.tmdbKey, metadata: metadataService)
      if url != nil { bannerTrailers[itemID] = url }
      return url
    }
    if let tvoe = await HeroTrailerSource.stream(kinopubID: itemID, kinopubTrailer: nil, metadata: metadataService) {
      bannerTrailers[itemID] = tvoe
      return tvoe
    }
    // Only an answer is remembered: a failed request is asked again next time.
    guard let details = try? await itemsService.fetchDetails(for: String(itemID), excludeLinks: true) else {
      return nil
    }
    let url = details.item.trailerURL.map { HeroTrailerStream(url: $0) }
    bannerTrailers[itemID] = url
    return url
  }
  @ObservationIgnored private var bag = Set<AnyCancellable>()
  /// Local progress changed while the player was up; repainted when it closes.
  @ObservationIgnored private var needsProgressRepaint = false
  /// The in-flight page fetch. A newer reload cancels it so a late answer cannot
  /// paint over the shelves the reload asked for.
  @ObservationIgnored private var fetchTask: Task<Void, Never>?
  /// Bumped when `refresh` / a section change supersedes the fetch that is out.
  @ObservationIgnored private var fetchGeneration = 0
  /// What decides which rows a fetch asks for.
  private struct FetchInputs: Equatable {
    let isGuest: Bool
    let sections: Int
  }
  /// Those of the fetch that is out.
  @ObservationIgnored private var fetchInputs: FetchInputs?
  @ObservationIgnored private var revealTask: Task<Void, Never>?
  @ObservationIgnored private var revealGeneration = 0
  @ObservationIgnored private var continueWatchingTask: Task<Void, Never>?
  @ObservationIgnored private var pageTasks: [String: Task<Void, Never>] = [:]
  /// Fire-and-forget work from Combine sinks and card actions. Cancelled on teardown.
  @ObservationIgnored private var spawnedTasks: [UUID: Task<Void, Never>] = [:]

  init(itemsService: VideoContentService,
       authState: AuthState,
       errorHandler: ErrorHandler,
       actionsService: UserActionsService = AppContext.shared.actionsService,
       collectionsService: CollectionsService = AppContext.shared.collectionsService,
       store: ContentStore = AppContext.shared.contentStore,
       localProgressStore: LocalWatchProgressStore = AppContext.shared.localProgressStore,
       metadataService: MetadataService = AppContext.shared.metadataService,
       contentType: MediaType? = nil,
       kind: CatalogKind? = nil,
       listPage: ListPage? = nil,
       service: ServicePage? = nil,
       watchesHome: Bool = true) {
    self.itemsService = itemsService
    self.authState = authState
    self.errorHandler = errorHandler
    self.actionsService = actionsService
    self.collectionsService = collectionsService
    self.store = store
    self.localProgressStore = localProgressStore
    self.metadataService = metadataService
    self.contentType = contentType
    self.kind = kind
    self.listPage = listPage
    self.service = service
    // Home, Movies and Series never end; a kind's, a service's and a list's page is that kind's whole.
    feed = [nil, .movie, .serial].contains(contentType) && kind == nil && listPage == nil && service == nil && watchesHome
      ? HomeFeed(metadata: metadataService, contentService: itemsService, store: store, contentType: contentType) : nil
    self.isGuest = authState.userState != .authorized
    // Signed out under a mounted page (the shell stays now): the guest page replaces
    // kino.pub's rows, so the last account's shelves are not left showing.
    authState.$userState
      .removeDuplicates()
      .dropFirst()
      .filter { $0 != .authorized }
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        guard !self.isGuest else {
          // The lists are up already, while Кинопаб did not answer: only its row goes.
          self.subscribeForAuth()
          self.assembleRows()
          return
        }
        // The account's fetch still out would put its rows back.
        self.supersedeFetch()
        self.spawn { await self.fetch() }
      }
      .store(in: &bag)
    // Кинопаб stopped answering, or answers again.
    authState.$isKinopubOut
      .removeDuplicates()
      .dropFirst()
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self, self.wantsGuestPage != self.isGuest else { return }
        self.supersedeFetch()
        // Not waited for, as `fetch` does: it may hang on for as long as its slowest request
        // (40 s, 2026-12-26), and what it still brings is dropped by its generation.
        self.fetchTask = nil
        // Nor may the shelves being added: they held our lists' endless feed back meanwhile.
        self.cancelReveal()
        self.spawn { await self.fetch() }
      }
      .store(in: &bag)
    guard watchesHome else { return }
    NotificationCenter.default.publisher(for: .localWatchProgressDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        // The player writes progress every few seconds; Home is under it and nobody
        // sees the rows. Rebuilding them then re-rendered the whole page per tick
        // (`[HomeBanner] pool=…` over a full-screen video, Sasha, 2026-11-23). Repaint
        // once when the player goes away.
        guard PlaybackSession.shared.currentManager == nil else {
          self.needsProgressRepaint = true
          return
        }
        self.assembleRows()
        self.repaintBannerPlay()
      }
      .store(in: &bag)
    PlaybackSession.shared.managerChanges
      .receive(on: RunLoop.main)
      .sink { [weak self] manager in
        guard let self, manager == nil, self.needsProgressRepaint else { return }
        self.needsProgressRepaint = false
        self.assembleRows()
        self.repaintBannerPlay()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .contentStoreDidInvalidateWatch)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        // Progress ticks used to invalidate Library watch rows and post this; Home
        // must not re-fetch watching/history/bookmarks while a film is playing.
        guard PlaybackSession.shared.currentManager == nil else { return }
        self?.spawnContinueWatchingRefresh()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .titlesNamedLate)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.assembleRows() }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .continueWatchingReplaced)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        // The «Продолжить» page loaded the list afresh and wrote its head to the store.
        guard let self else { return }
        guard PlaybackSession.shared.currentManager == nil else {
          self.needsProgressRepaint = true
          return
        }
        self.assembleRows()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .continueWatchingCardRemoved)
      .receive(on: RunLoop.main)
      .sink { [weak self] note in
        // A card menu anywhere (this row, the «Продолжить» page) took a card off: repaint
        // from the store, no request. Only when this row shows it — one re-render, not one
        // per catalog.
        guard let self,
              let id = note.userInfo?[ContentStore.removedCardIDKey] as? Int,
              self.rows.first(where: { $0.id == Self.continueWatchingRowID })?
                .cards.contains(where: { $0.id == id }) == true else { return }
        self.assembleRows()
      }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: .homeSectionsConfigurationDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in
        guard let self else { return }
        self.store.invalidate(family: .catalog)
        self.cursors.removeAll()
        self.forgetMixTails()
        self.assembleRows()
        self.supersedeFetch()
        self.spawn { await self.fetch() }
      }
      .store(in: &bag)
    if isHome {
      // A service ticked or unticked in the menu joins or leaves the common rows.
      SectionVisibilityStore.shared.$sidebarPlaceVisibility
        .dropFirst()
        .removeDuplicates()
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
          guard let self else { return }
          self.forgetMixTails()
          self.supersedeFetch()
          self.spawn { await self.fetch() }
        }
        .store(in: &bag)
    }
    NotificationCenter.default.publisher(for: .serviceListsDidChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.applyServiceListChoice() }
      .store(in: &bag)
    NotificationCenter.default.publisher(for: AnimeVisibility.didChange)
      .receive(on: RunLoop.main)
      .sink { [weak self] _ in self?.applyAnimeVisibility() }
      .store(in: &bag)
#if os(tvOS)
    // A title added to or taken out of the local «Закладки» (here, or on another device
    // through iCloud) reaches the guest Top Shelf without waiting for the next Home fetch.
    if includesWatchNowExtras {
      LocalBookmarkStore.shared.$records
        .dropFirst()
        .debounce(for: .seconds(1), scheduler: RunLoop.main)
        .sink { [weak self] _ in self?.publishGuestTopShelf() }
        .store(in: &bag)
      // The cover language (Settings or another device through iCloud) changes every
      // picture URL; the shelf kept the old ones until the next Home fetch (Sasha, 2026-12-20).
      NotificationCenter.default.publisher(for: CoverArtworkPreferences.didChange)
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.assembleRows() }
        .store(in: &bag)
    }
#endif
  }

  isolated deinit {
    cancelOutstandingWork()
  }

  /// Starts unstructured work and keeps the handle so teardown can cancel it.
  private func spawn(_ work: @escaping @MainActor () async -> Void) {
    let id = UUID()
    spawnedTasks[id] = Task { @MainActor [weak self] in
      await work()
      self?.spawnedTasks[id] = nil
    }
  }

  private func spawnContinueWatchingRefresh() {
    continueWatchingTask?.cancel()
    continueWatchingTask = Task { [weak self] in
      await self?.refreshContinueWatching()
      self?.continueWatchingTask = nil
    }
  }

  /// A reload or a section change: the fetch that is out is stale.
  private func supersedeFetch() {
    fetchGeneration += 1
    fetchTask?.cancel()
  }

  /// The shelves being added wait for a fetch that is given up: the next ask starts anew.
  private func cancelReveal() {
    revealGeneration += 1
    revealTask?.cancel()
    revealTask = nil
    isRevealingSections = false
  }

  /// Reload and teardown. Card actions (`hide` / `toggleWatched`) finish unless
  /// the catalog itself is going away (`cancelOutstandingWork`).
  private func cancelReloadableWork() {
    supersedeFetch()
    cancelReveal()
    continueWatchingTask?.cancel()
    continueWatchingTask = nil
    for task in pageTasks.values { task.cancel() }
    pageTasks.removeAll()
    for id in cursors.keys { cursors[id]?.isLoading = false }
  }

  private func cancelOutstandingWork() {
    cancelReloadableWork()
    for task in spawnedTasks.values { task.cancel() }
    spawnedTasks.removeAll()
  }

  /// A shelf or hero list that failed last time is asked again even inside its TTL,
  /// so a blip does not leave a hole until pull-to-refresh.
  private func refreshStoredRow(_ key: RowKey,
                                fetch: @escaping @Sendable () async throws -> [RowItem]) async {
    if store.lastError(key) != nil {
      await store.refresh(key, fetch: fetch)
    } else {
      await store.refreshIfStale(key, fetch: fetch)
    }
  }

  /// True when a visible shelf, the hero pool, or the whole page failed and a later
  /// `fetch()` should try again — Home's appear path uses this because `.task` does
  /// not re-run on return.
  var hasFailedLoads: Bool {
    if loadFailed { return true }
    if showsServiceLists {
      return loadFailed || !failedGuestListIDs.isEmpty
    }
    if supportsHeroBanner, FeatureFlags.homeBannerEnabled {
      for source in heroSources where store.lastError(.homeSection(source.rawValue)) != nil {
        return true
      }
    }
    for spec in activeHomeSections {
      switch spec.source {
      case .filter, .shortcut, .topBookmarks:
        if store.lastError(.homeSection(spec.id)) != nil { return true }
      case .collections:
        if store.lastError(.collections) != nil { return true }
      case .mixed(let mix):
        if mixHasFailed.contains(mix) || store.lastError(.homeSection(mix.kinopubSection)) != nil { return true }
      case .liveTV, .trailers:
        break
      }
    }
    if includesContinueWatching, store.lastError(.continueWatching) != nil { return true }
    return false
  }

  /// Paints whatever's cached immediately (instant on a warm cache, still empty on a
  /// cold one — same first-launch behaviour as before), then refreshes in the
  /// background only the rows whose TTL expired. A return trip within the TTL costs
  /// zero requests.
  func fetch() async {
    while !Task.isCancelled {
      if let existing = fetchTask {
        let running = fetchInputs
        await existing.value
        if fetchTask == existing { fetchTask = nil }
        // Its answer is this caller's too, unless it was cut short (superseded, or the page
        // that started it went away) or it asked for another page: signed in or out since,
        // or with fewer shelves.
        if existing.isCancelled || running != currentFetchInputs { continue }
        return
      }
      let gen = fetchGeneration
      fetchInputs = currentFetchInputs
      let task = Task { [weak self] in
        guard let self else { return }
        await self.runFetch()
      }
      fetchTask = task
      await withTaskCancellationHandler {
        await task.value
      } onCancel: {
        task.cancel()
      }
      if fetchTask == task { fetchTask = nil }
      if fetchGeneration != gen { continue }
      return
    }
  }

  private var currentFetchInputs: FetchInputs {
    FetchInputs(isGuest: wantsGuestPage, sections: visibleSectionLimit)
  }

  /// Our lists instead of kino.pub's shelves: with no session, and with one while Кинопаб
  /// does not answer and none of its shelves is kept from before. A page that has them
  /// keeps them; one already on our lists stays there until Кинопаб answers.
  private var wantsGuestPage: Bool {
    guard authState.userState == .authorized else { return true }
    guard authState.isKinopubOut else { return false }
    return isGuest || !activeHomeSections.contains { spec in
      switch spec.source {
      case .filter, .shortcut, .topBookmarks: !store.cards(.homeSection(spec.id)).isEmpty
      case .collections: !store.cards(.collections).isEmpty
      case .mixed(let mix): !store.cards(.homeSection(mix.kinopubSection)).isEmpty
      case .liveTV, .trailers: false
      }
    }
  }

  private func runFetch() async {
    let guest = wantsGuestPage
    if isGuest != guest {
      isGuest = guest
      answered = []
      // Its cards open another kind of page now.
      feed?.reset()
      forgetMixTails()
    }
    let isSignedIn = authState.userState == .authorized
    ServerContinue.shared.usesKinoPub = isSignedIn
    if includesContinueWatching { refreshOtherSources() }
    if !isSignedIn { subscribeForAuth() }
    guard !showsServiceLists else {
      // Leaving a session: the last account's shelves go now, not when TMDB answers.
      if guestRows == nil {
        guestRows = []
        // What goes on without the account stays where it is; all of it while Кинопаб is silent.
        rows = continueWatchingRow.map { [$0] } ?? []
        if !bannerCards.isEmpty { bannerCards = [] }
        liveChannels = []
        isLoaded = false
      }
      await fetchGuestRows()
      return
    }
    guard !Task.isCancelled else { return }
    let generation = fetchGeneration
    if guestRows != nil {
      guestRows = nil
      // The hero of the lists is not kino.pub's to top up.
      if heroIsServiceList { bannerCards = [] }
      heroIsServiceList = false
    }

    assembleRows()
    beginAwaiting()
    isLoaded = !rows.isEmpty
    seedCursorsFromStore()

    let collectionsNeedMigration = includesWatchNowExtras
      && store.cards(.collections).contains { !$0.opensCollection }
    let homeSections = activeHomeSections
    let excludeConcerts = SectionVisibilityStore.shared.excludeConcertsOnHome

    let heroSources = supportsHeroBanner && FeatureFlags.homeBannerEnabled ? self.heroSources : []

    await withTaskGroup(of: Void.self) { group in
      for source in heroSources {
        group.addTask { [weak self] in
          await self?.refreshStoredRow(.homeSection(source.rawValue)) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.fetchHeroItems(source)
          }
        }
      }
      if includesContinueWatching {
        group.addTask { [weak self] in
          await self?.refreshStoredRow(.continueWatching) { [weak self] in
            guard let self else { throw CancellationError() }
            return try await self.fetchContinueWatchingCards().map(RowItem.card)
          }
        }
      }
      for spec in homeSections {
        switch spec.source {
        case .filter, .shortcut:
          group.addTask { [weak self] in
            await self?.refreshStoredRow(.homeSection(spec.id)) { [weak self] in
              guard let self else { throw CancellationError() }
              return try await self.fetchHomeSectionItems(spec, excludeConcerts: excludeConcerts)
            }
          }
        case .topBookmarks:
          group.addTask { [weak self] in
            await self?.refreshStoredRow(.homeSection(spec.id)) { [weak self] in
              guard let self else { throw CancellationError() }
              return try await self.fetchTopBookmarksCards().map(RowItem.card)
            }
          }
        case .liveTV:
          group.addTask { [weak self] in
            guard let self else { return }
            await self.fetchLiveChannelsIfNeeded()
          }
        case .trailers:
          group.addTask { [weak self] in await self?.fetchTrailers() }
        case .mixed(let mix):
          group.addTask { [weak self] in await self?.fetchMix(mix) }
        case .collections:
          group.addTask { [weak self, store] in
            if collectionsNeedMigration {
              await store.refresh(.collections) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.fetchCollectionsPreviewCards().map(RowItem.card)
              }
            } else {
              await self?.refreshStoredRow(.collections) { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.fetchCollectionsPreviewCards().map(RowItem.card)
              }
            }
          }
        }
      }
    }

    guard !Task.isCancelled, generation == fetchGeneration else { return }
    seedCursorsFromStore()
    assembleRows()
    endAwaiting()
    isLoaded = true
    if !hasFetched {
      hasFetched = true
      DiagnosticReports.finishLaunchToContent()
    }
    // Catalog shelves always have content when the network cooperates, so an empty
    // screen with at least one failed shelf means an outage, not an empty account.
    let firstError = homeSections.lazy
      .compactMap { spec in
        if case .mixed(let mix) = spec.source { return self.store.lastError(.homeSection(mix.kinopubSection)) }
        return self.store.lastError(.homeSection(spec.id))
      }
      .first
    loadFailed = rows.isEmpty && (firstError != nil || !mixHasFailed.isEmpty)
    loadError = rows.isEmpty ? firstError : nil
  }

  // MARK: - Paging a horizontal shelf

  /// The user scrolled a shelf to its last loaded card. Fetches the next page and
  /// appends it, or does nothing when there is nothing left.
  ///
  /// **Continue Watching never pages.** It is not one endpoint with pages: it is a
  /// merge of `watching/movies`, `watching/serials` (twice) and `history`, ordered by
  /// what the user touched last. "Page 2" of that has no meaning on the server.
  func loadMore(rowID: String) {
    if let feed, feed.owns(rowID) { return feed.loadMore(rowID: rowID) }
    guard rowID != Self.continueWatchingRowID,
          rowID != Self.topBookmarksRowID,
          rowID != Self.liveTVRowID else { return }
    if let mix = HomeMix.allCases.first(where: { $0.rowID == rowID }) { return loadMore(of: mix) }
    if !showsServiceLists, let key = try? storeKey(forRow: rowID) {
      reconcileCursor(rowID: rowID, key: key)
    }
    guard var cursor = cursors[rowID], cursor.hasMore, !cursor.isLoading, !cursor.didFail
    else { return }

    cursor.isLoading = true
    cursors[rowID] = cursor
    let next = cursor.loaded + 1

    pageTasks[rowID]?.cancel()
    if showsServiceLists {
      pageTasks[rowID] = Task { [weak self] in
        await self?.loadMoreGuest(rowID: rowID, from: next)
      }
      return
    }
    let pageOneAt = cursor.pageOneAt
    let account = store.accountEpoch

    pageTasks[rowID] = Task { [weak self] in
      guard let self else { return }
      defer { self.cursors[rowID]?.isLoading = false }
      var next = next
      do {
        while true {
          let items = try await self.fetchPage(next, ofRow: rowID)
          guard !Task.isCancelled else { return }
          let key = try self.storeKey(forRow: rowID)
          // The row went back to page 1 while this page was out: it follows nothing now.
          // Or the account changed: the page carries the last viewer's marks.
          guard self.store.fetchedAt(key) == pageOneAt, self.store.accountEpoch == account else {
            self.reconcileCursor(rowID: rowID, key: key)
            return
          }
          guard !items.isEmpty else {
            // Server says there is another page and hands back nothing: stop asking,
            // rather than retrying on every scroll to the end for the rest of the session.
            self.cursors[rowID]?.total = self.cursors[rowID]?.loaded ?? next
            return
          }
          let before = self.shownCards(key).count
          self.store.appendItems(items, for: key)
          self.cursors[rowID]?.loaded = next
          self.cursors[rowID]?.didFail = false
          self.assembleRows()
          // A page of nothing but hidden anime leaves the row's end where it was, and the row
          // asks again only on a new last card.
          guard self.hidesAnime, self.shownCards(key).count == before, self.cursors[rowID]?.hasMore == true else { return }
          next += 1
        }
      } catch {
        guard !error.isCancellation, !Task.isCancelled else { return }
        // The cursor stays where it was, so a retry asks for the same page again. It is
        // flagged rather than silently retried on the next scroll: a failed page that
        // looks like the end of the catalogue is the thing being fixed here.
        self.cursors[rowID]?.didFail = true
        Logger.app.debug("HomeCatalog: page \(next) of \(rowID) failed: \(error)")
      }
    }
  }

  private func fetchPage(_ page: Int, ofRow rowID: String) async throws -> [RowItem] {
    if rowID == Self.collectionsRowID {
      let data = try await collectionsService.fetchCollections(page: page,
                                                               sort: "views-",
                                                               perpage: Self.shelfPageSize)
      if let total = data.pagination?.total {
        cursors[rowID]?.total = max(total, 1)
      }
      return data.collections.map { RowItem.card(CollectionMediaCard.make(from: $0)) }
    }
    guard let spec = Self.homeSectionSpecsByID[rowID],
          let filter = spec.resolvedFilter(excludeConcerts: SectionVisibilityStore.shared.excludeConcertsOnHome)
    else { return [] }
    let data = try await fetchSpecPage(spec, filter: filter, page: page)
    cursors[rowID]?.total = max(data.pagination.total, 1)
    return data.items.map(Self.item(for:))
  }

  /// Warm cache skips the fetch that writes the cursor. Reconstruct it from the
  /// cards already in the store, and a later `fetchPage` overwrites `total` with
  /// the real pagination. Without this, a TTL-fresh relaunch would paint page 1
  /// and never ask for more.
  private func seedCursorsFromStore() {
    for spec in activeHomeSections {
      switch spec.source {
      case .filter, .shortcut:
        reconcileCursor(rowID: spec.id, key: .homeSection(spec.id))
      case .collections:
        reconcileCursor(rowID: Self.collectionsRowID, key: .collections)
      case .topBookmarks, .liveTV, .trailers, .mixed:
        break
      }
    }
  }

  /// Keeps a shelf's cursor on the row the store holds now. Untouched while the store's
  /// page 1 is the one the cursor was built on; rebuilt from the row's length when the
  /// row was replaced (refresh here, or by another Home sharing the store).
  private func reconcileCursor(rowID: String, key: RowKey) {
    let fetchedAt = store.fetchedAt(key)
    if let cursor = cursors[rowID], cursor.pageOneAt == fetchedAt { return }
    let count = store.cards(key).count
    guard count > 0, let fetchedAt else {
      cursors[rowID] = nil
      return
    }
    let loaded = Self.shelfPagesLoaded(count: count)
    let total = freshPageTotals.removeValue(forKey: rowID).map { max($0, loaded) } ?? loaded + 1
    cursors[rowID] = PageCursor(loaded: loaded, total: total, pageOneAt: fetchedAt)
  }

  /// How many shelf pages a row of `count` cards took. A page can come back a card or
  /// two short (`ContentStore.appendItems` drops repeats), so it rounds up.
  nonisolated static func shelfPagesLoaded(count: Int) -> Int {
    max(1, (count + shelfPageSize - 1) / shelfPageSize)
  }

  /// The cards Home's shelf already shows for its «›» page `route`, in the shelf's order,
  /// and how far into kino.pub's list they reach — so the page opens on them at once and
  /// pages on from there, instead of a spinner and the list again from its first page
  /// (Sasha, 2026-12-13: «данные уже загруженные должны шариться между экранами»).
  /// Nil when no shelf leads there or a card's listing is gone.
  static func shelfSeed(for route: Route, store: ContentStore) -> ShelfSeed? {
    let excludeConcerts = SectionVisibilityStore.shared.excludeConcertsOnHome
    let matches = homeSectionSpecsByID.values.filter {
      $0.destination(excludeConcerts: excludeConcerts) == route
    }
    for spec in matches.sorted(by: { $0.id < $1.id }) {
      let cards = store.cards(.homeSection(spec.id))
      guard !cards.isEmpty else { continue }
      let items = cards.compactMap { ListedItemCache.shared.item(id: $0.itemID) }
      // A hole would put the cards after it out of place against the server's pages.
      guard items.count == cards.count else { continue }
      let hides = spec.resolvedFilter(excludeConcerts: excludeConcerts).map { AnimeVisibility.hides(in: $0) } ?? false
      return ShelfSeed(items: hides ? items.filter { !AnimeVisibility.isAnime($0) } : items, offset: shelfPagesLoaded(count: cards.count) * shelfPageSize)
    }
    return nil
  }

  private func storeKey(forRow rowID: String) throws -> RowKey {
    if rowID == Self.collectionsRowID { return .collections }
    guard Self.homeSectionSpecsByID[rowID] != nil else { throw CancellationError() }
    return .homeSection(rowID)
  }

  /// Pull-to-refresh: forces every row to refetch regardless of TTL.
  func refresh() async {
    errorHandler.reset()
    loadFailed = false
    loadError = nil
    cancelReloadableWork()
    cancelBannerLookups()
    if includesWatchNowExtras {
      store.invalidate(family: .watch)
    }
    store.invalidate(family: .catalog)
    feed?.reset()
    // A refresh returns every shelf to page 1, so the cursors have to go back with it —
    // otherwise a row that had reached page 5 would ask for page 6 of a one-page row.
    cursors.removeAll()
    forgetMixTails()
    await fetch()
  }

  /// Re-apply local resume onto the cached Continue Watching row. Cheap: no
  /// network. Home's `.task` does not re-run when returning from the player
  /// (`NavigationStack` root stays mounted), so this is also the appear path.
  func repaintFromLocalProgress() {
    assembleRows()
  }

  /// What the row shows beyond kino.pub's lists: the viewer's servers, and how many seasons
  /// the series played here from other sources have.
  private func refreshOtherSources() {
    spawn { await ServerContinue.shared.refresh() }
    let played = Array(localProgressStore.lastPlayedByItemID().keys)
    spawn { await SeasonCountStore.shared.refresh(for: played) }
  }

  /// A watch-family invalidate forces a refresh. Foreground checks the row's TTL
  /// so activity on another device can show up without restarting the app.
  ///
  /// While the player is active, only re-apply local progress: the watch-mark
  /// path is the only network that should run then.
  func refreshContinueWatching(onlyIfStale: Bool = false) async {
    // The viewer's own servers keep their own minute, whatever kino.pub's row does.
    if includesContinueWatching { refreshOtherSources() }
    guard includesContinueWatching, authState.userState == .authorized else {
      assembleRows()
      return
    }
    if PlaybackSession.shared.currentManager != nil {
      assembleRows()
      return
    }
    guard !onlyIfStale || store.isStale(.continueWatching) else { return }
    // Foreground / return: past the row's minute, so the lists too (finished elsewhere).
    let forceLists = onlyIfStale
    await store.refresh(.continueWatching) { [weak self] in
      guard let self else { throw CancellationError() }
      return try await self.fetchContinueWatchingCards(forceLists: forceLists).map(RowItem.card)
    }
    assembleRows()
  }

  private func assembleRows() {
    // Without kino.pub the page is TMDB's lists (`fetchGuestRows`); the store's kino.pub
    // rows come back on sign-in.
    if guestRows != nil {
      paintServiceRows()
      publishGuestTopShelf()
      return
    }
    var assembled = continueWatchingRow.map { [$0] } ?? []

    for spec in activeHomeSections {
      switch spec.source {
      case .filter, .shortcut:
        let cards = shownCards(.homeSection(spec.id))
        guard !cards.isEmpty else { continue }
        let destination = spec.destination(
          excludeConcerts: SectionVisibilityStore.shared.excludeConcertsOnHome
        )
        assembled.append(MediaRow(id: spec.id,
                                  title: spec.title,
                                  cards: cards,
                                  destination: destination))
      case .topBookmarks:
        let cards = store.cards(.homeSection(spec.id))
        guard !cards.isEmpty else { continue }
        assembled.append(MediaRow(id: spec.id,
                                  title: spec.title,
                                  cards: cards))
      case .liveTV:
        // Live TV renders as a dedicated 16:9 channel logo rail (`liveChannels`) on tvOS.
        break
      case .trailers:
        guard !trailerCards.isEmpty else { continue }
        assembled.append(MediaRow(id: spec.id, title: spec.title, cards: trailerCards,
                                  destination: Self.trailersPage(title: spec.title)))
      case .mixed(let mix):
        if let row = mixedRow(mix, in: assembled) { assembled.append(row) }
      case .collections:
        let collectionsCards = shownCards(.collections)
        if !collectionsCards.isEmpty {
          assembled.append(MediaRow(id: Self.collectionsRowID,
                                    title: spec.title,
                                    cards: collectionsCards,
                                    destination: Route.collections))
        }
      }
    }

    rows = assembled
    refreshBannerCards(from: assembled)
#if os(tvOS)
    // Watch Now is what the Top Shelf mirrors; a typed catalog is not.
    if includesWatchNowExtras, service == nil { Self.screenSaverHome = self }
    if includesWatchNowExtras, service == nil, authState.userState == .authorized {
      TopShelfPublisher.publish(rows: assembled, store: store)
    }
#elseif os(iOS) || os(macOS)
    if includesWatchNowExtras, service == nil { WidgetPublisher.setNeedsUpdate() }
#endif
  }

  /// Continue Watching as the page shows it: a typed page only its own kind; nil when empty.
  private var continueWatchingRow: MediaRow? {
    guard includesContinueWatching else { return nil }
    // Without kino.pub the row is what goes on without it: the viewer's own servers, and the
    // titles started on this device from another source.
    let isGuest = authState.userState != .authorized
    let painted = Self.paintedContinueWatchingCards(store: store, localProgressStore: localProgressStore) {
      !isGuest || $0.serverID != nil || ExternalTitle(itemID: $0.itemID) != nil
    }
    let cards = painted.filter { card in
      // Кинопаб's page goes on with Кинопаб's own titles.
      if service == .kinopub, card.serverID != nil || ExternalTitle(itemID: card.itemID) != nil { return false }
      switch contentType {
      case .movie: return !card.isSeries
      case .serial: return card.isSeries
      default: return true
      }
    }
    guard !cards.isEmpty else { return nil }
    return MediaRow(id: Self.continueWatchingRowID,
                    title: "Continue Watching".localized,
                    cards: cards,
                    // The page is a longer cut of kino.pub's lists.
                    destination: isGuest ? nil : Route.continueWatching)
  }

  /// Without kino.pub the Top Shelf still shows something: this device's plays, the
  /// local «Закладки», then the guest Home's TMDB shelves (`TopShelfPublisher.publishGuest`).
  private func publishGuestTopShelf() {
#if os(tvOS)
    guard includesWatchNowExtras, service == nil, authState.userState != .authorized, let guestRows else { return }
    Self.screenSaverHome = self
    TopShelfPublisher.publishGuest(continueWatching: paintedContinueWatchingCards(),
                                   bookmarks: LocalBookmarkStore.shared.bookmarks,
                                   rows: guestRows, store: store)
#elseif os(iOS) || os(macOS)
    if includesWatchNowExtras, service == nil { WidgetPublisher.setNeedsUpdate() }
#endif
  }

  private func paintedContinueWatchingCards() -> [MediaCard] {
    Self.paintedContinueWatchingCards(store: store, localProgressStore: localProgressStore)
  }

  /// Read-time overlay: `ContentStore` still holds the last server snapshot (and its
  /// TTL). Local progress paints the bar, hides a just-finished film, and steps a
  /// series to the next episode without rewriting `rows-v2.json` on every player tick.
  ///
  /// Static because it is **the** Continue Watching list, not Home's copy of it: the
  /// player's Up Next tab reads the same cards.
  static func paintedContinueWatchingCards(store: ContentStore,
                                           localProgressStore: LocalWatchProgressStore,
                                           where isShown: (MediaCard) -> Bool = { _ in true }) -> [MediaCard] {
    let stored = store.cards(.continueWatching)
    let entries = localProgressStore.allEntries()
    // Every play this device made, payload or not, under the fetch's own rules — a title
    // already on the row ranks by it no matter how old the snapshot is.
    let rules = ContinueWatchingPreferences.rules
    let now = Date()
    let playedAt = localProgressStore.lastPlayedByItemID().compactMapValues { record in
      ContinueWatchingOrder.qualifyingPlayDate(record.updatedAt, position: record.position, rules: rules, now: now)
    }
    let locals = entries.map { entry in
      ContinueWatchingLocalOverlay.Local(
        itemID: entry.id,
        isSeries: entry.item.isEpisodicType || entry.season != nil,
        season: entry.season,
        episode: entry.episode,
        isFinished: entry.watch.isFinished,
        isResumable: entry.watch.isResumable,
        progress: entry.watch.resumeFraction,
        updatedAt: entry.updatedAt,
        // The read-time half of the same rule the fetch applies: a title the server has
        // not listed may draw its own card only once it is past the entry floor.
        canInsert: entry.watch.earnsContinueWatchingCard
      )
    }
    let plan = ContinueWatchingLocalOverlay.plan(
      cards: stored.map {
        ContinueWatchingLocalOverlay.Card(itemID: $0.itemID,
                                          isSeries: $0.isSeries,
                                          season: $0.season,
                                          video: $0.video,
                                          activityDate: $0.continueWatchingActivityDate,
                                          progress: $0.progress)
      },
      locals: locals,
      snapshotTakenAt: store.fetchedAt(.continueWatching),
      playedAt: playedAt
    )
    Self.logOverlay(plan: plan, stored: stored, playedAt: playedAt,
                    snapshotTakenAt: store.fetchedAt(.continueWatching))
    let storedByID = Dictionary(stored.map { ($0.itemID, $0) }, uniquingKeysWith: { _, last in last })
    let entryByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    let painted = plan.order.compactMap { id -> MediaCard? in
      let base: MediaCard?
      if plan.insertIDs.contains(id), let entry = entryByID[id] {
        let localDetail: MediaItem? = (!entry.item.isEpisodicType && entry.item.playbackAction != .playAgain)
          ? entry.item
          : nil
        base = Self.card(for: WatchingItem(mediaItem: entry.item),
                         detail: localDetail,
                         history: nil,
                         finishedEpisodes: [:],
                         local: entry,
                         isInHistory: true,
                         isInWatchlist: false,
                         cached: nil,
                         reason: .watched(Date(timeIntervalSince1970: entry.updatedAt)))
      } else {
        base = storedByID[id]
      }
      guard let base else { return nil }
      guard let mutation = plan.mutations[id] else { return base }
      let updatedOverlay: String?
      let updatedEpisode: Episode?
      let wasBookmarked = base.overlayLabel == String(localized: "Bookmarked")
      if base.isSeries,
         wasBookmarked || base.season != mutation.season || base.video != mutation.video {
        let seasons = entryByID[id]?.item.seasons
        updatedEpisode = seasons?.first { $0.number == mutation.season }?.episodes
          .first { $0.number == mutation.video }
        let hideTitle = updatedEpisode.map(EpisodeSpoilers.hidesTitle)
          ?? EpisodeSpoilers.hidesTitle(progress: mutation.progress, isWatched: base.isWatched)
        updatedOverlay = Self.overlayLabel(titleID: id, isSeries: true, season: mutation.season,
                                           episode: mutation.video,
                                           seasonCount: seasons?.count ?? base.seasonCount
                                             ?? SeasonCountStore.shared.count(of: id),
                                           name: hideTitle ? nil : updatedEpisode?.displayName)
      } else if wasBookmarked, !base.isSeries, mutation.progress != nil {
        updatedOverlay = Self.continueReasonLabel(for: .unfinished)
        updatedEpisode = nil
      } else {
        updatedOverlay = base.overlayLabel
        updatedEpisode = nil
      }
      let hideStill = updatedEpisode.map(EpisodeSpoilers.blursStill)
        ?? EpisodeSpoilers.blursStill(progress: mutation.progress, isWatched: base.isWatched)
      return base.withContinueWatching(progress: mutation.progress,
                                       season: mutation.season,
                                       video: mutation.video,
                                       overlayLabel: updatedOverlay,
                                       durationSeconds: updatedEpisode?.duration,
                                       hoverStillURL: hideStill ? nil : updatedEpisode?.thumbnail)
    }
    let images = AppContext.shared.metadataService.images
    return withServerPlaces(painted, localProgressStore: localProgressStore, rules: rules, now: now)
      .filter(isShown).prefix(rules.maxItems).map { withEpisodeStill($0, images: images) }
  }

  /// The card with a frame to bring up under the pointer or in focus, whichever source it
  /// goes on from: kino.pub sends one with its own episodes only, the rest is our worker's
  /// still by the title's id. With no still there either the cover stays.
  static func withEpisodeStill(_ card: MediaCard, images: TitleImageRoute) -> MediaCard {
    guard card.isSeries, card.hoverStillURL?.isEmpty != false,
          let season = card.season, let episode = card.video else { return card }
    let still = if let external = ExternalTitle(itemID: card.itemID) {
      images.url(.thumbnail, tmdb: external.tmdbKey, width: episodeStillWidth, season: season, episode: episode)
    } else {
      images.episodeStill(kinopubID: card.itemID, imdb: card.imdbID, season: season, episode: episode,
                          pixelWidth: episodeStillWidth, kinopubThumb: nil)
    }
    return still.map { card.withHoverStill($0.absoluteString) } ?? card
  }

  private static let episodeStillWidth = 800

  /// `cards` with what the viewer started on their own servers: one card a title, whichever
  /// source has it (`ContinueWatchingServerMerge`).
  static func withServerPlaces(_ cards: [MediaCard], localProgressStore: LocalWatchProgressStore,
                               rules: ContinueWatchingOrder.Rules, now: Date = Date()) -> [MediaCard] {
    let entries = ServerContinue.shared.entries(rules: rules, now: now)
    guard !entries.isEmpty else { return cards }
    let lastPlayed = localProgressStore.lastPlayedByItemID()
    let known = Set(cards.map(\.itemID)).union(lastPlayed.keys)
    let found = entries.compactMap { entry in
      entry.itemID(known: known, usesKinoPub: ServerContinue.shared.usesKinoPub).map { (id: $0, entry: entry) }
    }
    let plan = ContinueWatchingServerMerge.plan(
      cards: cards.map { card in
        .init(itemID: card.itemID, season: card.season, video: card.video, progress: card.progress,
              date: [card.continueWatchingActivityDate, lastPlayed[card.itemID]?.updatedAt].compactMap { $0 }.max())
      },
      places: found.map {
        .init(itemID: $0.id, season: $0.entry.place.season, episode: $0.entry.place.episode,
              progress: $0.entry.place.progress, date: $0.entry.place.playedAt)
      },
      plays: lastPlayed.mapValues {
        .init(date: $0.updatedAt, season: $0.season, episode: $0.episode,
              isFinished: $0.watch.isFinished)
      })
    let cardByID = Dictionary(cards.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
    return plan.order.compactMap { id in
      guard let index = plan.taken[id] else { return cardByID[id] }
      return serverCard(id, entry: found[index].entry, over: cardByID[id])
    }
  }

  /// The card of a server's place: the title's own card at that place, or a new one.
  private static func serverCard(_ id: Int, entry: ServerContinue.Entry, over card: MediaCard?) -> MediaCard? {
    let place = entry.place
    let name = EpisodeSpoilers.hidesTitle(progress: place.progress, isWatched: false) ? nil : entry.episodeName
    let seasonCount = card?.seasonCount ?? SeasonCountStore.shared.count(tmdb: entry.title?.tmdb)
    let label = overlayLabel(titleID: id, isSeries: place.isSeries, season: place.season, episode: place.episode,
                             seasonCount: seasonCount, name: EpisodeTitle.meaningful(name))
    var shown: MediaCard
    if let card {
      let wasBookmarked = card.overlayLabel == String(localized: "Bookmarked")
      shown = card.withContinueWatching(progress: place.progress, season: place.season ?? card.season,
                                        video: place.episode ?? card.video,
                                        overlayLabel: label ?? (wasBookmarked ? continueReasonLabel(for: .unfinished) : card.overlayLabel),
                                        durationSeconds: place.duration.map { Int($0) })
    } else {
      let images = AppContext.shared.metadataService.images
      let external = ExternalTitle(itemID: id)
      let cover = external.map { CoverArtwork.workerWideURL(tmdb: $0.tmdbKey, titleID: id) }
        ?? CoverArtwork.workerWideURL(kinopubID: id)
      let poster = external.map { images.url(.poster, tmdb: $0.tmdbKey, width: PersonFilmography.posterPixelWidth) }
        ?? images.url(.poster, kinopubID: id, imdb: nil, width: PersonFilmography.posterPixelWidth)
      // With no worker there is no picture, and a card with no wide one is not this row's.
      guard let cover else { return nil }
      shown = MediaCard(id: id, posterURL: poster?.absoluteString ?? "", title: entry.name,
                        progress: place.progress, landscapeImageURL: cover, overlayLabel: label,
                        itemID: id, video: place.episode, season: place.season, seasonCount: seasonCount,
                        isSeries: place.isSeries,
                        year: place.year, durationSeconds: place.duration.map { Int($0) }, primaryAction: .play)
      shown.fallbackLandscapeURL = external.flatMap { images.url(.backdrop, tmdb: $0.tmdbKey, width: ArtworkPixelWidth.wideCard) }?
        .absoluteString
    }
    if place.isSeries { shown.overlayNamesVideo = true }
    shown.continueWatchingActivityDate = max(place.playedAt, card?.continueWatchingActivityDate ?? .distantPast)
    shown.serverID = entry.sourceID
    return shown
  }

  /// A title may be featured only when kino.pub sent `posters.wide` — not a derived
  /// `/wide/` path. Cards from `ContentStore` carry that on the record; ready-made
  /// cards carry it on `hasSpecifiedWideArtwork`.
  private func isBannerEligible(_ card: MediaCard) -> Bool {
    Self.isBannerEligible(card, record: store.records.record(for: card.ref))
  }

  private static func isBannerEligible(_ card: MediaCard, record: MediaRecord?) -> Bool {
    if card.hasSpecifiedWideArtwork { return true }
    if record?.kinopubWideSpecified == true { return true }
    if record?.entity.artwork.backdropFromSpecifiedWide == true { return true }
    if record?.kinopubWideSpecified == false { return false }
    if card.is4K { return true }
    if card.is4K == false { return false }
    // Record not re-ingested since `kinopubWideSpecified` shipped: keep titles that
    // already carry a wide URL on the card until the catalogue refresh lands.
    if let backdrop = card.backdropURL, !backdrop.isEmpty { return true }
    return false
  }

  private func logBanner(_ message: String) {
    // os_log alone: Xcode's console shows it already, a print beside it doubled each line.
    bannerLog.debug("\(message, privacy: .public)")
  }

  /// Up to six of the latest 4K releases (`HeroSource`, `isHeroWorthy`). Only titles
  /// whose payload sent a `wide` still — derived `/wide/` paths often 404 and leave the
  /// hero empty. Picked once per launch; later refreshes only top it up.
  /// Skipped entirely when `FeatureFlags.homeBannerEnabled` is off — no sampling and
  /// therefore no wide-poster fetches from `HomeBannerCardView`.
  /// Re-reads the banner switch and either samples the shelf or clears it.
  func applyHomeBannerVisibility() {
    refreshBannerCards(from: rows)
  }

  /// The app came back after a while with Home still mounted (a Mac app open for days): the
  /// page's `.task` does not run again, so an outdated banner asks for its lists here.
  func refreshOutdatedBanner() async {
    guard !showsServiceLists, Self.isBannerOutdated(drawnFrom: bannerChartAt, latest: Date()) else { return }
    await fetch()
  }

  private func refreshBannerCards(from rows: [MediaRow]) {
    // The other services' lists: the hero is their first row's, not the 4K lists'.
    if showsServiceLists {
      applyGuestBanner(from: guestRows ?? [])
      paintServiceRows()
      return
    }
    guard supportsHeroBanner, FeatureFlags.homeBannerEnabled else {
      if !bannerCards.isEmpty {
        logBanner("disabled — clearing \(bannerCards.count) card(s)")
        bannerCards = []
      }
      return
    }

    // Trending titles need no kino.pub wide still: the picture is the worker's TMDB
    // backdrop, and TMDB has one for anything in its charts.
    let trendingIDs = Set(heroSources.filter { !$0.needsKinopubWide }
      .flatMap { store.cards(.homeSection($0.rawValue)).map(\.id) })
    let hidesAnime = hidesAnime
    let eligible: (MediaCard) -> Bool = { [unowned self] card in
      (trendingIDs.contains(card.id) || self.isBannerEligible(card)) && !(hidesAnime && AnimeVisibility.isAnime(card))
    }

    let before = bannerCards.count
    bannerCards = bannerCards.filter(eligible)
    if bannerCards.count != before {
      logBanner("pruned \(before - bannerCards.count) on-screen card(s) — \(bannerCards.count) left")
    }

    // Trending first, in its own order (`todaysOrder`). Then newest first from each 4K source, taken in
    // turns: a film, a series, a film… so Home shows both. Wide artwork is still
    // required there (a derived `/wide/` path can 404).
    var seen = Set<Int>()
    let chart = heroSources.first { $0.trendingKind != nil }
    let trending = chart.map { shownCards(.homeSection($0.rawValue)) }?
      .filter { seen.insert($0.id).inserted } ?? []
    let lists = heroSources.filter { $0.trendingKind == nil }.map { source in
      shownCards(.homeSection(source.rawValue))
        .filter { (!source.needsKinopubWide || isBannerEligible($0)) && seen.insert($0.id).inserted }
    }
    var pool: [MediaCard] = trending
    for index in 0..<(lists.map(\.count).max() ?? 0) {
      for list in lists where index < list.count { pool.append(list[index]) }
    }

    if pool.isEmpty {
      logBanner("pool empty — keeping \(bannerCards.count) on-screen card(s)")
      return
    }

    logBanner("pool=\(pool.count) eligible — on-screen=\(bannerCards.count)")

    // Drawn once per launch: a refresh never touches what is already on screen, it only
    // tops a short banner up to six (Sasha, 2026-10-22).
    // The one exception: trending landed after a first launch had drawn only from the
    // 4K lists. Drawn again once; from then on the hero holds trending and stays put.
    let chartAt = chart.flatMap { store.fetchedAt(.homeSection($0.rawValue)) }
    if !bannerCards.isEmpty, !trending.isEmpty, !bannerCards.contains(where: { trendingIDs.contains($0.id) }) {
      bannerCards = Array(pool.prefix(6))
      bannerChartAt = chartAt
      logBanner("trending arrived — redrawn \(bannerCards.count): \(bannerCards.map { "\($0.id)" }.joined(separator: ", "))")
      return
    }

    // And after six hours: the first launch in a while draws last time's chart, and a Mac app
    // stays open for days (Sasha, 2026-12-23).
    if !bannerCards.isEmpty, Self.isBannerOutdated(drawnFrom: bannerChartAt, latest: chartAt) {
      bannerChartAt = chartAt
      let fresh = Array(pool.prefix(6))
      if fresh.map(\.id) != bannerCards.map(\.id) {
        bannerCards = fresh
        logBanner("outdated — redrawn \(fresh.count): \(fresh.map { "\($0.id)" }.joined(separator: ", "))")
      }
      return
    }

    if !bannerCards.isEmpty {
      guard bannerCards.count < 6 else { return }
      let missing = pool.filter { card in !bannerCards.contains(where: { $0.id == card.id }) }
      guard !missing.isEmpty else { return }
      let added = missing.prefix(6 - bannerCards.count)
      bannerCards += added
      logBanner("topped up +\(added.count) — now \(bannerCards.count)")
      return
    }

    bannerCards = Array(pool.prefix(6))
    bannerChartAt = chartAt
    logBanner("picked \(bannerCards.count): \(bannerCards.map { "\($0.id)" }.joined(separator: ", "))")
  }

  /// The banner's pictures are URLs, not lookups: the logo and the textless backdrop
  /// come straight from the worker's image route by kino.pub id (`TitleImageRoute`),
  /// and a 404 is the confirmed miss that letters the name. The detail hero builds the
  /// same URLs, so opening a banner title draws its logo from the artwork cache. Nothing
  /// else is asked for: the words are the shelf card's, Play is from this device.
  private func resolveBannerImages() {
    let live = Set(bannerCards.map(\.id))
    bannerLookups = bannerLookups.intersection(live)
    let images = metadataService.images
    for card in bannerCards where bannerLookups.insert(card.id).inserted {
      applyBannerImages(images, to: card)
    }
    repaintBannerPlay()
  }

  /// The banner's Play in its short form (Sasha, 2026-10-30): «Продолжить» when anything
  /// says the title was started and not finished — this device's own positions, or a
  /// shelf's progress (Continue Watching, history) — and «Смотреть» otherwise. No
  /// episode or bar: the shelf cannot name them without the details.
  private func repaintBannerPlay() {
    let entries = localProgressStore.allEntries()
    var play: [Int: MediaActionAppearance] = [:]
    for card in bannerCards {
      // Nothing to play without a source: the guest hero's «Смотреть» opens the sources.
      if ExternalTitle(itemID: card.id) != nil {
        play[card.id] = Self.guestHeroPlay
        continue
      }
      let local = entries.first(where: { $0.item.id == card.itemID })
      let startedHere = local.map { !$0.finished } ?? false
      let startedOnShelf = !card.isWatched && ((card.progress ?? 0) > 0
        || (card.viewerState.progress?.resumeFraction ?? 0) > 0)
      guard startedHere || startedOnShelf else { continue }
      let title = "Continue".localized
      play[card.id] = MediaActionAppearance(id: .play, chrome: .playPill, systemImage: "play.fill",
                                            title: title, accessibilityLabel: title)
    }
    if bannerPlay != play { bannerPlay = play }
  }

  private func applyBannerImages(_ images: TitleImageRoute, to card: MediaCard) {
    guard !card.opensCollection else {
      bannerLogos[card.id] = .missing
      return
    }
    // A TMDB title (guest Home): the same pictures by its TMDB id.
    if let external = ExternalTitle(itemID: card.id) {
      // With the title's edit token: a picture changed on its page shows here too.
      bannerBackdrops[card.id] = CoverArtwork.editedURL(
        images.url(.backdrop, tmdb: external.tmdbKey, width: ArtworkPixelWidth.backdrop), titleID: card.id)
      bannerLogos[card.id] = CoverArtwork.editedURL(
        images.url(.logo, tmdb: external.tmdbKey, width: ArtworkPixelWidth.logo), titleID: card.id)
        .map { .url($0) } ?? .missing
      return
    }
    bannerBackdrops[card.id] = images.backdrop(kinopubID: card.itemID, imdb: card.imdbID,
                                               width: ArtworkPixelWidth.backdrop)
    bannerLogos[card.id] = images.logo(kinopubID: card.itemID, imdb: card.imdbID,
                                         width: ArtworkPixelWidth.logo).map { .url($0) } ?? .missing
  }

#if os(tvOS)
  // MARK: - Screen saver

  /// Home as it was last filled, for the screen saver (`TVScreenSaverHost`).
  @ObservationIgnored private(set) static weak var screenSaverHome: HomeCatalog?

  private static let screenSaverTitles = 16
  /// From the banner, from «Продолжить» and from each shelf under them.
  private static let screenSaverShares = (banner: 6, goingOn: 6, shelf: 3)

  /// The titles Home already has, in a new order every time: the banner's, the unfinished ones,
  /// the first of each shelf. Nothing is asked for.
  var screenSaverSlides: [TVScreenSaverSlide] {
    let images = metadataService.images
    return Self.screenSaverCards(banner: bannerCards, rows: pageRows).shuffled().compactMap { card in
      let pictures: (backdrop: URL?, logo: URL?)
      // The same addresses as the banner's (`applyBannerImages`), so the files are shared. Only
      // the textless backdrop: a card's own wide picture may be an episode's still.
      if let external = ExternalTitle(itemID: card.itemID) {
        pictures = (CoverArtwork.editedURL(images.url(.backdrop, tmdb: external.tmdbKey,
                                                      width: ArtworkPixelWidth.backdrop), titleID: card.itemID),
                    CoverArtwork.editedURL(images.url(.logo, tmdb: external.tmdbKey,
                                                      width: ArtworkPixelWidth.logo), titleID: card.itemID))
      } else {
        pictures = (images.backdrop(kinopubID: card.itemID, imdb: card.imdbID, width: ArtworkPixelWidth.backdrop),
                    images.logo(kinopubID: card.itemID, imdb: card.imdbID, width: ArtworkPixelWidth.logo))
      }
      guard let backdrop = pictures.backdrop else { return nil }
      return TVScreenSaverSlide(id: card.itemID, title: card.title, pictures: [backdrop], logo: pictures.logo)
    }
  }

  static func screenSaverCards(banner: [MediaCard], rows: [MediaRow]) -> [MediaCard] {
    let unsuited: Set<String> = [collectionsRowID, liveTVRowID, trailersRowID]
    let shelves = rows.filter { $0.places == nil && !unsuited.contains($0.id) }
    let goingOn = shelves.first { $0.id == continueWatchingRowID }?.cards ?? []
    let rest = shelves.filter { $0.id != continueWatchingRowID }
      .flatMap { $0.cards.prefix(screenSaverShares.shelf) }
    var seen = Set<Int>()
    return Array((Array(banner.prefix(screenSaverShares.banner)) + Array(goingOn.prefix(screenSaverShares.goingOn)) + rest)
      .filter { card in
        // A server's own title has no picture on our route, and a placeholder no title.
        card.isHeroTitle && !card.opensCollection && card.serverID == nil
          && (card.itemID > 0 || ExternalTitle(itemID: card.itemID) != nil)
          && seen.insert(card.itemID).inserted
      }
      .prefix(screenSaverTitles))
  }
#endif

  private func cancelBannerLookups() {
    bannerLookups.removeAll()
    bannerLogos.removeAll()
  }

  // MARK: - Continue watching actions

  /// Clears history for the title and drops it from the row immediately — the store
  /// mutation is the source of truth `assembleRows()` reads back, so no local `rows`
  /// bookkeeping is needed here anymore.
  func hide(_ card: MediaCard) {
    store.removeCard(id: card.id, from: .continueWatching)
    localProgressStore.clear(id: card.itemID)
    assembleRows()
    // A title kino.pub lacks has no history there.
    guard card.itemID > 0 else { return }
    spawn {
      do {
        try await self.actionsService.clearHistoryForItem(id: card.itemID)
      } catch {
        guard !Task.isCancelled else { return }
        self.errorHandler.setError(error)
        self.store.invalidate(family: .watch)
        self.supersedeFetch()
        await self.fetch()
      }
    }
  }

  /// Marks the resume point's episode (or the film) watched, then removes the card —
  /// Continue Watching has nothing left to offer for a finished title.
  /// Afterwards the row refetches, as after any mark: a series comes back on its next
  /// episode, a finished film or bookmark stays off.
  func toggleWatched(_ card: MediaCard) {
    // A film card without a video number is its one video — the same answer the card
    // menu gives (`MediaCardMenuCoordinator.toggleWatched`). Guarding on `video` alone
    // made «Отметить просмотренным» on a bookmarked title do nothing at all.
    guard let video = card.video ?? (card.isSeries ? nil : 1) else { return }
    store.removeCard(id: card.id, from: .continueWatching)
    localProgressStore.clear(id: card.itemID)
    assembleRows()
    spawn {
      do {
        try await self.actionsService.setWatched(!card.isWatched, id: card.itemID, video: video, season: card.season)
        guard !Task.isCancelled else { return }
        Self.forgetTitleDetails(card.itemID)
        self.store.invalidate(family: .watch)
        await LocalFollowCopies.shared.marksChanged(on: card.itemID, using: self.itemsService)
      } catch {
        guard !Task.isCancelled else { return }
        self.errorHandler.setError(error)
        self.store.invalidate(family: .watch)
        self.supersedeFetch()
        await self.fetch()
      }
    }
  }

  // MARK: - Continue watching

  /// The row (`ContinueWatchingOrder` says what goes on it and why). Sources: the three
  /// watching lists for unfinished titles and new episodes, local plays and bookmarks.
  /// The row stays at `rules.maxItems`. The header's page asks for a longer cut of
  /// the same ranking and writes its first `rules.maxItems` back as the row.
  func expandedContinueWatching() async throws -> [MediaCard] {
    let account = store.accountEpoch
    async let servers: Void = ServerContinue.shared.refresh()
    let cards = try await fetchContinueWatchingCards(limit: Self.expandedContinueWatchingCap)
    await servers
    // The account changed meanwhile: these are the last one's.
    guard store.accountEpoch == account else { throw CancellationError() }
    // The same ranking as Home's row, only longer: the row is its head. Home kept the
    // snapshot it had and showed «Динк» the page had just dropped (finished on the
    // iPhone; Sasha, 2026-12-09) — hand it this fresher list, no extra request.
    store.setItems(cards.prefix(ContinueWatchingPreferences.rules.maxItems).map(RowItem.card),
                   for: .continueWatching)
    NotificationCenter.default.post(name: .continueWatchingReplaced, object: nil)
    let images = metadataService.images
    return Self.withServerPlaces(cards, localProgressStore: localProgressStore, rules: ContinueWatchingPreferences.rules)
      .map { Self.withEpisodeStill($0, images: images) }
  }

  /// Past the sideways row, still short of a years-long abandoned list.
  private static let expandedContinueWatchingCap = 48

  /// The three watching lists for «Недосмотрено», each `nil` on failure (logged).
  private func unfinishedLists(force: Bool) async -> ([WatchingItem]?, [WatchingItem]?, [WatchingItem]?) {
    let watching = WatchingListCache.shared
    let service = itemsService
    let movies = Task { try await watching.movies(using: service, force: force) }
    let serials = Task { try await watching.serials(subscribedOnly: false, using: service, force: force) }
    let followed = Task { try await watching.serials(subscribedOnly: true, using: service, force: force) }
    func value(_ name: String, _ result: Result<[WatchingItem], Error>) -> [WatchingItem]? {
      switch result {
      case .success(let items): return items
      case .failure(let error):
        Logger.app.error("Unfinished \(name, privacy: .public) failed (force=\(force)): \(String(describing: error), privacy: .public)")
        return nil
      }
    }
    return (value("movies", await movies.result),
            value("serials", await serials.result),
            value("followed", await followed.result))
  }

  /// The Library's «Недосмотрено» (Sasha, 2026-11-29): kino.pub's own unfinished lists,
  /// `/v1/watching/serials?subscribed=0` (minus followed series, those are «Подписки») and
  /// `/v1/watching/movies`, each in the order the server sends — no ranking, no bookmarks, no local plays mixed in. That is the
  /// difference from the Home row's «see all» (`expandedContinueWatching`), which this tab
  /// showed before: there a series with no dated reason ranked `unfinished`, behind every
  /// bookmark and new episode, so one watched last week sat at the very end.
  /// Same card as the row (offered episode, progress), so a payload per title.
  func unfinishedCards() async throws -> (serials: [MediaCard], movies: [MediaCard]) {
    // At launch the tab can ask before sign-in settles, and a watch invalidation (Home,
    // the sidebar sync) cancels requests coalesced in `WatchingListCache` — both lists
    // failed with nothing logged (2026-11-29). Wait for sign-in, log each failure, and
    // ask again once with fresh requests before giving up.
    if authState.userState != .authorized {
      // Signed out is an answer, not a wait: what the device itself knows (Sasha, 2027-01-01:
      // «недосмотрено тоже пропали выходит»).
      if authState.phase == .signedOut {
        let cards = KinoPubKeptLibrary.guestUnfinished.map(Self.guestUnfinishedCard)
        return (cards.filter(\.isSeries), cards.filter { !$0.isSeries })
      }
      for await state in authState.$userState.values where state == .authorized { break }
    }
    var (moviesResult, serialsResult, followed) = await unfinishedLists(force: false)
    if moviesResult == nil, serialsResult == nil {
      (moviesResult, serialsResult, followed) = await unfinishedLists(force: true)
    }
    if moviesResult == nil, serialsResult == nil {
      throw ContinueWatchingFetchError.allSourcesFailed
    }
    let followedIDs = Set((followed ?? []).map(\.id))
    // Followed series live in «Подписки»; here only the rest (Sasha, 2026-11-29).
    let (serials, movies) = WatchingListCache.unfinished(movies: moviesResult ?? [], serials: serialsResult ?? [],
                                                         followed: followed ?? [],
                                                         older: ImportedLibrary.currentUnfinished)
    let listed = Set((serials + movies).map(\.id))
    // First entry per id wins, as `uniquingKeysWith: { first, _ in first }` did.
    var localByID: [Int: LocalWatchEntry] = [:]
    for entry in localProgressStore.allEntries() where localByID[entry.id] == nil {
      localByID[entry.id] = entry
    }
    let version = ContinueWatchingDetailCache.version(of:)
    // `titleDetails` asks for at most `detailLimit` at once; the lists run to ~50 each.
    var details: [Int: MediaItem] = [:]
    let all = serials + movies
    for start in stride(from: 0, to: all.count, by: Self.detailLimit) {
      let chunk = Array(all[start..<min(all.count, start + Self.detailLimit)])
      let versions = Dictionary(uniqueKeysWithValues: chunk.map { ($0.id, version($0)) })
      details.merge(await titleDetails(for: chunk, serverListed: listed, versions: versions)) { _, new in new }
    }
    // A place that came without its title (iCloud, the viewer's earlier accounts) has no entry
    // above: the payload just fetched draws it, or the card shows no place until the title's
    // page is opened once (Sasha, 2026-12-28).
    var placeByID = localByID
    for (id, record) in localProgressStore.lastPlayedByItemID() where placeByID[id] == nil {
      guard let item = details[id] else { continue }
      placeByID[id] = LocalWatchEntry(item: item, position: record.position, duration: record.duration,
                                      season: record.season, episode: record.episode,
                                      updatedAt: record.updatedAt.timeIntervalSince1970)
    }
    // Plain loops, no local function: Xcode 26.6's Release build (TestFlight) refused a
    // local function capturing `localByID` ("sending 'localByID' risks causing data races").
    var serialCards: [MediaCard] = []
    var movieCards: [MediaCard] = []
    for (index, list) in [serials, movies].enumerated() {
      for item in list {
        guard let card = Self.card(for: item,
                                   detail: details[item.id],
                                   history: nil,
                                   finishedEpisodes: [:],
                                   local: placeByID[item.id],
                                   isInHistory: localByID[item.id] != nil,
                                   isInWatchlist: followedIDs.contains(item.id),
                                   cached: nil,
                                   versionInTitle: true) else { continue }
        if index == 0 { serialCards.append(card) } else { movieCards.append(card) }
      }
    }
    return (serialCards, movieCards)
  }

  /// A card of the guest «Недосмотрено». Played from another source it goes on from here as
  /// signed in; a Кинопаб title opens its page, nothing plays it without the account.
  static func guestUnfinishedCard(_ title: KeptUnfinishedTitle) -> MediaCard {
    let item = title.item
    var local = title.local
    if let entry = local, entry.watch.isFinished, let next = KinoPubKeptLibrary.nextEpisode(after: entry) {
      // From its start, and across a season's end: the count alone offers S1E9 after the last one.
      local = LocalWatchEntry(item: entry.item, position: 0, duration: 0, season: next.season,
                              episode: next.episode, updatedAt: entry.updatedAt)
    }
    if ExternalTitle(itemID: item.id) != nil, let entry = local,
       let card = card(for: item, detail: item.isEpisodicType ? nil : entry.item, history: nil,
                       finishedEpisodes: [:], local: entry, isInHistory: true, isInWatchlist: false,
                       cached: nil, versionInTitle: true) {
      return card
    }
    let named = WorkerTitles.known(item)
    let entry = local
    let isSeries = item.isEpisodicType || entry?.season != nil
    return MediaCard(id: item.id, posterURL: item.posters.medium, title: named.localizedTitle,
                     progress: title.progress,
                     landscapeImageURL: MediaCard.titleWideArtwork(posters: item.posters)
                       ?? ExternalTitle.wideCover(itemID: item.id, kinopoisk: item.kinopoisk),
                     overlayLabel: isSeries ? overlayLabel(titleID: item.id, isSeries: true, season: entry?.season, episode: entry?.episode,
                                                           seasonCount: entry?.item.seasons?.count, name: nil) : nil,
                     itemID: item.id, video: entry?.episode, season: entry?.season,
                     isSeries: isSeries, isInHistory: entry != nil, primaryAction: .openDetail)
  }

  /// A foreground check uses only lists fetched in the last few seconds, so another
  /// device's plays do not have to wait for the ordinary three-minute lifetime.
  private func fetchContinueWatchingCards(limit: Int? = nil, forceLists: Bool = false) async throws -> [MediaCard] {
    let rules = ContinueWatchingPreferences.rules
    let cap = limit ?? rules.maxItems
    let watching = WatchingListCache.shared
    let knownAdds = rules.includesBookmarks ? BookmarkMembershipStore.shared.addedDates() : [:]
    @MainActor @Sendable func list(_ key: WatchingListCache.List) async throws -> [WatchingItem] {
      if forceLists { return try await watching.automaticCheck(key, using: itemsService) }
      return try await watching.items(key, using: itemsService)
    }
    async let moviesTask = try? list(.movies)
    async let allSerialsTask = try? list(.serials(subscribed: false))
    async let watchlistTask = try? list(.serials(subscribed: true))
    async let bookmarksTask = recentBookmarks(rules: rules, knownAdds: knownAdds)

    let moviesResult = await moviesTask
    let serialsResult = await allSerialsTask
    let watchlistResult = await watchlistTask
    let bookmarked = await bookmarksTask

    // Each source degrades independently (one endpoint down still shows the other
    // three) — but if every single one failed, this is a network outage, not "the
    // user has nothing to continue watching". Throw so the store keeps the last
    // known-good row instead of caching an empty one.
    if moviesResult == nil, serialsResult == nil, watchlistResult == nil {
      throw ContinueWatchingFetchError.allSourcesFailed
    }

    let movies = moviesResult ?? []
    let serials = serialsResult ?? []
    let watchlist = watchlistResult ?? []
    // No `/v1/history` (Sasha, 2026-11-23): the three watching lists say what is
    // unfinished; dates come from this device and the title payloads only.
    let watchlistIDs = Set(watchlist.map(\.id))
    let unfinishedIDs = Set(movies.map(\.id) + serials.map(\.id))
    let localEntries = localProgressStore.allEntries()
    let localByID = Dictionary(uniqueKeysWithValues: localEntries.map { ($0.id, $0) })
    // Dates and play heads straight from the resume points: a play counts for the order
    // even when the title's payload is missing (it just cannot draw a card from it).
    let plays = localProgressStore.lastPlayedByItemID()
    let lastSeen = plays.mapValues(\.updatedAt)
    let cached = store.cards(.continueWatching)
    let cachedByID = Dictionary(cached.map { ($0.itemID, $0) }, uniquingKeysWith: { _, last in last })

    var pool = ContinueWatchingOrder.mergePool(movies: movies, serials: serials, watchlist: watchlist)

    // This device's plays can lead the server. A finished series episode may have a
    // successor. A local-only film needs to still be in progress and past the entry floor.
    for entry in localEntries {
      let isSeries = entry.item.isEpisodicType || entry.season != nil
      if entry.watch.isFinished, !isSeries { continue }
      if !pool.contains(where: { $0.id == entry.id }),
         entry.watch.isFinished || entry.watch.earnsContinueWatchingCard {
        pool.append(WatchingItem(mediaItem: entry.item))
      }
    }

    var bookmarkedAt: [Int: Date] = [:]
    if !bookmarked.isEmpty {
      bookmarkedAt = ContinueWatchingOrder.bookmarkDates(
        folders: bookmarked.map { (updated: $0.updated, itemIDs: $0.items.map(\.id)) },
        knownAdds: knownAdds
      )
      for item in bookmarked.flatMap(\.items)
      where bookmarkedAt[item.id] != nil && !pool.contains(where: { $0.id == item.id }) {
        pool.append(WatchingItem(mediaItem: item))
      }
    }

    // A finished film stays out even if it was added to a bookmark folder.
    pool.removeAll { item in
      !item.isEpisodicType && localByID[item.id]?.watch.isFinished == true
    }

    // The details payload gives the server's watch state for local plays and bookmarks.
    let serverListed = unfinishedIDs.union(watchlistIDs)
    // Refresh the details payload when the server's counts or local viewing activity change.
    let version = ContinueWatchingDetailCache.version(of:)

    // "When did the new episode come out" is only on the title's payload (`updated_at`);
    // the list carries none. It is sorted by that date, newest first (live 2026-10-25),
    // so the row's worth from its top is all that can make the row.
    let released = Array(watchlist.filter(\.hasNewEpisodes).prefix(cap))
    var details = await titleDetails(for: released,
                                     serverListed: serverListed,
                                     versions: Dictionary(uniqueKeysWithValues: released.map { ($0.id, version($0)) }))

    let candidates = pool.map { item in
      ContinueWatchingOrder.Candidate(
        item: item,
        lastSeen: lastSeen[item.id],
        position: plays[item.id]?.position,
        isSubscribed: watchlistIDs.contains(item.id),
        updatedAt: details[item.id].flatMap { $0.updatedAt > 0 ? Date(timeIntervalSince1970: TimeInterval($0.updatedAt)) : nil },
        bookmarkedAt: bookmarkedAt[item.id],
        isListedUnfinished: unfinishedIDs.contains(item.id)
      )
    }
    // The whole ranking, drawn from the top until the row is full: a series whose every
    // episode is watched ranks by its last play and has no card (`playAgain`), and four
    // such titles at the top left the row at 11 (2026-10-25). Payloads are asked for a
    // batch at a time, so a full row costs no more than it did.
    let ranked = ContinueWatchingOrder.ranked(candidates, rules: rules, limit: pool.count)
    Self.logRanking(ranked, plays: plays)
    var cards: [MediaCard] = []
    var next = 0
    var rounds = 0
    while cards.count < cap, next < ranked.count, rounds < Self.drawRounds {
      rounds += 1
      let batch = Array(ranked[next..<min(ranked.count, next + cap - cards.count + Self.spareCards)])
      next += batch.count
      let items = batch.map(\.item)
      let versions = Dictionary(uniqueKeysWithValues: items.map { ($0.id, version($0)) })
      details.merge(await titleDetails(for: items, serverListed: serverListed, versions: versions)) { _, new in new }
      await nameOfferedEpisodes(in: items.compactMap { details[$0.id] })
      cards += batch.compactMap { entry in
        let item = entry.item
        var card = Self.card(for: item,
                             detail: details[item.id],
                             history: nil,
                             finishedEpisodes: [:],
                             local: localByID[item.id],
                             isInHistory: localByID[item.id] != nil,
                             isInWatchlist: watchlistIDs.contains(item.id),
                             cached: cachedByID[item.id],
                             reason: entry.reason)
        card?.continueWatchingActivityDate = entry.activityDate
        return card
      }
    }
    return Array(cards.prefix(cap))
  }

  /// One line per fetch: why each title ranks where it does, and whether its play date is
  /// this device's. Public, so a pasted Pulse / Console log answers "why is this first".
  private static func logRanking(_ ranked: [ContinueWatchingOrder.Ranked], plays: [Int: WatchRecordValue]) {
    let entries = ranked.map { entry -> String in
      let reason: String
      switch entry.reason {
      case .watched: reason = "watched"
      case .released: reason = "released"
      case .bookmarked: reason = "bookmarked"
      case .unfinished: reason = "unfinished"
      }
      let activity = entry.activityDate == .distantPast ? "-" : String(Int(entry.activityDate.timeIntervalSince1970))
      let local = plays[entry.item.id].map { String(Int($0.updatedAt.timeIntervalSince1970)) } ?? "-"
      return "\(entry.item.id):\(reason)@\(activity) local=\(local)"
    }.joined(separator: " ")
    Logger.app.info("ContinueWatching fetch: \(entries, privacy: .public)")
  }

  /// One line per read-time overlay: the snapshot's age, this device's play dates for the
  /// titles on the row, and the order that comes out.
  private static func logOverlay(plan: ContinueWatchingLocalOverlay.Plan,
                                 stored: [MediaCard],
                                 playedAt: [Int: Date],
                                 snapshotTakenAt: Date?) {
    let onRow = Set(stored.map(\.itemID))
    let plays = playedAt.filter { onRow.contains($0.key) }
      .sorted { $0.value > $1.value }
      .map { "\($0.key)@\(Int($0.value.timeIntervalSince1970))" }
      .joined(separator: " ")
    let snapshot = snapshotTakenAt.map { String(Int($0.timeIntervalSince1970)) } ?? "-"
    let order = plan.order.map(String.init).joined(separator: ",")
    let inserted = plan.insertIDs.map(String.init).joined(separator: ",")
    let line = "snapshot=\(snapshot) plays=[\(plays)] order=[\(order)] inserted=[\(inserted)]"
    // The overlay runs on every assemble and every player tick: log a change, not a repeat.
    guard line != lastOverlayLog else { return }
    lastOverlayLog = line
    Logger.app.info("ContinueWatching overlay: \(line, privacy: .public)")
  }

  private static var lastOverlayLog = ""

  /// Drawn past what the row still needs, for cards that turn out to have nothing to offer.
  private static let spareCards = 4

  /// Batches drawn at most — a long account's ranking runs to a hundred titles, and three
  /// batches of payloads is where a row that still is not full has to settle.
  private static let drawRounds = 3

  /// Bookmark folders added to within the window, newest first, with their first page
  /// of items (newest first too). A failure is no bookmarks, not a failed row.
  /// Folder list and pages go through `BookmarkFoldersStore` + `ContentStore` — no
  /// parallel raw `/v1/bookmarks` from this path.
  private func recentBookmarks(
    rules: ContinueWatchingOrder.Rules, knownAdds: [Int: Date]
  ) async -> [(updated: Date, items: [MediaItem])] {
    guard rules.includesBookmarks else { return [] }
    let folders = await BookmarkFoldersStore.shared.refreshIfStale(using: itemsService)
    let now = Date()
    var recentByFolder: [Int: Date] = [:]
    for (itemID, addedAt) in knownAdds where now.timeIntervalSince(addedAt) <= rules.window {
      for folderID in BookmarkMembershipStore.shared.folderIDs(for: itemID) {
        recentByFolder[folderID] = max(recentByFolder[folderID] ?? .distantPast, addedAt)
      }
    }
    let fresh = folders.recentlyUpdatedFirst()
      .map { folder in
        let updated = Date(timeIntervalSince1970: TimeInterval(folder.updated))
        let latest = max(updated, recentByFolder[folder.id] ?? .distantPast)
        return (folder: folder, updated: updated, latest: latest)
      }
      .filter {
        ($0.folder.count != "0" || recentByFolder[$0.folder.id] != nil) &&
          now.timeIntervalSince($0.latest) <= rules.window
      }
      .sorted { $0.latest > $1.latest }
      .prefix(Self.bookmarkFolderLimit)
    var result: [(updated: Date, items: [MediaItem])] = []
    for (folder, updated, _) in fresh {
      let items = await folderMediaItems(id: folder.id)
      result.append((updated, items))
    }
    return result
  }

  /// First page of a bookmark folder via `ContentStore` (coalesced + TTL).
  private func folderMediaItems(id: Int) async -> [MediaItem] {
    await store.refreshIfStale(.folder(id)) { [itemsService] in
      try await itemsService.fetchBookmarkItems(id: "\(id)", page: nil).items.map(RowItem.title)
    }
    return store.cards(.folder(id)).compactMap { ListedItemCache.shared.item(id: $0.id) }
  }

  /// Folders looked into per refresh. The row takes at most `maxBookmarks` bookmarks,
  /// and those come from the folders added to last.
  private static let bookmarkFolderLimit = 3

  /// How many titles one refresh may fetch payloads for: the whole row. Anything past it
  /// is a guess from counts (`ContinueWatchingEpisode.forSeries`).
  private static let detailLimit = ContinueWatchingOrder.maxItems + spareCards

  /// Payloads already fetched this session, with the version they answered
  /// (`fetchContinueWatchingCards`). A refresh reuses one until its title moves, and so
  /// does the next launch (`ContinueWatchingDetailCache`, on disk; tvOS may purge it).
  private static var detailCache: ContinueWatchingDetailCache { .shared }

  /// Payload requests in flight at once (`titleDetails`).
  private static let detailConcurrency = 4

  /// A watch mark on this title: its kept payload says what was watched before it. A
  /// bookmark's version (the folder's counts, no local play) does not move with the mark,
  /// so the refetch after it painted the old card back — «Отметить просмотренным» on
  /// «Пираты XXI века» in «Продолжить» left it there (Sasha, 2026-11-30).
  static func forgetTitleDetails(_ itemID: Int) {
    detailCache.forget(itemID)
  }

  /// The series behind the cards, because **only the title itself knows where its
  /// seasons end and which episodes the server counts as watched.** Without it the row
  /// offered "S1, E9" on an eight-episode season (nothing to play at all) and re-offered
  /// an episode whose last five minutes were credits.
  ///
  /// **A title the server's watching lists do not carry** — it came in from history or
  /// this device — is always asked for, film or series. Leaving the lists is how the server
  /// says "done", and history only has a play head, which our time window judges
  /// differently from the server's own watched flag: VisionQuest S1E2 at 2434 of 2706 s
  /// was watched on the detail page and "in progress" here (2026-10-16). The payload's
  /// flags are the same answer the detail page gives.
  ///
  /// Every series is asked for too: only its payload knows where seasons end and which
  /// episodes the server counts as watched. A guess from counts offered Invasion
  /// Every series, multi-version film (`subtype: multi`) and concert is asked for, plus
  /// non-listed titles: only the title itself knows where seasons end, what the server
  /// counts as watched, and which version/cut or concert set is in progress. A payload is
  /// reused while its title has not moved (`versions`), so a refresh after nothing
  /// happened costs no request. Remaining slots inside `detailLimit` also fetch listed
  /// single-video films (for sneak-peek metadata or genre-filed concerts).
  private func titleDetails(for items: [WatchingItem],
                            serverListed: Set<Int>,
                            versions: [Int: String]) async -> [Int: MediaItem] {
    var byID: [Int: MediaItem] = [:]
    // A reply that lands after an account switch must not be kept for the next account.
    let cacheGeneration = Self.detailCache.generation
    var priorityIDs: [Int] = []
    var secondaryIDs: [Int] = []
    // Kept payloads whose episodes still stand (same `total`): only their marks moved, so
    // `/v1/watching?id=` (1–3 KB) answers instead of the whole title (15–70 KB; Sasha's
    // Mac, 2026-12-13).
    var marksOnly: [Int: (item: MediaItem, payloadAt: Date)] = [:]
    for item in items {
      if let version = versions[item.id],
         var hit = Self.detailCache.item(id: item.id, version: version)
           ?? Self.detailCache.itemExplainedLocally(id: item.id, version: version,
                                                    plays: localProgressStore.records(forItem: item.id)) {
        // This device's plays since the payload was fetched: the episode it finished or
        // stopped in reads as it is now, so the card offers the right next one without
        // asking kino.pub again (Sasha, 2026-12-13).
        if let fetchedAt = Self.detailCache.fetchedAt(id: item.id) {
          localProgressStore.layPositions(over: &hit, writtenAfter: fetchedAt)
        }
        hit.stampSeasons()
        byID[item.id] = hit
        continue
      }
      if item.isEpisodicType, let version = versions[item.id],
         let kept = Self.detailCache.kept(id: item.id),
         ContinueWatchingDetailCache.sameEpisodes(from: kept.version, to: version) {
        marksOnly[item.id] = (kept.item, kept.payloadAt)
      }
      if !serverListed.contains(item.id) || item.isEpisodicType || item.isMultiVersion || item.isConcert {
        priorityIDs.append(item.id)
      } else {
        secondaryIDs.append(item.id)
      }
    }
    let ids = Array((priorityIDs + secondaryIDs).prefix(Self.detailLimit))
    guard !ids.isEmpty else { return byID }

    // At most `detailConcurrency` payloads in flight: sixteen at once on every return to
    // the app is a burst kino.pub reads as a bot (account banned 2026-12-03).
    // Marks are as of the request, not its answer: a play written while it was in
    // flight must still be laid over the kept payload next time.
    let requestedAt = Date()
    return await withTaskGroup(of: (Int, MediaItem?, Bool).self) { group in
      var pending = ids.makeIterator()
      let service = itemsService
      let actions = actionsService
      for _ in 0..<Self.detailConcurrency {
        guard let id = pending.next() else { break }
        let base = marksOnly[id]?.item
        group.addTask { await Self.fetchTitleDetail(id: id, over: base, using: service, actions: actions) }
      }
      for await (id, fetched, marksOnlyRefresh) in group {
        if let next = pending.next() {
          let base = marksOnly[next]?.item
          group.addTask { await Self.fetchTitleDetail(id: next, over: base, using: service, actions: actions) }
        }
        guard let item = fetched else { continue }
        byID[id] = item
        if let version = versions[id] {
          Self.detailCache.store(item, id: id, version: version, generation: cacheGeneration,
                                 payloadAt: marksOnlyRefresh ? marksOnly[id]?.payloadAt : requestedAt,
                                 now: requestedAt)
        }
      }
      return byID
    }
  }

  /// How long the row waits for names before drawing. Late ones are kept for the player
  /// and the next refresh.
  private static let namingWait: Swift.Duration = .seconds(1)

  /// Translates the offered episodes kino.pub names in the other language, so the card and
  /// the player opened from it say the name the title page would (Sasha, 2026-12-23).
  /// Nothing is asked for a name already known; TMDB's lists come from the metadata cache.
  private func nameOfferedEpisodes(in titles: [MediaItem]) async {
    guard DetailsEnrichmentPreferences.metadataFetchingEnabled else { return }
    let service = metadataService
    let jobs = titles.compactMap { title -> (identity: MediaIdentity, season: Season)? in
      guard title.isSeries, let (season, episode) = title.primaryEpisode,
            let name = episode.displayName, !EpisodeTitle.isWritten(name) else { return nil }
      return (MediaIdentity(mediaItem: title), season)
    }
    guard !jobs.isEmpty else { return }
    let (finished, done) = AsyncStream<Void>.makeStream()
    Task {
      await withTaskGroup(of: Void.self) { group in
        for job in jobs {
          group.addTask {
            let number = KinoPubMediaMapping.seasonNumber(job.season)
            async let russian = service.schedule(for: job.identity, season: number, language: "ru")
            async let english = service.schedule(for: job.identity, season: number, language: "en-US")
            let rows = await russian + english
            EpisodeNames.shared.remember(KinoEpisodeGrid.translatedNames(season: job.season, rows: rows))
          }
        }
      }
      done.finish()
    }
    Task {
      try? await Task.sleep(for: Self.namingWait)
      done.finish()
    }
    for await _ in finished {}
  }

  nonisolated private static func fetchTitleDetail(id: Int, over base: MediaItem?,
                                                   using itemsService: VideoContentService,
                                                   actions: UserActionsService) async -> (Int, MediaItem?, Bool) {
    if let base {
      // Marks only. A reply that names an episode the kept payload lacks means the title
      // changed after all: the whole payload then, once.
      // A failed call (kino.pub down) is not retried as a bigger one.
      guard let marks = try? await actions.fetchWatchMark(id: id, video: nil, season: nil) else {
        return (id, nil, false)
      }
      if var item = ContinueWatchingDetailCache.overlaying(marks, on: base) {
        item.stampSeasons()
        return (id, item, true)
      }
    }
    var item = try? await itemsService.fetchDetails(
      for: "\(id)",
      excludeLinks: FeatureFlags.seriesDetailsWithoutLinks
    ).item
    // Every `/v1/watching*` call keys on the item id, and an episode only carries
    // it once its season has been stamped — see `Episode.metadata`.
    item?.stampSeasons()
    return (id, item, false)
  }

  /// Continue-watching cards are landscape wide covers — episode stills are too
  /// anonymous to recognise a title from across the room. History still supplies the
  /// S/E label and resume bar; local progress fills gaps before the server catches up.
  static func card(for item: WatchingItem,
                           detail: MediaItem?,
                           history: HistoryEntry?,
                           finishedEpisodes: [Int: Set<Int>],
                           local: LocalWatchEntry?,
                           isInHistory: Bool,
                           isInWatchlist: Bool,
                           cached: MediaCard?,
                           reason: ContinueWatchingOrder.Reason? = nil,
                           versionInTitle: Bool = false) -> MediaCard? {
    // Both can be kept from before our server named the title.
    let item = WorkerTitles.known(item)
    let detail = detail.map(WorkerTitles.known)
    let isSeries = item.isEpisodicType
    let video: Int?
    let season: Int?
    // True while the viewer is mid-video: only then do a progress bar and a "N left"
    // label belong on the card. A film is always "resuming" — there is one video.
    var isResuming = true
    // A title in several videos: the one the card offers, with its own progress and runtime.
    var offeredVersion: PlaybackVariant?

    if isSeries {
      // The newest history row is where the viewer *was*, not what to play next: on a
      // finished episode this offered it again, with its full runtime under it.
      if let detail, detail.isSeries {
        // The title's own answer, and the same one the detail page's Play button gives —
        // first episode the server does not count as watched, across season boundaries.
        // `playAgain` means there is no such episode: every *on-service* one is watched
        // (unreleased placeholders do not count), and a caught-up series has no business
        // in Continue Watching while the rail says «через N дней».
        guard detail.playbackAction != .playAgain,
              let (nextSeason, episode) = detail.primaryEpisode,
              episode.isOnService else { return nil }
        video = episode.number
        season = nextSeason.number
        isResuming = episode.watchProgress.isResumable
      } else {
        // No payload for this one (request failed, or past the fetch cap): fall back to
        // what history and the counters can say. Which season the viewer is in, and
        // everything history says they finished in it — history is ordered by when a
        // row was played, so the newest row is not the furthest episode.
        let currentSeason = history?.media?.snumber ?? local?.season ?? cached?.season
        let next = ContinueWatchingEpisode.forSeries(
          local: local.map { ($0.season, $0.episode, $0.watch.isFinished) },
          history: history.map { ($0.media?.snumber, $0.media?.number, $0.watchProgress?.isFinished ?? false) },
          finishedInSeason: currentSeason.flatMap { finishedEpisodes[$0] } ?? [],
          watchedCount: item.watched,
          total: item.total
        )
        // Live sources beat the last snapshot's S/E — trusting cache here is why
        // a refetch left the same episode on screen after another device moved on.
        if next.hasEpisode {
          video = next.episode
          season = next.season ?? cached?.season
          isResuming = next.isResuming
        } else if (item.new ?? 0) > 0 {
          video = cached?.video
          season = cached?.season ?? next.season
          isResuming = cached?.progress != nil
        } else if case .bookmarked = reason {
          // Play will resolve the first available episode when it fetches the title.
          video = nil
          season = nil
          isResuming = false
        } else {
          return nil
        }
      }
    } else if let detail, detail.playbackVariants.count > 1 {
      // A title in several videos — a concert in sets, a film's cuts (`subtype: multi`):
      // prefer the variant currently being watched, else the first unwatched one.
      let choices = detail.playChoices
      let localResumableVideo = (local?.watch.isResumable == true) ? local?.episode : nil
      let next = localResumableVideo.flatMap { videoNumber in
        choices.first(where: { $0.number == videoNumber && !$0.isWatched })
      } ?? (detail.isMultiVersion
            ? choices.first(where: { !$0.isWatched && $0.watchProgress.hasStarted })
            : nil)
        ?? choices.first(where: { !$0.isWatched })
      guard let next else { return nil }
      video = next.number
      season = nil
      offeredVersion = next
    } else {
      // The film's own flag, when we asked for it: watched is watched, whatever the play
      // head says about the credits.
      if let detail, detail.playbackAction == .playAgain { return nil }
      video = history?.media?.number ?? local?.episode ?? 1
      season = nil
    }

    // The episode the card actually offers, when the payload gave us one — its own
    // progress and runtime, not the previous episode's.
    let offered = detail?.seasons?
      .first { $0.number == season }?.episodes
      .first { $0.number == video }
    let localSeasons = local?.item.seasons
    let seasonCount = (detail?.seasons ?? localSeasons)?.count ?? cached?.seasonCount
      ?? SeasonCountStore.shared.count(of: item.id)
    let localEpisode = localSeasons?.first { $0.number == season }?.episodes
      .first { $0.number == video }
    let filmVideo = detail?.videos?.first { $0.number == video }
    let resumableLocal = isSeries && (local?.season != season || local?.episode != video) ? nil : local
    let resumableHistory = isSeries && (history?.media?.snumber != season || history?.media?.number != video)
      ? nil : history
    let sameCachedVideo = cached?.season == season && cached?.video == video
    // Episode resume only — never serial watched/total (that is not a scrubber) — and
    // never the *previous* episode's progress under a fresh one.
    let episodeProgress = (offeredVersion?.watchProgress.resumeFraction)
      ?? (isResuming ? (offered?.watchProgress.resumeFraction ?? resumableLocal?.watch.resumeFraction
        ?? filmVideo?.watchProgress.resumeFraction ?? resumableHistory?.progress) : nil)
    let durationSeconds = [offered?.duration, offeredVersion?.duration, filmVideo?.duration,
                           localEpisode?.duration, sameCachedVideo ? cached?.durationSeconds : nil,
                           Self.durationSeconds(history: resumableHistory, local: resumableLocal)]
      .compactMap { $0 }.first { $0 >= 60 }
    // The offered episode, named when the payload names it. Settings › Spoilers:
    // an episode not started yet keeps its name off the card (Up Next reads this list).
    let episodeName = offered?.displayName ?? localEpisode?.displayName
    let hideEpisodeTitle = offered.map(EpisodeSpoilers.hidesTitle)
      ?? localEpisode.map(EpisodeSpoilers.hidesTitle)
      ?? EpisodeSpoilers.hidesTitle(progress: episodeProgress, isWatched: false)
    let episodeOverlay = Self.overlayLabel(titleID: item.id, isSeries: isSeries, season: season, episode: video,
                                           seasonCount: seasonCount,
                                           name: hideEpisodeTitle ? nil : episodeName)
    // The episodes after the one offered: `new` counts the offered one too, so «+ ещё 1»
    // showed with nothing past it (Sasha, 2026-10-30). The label itself is off for now
    // (`MediaCardView.showsMoreEpisodesCount`).
    let newCount = item.new.flatMap { $0 > 1 ? $0 - 1 : nil }

    let posters = detail?.posters ?? history?.item.posters ?? local?.item.posters ?? item.posters
    let wide = MediaCard.titleWideArtwork(posters: posters)
      ?? Self.landscapeImageURL(for: item, history: history, local: local)
    let presentation = MediaPresentationProfile(type: item.type, genres: detail?.genres ?? [])
    let localized = detail?.localizedTitle ?? item.localizedTitle
    let original = detail.flatMap { $0.originalTitle != $0.localizedTitle ? $0.originalTitle : nil }
      ?? item.originalTitle
    var title = presentation.cardTitle(localized: localized, original: original)
    var concertShow: String?
    if offeredVersion != nil {
      // Several videos: the title on one line, the one in progress under it.
      title = Self.joinedConcertTitle(title)
    } else if presentation.kind == .concert, let split = Self.splitConcertTitle(title) {
      // One video: the artist, then the show — «Peter Gabriel» / «New Blood - Live…».
      title = split.artist
      concertShow = split.show
    }
    // The details can reveal a play from another device that was missing in the lists.
    let cardReason: ContinueWatchingOrder.Reason?
    if case .bookmarked = reason, detail?.playbackAction == .resume {
      cardReason = .unfinished
    } else {
      cardReason = reason
    }
    var overlay = Self.continueWatchingSubtitle(
      isSeries: isSeries,
      episodeLabel: episodeOverlay,
      offeredVersionName: offeredVersion?.name,
      concertShow: concertShow,
      reason: cardReason
    )
    // «Недосмотрено»: a film's version on the title line, «Амадей · Театральная версия»,
    // so every film card there is one line (Sasha, 2026-11-29).
    if versionInTitle, !isSeries, let version = overlay {
      title = [title, version].joined(separator: " · ")
      overlay = nil
    }
    // kino.pub's frame of what the card offers. Under the pointer `MediaCardView` asks the
    // worker for the title page's own picture of it and keeps this as the fallback.
    // Settings › Spoilers: an unwatched next episode keeps that frame off hover / focus.
    let hideEpisodeStill = offered.map(EpisodeSpoilers.blursStill)
      ?? localEpisode.map(EpisodeSpoilers.blursStill)
      ?? EpisodeSpoilers.blursStill(progress: episodeProgress, isWatched: false)
    let hoverStill = hideEpisodeStill ? nil
      : [offered?.thumbnail, offeredVersion?.thumbnail, localEpisode?.thumbnail,
         resumableHistory?.media?.thumbnail, sameCachedVideo ? cached?.hoverStillURL : nil]
        .compactMap { $0 }.first { !$0.isEmpty }
    let unwatched = (isSeries && isInWatchlist)
      ? item.unwatchedCount.flatMap { $0 > 0 ? $0 : nil }
      : nil
    let typeKey = detail?.type ?? item.type
    let genres = detail.map { KinoPubMediaMapping.genres($0.genres, type: typeKey) } ?? []
    let year = detail.flatMap { $0.year > 0 ? $0.year : nil }
    var card = MediaCard(id: item.id,
                     posterURL: posters.medium.isEmpty ? item.posters.medium : posters.medium,
                     title: title,
                     subtitle: original,
                     progress: episodeProgress,
                     badge: newCount.map { "+\($0)" },
                     backdropURL: wide,
                     hasSpecifiedWideArtwork: posters.hasSpecifiedWide,
                     landscapeImageURL: wide ?? ExternalTitle.wideCover(
                       itemID: item.id, imdb: detail?.imdb ?? local?.item.imdb, kinopoisk: detail?.kinopoisk ?? item.kinopoisk),
                     overlayLabel: overlay,
                     offeredName: offeredVersion?.name,
                     hoverStillURL: hoverStill.flatMap { $0.isEmpty ? nil : $0 },
                     itemID: item.id,
                     video: video,
                     season: season,
                     seasonCount: seasonCount,
                     mediaID: isResuming ? history?.media?.id : nil,
                     isWatched: false,
                     isSeries: isSeries,
                     isInHistory: isInHistory,
                     viewerState: ViewerState(isFollowing: isSeries ? isInWatchlist : nil),
                     year: year,
                     unwatchedEpisodes: unwatched,
                     durationSeconds: durationSeconds,
                     genres: genres,
                     primaryAction: .play,
                     imdbID: detail?.imdb ?? local?.item.imdb,
                     kinopoiskID: detail?.kinopoisk ?? item.kinopoisk,
                     originalTitle: presentation.hasBilingualTitle ? original : nil)
    card.continuePeekHint = Self.continuePeekHint(for: cardReason)
    // The line names the episode or a film's version, not a reason or a concert's show:
    // on a lettered cover the tvOS rail drops « ∙ Title» after it (Sasha, 2026-12-01).
    let trimmedOverlay = overlay?.trimmingCharacters(in: .whitespacesAndNewlines)
    let namedVideo = isSeries ? episodeOverlay
      : (presentation.kind == .concert ? nil : offeredVersion?.name)
    card.overlayNamesVideo = trimmedOverlay?.isEmpty == false
      && trimmedOverlay == namedVideo?.trimmingCharacters(in: .whitespacesAndNewlines)
    return card
  }

  /// Line 2 of a Continue Watching card — never more than two lines on the card total.
  /// - Series: the reason for a bookmark-only title, otherwise the offered episode.
  /// - Non-series: offered version (`subtype: multi` or multi-set concert), else the
  ///   concert's show half (after `/`), else the reason («В закладках» / «Недосмотрено»).
  static func continueWatchingSubtitle(isSeries: Bool,
                                       episodeLabel: String?,
                                       offeredVersionName: String?,
                                       concertShow: String?,
                                       reason: ContinueWatchingOrder.Reason?) -> String? {
    func nonEmpty(_ value: String?) -> String? {
      let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
      return trimmed?.isEmpty == false ? trimmed : nil
    }
    if isSeries {
      if case .bookmarked = reason { return continueReasonLabel(for: reason) }
      return nonEmpty(episodeLabel)
    }
    if let version = nonEmpty(offeredVersionName) {
      return version
    }
    if let concertShow = nonEmpty(concertShow) {
      return concertShow
    }
    return continueReasonLabel(for: reason)
  }

  /// Card line 2 when the card uses its reason as the subtitle.
  static func continueReasonLabel(for reason: ContinueWatchingOrder.Reason?) -> String? {
    switch reason {
    case .bookmarked:
      return String(localized: "Bookmarked")
    case .unfinished, .watched:
      return String(localized: "Left Unfinished")
    case .released, .none:
      return nil
    }
  }

  /// Sneak-peek secondary for Continue Watching when genre is not the right answer.
  static func continuePeekHint(for reason: ContinueWatchingOrder.Reason?) -> String? {
    switch reason {
    case .bookmarked:
      return String(localized: "Bookmarked")
    // A film played on this device is `.watched`, and its card says the same reason
    // (`continueReasonLabel`); without the hint tvOS drew that reason as the caption.
    case .unfinished, .watched:
      return String(localized: "Left Unfinished")
    case .released, .none:
      return nil
    }
  }

  private static func durationSeconds(history: HistoryEntry?, local: LocalWatchEntry?) -> Int? {
    if let duration = history?.media?.duration, duration >= 60 { return duration }
    if let duration = local?.duration, duration >= 60 { return Int(duration) }
    return nil
  }

  /// The title's wide cover, as Library Continue and History show it — not the episode's
  /// thumbnail. kino.pub's thumbnail is a random frame of the episode, often black, and
  /// says nothing about which show it is (Sasha, 2026-10-16). The still is left only for a
  /// title with no wide art at all; a 2:3 poster is never cropped into the 16:9 box. Live,
  /// every title on the row had one (24 of 24 answered 200, 2026-10-16).
  private static func landscapeImageURL(for item: WatchingItem,
                                        history: HistoryEntry?,
                                        local: LocalWatchEntry?) -> String? {
    let posters = history?.item.posters ?? local?.item.posters ?? item.posters
    let still = history?.media?.thumbnail.flatMap { $0.isEmpty ? nil : $0 }
    return MediaCard.titleWideArtwork(posters: posters) ?? still
  }

  /// Says whichever episode the card is actually offering — it used to derive its own
  /// S/E from history and could disagree with the one Play would open.
  private static func overlayLabel(titleID: Int?, isSeries: Bool, season: Int?, episode: Int?,
                                   seasonCount: Int?, name: String? = nil) -> String? {
    guard isSeries else { return nil }
    guard let episode else { return nil }
    return EpisodeText(season: season.flatMap { $0 > 0 ? $0 : nil }, number: episode,
                       name: name, seasonCount: seasonCount, noun: .of(titleID)).text(for: .continueWatchingCard)
  }

  /// A concert's card title «Artist – Show» (`MediaPresentationProfile.cardTitle`, or
  /// kino.pub's own «Artist: Show»), split at its first separator.
  static func splitConcertTitle(_ title: String) -> (artist: String, show: String)? {
    for separator in [" – ", " — ", ": "] {
      if let range = title.range(of: separator) {
        let artist = title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let show = title[range.upperBound...].trimmingCharacters(in: .whitespaces)
        if !artist.isEmpty, !show.isEmpty { return (artist, show) }
      }
    }
    return nil
  }

  /// «Peter Gabriel: New Blood - Live…» — one line, the artist and the show.
  static func joinedConcertTitle(_ title: String) -> String {
    guard let split = splitConcertTitle(title) else { return title }
    return "\(split.artist): \(split.show)"
  }

  // MARK: - Home sections

  private func fetchHomeSectionItems(_ spec: HomeSectionSpec, excludeConcerts: Bool) async throws -> [RowItem] {
    guard let filter = spec.resolvedFilter(excludeConcerts: excludeConcerts) else { return [] }
    let data = try await fetchSpecPage(spec, filter: filter, page: nil)
    freshPageTotals[spec.id] = max(data.pagination.total, 1)
    return data.items.map(Self.item(for:))
  }

  private func fetchSpecPage(_ spec: HomeSectionSpec, filter: LibraryFilter,
                             page: Int?) async throws -> PaginatedData<MediaItem> {
    if let shortcut = spec.shortcut {
      return try await itemsService.fetch(shortcut: shortcut, filter: filter, page: page,
                                          perPage: Self.shelfPageSize)
    }
    return try await itemsService.fetchItems(filter: filter, page: page, perPage: Self.shelfPageSize)
  }

  private func fetchTopBookmarksCards() async throws -> [MediaCard] {
    let folders = await BookmarkFoldersStore.shared.refreshIfStale(using: itemsService)
    guard !folders.isEmpty else { return [] }
    var seen = Set<Int>()
    var cards: [MediaCard] = []
    for folder in folders.prefix(2) {
      await store.refreshIfStale(.folder(folder.id)) { [itemsService] in
        try await itemsService.fetchBookmarkItems(id: "\(folder.id)",
                                                  page: 1,
                                                  perPage: Self.shelfPageSize).items.map(RowItem.title)
      }
      for card in store.cards(.folder(folder.id)) where seen.insert(card.id).inserted {
        let action = ListedItemCache.shared.item(id: card.id)?.playbackAction
        if action != .playAgain {
          cards.append(card)
        }
      }
    }
    return Array(cards.prefix(Self.shelfPageSize))
  }

  private func fetchLiveChannelsIfNeeded() async {
    guard liveChannels.isEmpty else { return }
    if let channels = try? await itemsService.fetchTVChannels(), !channels.isEmpty,
       authState.userState == .authorized {  // signed out while it was out: drop it
      liveChannels = Array(channels.prefix(Self.shelfPageSize))
    }
  }

  private static func item(for item: MediaItem) -> RowItem {
    BookmarkMembershipStore.shared.seed(from: item)
    return .title(item)
  }

  // MARK: - Collections

  /// First page of curated collections, as poster tiles — `/v1/collections` ships
  /// each collection's own artwork + counters (no per-collection item fetch).
  private func fetchCollectionsPreviewCards() async throws -> [MediaCard] {
    let data = try await collectionsService.fetchCollections(page: nil,
                                                            sort: "views-",
                                                            perpage: Self.shelfPageSize)
    freshPageTotals[Self.collectionsRowID] = max(data.pagination?.total ?? 1, 1)
    // No longer capped at twelve: the row pages like the catalogue shelves now, and a
    // hard cap would have been the thing stopping it. `Route.collections` stays as the
    // full grid for anyone who would rather not scroll sideways.
    return data.collections.map(CollectionMediaCard.make(from:))
  }

  // MARK: - Without kino.pub

  /// The rows shown while no kino.pub account is connected; nil once one is.
  @ObservationIgnored private var guestRows: [MediaRow]?
  /// Guest lists whose last opening failed or timed out. Empty charts are not failures.
  @ObservationIgnored private var failedGuestListIDs: Set<String> = []
  /// Each TMDB card's page as `PersonFilmography` opens one (`Route.details`): the item
  /// with its name, year and poster. By id alone (`Route.detailsById`) the page did not
  /// open from Home on iPhone (2026-12-03).
  @ObservationIgnored private var guestItems: [Int: MediaItem] = [:]

  /// The title page for a card on the TMDB rows, nil for any other card.
  func guestItem(for cardID: Int) -> MediaItem? {
    guestItems[cardID] ?? feed?.item(for: cardID) ?? ServerContinue.shared.item(for: cardID)
  }

  /// Tomorrow as TMDB's `yyyy-MM-dd`: what comes out today is already out.
  nonisolated static func guestTomorrow(now: Date = Date()) -> String {
    guestDay(now.addingTimeInterval(24 * 3600))
  }

  /// A day as TMDB's filters take it.
  nonisolated static func guestDay(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }

  /// A list's titles as the page shows them: out already, or for «Скоро» only what is
  /// still to come, soonest first.
  /// `digitalOnly`: no film that is just in cinemas (`ServiceListStore.digitalOnly`).
  /// `hidesAnime`: for a list that may be made of anime, `AnimeVisibility.hides(inList:)`.
  nonisolated static func guestShown(_ titles: [CatalogTitlesClient.ListTitle], coming: Bool, digitalOnly: Bool = false,
                                     hidesAnime: Bool = AnimeVisibility.isHidden,
                                     today: Date = Date()) -> [CatalogTitlesClient.ListTitle] {
    let titles = hidesAnime ? titles.filter { !$0.isAnime } : titles
    guard coming else {
      return titles.filter { $0.isReleased(today: today) && (!digitalOnly || $0.isDigital(today: today)) }
    }
    // No poster at TMDB yet is a film nobody announced properly: the list's noise.
    return titles.filter { $0.releaseDay != nil && !$0.isReleased(today: today) && $0.hasPoster }
      .sorted { ($0.releaseDay ?? "") < ($1.releaseDay ?? "") }
  }

  /// An opened list's titles. A franchise is shown whole, what is still to come included: its
  /// card counts every part and names the last one's year (Sasha, 2026-12-28: «Пацаны», «Всего
  /// 4», opened on three without «Рассвет Воут» of 2027). Any other list is `guestShown`.
  nonisolated static func openedListShown(_ titles: [CatalogTitlesClient.ListTitle], path: String,
                                          digitalOnly: Bool, hidesAnime: Bool = AnimeVisibility.isHidden,
                                          today: Date = Date()) -> [CatalogTitlesClient.ListTitle] {
    if path.hasPrefix("v1/lists/franchise/") || path.hasPrefix("v1/lists/collection/") { return titles }
    return guestShown(titles, coming: false, digitalOnly: digitalOnly, hidesAnime: hidesAnime, today: today)
  }

  /// «Скоро»: the most awaited 60 of TMDB's films still to come (20 a page); further down
  /// TMDB's popularity is noise (2026-12-04: festival shorts led the grid).
  nonisolated private static let comingPages = 3

  /// «Скоро» whole, for the row and its page alike: the first pages at once, each title once,
  /// for one order by day (`guestShown`). Nil when no page answered.
  nonisolated static func comingTitles(_ path: String,
                                       lookup: CatalogTitlesClient) async -> [CatalogTitlesClient.ListTitle]? {
    let pages = await withTaskGroup(of: (Int, [CatalogTitlesClient.ListTitle]?).self) { group in
      for number in 1...comingPages {
        group.addTask { (number, await lookup.tmdbList(path, page: number)) }
      }
      var out: [Int: [CatalogTitlesClient.ListTitle]] = [:]
      for await (number, titles) in group { out[number] = titles }
      return out
    }
    guard !pages.isEmpty else { return nil }
    var seen = Set<String>()
    return (1...comingPages).flatMap { pages[$0] ?? [] }.filter { seen.insert($0.key).inserted }
  }

  /// What a guest row holds, for its «›» page: the page opens on the row's cards in the
  /// row's order and pages on after them (Sasha, 2026-12-23), as `shelfSeed` does for
  /// kino.pub's shelves.
  struct GuestListSeed {
    let cards: [MediaCard]
    let items: [Int: MediaItem]
    let nextPage: Int
    let reachedEnd: Bool
  }

  /// The guest rows on screen by `seedKey`.
  private(set) static var guestListSeeds: [String: GuestListSeed] = [:]

  /// A row of the feed hands its page what it holds (`HomeFeed.seedPage`).
  static func seedListPage(_ path: String, _ seed: GuestListSeed?) { guestListSeeds[path] = seed }

  /// A list on its service's page and the same list on a common one hold different scores.
  static func seedKey(_ path: String, scoredBy: ServicePage?) -> String {
    scoredBy.map { "\(path)#\($0.rawValue)" } ?? path
  }

  /// The row as drawn, then the titles of it that the hero shows instead: the page starts
  /// with what the row starts with and still holds the whole list.
  static func guestSeedCards(shown: [MediaCard], all: [MediaCard]) -> [MediaCard] {
    let ids = Set(shown.map(\.id))
    return shown + all.filter { !ids.contains($0.id) }
  }

  /// The guest hero: the first six of the page's first TMDB row (trending), picked once,
  /// as the signed-in hero is drawn once per launch. The banner switch still rules.
  private func applyGuestBanner(from built: [MediaRow]) {
    guard supportsHeroBanner, FeatureFlags.homeBannerEnabled else {
      if !bannerCards.isEmpty { bannerCards = [] }
      return
    }
    // Already showing TMDB titles: a refresh leaves the hero alone.
    if !bannerCards.isEmpty, heroIsServiceList {
      // A refresh may have cleared the logos (`cancelBannerLookups`): set them up again.
      resolveBannerImages()
      return
    }
    // Trailers are of what cannot be watched yet: never the banner's.
    let first = built.first { $0.id != Self.trailersRowID }?.cards ?? []
    let picked = Array((kind == nil ? first : Self.newestFirst(first, year: \.year)).prefix(6))
    if bannerCards != picked { bannerCards = picked }
    heroIsServiceList = !picked.isEmpty
  }

  /// The banner on screen came from the page's first list (`applyGuestBanner`).
  @ObservationIgnored private var heroIsServiceList = false

  /// The lists this page shows, as the viewer arranged them.
  private var serviceLists: [GuestList] {
    if let service, service.showsLists { return service.lists }
    if let listPage { return listPage.lists.filter { !digitalOnly || !$0.isInCinemas } }
    return ServiceListStore.shared.visible(Self.guestLists(contentType: contentType, kind: kind),
                                    on: .init(contentType: contentType, kind: kind), id: \.id)
      .filter { !digitalOnly || !($0.coming || $0.isInCinemas || $0.isTrailers) }
      .filter { !hidesAnime || !AnimeVisibility.isAnimeList($0.path) }
  }

  /// The lists a guest's Home shows itself, which the feed leaves out.
  private var serviceListPaths: Set<String> { showsServiceLists ? Set(serviceLists.map(\.path)) : [] }

  private var digitalOnly: Bool { isGuest && ServiceListStore.shared.digitalOnly }

  /// Settings changed the lists, or whose lists the page shows. The lists are kept on the
  /// device for hours, so rearranging them asks for nothing.
  private func applyServiceListChoice() {
    guard showsServiceLists || guestRows != nil else { return }
    feed?.reset()
    // The banner is the first list's, which may be another one now.
    heroIsServiceList = false
    supersedeFetch()
    spawn { await self.fetch() }
  }

  /// «Скрыть аниме» changed: Кинопаб's rows are painted again from the store at once, the
  /// other services' come from the lists kept on the device.
  private func applyAnimeVisibility() {
    guard kind != .anime, hasFetched else { return }
    feed?.reset()
    forgetMixTails()
    heroIsServiceList = false
    supersedeFetch()
    assembleRows()
    spawn { await self.fetch() }
  }

  /// The lists' rows as drawn: under the hero, and below Continue Watching where the viewer
  /// has kino.pub too.
  private func paintServiceRows() {
    guard let guestRows else { return }
    var lists = Self.guestRowsUnderHero(guestRows, hero: bannerCards)
    if isHome, !lists.isEmpty {
      // Under the banner's own list, which is what is watched now.
      let mixed = Self.mixedSections.compactMap { spec -> MediaRow? in
        guard case .mixed(let mix) = spec.source else { return nil }
        return mixedRow(mix, in: [])
      }
      lists.insert(contentsOf: mixed, at: 1)
    }
    lists = Self.withoutRepeats(lists)
    rows = (continueWatchingRow.map { [$0] } ?? []) + lists
    seedListPages(guestRows, shown: lists)
  }

  /// Hands each row to its «›» page.
  private func seedListPages(_ all: [MediaRow], shown: [MediaRow]) {
    let shownByID = Dictionary(shown.map { ($0.id, $0.cards) }, uniquingKeysWith: { first, _ in first })
    for row in all {
      // The trailers hand their page the cards as they are fetched (`seedTrailersPage`).
      guard let list = serviceLists.first(where: { $0.id == row.id }), !list.isTrailers,
            !row.cards.isEmpty else { continue }
      let key = Self.seedKey(list.path, scoredBy: list.scoredBy)
      // With kino.pub the row holds its own cards, which have no item for the page to list:
      // the page asks for the list itself, in the same order.
      guard isGuest else {
        Self.guestListSeeds[key] = nil
        continue
      }
      let cards = Self.guestSeedCards(shown: shownByID[row.id] ?? [], all: row.cards)
      var items: [Int: MediaItem] = [:]
      for card in cards { items[card.id] = guestItems[card.id] }
      let cursor = cursors[row.id]
      Self.guestListSeeds[key] = GuestListSeed(cards: cards, items: items,
                                                     nextPage: (cursor?.loaded ?? 1) + 1,
                                                     reachedEnd: list.coming || (cursor.map { !$0.hasMore && $0.loaded < Self.guestLastPage } ?? false))
    }
  }

  /// Known before any title is, so the skeleton draws it too.
  /// A guest's banner Play: «Смотреть» with the magnifying glass, the title page's own
  /// button for a title Кинопаб lacks; it opens that page's sources sheet (Sasha, 2026-12-14).
  static var guestHeroPlay: MediaActionAppearance {
    let title = "Play".localized
    return MediaActionAppearance(id: .play, chrome: .playPill,
                                 systemImage: MediaActionCatalog.whereToWatchGlyph,
                                 title: title, accessibilityLabel: title)
  }

  // MARK: Rows on their way

  /// The shelves that are being asked for, each a header over skeleton tiles
  /// (`MediaRow.isPlaceholder`): their names and order are known before any title is, whatever
  /// else the page holds already (Sasha, 2027-01-01: under Continue Watching, which is kept on
  /// the device, Home stayed empty until the last service had answered).
  private var awaited: [MediaRow] = []
  /// Shelves whose answer has come. One of them with no row has nothing to show, and draws no
  /// skeleton again when the page is merely brought up to date.
  @ObservationIgnored private var answered: Set<String> = []
  @ObservationIgnored private var isAwaiting = false
  /// A finger is on the page, or it still rolls.
  @ObservationIgnored private var isPageMoving = false

  /// The page's own rows, those on their way in their places among them.
  private var ownRows: [MediaRow] {
    // The frames before the first fetch has begun.
    if rows.isEmpty, awaited.isEmpty, !hasFetched { return expectedRows }
    return Self.merged(rows, with: awaited, order: awaited.isEmpty ? [] : expectedRows.map(\.id))
  }

  /// `rows` and the ones of `awaited` they lack, in `order`.
  nonisolated static func merged(_ rows: [MediaRow], with awaited: [MediaRow], order: [String]) -> [MediaRow] {
    var out = rows
    for row in awaited where !out.contains(where: { $0.id == row.id }) {
      let before = order.prefix { $0 != row.id }
      // Nothing of what stands before it is there: first, but for Continue Watching.
      let index = before.reversed().lazy.compactMap { id in out.firstIndex { $0.id == id } }.first
        ?? (row.id == continueWatchingRowID ? nil : out.firstIndex { $0.id == continueWatchingRowID })
      out.insert(row, at: index.map { $0 + 1 } ?? 0)
    }
    return out
  }

  /// Every shelf of the page as far as it is shown, as skeletons. It ends before a shelf nobody
  /// knows whether to draw: that one would push away what is drawn under it.
  private var expectedRows: [MediaRow] {
    var expected: [MediaRow] = []
    if includesContinueWatching, authState.userState == .authorized, store.fetchedAt(.continueWatching) == nil {
      expected.append(MediaRow(id: Self.continueWatchingRowID, title: "Continue Watching".localized, cards: [],
                               destination: Route.continueWatching, isPlaceholder: true, isWide: true))
    }
    if showsServiceLists {
      var lists = serviceLists.prefix(visibleSectionLimit).map { list in
        let title = list.titleKey.localized
        return MediaRow(id: list.id, title: title, cards: [],
                        destination: list.isTrailers ? Self.trailersPage(title: title)
                          : Route.tmdbList(path: list.path, title: title, coming: list.coming, fromRow: true,
                                           scoredBy: list.scoredBy),
                        isPlaceholder: true, isWide: list.isTrailers)
      }
      // As `paintServiceRows` has them.
      if isHome, !lists.isEmpty { lists.insert(contentsOf: HomeMix.allCases.compactMap(expectedRow), at: 1) }
      return expected + lists
    }
    let excludeConcerts = SectionVisibilityStore.shared.excludeConcertsOnHome
    for spec in activeHomeSections {
      switch spec.source {
      case .filter, .shortcut:
        expected.append(MediaRow(id: spec.id, title: spec.title, cards: [],
                                 destination: spec.destination(excludeConcerts: excludeConcerts), isPlaceholder: true))
      case .mixed(let mix):
        if let row = expectedRow(mix) { expected.append(row) }
      case .collections:
        expected.append(MediaRow(id: Self.collectionsRowID, title: spec.title, cards: [],
                                 destination: Route.collections, isPlaceholder: true))
      case .trailers:
        expected.append(MediaRow(id: spec.id, title: spec.title, cards: [],
                                 destination: Self.trailersPage(title: spec.title), isPlaceholder: true, isWide: true))
      case .topBookmarks:
        // Kept on the device once asked for, so a row there is, is among `rows`.
        if store.fetchedAt(.homeSection(spec.id)) == nil { return expected }
      case .liveTV:
        continue
      }
    }
    return expected
  }

  /// Nil when no ticked service has such titles.
  private func expectedRow(_ mix: HomeMix) -> MediaRow? {
    guard mixedServices.contains(where: { $0 == .kinopub || !mix.paths(of: $0).isEmpty }) else { return nil }
    return MediaRow(id: mix.rowID, title: mix.titleKey.localized, cards: [],
                    destination: Route.homePlace(.mix(mix)), isPlaceholder: true)
  }

  private func beginAwaiting() {
#if os(tvOS)
    // Further down the remote's focus is already among the rows; they only ever come at the end.
    guard !hasFetched else { return }
#endif
    isAwaiting = true
    let drawn = Set(rows.map(\.id)), leaving = isPageMoving ? Set(awaited.map(\.id)) : []
    let next = expectedRows.filter {
      !drawn.contains($0.id) && (!answered.contains($0.id) || leaving.contains($0.id))
    }
    if next != awaited { awaited = next }
  }

  /// The answers are in. A shelf with nothing to show goes, though not from under a finger.
  private func endAwaiting() {
    isAwaiting = false
    answered.formUnion(awaited.map(\.id))
    let drawn = Set(rows.map(\.id))
    let left = isPageMoving ? awaited.filter { !drawn.contains($0.id) } : []
    if left != awaited { awaited = left }
    // Nothing came at all: the next try is a first one again.
    if rows.isEmpty { answered = [] }
  }

  func setPageMoving(_ moving: Bool) {
    isPageMoving = moving
    feed?.isPageMoving = moving
    guard !moving else { return }
    let left = isAwaiting ? awaited.filter { !answered.contains($0.id) } : []
    if left != awaited { awaited = left }
  }

  /// The rows as drawn under the guest hero: the hero's titles are the top of the first
  /// row (trending), so that row starts after them instead of repeating the banner card
  /// for card (Sasha, 2026-12-04). Its «see all» still opens the whole list.
  static func guestRowsUnderHero(_ rows: [MediaRow], hero: [MediaCard]) -> [MediaRow] {
    guard let index = rows.firstIndex(where: { $0.id != trailersRowID }), !hero.isEmpty else { return rows }
    let first = rows[index]
    let shown = Set(hero.map(\.id))
    let rest = first.cards.filter { !shown.contains($0.id) }
    var drawn = rows
    guard !rest.isEmpty else {
      drawn.remove(at: index)
      return drawn
    }
    let trimmed = MediaRow(id: first.id, title: first.title, count: first.count, cards: rest,
                           destination: first.destination, onOpen: first.onOpen)
    drawn[index] = trimmed
    return drawn
  }

  /// How many cards of a row are seen before it is scrolled.
  private static let firstSight = 8

  /// Several services call the same titles popular: a row leaves out what the few rows above
  /// it begin with, where it has enough besides. Its page still has them all (`guestSeedCards`).
  static func withoutRepeats(_ rows: [MediaRow]) -> [MediaRow] {
    var above: [Set<Int>] = []
    return rows.map { row in
      // Another thing about the title, not the same shelf again.
      guard row.id != trailersRowID else { return row }
      let shown = above.reduce(into: Set<Int>()) { $0.formUnion($1) }
      let rest = row.cards.filter { !shown.contains($0.id) }
      let cards = rest.count >= firstSight ? rest : row.cards
      above = Array((above + [Set(cards.prefix(firstSight).map(\.id))]).suffix(6))
      guard cards.count != row.cards.count else { return row }
      return row.holding(cards)
    }
  }

  /// A list's titles for its shelf's first sight.
  struct ListOpening: Sendable {
    var shown: [CatalogTitlesClient.ListTitle]
    var pages: Int
    /// The list ended on the last page asked.
    var isWhole: Bool
  }

  /// The page shows its shelves together, so a service that is slow or down (Ivi answers
  /// through Russia) must not hold the others: a worker's list with no answer in 8 s is left
  /// out. Only once there is something to show, though: while every list is late the page
  /// goes on waiting for the first of them instead of offering Retry.
  nonisolated static func openings(of lists: [(index: Int, list: GuestList)], hasRows: Bool,
                                           digitalOnly: Bool, limitsAll: Bool = false,
                                           lookup: CatalogTitlesClient) async -> [Int: ListOpening] {
    enum Event: Sendable {
      case answer(Int, ListOpening?)
      case timeUp
    }
    guard !lists.isEmpty else { return [:] }
#if DEBUG
    if let delay = DebugLaunch.slowHome { try? await Task.sleep(for: .seconds(delay)) }
    let lists = lists.filter { !DebugLaunch.isEmptyHomeList($0.list.id) }
#endif
    // Not a task group: it would wait for the late answers too, which the metadata cache
    // finishes and keeps for the next visit.
    let (events, event) = AsyncStream.makeStream(of: Event.self)
    for (index, list) in lists {
      Task { event.yield(.answer(index, await opening(of: list, digitalOnly: digitalOnly, lookup: lookup))) }
    }
    let clock = Task {
      try? await Task.sleep(for: .seconds(8))
      event.yield(.timeUp)
    }
    defer { clock.cancel() }

    var waiting = Set(lists.map(\.index))
    let limited = Set(lists.filter { limitsAll || $0.list.path.hasPrefix("v1/lists/") }.map(\.index))
    var hasRows = hasRows
    var isTimeUp = false
    var out: [Int: ListOpening] = [:]
    for await event in events {
      switch event {
      case .answer(let index, let opening):
        waiting.remove(index)
        out[index] = opening
        if opening?.shown.isEmpty == false { hasRows = true }
      case .timeUp:
        isTimeUp = true
      }
      if waiting.isEmpty || (isTimeUp && hasRows && waiting.isSubset(of: limited)) { break }
    }
    return out
  }

  /// The banner's six and a screen of cards after them. A page can hold few that may be shown
  /// (this week's trending films are mostly in cinemas, and «digital releases only» leaves
  /// three), so the next ones are asked until there are enough, a few pages at most.
  nonisolated private static func opening(of list: GuestList, digitalOnly: Bool,
                                          lookup: CatalogTitlesClient) async -> ListOpening? {
    if list.isTrailers {
      return await trailerTitles(lookup).map { ListOpening(shown: $0, pages: 1, isWhole: true) }
    }
    typealias Page = (titles: [CatalogTitlesClient.ListTitle], isLast: Bool)
    func firstPage() async -> Page? {
      if list.coming { return await comingTitles(list.path, lookup: lookup).map { ($0, true) } }
      return await lookup.tmdbListPage(list.path).map { ($0.titles, $0.isLast) }
    }
    var first = await firstPage()
    if first == nil {
      // TMDB's rate limit now and then outlasts the worker's own waits; a moment later it
      // answers, and the shelf is not missing until the next visit.
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { first = await firstPage() }
    }
    guard let first else { return nil }
    let hidesAnime = AnimeVisibility.hides(inList: list.path)
    var opening = ListOpening(shown: guestShown(first.titles, coming: list.coming, digitalOnly: digitalOnly,
                                                hidesAnime: hidesAnime),
                              pages: 1, isWhole: first.isLast)
    while !opening.isWhole, opening.shown.count < 12, opening.pages < 4,
          let next = await lookup.tmdbListPage(list.path, page: opening.pages + 1) {
      opening.shown += guestShown(next.titles, coming: false, digitalOnly: digitalOnly, hidesAnime: hidesAnime)
      opening.pages += 1
      opening.isWhole = next.isLast
    }
    return opening
  }

  /// TMDB's lists through the worker, as cards that open the title's page by its TMDB id
  /// (`ExternalTitle`): the page, its scores, trailer and «Где смотреть» need no account.
  private func fetchGuestRows() async {
    let lists = Array(serviceLists.prefix(visibleSectionLimit))
    guard let lookup = metadataService.catalogTitles, !lists.isEmpty else {
      guestRows = []
      rows = []
      awaited = []
      isLoaded = true
      hasFetched = true
      // No lookup at all is the worker missing, worth a Retry; concerts and stand-up
      // simply have no TMDB lists.
      loadFailed = metadataService.catalogTitles == nil && !lists.isEmpty
      return
    }
    beginAwaiting()
    let images = metadataService.images
    // More shelves are being shown under these (`loadMoreSections`): the ones already up
    // keep the pages they were scrolled to.
    let kept = isRevealingSections
      ? Dictionary((guestRows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
    var guestCursorSeeds: [String: PageCursor] = [:]
    let digitalOnly = digitalOnly
    let asked = lists.enumerated().filter { kept[$0.element.id] == nil }.map { (index: $0.offset, list: $0.element) }
    async let mixes: Void = fetchHomeMixes()
    let answers = await Self.openings(of: asked, hasRows: !kept.isEmpty, digitalOnly: digitalOnly, lookup: lookup)
    await mixes
    guard !Task.isCancelled else { return }
    var built: [MediaRow] = []
    var items: [Int: MediaItem] = [:]
    var failed: Set<String> = []
    for (index, list) in lists.enumerated() {
      if let row = kept[list.id] {
        built.append(row)
        for card in row.cards { items[card.id] = guestItems[card.id] }
        continue
      }
      guard let answered = answers[index] else {
        failed.insert(list.id)
        continue
      }
      guard !answered.shown.isEmpty else { continue }
      let title = list.titleKey.localized
      if list.isTrailers {
        let entries = trailerEntries(answered.shown, images: images)
        for entry in entries { items[entry.card.id] = entry.item }
        Self.seedTrailersPage(entries)
        built.append(MediaRow(id: list.id, title: title, cards: entries.map(\.card),
                              destination: Self.trailersPage(title: title)))
        continue
      }
      let entries = listEntries(answered.shown, images: images, scoredBy: list.scoredBy)
      for entry in entries { items[entry.card.id] = entry.item }
      // The rail pages on like the opened list (`GuestListView`): one TMDB page is 20,
      // and after the hero's six and the unreleased ones the trending rail was ~11
      // titles and ended (Sasha, 2026-12-06). «Скоро» is sorted by day across its first
      // pages (`comingTitles`), so its rail has them all at once.
      if !list.coming {
        guestCursorSeeds[list.id] = PageCursor(loaded: answered.pages,
                                               total: answered.isWhole ? answered.pages : Self.guestLastPage)
      }
      // The header opens the whole list, page after page (`GuestListView`).
      built.append(MediaRow(id: list.id, title: title, cards: entries.map(\.card),
                            destination: Route.tmdbList(path: list.path, title: title, coming: list.coming, fromRow: true,
                                                    scoredBy: list.scoredBy)))
    }
    // Signed in while the lists were out: kino.pub's rows win.
    guard !Task.isCancelled,
          wantsGuestPage == isGuest, showsServiceLists,
          // The viewer rearranged the lists meanwhile: the fetch that change started draws them.
          serviceLists.prefix(visibleSectionLimit).starts(with: lists) else { return }
    // No list answered at all: the worker is unreachable, not an empty chart. Rows
    // already on screen stay; only an empty page shows Retry.
    let anyAnswered = !answers.isEmpty || !kept.isEmpty  // a failed list leaves no entry
    if anyAnswered || guestRows?.isEmpty != false {
      guestRows = built
      // The rows start again at their first page, and so do their cursors.
      for (id, seed) in guestCursorSeeds { cursors[id] = seed }
      // The hero keeps the titles it shows, even when a refreshed list dropped one:
      // its «Инфо» still needs the title's page.
      for card in bannerCards where items[card.id] == nil {
        items[card.id] = guestItems[card.id]
      }
      guestItems = items
    }
    applyGuestBanner(from: built)
    paintServiceRows()
    endAwaiting()
    publishGuestTopShelf()
    // Finished either way: an empty answer is an empty page, a failure shows Retry.
    isLoaded = true
    hasFetched = true
    loadFailed = !anyAnswered && rows.isEmpty
    failedGuestListIDs = failed
  }

  /// As far as a guest rail pages on; the opened list goes to its end (`GuestListView`).
  nonisolated static let guestLastPage = 20

  /// The next TMDB page of a guest rail, appended after what it shows. A page whose
  /// titles are all unreleased or already on the rail asks for the one after it, so the
  /// scroll that reached the end gets something (the shelf asks again only on a new last card).
  private func loadMoreGuest(rowID: String, from first: Int) async {
    defer { cursors[rowID]?.isLoading = false }
    guard let list = serviceLists.first(where: { $0.id == rowID }),
          let lookup = metadataService.catalogTitles
    else {
      cursors[rowID]?.total = cursors[rowID]?.loaded ?? 1
      return
    }
    let images = metadataService.images
    var page = first
    while page <= Self.guestLastPage {
      guard let answer = await lookup.tmdbListPage(list.path, page: page) else {
        guard !Task.isCancelled else { return }
        cursors[rowID]?.didFail = true
        return
      }
      // Signed in meanwhile, or the rows were refreshed: this page belongs to nothing.
      guard showsServiceLists, cursors[rowID]?.isLoading == true,
            let index = guestRows?.firstIndex(where: { $0.id == rowID }),
            let row = guestRows?[index]
      else { return }
      cursors[rowID]?.loaded = page
      cursors[rowID]?.didFail = false
      if answer.isLast { cursors[rowID]?.total = page }
      let seen = Set(row.cards.map(\.id))
      let fresh = listEntries(Self.guestShown(answer.titles, coming: false, digitalOnly: digitalOnly,
                                              hidesAnime: AnimeVisibility.hides(inList: list.path)), images: images,
                              scoredBy: list.scoredBy)
        .filter { !seen.contains($0.card.id) }
      if !fresh.isEmpty {
        for entry in fresh { guestItems[entry.card.id] = entry.item }
        guestRows?[index] = MediaRow(id: row.id, title: row.title, count: row.count,
                                     cards: row.cards + fresh.map(\.card),
                                     destination: row.destination, onOpen: row.onOpen)
        paintServiceRows()
        return
      }
      guard cursors[rowID]?.hasMore == true else { return }
      page += 1
    }
  }

  // MARK: Home's common rows

  /// The page common to every service (Sasha, 2026-12-25: «да главная общая»).
  var isHome: Bool { contentType == nil && kind == nil && listPage == nil && service == nil }

  static let mixedSections = HomeMix.allCases.map {
    HomeSectionSpec(id: $0.rowID, title: $0.titleKey, source: .mixed($0))
  }

  /// Each ticked service's part of a row, in the menu's order; Кинопаб's own part is read
  /// from the store, which its page fills too.
  @ObservationIgnored private var mixLists: [HomeMix: [ServicePage: [MediaCard]]] = [:]
  @ObservationIgnored private var mixHasFailed: Set<HomeMix> = []

  /// What a common row holds, for its «›» page to open on.
  struct MixSeed {
    let cards: [MediaCard]
    let items: [Int: MediaItem]
    let progress: MixProgress
  }

  /// How far each list of a common row has been read. One that did not answer stays where it
  /// is and is asked for the same page next time, while the others go on.
  struct MixProgress {
    private var pages: [String: Int] = [:]
    private var ended: Set<String> = []
    fileprivate(set) var isWhole = false

    /// Nil once the list has no more.
    func next(of list: String) -> Int? { ended.contains(list) ? nil : (pages[list] ?? 0) + 1 }

    mutating func read(_ list: String, page: Int, isLast: Bool) {
      pages[list] = page
      if isLast || page >= HomeCatalog.guestLastPage { ended.insert(list) }
    }
  }

  /// What a common row has read past its services' first pages, along the row.
  @ObservationIgnored private var mixTails: [HomeMix: [MediaCard]] = [:]
  @ObservationIgnored private var mixProgress: [HomeMix: MixProgress] = [:]
  /// What the row's opening read of each list; one that did not answer in time is not here,
  /// so its first page is still to come.
  @ObservationIgnored private var mixOpenings: [HomeMix: MixProgress] = [:]

  private func openingProgress(of mix: HomeMix) -> MixProgress {
    var progress = mixOpenings[mix] ?? MixProgress()
    if !store.cards(.homeSection(mix.kinopubSection)).isEmpty {
      progress.read(mix.kinopubSection, page: 1, isLast: false)
    }
    return progress
  }

  /// The row's next page that adds something.
  private func loadMore(of mix: HomeMix) {
    let rowID = mix.rowID
    guard mixLists[mix] != nil else { return }
    // The cursor only says that there is more; `mixProgress` says from where.
    var cursor = cursors[rowID] ?? PageCursor(loaded: 1, total: .max)
    guard cursor.hasMore, !cursor.isLoading, !cursor.didFail else { return }
    cursor.isLoading = true
    cursors[rowID] = cursor
    pageTasks[rowID]?.cancel()
    pageTasks[rowID] = Task { [weak self] in
      guard let self else { return }
      defer { if !Task.isCancelled { self.cursors[rowID]?.isLoading = false } }
      while let cursor = self.cursors[rowID], cursor.hasMore {
        let page = await self.mixPage(mix, after: self.mixProgress[mix] ?? self.openingProgress(of: mix))
        // A refresh took the row back to its first page.
        guard !Task.isCancelled, self.cursors[rowID] != nil else { return }
        guard let page else {
          self.cursors[rowID]?.didFail = true
          return
        }
        self.cursors[rowID]?.loaded += 1
        self.mixProgress[mix] = page.progress
        if page.progress.isWhole { self.cursors[rowID]?.total = cursor.loaded + 1 }
        let shown = Set(self.rows.first { $0.id == rowID }?.cards.map(\.id) ?? [])
        self.guestItems.merge(page.items) { current, _ in current }
        self.mixTails[mix, default: []] += page.cards
        self.assembleRows()
        if self.rows.first(where: { $0.id == rowID })?.cards.contains(where: { !shown.contains($0.id) }) == true { return }
      }
    }
  }

  /// Back to the rows' first pages, with the cursors.
  private func forgetMixTails() {
    for mix in HomeMix.allCases {
      pageTasks[mix.rowID]?.cancel()
      cursors[mix.rowID] = nil
    }
    mixTails = [:]
    mixProgress = [:]
  }

  private(set) static var mixSeeds: [HomeMix: MixSeed] = [:]

  /// The next page of every ticked service's part, mixed as the row is. Nil when none answered.
  func mixPage(_ mix: HomeMix, after progress: MixProgress)
    async -> (cards: [MediaCard], items: [Int: MediaItem], progress: MixProgress)? {
    var progress = progress
    var lists: [[MediaCard]] = []
    var items: [Int: MediaItem] = [:]
    var hasAnswer = false
    var isWhole = true
    for service in mixedServices {
      if service == .kinopub, let spec = Self.homeSectionSpecsByID[mix.kinopubSection],
         let filter = spec.resolvedFilter(excludeConcerts: SectionVisibilityStore.shared.excludeConcertsOnHome),
         let number = progress.next(of: spec.id) {
        if let page = try? await fetchSpecPage(spec, filter: filter, page: number) {
          hasAnswer = true
          progress.read(spec.id, page: number, isLast: number >= page.pagination.total)
          lists.append(page.items.filter { !hidesAnime || !AnimeVisibility.isAnime($0) }.map { MediaCard($0) })
        }
        if progress.next(of: spec.id) != nil { isWhole = false }
      }
      for path in paths(of: service, in: mix) {
        guard let number = progress.next(of: path) else { continue }
        if let page = await metadataService.catalogTitles?.tmdbListPage(path, page: number) {
          hasAnswer = true
          progress.read(path, page: number, isLast: page.isLast)
          let entries = listEntries(Self.guestShown(page.titles, coming: false, digitalOnly: digitalOnly),
                                    images: metadataService.images)
          for entry in entries { items[entry.card.id] = entry.item }
          lists.append(entries.map(\.card))
        }
        if progress.next(of: path) != nil { isWhole = false }
      }
    }
    guard hasAnswer || isWhole else { return nil }
    progress.isWhole = isWhole
    return (Self.mixed(lists.map { $0.filter(mix.admits) }), items, progress)
  }

  private var mixedServices: [ServicePage] {
    let store = SectionVisibilityStore.shared
    return store.orderedServices
      .filter { store.isSidebarPlaceVisible($0) }
      .compactMap(\.service)
      .filter { $0 != .kinopub || !isGuest }
  }

  private func paths(of service: ServicePage, in mix: HomeMix) -> [String] {
    mix.paths(of: service).filter { !hidesAnime || !AnimeVisibility.isAnimeList($0) }
  }

  private func fetchHomeMixes() async {
    guard isHome else { return }
    async let episodes: Void = fetchMix(.newEpisodes)
    async let novelties: Void = fetchMix(.novelties)
    _ = await (episodes, novelties)
  }

  private func fetchMix(_ mix: HomeMix) async {
    let services = mixedServices
    async let kinopub: Void = fetchKinopubPart(of: mix, isOn: services.contains(.kinopub))
    let lists = services.flatMap { service in paths(of: service, in: mix).map { (service: service, path: $0) } }
    if let lookup = metadataService.catalogTitles, !lists.isEmpty {
      let asked = lists.enumerated().map { index, entry in
        (index: index, list: GuestList(id: "\(mix.rowID)-\(index)", path: entry.path, titleKey: mix.titleKey))
      }
      // The row is drawn without a service that is late, whichever it is.
      let answers = await Self.openings(of: asked, hasRows: true, digitalOnly: digitalOnly, lookup: lookup)
      guard !Task.isCancelled else { return }
      var parts: [ServicePage: [[MediaCard]]] = [:]
      var opened = MixProgress()
      for (index, entry) in lists.enumerated() {
        guard let opening = answers[index] else { continue }
        opened.read(entry.path, page: opening.pages, isLast: opening.isWhole)
        let entries = listEntries(opening.shown, images: metadataService.images)
        for entry in entries { if let item = entry.item { guestItems[entry.card.id] = item } }
        parts[entry.service, default: []].append(entries.map(\.card))
      }
      mixLists[mix] = parts.mapValues { Self.mixed($0) }
      mixOpenings[mix] = opened
      if answers.isEmpty { mixHasFailed.insert(mix) } else { mixHasFailed.remove(mix) }
    } else {
      mixLists[mix] = [:]
      mixOpenings[mix] = nil
      mixHasFailed.remove(mix)
    }
    await kinopub
  }

  private func fetchKinopubPart(of mix: HomeMix, isOn: Bool) async {
    guard isOn, let spec = Self.homeSectionSpecsByID[mix.kinopubSection] else { return }
    let excludeConcerts = SectionVisibilityStore.shared.excludeConcertsOnHome
    await refreshStoredRow(.homeSection(spec.id)) { [weak self] in
      guard let self else { throw CancellationError() }
      return try await self.fetchHomeSectionItems(spec, excludeConcerts: excludeConcerts)
    }
  }

  /// Nil until the services have answered, so the row does not reshuffle under the viewer.
  private func mixedRow(_ mix: HomeMix, in above: [MediaRow]) -> MediaRow? {
    guard let parts = mixLists[mix] else { return nil }
    let lists = mixedServices.map { service in
      let cards = service == .kinopub ? shownCards(.homeSection(mix.kinopubSection)) : parts[service] ?? []
      return cards.filter(mix.admits)
    }
    // The tail stays behind the first pages whatever they turn out to be, so nothing moves.
    let cards = Self.mixed([Self.mixed(lists) + (mixTails[mix] ?? [])])
    guard !cards.isEmpty else { return nil }
    let row = MediaRow(id: mix.rowID, title: mix.titleKey.localized, cards: cards,
                       destination: Route.homePlace(.mix(mix)))
    Self.mixSeeds[mix] = MixSeed(cards: cards, items: cards.reduce(into: [:]) { $0[$1.id] = guestItems[$1.id] },
                                 progress: mixProgress[mix] ?? openingProgress(of: mix))
    let mixes = above.filter { row in HomeMix.allCases.contains { $0.rowID == row.id } }
    return Self.withoutRepeats(mixes + [row]).last
  }

  /// The lists taken in turns, a card from each, every title once: by its id, and by its name
  /// with the year and the kind for a title one of the services has under an id of its own.
  static func mixed(_ lists: [[MediaCard]]) -> [MediaCard] {
    var ids = Set<Int>()
    var names = Set<String>()
    var out: [MediaCard] = []
    for index in 0..<(lists.map(\.count).max() ?? 0) {
      for list in lists where index < list.count {
        let card = list[index]
        guard ids.insert(card.id).inserted else { continue }
        if let year = card.year {
          let name = "\(card.title.lowercased())|\(year)|\(card.isSeries)"
          guard names.insert(name).inserted else { continue }
        }
        out.append(card)
      }
    }
    return out
  }

  // MARK: «Трейлеры и тизеры»

  /// The trailers' row of the signed-in Home; the guest's is one of its lists.
  @ObservationIgnored private var trailerCards: [MediaCard] = []

  /// The titles of `trailersPath`, soonest first, as the worker orders them. None of them is
  /// out yet, so they never go through `guestShown`.
  nonisolated private static func trailerTitles(_ lookup: CatalogTitlesClient) async -> [CatalogTitlesClient.ListTitle]? {
    await lookup.tmdbListPage(trailersPath)?.titles
      .filter { $0.row?.release != nil && !(AnimeVisibility.isHidden && $0.isAnime) }
  }

  private func fetchTrailers() async {
    guard let lookup = metadataService.catalogTitles, let titles = await Self.trailerTitles(lookup) else { return }
    let entries = trailerEntries(titles, images: metadataService.images)
    for entry in entries { guestItems[entry.card.id] = entry.item }
    trailerCards = entries.map(\.card)
    Self.seedTrailersPage(entries)
  }

  /// The row's «›»: every trailer of the list in a grid (`TrailersListView`).
  static func trailersPage(title: String) -> Route {
    .tmdbList(path: trailersPath, title: title, coming: true, fromRow: true)
  }

  /// The page opens on the row's cards. The list is one page: there is no next one to ask.
  private static func seedTrailersPage(_ entries: [(card: MediaCard, item: MediaItem?)]) {
    guard !entries.isEmpty else { return }
    let items = Dictionary(entries.compactMap { entry in entry.item.map { (entry.card.id, $0) } },
                           uniquingKeysWith: { first, _ in first })
    guestListSeeds[trailersPath] = GuestListSeed(cards: entries.map(\.card), items: items, nextPage: 2, reachedEnd: true)
  }

  /// The list for its page when no row has it. Nil when the worker did not answer.
  static func trailersList(metadata: MetadataService, isGuest: Bool) async -> [(card: MediaCard, item: MediaItem?)]? {
    guard let lookup = metadata.catalogTitles, let titles = await trailerTitles(lookup) else { return nil }
    return trailerEntries(titles, images: metadata.images, isGuest: isGuest)
  }

  private func trailerEntries(_ titles: [CatalogTitlesClient.ListTitle],
                              images: TitleImageRoute) -> [(card: MediaCard, item: MediaItem?)] {
    Self.trailerEntries(titles, images: images, isGuest: isGuest)
  }

  private static func trailerEntries(_ titles: [CatalogTitlesClient.ListTitle], images: TitleImageRoute,
                                     isGuest: Bool) -> [(card: MediaCard, item: MediaItem?)] {
    var seen = Set<Int>()
    return titles.compactMap { title in
      guard let entry = listEntries([title], images: images, isGuest: isGuest).first,
            seen.insert(entry.card.id).inserted else { return nil }
      let card = trailerCard(entry.card, title: title)
      if let trailer = card.trailer { KnownTrailers.shared.note(trailer, itemID: card.itemID) }
      return (card, entry.item)
    }
  }

  /// A list's card as a wide one that plays the title's trailer: the title's page is behind
  /// the caption, as on every still that plays.
  static func trailerCard(_ card: MediaCard, title: CatalogTitlesClient.ListTitle) -> MediaCard {
    let external = ExternalTitle(tmdbID: title.tmdbID, isSeries: title.isSeries)
    var wide = MediaCard(
      id: card.id,
      posterURL: card.posterURL,
      title: card.title,
      // A card without a wide picture's address would be drawn as a poster.
      landscapeImageURL: CoverArtwork.workerWideURL(tmdb: title.key, titleID: external.itemID) ?? card.posterURL,
      overlayLabel: trailerReleaseLine(title),
      isSeries: card.isSeries,
      year: card.year,
      primaryAction: .play,
      originalTitle: card.originalTitle
    )
    let release = title.row?.release
    wide.trailer = MediaCardTrailer(tmdbKey: title.key, season: release?.kind == .season ? release?.season : nil,
                                    youTubeKey: title.row?.youtube?.key, youTubeName: title.row?.youtube?.name)
    return wide
  }

  /// «Цифровой релиз 29 декабря», «Премьера 13 января», «6 сезон · 24 декабря».
  static func trailerReleaseLine(_ title: CatalogTitlesClient.ListTitle) -> String? {
    guard let release = title.row?.release, let date = title.homeReleaseDate else { return nil }
    let day = ReleaseDayText(date).formattedWithoutYear()
    switch release.kind {
    case .digital: return String(format: "Home_Trailers_Digital".localized, day)
    case .series: return String(format: "Home_Trailers_Series".localized, day)
    case .season:
      guard let season = release.season else { return String(format: "Home_Trailers_Series".localized, day) }
      return String(format: "Home_Trailers_Season".localized, String(season), day)
    }
  }

  /// A list's titles as cards, each once. For a viewer with kino.pub a title it has is
  /// kino.pub's own card (its page, menu and marks; no stand-in item), as in search
  /// (`UnifiedSearch`).
  private func listEntries(_ titles: [CatalogTitlesClient.ListTitle],
                           images: TitleImageRoute,
                           scoredBy: ServicePage? = nil) -> [(card: MediaCard, item: MediaItem?)] {
    Self.listEntries(titles, images: images, isGuest: isGuest, scoredBy: scoredBy)
  }

  static func listEntries(_ titles: [CatalogTitlesClient.ListTitle], images: TitleImageRoute,
                          isGuest: Bool, scoredBy: ServicePage? = nil) -> [(card: MediaCard, item: MediaItem?)] {
    var seen = Set<Int>()
    return titles.map { title -> (card: MediaCard, item: MediaItem?) in
      let entry = guestEntry(title, images: images, scoredBy: scoredBy)
      guard !isGuest else { return (entry.card, entry.item) }
      if let id = title.row?.sources.kinopub { return (kinopubCard(entry.card, id: id, images: images), nil) }
      return (entry.card, entry.item)
    }.filter { seen.insert($0.card.id).inserted }
  }

  /// A list's card as kino.pub's card of the same title.
  private static func kinopubCard(_ card: MediaCard, id: Int, images: TitleImageRoute) -> MediaCard {
    var linked = MediaCard(
      id: id,
      posterURL: images.url(.poster, kinopubID: id, imdb: nil, width: PersonFilmography.posterPixelWidth)?
        .absoluteString ?? card.posterURL,
      title: card.catalogTitle,
      scores: card.scores,
      backdropURL: card.backdropURL,
      isSeries: card.isSeries,
      year: card.year,
      yearEnd: card.yearEnd,
      genres: card.genres,
      country: card.country,
      primaryAction: .openDetail,
      imdbID: card.imdbID,
      kinopoiskID: card.kinopoiskID,
      originalTitle: card.originalTitle
    )
    linked.releaseDate = card.releaseDate
    linked.listFacts = card.listFacts
    return linked
  }

  /// A TMDB list title as a card and the item its page opens with. The card's own poster
  /// URL: the page opens on the picture already in the image cache, not on a second
  /// download of the same poster from another address.
  static func guestEntry(_ title: CatalogTitlesClient.ListTitle,
                         images: TitleImageRoute,
                         scoredBy: ServicePage? = nil) -> (card: MediaCard, item: MediaItem) {
    let card = guestCard(title, images: images, scoredBy: scoredBy)
    let external = ExternalTitle(tmdbID: title.tmdbID, isSeries: title.isSeries)
    // The page opens knowing whether it is out (`ExternalTitle.releasedHints`).
    if title.releaseDay != nil {
      ExternalTitle.releasedHints[external.itemID] = title.isReleased()
      ExternalTitle.releaseDayHints[external.itemID] = title.releaseDate
    }
    // The card's scores go to the page too: it showed IMDb 6.2 and the page opened on
    // «IMDb — оценок нет» until the worker answered (Sasha, 2026-12-14).
    let row = title.row
    let item = external.item(
      title: title.title, originalTitle: title.originalTitle, year: title.year,
      posterURL: card.posterURL.isEmpty ? nil : card.posterURL,
      plot: title.overview ?? "",
      imdb: row?.ids["imdb"],
      scores: ExternalTitle.CardScores(
        imdbRating: row?.ratings["imdb"]?.value, imdbVotes: row?.ratings["imdb"]?.votes,
        kinopoisk: row?.ids["kinopoisk"].flatMap { Int($0) },
        kinopoiskRating: row?.ratings["kinopoisk"]?.value,
        kinopoiskVotes: row?.ratings["kinopoisk"]?.votes))
    if let rating = title.voteAverage {
      ExternalTitle.tmdbScoreHints[external.itemID] = (rating, title.voteCount)
    }
    return (card, item)
  }

  /// A TMDB list title as a card: its page is `ExternalTitle`'s, its poster the worker's
  /// route by TMDB id (Russian first, as every poster), TMDB's own as a fallback.
  static func guestCard(_ title: CatalogTitlesClient.ListTitle, images: TitleImageRoute,
                        scoredBy: ServicePage? = nil) -> MediaCard {
    let external = ExternalTitle(tmdbID: title.tmdbID, isSeries: title.isSeries)
    // A row of the worker's own (it has our id) knows whether Кинопаб has the title: its page
    // opens at once (`KinoPubTitleRedirect`).
    if let row = title.row, row.id != nil {
      ExternalTitle.kinoPubHints[external.itemID] = row.sources.kinopub ?? 0
      // Its Кинопаб card's poster is this one.
      if let id = row.sources.kinopub { ArtworkSizes.noteSameTitle(tmdb: title.key, kinopub: id) }
    }
    let poster = images.url(.poster, tmdb: title.key, width: PersonFilmography.posterPixelWidth)?
      .absoluteString
      ?? TMDBImageURL.cardPoster(path: title.posterPath, proxyBase: images.baseURL)?.absoluteString
      ?? ""
    // Our rows bring every score the worker holds (piratic-watch src/rows.js).
    var scores = MediaScores(imdb: title.row?.ratings["imdb"]?.value, imdbVotes: title.row?.ratings["imdb"]?.votes,
                             kinopoisk: title.row?.ratings["kinopoisk"]?.value,
                             kinopoiskVotes: title.row?.ratings["kinopoisk"]?.votes,
                             tmdb: title.voteAverage, tmdbVotes: title.voteCount)
    scores.service = scoredBy?.score(of: title)
    let facts = MediaCardListFacts(title)
    var card = MediaCard(
      id: external.itemID,
      posterURL: poster,
      title: title.title,
      scores: scores,
      isSeries: title.isSeries,
      year: title.year,
      yearEnd: facts.values.endYear,
      genres: title.genres,
      country: facts.values.countries.first,
      primaryAction: .openDetail,
      imdbID: title.row?.ids["imdb"].flatMap { Int($0.dropFirst(2)) },
      kinopoiskID: title.row?.ids["kinopoisk"].flatMap(Int.init),
      originalTitle: title.originalTitle
    )
    card.listFacts = facts
    // A recent or coming one shows its day in place of the year (`releaseDayLabel`).
    card.releaseDate = title.releaseDate
    // The list sent the pictures' colours: the plate waits in the poster's (`MediaCardView`).
    Artwork.noteMetadataColors(title.pictureColors["poster"], for: card.artworkLadder.first)
    return card
  }

  /// Waiting for a sign-in already: a page asks for its lists many times, one wait is enough.
  @ObservationIgnored private var awaitsSignIn = false

  private func subscribeForAuth() {
    guard !awaitsSignIn else { return }
    awaitsSignIn = true
    authState.$userState.filter({ $0 == .authorized })
      .first()
      .removeDuplicates()
      .sink { [weak self] _ in
        self?.awaitsSignIn = false
        // A guest's fetch still out answers for a page that is gone.
        self?.supersedeFetch()
        self?.spawn { await self?.fetch() }
      }.store(in: &bag)
  }
}

private enum ContinueWatchingFetchError: Error {
  /// All four underlying calls (movies/serials/watchlist/history) failed — a real
  /// outage, not "nothing to continue watching". Signals `ContentStore` to keep the
  /// cached row instead of overwriting it with an empty one.
  case allSourcesFailed
}

extension CatalogTitlesClient.ListTitle {
  /// Our genres, the primary first: the row's, or TMDB's numbers from a list of TMDB's own.
  var genres: [Genre] {
    if let row, !row.genres.isEmpty { return row.genres.compactMap { GenreVocabulary.genre(id: $0) } }
    return GenreVocabulary.genres(tmdbIDs: tmdbGenreIDs)
  }
}

extension MediaCardListFacts {
  /// What our lists and TMDB's say of a title, for its «Список» row.
  convenience init(_ title: CatalogTitlesClient.ListTitle) {
    self.init { facts in
      facts.overview = title.overview
      facts.releaseDate = title.releaseDate
      facts.tmdbID = title.tmdbID
      guard let row = title.row else { return }
      facts.countryCodes = row.countries
      facts.countries = row.countries.map { CountryName.name(forCode: $0) }
      facts.russianAge = row.age?.ru
      facts.americanAge = row.age?.mpaa
      facts.seasons = row.series?.seasons
      facts.episodes = row.series?.episodes
      facts.runtimeMinutes = row.runtime
      if title.isSeries {
        let status = row.series?.status
        facts.seriesStatus = status == "returning" ? "returning series" : status?.replacingOccurrences(of: "_", with: " ")
        facts.lastAirDate = title.lastAirDate
        // «Ended» and «canceled» only: a series between seasons has a last day too.
        if let series = row.series, ["ended", "canceled"].contains(series.status) {
          facts.endYear = series.lastAir.flatMap { Int($0.prefix(4)) }
        }
      }
    }
  }
}
