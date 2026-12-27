extension Integration {
  public static let myAnimeList = Integration(
    id: "myAnimeList",
    nameKey: "MyAnimeList",
    aboutKey: "Integration_MyAnimeList_About",
    helpKey: "Integration_LiveRatings_Help",
    website: "https://myanimelist.net",
    icon: Icon(mark: "myanimelist", red: 0.18, green: 0.32, blue: 0.64),
    provides: [.myAnimeList, .audience],
    dataSwitch: Switch("myAnimeListMetadataEnabled", title: "Integration_MyAnimeList_DataToggle",
                       footer: "Integration_MyAnimeList_DataFooter"))
}
