extension Integration {
  public static let trakt = Integration(
    id: "trakt",
    nameKey: "Trakt",
    aboutKey: "Integration_Trakt_About",
    helpKey: "Integration_Trakt_SignInHelp",
    website: "https://trakt.tv",
    icon: Icon(mark: "trakt", red: 0.93, green: 0.11, blue: 0.14),
    provides: [
      Provided("Integration_Provides_Trakt", mark: "trakt"),
      .rottenTomatoes,
      .metacritic,
      .letterboxd,
      .myAnimeList,
      .reviews
    ],
    // Required by Trakt's API terms wherever its data is shown.
    notes: [.attribution("This product uses Trakt but is not endorsed or certified by Trakt.")],
    // Its ratings and reviews are public: the app's Client ID is enough (Sasha, 2026-11-09).
    clientIDInfoKey: "TraktClientID",
    dataSwitch: Switch("traktMetadataEnabled", title: "Integration_Trakt_DataToggle",
                       footer: "Integration_Trakt_DataFooter"),
    connection: .account(.code("traktUsername", length: 8, titleKey: "Trakt_SignIn_Title")),
    tracking: Tracking(
      history: .history("traktScrobbleEnabled", footer: "Integration_Trakt_ScrobbleFooter"),
      ratings: .ratings("traktRatingsEnabled"),
      bookmarks: Switch("traktWatchlistMirrorEnabled", title: "Integration_Trakt_WatchlistToggle",
                        footer: "Integration_Trakt_WatchlistFooter"),
      reportsLive: true,
      benefitKey: "Tracking.trakt.benefit"))
}
