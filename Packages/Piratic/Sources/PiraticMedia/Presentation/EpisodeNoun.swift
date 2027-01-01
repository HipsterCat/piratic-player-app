import Foundation
import Synchronization

/// **What one episode of a title is called in Russian**: «серия», and of a TV show «выпуск»
/// (Sasha, 2027-01-01: «Все выпуски… 1 выпуск, 2 выпуск»). English says "episode" of both.
///
/// A screen asks by the title's id (`of`) and hands the answer to the formatters
/// (`EpisodeText`, `EpisodesLeftText`…) or to the catalog's words (`key`).
public enum EpisodeNoun: Hashable, Sendable {
  case episode
  case issue

  public static func of(_ titleID: Int?) -> EpisodeNoun {
    titleID.map { ShowTitles.shared.contains($0) } == true ? .issue : .episode
  }

  /// By what the title is filed under. Кинопаб's type `tvshow` is the genre `tv-show` here;
  /// elsewhere talk shows, reality and news are shows unless a drama, a cartoon or a
  /// documentary is filed there too: those are scripted or documentary series.
  public static func of(genres: [Genre]) -> EpisodeNoun {
    let ids = Set(genres.map(\.id))
    if ids.contains("tv-show") { return .issue }
    guard !ids.isDisjoint(with: ["talk", "reality", "news"]),
          ids.isDisjoint(with: ["animation", "anime", "documentary", "drama"]) else { return .episode }
    return .issue
  }

  /// The string's key in the app's catalog: a show's words stand beside the usual ones under
  /// the same key with «.issue».
  public func key(_ key: String) -> String {
    self == .issue ? key + ".issue" : key
  }

  /// «серия», «выпуск».
  var one: String { self == .issue ? "выпуск" : "серия" }

  /// The adjective before `counted`: «21 новая серия», «3 новые серии», «3 новых выпуска».
  func new(_ count: Int) -> String {
    switch (count % 100, count % 10) {
    case (11...14, _): return "новых"
    case (_, 1): return self == .issue ? "новый" : "новая"
    case (_, 2...4): return self == .issue ? "новых" : "новые"
    default: return "новых"
    }
  }

  /// The Russian word after a number: «21 серия», «3 выпуска», «12 серий».
  func counted(_ count: Int) -> String {
    let isIssue = self == .issue
    switch (count % 100, count % 10) {
    case (11...14, _): return isIssue ? "выпусков" : "серий"
    case (_, 1): return one
    case (_, 2...4): return isIssue ? "выпуска" : "серии"
    default: return isIssue ? "выпусков" : "серий"
    }
  }
}

/// **Which titles are TV shows**, by title id. The payload that says so (`tvshow`) is long gone
/// where an episode is named: the player, a download, a history row, a notification. Payloads
/// leave it here as they are read; kept between launches, as a download is named offline.
public final class ShowTitles: Sendable {
  public static let shared = ShowTitles(defaults: isUnderTest ? nil : .standard)

  private struct State {
    var ids: [Int] = []
    var known: Set<Int> = []
    var saveScheduled = false
  }

  static let storageKey = "ShowTitles.ids"
  private static let capacity = 2000
  private static var isUnderTest: Bool {
    ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
  }

  private let state: Mutex<State>
  /// `UserDefaults` is thread-safe; the annotation is missing off Apple's platforms.
  nonisolated(unsafe) private let defaults: UserDefaults?

  /// Nil keeps to memory.
  public init(defaults: UserDefaults? = nil) {
    self.defaults = defaults
    let ids = defaults?.array(forKey: Self.storageKey) as? [Int] ?? []
    state = Mutex(State(ids: ids, known: Set(ids)))
  }

  public func contains(_ id: Int) -> Bool {
    state.withLock { $0.known.contains(id) }
  }

  public func insert(_ id: Int) {
    let schedulesSave = state.withLock { state in
      guard state.known.insert(id).inserted else { return false }
      state.ids.append(id)
      guard defaults != nil, !state.saveScheduled else { return false }
      state.saveScheduled = true
      return true
    }
    guard schedulesSave else { return }
    Task.detached(priority: .utility) { [self] in
      try? await Task.sleep(for: .seconds(1))
      save()
    }
  }

  func save() {
    let ids = state.withLock { state in
      state.saveScheduled = false
      return Array(state.ids.suffix(Self.capacity))
    }
    defaults?.set(ids, forKey: Self.storageKey)
  }
}
