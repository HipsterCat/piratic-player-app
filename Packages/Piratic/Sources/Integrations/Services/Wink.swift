extension Integration {
  /// Wink (wink.ru) through our worker: its viewers' score; its episode stills fill CIS series (Sasha, 2026-12-14).
  public static let wink = Integration(
    id: "wink",
    nameKey: "Wink",
    aboutKey: "Integration_Wink_About",
    helpKey: "Integration_Wink_Help",
    website: "https://wink.ru",
    icon: Icon(mark: "wink", red: 1, green: 0.31, blue: 0.07),
    provides: [Provided("Integration_Provides_Wink", mark: "wink"), .audience],
    dataSwitch: Switch("winkMetadataEnabled", title: "Integration_Wink_DataToggle",
                       footer: "Integration_Wink_DataFooter"))
}
