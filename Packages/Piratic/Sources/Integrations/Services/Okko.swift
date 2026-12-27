extension Integration {
  /// Okko through our worker's Russian proxy: its viewers' average and reviews (Sasha, 2026-11-29).
  public static let okko = Integration(
    id: "okko",
    nameKey: "Okko",
    aboutKey: "Integration_Okko_About",
    helpKey: "Integration_Okko_Help",
    website: "https://okko.tv",
    icon: Icon(mark: "okko", red: 0.45, green: 0.18, blue: 0.95),
    provides: [Provided("Integration_Provides_Okko", mark: "okko"), .audience, .reviews],
    dataSwitch: Switch("okkoMetadataEnabled", title: "Integration_Okko_DataToggle",
                       footer: "Integration_Okko_DataFooter"))
}
