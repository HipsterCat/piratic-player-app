extension Integration {
  /// Must (mustapp.com) through our worker: score, rates, viewers' reviews (Sasha, 2026-11-29).
  public static let must = Integration(
    id: "must",
    nameKey: "Must",
    aboutKey: "Integration_Must_About",
    helpKey: "Integration_Must_Help",
    website: "https://mustapp.com",
    icon: Icon(mark: "must", red: 0, green: 0.45, blue: 1),
    provides: [Provided("Integration_Provides_Must", mark: "must"), .audience, .reviews],
    dataSwitch: Switch("mustMetadataEnabled", title: "Integration_Must_DataToggle",
                       footer: "Integration_Must_DataFooter"))
}
