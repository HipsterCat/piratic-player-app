import PiraticMetadata

extension Integration {
  public static let animeSkip = Integration(
    id: "animeSkip",
    nameKey: "Anime Skip",
    aboutKey: "Integration_AnimeSkip_About",
    helpKey: "Integration_AnimeSkipTimes_Help",
    website: "https://anime-skip.com",
    icon: Icon(symbol: "rectangle.split.3x1.fill", red: 0.25, green: 0.65, blue: 0.4),
    provides: [.skipIntro, .skipRecap, .skipCredits],
    dataSwitch: Switch("animeSkipMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_AnimeSkipTimes_DataFooter"),
    skipTimes: .animeSkip)
}
