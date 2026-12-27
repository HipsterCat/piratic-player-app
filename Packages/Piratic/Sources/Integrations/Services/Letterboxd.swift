extension Integration {
  public static let letterboxd = Integration(
    id: "letterboxd",
    nameKey: "Letterboxd",
    aboutKey: "Integration_Letterboxd_About",
    helpKey: "Integration_LiveRatings_Help",
    website: "https://letterboxd.com",
    icon: Icon(mark: "letterboxd", red: 0.08, green: 0.1, blue: 0.12),
    provides: [.letterboxd, .audience])
}
