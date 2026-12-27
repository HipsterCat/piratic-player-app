import PiraticMetadata

extension Integration {
  public static let skipDB = Integration(
    id: "skipDB",
    nameKey: "SkipDB",
    aboutKey: "Integration_SkipDB_About",
    helpKey: "Integration_SkipTimes_Help",
    website: "https://skipdb.tv",
    icon: Icon(symbol: "chevron.forward.dotted.chevron.forward", red: 0.36, green: 0.3, blue: 0.85),
    provides: [.skipIntro, .skipRecap, .skipCredits],
    // ODbL 1.0 asks for attribution wherever the data is used.
    notes: [.attribution("Integration_SkipDB_Attribution")],
    dataSwitch: Switch("skipDBMetadataEnabled", title: "Integration_SkipTimes_DataToggle",
                       footer: "Integration_SkipTimes_DataFooter"),
    skipTimes: .skipDB)
}
