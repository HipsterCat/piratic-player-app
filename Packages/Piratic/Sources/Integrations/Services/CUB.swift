extension Integration {
  /// CUB (cub.best), where Lampa keeps history and bookmarks (Sasha, 2027-01-01). What goes
  /// there is the viewer's choice: views by default, bookmarks when they say so.
  public static let cub = Integration(
    id: "cub",
    nameKey: "CUB",
    aboutKey: "Integration_CUB_About",
    helpKey: "Integration_CUB_SignInHelp",
    website: "https://cub.best",
    icon: Icon(symbol: "arrow.triangle.2.circlepath", red: 0.16, green: 0.17, blue: 0.2),
    worksByDefault: false,
    isDetailsSource: false,
    connection: .account(.code("cubUsername", length: 9)),
    tracking: Tracking(
      history: .history("cubHistoryEnabled", footer: "Tracking.cub.footer"),
      bookmarks: Switch("cubBookmarksEnabled", title: "Integration_CUB_BookmarksToggle",
                        footer: "Integration_CUB_BookmarksFooter", isOnByDefault: false),
      reportsLive: true,
      benefitKey: "Tracking.cub.benefit"))
}
