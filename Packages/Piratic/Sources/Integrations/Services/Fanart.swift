extension Integration {
  public static let fanart = Integration(
    id: "fanart",
    nameKey: "fanart.tv",
    aboutKey: "Integration_Fanart_About",
    helpKey: "Integration_Images_Help",
    website: "https://fanart.tv",
    icon: Icon(symbol: "paintpalette.fill", red: 0.2, green: 0.2, blue: 0.22),
    provides: [.images])
}
