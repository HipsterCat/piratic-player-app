extension Integration {
  /// KION (kion.ru) through our worker: its viewers' score, pictures, «Где смотреть» (Sasha, 2026-12-14).
  public static let kion = Integration(
    id: "kion",
    nameKey: "KION",
    aboutKey: "Integration_Kion_About",
    helpKey: "Integration_Kion_Help",
    website: "https://kion.ru",
    icon: Icon(mark: "kion", red: 0.55, green: 0.12, blue: 0.85),
    provides: [Provided("Integration_Provides_Kion", mark: "kion"), .audience],
    dataSwitch: Switch("kionMetadataEnabled", title: "Integration_Kion_DataToggle",
                       footer: "Integration_Kion_DataFooter"))
}
