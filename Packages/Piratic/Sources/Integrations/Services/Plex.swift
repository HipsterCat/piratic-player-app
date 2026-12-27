extension Integration {
  public static let plex = Integration(
    id: "plex",
    nameKey: "Plex",
    aboutKey: "Integration_Plex_About",
    helpKey: "Integration_Plex_SignInHelp",
    website: "https://www.plex.tv",
    icon: Icon(mark: "plex", red: 0.9, green: 0.63, blue: 0.05),
    provides: [
      Provided("Integration_Provides_CommonSense", symbol: "figure.and.child.holdinghands", .green),
      Provided("Integration_Provides_ContentRating", symbol: "checkmark.shield.fill", .gray),
      .imdb,
      .rottenTomatoes
    ],
    worksByDefault: false,
    isDetailsSource: false,
    connection: .account(.code("plexUsername", length: 4)))
}
