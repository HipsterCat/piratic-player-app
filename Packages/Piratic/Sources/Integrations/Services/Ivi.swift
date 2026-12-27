extension Integration {
  /// Иви (ivi.ru) through our worker: its viewers' score; «Где смотреть» (Sasha, 2026-11-29).
  public static let ivi = Integration(
    id: "ivi",
    nameKey: "Иви",
    aboutKey: "Integration_Ivi_About",
    helpKey: "Integration_Ivi_Help",
    website: "https://www.ivi.ru",
    icon: Icon(mark: "ivi", red: 0.92, green: 0, blue: 0.24),
    provides: [Provided("Integration_Provides_Ivi", mark: "ivi"), .audience],
    dataSwitch: Switch("iviMetadataEnabled", title: "Integration_Ivi_DataToggle",
                       footer: "Integration_Ivi_DataFooter"))
}
