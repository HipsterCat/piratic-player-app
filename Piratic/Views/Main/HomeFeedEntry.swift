//
//  HomeFeedEntry.swift
//  Piratic
//
//  What Home's feed holds and in what order (`HomeFeed`): the parts of the app first, each a
//  way into its own page, then ready collections in turns with rows made of a genre, a theme,
//  a country, a studio and a decade. The second part is dealt anew every day.
//

import FeatureLiveTVCore
import Foundation
import PiraticMedia
import PiraticMetadata
import PiraticUI
import SwiftUI

/// A row of the feed that stands for a part of the app, and that part whole on a page of its
/// own (`HomeSectionView`): every row's header leads somewhere (Sasha, 2026-12-26).
enum HomeSection: String, Hashable, CaseIterable {
  case onAir, comingUp
  case services, streaming, studios, people
  case themes, genres, countries, decades

  var titleKey: String {
    switch self {
    case .onAir: "HomeFeed_OnAir"
    case .comingUp: "HomeFeed_ComingUp"
    case .services: "HomeFeed_Services"
    case .streaming: "Service_Streaming"
    case .studios: "HomeFeed_Studios"
    case .people: "HomeFeed_People"
    case .themes: "HomeFeed_Themes"
    case .genres: "SidebarGenres"
    case .countries: "HomeFeed_Countries"
    case .decades: "HomeFeed_Decades"
    }
  }

  var isCapsules: Bool {
    switch self {
    case .themes, .genres, .countries, .decades: true
    case .onAir, .comingUp, .services, .streaming, .studios, .people: false
    }
  }
}

struct HomeFeedEntry: Identifiable {
  struct Capsule: Identifiable {
    let id: String
    let title: String
    /// Its colour picture in Assets › GenreColors.
    var picture: String?
    let route: Route

    var link: MediaCapsuleRow.Capsule {
      .init(id: id, title: title, image: picture.map { Image(decorative: $0) }, destination: route)
    }
  }

  enum Kind {
    case list(HomeCatalog.GuestList)
    case capsules(HomeSection, [Capsule])
    /// TMDB's ids of the studios.
    case studios([Int])
    case calendar, services, streaming, people
    /// Кинопаб's own row, out of the account's catalogue.
    case kinopub
    case broadcasts(TVBroadcasts.Moment)
  }

  static let idPrefix = "feed-"

  let id: String
  let kind: Kind

  private init(_ id: String, _ kind: Kind) {
    self.id = Self.idPrefix + id
    self.kind = kind
  }

  static func list(_ id: String, _ path: String, _ title: String, coming: Bool = false) -> HomeFeedEntry {
    HomeFeedEntry(id, .list(.init(id: idPrefix + id, path: path, titleKey: title, coming: coming)))
  }

  /// A row of what is popular on the service now.
  private static func service(_ page: ServicePage, _ path: String) -> HomeFeedEntry {
    let id = "service-\(page.rawValue)"
    return HomeFeedEntry(id, .list(.init(id: idPrefix + id, path: "v1/lists/\(path)", titleKey: page.title, service: page)))
  }

  // MARK: - The feed

  /// `taken`: the lists already on the page. `collections`: the worker's index of ready ones.
  static func feed(collections: [CatalogTitlesClient.ListEntry], taken: Set<String> = [],
                   now: Date = Date(), isRussian: Bool = AppLanguage.lookupLocale.language.languageCode?.identifier == "ru") -> [HomeFeedEntry] {
    var dice = DayDice(day: Int(now.timeIntervalSince1970 / 86_400))
    let themes = plainThemes.compactMap(TitleTagVocabulary.word(id:)).shuffled(using: &dice)
    let sections = sections(themes: themes, now: now)
    var paths = taken
    for case .list(let list) in sections.map(\.kind) { paths.insert(list.path) }

    let ready = self.collections(collections, isRussian: isRussian)
      .filter { !paths.contains($0.path) }
      .shuffled(using: &dice)
      .map { list("collection-\($0.path)", $0.path, $0.title) }
    let shown = Set(sections.map(\.id))
    let ideas = (ideas(now: now) + streamingIdeas(now: now) + yearIdeas(now: now) + actorIdeas(isRussian: isRussian))
      .filter { !shown.contains($0.id) }
      .shuffled(using: &dice)
    var tail: [HomeFeedEntry] = []
    // A collection, then two ideas: there are more of those.
    for index in 0..<max(ready.count, (ideas.count + 1) / 2) {
      if index < ready.count { tail.append(ready[index]) }
      tail += ideas.dropFirst(index * 2).prefix(2)
      // Now and then a line of tags between the shelves.
      if index % 4 == 3, let more = themeCapsules(themes, line: index / 4 + 1) { tail.append(more) }
    }
    return (sections + tail).filter {
      if case .list(let list) = $0.kind { return !taken.contains(list.path) }
      return true
    }
  }

  /// What `feed` begins with, whatever collections there are.
  static func parts(taken: Set<String>, now: Date = Date()) -> [HomeFeedEntry] {
    var dice = DayDice(day: Int(now.timeIntervalSince1970 / 86_400))
    let themes = plainThemes.compactMap(TitleTagVocabulary.word(id:)).shuffled(using: &dice)
    return sections(themes: themes, now: now).filter {
      if case .list(let list) = $0.kind { return !taken.contains(list.path) }
      return true
    }
  }

  /// `entries` as far as the page has gone, then `feed` without what was asked for already.
  /// A row put off for being late is in both parts of `entries`, and stays ahead.
  static func rejoined(_ entries: [HomeFeedEntry], at position: Int, with feed: [HomeFeedEntry]) -> [HomeFeedEntry] {
    let gone = entries.prefix(position)
    let asked = Set(gone.map(\.id))
    let putOff = entries.dropFirst(position).filter { asked.contains($0.id) }
    return Array(gone) + putOff + feed.filter { !asked.contains($0.id) }
  }

  static var streamingServices: HomeFeedEntry { HomeFeedEntry("streaming", .streaming) }

  /// The parts of the app, each once.
  private static func sections(themes: [TitleTagWord], now: Date) -> [HomeFeedEntry] {
    let today = HomeCatalog.guestDay(now)
    func ago(_ days: Double) -> String { HomeCatalog.guestDay(now.addingTimeInterval(-days * 86_400)) }
    let popular = "sort_by=popularity.desc"
    // Daily news, soaps and talk top every popularity list.
    let scripted = "without_genres=10762%7C10763%7C10764%7C10766%7C10767"
    let week = "air_date.gte=\(today)&air_date.lte=\(HomeCatalog.guestDay(now.addingTimeInterval(7 * 86_400)))"
    let front = front(now: now)
    let rows: [HomeFeedEntry?] = [
      list("trending", "trending/all/week", "HomeFeed_Trending"),
      themeCapsules(themes, line: 0),
      HomeFeedEntry("calendar", .calendar),
      list("airing", "discover/tv?\(week)&\(scripted)&vote_count.gte=50&\(popular)", "HomeFeed_ThisWeek"),
      front["in-cinemas"],
      HomeFeedEntry("services", .services),
      HomeFeedEntry("on-air", .broadcasts(.onAir)),
      HomeFeedEntry("coming-up", .broadcasts(.comingUp)),
      list("critics-year", "v1/lists/trakt/33527137", "HomeFeed_CriticsYear"),
      front["netflix-new-series"],
      HomeFeedEntry("service-kinopub", .kinopub),
      list("alltime-films", "discover/movie?sort_by=vote_count.desc", "HomeFeed_AllTimeFilms"),
      front["digital"],
      front["returning"],
      list("alltime-series", "discover/tv?sort_by=vote_count.desc", "HomeFeed_AllTimeSeries"),
      service(.soap4me, "soap4me/series-popular"),
      front["popular-films"],
      streamingServices,
      list("anime", "v1/lists/mal/season", "HomeFeed_Anime"),
      front["today"],
      front["hbomax-series"],
      service(.ivi, "ivi/films-popular"),
      list("reality", "discover/tv?with_genres=10764&with_original_language=ru%7Cen&air_date.gte=\(ago(730))"
             + "&vote_count.gte=20&\(popular)", "HomeFeed_Reality"),
      front["streaming-films"],
      HomeFeedEntry("people", .people),
      service(.trakt, "trakt/series-trending"),
      front["premieres"],
      front["gems-films"],
      list("standup", "discover/movie?with_keywords=9716&vote_count.gte=20&primary_release_date.lte=\(today)"
             + "&sort_by=primary_release_date.desc", "HomeFeed_Standup"),
      front["disneyplus-new-series"],
      list("cartoons", "discover/movie?with_genres=16&without_keywords=210024&primary_release_date.gte=\(ago(730))"
             + "&primary_release_date.lte=\(today)&\(popular)", "HomeFeed_Cartoons"),
      HomeFeedEntry("studios", .studios(studios)),
      front["coming-films"],
      service(.shikimori, "shikimori/anime-popular"),
      list("documentaries", "discover/tv?with_genres=99&first_air_date.gte=\(ago(1095))&vote_count.gte=5&\(popular)",
           "HomeFeed_Documentaries"),
      front["appletv-series"],
      genreCapsules(),
      list("critics-century", "v1/lists/kinopub/280", "HomeFeed_CriticsCentury"),
      front["oscars"],
      front["streaming-series"],
      service(.myAnimeList, "mal/airing"),
      list("top-series", "tv/top_rated", "Service_TopRatedSeries"),
      front["popular-series"],
      front["netflix-films"],
      list("shows", "discover/tv?with_genres=10767&with_original_language=ru%7Cen&air_date.gte=\(ago(730))"
             + "&vote_count.gte=10&\(popular)", "HomeFeed_Shows"),
      list("concerts", "discover/movie?with_keywords=156205&\(popular)", "HomeFeed_Concerts"),
      front["coming-series"],
      list("mini", "discover/tv?with_type=2&\(scripted)&vote_count.gte=100&\(popular)", "Service_MiniSeries"),
      front["primevideo-series"],
      front["gems-series"],
      countryCapsules(),
      list("korean", "discover/tv?with_original_language=ko&\(scripted)&vote_count.gte=50&\(popular)", "Service_KoreanDramas"),
      front["kinopoisk-series"],
      front["short"],
      list("russian", "discover/movie?with_original_language=ru&primary_release_date.gte=\(ago(1095))"
             + "&primary_release_date.lte=\(today)&\(popular)", "Service_RussianFilms"),
      front["long"],
      decadeCapsules(now: now),
      list("top-films", "movie/top_rated", "Home_Guest_TopRatedMovies"),
    ]
    return rows.compactMap { $0 }
  }

  // MARK: Capsules

  var isFirstThemes: Bool { id == Self.idPrefix + "themes-0" }

  /// Themes in a row of the feed: one line on Apple TV, two or three elsewhere.
#if os(tvOS)
  private static let themesInRow = [14, 14, 14]
#else
  private static let themesInRow = [27, 15]
#endif

  /// The themes that say by themselves what the films are about (Sasha, 2026-12-27: «непонятно
  /// что это»). The rest, such as «Ремейк» or «Эксцентрика», are on the themes' own page.
  static let plainThemes = [
    9882, 9951, 4379, 33465, 310, 4458,             // space, aliens, time travel, parallel worlds, robots, after the end
    12377, 3133, 162846, 616, 12554, 2343,          // zombies, vampires, ghosts, witches, dragons, magic
    9715, 470, 10051, 3149, 10391, 703, 10714,      // superheroes, spies, heists, gangsters, mafia, detectives, serial killers
    378, 10453, 10909, 11612, 6270,                 // prison, con artists, courts, hospital, school
    10349, 12988, 1454, 1462, 779,                  // survival, pirates, treasure, samurai, martial arts
    1956, 273967, 13084, 9672, 818, 5565,           // WWII, war, royalty, true stories, books, biographies
    157303, 9799, 207317, 6075, 4048, 18165, 15162, // first love, romcoms, Christmas, sports, music, animals, dogs
  ]

  /// Our own drawings for the themes one of the genres' fits; the others keep their emoji.
  static let themePictures: [Int: String] = [
    9951: "scifi", 12554: "fantasy", 162846: "supernatural", 1454: "adventure", 703: "mystery",
    3149: "crime", 6075: "sport", 273967: "war", 5565: "biography", 9840: "romance", 192772: "history",
    168713: "western", 12565: "thriller", 295907: "horror", 193171: "comedy", 18035: "family",
  ]

  private static func themeCapsule(_ word: TitleTagWord) -> Capsule {
    let hub = CatalogHub(theme: word)
    guard let picture = themePictures[word.id] else { return capsule(hub) }
    return Capsule(id: idPrefix + "\(hub.kind.rawValue)-\(hub.key)", title: hub.name,
                   picture: "genre_color_" + picture, route: .hub(hub))
  }

  /// Tags of what a title is about, a line of them at a time; nil once all have been shown.
  private static func themeCapsules(_ themes: [TitleTagWord], line: Int) -> HomeFeedEntry? {
    guard themesInRow.indices.contains(line) else { return nil }
    let words = themes.dropFirst(themesInRow.prefix(line).reduce(0, +)).prefix(themesInRow[line])
    guard !words.isEmpty else { return nil }
    return HomeFeedEntry("themes-\(line)", .capsules(.themes, words.map(themeCapsule)))
  }

  private static func genreCapsules() -> HomeFeedEntry? {
    let genres = GenreVocabulary.tmdbGenres.filter { drawnGenres.contains($0.id) }.compactMap(genreCapsule)
    return genres.isEmpty ? nil : HomeFeedEntry("genres", .capsules(.genres, genres))
  }

  private static func genreCapsule(_ genre: Genre) -> Capsule? {
    CatalogHub(genre: genre).map {
      guard drawnGenres.contains(genre.id) else { return capsule($0) }
      return Capsule(id: idPrefix + "genre-\(genre.id)", title: $0.name,
                     picture: "genre_color_" + genre.id.replacingOccurrences(of: "-", with: ""), route: .hub($0))
    }
  }

  /// The genres with a colour picture, by our ids.
  private static let drawnGenres: Set<String> = [
    "action", "adventure", "biography", "comedy", "crime", "drama", "family", "fantasy", "history",
    "horror", "mystery", "romance", "sci-fi", "sport", "supernatural", "thriller", "war", "western",
  ]

  private static func countryCapsules() -> HomeFeedEntry? {
    HomeFeedEntry("countries", .capsules(.countries, (["US", "RU"] + countries).map(countryCapsule)))
  }

  private static func countryCapsule(_ code: String) -> Capsule {
    capsule(CatalogHub(countryCode: code, name: WhereToWatchPreferences.countryName(code),
                       emoji: WhereToWatchPreferences.flag(code)))
  }

  private static func decadeCapsules(now: Date) -> HomeFeedEntry? {
    HomeFeedEntry("decades", .capsules(.decades, decades.reversed().map(decadeCapsule)))
  }

  private static func decadeCapsule(_ decade: Int) -> Capsule {
    let title = "HomeFeed_Decade_\(decade)".localized
    return Capsule(id: idPrefix + "decade-\(decade)", title: title,
                   route: .tmdbList(path: "discover/movie?\(years(decade, isSeries: false))&sort_by=vote_count.desc",
                                    title: title, coming: false))
  }

  private static func capsule(_ hub: CatalogHub) -> Capsule {
    Capsule(id: idPrefix + "\(hub.kind.rawValue)-\(hub.key)",
            title: [hub.emoji, hub.name].compactMap { $0 }.joined(separator: " "), route: .hub(hub))
  }

  // MARK: A section whole

  /// Capsules under one name on a section's own page; `route`: the genre the tags are of.
  struct CapsuleGroup: Identifiable {
    let id: String
    var title: String?
    var route: Route?
    let capsules: [Capsule]
  }

  /// Everything a row of capsules shows a part of; empty for a section of cards.
  static func whole(_ section: HomeSection) -> [CapsuleGroup] {
    switch section {
    case .themes:
      return TitleTagVocabulary.groups.map { group in
        let genre = group.genre.flatMap(GenreVocabulary.genre(id:)).flatMap(CatalogHub.init(genre:))
        return CapsuleGroup(id: group.genre ?? "rest", title: genre?.name ?? "HomeFeed_OtherThemes".localized,
                            route: genre.map(Route.hub), capsules: group.words.map(themeCapsule))
      }
    case .genres:
      // Those with a picture first: they are the main ones.
      let genres = GenreVocabulary.tmdbGenres
      let sorted = genres.filter { drawnGenres.contains($0.id) } + genres.filter { !drawnGenres.contains($0.id) }
      return [CapsuleGroup(id: section.rawValue, capsules: sorted.compactMap(genreCapsule))]
    case .countries:
      let rest = moreCountries.map(countryCapsule).sorted {
        countryName($0).localizedStandardCompare(countryName($1)) == .orderedAscending
      }
      return [CapsuleGroup(id: section.rawValue, capsules: (["US", "RU"] + countries).map(countryCapsule) + rest)]
    case .decades:
      return [CapsuleGroup(id: section.rawValue, capsules: ([1930, 1940, 1950] + decades + [2020]).reversed().map(decadeCapsule))]
    case .onAir, .comingUp, .services, .streaming, .studios, .people:
      return []
    }
  }

  private static func countryName(_ capsule: Capsule) -> String {
    if case .hub(let hub) = capsule.route { return hub.name }
    return capsule.title
  }

  /// TMDB's ids: the row's studios, then the rest of the known ones.
  static let studios = [41077, 3, 420, 10342, 174, 33, 2, 4, 5, 923, 11461, 3172, 521, 1, 6704, 10163, 12, 1632]
  static let moreStudios = [25, 127928, 43, 10146, 90733, 6125, 128064, 491, 21, 60, 34, 559, 2251, 11537, 297, 882,
                            7, 14, 9195, 7576, 81, 2575, 2785]

  // MARK: Ready collections

  /// Not for a front page: lists of sex scenes and scandals, and a year that its films do not match.
  private static let leftOut: Set<String> = ["v1/lists/kinopub/85", "v1/lists/kinopub/92",
                                             "v1/lists/kinopub/805", "v1/lists/trakt/24146149",
                                             // «Best of» a year with films of the one before.
                                             "v1/lists/kinopub/925", "v1/lists/trakt/33527137",
                                             "v1/lists/trakt/6172354"]

  /// The collections named in the viewer's language: TMDB's and Trakt's keep the name they
  /// were given, and some of those are in Turkish or Thai.
  static func collections(_ all: [CatalogTitlesClient.ListEntry],
                          isRussian: Bool) -> [CatalogTitlesClient.ListEntry] {
    var titles = Set<String>()
    return all.filter { entry in
      guard !leftOut.contains(entry.path), (entry.count ?? .max) >= 5 else { return false }
      let cyrillic = entry.title.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
      let isReadable = isRussian ? cyrillic : entry.title.unicodeScalars.allSatisfy { $0.value < 0x0250 || (0x2010...0x2026).contains($0.value) }
      return isReadable && titles.insert(entry.title.lowercased()).inserted
    }
  }

  // MARK: Ideas

  private static let decades = [1960, 1970, 1980, 1990, 2000, 2010]
  private static let countries = ["GB", "FR", "IT", "ES", "DE", "JP", "KR", "CN", "IN", "TR", "SE", "DK", "PL", "BR"]
  /// On the countries' own page only.
  private static let moreCountries = ["AU", "AT", "AR", "AM", "BE", "BY", "CA", "CH", "CL", "CO", "CZ", "EG", "FI", "GE",
                                      "GR", "HK", "HU", "ID", "IE", "IL", "IR", "IS", "KZ", "MX", "NL", "NO", "NZ", "PH",
                                      "PT", "RO", "RS", "TH", "TW", "UA", "ZA"]
  /// TMDB's genres of films by the shelf's name.
  private static let filmGenres: [(key: String, genres: String)] = [
    ("Service_Comedies", "35&without_genres=18"), ("Service_Horror", "27"), ("Service_Dramas", "18"),
    ("Service_SciFiFantasy", "878%7C14"), ("Service_ActionAdventure", "28%7C12"),
    ("Service_ThrillersCrime", "53%7C80"), ("HomeFeed_Westerns", "37"), ("HomeFeed_Melodramas", "10749"),
    ("HomeFeed_WarFilms", "10752"), ("HomeFeed_HistoryFilms", "36"), ("HomeFeed_CartoonFilms", "16"),
  ]
  private static let seriesGenres: [(key: String, genres: String)] = [
    ("HomeFeed_ComedySeries", "35"), ("HomeFeed_CrimeSeries", "80"), ("HomeFeed_SciFiSeries", "10765"),
    ("HomeFeed_DramaSeries", "18"), ("HomeFeed_ActionSeries", "10759"), ("HomeFeed_MysterySeries", "9648"),
  ]
  private static let studioShelves: [(id: Int, name: String)] = [
    (41077, "A24"), (3, "Pixar"), (420, "Marvel"), (10342, "Studio Ghibli"), (923, "Legendary"),
    (3172, "Blumhouse"), (521, "DreamWorks"), (6704, "Illumination"), (10163, "Working Title"), (11461, "Bad Robot"),
  ]

  /// Some hundreds of shelves, the best known of each first.
  private static func ideas(now: Date) -> [HomeFeedEntry] {
    let known = "sort_by=vote_count.desc"
    func dated(_ title: String, _ decade: Int) -> String {
      String(format: "HomeFeed_OfDecade".localized, title.localized, "HomeFeed_Decade_\(decade)".localized)
    }
    var out: [HomeFeedEntry] = []
    for genre in filmGenres {
      for decade in decades {
        out.append(list("film-\(genre.key)-\(decade)",
                        "discover/movie?with_genres=\(genre.genres)&\(years(decade, isSeries: false))&\(known)",
                        dated(genre.key, decade)))
      }
    }
    for genre in seriesGenres {
      for decade in decades.suffix(3) {
        out.append(list("tv-\(genre.key)-\(decade)",
                        "discover/tv?with_genres=\(genre.genres)&\(years(decade, isSeries: true))&\(known)",
                        dated(genre.key, decade)))
      }
    }
    // «Miniseries» is a row of its own.
    for word in TitleTagVocabulary.all where !word.keywordIDs.contains(11162) {
      let name = CatalogHub(theme: word).name
      let keywords = word.keywordIDs.map(String.init).joined(separator: "%7C")
      for isSeries in [false, true] {
        out.append(list("theme-\(word.id)-\(isSeries ? "tv" : "film")",
                        "discover/\(isSeries ? "tv" : "movie")?with_keywords=\(keywords)&\(known)",
                        String(format: (isSeries ? "HomeFeed_ThemeSeries" : "HomeFeed_ThemeFilms").localized, name)))
      }
    }
    for code in countries {
      let nation = "HomeFeed_Nation_\(code)".localized
      let films = String(format: "HomeFeed_NationFilms".localized, nation)
      out.append(list("country-\(code)-film", "discover/movie?with_origin_country=\(code)&without_genres=16&\(known)", films))
      out.append(list("country-\(code)-tv",
                      "discover/tv?with_origin_country=\(code)&without_genres=16%7C10763%7C10764%7C10767&\(known)",
                      String(format: "HomeFeed_NationSeries".localized, nation)))
    }
    for studio in studioShelves {
      out.append(list("studio-\(studio.id)", "discover/movie?with_companies=\(studio.id)&\(known)",
                      String(format: "HomeFeed_FromStudio".localized, studio.name)))
    }
    return out
  }

  private static func years(_ decade: Int, isSeries: Bool) -> String {
    let day = isSeries ? "first_air_date" : "primary_release_date"
    return "\(day).gte=\(decade)-01-01&\(day).lte=\(decade + 9)-12-31"
  }
}

/// The same throws all day long: the feed does not change under a viewer who comes back to it,
/// and is another one tomorrow. SplitMix64.
struct DayDice: RandomNumberGenerator {
  private var state: UInt64

  init(day: Int) { state = UInt64(bitPattern: Int64(day)) }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }
}
