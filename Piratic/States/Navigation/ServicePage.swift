//
//  ServicePage.swift
//  Piratic
//
//  A service as a place of its own in the menu: its page is the service's own shelves
//  (Sasha, 2026-12-25). `docs/product/service-pages.md`.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI
#if canImport(UIKit)
import UIKit
#endif

enum ServicePage: String, CaseIterable, Hashable, Identifiable {
  case kinopub, soap4me, myAnimeList, shikimori, ivi, trakt

  var id: String { rawValue }

  var title: String {
    switch self {
    case .kinopub: "Collection_SourceName".localized
    case .soap4me: "soap4.me"
    case .myAnimeList: "MyAnimeList"
    case .shikimori: "Shikimori"
    case .ivi: "Service_Ivi".localized
    case .trakt: "Trakt"
    }
  }

  /// The service's mark in PiraticUI's `Media.xcassets`.
  var artwork: String {
    switch self {
    case .kinopub: "kinopub_big_color"
    case .soap4me: "soap4me"
    case .myAnimeList: "myanimelist"
    case .shikimori: "shikimori"
    case .ivi: "ivi"
    case .trakt: "trakt"
    }
  }

  /// Its card on Home: the mark's own colour, deep enough for the mark to stand out on it.
  var plate: BrandPlate {
    let (light, dark): (BrandPlate.Wash, BrandPlate.Wash) = switch self {
    case .kinopub: (.init(0x4A5160, 0x1B1E24), .init(0x3C424D, 0x17191E))
    case .soap4me: (.init(0xE5342B, 0x9C120F), .init(0x701B19, 0x320C0B))
    case .myAnimeList: (.init(0x24448F, 0x142754), .init(0x1C3063, 0x0C152C))
    case .shikimori: (.init(0x5B8DBB, 0x34597C), .init(0x415870, 0x1D2732))
    case .ivi: (.init(0xB80A3E, 0x6E0325), .init(0x630E2B, 0x2C0613))
    case .trakt: (.init(0x43229A, 0x25105C), .init(0x362176, 0x180E34))
    }
    // Кинопаб's black disc would sink into its plate.
    return BrandPlate(mark: self == .kinopub ? "kinopub_big_white" : artwork, markScale: markScale,
                      light: light, dark: dark)
  }

  /// Before the title of its row on Home.
  var rowMark: ServiceMark {
    switch self {
    case .soap4me: ServiceMark(artwork: artwork, plate: 0xFFFFFF, scale: 0.7)
    case .shikimori: ServiceMark(artwork: artwork, plate: 0x4682B4, scale: 0.8)
    case .kinopub, .myAnimeList, .ivi, .trakt: ServiceMark(artwork: artwork)
    }
  }

  /// Built from the worker's lists; Кинопаб's page is its own catalogue, by the account.
  var showsLists: Bool { self != .kinopub }

  /// The anime sites' pages show the site's own score under each title (Sasha, 2026-12-25);
  /// a title it has not scored keeps the usual ones.
  var scoresTitles: Bool { isOfAnime }

  /// A site of anime alone.
  var isOfAnime: Bool { self == .myAnimeList || self == .shikimori }

  /// This service's score of a listed title, out of the list's own answer.
  func score(of title: CatalogTitlesClient.ListTitle) -> MediaScores.Extra? {
    let source: (key: String, logo: MediaScoreLogo.Source)
    switch self {
    case .myAnimeList: source = ("mal", .myAnimeList)
    case .shikimori: source = ("shikimori", .shikimori)
    default: return nil
    }
    guard let rating = title.row?.ratings[source.key], let value = rating.value, value > 0 else { return nil }
    return .init(source: source.logo, score: value, votes: rating.votes)
  }

  /// The page's shelves, the first one fronting the banner: what is new or current, never
  /// an all-time chart. The page is the service's, so no shelf names it again.
  var lists: [HomeCatalog.GuestList] {
    func list(_ path: String, _ key: String, coming: Bool = false) -> HomeCatalog.GuestList {
      .init(id: "service-\(rawValue)-\(path.replacingOccurrences(of: "/", with: "-"))",
            path: "v1/lists/\(path)", titleKey: key, coming: coming, scoredBy: scoresTitles ? self : nil)
    }
    switch self {
    case .kinopub:
      return []
    case .soap4me:
      return [list("soap4me/series", "Service_NewSeries"),
              list("soap4me/movies", "Service_NewFilms"),
              list("soap4me/series-popular", "Home_Guest_PopularSeries"),
              list("soap4me/films-popular", "Home_Guest_PopularMovies"),
              list("soap4me/series-top", "Service_TopRatedSeries"),
              list("soap4me/films-top", "Home_Guest_TopRatedMovies")]
    case .myAnimeList:
      return [list("mal/season", "Service_AnimeSeason"),
              list("mal/airing", "Service_AnimeAiring"),
              list("mal/upcoming", "Service_ComingSoon", coming: true),
              list("mal/popular", "Service_AnimePopular"),
              list("mal/movies", "Service_AnimeMovies"),
              list("mal/top", "Service_AnimeTop"),
              list("mal/favorites", "Service_AnimeFavorites")]
    case .shikimori:
      return [list("shikimori/anime-popular", "Service_AnimePopular"),
              list("shikimori/anime-top", "Service_AnimeTop"),
              list("shikimori/anime-popular-action", "Service_AnimeAction"),
              list("shikimori/anime-popular-romance", "Service_AnimeRomance"),
              list("shikimori/anime-popular-fantasy", "Service_AnimeFantasy"),
              list("shikimori/anime-popular-comedy", "Service_Comedies"),
              list("shikimori/anime-popular-sci-fi", "Service_AnimeSciFi"),
              list("shikimori/anime-popular-supernatural", "Service_AnimeSupernatural"),
              list("shikimori/anime-popular-mystery", "Service_AnimeMystery"),
              list("shikimori/anime-popular-horror", "Service_Horror"),
              list("shikimori/anime-popular-drama", "Service_Dramas"),
              list("shikimori/anime-popular-sport", "Service_AnimeSport")]
    case .ivi:
      return [list("ivi/films-popular", "Home_Guest_PopularMovies"),
              list("ivi/series-popular", "Home_Guest_PopularSeries"),
              list("ivi/films-new", "Service_NewFilms"),
              list("ivi/series-new", "Service_NewSeries"),
              list("ivi/films-popular-comedy", "Service_Comedies"),
              list("ivi/series-popular-crime", "Service_CrimeDetective"),
              list("ivi/films-popular-family", "Service_Family"),
              list("ivi/films-popular-drama", "Service_Dramas")]
    case .trakt:
      return [list("trakt/series-trending", "Service_TrendingSeries"),
              list("trakt/films-trending", "Service_TrendingFilms"),
              list("trakt/series-trending-crime", "Service_CrimeDetective"),
              list("trakt/films-trending-comedy", "Service_Comedies"),
              list("trakt/series-trending-sci-fi", "Service_SciFiFantasy"),
              list("trakt/films-trending-action", "Service_ActionAdventure"),
              list("trakt/series-trending-drama", "Service_Dramas")]
    }
  }

  /// One of the capsules under Continue Watching on Кинопаб's page.
  struct Capsule: Identifiable, Hashable {
    let id: String
    let title: String
    /// Its colour picture in Assets › GenreColors, or a service's mark in PiraticUI.
    let picture: String
    var isMark = false
    let route: Route

    var image: Image { isMark ? Image.piraticUI(picture) : Image(decorative: picture) }
  }

  /// White in the dark, where the black disc sinks into a dark capsule. Apple TV keeps the
  /// black one: its focused capsule is white in either appearance.
#if os(tvOS)
  private static let capsuleMark = "kinopub_big_color"
#else
  private static let capsuleMark = "kinopub_big_adaptive"
#endif

  /// «Все» under the service's mark, then the genres, on one row (Sasha, 2026-12-25).
  /// kino.pub's own genre ids, the most opened first; the names are `Genre_<id>`, so the row
  /// is whole from the first frame.
  var capsules: [Capsule] {
    guard self == .kinopub else { return [] }
    let genres: [(id: Int, picture: String)] = [
      (9, "drama"), (1, "comedy"), (7, "thriller"), (4, "scifi"), (2, "action"), (13, "mystery"),
      (12, "horror"), (8, "adventure"), (10, "romance"), (17, "crime"), (5, "fantasy"),
      (6, "family"), (11, "supernatural"), (3, "biography"), (18, "history"), (15, "war"),
      (20, "sport"), (14, "western"),
    ]
    return [Capsule(id: "capsule-all", title: "All".localized, picture: Self.capsuleMark, isMark: true,
                    route: .kinopubCatalog)]
      + genres.map { genre in
        let title = "Genre_\(genre.id)".localized
        return Capsule(id: "capsule-\(genre.id)", title: title, picture: "genre_color_\(genre.picture)",
                       route: .filteredShelf(LibraryFilter(genreID: genre.id), title: title))
      }
  }

  // MARK: Mark

  /// Shikimori's drawing leaves a third of its square empty (the others fill theirs), so it
  /// is drawn larger to look the same size in the menu.
  private var markScale: CGFloat { self == .shikimori ? 1.35 : 1 }

#if os(tvOS)
  private static let markSide: CGFloat = 40
#elseif os(macOS)
  private static let markSide: CGFloat = 20
#else
  private static let markSide: CGFloat = 22
#endif

  /// The mark at a menu icon's size. A tab's and a menu's icon is drawn at the picture's own
  /// size whatever frame it is given, so on UIKit the picture itself is that size.
  @MainActor @ViewBuilder
  var mark: some View {
#if canImport(UIKit)
    if let image = Self.markImage(artwork, scale: markScale) {
      Image(uiImage: image)
    } else {
      Image(systemName: "play.rectangle")
    }
#else
    Image.piraticUI(artwork)
      .resizable()
      .scaledToFit()
      .frame(width: Self.markSide * markScale, height: Self.markSide * markScale)
      .frame(width: Self.markSide, height: Self.markSide)
#endif
  }

#if canImport(UIKit)
  @MainActor private static var marks: [String: UIImage] = [:]

  @MainActor private static func markImage(_ name: String, scale: CGFloat) -> UIImage? {
    if let image = marks[name] { return image }
    guard let source = ProviderMark.uiImage(named: name) else { return nil }
#if os(tvOS)
    // Apple TV's sidebar stretches a picture to its 50 pt slot whatever its size, so the
    // mark is drawn at a glyph's size inside a canvas of the slot's.
    let size = CGSize(width: 50, height: 50)
    let scale = scale * markSide / size.width
#else
    // iPad's sidebar starts a name after its icon: as wide as the glyphs' column, so the
    // services' names stand in line with the other rows'.
    let isPad = UIDevice.current.userInterfaceIdiom == .pad
    let size = isPad ? CGSize(width: 28, height: 27) : CGSize(width: markSide, height: markSide)
#endif
    let drawn = UIGraphicsImageRenderer(size: size).image { _ in
      let fit = min(size.width / source.size.width, size.height / source.size.height) * scale
      let fitted = CGSize(width: source.size.width * fit, height: source.size.height * fit)
      source.draw(in: CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                             width: fitted.width, height: fitted.height))
    }
    // A one-colour mark (Shikimori's) keeps following the row's text colour.
    let image = drawn.withRenderingMode(source.renderingMode == .alwaysTemplate ? .alwaysTemplate : .alwaysOriginal)
    marks[name] = image
    return image
  }
#endif
}

extension SidebarPlace {
  /// The place's menu row: a service under its own mark, everything else under its glyph.
  @MainActor
  var label: some View {
    Label {
      Text(verbatim: title)
    } icon: {
      if let service {
        service.mark
      } else {
        Image(glyph: systemImage)
      }
    }
  }
}
