//
//  Provided+Common.swift
//  Integrations
//
//  What more than one service brings, worded and drawn the same on each page.
//

extension Integration.Provided {
  static let imdb = Self("Integration_Provides_IMDb", mark: "imdb_big_color")
  static let rottenTomatoes = Self("Integration_Provides_RottenTomatoes", mark: "rotten_tomatoes_critics_big_color")
  static let metacritic = Self("Integration_Provides_Metacritic", mark: "metascore_green")
  static let letterboxd = Self("Integration_Provides_Letterboxd", mark: "letterboxd")
  static let myAnimeList = Self("Integration_Provides_MyAnimeList", mark: "myanimelist")
  static let reviews = Self("Integration_Provides_Reviews", symbol: "text.bubble.fill", .blue)
  static let boxOffice = Self("Integration_Provides_BoxOffice", symbol: "dollarsign", .green)
  static let awards = Self("Integration_Provides_Awards", symbol: "trophy.fill", .orange)
  static let audience = Self("Integration_Provides_Audience", symbol: "person.2.fill", .teal)
  static let images = Self("Integration_Provides_Images", symbol: "photo.fill", .indigo)
  static let episodes = Self("Integration_Provides_Episodes", symbol: "list.bullet", .purple)
  static let episodeRatings = Self("Integration_Provides_EpisodeRatings", symbol: "star.bubble.fill", .red)
  static let distribution = Self("Integration_Provides_Distribution", symbol: "chart.bar.fill", .green)
  static let scrobble = Self("Integration_Provides_Scrobble", symbol: "clock.arrow.circlepath", .green)
  static let skipIntro = Self("Integration_Provides_SkipIntro", symbol: "forward.end.fill", .indigo)
  static let skipRecap = Self("Integration_Provides_SkipRecap", symbol: "arrow.counterclockwise", .gray)
  static let skipCredits = Self("Integration_Provides_SkipCredits", symbol: "text.line.last.and.arrowtriangle.forward", .purple)
  static let subtitles = Self("Integration_Provides_Subtitles", symbol: "captions.bubble.fill", .blue)
}
