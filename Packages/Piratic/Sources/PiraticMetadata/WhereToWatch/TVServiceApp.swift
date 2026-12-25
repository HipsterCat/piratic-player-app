import Foundation

/// A service's own app on Apple TV: what it is called there, how it is opened and where it is
/// downloaded. Apple TV has no browser, so this is the only way out of «Где смотреть» and the
/// scores there. The bundle ids, schemes and which apps take their site's links were read off
/// a real Apple TV with the apps installed (2026-12-25): most Russian apps claim no link there
/// although their iPhone version does. Services absent from here have no Apple TV app (MyShows,
/// IMDb, Must) or are not in the App Store at all (Okko, PREMIER, VK Видео, Rutube).
public struct TVServiceApp: Hashable, Sendable {
  /// As `/v1/watch` and the scores name it, any of them (`ServiceCatalog.nameKey`).
  let names: [String]
  /// The site's hosts, without «www.».
  let hosts: [String]
  public let bundleID: String
  public let appStoreID: Int
  /// Registered by the app: with it `canOpenURL` tells whether the app is installed.
  public var scheme: String?
  /// The installed app takes its site's own links.
  public var opensPages = false

  public var storeURL: URL? { URL(string: "itms-apps://apps.apple.com/app/id\(appStoreID)") }

  /// The app by its scheme: whether it is installed, and the way into it.
  public func link(to page: URL?) -> URL? {
    guard let scheme else { return nil }
    if self == .youTube, let page, page.absoluteString.hasPrefix("https://"), Self.find(page: page) == self {
      return URL(string: scheme + page.absoluteString.dropFirst("https".count))
    }
    return URL(string: "\(scheme)://")
  }

  /// The service by its name, else by where its page is.
  public static func find(name: String, page: URL? = nil) -> TVServiceApp? {
    let key = ServiceCatalog.nameKey(name)
    if let named = all.first(where: { $0.names.contains { ServiceCatalog.nameKey($0) == key } }) { return named }
    return page.flatMap(find(page:))
  }

  public static func find(page: URL) -> TVServiceApp? {
    guard let host = page.host?.lowercased() else { return nil }
    return all.first { $0.hosts.contains { host == $0 || host.hasSuffix("." + $0) } }
  }

  public static let youTube = TVServiceApp(names: ["YouTube"], hosts: ["youtube.com"],
                                           bundleID: "com.google.ios.youtube", appStoreID: 544007664, scheme: "youtube")

  public static let kinopoisk = TVServiceApp(names: ["Кинопоиск", "Кинопоиск HD"], hosts: ["kinopoisk.ru"],
                                             bundleID: "ru.kinopoisk", appStoreID: 477718890, scheme: "kp")

  public static let all: [TVServiceApp] = [
    youTube,
    kinopoisk,
    TVServiceApp(names: ["Иви", "ivi"], hosts: ["ivi.ru"], bundleID: "ru.ivi", appStoreID: 455705533),
    TVServiceApp(names: ["Wink"], hosts: ["wink.ru"], bundleID: "ru.rt.itv", appStoreID: 1294366633),
    TVServiceApp(names: ["TVOE"], hosts: ["tvoe.live"], bundleID: "live.tvoe.app", appStoreID: 6469774405,
                 scheme: "live.tvoe.app"),
    TVServiceApp(names: ["Flex"], hosts: ["kinoflex.ru"], bundleID: "com.gruppainnova.films", appStoreID: 6476960798),
    TVServiceApp(names: ["KION"], hosts: ["kion.ru"], bundleID: "ru.mts.tvh", appStoreID: 1451612172),
    TVServiceApp(names: ["Амедиатека", "Amediateka"], hosts: ["amediateka.ru"],
                 bundleID: "com.spbtv.ag.tv.Amedia", appStoreID: 695094274),
    TVServiceApp(names: ["START"], hosts: ["start.ru"], bundleID: "ru.start.ios", appStoreID: 1273218458,
                 opensPages: true),
    TVServiceApp(names: ["Смотрим"], hosts: ["smotrim.ru"], bundleID: "com.vgtrk.smotrim", appStoreID: 1526501534,
                 opensPages: true),
    TVServiceApp(names: ["Смотрёшка"], hosts: ["smotreshka.tv"], bundleID: "tv.lfstrm.smotreshka",
                 appStoreID: 911254937),
    TVServiceApp(names: ["MEGOGO"], hosts: ["megogo.net"], bundleID: "net.megogo.app", appStoreID: 565967395,
                 opensPages: true),
    TVServiceApp(names: ["MUBI"], hosts: ["mubi.com"], bundleID: "com.mubi.mubiapp", appStoreID: 626148774,
                 scheme: "mubi"),
    TVServiceApp(names: ["Netflix"], hosts: ["netflix.com"], bundleID: "com.netflix.Netflix", appStoreID: 363590051,
                 opensPages: true),
    TVServiceApp(names: ["Disney Plus", "Disney+"], hosts: ["disneyplus.com"],
                 bundleID: "com.disney.disneyplus", appStoreID: 1446075923, opensPages: true),
    TVServiceApp(names: ["HBO Max", "Max"], hosts: ["hbomax.com", "max.com"],
                 bundleID: "com.wbd.stream", appStoreID: 1666653815, opensPages: true),
    TVServiceApp(names: ["Amazon Prime Video", "Prime Video", "Amazon Video"],
                 hosts: ["primevideo.com", "watch.amazon.com", "watch.amazon.de", "watch.amazon.co.uk", "watch.amazon.co.jp"],
                 bundleID: "com.amazon.aiv.AIVApp", appStoreID: 545519333, scheme: "aiv"),
    // Part of the system; Apple's page in the App Store for whoever deleted it.
    TVServiceApp(names: ["Apple TV", "Apple TV+", "Apple TV Plus", "Apple TV Store"], hosts: ["tv.apple.com"],
                 bundleID: "com.apple.TVWatchList", appStoreID: 1174078549, scheme: "com.apple.tvwatchlist",
                 opensPages: true),
    TVServiceApp(names: ["Crunchyroll"], hosts: ["crunchyroll.com"], bundleID: "com.crunchyroll.iphone",
                 appStoreID: 329913454, scheme: "crunchyroll"),
    TVServiceApp(names: ["Rakuten Viki", "Viki"], hosts: ["viki.com"], bundleID: "com.viki.viki-ios",
                 appStoreID: 445553058, opensPages: true),
    TVServiceApp(names: ["Viu"], hosts: ["viu.com"], bundleID: "com.viu.tv", appStoreID: 1434027172),
    TVServiceApp(names: ["Yango Play"], hosts: ["play.yango.com"], bundleID: "com.yango.joy", appStoreID: 6468647440),
    TVServiceApp(names: ["Plex"], hosts: ["plex.tv"], bundleID: "com.plexapp.plex", appStoreID: 383457673,
                 scheme: "plex"),
    TVServiceApp(names: ["Trakt"], hosts: ["trakt.tv"], bundleID: "tv.trakt.trakt", appStoreID: 1514873602,
                 scheme: "trakt"),
    TVServiceApp(names: ["Letterboxd"], hosts: ["letterboxd.com"], bundleID: "com.letterboxd.LetterboxdApp",
                 appStoreID: 1054271011),
    TVServiceApp(names: ["Hulu"], hosts: ["hulu.com"], bundleID: "com.hulu.plus", appStoreID: 376510438),
    TVServiceApp(names: ["Peacock", "Peacock Premium"], hosts: ["peacocktv.com"],
                 bundleID: "com.peacocktv.peacock", appStoreID: 1508186374),
    TVServiceApp(names: ["Paramount Plus", "Paramount+"], hosts: ["paramountplus.com"],
                 bundleID: "com.cbsvideo.app", appStoreID: 530168168),
    TVServiceApp(names: ["Pluto TV"], hosts: ["pluto.tv"], bundleID: "tv.pluto.ios", appStoreID: 751712884),
    TVServiceApp(names: ["Tubi TV", "Tubi"], hosts: ["tubitv.com"], bundleID: "com.adrise.tubitv", appStoreID: 886445756),
    TVServiceApp(names: ["OSN+", "OSN"], hosts: ["osnplus.com"], bundleID: "com.osn.go", appStoreID: 862390640),
    TVServiceApp(names: ["Shahid VIP", "Shahid", "MBC Shahid"], hosts: ["shahid.mbc.net"],
                 bundleID: "net.mbc.shahid-iphone", appStoreID: 879915134)
  ]
}
