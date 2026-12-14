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

  private static let adjectiveEndings = ["ая", "яя", "ый", "ий", "ой", "ое", "ее", "ые", "ие"]

  private static func isAdjective(_ word: Substring) -> Bool {
    let lower = word.lowercased()
    return lower.count > 3 && adjectiveEndings.contains { lower.hasSuffix($0) }
  }
}
