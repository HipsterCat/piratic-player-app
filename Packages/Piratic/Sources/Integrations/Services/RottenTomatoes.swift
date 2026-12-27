extension Integration {
  /// Scores read from the sites' own pages by our worker (Sasha, 2026-11-29).
  public static let rottenTomatoes = Integration(
    id: "rottenTomatoes",
    nameKey: "Rotten Tomatoes",
    aboutKey: "Integration_RottenTomatoes_About",
    helpKey: "Integration_LiveRatings_Help",
    website: "https://www.rottentomatoes.com",
    icon: Icon(mark: "rotten_tomatoes_critics_big_color", red: 0.98, green: 0.2, blue: 0.04),
    provides: [
      .rottenTomatoes,
      Provided("Integration_Provides_RottenTomatoesAudience", mark: "rotten_tomatoes_audience_positive_big_color")
    ])
}
