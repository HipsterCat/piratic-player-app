extension Integration {
  public static let myShows = Integration(
    id: "myShows",
    nameKey: "MyShows",
    aboutKey: "Integration_MyShows_About",
    helpKey: "Integration_MyShows_Help",
    website: "https://myshows.me",
    icon: Icon(mark: "myshows_tv", red: 0.9, green: 0.14, blue: 0.23),
    provides: [
      Provided("Integration_Provides_MyShows", mark: "myshows_tv"),
      .audience,
      .imdb,
      .episodeRatings,
      .reviews,
      .scrobble
    ],
    dataSwitch: Switch("myShowsMetadataEnabled", title: "Integration_MyShows_DataToggle",
                       footer: "Integration_MyShows_DataFooter"),
    connection: .account(.token(
      "myShowsConnected",
      page: "https://myshows.me/profile/watch-history/",
      promptKey: "Integration_MyShows_TokenPrompt",
      signOutKey: "Integration_MyShows_SignOutMessage")),
    // MyShows' key opens only what plays; its ratings are out of our reach.
    tracking: Tracking(
      history: .history("myShowsScrobbleEnabled", footer: "Integration_MyShows_ScrobbleFooter"),
      benefitKey: "Tracking.myShows.benefit"))
}
