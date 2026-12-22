//
//  ServiceLists.swift
//  Piratic
//
//  The shelves of a page built without kino.pub: TMDB's, MyAnimeList's and TheTVDB's
//  lists, and the streaming services under them.
//

import Foundation
import KinoPubBackend

extension HomeCatalog {
  /// A list of another service as a row: its path (`CatalogTitlesClient.tmdbList`) and name.
  struct GuestList: Equatable, Identifiable {
    let id: String
    let path: String
    let titleKey: String
    /// «Скоро»: only what is still to come, soonest first. Every other list leaves those
    /// out (Sasha, 2026-12-04: an Avengers months away topped «Популярное»).
    var coming = false
    /// Only what cinemas show now: with «digital releases only» there is nothing in it.
    var isInCinemas: Bool { path.hasPrefix("movie/now_playing") }

    /// Whose list it is, for Settings.
    var source: String {
      if path.hasPrefix("v1/lists/mal/") { return "MyAnimeList" }
      if path.hasPrefix("v1/lists/tvdb/") { return "TheTVDB" }
      if path.hasPrefix("v1/lists/soap4me/") { return "soap4.me" }
      return "TMDB"
    }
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
              upcomingFilms(now: now),
              GuestList(id: "guest-popular-movie", path: "movie/popular", titleKey: "Home_Guest_PopularMovies"),
              GuestList(id: "guest-popular-tv", path: "tv/popular", titleKey: "Home_Guest_PopularSeries"),
              GuestList(id: "guest-top-movie", path: "movie/top_rated", titleKey: "Home_Guest_TopRatedMovies")]
    }
  }

  private static let popular = "sort_by=popularity.desc"
  /// TMDB's animation and children's genres.
  private static let kids = "16%7C10762"
  private static let best = "sort_by=vote_average.desc"

  /// «Скоро»: TMDB's films still to come, the awaited first. `movie/upcoming` is a short
  /// window that is mostly out already (9 left of three pages, 2026-12-04).
  private static func upcomingFilms(now: Date) -> GuestList {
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
      // What soap4.me added last, this year's and the last's (Sasha, 2026-12-22).
      GuestList(id: "guest-soap4me-movie", path: "v1/lists/soap4me/movies", titleKey: "Service_NewOnSoap4me"),
      GuestList(id: "guest-tvdb-movie", path: "v1/lists/tvdb/movies", titleKey: "Service_YearsBest"),
      upcomingFilms(now: now),
      GuestList(id: "guest-popular-movie", path: "movie/popular", titleKey: "Home_Guest_Popular"),
      genre("action", "28%7C12", "Service_ActionAdventure",
            extra: "&without_genres=16%7C878%7C14&vote_count.gte=20"),
      genre("scifi", "878%7C14", "Service_SciFiFantasy", extra: "&without_genres=16"),
      genre("thriller", "53%7C80%7C9648", "Service_ThrillersCrime", extra: "&without_genres=16%7C28%7C12%7C878%7C14%7C27&vote_count.gte=20"),
      genre("comedy", "35", "Service_Comedies",
            extra: "&without_genres=16%7C28%7C12%7C878%7C14%7C53%7C80%7C9648%7C27&vote_count.gte=20"),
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
      GuestList(id: "guest-soap4me-tv", path: "v1/lists/soap4me/series", titleKey: "Service_NewOnSoap4me"),
      GuestList(id: "guest-new-tv",
                path: "discover/tv?first_air_date.gte=\(yearsAgo(1, from: now))&first_air_date.lte=\(today)"
                  + "&\(scripted)&vote_count.gte=10&\(popular)",
                titleKey: "Service_NewSeries"),
      GuestList(id: "guest-tvdb-tv", path: "v1/lists/tvdb/series", titleKey: "Service_YearsBest"),
      GuestList(id: "guest-popular-tv", path: "tv/popular", titleKey: "Home_Guest_Popular"),
      genre("crime", "80%7C9648", "Service_CrimeDetective"),
      genre("scifi", "10765", "Service_SciFiFantasy"),
      // Without wrestling shows (keywords «pro wrestling», «sports entertainment»).
      genre("action", "10759&without_keywords=206441%7C191498", "Service_ActionAdventure"),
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
      return [list("season", "v1/lists/mal/season", "Service_AnimeSeason"),
              list("airing", "v1/lists/mal/airing", "Service_AnimeAiring"),
              list("upcoming", "v1/lists/mal/upcoming", "Service_ComingSoon", coming: true),
              list("popular", "v1/lists/mal/popular", "Service_AnimePopular"),
              list("movies", "v1/lists/mal/movies", "Service_AnimeMovies"),
              list("top", "v1/lists/mal/top", "Service_AnimeTop"),
              list("favorites", "v1/lists/mal/favorites", "Service_AnimeFavorites"),
              decade(2020), decade(2010), decade(2000), decade(1990), decade(1980)]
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

  /// The 16:9 card in PiraticUI's `Media.xcassets/streaming`.
  var artwork: String { "streaming-\(id)" }

  static let all: [StreamingService] = [
    StreamingService(id: "netflix", name: "Netflix", networks: "213", provider: 8),
    StreamingService(id: "hbomax", name: "HBO Max", networks: "49%7C3186", provider: 1899),
    StreamingService(id: "disneyplus", name: "Disney+", networks: "2739", provider: 337),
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

  func route(for contentType: MediaType?) -> Route? {
    path(for: contentType).map { .tmdbList(path: $0, title: name, coming: false) }
  }
}
