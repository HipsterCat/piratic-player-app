//
//  CatalogHub.swift
//  Piratic
//
//  What a studio's, a TV network's, a genre's, a theme's or a country's own page is about,
//  and the TMDB lists it is made of (Sasha, 2026-12-23).
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata

struct CatalogHub: Hashable, Sendable {
  enum Kind: String, Codable, Sendable {
    case company, network, genre, theme, country
  }

  let kind: Kind
  /// TMDB's id of a company or a network, our genre id (genres.json), the main keyword id of
  /// a theme (`TitleTagWord.id`), a country's ISO 3166 code.
  let key: String
  let name: String
  /// TMDB's company id of a network that is a studio too: its page has both lists.
  var studioKey: String?
  var emoji: String?
  var logoURL: URL?

  static func == (a: CatalogHub, b: CatalogHub) -> Bool {
    a.kind == b.kind && a.key == b.key && a.studioKey == b.studioKey
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(kind)
    hasher.combine(key)
    hasher.combine(studioKey)
  }

  // MARK: Making one

  init(kind: Kind, key: String, name: String, studioKey: String? = nil, emoji: String? = nil, logoURL: URL? = nil) {
    self.kind = kind
    self.key = key
    self.studioKey = studioKey
    self.name = name
    self.emoji = emoji
    self.logoURL = logoURL
  }

  /// Nil for a company TMDB gave no id for: there is no list to open.
  init?(company: ProductionCompany, isNetwork: Bool) {
    if let id = company.tmdbID {
      self.init(kind: isNetwork ? .network : .company, key: String(id), name: company.name,
                studioKey: company.studioID.map(String.init), logoURL: company.logoURL)
    } else if let id = company.studioID {
      self.init(kind: .company, key: String(id), name: company.name, logoURL: company.logoURL)
    } else {
      return nil
    }
  }

  /// Nil for a genre TMDB files nothing under: there is no list to open.
  init?(genre: Genre) {
    guard [false, true].contains(where: { Self.genreQuery(genre.id, isSeries: $0) != nil }) else { return nil }
    self.init(kind: .genre, key: genre.id, 
              name: genre.name.value(languageCode: AppLanguage.lookupLocale.language.languageCode?.identifier),
              emoji: GenreEmoji.of(genre.id))
  }

  /// A genre's or a country's tag of a title page; nil for the rest («Сериал»).
  init?(tag value: InfoValue) {
    if value.id.hasPrefix("country-") {
      guard let code = CountryName.isoCode(value.title) else { return nil }
      self.init(countryCode: code, name: value.title, emoji: WhereToWatchPreferences.flag(code))
    } else if let genre = Self.genre(of: value) {
      self.init(genre: genre)
    } else {
      return nil
    }
  }

  static func genre(of value: InfoValue) -> Genre? {
    guard value.id.hasPrefix("genre-") else { return nil }
    return GenreVocabulary.named(value.title, domain: .video)
  }

  init(theme word: TitleTagWord) {
    let isRussian = AppLanguage.lookupLocale.language.languageCode?.identifier == "ru"
    self.init(kind: .theme, key: String(word.id), name: isRussian ? word.ru : word.en, emoji: word.emoji)
  }

  init(countryCode: String, name: String, emoji: String?) {
    self.init(kind: .country, key: countryCode, name: name, emoji: emoji)
  }

  // MARK: What it says of itself

  /// What the page says under the name.
  var kindTitleKey: String {
    switch kind {
    case .company: "InfoSheet_Studio"
    case .network: showsSeriesAlone ? "SeasonInfo_Network" : "Hub_NetworkAndStudio"
    case .genre: "Genre"
    case .theme: "Hub_Theme"
    case .country: "Country"
    }
  }

  /// It has a logo and can be followed; the others open with a picture.
  var isCompany: Bool { kind == .company || kind == .network }

  /// A network shows no films; one that is a studio too has made some.
  var showsSeriesAlone: Bool { kind == .network && studioKey == nil }

  var tmdbID: Int? { isCompany ? Int(key) : nil }

  var tmdbURL: URL? {
    switch kind {
    case .company: URL(string: "https://www.themoviedb.org/company/\(key)")
    case .network: URL(string: "https://www.themoviedb.org/network/\(key)")
    case .theme: URL(string: "https://www.themoviedb.org/keyword/\(key)")
    case .genre, .country: nil
    }
  }

  /// Narrower tags, or the ones beside it.
  var nested: [CatalogHub] {
    let words: [TitleTagWord] = switch kind {
    case .genre: TitleTagVocabulary.words(inGenre: key)
    case .theme: Int(key).flatMap(TitleTagVocabulary.word(id:)).map(TitleTagVocabulary.words(besides:)) ?? []
    case .company, .network, .country: []
    }
    return words.map(CatalogHub.init(theme:))
  }

  // MARK: Its lists

  /// One TMDB list; the page shows several as one (`MergedTitleLists`).
  struct List: Hashable, Sendable {
    let path: String
    let isSeries: Bool
  }

  /// Under this many votes a score is a handful of friends' word.
  private static let ratedVotes = 20
  /// A studio's list is short and wanted whole; a genre's oldest and newest ends are noise.
  private static let datedVotes = 20

  /// What is out, under the page's filter. Empty when the filter leaves nothing to ask for
  /// (a film genre picked on a network's page).
  func released(_ filter: LibraryFilter, countries: [String] = [], today: Date = Date()) -> [List] {
    let types = filter.contentTypes.union(filter.contentType.map { [$0] } ?? [])
    return [false, true].flatMap { isSeries -> [List] in
      if !types.isEmpty, !types.contains(isSeries ? .serial : .movie) { return [] }
      if filter.finishedOnly, !isSeries { return [] }
      var query: [(String, String)] = []
      var votes = 0
      let day = Self.dateField(isSeries)
      let from = filter.yearFrom ?? filter.years?.from
      let to = filter.yearTo ?? filter.years?.to
      if let from { query.append(("\(day).gte", "\(from)-01-01")) }
      let now = Self.day(today)
      query.append(("\(day).lte", to.map { min("\($0)-12-31", now) } ?? now))
      // Ended or cancelled.
      if filter.finishedOnly { query.append(("with_status", "3%7C4")) }
      if let low = filter.tmdbMin { query.append(("vote_average.gte", Self.score(low))) }
      if let high = filter.tmdbMax { query.append(("vote_average.lte", Self.score(high))) }
      if filter.tmdbMin != nil || filter.tmdbMax != nil { votes = Self.ratedVotes }
      if kind != .country, !countries.isEmpty {
        query.append(("with_origin_country", countries.joined(separator: "%7C")))
      }
      let direction = filter.sortDescending ? "desc" : "asc"
      switch filter.sort {
      case .year:
        query.append(("sort_by", "\(day).\(direction)"))
        if !isCompany { votes = max(votes, Self.datedVotes) }
      case .rating:
        query.append(("sort_by", "vote_average.\(direction)"))
        votes = max(votes, Self.ratedVotes)
      default:
        query.append(("sort_by", "popularity.desc"))
      }
      if votes > 0 { query.append(("vote_count.gte", String(votes))) }
      return bases(isSeries: isSeries, genres: filter.genreIDs + (filter.genreID.map { [$0] } ?? []))
        .map { Self.list($0 + query, isSeries: isSeries) }
    }
  }

  /// What is still to come, whatever the filter says. A studio's by its day; a genre has
  /// hundreds, so the awaited ones.
  func coming(today: Date = Date()) -> [List] {
    let tomorrow = Self.day(Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today)
    return [false, true].flatMap { isSeries -> [List] in
      let day = Self.dateField(isSeries)
      let query = [("\(day).gte", tomorrow), ("sort_by", isCompany ? "\(day).asc" : "popularity.desc")]
      return bases(isSeries: isSeries, genres: []).map { Self.list($0 + query, isSeries: isSeries) }
    }
  }

  /// A studio's titles nobody has voted for, its announced ones with no day yet among them: TMDB
  /// cannot be asked for those alone, and every date limit leaves them out.
  func unvoted() -> [List] {
    guard isCompany else { return [] }
    return [false, true].flatMap { isSeries -> [List] in
      bases(isSeries: isSeries, genres: []).map {
        Self.list($0 + [("vote_count.lte", "0"), ("sort_by", "popularity.desc")], isSeries: isSeries)
      }
    }
  }

  /// Whether a title still to come stays under the page's filter. It has no score yet and has not
  /// ended, so those two leave none.
  static func keepsComing(_ title: CatalogTitlesClient.ListTitle, under filter: LibraryFilter,
                          countries: [String]) -> Bool {
    let types = filter.contentTypes.union(filter.contentType.map { [$0] } ?? [])
    if !types.isEmpty, !types.contains(title.isSeries ? .serial : .movie) { return false }
    if filter.finishedOnly || filter.tmdbMin != nil || filter.tmdbMax != nil { return false }
    let from = filter.yearFrom ?? filter.years?.from
    let to = filter.yearTo ?? filter.years?.to
    if from != nil || to != nil {
      guard let year = title.year ?? title.releaseDay.flatMap({ Int($0.prefix(4)) }),
            (from ?? .min) <= year, year <= (to ?? .max) else { return false }
    }
    let genres = (filter.genreIDs + (filter.genreID.map { [$0] } ?? []))
      .compactMap { GenreVocabulary.kinopub(id: $0, title: nil, domain: .video)?.id }
    if !genres.isEmpty, title.genreIDs.isDisjoint(with: genres) { return false }
    return countries.isEmpty || !Set(title.row?.countries ?? []).isDisjoint(with: countries)
  }

  /// What came out in the last `days`, the newest first: whether a followed studio has news.
  func recent(days: Int, today: Date = Date()) -> [List] {
    let from = Self.day(today.addingTimeInterval(-Double(days) * 86_400))
    return [false, true].flatMap { isSeries -> [List] in
      let day = Self.dateField(isSeries)
      let query = [("\(day).gte", from), ("\(day).lte", Self.day(today)), ("sort_by", "\(day).desc")]
      return bases(isSeries: isSeries, genres: []).map { Self.list($0 + query, isSeries: isSeries) }
    }
  }

  /// What makes a list this page's: one set of parameters, or several where TMDB cannot ask
  /// for them at once (its genres take «and» or «or», not both in one request).
  private func bases(isSeries: Bool, genres picked: [Int]) -> [[(String, String)]] {
    let wanted = picked.compactMap { GenreVocabulary.kinopub(id: $0, title: nil, domain: .video)?.id }
    var seen = Set<String>()
    let genres = wanted.filter { seen.insert($0).inserted }.compactMap { Self.genreQuery($0, isSeries: isSeries) }
    if !picked.isEmpty, genres.isEmpty { return [] }
    var owns: [[(String, String)]] = []
    switch kind {
    case .company: owns = [[("with_companies", key)]]
    case .network:
      // TMDB joins the two by «and», so what it showed and what it made are lists apart.
      if isSeries { owns.append([("with_networks", key)]) }
      if let studioKey { owns.append([("with_companies", studioKey)]) }
    case .country: owns = [[("with_origin_country", key)]]
    case .theme:
      let ids = Int(key).flatMap(TitleTagVocabulary.word(id:))?.keywordIDs.map(String.init) ?? [key]
      owns = [[("with_keywords", ids.joined(separator: "%7C"))]]
    case .genre:
      guard let genre = Self.genreQuery(key, isSeries: isSeries) else { return [] }
      if genres.isEmpty { return [genre.parameters] }
      return Self.unique(genres.map { pick in
        let ids = pick.id == genre.id ? [genre.id] : [genre.id, pick.id]
        let language = genre.language ?? pick.language
        return GenreQuery(id: ids.joined(separator: ","), language: language).parameters
      })
    }
    if genres.isEmpty { return owns }
    // Anime is animation in Japanese, so it cannot stand in an «or» with the rest.
    let plain = genres.filter { $0.language == nil }
    return Self.unique(owns.flatMap { own in
      var out = genres.filter { $0.language != nil }.map { own + $0.parameters }
      if !plain.isEmpty { out.append(own + [("with_genres", plain.map(\.id).joined(separator: "%7C"))]) }
      return out
    })
  }

  private static func unique(_ sets: [[(String, String)]]) -> [[(String, String)]] {
    var seen = Set<String>()
    return sets.filter { seen.insert($0.map { "\($0.0)=\($0.1)" }.joined(separator: "&")).inserted }
  }

  private struct GenreQuery {
    let id: String
    var language: String?

    var parameters: [(String, String)] {
      [("with_genres", id)] + (language.map { [("with_original_language", $0)] } ?? [])
    }
  }

  private static func genreQuery(_ genre: String, isSeries: Bool) -> GenreQuery? {
    // TMDB has no anime.
    if genre == "anime" { return GenreQuery(id: "16", language: "ja") }
    return GenreVocabulary.tmdbIDs(ofGenre: genre, isSeries: isSeries).first.map { GenreQuery(id: String($0)) }
  }

  private static func list(_ query: [(String, String)], isSeries: Bool) -> List {
    List(path: "discover/\(isSeries ? "tv" : "movie")?" + query.map { "\($0.0)=\($0.1)" }.joined(separator: "&"),
         isSeries: isSeries)
  }

  private static func dateField(_ isSeries: Bool) -> String { isSeries ? "first_air_date" : "primary_release_date" }

  private static func score(_ value: Double) -> String {
    value == value.rounded() ? String(Int(value)) : String(value)
  }

  static func day(_ date: Date) -> String {
    let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
  }
}

/// A genre's emoji by our genre id (genres.json); a genre not here has none.
enum GenreEmoji {
  static func of(_ genre: String) -> String? { all[genre] }

  private static let all: [String: String] = [
    "action": "💥", "adventure": "🧭", "animation": "🎨", "anime": "🌸", "biography": "👤",
    "comedy": "😂", "concert": "🎤", "tv-show": "🎙️", "crime": "🚨", "documentary": "🎥",
    "dorama": "🌙", "drama": "🎭", "erotic": "💋", "family": "👨‍👩‍👧", "fantasy": "🧙", "history": "🏛️",
    "horror": "😱", "kids": "🧸", "music": "🎵", "musical": "🎼", "mystery": "🕵️", "news": "🗞️",
    "noir": "🎞️", "romance": "❤️", "sci-fi": "🛸", "short": "⏱️", "soap": "🧼", "sport": "🏆",
    "stand-up": "🎤", "supernatural": "🔮", "theater": "🎟️", "thriller": "😰", "tv-movie": "🎬",
    "vaudeville": "🎩", "war": "🎖️", "western": "🤠", "reality": "📹", "quiz": "🧠",
    "cooking": "🍳", "entertainment": "🎉", "talk": "💬", "politics": "🏛️", "nature": "🌲",
    "animals": "🐾", "science": "🔬", "travel": "🧳", "space": "🚀", "investigation": "🔎",
  ]
}
