import PiraticMetadata

extension Integration {
  public static let theIntroDB = Integration(
    id: "theIntroDB",
    nameKey: "TheIntroDB",
    aboutKey: "Integration_TheIntroDB_About",
    helpKey: "Integration_SkipTimes_Help",
    website: "https://theintrodb.org",
    icon: Icon(symbol: "text.line.first.and.arrowtriangle.forward", red: 0.12, green: 0.55, blue: 0.75),
    provides: [.skipIntro, .skipRecap, .skipCredits],
    dataSwitch: Switch("theIntroDBMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_SkipTimes_DataFooter"),
    skipTimes: .introdb)
}
