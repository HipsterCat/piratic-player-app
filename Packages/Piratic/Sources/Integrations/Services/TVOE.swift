extension Integration {
  public static let tvoe = Integration(
    id: "tvoe",
    nameKey: "TVOE",
    aboutKey: "Integration_TVOE_About",
    helpKey: "Integration_Images_Help",
    website: "https://tvoe.live",
    icon: Icon(symbol: "textformat", red: 0.36, green: 0.22, blue: 0.85),
    provides: [Provided("Integration_Provides_RussianArtwork", symbol: "photo.fill", .indigo)])
}
