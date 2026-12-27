import PiraticMetadata

extension Integration {
  /// Openings and endings marked for each dub, through our worker (Sasha, 2026-12-23).
  public static let yummyAnime = Integration(
    id: "yummyAnime",
    nameKey: "YummyAnime",
    aboutKey: "Integration_YummyAnime_About",
    helpKey: "Integration_AnimeSkipTimes_Help",
    website: "https://yummyani.me",
    icon: Icon(symbol: "goforward.90", red: 0.95, green: 0.45, blue: 0.15),
    provides: [.skipIntro, .skipCredits],
    dataSwitch: Switch("yummyAnimeMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_AnimeSkipTimes_DataFooter"),
    skipTimes: .yummyAnime)
}
