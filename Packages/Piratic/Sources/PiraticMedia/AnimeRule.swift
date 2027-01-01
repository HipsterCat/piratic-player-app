//
//  AnimeRule.swift
//  PiraticMedia
//
//  What counts as anime, for «Скрыть аниме».
//

import Foundation

/// **The one rule.** The genre where the source has it (kino.pub, our own cards); TMDB has only
/// Animation, so there it is animation made in Asian languages. The worker's copy is
/// `isAnimeDocument` (piratic-watch src/animeart.js): change both.
public enum AnimeRule {
  public static let genreID = "anime"

  static let languages: Set<String> = ["ja", "zh", "cn", "ko"]
  static let countries: Set<String> = ["JP", "CN", "KR", "TW", "HK"]

  /// `countries` (ISO 3166) decide only where the language is not known, and only when all of
  /// them are Asian: many a Western cartoon is drawn in Korea.
  public static func isAnime(genreIDs: Set<String>, originalLanguage: String? = nil,
                             countries: [String] = []) -> Bool {
    if genreIDs.contains(genreID) { return true }
    guard genreIDs.contains("animation") else { return false }
    if let originalLanguage { return languages.contains(originalLanguage.lowercased()) }
    return !countries.isEmpty && countries.allSatisfy { Self.countries.contains($0.uppercased()) }
  }
}
