extension Integration {
  public static let youTube = Integration(
    id: "youTube",
    nameKey: "YouTube",
    aboutKey: "Integration_YouTube_About",
    helpKey: "Integration_YouTube_Help",
    website: "https://www.youtube.com",
    icon: Icon(symbol: "play.rectangle.fill", red: 1, green: 0, blue: 0),
    provides: [Provided("Integration_Provides_Trailers", symbol: "play.rectangle.fill", .red)])
}
