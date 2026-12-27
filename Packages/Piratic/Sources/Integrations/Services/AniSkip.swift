import PiraticMetadata

extension Integration {
  public static let aniSkip = Integration(
    id: "aniSkip",
    nameKey: "AniSkip",
    aboutKey: "Integration_AniSkip_About",
    helpKey: "Integration_AnimeSkipTimes_Help",
    website: "https://aniskip.com",
    icon: Icon(symbol: "forward.frame.fill", red: 0.85, green: 0.2, blue: 0.45),
    provides: [.skipIntro, .skipRecap, .skipCredits],
    dataSwitch: Switch("aniSkipMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_AnimeSkipTimes_DataFooter"),
    skipTimes: .aniSkip)
}
