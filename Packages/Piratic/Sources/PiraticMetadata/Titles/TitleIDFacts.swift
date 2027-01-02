import Foundation

/// What a site's search told of a page it found (`POST /admin/kinopub/{id}/find`): enough to judge
/// the find without opening it (Sasha 2027-01-02 on «Поиск по названию · VK Видео»: «по какому??? там
/// даже запрос не указан… не говорю уже о картинке и инфе по плейлисту»). Each only where the site
/// gave it.
public struct TitleIDFacts: Sendable, Hashable {
  /// Why it may be the title, or may not, as the worker saw it (src/findfacts.js). A code this
  /// build does not know is left out.
  public enum Reason: String, Sendable, Hashable {
    /// VK's own card of the title leads to the upload.
    case card
    case originalName = "original_name"
    case name
    case year
    case length
    case unreleased
    case beforePremiere = "before_premiere"
    case otherYear = "year_other"
    case unknownYear = "year_unknown"
    case otherLength = "length_other"
    case otherOriginalName = "original_name_other"
    case nameOnly = "name_only"
    case namesake
  }

  /// The text that was searched.
  public var query: String?
  public var name: String?
  public var original: String?
  /// Genre and country, or the site's own few words.
  public var about: String?
  public var year: Int?
  public var picture: URL?
  /// The channel or group an upload belongs to.
  public var owner: String?
  public var videos: Int?
  public var seasons: Int?
  public var duration: TimeInterval?
  /// The playlist's own days.
  public var created: Date?
  public var updated: Date?
  /// The first and the last upload among its videos.
  public var uploaded: ClosedRange<Date>?
  public var supports: [Reason] = []
  public var doubts: [Reason] = []
  /// The title's own year and premiere, which the reasons speak of.
  public var titleYear: Int?
  public var premiere: Date?

  public init() {}

  init?(row: [String: Any], title: [String: Any]) {
    func text(_ key: String) -> String? {
      (row[key] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    func number(_ key: String, in object: [String: Any]) -> Double? {
      (object[key] as? NSNumber)?.doubleValue
    }
    func day(_ key: String, in object: [String: Any]) -> Date? {
      number(key, in: object).map(Date.init(timeIntervalSince1970:))
    }
    query = text("query")
    name = text("name")
    original = text("original").flatMap { $0 == name ? nil : $0 }
    about = text("about")
    year = number("year", in: row).map { Int($0) }
    picture = text("picture").flatMap(URL.init(string:))
    owner = text("owner")
    videos = number("videos", in: row).map { Int($0) }
    seasons = number("seasons", in: row).map { Int($0) }
    duration = number("duration", in: row)
    created = day("created", in: row)
    updated = day("updated", in: row)
    if let days = row["uploaded"] as? [String: Any], let from = day("from", in: days), let to = day("to", in: days), from <= to {
      uploaded = from...to
    }
    let facts = row["facts"] as? [String: Any] ?? [:]
    supports = (facts["for"] as? [String] ?? []).compactMap(Reason.init(rawValue:))
    doubts = (facts["against"] as? [String] ?? []).compactMap(Reason.init(rawValue:))
    guard query != nil || name != nil || picture != nil || !supports.isEmpty || !doubts.isEmpty else { return nil }
    titleYear = number("year", in: title).map { Int($0) }
    premiere = day("premiere", in: title)
  }
}
