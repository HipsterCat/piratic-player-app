//
//  HomeFeedLists.swift
//  Piratic
//
//  The feed's lists by when and where a title came out (Sasha, 2026-12-26: «у нас больше контента
//  гораздо да и придумать можно»): what is new and coming, the streaming services' charts, hidden
//  gems, a year, an actor. Every path filters by what the row's name says.
//

import Foundation
import KinoPubBackend
import PiraticUI

extension HomeFeedEntry {
  private static let popular = "sort_by=popularity.desc"
  private static let known = "sort_by=vote_count.desc"
  /// Children's, news, reality, soaps and talk: daily shows top every popularity list.
  private static let scripted = "without_genres=10762%7C10763%7C10764%7C10766%7C10767"

  private static func day(_ now: Date, _ offset: Double) -> String {
    HomeCatalog.guestDay(now.addingTimeInterval(offset * 86_400))
  }

  /// `count` days up to today.
  private static func last(_ count: Double, isSeries: Bool, now: Date) -> String {
    let field = isSeries ? "first_air_date" : "primary_release_date"
    return "\(field).gte=\(day(now, -count))&\(field).lte=\(day(now, 0))"
  }

  // MARK: - Near the top

  /// Rows that stand once near the top, by name; `sections` says where.
  static func front(now: Date) -> [String: HomeFeedEntry] {
    let today = day(now, 0)
    let onStreaming = "with_watch_providers=8%7C9%7C337%7C1899%7C350%7C15%7C2303&watch_region=US"
      + "&with_watch_monetization_types=flatrate"
    let long = day(now, -365)
    var out: [HomeFeedEntry] = [
      list("in-cinemas", "movie/now_playing", "Home_Guest_NowPlaying"),
      list("today", "discover/tv?air_date.gte=\(today)&air_date.lte=\(today)&\(scripted)&vote_count.gte=5&\(popular)",
           "HomeFeed_Today"),
      list("returning", "v1/lists/week/returning", "HomeFeed_Returning"),
      list("premieres", "discover/tv?\(last(30, isSeries: true, now: now))&\(scripted)&vote_count.gte=3&\(popular)",
           "HomeFeed_Premieres"),
      // TMDB's release type 4 is «digital»; the American day is the one it always has.
      list("digital", "discover/movie?with_release_type=4&release_date.gte=\(day(now, -45))&release_date.lte=\(today)"
             + "&region=US&primary_release_date.gte=\(day(now, -400))&vote_count.gte=20&\(popular)", "HomeFeed_Digital"),
      list("streaming-films", "discover/movie?\(onStreaming)&\(last(240, isSeries: false, now: now))&vote_count.gte=30&\(popular)",
           "HomeFeed_StreamingFilms"),
      list("streaming-series", "discover/tv?\(onStreaming)&\(last(120, isSeries: true, now: now))&\(scripted)&vote_count.gte=10&\(popular)",
           "HomeFeed_StreamingSeries"),
      list("popular-films", "movie/popular", "Home_Guest_PopularMovies"),
      list("popular-series", "tv/popular", "Home_Guest_PopularSeries"),
      list("coming-films", HomeCatalog.upcomingFilms(now: now).path, "Home_Guest_Upcoming", coming: true),
      // By language: the rest are mostly without a name or a poster anyone here can read.
      list("coming-series", "discover/tv?first_air_date.gte=\(day(now, 1))&\(scripted)"
             + "&with_original_language=en%7Cru%7Cfr%7Cde%7Ces%7Cit%7Cda%7Csv%7Cno%7Cpl&\(popular)",
           "HomeFeed_ComingSeries", coming: true),
      // Rated high by the few who saw them; a year out, or it is only new.
      list("gems-films", "discover/movie?vote_average.gte=7.6&vote_count.gte=150&vote_count.lte=900&without_genres=99%7C10402"
             + "&with_runtime.gte=70&primary_release_date.gte=1990-01-01&primary_release_date.lte=\(long)&\(popular)",
           "HomeFeed_GemFilms"),
      list("gems-series", "discover/tv?vote_average.gte=8&vote_count.gte=100&vote_count.lte=500&first_air_date.lte=\(long)"
             + "&\(scripted)%7C16%7C99&\(popular)", "HomeFeed_GemSeries"),
      list("oscars", "v1/lists/trakt/832943", "HomeFeed_Oscars"),
      list("short", "discover/movie?with_runtime.gte=60&with_runtime.lte=90&vote_count.gte=2000&without_genres=16&\(popular)",
           "HomeFeed_Short"),
      list("long", "discover/movie?with_runtime.gte=180&vote_count.gte=500&\(known)", "HomeFeed_Long"),
    ]
    out += StreamingService.all.flatMap { streaming($0, now: now) }
    return Dictionary(out.map { (String($0.id.dropFirst(idPrefix.count)), $0) }, uniquingKeysWith: { first, _ in first })
  }

  /// A streaming service's own chart and what is new on it; the feed leaves out a list too short.
  private static func streaming(_ service: StreamingService, now: Date) -> [HomeFeedEntry] {
    func row(_ slot: String, _ type: MediaType, _ key: String, isNew: Bool) -> HomeFeedEntry? {
      guard var path = service.path(for: type) else { return nil }
      if isNew {
        let isSeries = type == .serial
        // New ones have few votes yet.
        path = path.replacingOccurrences(of: "&vote_count.gte=\(service.minimumVotes)", with: "")
          + "&vote_count.gte=\(min(service.minimumVotes, 10))&\(last(365, isSeries: isSeries, now: now))"
      }
      return list("\(service.id)-\(slot)", path, String(format: key.localized, service.name))
    }
    let rows = [row("series", .serial, "HomeFeed_ServiceSeries", isNew: false),
                row("films", .movie, "HomeFeed_ServiceFilms", isNew: false),
                row("new-series", .serial, "HomeFeed_ServiceNewSeries", isNew: true),
                row("new-films", .movie, "HomeFeed_ServiceNewFilms", isNew: true)]
    return rows.compactMap { $0 }
  }

  /// The services' rows that do not stand near the top.
  static func streamingIdeas(now: Date) -> [HomeFeedEntry] {
    StreamingService.all.flatMap { streaming($0, now: now) }
  }

  // MARK: - Ideas

  /// The best known films and series of a year.
  static func yearIdeas(now: Date) -> [HomeFeedEntry] {
    let year = Calendar(identifier: .gregorian).component(.year, from: now)
    let films = (1994..<year).map { year in
      list("year-\(year)-film", "discover/movie?primary_release_year=\(year)&\(known)",
           String(format: "HomeFeed_YearFilms".localized, String(year)))
    }
    let series = (2004..<year).map { year in
      list("year-\(year)-tv", "discover/tv?first_air_date_year=\(year)&\(scripted)&\(known)",
           String(format: "HomeFeed_YearSeries".localized, String(year)))
    }
    return films + series
  }

  static func actorIdeas(isRussian: Bool) -> [HomeFeedEntry] {
    actors.map { actor in
      list("actor-\(actor.id)", "discover/movie?with_cast=\(actor.id)&without_genres=99&\(known)",
           String(format: "HomeFeed_ThemeFilms".localized, isRussian ? actor.russian : actor.name))
    }
  }

  /// TMDB's ids of people.
  private static let actors: [(id: Int, name: String, russian: String)] = [
    (6193, "Leonardo DiCaprio", "Леонардо ДиКаприо"),
    (31, "Tom Hanks", "Том Хэнкс"),
    (287, "Brad Pitt", "Брэд Питт"),
    (3894, "Christian Bale", "Кристиан Бейл"),
    (500, "Tom Cruise", "Том Круз"),
    (380, "Robert De Niro", "Роберт Де Ниро"),
    (1158, "Al Pacino", "Аль Пачино"),
    (85, "Johnny Depp", "Джонни Депп"),
    (1892, "Matt Damon", "Мэтт Дэймон"),
    (192, "Morgan Freeman", "Морган Фримен"),
    (204, "Kate Winslet", "Кейт Уинслет"),
    (1245, "Scarlett Johansson", "Скарлетт Йоханссон"),
    (524, "Natalie Portman", "Натали Портман"),
    (73421, "Joaquin Phoenix", "Хоакин Феникс"),
    (30614, "Ryan Gosling", "Райан Гослинг"),
    (131, "Jake Gyllenhaal", "Джейк Джилленхол"),
    (2037, "Cillian Murphy", "Киллиан Мёрфи"),
    (54693, "Emma Stone", "Эмма Стоун"),
    (5064, "Meryl Streep", "Мэрил Стрип"),
    (2231, "Samuel L. Jackson", "Сэмюэл Л. Джексон"),
    (6968, "Hugh Jackman", "Хью Джекман"),
    (206, "Jim Carrey", "Джим Керри"),
    (2157, "Robin Williams", "Робин Уильямс"),
    (62, "Bruce Willis", "Брюс Уиллис"),
    (1100, "Arnold Schwarzenegger", "Арнольд Шварценеггер"),
    (16483, "Sylvester Stallone", "Сильвестр Сталлоне"),
    (3, "Harrison Ford", "Харрисон Форд"),
    (6384, "Keanu Reeves", "Киану Ривз"),
    (2888, "Will Smith", "Уилл Смит"),
    (976, "Jason Statham", "Джейсон Стейтем"),
    (2963, "Nicolas Cage", "Николас Кейдж"),
    (19292, "Adam Sandler", "Адам Сэндлер"),
    (1023139, "Adam Driver", "Адам Драйвер"),
    (1190668, "Timothée Chalamet", "Тимоти Шаламе"),
    (505710, "Zendaya", "Зендея"),
    (234352, "Margot Robbie", "Марго Робби"),
    (18897, "Jackie Chan", "Джеки Чан"),
    (57755, "Woody Harrelson", "Вуди Харрельсон"),
    (4173, "Anthony Hopkins", "Энтони Хопкинс"),
    (18277, "Sandra Bullock", "Сандра Буллок"),
    (1204, "Julia Roberts", "Джулия Робертс"),
    (112, "Cate Blanchett", "Кейт Бланшетт"),
    (562730, "Danila Kozlovsky", "Данила Козловский"),
    (23440, "Konstantin Khabensky", "Константин Хабенский"),
    (86680, "Yuri Nikulin", "Юрий Никулин"),
    (1190345, "Andrei Mironov", "Андрей Миронов"),
  ]

  // MARK: - Films or series alone

  /// The feed under the shelves of Movies or of Series: the lists of that kind alone, and the
  /// streaming services. `titles`: the shelves above, whatever list each is made of.
  static func feed(of type: MediaType, taken: Set<String> = [], titles: Set<String> = [], now: Date = Date()) -> [HomeFeedEntry] {
    let kind = type == .movie ? "movie" : "tv"
    var names = titles
    var out = feed(collections: [], taken: taken, now: now).filter { entry in
      guard case .list(let list) = entry.kind, list.service == nil,
            ["discover/\(kind)?", "\(kind)/"].contains(where: list.path.hasPrefix)
              || (type == .movie ? entry.id == idPrefix + "oscars" : entry.id == idPrefix + "returning") else { return false }
      return names.insert(list.titleKey.localized).inserted
    }
    out.insert(streamingServices, at: min(4, out.count))
    return out
  }
}
