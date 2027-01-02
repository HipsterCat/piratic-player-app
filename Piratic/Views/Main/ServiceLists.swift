//
//  ServiceLists.swift
//  Piratic
//
//  The shelves of a page built without kino.pub: the lists of TMDB, MyAnimeList, TheTVDB,
//  Trakt, Ivi, soap4.me and Shikimori, a genre's page of them, and the streaming services.
//

import Foundation
import KinoPubBackend
import PiraticUI

extension HomeCatalog {
  /// A list of another service as a row: its path (`CatalogTitlesClient.tmdbList`) and name.
  struct GuestList: Equatable, Identifiable {
    let id: String
    let path: String
    let titleKey: String
    /// «Скоро»: only what is still to come, soonest first. Every other list leaves those
    /// out (Sasha, 2026-12-04: an Avengers months away topped «Популярное»).
    var coming = false
    /// The service whose own score its cards show: its page's shelves, not the same list
    /// standing among other services' on a common page.
    var scoredBy: ServicePage? = nil
    /// The service the row on Home stands for: it is named so and opens the service's page.
    var service: ServicePage? = nil
    /// Only what cinemas show now: with «digital releases only» there is nothing in it.
    var isInCinemas: Bool { path.hasPrefix("movie/now_playing") }

    /// «Трейлеры и тизеры»: wide cards that play, in the worker's order.
    var isTrailers: Bool { path == HomeCatalog.trailersPath }

    /// Whose list it is, for Settings.
    var source: String {
      if path.hasPrefix("v1/lists/mal/") { return "MyAnimeList" }
      if path.hasPrefix("v1/lists/tvdb/") { return "TheTVDB" }
      if path.hasPrefix("v1/lists/soap4me/") { return "soap4.me" }
      if path.hasPrefix("v1/lists/ivi/") { return "Service_Ivi".localized }
      if path.hasPrefix("v1/lists/trakt/") { return "Trakt" }
      if path.hasPrefix("v1/lists/shikimori/") { return "Shikimori" }
      return "TMDB"
    }

    /// A service's whole catalogue in one order (piratic-watch src/catalogs.js), hundreds of
    /// pages long; the worker's other lists are short and end soon.
    static func isCatalogue(_ path: String) -> Bool {
      guard path.hasPrefix("v1/lists/"), let id = path.split(separator: "/").last else { return false }
      return ["films-", "series-", "anime-"].contains { id.hasPrefix($0) }
    }
  }

  /// A page of lists without a banner: a genre's (`ServiceGenre`), a streaming service's.
  struct ListPage: Equatable {
    let title: String
    let lists: [GuestList]
  }

  /// The kinds a page without kino.pub exists for: what TMDB can list by genre.
  static let guestKinds: Set<CatalogKind> = [.anime, .cartoons, .documentaries, .tvShows,
                                             .concerts, .standup, .shorts]

  /// Which lists a page shows without kino.pub (Sasha, 2026-12-03: browse first, connect a
  /// source on «Смотреть»), all of them, in the default order; the viewer's own order and
  /// ticks are `ServiceListStore`'s. The first one fronts the banner, so it is always what
  /// is current, never an all-time chart (Sasha, 2026-12-22).
  static func guestLists(contentType: MediaType?, kind: CatalogKind?, now: Date = Date()) -> [GuestList] {
    if let kind { return guestKindLists(kind, now: now) }
    switch contentType {
    case .movie: return movieLists(now: now)
    case .serial: return seriesLists(now: now)
    default:
      return [GuestList(id: "guest-trending", path: "trending/all/week", titleKey: "Home_Guest_Trending"),
              upcomingFilms(now: now)]
        + (FeatureFlags.homeTrailersRowEnabled
           ? [GuestList(id: trailersRowID, path: trailersPath, titleKey: "Трейлеры и тизеры")] : [])
        + [GuestList(id: "guest-popular-movie", path: "movie/popular", titleKey: "Home_Guest_PopularMovies"),
              GuestList(id: "guest-popular-tv", path: "tv/popular", titleKey: "Home_Guest_PopularSeries"),
              GuestList(id: "guest-top-movie", path: "movie/top_rated", titleKey: "Home_Guest_TopRatedMovies")]
    }
  }

  nonisolated private static let popular = "sort_by=popularity.desc"
  /// TMDB's animation and children's genres.
  private static let kids = "16%7C10762"
  private static let best = "sort_by=vote_average.desc"

  /// «Скоро»: TMDB's films still to come, the awaited first. `movie/upcoming` is a short
  /// window that is mostly out already (9 left of three pages, 2026-12-04).
  nonisolated static func upcomingFilms(now: Date) -> GuestList {
    GuestList(id: "guest-upcoming",
              path: "discover/movie?\(popular)&primary_release_date.gte=\(guestTomorrow(now: now))",
              titleKey: "Home_Guest_Upcoming", coming: true)
  }

  private static func movieLists(now: Date) -> [GuestList] {
    // Comedies and dramas are only that: with every crime series TMDB also calls a drama and
    // a comedy, three shelves began with the same titles.
    // Genre shelves are of the last years: an all-time list by popularity is the same
    // twenty films on every page.
    let recent = "primary_release_date.gte=\(yearsAgo(3, from: now))&primary_release_date.lte=\(guestDay(now))"
    func genre(_ id: String, _ genres: String, _ key: String, extra: String = "") -> GuestList {
      GuestList(id: "guest-movie-\(id)", path: "discover/movie?with_genres=\(genres)\(extra)&\(recent)&\(popular)",
                titleKey: key)
    }
    return [
      GuestList(id: "guest-trending-movie", path: "trending/movie/week", titleKey: "Home_Guest_Trending"),
      GuestList(id: "guest-now-playing", path: "movie/now_playing", titleKey: "Home_Guest_NowPlaying"),
      // Other services' own charts between TMDB's, each to its end (Sasha, 2026-12-23: «чтобы
      // это не было ограничено тупым тмдб и кинопабом»).
      GuestList(id: "guest-trakt-movie", path: "v1/lists/trakt/films-trending", titleKey: "Service_TraktTrending"),
      // What soap4.me added last, this year's and the last's (Sasha, 2026-12-22).
      GuestList(id: "guest-soap4me-movie", path: "v1/lists/soap4me/movies", titleKey: "Service_NewOnSoap4me"),
      GuestList(id: "guest-ivi-movie", path: "v1/lists/ivi/films-popular", titleKey: "Service_PopularOnIvi"),
      GuestList(id: "guest-tvdb-movie", path: "v1/lists/tvdb/movies", titleKey: "Service_YearsBest"),
      upcomingFilms(now: now),
      GuestList(id: "guest-popular-movie", path: "movie/popular", titleKey: "Home_Guest_Popular"),
      genre("action", "28%7C12", "Service_ActionAdventure",
            extra: "&without_genres=16%7C878%7C14&vote_count.gte=20"),
      GuestList(id: "guest-soap4me-movie-top", path: "v1/lists/soap4me/films-top", titleKey: "Service_BestOnSoap4me"),
      genre("scifi", "878%7C14", "Service_SciFiFantasy", extra: "&without_genres=16"),
      genre("thriller", "53%7C80%7C9648", "Service_ThrillersCrime", extra: "&without_genres=16%7C28%7C12%7C878%7C14%7C27&vote_count.gte=20"),
      genre("comedy", "35", "Service_Comedies",
            extra: "&without_genres=16%7C28%7C12%7C878%7C14%7C53%7C80%7C9648%7C27&vote_count.gte=20"),
      GuestList(id: "guest-ivi-movie-new", path: "v1/lists/ivi/films-new", titleKey: "Service_NewOnIvi"),
      genre("horror", "27", "Service_Horror"),
      genre("drama", "18", "Service_Dramas", 
            extra: "&without_genres=16%7C28%7C12%7C878%7C14%7C53%7C80%7C9648%7C27%7C35&vote_count.gte=100"),
      genre("family", "10751", "Service_Family"),
      GuestList(id: "guest-movie-russian",
                path: "discover/movie?with_original_language=ru&\(recent)&\(popular)", titleKey: "Service_RussianFilms"),
      GuestList(id: "guest-top-movie", path: "movie/top_rated", titleKey: "Home_Guest_TopRated"),
    ]
  }

  private static func seriesLists(now: Date) -> [GuestList] {
    let today = guestDay(now)
    // No news, reality, soaps or talk: they air daily and top every popularity list.
    let scripted = "without_genres=10763%7C10764%7C10766%7C10767"
    let recent = "air_date.gte=\(yearsAgo(3, from: now))&vote_count.gte=30"
    func genre(_ id: String, _ genres: String, _ key: String, without: String = kids) -> GuestList {
      GuestList(id: "guest-tv-\(id)",
                path: "discover/tv?with_genres=\(genres)&without_genres=\(without)%7C10763%7C10764%7C10766%7C10767"
                  + "&first_air_date.gte=\(yearsAgo(10, from: now))&\(recent)&\(popular)",
                titleKey: key)
    }
    return [
      GuestList(id: "guest-trending-tv", path: "trending/tv/week", titleKey: "Home_Guest_Trending"),
      GuestList(id: "guest-on-air", path: "tv/on_the_air", titleKey: "Home_Guest_OnTheAir"),
      GuestList(id: "guest-trakt-tv", path: "v1/lists/trakt/series-trending", titleKey: "Service_TraktTrending"),
      GuestList(id: "guest-soap4me-tv", path: "v1/lists/soap4me/series", titleKey: "Service_NewOnSoap4me"),
      GuestList(id: "guest-ivi-tv", path: "v1/lists/ivi/series-popular", titleKey: "Service_PopularOnIvi"),
      GuestList(id: "guest-new-tv",
                path: "discover/tv?first_air_date.gte=\(yearsAgo(1, from: now))&first_air_date.lte=\(today)"
                  + "&\(scripted)&vote_count.gte=10&\(popular)",
                titleKey: "Service_NewSeries"),
      GuestList(id: "guest-tvdb-tv", path: "v1/lists/tvdb/series", titleKey: "Service_YearsBest"),
      GuestList(id: "guest-popular-tv", path: "tv/popular", titleKey: "Home_Guest_Popular"),
      GuestList(id: "guest-soap4me-tv-popular", path: "v1/lists/soap4me/series-popular", titleKey: "Service_PopularOnSoap4me"),
      genre("crime", "80%7C9648", "Service_CrimeDetective"),
      genre("scifi", "10765", "Service_SciFiFantasy"),
      // Without wrestling shows (keywords «pro wrestling», «sports entertainment»).
      genre("action", "10759&without_keywords=206441%7C191498", "Service_ActionAdventure"),
      GuestList(id: "guest-soap4me-tv-top", path: "v1/lists/soap4me/series-top", titleKey: "Service_BestOnSoap4me"),
      GuestList(id: "guest-ivi-tv-new", path: "v1/lists/ivi/series-new", titleKey: "Service_NewOnIvi"),
      genre("comedy", "35", "Service_Comedies", without: "\(kids)%7C18%7C80%7C9648%7C10759%7C10765"),
      genre("drama", "18", "Service_Dramas", without: "\(kids)%7C35%7C80%7C9648%7C10759%7C10765"),
      GuestList(id: "guest-tv-mini", path: "discover/tv?with_type=2&\(scripted)&\(recent)&\(popular)",
                titleKey: "Service_MiniSeries"),
      GuestList(id: "guest-tv-korean",
                path: "discover/tv?with_original_language=ko&\(scripted)&\(recent)&\(popular)",
                titleKey: "Service_KoreanDramas"),
      GuestList(id: "guest-tv-russian",
                path: "discover/tv?with_original_language=ru&\(scripted)%7C16%7C10762"
                  + "&air_date.gte=\(yearsAgo(3, from: now))&\(popular)",
                titleKey: "Service_RussianSeries"),
      GuestList(id: "guest-top-tv", path: "tv/top_rated", titleKey: "Home_Guest_TopRated"),
    ]
  }

  /// `count` years before `date`, as TMDB takes a day.
  private static func yearsAgo(_ count: Int, from date: Date) -> String {
    guestDay(date.addingTimeInterval(-Double(count) * 365 * 86_400))
  }

  /// TMDB genres: 16 animation, 99 documentary, 10764 reality, 10767 talk; keyword 210024
  /// is «anime» (Japanese animation is anime, the rest of animation is cartoons).
  private static func guestKindLists(_ kind: CatalogKind, now: Date) -> [GuestList] {
    let year = yearsAgo(1, from: now)
    let today = guestDay(now)
    let newFilms = "primary_release_date.gte=\(year)&primary_release_date.lte=\(today)&\(popular)"
    let newShows = "first_air_date.gte=\(year)&first_air_date.lte=\(today)&\(popular)"
    func list(_ id: String, _ path: String, _ key: String, coming: Bool = false) -> GuestList {
      GuestList(id: "guest-\(kind.rawValue)-\(id)", path: path, titleKey: key, coming: coming)
    }
    switch kind {
    case .anime:
      // MyAnimeList's own charts (Sasha, 2026-12-22: «Mal для аниме категории»), kept by the
      // worker; the decades are TMDB's Japanese animation by first air date.
      let anime = "with_genres=16&with_original_language=ja"
      func decade(_ start: Int) -> GuestList {
        list("\(start)s", "discover/tv?\(anime)&first_air_date.gte=\(start)-01-01&first_air_date.lte=\(start + 9)-12-31"
              + "&vote_count.gte=100&\(best)", "Service_Anime\(start)s")
      }
      func genre(_ id: String, _ key: String) -> GuestList {
        list("genre-\(id)", "v1/lists/shikimori/anime-popular-\(id)", key)
      }
      return [list("season", "v1/lists/mal/season", "Service_AnimeSeason"),
              list("airing", "v1/lists/mal/airing", "Service_AnimeAiring"),
              list("upcoming", "v1/lists/mal/upcoming", "Service_ComingSoon", coming: true),
              list("popular", "v1/lists/mal/popular", "Service_AnimePopular"),
              list("movies", "v1/lists/mal/movies", "Service_AnimeMovies"),
              list("top", "v1/lists/mal/top", "Service_AnimeTop"),
              list("favorites", "v1/lists/mal/favorites", "Service_AnimeFavorites"),
              decade(2020), decade(2010), decade(2000), decade(1990), decade(1980),
              // MyAnimeList's charts have no genres; Shikimori's have.
              genre("action", "Service_AnimeAction"), genre("romance", "Service_AnimeRomance"),
              genre("fantasy", "Service_AnimeFantasy"), genre("comedy", "Service_Comedies"),
              genre("sci-fi", "Service_AnimeSciFi"), genre("supernatural", "Service_AnimeSupernatural"),
              genre("mystery", "Service_AnimeMystery"), genre("horror", "Service_Horror"),
              genre("drama", "Service_Dramas"), genre("sport", "Service_AnimeSport")]
    case .cartoons:
      let cartoons = "with_genres=16&without_keywords=210024"
      return [list("new", "discover/movie?\(cartoons)&\(newFilms)", "Service_NewFilms"),
              list("new-tv", "discover/tv?\(cartoons)&\(newShows)", "Service_NewSeries"),
              list("movie", "discover/movie?\(cartoons)&\(popular)", "Home_Guest_PopularMovies"),
              list("tv", "discover/tv?\(cartoons)&\(popular)", "Home_Guest_PopularSeries"),
              list("top", "discover/movie?\(cartoons)&\(best)&vote_count.gte=1000", "Home_Guest_TopRatedMovies")]
    case .documentaries:
      return [list("new-tv", "discover/tv?with_genres=99&\(newShows)", "Service_NewSeries"),
              list("new", "discover/movie?with_genres=99&\(newFilms)", "Service_NewFilms"),
              list("movie", "discover/movie?with_genres=99&\(popular)", "Home_Guest_PopularMovies"),
              list("tv", "discover/tv?with_genres=99&\(popular)", "Home_Guest_PopularSeries"),
              list("top", "discover/movie?with_genres=99&\(best)&vote_count.gte=300", "Home_Guest_TopRatedMovies")]
    case .tvShows:
      let shows = "with_genres=10764%7C10767"
      return [list("new", "discover/tv?\(shows)&\(newShows)", "Service_NewShows"),
              list("tv", "discover/tv?\(shows)&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/tv?\(shows)&\(best)&vote_count.gte=100", "Home_Guest_TopRated")]
    // No TMDB genre for these (Sasha, 2026-12-04: «никогда не поверю что не можем повторить
    // разделы кинопаба без него»): keyword 156205 «concert film», 9716 «stand-up comedy»;
    // a short is what kino.pub files as one, under 40 minutes.
    case .concerts:
      return [list("movie", "discover/movie?with_keywords=156205&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/movie?with_keywords=156205&\(best)&vote_count.gte=50", "Home_Guest_TopRated")]
    case .standup:
      return [list("movie", "discover/movie?with_keywords=9716&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/movie?with_keywords=9716&\(best)&vote_count.gte=50", "Home_Guest_TopRated")]
    case .shorts:
      let short = "with_runtime.lte=40&with_runtime.gte=1&without_genres=10770"
      return [list("movie", "discover/movie?\(short)&\(popular)", "Home_Guest_Popular"),
              list("top", "discover/movie?\(short)&\(best)&vote_count.gte=200", "Home_Guest_TopRated")]
    default:
      return []
    }
  }
}

/// A genre of films or series as a page of shelves: the genre in every service that files
/// its titles by one, each shelf opening its whole list (Sasha, 2026-12-23).
struct ServiceGenre: Hashable, Identifiable {
  /// TMDB's genre id. Its TV genres fold two of ours into one («Боевики и приключения»).
  let tmdbID: Int
  let isSeries: Bool
  let title: String

  var id: String { "\(isSeries ? "tv" : "movie")-\(tmdbID)" }
  var contentType: MediaType { isSeries ? .serial : .movie }

  /// The other services' name for it (piratic-watch src/catalogs.js, `GENRES`).
  private static let names: [Int: String] = [
    28: "action", 12: "adventure", 35: "comedy", 80: "crime", 18: "drama", 10751: "family", 14: "fantasy",
    36: "history", 27: "horror", 10402: "music", 9648: "mystery", 10749: "romance", 878: "sci-fi",
    53: "thriller", 10752: "war", 37: "western",
    10759: "action", 10765: "sci-fi", 10768: "war", 10762: "kids",
  ]

  func lists(now: Date = Date()) -> [HomeCatalog.GuestList] {
    let type = isSeries ? "tv" : "movie"
    let services = isSeries ? "series" : "films"
    let day = isSeries ? "first_air_date" : "primary_release_date"
    let discover = "discover/\(type)?with_genres=\(tmdbID)"
    func tmdb(_ list: String, _ query: String, _ key: String) -> HomeCatalog.GuestList {
      .init(id: "genre-\(id)-\(list)", path: "\(discover)&\(query)", titleKey: key)
    }
    let year = HomeCatalog.guestDay(now.addingTimeInterval(-365 * 86_400))
    let popular = tmdb("popular", "sort_by=popularity.desc&vote_count.gte=20", "Home_Guest_Popular")
    let new = tmdb("new", "sort_by=popularity.desc&\(day).gte=\(year)&\(day).lte=\(HomeCatalog.guestDay(now))&vote_count.gte=10",
                   isSeries ? "Service_NewSeries" : "Service_NewFilms")
    let best = tmdb("top", "sort_by=vote_average.desc&vote_count.gte=\(isSeries ? 200 : 500)", "Home_Guest_TopRated")
    guard let name = Self.names[tmdbID] else { return [popular, new, best] }
    func service(_ source: String, _ order: String, _ key: String) -> HomeCatalog.GuestList {
      .init(id: "genre-\(id)-\(source)-\(order)", path: "v1/lists/\(source)/\(services)-\(order)-\(name)", titleKey: key)
    }
    // Ivi files no children's series, and no westerns or musicals among series; soap4.me has
    // genres for series only, none for children.
    let onIvi = name != "kids" && !(isSeries && ["western", "music"].contains(name))
    let onSoap4me = isSeries && name != "kids"
    return [popular, service("trakt", "trending", "Service_TraktTrending")]
      + (onIvi ? [service("ivi", "popular", "Service_PopularOnIvi")] : [])
      + (onSoap4me ? [service("soap4me", "new", "Service_NewOnSoap4me")] : [])
      + [new]
      + (onSoap4me ? [service("soap4me", "popular", "Service_PopularOnSoap4me")] : [])
      + (onIvi ? [service("ivi", "new", "Service_NewOnIvi")] : [])
      + (onSoap4me ? [service("soap4me", "top", "Service_BestOnSoap4me")] : [])
      + [best]
  }
}

/// A streaming service as a card at the foot of Movies and Series; it opens the service's
/// own films or series (Sasha, 2026-12-22: «по стримингам разнести карточки внизу»).
struct StreamingService: Identifiable, Hashable {
  let id: String
  let name: String
  /// TMDB networks («213», several joined with `%7C`): what the service made or first aired.
  var networks: String?
  /// TMDB's id of the service in «where to watch», with the country it is asked for: what is
  /// in its library. Films have no network, so theirs is always this one.
  var provider: Int?
  var region = "US"
  /// Series by the library, not the network: Crunchyroll made few, TMDB files the rest
  /// under the Japanese channels.
  var listsSeriesByProvider = false
  /// Votes a series needs, so that daily local shows nobody rated do not lead the list.
  var minimumVotes = 100
  var headerPictureURL: URL?

  /// The 16:9 card in PiraticUI's `Media.xcassets/streaming`.
  var artwork: String { "streaming-\(id)" }

  static let all: [StreamingService] = [
    StreamingService(id: "netflix", name: "Netflix", networks: "213", provider: 8),
    StreamingService(id: "hbomax", name: "HBO Max", networks: "49%7C3186", provider: 1899),
    StreamingService(id: "disneyplus", name: "Disney+", networks: "2739", provider: 337,
                     headerPictureURL: URL(string: "https://is1-ssl.mzstatic.com/image/thumb/Features123/v4/56/c8/d5/56c8d562-8010-f0c6-5fca-f7fdf63b1bd5/pr_source.png/2400x600fa.png")),
    StreamingService(id: "primevideo", name: "Prime Video", networks: "1024", provider: 9),
    StreamingService(id: "appletv", name: "Apple TV", networks: "2552", provider: 350),
    StreamingService(id: "hulu", name: "Hulu", networks: "453", provider: 15),
    StreamingService(id: "paramountplus", name: "Paramount+", networks: "4330", provider: 2303),
    StreamingService(id: "crunchyroll", name: "Crunchyroll", provider: 283, listsSeriesByProvider: true),
    StreamingService(id: "starz", name: "STARZ", networks: "318", provider: 43),
    StreamingService(id: "mubi", name: "MUBI", provider: 11),
    StreamingService(id: "kinopoisk", name: "Кинопоиск", networks: "3827", provider: 117, region: "RU", minimumVotes: 5),
    StreamingService(id: "start", name: "START", networks: "2493", minimumVotes: 5),
    StreamingService(id: "premier", name: "PREMIER", networks: "2859", minimumVotes: 5),
    StreamingService(id: "kion", name: "KION", networks: "4085", minimumVotes: 5),
  ]

  /// The service's list for a page; nil where it has none (START's films, MUBI's series).
  func path(for contentType: MediaType?) -> String? {
    let popular = "sort_by=popularity.desc"
    switch contentType {
    case .movie:
      return provider.map {
        "discover/movie?with_watch_providers=\($0)&watch_region=\(region)&with_watch_monetization_types=flatrate&\(popular)"
      }
    case .serial:
      // No news, reality, soaps, talk or kids: daily shows top every popularity list.
      let scripted = "without_genres=10762%7C10763%7C10764%7C10766%7C10767&vote_count.gte=\(minimumVotes)&\(popular)"
      if listsSeriesByProvider {
        return provider.map { "discover/tv?with_watch_providers=\($0)&watch_region=\(region)&\(scripted)" }
      }
      return networks.map { "discover/tv?with_networks=\($0)&\(scripted)" }
    default:
      return nil
    }
  }

  func recentPaths(days: Int, today: Date = Date()) -> [String] {
    let lower = HomeCatalog.guestDay(today.addingTimeInterval(-Double(days) * 86_400))
    let upper = HomeCatalog.guestDay(today)
    return [MediaType.movie, .serial].compactMap { type in
      let day = type == .movie ? "primary_release_date" : "first_air_date"
      return path(for: type).map {
        $0.replacingOccurrences(of: "sort_by=popularity.desc", with: "sort_by=\(day).desc")
          + "&\(day).gte=\(lower)&\(day).lte=\(upper)"
      }
    }
  }

  /// Its films and its series as shelves of one page, for a card that is of neither.
  var page: HomeCatalog.ListPage {
    func lists(_ type: MediaType, popular: String, new: String, top: String) -> [HomeCatalog.GuestList] {
      guard let path = path(for: type) else { return [] }
      let day = type == .movie ? "primary_release_date" : "first_air_date"
      func list(_ slot: String, _ path: String, _ key: String) -> HomeCatalog.GuestList {
        .init(id: "streaming-\(id)-\(type.rawValue)-\(slot)", path: path, titleKey: key)
      }
      func sorted(_ order: String) -> String {
        path.replacingOccurrences(of: "sort_by=popularity.desc", with: "sort_by=\(order).desc")
      }
      // The series' path has its own floor of votes, and TMDB takes one.
      let rated = type == .movie ? "&vote_count.gte=\(minimumVotes * 3)" : ""
      return [list("popular", path, popular),
              list("new", "\(sorted(day))&\(day).lte=\(HomeCatalog.guestDay(Date()))"
                     + (type == .movie ? "&vote_count.gte=20" : ""), new),
              list("top", sorted("vote_average") + rated, top)]
    }
    let series = lists(.serial, popular: "Home_Guest_PopularSeries", new: "Service_NewSeries", top: "Service_TopRatedSeries")
    let films = lists(.movie, popular: "Home_Guest_PopularMovies", new: "Service_NewFilms", top: "Home_Guest_TopRatedMovies")
    // Kind by kind in turns: popular of both, then what is new, then the best.
    return .init(title: name, lists: (0..<3).flatMap { index in
      [series, films].compactMap { $0.indices.contains(index) ? $0[index] : nil }
    })
  }
}

/// Home's rows common to every service: each takes the matching list of every service
/// ticked in the menu (Sasha, 2026-12-25). `docs/product/service-pages.md`.
enum HomeMix: CaseIterable, Hashable, Sendable {
  case newEpisodes, novelties

  var rowID: String {
    switch self {
    case .newEpisodes: "home-new-episodes"
    case .novelties: "home-novelties"
    }
  }

  var titleKey: String {
    switch self {
    case .newEpisodes: "NewEpisodesTitle"
    case .novelties: "Новинки"
    }
  }

  /// Кинопаб's part: a shelf of its own page (`HomeCatalog.homeSectionSpecsByID`).
  var kinopubSection: String {
    switch self {
    case .newEpisodes: "recently-updated"
    case .novelties: "fresh"
    }
  }

  /// The worker's lists by service. Shikimori and Trakt have charts only, nothing by date.
  func paths(of service: ServicePage) -> [String] {
    switch (self, service) {
    case (.newEpisodes, .soap4me): ["v1/lists/soap4me/series"]
    case (.novelties, .soap4me): ["v1/lists/soap4me/movies"]
    case (.novelties, .myAnimeList): ["v1/lists/mal/season"]
    case (.novelties, .ivi): ["v1/lists/ivi/films-new", "v1/lists/ivi/series-new"]
    default: []
    }
  }

  /// A service also calls new what it has only just added: an old film is not news here.
  func admits(_ card: MediaCard) -> Bool {
    switch self {
    case .newEpisodes: card.isSeries
    case .novelties: card.year.map { $0 >= HomeCatalog.lastYear } ?? true
    }
  }
}
