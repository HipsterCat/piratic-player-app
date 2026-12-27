//
//  PreviewSample.swift
//  PiraticUI
//
//  The one set of sample data every preview reads: the same invented titles, with their
//  covers, scores, episodes and reviews, on a single card and on a whole page.
//
//  The titles are invented on purpose: a real name in sample data once reached real pages.
//

#if DEBUG
import Foundation
import PiraticMedia
import PiraticMetadata

/// One invented title; every card of it is made from here.
struct PreviewTitle: Identifiable, Sendable {
  let id: Int
  let name: String
  let originalName: String
  let hue: Double
  let year: Int
  var yearEnd: Int?
  /// Nil: a film.
  var seasons: Int?
  var minutes = 110
  let genres: [Genre]
  let country: String
  var scores = MediaScores()
  var overview = ""

  var isSeries: Bool { seasons != nil }
  var poster: URL { PreviewArt.poster(name, hue: hue) }
  var wide: URL { PreviewArt.wide(name, hue: hue) }

  /// Its poster card, as a shelf or a grid has it.
  func card(progress: Double? = nil, badge: String? = nil, isWatched: Bool = false,
            isFollowing: Bool = false) -> MediaCard {
    MediaCard(id: id, posterURL: poster.absoluteString, title: name, subtitle: originalName,
              scores: scores, progress: progress, badge: badge,
              backdropURL: wide.absoluteString, hasSpecifiedWideArtwork: true, overview: overview,
              seasonCount: seasons, isWatched: isWatched, isSeries: isSeries,
              viewerState: ViewerState(isFollowing: isSeries ? isFollowing : nil),
              is4K: true, isHDR: true, year: year, yearEnd: yearEnd,
              durationSeconds: isSeries ? nil : minutes * 60, genres: genres, country: country)
  }

  /// Its wide card with a place to go on from, as Continue Watching has it.
  func continueCard(progress: Double, label: String? = nil) -> MediaCard {
    MediaCard(id: id, posterURL: poster.absoluteString, title: name, scores: scores,
              progress: progress, landscapeImageURL: wide.absoluteString, overlayLabel: label,
              isSeries: isSeries, durationSeconds: minutes * 60, genres: genres,
              primaryAction: .play)
  }
}

enum PreviewSample {
  // MARK: Titles

  static let film = PreviewTitle(
    id: 900_001, name: "Последний маяк", originalName: "The Last Lighthouse", hue: 0.58,
    year: 2026, minutes: 128, genres: [drama, thriller], country: "Норвегия",
    scores: MediaScores(imdb: 8.1, imdbVotes: 486_000, kinopoisk: 8.3, kinopoiskVotes: 92_000),
    overview: "Смотритель маяка принимает сигнал с корабля, который затонул сорок лет назад. "
      + "Чтобы ответить, ему придётся выйти в море в самый сильный шторм зимы.")

  static let series = PreviewTitle(
    id: 900_002, name: "Тихая орбита", originalName: "Silent Orbit", hue: 0.75,
    year: 2024, seasons: 2, minutes: 48, genres: [sciFi, drama], country: "США",
    scores: MediaScores(imdb: 7.8, imdbVotes: 104_000, kinopoisk: 7.5, kinopoiskVotes: 31_000),
    overview: "Экипаж станции теряет связь с Землёй и узнаёт, что молчание было запланировано.")

  /// A name that never fits: what truncates, wraps or runs shows here.
  static let longName = PreviewTitle(
    id: 900_003, name: "Невероятные приключения картографа и её говорящего компаса",
    originalName: "The Incredible Adventures of a Cartographer and Her Talking Compass", hue: 0.1,
    year: 2025, minutes: 96, genres: [comedy], country: "Франция",
    scores: MediaScores(imdb: 6.4, imdbVotes: 1_200, kinopoisk: 6.2, kinopoiskVotes: 800))

  /// Nobody has rated it and it has no picture: the empty side of every component.
  static let bare = PreviewTitle(
    id: 900_004, name: "Без обложки", originalName: "No Cover", hue: 0,
    year: 2027, genres: [], country: "")

  static let titles: [PreviewTitle] = [
    film, series, longName,
    PreviewTitle(id: 900_005, name: "Соль", originalName: "Salt Road", hue: 0.03, year: 2023,
                 minutes: 101, genres: [thriller], country: "Испания",
                 scores: MediaScores(imdb: 5.2, imdbVotes: 9_400, kinopoisk: 5.0, kinopoiskVotes: 3_100)),
    PreviewTitle(id: 900_006, name: "Дом у реки", originalName: "River House", hue: 0.36, year: 2019,
                 yearEnd: 2024, seasons: 5, minutes: 42, genres: [drama], country: "Великобритания",
                 scores: MediaScores(imdb: 9.1, imdbVotes: 812_000, kinopoisk: 8.9, kinopoiskVotes: 240_000)),
    PreviewTitle(id: 900_007, name: "Ночная смена", originalName: "Night Shift", hue: 0.66, year: 2026,
                 seasons: 1, minutes: 30, genres: [comedy], country: "США",
                 scores: MediaScores(imdb: 7.4, imdbVotes: 22_000)),
    PreviewTitle(id: 900_008, name: "Песок и стекло", originalName: "Sand and Glass", hue: 0.13, year: 2022,
                 minutes: 143, genres: [sciFi], country: "Канада",
                 scores: MediaScores(imdb: 7.0, imdbVotes: 51_000, kinopoisk: 6.8, kinopoiskVotes: 12_000)),
    PreviewTitle(id: 900_009, name: "Зимний экспресс", originalName: "Winter Express", hue: 0.52, year: 2021,
                 minutes: 88, genres: [thriller, drama], country: "Япония",
                 scores: MediaScores(kinopoisk: 7.1, kinopoiskVotes: 5_600))
  ]

  private static let drama = genre("drama", en: "Drama", ru: "Драма")
  private static let thriller = genre("thriller", en: "Thriller", ru: "Триллер")
  private static let comedy = genre("comedy", en: "Comedy", ru: "Комедия")
  private static let sciFi = genre("sci-fi", en: "Science Fiction", ru: "Фантастика")

  private static func genre(_ id: String, en: String, ru: String) -> Genre {
    Genre(id: id, domain: .video, name: LocalizedName(en: en, ru: ru))
  }

  // MARK: Cards

  static var posters: [MediaCard] { titles.map { $0.card() } }

  static var continueWatching: [MediaCard] {
    [series.continueCard(progress: 0.62, label: "S2, E5"),
     film.continueCard(progress: 0.2),
     longName.continueCard(progress: 0.85)]
  }

  /// No picture anywhere: the plate.
  static var bareCard: MediaCard {
    MediaCard(id: bare.id, posterURL: "", title: bare.name, year: bare.year)
  }

  /// The second season of `series`: watched, half-way, still ahead.
  static let episodes: [MediaCard] = {
    let names = ["Пробуждение", "Сигнал", "Тёмная сторона", "Очень длинное название серии, которое не помещается в строку", "Возвращение"]
    return names.enumerated().map { index, name in
      let number = index + 1
      let still = PreviewArt.wide(series.name, hue: series.hue + Double(number) * 0.04, scene: number).absoluteString
      return MediaCard(id: 910_000 + number, posterURL: still, title: "\(number). \(name)",
                       progress: number == 3 ? 0.45 : nil, landscapeImageURL: still,
                       overlayLabel: "\(number + 7) ноября 2026", itemID: series.id, video: number,
                       season: 2, isWatched: number < 3, isSeries: true,
                       durationSeconds: series.minutes * 60, primaryAction: .play)
    }
  }()

  // MARK: Page data

  static let badges = MediaCapabilityBadges(is4K: true, isHDR: true, is3D: true, ageRating: "16+",
                                            hasClosedCaptions: true, languages: ["RU", "EN"],
                                            audioChannelHint: "DD")

  static let viewers = ScoreSummary(
    kind: .viewers, title: "Зрители", subtitle: "2 224 оценки", score: 77,
    rows: [
      .init(id: "kp", marks: [.kinopoisk], name: "Кинопоиск", value: "7.5", scale: "/ 10", detail: "1 024", share: 1),
      .init(id: "imdb", marks: [.imdb], name: "IMDb", value: "8.3", scale: "/ 10", detail: "640", share: 0.6),
      .init(id: "tmdb", marks: [.tmdb], name: "TMDB", value: "74%", detail: "846", share: 0.8),
      .init(id: "trakt", marks: [.trakt], name: "Trakt", value: "70%", detail: "300", share: 0.3),
      .init(id: "pop", marks: [.rottenTomatoesAudienceUpright], name: "Popcornmeter", value: "78%"),
      .init(id: "more", marks: [.letterboxd, .myShows, .douban, .kinopub], name: nil, value: "7.4", scale: "/ 10", share: 0.1)
    ])

  static let critics = ScoreSummary(
    kind: .critics, title: "Критики", subtitle: "98 рецензий и отзывов", score: 45,
    rows: [
      .init(id: "rt", marks: [.rottenTomatoesFresh], name: "Rotten Tomatoes", value: "75%"),
      .init(id: "mc", marks: [.metacriticFavorable], name: "Metacritic", value: "83", scale: "/ 100")
    ],
    tones: [
      .init(mood: .positive, title: "Положительные", count: "467", percent: "63%", share: 1),
      .init(mood: .neutral, title: "Нейтральные", count: "156", percent: "25%", share: 0.4),
      .init(mood: .negative, title: "Отрицательные", count: "45", percent: "14%", share: 0.2)
    ])

  /// False where the asset catalogue is copied but not compiled (`swift test` under Xcode 26).
  private static let hasCompiledAssets = Bundle.module.url(forResource: "Assets", withExtension: "car") != nil

  /// How a review was meant puts one of our own symbols into its heading. A symbol missing
  /// from inside a text makes AppKit ask the system for a file icon instead, and a fresh CI
  /// Mac answered after 3 to 8 minutes. Without the symbols the review goes without its mood.
  private static func mood(_ sentiment: String) -> String? { hasCompiledAssets ? sentiment : nil }

  static let reviews: [Review] = [
    Review(author: "Анна", title: "Держит до последней минуты",
           body: "Редкий случай, когда тишина в кадре говорит больше диалогов. Второй сезон собраннее первого, "
             + "и каждая серия заканчивается там, где хочется сразу включить следующую.",
           sentiment: mood("POSITIVE"), date: "2026-11-16T21:51:09", helpfulVotes: 124, unhelpfulVotes: 8),
    Review(author: "Пётр", title: "", body: "Нормально.", sentiment: mood("NEUTRAL"),
           date: "2026-11-12T10:00:00", helpfulVotes: 3),
    Review(author: "Orbiter", title: "Lost in space",
           body: "Beautiful to look at, but the plot forgets its own rules by the fourth episode.",
           sentiment: mood("NEGATIVE"), date: "2026-10-02T08:30:00", source: .trakt, language: "en",
           replyCount: 5, authorRating: 4)
  ]

  /// The title page's buttons for a series stopped half-way.
  static var actions: [MediaActionAppearance] {
    MediaActionCatalog.row(for: MediaActionContext(
      playback: .resume(progress: 0.45, season: 2, episode: 3, durationSeconds: series.minutes * 60),
      kind: .fiction, isSeries: true, isBookmarked: true, isFollowing: true,
      showsMarkWatched: true, showsTrailer: true, download: .idle, showsMore: true))
  }

  static var hero: HomeHero {
    HomeHero(features: [film, series, longName].map { HomeHeroFeature(card: $0.card(), backdrop: $0.wide) },
             labels: .init(play: "Смотреть", details: "Подробнее", bookmark: "Закладки", next: "Дальше"))
  }

  static var homeRows: [MediaRow] {
    [MediaRow(id: "continue", title: "Продолжить просмотр", count: "3", cards: continueWatching, destination: "continue"),
     MediaRow(id: "hot", title: "Горячие фильмы", cards: posters, destination: "hot"),
     MediaRow(id: "fresh", title: "Новинки", cards: posters.reversed())]
  }
}
#endif
