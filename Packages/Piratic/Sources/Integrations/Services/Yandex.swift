extension Integration {
  /// Yandex search's film card through our worker: star rating, viewers' reviews (Sasha, 2026-11-29).
  public static let yandex = Integration(
    id: "yandex",
    nameKey: "Integration_Yandex_Name",
    aboutKey: "Integration_Yandex_About",
    helpKey: "Integration_Yandex_Help",
    website: "https://yandex.ru",
    icon: Icon(mark: "yandex", red: 0.99, green: 0.25, blue: 0.11),
    provides: [Provided("Integration_Provides_Yandex", mark: "yandex"), .audience, .reviews],
    dataSwitch: Switch("yandexMetadataEnabled", title: "Integration_Must_DataToggle",
                       footer: "Integration_Yandex_DataFooter"))
}
