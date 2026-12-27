extension Integration {
  public static let imdb = Integration(
    id: "imdb",
    nameKey: "IMDb",
    aboutKey: "Integration_IMDb_About",
    helpKey: "Integration_IMDb_Help",
    website: "https://www.imdb.com",
    icon: Icon(mark: "imdb_big_color", red: 0.96, green: 0.77, blue: 0.09),
    provides: [.imdb])
}
