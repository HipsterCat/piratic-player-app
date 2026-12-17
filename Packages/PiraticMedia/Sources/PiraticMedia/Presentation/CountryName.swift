import Foundation

/// **A country as people say it.** kino.pub and Kinopoisk send a few names in their
/// catalogue's sort form, noun first so they file under the noun: «Корея Южная»,
/// «Корея Северная», «Гвинея Экваториальная», «Судан Южный». On screen they read
/// «Южная Корея» (Sasha, 2026-12-14). Sorting A–Z keeps the sort form (`Country.sortTitle`).
///
/// A rule, not a list: two words, the second an adjective and the first not, swap. No
/// Russian country is written noun-then-adjective, so a natural name passes untouched —
/// and a name already turned is left as it is.
public enum CountryName {
  public static func display(_ name: String) -> String {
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
    if let short = englishShortNames[code] { return short }
    return language.locale.localizedString(forRegionCode: code) ?? display(name)
  }

  /// The ISO 3166 code for a country as kino.pub or the system names it, in Russian or
  /// English, display or sort form («Корея Южная»).
  public static func isoCode(_ name: String) -> String? {
    codes[normalized(name)]
  }

  /// The short forms people say, as kino.pub does in Russian («США», «ОАЭ»).
  private static let englishShortNames = ["US": "USA", "GB": "UK", "AE": "UAE"]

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
    for (name, code) in aliases { map[normalized(name)] = code }
    return map
  }()

  private static let adjectiveEndings = ["ая", "яя", "ый", "ий", "ой", "ое", "ее", "ые", "ие"]

  private static func isAdjective(_ word: Substring) -> Bool {
    let lower = word.lowercased()
    return lower.count > 3 && adjectiveEndings.contains { lower.hasSuffix($0) }
  }
}
