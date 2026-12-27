import PiraticMetadata

extension Integration {
  public static let introDB = Integration(
    id: "introDB",
    nameKey: "IntroDB",
    aboutKey: "Integration_IntroDB_About",
    helpKey: "Integration_SkipTimes_Help",
    website: "https://introdb.app",
    icon: Icon(symbol: "forward.end.fill", red: 0.93, green: 0.36, blue: 0.2),
    provides: [.skipIntro, .skipRecap, .skipCredits],
    // Asked by IntroDB's terms for its open data; shown for the API too.
    notes: [.attribution("Integration_IntroDB_Attribution")],
    dataSwitch: Switch("introDBAppMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_SkipTimes_DataFooter"),
    skipTimes: .introDBApp)
}
