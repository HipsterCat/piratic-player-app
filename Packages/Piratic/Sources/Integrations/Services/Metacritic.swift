extension Integration {
  public static let metacritic = Integration(
    id: "metacritic",
    nameKey: "Metacritic",
    aboutKey: "Integration_Metacritic_About",
    helpKey: "Integration_LiveRatings_Help",
    website: "https://www.metacritic.com",
    icon: Icon(mark: "metascore", red: 0.1, green: 0.1, blue: 0.1),
    provides: [.metacritic])
}
