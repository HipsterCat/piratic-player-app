extension Integration {
  public static let douban = Integration(
    id: "douban",
    nameKey: "Douban",
    aboutKey: "Integration_Douban_About",
    helpKey: "Integration_Douban_Help",
    website: "https://movie.douban.com",
    icon: Icon(mark: "douban", red: 0, green: 0.71, blue: 0.11),
    provides: [Provided("Integration_Provides_Douban", mark: "douban"), .distribution, .audience],
    dataSwitch: Switch("doubanMetadataEnabled", title: "Integration_Douban_DataToggle",
                       footer: "Integration_Douban_DataFooter"))
}
