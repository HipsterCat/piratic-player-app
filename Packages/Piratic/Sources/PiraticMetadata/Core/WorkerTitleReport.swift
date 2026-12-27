//
//  WorkerTitleReport.swift
//  PiraticMetadata
//
//  A title as the worker's own table (D1 `title`, `title_key`, `title_score`) holds it, from
//  `GET /v1/title?kinopub=`: what the admin's title editor reports in «Information».
//

import Foundation

public struct WorkerTitleReport: Sendable, Equatable {
  public struct Rating: Sendable, Equatable {
    public let value: Double
    public let votes: Int?

    public init(value: Double, votes: Int? = nil) {
      self.value = value
      self.votes = votes
    }
  }

  /// The row of our own title table.
  public var titleID: Int?
  /// `movie` / `show`.
  public var kind: String?
  /// kino.pub's own type of the card (`serial`, `documovie`, …).
  public var type: String?
  public var russianName: String?
  public var originalName: String?
  public var year: Int?
  /// Our genre ids (genres.json).
  public var genres: [String]
  public var countries: [String]
  /// Scores by source (`imdb`, `kinopoisk`, …).
  public var ratings: [String: Rating]
  /// Ids the title holds, those a person set, and those found by name alone.
  public var idCount: Int
  public var manualIDCount: Int
  public var doubtfulIDCount: Int

  public init(titleID: Int? = nil, kind: String? = nil, type: String? = nil, russianName: String? = nil,
              originalName: String? = nil, year: Int? = nil, genres: [String] = [], countries: [String] = [],
              ratings: [String: Rating] = [:], idCount: Int = 0, manualIDCount: Int = 0, doubtfulIDCount: Int = 0) {
    self.titleID = titleID
    self.kind = kind
    self.type = type
    self.russianName = russianName
    self.originalName = originalName
    self.year = year
    self.genres = genres
    self.countries = countries
    self.ratings = ratings
    self.idCount = idCount
    self.manualIDCount = manualIDCount
    self.doubtfulIDCount = doubtfulIDCount
  }

  /// One result of the answer. A field of another shape is left out, not a failure.
  init(json: [String: Any]) {
    func text(_ raw: Any?) -> String? {
      (raw as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
    let name = json["title"] as? [String: Any]
    let keys = json["keys"] as? [[String: Any]] ?? []
    var ratings: [String: Rating] = [:]
    for (source, raw) in json["ratings"] as? [String: Any] ?? [:] {
      guard let score = raw as? [String: Any], let value = (score["value"] as? NSNumber)?.doubleValue else { continue }
      ratings[source] = Rating(value: value, votes: (score["votes"] as? NSNumber)?.intValue)
    }
    self.init(titleID: (json["title_id"] as? NSNumber)?.intValue,
              kind: text(json["kind"]), type: text(json["type"]),
              russianName: text(name?["ru"]), originalName: text(name?["original"]),
              year: (json["year"] as? NSNumber)?.intValue,
              genres: json["genres"] as? [String] ?? [], countries: json["countries"] as? [String] ?? [],
              ratings: ratings,
              idCount: keys.count,
              manualIDCount: keys.count { $0["method"] as? String == "manual" },
              doubtfulIDCount: keys.count { key in
                guard key["method"] as? String != "manual" else { return false }
                return ((key["confidence"] as? NSNumber)?.doubleValue ?? 1) < 0.9
              })
  }
}
