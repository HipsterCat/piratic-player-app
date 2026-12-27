extension Integration {
  /// WeTrakr (wetrakr.com): its community score through our worker, and the viewer's account
  /// for scrobbling (Sasha, 2026-12-18).
  public static let wetrakr = Integration(
    id: "wetrakr",
    nameKey: "WeTrakr",
    aboutKey: "Integration_Wetrakr_About",
    helpKey: "Integration_Wetrakr_SignInHelp",
    website: "https://wetrakr.com",
    icon: Icon(symbol: "chart.bar.xaxis", red: 0.45, green: 0.27, blue: 0.95),
    provides: [
      Provided("Integration_Provides_Wetrakr", symbol: "chart.bar.xaxis", .purple),
      .distribution,
      .scrobble
    ],
    connection: .account(.code("wetrakrUsername", length: 6)),
    tracking: Tracking(
      history: .history("wetrakrScrobbleEnabled", footer: "Integration_Wetrakr_ScrobbleFooter"),
      ratings: .ratings("wetrakrRatingsEnabled"),
      reportsLive: true,
      benefitKey: "Tracking.wetrakr.benefit"))
}
