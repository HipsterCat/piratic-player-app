import Foundation

/// Reads the voice labels Lampac's sources write where there is no dub to name: Alloha and
/// HDVB put «Не требуется» on a film already in Russian, others «По умолчанию», Lift
/// «Рус. Оригинальный» (seen 2026-12-23 on a Russian series).
public enum LampacVoiceLabel {
  private static let placeholders: Set<String> = [
    "не требуется", "перевод не требуется", "без перевода", "по умолчанию", "default", "неизвестно",
    "unknown", "озвучка", "перевод", "delete",
  ]
  private static let qualityWords: Set<String> = ["p", "k", "hd", "fhd", "uhd", "fullhd", "hevc", "avc", "hdr", "sdr"]
  private static let notNeeded: Set<String> = ["не требуется", "перевод не требуется", "без перевода"]
  private static let originalWords: Set<String> = ["оригинал", "оригинальный", "оригинальная", "ориг", "original"]
  private static let soundWords: Set<String> = ["озвучка", "дорожка", "звук", "язык"]
  private static let languages = ["рус": "ru", "русский": "ru", "русская": "ru", "rus": "ru", "russian": "ru",
                                  "англ": "en", "английский": "en", "английская": "en", "eng": "en", "english": "en"]

  private static func split(_ label: String) -> [String] {
    label.lowercased().split { !$0.isLetter }.map(String.init)
  }

  /// The label says nothing about who voiced it («Не требуется», «По умолчанию», «Озвучка 2»).
  public static func isPlaceholder(_ label: String) -> Bool {
    // «1+1» is a channel: only a label with nothing in it is empty.
    if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
    let words = split(label)
    // «По умолчанию (1080p)», «HD»: the picture's quality names no voice either.
    let voiced = words.filter { !qualityWords.contains($0) }
    return !words.isEmpty && voiced.isEmpty || placeholders.contains(voiced.joined(separator: " "))
  }

  /// The language of the original sound a label stands for: named by it («Рус. Оригинальный»),
  /// or the title's own (`titleOriginal`) where it says no translation is needed. Nil for a dub.
  public static func originalLanguage(_ label: String, titleOriginal: String? = nil) -> String? {
    let words = split(label)
    if notNeeded.contains(words.joined(separator: " ")) { return titleOriginal }
    guard words.contains(where: originalWords.contains),
          words.allSatisfy({ originalWords.contains($0) || soundWords.contains($0) || languages[$0] != nil })
    else { return nil }
    return words.lazy.compactMap { languages[$0] }.first
  }

  /// The language a dub is in: Russian unless its label names another one («Українська»,
  /// «LostFilm (Укр)») or is written in Georgian.
  public static func dubLanguage(_ label: String, fallback: String = "ru") -> String {
    if label.unicodeScalars.contains(where: { (0x10A0...0x10FF).contains($0.value) }) { return "ka" }
    let words = split(label)
    let others: [(id: String, codes: Set<String>, stems: [String])] = [
      ("uk", ["ukr", "ua", "укр"], ["украин", "україн", "ukrain"]),
      ("ka", ["geo", "груз"], ["грузин", "georgia"]),
      ("kk", ["kaz", "каз"], ["казах", "қазақ", "kazakh"]),
      ("en", ["eng", "англ"], ["английск", "english"]),
    ]
    return others.first { other in
      words.contains { word in other.codes.contains(word) || other.stems.contains { word.hasPrefix($0) } }
    }?.id ?? words.lazy.compactMap { languages[$0] }.first ?? fallback
  }

  /// «DUB», «MVO», «DVO», «VO», «AVO» where the label says the kind, by whole words: «Network»
  /// is no two-voice dub.
  public static func kindTag(_ label: String) -> String? {
    for word in split(label) {
      if word == "dub" || word.hasPrefix("дублир") || word == "дубляж" { return "DUB" }
      if word == "mvo" || word.hasPrefix("многоголос") { return "MVO" }
      if word == "dvo" || word.hasPrefix("двухголос") || word.hasPrefix("двуголос") { return "DVO" }
      if word == "avo" || word.hasPrefix("авторск") { return "AVO" }
      if word == "vo" || word.hasPrefix("одноголос") { return "VO" }
    }
    return nil
  }
}
