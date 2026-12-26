//
//  CatalogPopularity.swift
//  KinoPubBackend
//
//  Orders kino.pub has no endpoint for, measured once and written down (2026-09-26):
//  countries as kino.pub's own web filter lists them, genres by how many titles each
//  holds within its set (`/v1/items?type=…&genre=…` total_items). Code, not a bundled
//  JSON — a resource that failed to load quietly fell back to A–Z.
//

import Foundation

public enum CountryPopularity {
  public static let order: [String] = [
    "США",
    "Россия",
    "СССР",
    "Великобритания",
    "Япония",
    "Германия",
    "Китай",
    "Франция",
    "Испания",
    "Австралия",
    "Нидерланды",
    "Норвегия",
    "Польша",
    "Канада",
    "Новая Зеландия",
    "Австрия",
    "Гонконг",
    "Мексика",
    "Италия",
    "Ирландия",
    "Дания",
    "Швеция",
    "Украина",
    "Израиль",
    "Люксембург",
    "Швейцария",
    "Бельгия",
    "ЮАР",
    "Сингапур",
    "Турция",
    "Словения",
    "Венгрия",
    "Румыния",
    "Южная Корея",
    "Хорватия",
    "Таиланд",
    "Финляндия",
    "Индия",
    "Иран",
    "Исландия",
    "Аргентина",
    "Болгария",
    "Куба",
    "Латвия",
    "Литва",
    "Эстония",
    "Беларусь",
    "Малайзия",
    "Индонезия",
    "Бразилия",
    "Сербия",
    "Черногория",
    "Македония",
    "Чехословакия",
    "Армения",
    "Грузия",
    "Филиппины",
    "Чили",
    "Тунис",
    "Уругвай",
    "Югославия",
    "Чехия",
    "ОАЭ",
    "Казахстан",
    "Греция",
    "Вьетнам",
    "Венесуэла",
    "Тайвань",
    "Афганистан",
    "Багамы",
    "Ботсвана",
    "Египет",
    "Молдова",
    "Перу",
    "Саудовская Аравия",
    "Словакия",
    "Мадагаскар",
    "Боливия",
    "Азербайджан",
    "Северная Корея",
    "Босния-Герцеговина",
    "Албания",
    "Буркина-Фасо",
    "Пакистан",
    "Португалия",
    "Марокко",
    "Кипр",
    "Гана",
    "Алжир",
    "Мальта",
    "Шотландия",
    "Ливия",
    "Ливан",
    "Кувейт",
    "Мавритания",
    "Панама",
    "Коста-Рика",
    "Колумбия",
    "Монголия",
    "Непал",
    "Узбекистан",
    "Нигерия",
  ]

  private static let rank: [String: Int] = Dictionary(order.enumerated().map { ($1, $0) },
                                                      uniquingKeysWith: { first, _ in first })

  /// kino.pub's order; countries it does not list follow, A–Z.
  public static func sorted(_ countries: [Country]) -> [Country] {
    countries.sorted { a, b in
      switch (rank[a.title], rank[b.title]) {
      case let (x?, y?): return x < y
      case (_?, nil): return true
      case (nil, _?): return false
      default: return a.sortTitle.localizedStandardCompare(b.sortTitle) == .orderedAscending
      }
    }
  }
}

public enum GenrePopularity {
  /// Genre ids per set, most titles first.
  public static let order: [GenreKind: [Int]] = [
    .movie: [9, 1, 7, 10, 2, 17, 8, 5, 23, 13, 4, 6, 12, 128, 18, 25, 3, 19, 15, 26, 20, 14, 101, 21, 24, 27, 107, 105, 11, 116],
    .docu: [51, 133, 78, 73, 58, 83, 70, 77, 71, 63, 56, 82, 54, 57, 55, 52, 68, 59, 60, 61, 85, 66, 53, 93, 87, 64, 72, 79, 65, 74, 69, 81, 62, 122, 90, 88, 84, 80, 98, 104, 86, 91, 75, 76, 92, 67],
    .tvshow: [110, 114, 111, 112, 113, 123, 124],
    .music: [47, 44, 30, 50, 36, 39, 120, 45, 34, 40, 31, 119, 118, 99, 37, 32, 48, 100, 121, 49, 33, 43, 38, 103, 46, 109, 102, 42, 41, 35, 117],
  ]

  private static let rank: [Int: Int] = Dictionary(order.values.flatMap { $0.enumerated().map { ($1, $0) } },
                                                   uniquingKeysWith: { first, _ in first })

  /// Largest first within a set; unknown genres last, A–Z.
  public static func sorted(_ genres: [MediaGenre]) -> [MediaGenre] {
    genres.sorted { a, b in
      switch (rank[a.id], rank[b.id]) {
      case let (x?, y?): return x < y
      case (_?, nil): return true
      case (nil, _?): return false
      default: return a.title.localizedStandardCompare(b.title) == .orderedAscending
      }
    }
  }
}

/// The genre menu's order: kindred genres side by side, not one alphabet (Sasha,
/// 2026-12-26: «аномалии и катастрофы, автомобили авиация флот… по популярности еще в
/// рамках легкого алфавитного порядка»).
public enum GenreFamilies {
  /// Families of kino.pub genre ids, roughly the largest first (`GenrePopularity`). A
  /// family's first genre leads it; the rest follow by name.
  public static let order: [GenreKind: [[Int]]] = [
    .movie: [
      [9, 10, 107],         // Драмы: мелодрамы, дорамы
      [1, 101],             // Комедии: стендап
      [7, 13, 17, 105],     // Триллеры: детективы, криминал, нуар
      [2, 8, 15, 14],       // Боевики: приключения, военные, вестерны
      [4, 5, 11, 12],       // Фантастика: фэнтези, мистика, ужасы
      [6, 23, 25],          // Семейные: мультфильмы, аниме
      [24, 3, 18],          // Документальные: биографии, исторические
      [19, 27, 116],        // Музыкальные: спектакли, водевили
      [20], [26], [21], [128],
    ],
    .docu: [
      [51, 78, 56, 59],     // История: биографии, война, политика
      [73, 58, 85, 72, 54, 122], // Природа: животные, океан, экология, путешествия, выживание
      [83, 57, 67, 65, 69], // Люди: знаменитости, отношения, психология, религия
      [63, 77],             // Криминал: расследования
      [82, 68, 70, 84, 86, 104], // Кино: искусство, музыка, литература, фото, мода
      [55, 88, 76, 61, 98], // Наука: открытия, обучение, медицина, физиология
      [60, 81],             // Космос: вселенная
      [62, 66, 80, 75],     // Аномалии: катастрофы, пришельцы, лженаука
      [53, 87, 90, 91, 93, 79], // Техника: автомобили, авиация, флот, айти, строительство
      [64, 92],             // Бизнес: золото
      [71, 74],             // Спорт: хобби
      [52], [133],
    ],
    .tvshow: [[110, 113, 124], [114, 123], [111, 112]],
    .music: [
      [47, 30, 50, 119, 120, 38], // Рок
      [44, 117, 34, 48],    // Поп
      [36, 99, 100, 121, 103, 102, 42], // Электронная
      [37, 45, 46],         // Хип-хоп
      [40, 31, 35],         // Джаз
      [32, 39, 43, 109],    // Классика
      [118, 33, 41, 49],    // Фолк
    ],
  ]

  /// `items` of one set in the menu's order; what the table does not know goes last, A–Z.
  public static func sorted<Item>(_ items: [Item], kind: GenreKind,
                                  id: (Item) -> Int?, title: (Item) -> String) -> [Item] {
    let families = order[kind] ?? []
    func isBefore(_ a: Place, _ b: Place) -> Bool {
      if a.family != b.family { return a.family < b.family }
      if a.isLead != b.isLead { return a.isLead }
      return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
    }
    let placed = items.map { item in
      let genreID = id(item)
      let family = genreID.flatMap { known in families.firstIndex { $0.contains(known) } }
      return (item: item, place: Place(family: family ?? families.count,
                                       isLead: family.map { families[$0].first == genreID } ?? false,
                                       title: title(item)))
    }
    return placed.sorted { isBefore($0.place, $1.place) }.map { $0.item }
  }

  private struct Place {
    let family: Int
    let isLead: Bool
    let title: String
  }
}
