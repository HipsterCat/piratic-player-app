extension Integration {
  public static let tvdb = Integration(
    id: "tvdb",
    nameKey: "TheTVDB",
    aboutKey: "Integration_TVDB_About",
    helpKey: "Integration_Images_Help",
    website: "https://thetvdb.com",
    icon: Icon(mark: "tvdb", red: 0.42, green: 0.8, blue: 0.47),
    provides: [
      .images,
      .episodes,
      Provided("Integration_Provides_UpcomingEpisodes", symbol: "calendar", .red),
      Provided("Integration_Provides_Characters", symbol: "theatermasks.fill", .orange),
      Provided("Integration_Provides_Trailers", symbol: "play.rectangle.fill", .blue)
    ])
}
