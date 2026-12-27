extension Integration {
  public static let posterDB = Integration(
    id: "posterDB",
    nameKey: "ThePosterDB",
    aboutKey: "Integration_PosterDB_About",
    helpKey: "Integration_Images_Help",
    website: "https://theposterdb.com",
    icon: Icon(symbol: "rectangle.portrait.fill", red: 0.13, green: 0.16, blue: 0.22),
    provides: [.images])
}
