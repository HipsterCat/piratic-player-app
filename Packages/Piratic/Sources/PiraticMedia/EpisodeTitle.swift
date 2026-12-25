import Foundation
import Synchronization

/// **Whether an episode's "title" is a name or just its number spelled out.**
///
/// Sources fill the title field when they have no name: kino.pub ships «Эпизод 1», TMDB's
/// Russian locale answers «Эпизод 1» or «Серия 1» for untranslated episodes, others print
/// "Episode 1" or "S01E01". Shown as a name that becomes «Season 1, Episode 1: Эпизод 1».
/// A placeholder is a source with nothing to say — the merge treats it like a blank, so a
/// real name from another source can win, and no surface prints the number twice.
public enum EpisodeTitle {

  /// Words that only ever *number* an episode, in the languages our sources answer in.
  private static let numberingWords: Set<String> = [
    "эпизод", "серия", "серія", "выпуск", "часть", "эп", "episode", "ep", "e", "part", "chapter",
    "no", "serija",
  ]

  /// "Эпизод 1", "Серия №3", "1 серия", "Episode 12", "Ep. 4", "S01E01", "#5", "7" — true.
  /// "Pilot", "Эпизод с Ревеккой", "Part of the Plan" — false: any other word makes it a
  /// name. A bare number counts as a placeholder, which costs the rare episode really
  /// called "1984".
  public static func isPlaceholder(_ title: String) -> Bool {
    let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive,
                                         .widthInsensitive], locale: nil)
    let tokens = folded
      .replacingOccurrences(of: #"s\d+\s*e\d+"#, with: " ", options: .regularExpression)
      .split { !$0.isLetter && !$0.isNumber }
      .map(String.init)
    let words = tokens.filter { !$0.allSatisfy(\.isNumber) }
    return words.allSatisfy { numberingWords.contains(cyrillicSpelling($0)) }
  }

  /// Latin letters that look the same as a Cyrillic one, lowercased.
  private static let cyrillicLookalikes: [Character: Character] = [
    "a": "а", "b": "в", "c": "с", "e": "е", "h": "н", "i": "і", "k": "к", "m": "м", "o": "о",
    "p": "р", "t": "т", "x": "х", "y": "у",
  ]

  /// A Cyrillic word typed with a stray Latin letter, put right: TMDB's Russian names of
  /// «Слово пацана» are «Cерия 1» with a Latin C (Sasha, 2026-12-25: «1: Cерия 1»).
  /// Latin words stay as they are.
  private static func cyrillicSpelling(_ word: String) -> String {
    guard hasCyrillic(word) else { return word }
    return String(word.map { cyrillicLookalikes[$0] ?? $0 })
  }

  /// The name, or nil when there is none — blank, or only a number spelled out.
  public static func meaningful(_ title: String?) -> String? {
    guard let title = title.nonBlank, !isPlaceholder(title) else { return nil }
    return title
  }

  /// KinoPub's bilingual names put Russian first, then the international name.
  public static func localized(_ title: String?, language: MediaLanguage = .current) -> String? {
    guard let title else { return nil }
    guard let separator = title.range(of: " / ") else { return meaningful(title) }
    let russian = meaningful(String(title[..<separator.lowerBound]))
    let original = meaningful(String(title[separator.upperBound...]))
    return MediaTitleText.preferred(localized: russian, original: original, language: language)
  }

  /// The name in the app's language, from whichever source has it, else the other
  /// language — the same ru/en order as everywhere in the app (Sasha 2026-12-02: kino.pub
  /// often names a fresh episode in English only, «Young Blood», while TMDB already has
  /// «Свежая кровь»). With both in the right language kino.pub's comes first in Russian,
  /// TMDB's (the English row) in English.
  public static func preferred(kinopub: String?, metadata: String?,
                               language: MediaLanguage = .current) -> String? {
    let supplied = localized(kinopub, language: language)
    let scheduled = meaningful(metadata)
    let candidates = (language == .en ? [scheduled, supplied] : [supplied, scheduled]).compactMap { $0 }
    return candidates.first { hasCyrillic($0) == (language == .ru) } ?? candidates.first
  }

  /// The first name written in the viewer's language, else the first name at all.
  /// `names` come in source precedence order, placeholders already gone.
  static func inLanguage<Name>(_ names: [Name], text: (Name) -> String,
                               language: MediaLanguage = .current) -> Name? {
    names.first { isWritten(text($0), in: language) } ?? names.first
  }

  /// Whether the name is written in this language's script.
  public static func isWritten(_ text: String, in language: MediaLanguage = .current) -> Bool {
    hasCyrillic(text) == (language == .ru)
  }

  static func hasCyrillic(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
  }
}

/// **Episode names the app has already settled on**, by kino.pub's episode id.
///
/// kino.pub often names a fresh episode in English only; the title page finds the Russian
/// name in TMDB's grid. The page leaves its answer here, so the player, its window title and
/// the next page open with that name instead of asking again (Sasha, 2026-12-23: the page
/// said the Russian name, the player opened with the English one).
///
/// Only names that differ from kino.pub's own are kept, on disk too, so «Continue Watching»
/// opens with them after a relaunch. The file is a cache: losing it costs one lookup.
public final class EpisodeNames: Sendable {
  public static let shared = EpisodeNames(fileURL: defaultFileURL)

  /// One episode's answer: what kino.pub calls it and what the app shows.
  public struct Answer: Sendable {
    let id: Int
    let supplied: String
    let shown: String?

    public init(id: Int, supplied: String, shown: String?) {
      self.id = id
      self.supplied = supplied
      self.shown = shown
    }
  }

  private struct Name: Codable {
    let text: String
    /// A name picked for one interface language says nothing about the other.
    let language: MediaLanguage
    let savedAt: Date
  }

  private struct State {
    var names: [Int: Name] = [:]
    var restored = false
    var saveScheduled = false
    var fileURL: URL?
  }

  private static let capacity = 3000
  private let state: Mutex<State>

  /// Nil keeps to memory.
  public init(fileURL: URL? = nil) {
    state = Mutex(State(fileURL: fileURL))
  }

  /// Unit tests stay off the disk: stand-in episodes must not reach it.
  private static var defaultFileURL: URL? {
    guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }
    return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("episode-names-v1.json")
  }

  /// Fixture runs, before anything is asked: neither read nor write the file.
  public func keepToMemory() {
    state.withLock { $0.fileURL = nil }
  }

  /// Reads the file ahead of the first card.
  public func warm() {
    state.withLock { Self.restore(&$0) }
  }

  public func remember(_ answers: [Answer], language: MediaLanguage = .current) {
    let now = Date()
    let schedulesSave = state.withLock { state in
      Self.restore(&state)
      var changed = false
      for answer in answers {
        let kept = state.names[answer.id]
        if let shown = answer.shown, shown != EpisodeTitle.localized(answer.supplied, language: language) {
          guard kept?.text != shown || kept?.language != language else { continue }
          state.names[answer.id] = Name(text: shown, language: language, savedAt: now)
          changed = true
        } else if kept?.language == language {
          // kino.pub's own name serves now.
          state.names[answer.id] = nil
          changed = true
        }
      }
      guard changed, state.fileURL != nil, !state.saveScheduled else { return false }
      state.saveScheduled = true
      return true
    }
    guard schedulesSave else { return }
    Task.detached(priority: .utility) { [self] in
      try? await Task.sleep(for: .seconds(1))
      save()
    }
  }

  public func name(for episodeID: Int, language: MediaLanguage = .current) -> String? {
    state.withLock { state in
      Self.restore(&state)
      return state.names[episodeID].flatMap { $0.language == language ? $0.text : nil }
    }
  }

  private static func restore(_ state: inout State) {
    guard !state.restored else { return }
    state.restored = true
    guard let url = state.fileURL, let data = try? Data(contentsOf: url),
          let names = try? JSONDecoder().decode([Int: Name].self, from: data) else { return }
    state.names = names
  }

  func save() {
    let (names, url) = state.withLock { state in
      state.saveScheduled = false
      if state.names.count > Self.capacity {
        let newest = state.names.sorted { $0.value.savedAt > $1.value.savedAt }.prefix(Self.capacity)
        state.names = Dictionary(uniqueKeysWithValues: newest.map { ($0.key, $0.value) })
      }
      return (state.names, state.fileURL)
    }
    guard let url, let data = try? JSONEncoder().encode(names) else { return }
    try? data.write(to: url, options: .atomic)
  }
}
