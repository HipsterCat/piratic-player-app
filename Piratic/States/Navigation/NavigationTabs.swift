import Foundation
import KinoPubBackend
import SwiftUI

enum NavigationTabs: Hashable {
  case search
  case home
  case catalog
  case movies
  case series
  case collections
  /// A subcategory of «Подборки» as a child row under it in the Mac sidebar (TMDB ›
  /// Франшизы, Trakt › Популярные…), by `GuestCollectionsView.SubcategoryInfo.id`.
  case collectionsGroup(String)
  /// kino.pub's live TV channels (`GET /v1/tv`). tvOS for now.
  case tv
  /// Combined Watchlist + History + Bookmarks (tvOS / iOS / iPad).
  case library
  case watchlist
  case recentlyWatched
  case downloads
  /// Continue Watching and Genres as sidebar destinations of their own (macOS).
  case continueWatching
  /// «Недосмотрено › Сериалы / Фильмы»: the same page narrowed, as a child row under it in
  /// the Mac sidebar (Mail's All Inboxes › iCloud). `.continueWatching` is «all».
  case continueWatchingKind(MediaKindFilter)
  case genres
  /// A kind of the catalogue as a sidebar place of its own — Anime, Cartoons, 4K… — the
  /// way the TV app's sidebar lists «4K HDR» beside Movies (Mac and iPad, 2026-11-30).
  case shelf(SidebarShelf)
  /// A service's own page: Кинопаб, soap4.me, MyAnimeList…
  case service(ServicePage)
  case bookmarks
  case savedTitles(SavedTitlesSource)
  /// A bookmark folder pinned as its own sidebar tab (macOS).
  case bookmark(Int)
  case settings

  /// The page whose stack this place shows: a narrowed row is its page's stack. Without
  /// it «Недосмотрено › Фильмы» drew nothing on the Mac (`navigationStackActive`).
  var stackTab: NavigationTabs {
    if case .continueWatchingKind = self { return .continueWatching }
    if case .collectionsGroup = self { return .collections }
    return self
  }
}

/// A catalogue kind the sidebar can show as a place: kino.pub's own sections
/// (`CatalogKind`) past Series and Movies, and 4K. Each is one `LibraryFilter`.
enum SidebarShelf: String, CaseIterable, Hashable, Identifiable {
  case anime, cartoons, documentaries, tvShows, concerts, standup, shorts, uhd4K

  var id: String { rawValue }

  /// kino.pub's own kind behind the place; nil for 4K.
  var kind: CatalogKind? { CatalogKind(rawValue: rawValue) }

  var title: String {
    kind.map { $0.titleKey.localized } ?? "4K"
  }

  var systemImage: String {
    switch self {
    // The same glyphs the old Movies / Series preset chips had.
    case .anime: "genre_anime"
    case .cartoons: "genre_animation"
    case .documentaries: "genre_documentary"
    case .tvShows: "genre_tvshow"
    case .concerts: "music.quarternote.3"
    case .standup: "music.mic"
    case .shorts: "genre_short"
    case .uhd4K: "4k.tv"
    }
  }

  /// What the page lists: the kind by watchers, as kino.pub's own section pages; 4K by
  /// the newest additions.
  var filter: LibraryFilter {
    if let kind {
      var filter = LibraryFilter(sort: .watchers)
      filter.kinds = [kind]
      return filter
    }
    var filter = LibraryFilter(sort: .recentlyAdded)
    filter.minimumQuality = .uhd4K
    return filter
  }
}

/// All / Series / Movies — one filter for any list that mixes both. The page shows it as
/// a segmented control in its toolbar; the Mac sidebar as child rows under the page's row.
/// Meant for reuse (Catalog and other mixed lists next), so it knows nothing of one page.
enum MediaKindFilter: String, CaseIterable, Hashable, Identifiable {
  case all
  case series
  case movies

  var id: String { rawValue }

  /// The two narrowed kinds, in sidebar order.
  static let kinds: [MediaKindFilter] = [.series, .movies]

  var title: String {
    switch self {
    case .all: "All".localized
    case .series: "Series".localized
    case .movies: "Movies".localized
    }
  }

  /// Same glyphs as the Series / Movies tabs.
  var systemImage: String {
    switch self {
    case .all: "square.stack"
    case .series: "tv"
    case .movies: "film"
    }
  }

  func includes(isSeries: Bool) -> Bool {
    switch self {
    case .all: true
    case .series: isSeries
    case .movies: !isSeries
    }
  }
}

/// Home's glyph: Sasha's own house (2026-12-26), a custom SF Symbol in Assets with its
/// filled twin. Drawn with `glyph:`.
enum HomeGlyph {
  static let outline = "home.tab"
  static let filled = "home.tab.fill"
}

/// A glyph by name: an SF Symbol, or one of our own symbols in Assets: a genre's
/// (`genre_…`, Sasha 2026-12-25) or Home's. All take the text's weight and colour.
extension Image {
  init(glyph name: String) {
    let isOurs = name.hasPrefix("genre_") || name.hasPrefix(HomeGlyph.outline)
    self = isOurs ? Image(decorative: name) : Image(systemName: name)
  }
}

extension Label where Title == Text, Icon == Image {
  init(_ title: String, glyph name: String) {
    self.init {
      Text(verbatim: title)
    } icon: {
      Image(glyph: name)
    }
  }
}
