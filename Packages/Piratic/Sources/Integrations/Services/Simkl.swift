extension Integration {
  public static let simkl = Integration(
    id: "simkl",
    nameKey: "Simkl",
    aboutKey: "Integration_Simkl_About",
    helpKey: "Integration_Simkl_SignInHelp",
    website: "https://simkl.com",
    icon: Icon(mark: "simkl", red: 0.1, green: 0.1, blue: 0.12),
    worksByDefault: false,
    isDetailsSource: false,
    connection: .account(.code("simklUsername", length: 8)),
    tracking: Tracking(
      history: .history("simklHistoryEnabled", footer: "Tracking.simkl.footer"),
      ratings: .ratings("simklRatingsEnabled", footer: "Tracking.ratings.simkl.footer"),
      benefitKey: "Tracking.simkl.benefit"))
}
