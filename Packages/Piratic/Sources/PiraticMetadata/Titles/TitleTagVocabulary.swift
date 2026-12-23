//
//  TitleTagVocabulary.swift
//  PiraticMetadata
//
//  What a title is about, in the app's words: TMDB keywords as tags with an emoji
//  (Sasha, 2026-12-23: «теги для перехода в категорию»). TMDB writes keywords in English
//  only and mixes them with moods («admiring», «awestruck»), so only the ones below are
//  shown; several keywords that mean one thing are one tag and open one list.
//

import Foundation

public struct TitleTagWord: Sendable, Hashable, Identifiable {
  /// TMDB keyword ids, the main one first.
  public let keywordIDs: [Int]
  public let emoji: String
  public let ru: String
  public let en: String

  public var id: Int { keywordIDs[0] }

  init(_ keywordIDs: [Int], _ emoji: String, ru: String, en: String) {
    self.keywordIDs = keywordIDs
    self.emoji = emoji
    self.ru = ru
    self.en = en
  }

  /// The tag's list (`CatalogTitlesClient.tmdbList`): films or series with any of its
  /// keywords, the popular first. `%7C` is TMDB's «or».
  public func discoverPath(isSeries: Bool) -> String {
    "discover/\(isSeries ? "tv" : "movie")?with_keywords=\(keywordIDs.map(String.init).joined(separator: "%7C"))&sort_by=popularity.desc"
  }
}

public enum TitleTagVocabulary {
  /// The tags of a title, in this table's order (what it is about before where it is set),
  /// each once.
  public static func words(for keywords: [TitleKeyword]) -> [TitleTagWord] {
    let ids = Set(keywords.map(\.id))
    return all.filter { !ids.isDisjoint(with: $0.keywordIDs) }
  }

  public static let all: [TitleTagWord] = [
    .init([10714], "🔪", ru: "Серийный убийца", en: "Serial Killer"),
    .init([9826, 161982, 207046], "🩸", ru: "Убийство", en: "Murder"),
    .init([703, 155790, 15167], "🕵️", ru: "Сыщики", en: "Detectives"),
    .init([12570], "🔍", ru: "Кто убийца?", en: "Whodunit"),
    .init([6149, 268067, 15090], "🚓", ru: "Полиция", en: "Police"),
    .init([189402, 157241, 5340], "🔎", ru: "Расследование", en: "Investigation"),
    .init([1812], "🕴️", ru: "ФБР", en: "FBI"),
    .init([10391, 155538], "🎩", ru: "Мафия", en: "Mafia"),
    .init([3149, 10291], "💼", ru: "Гангстеры", en: "Gangsters"),
    .init([2149, 2231, 18026, 14964], "💊", ru: "Наркотики", en: "Drugs"),
    .init([206594, 217064], "🌵", ru: "Картель", en: "Cartel"),
    .init([10051], "💰", ru: "Ограбление", en: "Heist"),
    .init([10453, 3202], "🃏", ru: "Мошенники", en: "Con Artists"),
    .init([378, 2885, 9890], "⛓️", ru: "Тюрьма", en: "Prison"),
    .init([9777, 10685], "🏃", ru: "Побег", en: "Escape"),
    .init([782], "🎯", ru: "Наёмный убийца", en: "Assassin"),
    .init([470], "🕶️", ru: "Шпионы", en: "Spies"),
    .init([10410, 181635], "🗂️", ru: "Заговор", en: "Conspiracy"),
    .init([417], "💸", ru: "Коррупция", en: "Corruption"),
    .init([1930], "🚪", ru: "Похищение", en: "Kidnapping"),
    .init([156091], "❓", ru: "Исчезновение", en: "Missing Person"),
    .init([9748], "⚔️", ru: "Месть", en: "Revenge"),
    .init([7002], "🥷", ru: "Самосуд", en: "Vigilante"),
    .init([10909, 33519], "⚖️", ru: "Суд и адвокаты", en: "Lawyers & Courts"),
    .init([6259], "🧠", ru: "Психопат", en: "Psychopath"),
    .init([12565, 309029], "🌀", ru: "Психологический триллер", en: "Psychological Thriller"),
    .init([207268], "🌃", ru: "Неонуар", en: "Neo-Noir"),
    .init([9807], "🎞️", ru: "Нуар", en: "Film Noir"),
    .init([818, 246466], "📖", ru: "По книге", en: "Based on a Book"),
    .init([15101], "📚", ru: "По детской книге", en: "Based on a Children's Book"),
    .init([9717], "💥", ru: "По комиксу", en: "Based on a Comic"),
    .init([13141], "🇯🇵", ru: "По манге", en: "Based on Manga"),
    .init([41645], "🎮", ru: "По видеоигре", en: "Based on a Video Game"),
    .init([9672, 328926], "📰", ru: "Реальная история", en: "True Story"),
    .init([288474], "📱", ru: "По вебтуну", en: "Based on a Webtoon"),
    .init([319900, 318933], "📓", ru: "По ранобэ", en: "Based on a Light Novel"),
    .init([9714], "♻️", ru: "Ремейк", en: "Remake"),
    .init([15285], "🌱", ru: "Спин-офф", en: "Spin-Off"),
    .init([11162], "📼", ru: "Мини-сериал", en: "Miniseries"),
    .init([9706], "🗃️", ru: "Антология", en: "Anthology"),
    .init([9715, 155030, 265979], "🦸", ru: "Супергерои", en: "Superheroes"),
    .init([180547], "🅰️", ru: "Киновселенная Marvel", en: "Marvel Cinematic Universe"),
    .init([33637, 251513], "⚡️", ru: "Суперспособности", en: "Superpowers"),
    .init([2095], "😈", ru: "Антигерой", en: "Antihero"),
    .init([163074, 3289], "🦹", ru: "Суперзлодеи", en: "Supervillains"),
    .init([2343, 314893], "🪄", ru: "Магия", en: "Magic"),
    .init([616], "🧙‍♀️", ru: "Ведьмы", en: "Witches"),
    .init([177912], "🧙", ru: "Волшебники", en: "Wizards"),
    .init([12554], "🐉", ru: "Драконы", en: "Dragons"),
    .init([603], "🧝", ru: "Эльфы", en: "Elves"),
    .init([3133], "🧛", ru: "Вампиры", en: "Vampires"),
    .init([12564], "🐺", ru: "Оборотни", en: "Werewolves"),
    .init([12377], "🧟", ru: "Зомби", en: "Zombies"),
    .init([162846], "👻", ru: "Призраки", en: "Ghosts"),
    .init([15001], "👹", ru: "Демоны", en: "Demons"),
    .init([1299], "👾", ru: "Монстры", en: "Monsters"),
    .init([6152, 256183], "🔮", ru: "Сверхъестественное", en: "Supernatural"),
    .init([10541], "🧿", ru: "Проклятие", en: "Curse"),
    .init([177895], "🌑", ru: "Тёмное фэнтези", en: "Dark Fantasy"),
    .init([211227, 375250, 170362], "🏰", ru: "Мир фэнтези", en: "Fantasy World"),
    .init([298549], "🌆", ru: "Городское фэнтези", en: "Urban Fantasy"),
    .init([179101], "🔨", ru: "Скандинавские мифы", en: "Norse Mythology"),
    .init([207695, 196509], "⛩️", ru: "Японская мифология", en: "Japanese Mythology"),
    .init([4379], "⏳", ru: "Путешествия во времени", en: "Time Travel"),
    .init([33465, 336874, 194215, 175629], "🪞", ru: "Параллельные миры", en: "Parallel Worlds"),
    .init([5484], "🔁", ru: "Перерождение", en: "Reincarnation"),
    .init([33721], "👥", ru: "Обмен телами", en: "Body Swap"),
    .init([9951, 4862, 14909], "👽", ru: "Инопланетяне", en: "Aliens"),
    .init([9882, 3801, 161176], "🚀", ru: "Космос", en: "Space"),
    .init([310, 803, 14544], "🤖", ru: "Роботы и ИИ", en: "Robots & AI"),
    .init([10046], "🦾", ru: "Меха", en: "Mecha"),
    .init([12190], "💾", ru: "Киберпанк", en: "Cyberpunk"),
    .init([10028], "⚙️", ru: "Стимпанк", en: "Steampunk"),
    .init([4565], "🏭", ru: "Антиутопия", en: "Dystopia"),
    .init([4458, 10150], "☢️", ru: "Постапокалипсис", en: "Post-Apocalypse"),
    .init([1706], "🧪", ru: "Эксперименты", en: "Experiments"),
    .init([14760, 10125], "👩‍🔬", ru: "Учёные", en: "Scientists"),
    .init([4776], "⏱️", ru: "Наперегонки со временем", en: "Race Against Time"),
    .init([10349], "🏕️", ru: "Выживание", en: "Survival"),
    .init([1956], "🪖", ru: "Вторая мировая", en: "World War II"),
    .init([273967, 14643, 162365, 6092], "🎖️", ru: "Война и армия", en: "War & Military"),
    .init([1739, 1631, 2433], "🕯️", ru: "Холокост", en: "Holocaust"),
    .init([779], "🥋", ru: "Боевые искусства", en: "Martial Arts"),
    .init([1462, 186753, 1908], "🗡️", ru: "Самураи", en: "Samurai"),
    .init([1400, 234213, 1938], "⚔️", ru: "Мечи и поединки", en: "Swords"),
    .init([12988], "🏴‍☠️", ru: "Пираты", en: "Pirates"),
    .init([1454], "💎", ru: "Сокровища", en: "Treasure"),
    .init([13084, 4152, 9920], "👑", ru: "Короли и дворы", en: "Royalty"),
    .init([192772, 15060, 12995, 15126], "🎭", ru: "Историческая драма", en: "Period Drama"),
    .init([207928], "🎩", ru: "XIX век", en: "19th Century"),
    .init([208992], "☮️", ru: "1960-е", en: "1960s"),
    .init([1228], "🪩", ru: "1970-е", en: "1970s"),
    .init([208289], "📟", ru: "1980-е", en: "1980s"),
    .init([210608], "💿", ru: "1990-е", en: "1990s"),
    .init([10683], "🌱", ru: "Взросление", en: "Coming of Age"),
    .init([6270, 190116, 235790, 33910], "🎒", ru: "Школа", en: "High School"),
    .init([193400, 296608], "🛹", ru: "Подростки", en: "Teens"),
    .init([6733], "😣", ru: "Травля", en: "Bullying"),
    .init([6054, 9713, 3230, 155939], "🤝", ru: "Дружба", en: "Friendship"),
    .init([18035, 10235, 205734], "👨‍👩‍👧", ru: "Семья", en: "Family"),
    .init([10041], "🏚️", ru: "Неблагополучная семья", en: "Dysfunctional Family"),
    .init([9840, 9673, 304976], "❤️", ru: "Любовь", en: "Romance"),
    .init([9799], "💘", ru: "Ромком", en: "Romcom"),
    .init([128], "💔", ru: "Любовный треугольник", en: "Love Triangle"),
    .init([157303], "🌸", ru: "Первая любовь", en: "First Love"),
    .init([3691], "🥀", ru: "Запретная любовь", en: "Forbidden Love"),
    .init([6038], "💍", ru: "Брак", en: "Marriage"),
    .init([158718, 258533, 264386], "🏳️‍🌈", ru: "ЛГБТ", en: "LGBTQ+"),
    .init([11322], "👩", ru: "Главная героиня", en: "Female Lead"),
    .init([193171], "🛋️", ru: "Ситком", en: "Sitcom"),
    .init([10123], "🖤", ru: "Чёрная комедия", en: "Dark Comedy"),
    .init([8201, 11514], "🗞️", ru: "Сатира", en: "Satire"),
    .init([9755], "🤡", ru: "Пародия", en: "Parody"),
    .init([9253], "🍌", ru: "Эксцентрика", en: "Slapstick"),
    .init([11800], "📹", ru: "Мокьюментари", en: "Mockumentary"),
    .init([210605, 1438], "🗄️", ru: "Офис", en: "Workplace"),
    .init([9914], "☕️", ru: "Повседневность", en: "Slice of Life"),
    .init([161919], "🔞", ru: "Мультфильм для взрослых", en: "Adult Animation"),
    .init([207826], "💢", ru: "Сёнэн", en: "Shounen"),
    .init([206437], "🎀", ru: "Сёдзё", en: "Shoujo"),
    .init([195668], "🚬", ru: "Сэйнэн", en: "Seinen"),
    .init([278823], "🧊", ru: "3D-анимация", en: "3D Animation"),
    .init([389622], "💡", ru: "Pixar", en: "Pixar"),
    .init([207317, 1991, 1441], "🎄", ru: "Рождество", en: "Christmas"),
    .init([613], "🎆", ru: "Новый год", en: "New Year"),
    .init([3335], "🎃", ru: "Хеллоуин", en: "Halloween"),
    .init([10292], "🩸", ru: "Жестокость и кровь", en: "Gore"),
    .init([295907], "😱", ru: "Психологический хоррор", en: "Psychological Horror"),
    .init([283085], "🧟", ru: "Боди-хоррор", en: "Body Horror"),
    .init([11612, 208788, 13005], "🏥", ru: "Врачи и больница", en: "Hospital"),
    .init([10163, 6564], "🎗️", ru: "Смертельная болезнь", en: "Terminal Illness"),
    .init([697, 34079], "🕊️", ru: "Утрата", en: "Loss"),
    .init([6075], "🏆", ru: "Спорт", en: "Sports"),
    .init([209476], "🥊", ru: "Бокс", en: "Boxing"),
    .init([13042], "⚽️", ru: "Футбол", en: "Football"),
    .init([4344], "🎼", ru: "Мюзикл", en: "Musical"),
    .init([4048, 283297], "🎸", ru: "Музыка и музыканты", en: "Music"),
    .init([225273], "🎤", ru: "K-pop", en: "K-Pop"),
    .init([5565], "👤", ru: "Биография", en: "Biography"),
    .init([6078], "🏛️", ru: "Политика", en: "Politics"),
    .init([11001], "🛐", ru: "Религия", en: "Religion"),
    .init([490], "💭", ru: "Философия", en: "Philosophy"),
    .init([242, 168346], "🗽", ru: "Нью-Йорк", en: "New York City"),
    .init([12670], "🌴", ru: "Лос-Анджелес", en: "Los Angeles"),
    .init([416], "🏖️", ru: "Майами", en: "Miami"),
    .init([212], "🎡", ru: "Лондон", en: "London"),
    .init([90], "🗼", ru: "Париж", en: "Paris"),
    .init([290327, 261681], "🇰🇷", ru: "Южная Корея", en: "South Korea"),
    .init([233], "🗾", ru: "Япония", en: "Japan"),
    .init([1556], "🤠", ru: "Техас", en: "Texas"),
    .init([387], "🌉", ru: "Калифорния", en: "California"),
    .init([1415], "🏘️", ru: "Маленький город", en: "Small Town"),
    .init([2041], "🏝️", ru: "Остров", en: "Island"),
    .init([270, 658], "🌊", ru: "Океан", en: "Ocean"),
    .init([18034], "🏜️", ru: "Пустыня", en: "Desert"),
    .init([5774, 18330], "🌲", ru: "Природа", en: "Nature"),
    .init([612], "🛎️", ru: "Отель", en: "Hotel"),
    .init([13008], "🚂", ru: "Поезд", en: "Train"),
    .init([18165], "🐾", ru: "Животные", en: "Animals"),
    .init([15162], "🐶", ru: "Собаки", en: "Dogs"),
    .init([2673], "🐴", ru: "Лошади", en: "Horses"),
    .init([12396], "🎬", ru: "Голливуд", en: "Hollywood"),
    .init([9935, 189092], "🧳", ru: "Путешествие", en: "Journey"),
    .init([168713], "🐎", ru: "Неовестерн", en: "Neo-Western"),
    .init([801], "💵", ru: "Охотник за головами", en: "Bounty Hunter"),
    .init([7464], "🍺", ru: "Алкоголизм", en: "Alcoholism"),
    .init([11469], "🧩", ru: "Потеря памяти", en: "Memory Loss"),
    .init([156761, 851, 9181], "🎭", ru: "Двойная личность", en: "Split Personality"),
    .init([1566, 186789], "💤", ru: "Сны", en: "Dreams")  ]
}
