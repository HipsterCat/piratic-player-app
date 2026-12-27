extension Integration {
  public static let anilist = Integration(
    id: "anilist",
    nameKey: "AniList",
    aboutKey: "Integration_AniList_About",
    helpKey: "Integration_AniList_SignInHelp",
    website: "https://anilist.co",
    icon: Icon(mark: "anilist", red: 0.01, green: 0.66, blue: 1),
    provides: [
      Provided("Integration_Provides_AniList", mark: "anilist"),
      .audience,
      Provided("Integration_Provides_WatchedMarks", symbol: "checkmark.circle.fill", .green)
    ],
    connection: .account(.code("anilistUsername", length: 6)),
    tracking: Tracking(
      history: .history("anilistHistoryEnabled", footer: "Tracking.anime.footer"),
      ratings: .ratings("anilistRatingsEnabled", footer: "Tracking.ratings.anime.footer"),
      benefitKey: "Tracking.anime.benefit"))
}
