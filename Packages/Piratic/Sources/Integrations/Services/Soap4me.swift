extension Integration {
  /// soap4.me, the series service, through our worker: its score, reviews, episode scores;
  /// «Где смотреть». Sign-in and playback come later (Sasha, 2026-11-29).
  public static let soap4me = Integration(
    id: "soap4me",
    nameKey: "soap4.me",
    aboutKey: "Integration_Soap4me_About",
    helpKey: "Integration_Soap4me_Help",
    website: "https://soap4.me",
    icon: Icon(mark: "soap4me", red: 0.9, green: 0, blue: 0),
    provides: [
      Provided("Integration_Provides_Soap4me", mark: "soap4me"),
      .audience,
      .episodeRatings,
      .reviews
    ],
    dataSwitch: Switch("soap4meMetadataEnabled", title: "Integration_Soap4me_DataToggle",
                       footer: "Integration_Soap4me_DataFooter"))
}
