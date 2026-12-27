import PiraticMetadata

extension Integration {
  public static let aniLibria = Integration(
    id: "aniLibria",
    nameKey: "AniLibria",
    aboutKey: "Integration_AniLibria_About",
    helpKey: "Integration_AnimeSkipTimes_Help",
    website: "https://anilibria.top",
    icon: Icon(symbol: "forward.end.alt.fill", red: 1, green: 0.21, blue: 0.21),
    provides: [.skipIntro, .skipCredits],
    dataSwitch: Switch("aniLibriaMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_AniLibria_DataFooter"),
    skipTimes: .aniLibria)
}
