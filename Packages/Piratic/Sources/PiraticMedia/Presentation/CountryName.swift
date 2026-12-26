import Foundation

/// **A country as people say it.** kino.pub and Kinopoisk send a few names in their
/// catalogue's sort form, noun first so they file under the noun: «Корея Южная»,
/// «Корея Северная», «Гвинея Экваториальная», «Судан Южный». On screen they read
/// «Южная Корея» (Sasha, 2026-12-14). Sorting A–Z keeps the sort form (`Country.sortTitle`).
///
/// A rule, not a list: two words, the second an adjective and the first not, swap. No
/// Russian country is written noun-then-adjective, so a natural name passes untouched —
/// and a name already turned is left as it is.
///
/// TMDB sends only ISO codes; the words come from the system, which has a few official ones:
/// «Южно-Африканская Республика», «Китай континентальный». The short forms below replace
/// them («ЮАР», «Китай»; Sasha, 2026-12-23). The one such list in the app.
public enum CountryName {
  public static func display(_ name: String) -> String {
    if let short = shortByOfficialName[name] { return short }
    let words = name.split(separator: " ", omittingEmptySubsequences: true)
    guard words.count == 2, isAdjective(words[1]), !isAdjective(words[0]) else { return name }
    return "\(words[1]) \(words[0])"
  }

  /// The country in the app's language. kino.pub names countries in Russian only; in
  /// English the name goes through its ISO code to the system's English one, so a line
  /// in English does not end in «США» (Sasha, 2026-12-17, the Apple TV in English).
  /// A name no code matches (СССР, Югославия) stays as kino.pub wrote it.
  public static func localized(_ name: String, language: MediaLanguage = .current) -> String {
    guard language != .ru else { return display(name) }
    guard let code = isoCode(name) else { return display(name) }
    return Self.name(forCode: code, language: language)
  }

  /// The country of an ISO 3166 code, in the short form people say; the code itself when
  /// the system does not know it.
  public static func name(forCode code: String, language: MediaLanguage = .current) -> String {
    shortNames(language)[code] ?? language.locale.localizedString(forRegionCode: code) ?? code
  }

  /// The ISO 3166 code for a country as kino.pub or the system names it, in Russian or
  /// English, display or sort form («Корея Южная»).
  public static func isoCode(_ name: String) -> String? {
    codes[normalized(name)]
  }

  /// 🇷🇺 from RU (regional indicator letters).
  public static func flag(_ code: String) -> String {
    String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap {
      UnicodeScalar(127397 + $0.value)
    }))
  }

  private static func shortNames(_ language: MediaLanguage) -> [String: String] {
    language == .ru ? russianShortNames : englishShortNames
  }

  /// The names people say, as kino.pub's country line has them: «США», not «Соединенные
  /// Штаты Америки» (Sasha, 2026-11-29).
  private static let russianShortNames: [String: String] = [
    "US": "США", "GB": "Великобритания", "AE": "ОАЭ", "KR": "Южная Корея", "KP": "Северная Корея",
    "CZ": "Чехия", "MK": "Северная Македония", "BA": "Босния и Герцеговина", "VA": "Ватикан",
    "HK": "Гонконг", "MO": "Макао", "TW": "Тайвань", "MD": "Молдова",
    "ZA": "ЮАР", "CN": "Китай", "CF": "ЦАР", "CD": "ДР Конго", "CG": "Республика Конго",
    "DO": "Доминикана", "PS": "Палестина", "MM": "Мьянма", "SC": "Сейшелы", "BM": "Бермуды",
  ]
  private static let englishShortNames: [String: String] = [
    "US": "USA", "GB": "UK", "AE": "UAE", "CN": "China", "CD": "DR Congo",
    "CG": "Republic of the Congo", "PS": "Palestine", "MM": "Myanmar",
  ]

  /// The system's official name to the short one, for a name already saved in words.
  private static let shortByOfficialName: [String: String] = {
    var map: [String: String] = [:]
    for language in MediaLanguage.allCases {
      for (code, short) in shortNames(language) {
        guard let official = language.locale.localizedString(forRegionCode: code),
              official != short else { continue }
        map[official] = short
      }
    }
    return map
  }()

  private static func normalized(_ name: String) -> String {
    var text = name.lowercased().replacingOccurrences(of: "ё", with: "е")
    if let paren = text.firstIndex(of: "(") { text = String(text[..<paren]) }
    return text.trimmingCharacters(in: .whitespaces)
  }

  private static let aliases: [String: String] = [
    "китай": "CN", "кнр": "CN", "сша": "US", "великобритания": "GB", "англия": "GB", "оаэ": "AE",
    "южная корея": "KR", "корея южная": "KR", "корея": "KR",
    "северная корея": "KP", "корея северная": "KP",
    "чехия": "CZ", "белоруссия": "BY", "беларусь": "BY", "киргизия": "KG",
    "молдавия": "MD", "молдова": "MD", "македония": "MK", "северная македония": "MK",
    "гонконг": "HK", "макао": "MO", "тайвань": "TW", "иран": "IR", "сирия": "SY",
    "босния и герцеговина": "BA", "босния-герцеговина": "BA", "ватикан": "VA",
    "палестина": "PS", "лаос": "LA", "фрг": "DE", "западная германия": "DE",
    "кот-д'ивуар": "CI", "кот д'ивуар": "CI", "доминикана": "DO",
    "дрк": "CD", "бирма": "MM", "мьянма": "MM",
  ]

  private static let codes: [String: String] = {
    var map: [String: String] = [:]
    for identifier in ["ru", "en"] {
      let locale = Locale(identifier: identifier)
      for region in Locale.Region.isoRegions {
        let code = region.identifier
        guard code.count == 2, code.allSatisfy(\.isLetter),
              let name = locale.localizedString(forRegionCode: code) else { continue }
        let key = normalized(name)
        if map[key] == nil { map[key] = code }
      }
    }
    for language in MediaLanguage.allCases {
      for (code, name) in shortNames(language) { map[normalized(name)] = code }
    }
    for (name, code) in aliases { map[normalized(name)] = code }
    return map
  }()

  private static let adjectiveEndings = ["ая", "яя", "ый", "ий", "ой", "ое", "ее", "ые", "ие"]

  private static func isAdjective(_ word: Substring) -> Bool {
    let lower = word.lowercased()
    return lower.count > 3 && adjectiveEndings.contains { lower.hasSuffix($0) }
  }
}
