extension Integration {
  /// Амедиатека (amediateka.ru) through our worker: its viewers' score and votes, pictures, «Где смотреть», episodes of CIS series (Sasha, 2026-12-14).
  public static let amediateka = Integration(
    id: "amediateka",
    nameKey: "Амедиатека",
    aboutKey: "Integration_Amediateka_About",
    helpKey: "Integration_Amediateka_Help",
    website: "https://www.amediateka.ru",
    icon: Icon(mark: "amediateka", red: 0.16, green: 0.16, blue: 0.2),
    provides: [Provided("Integration_Provides_Amediateka", mark: "amediateka"), .audience],
    dataSwitch: Switch("amediatekaMetadataEnabled", title: "Integration_Amediateka_DataToggle",
                       footer: "Integration_Amediateka_DataFooter"))
}
