extension Integration {
  public static let shikimori = Integration(
    id: "shikimori",
    nameKey: "Shikimori",
    aboutKey: "Integration_Shikimori_About",
    helpKey: "Integration_Shikimori_SignInHelp",
    website: "https://shikimori.io",
    icon: Icon(red: 0.2, green: 0.55, blue: 0.35),
    worksByDefault: false,
    isDetailsSource: false,
    connection: .account(.code("shikimoriUsername", length: 6)),
    tracking: Tracking(
      history: .history("shikimoriHistoryEnabled", footer: "Tracking.anime.footer"),
      ratings: .ratings("shikimoriRatingsEnabled", footer: "Tracking.ratings.anime.footer"),
      benefitKey: "Tracking.anime.benefit"))
}
