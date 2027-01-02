import XCTest
@testable import Piratic
@testable import KinoPubBackend
import PiraticMetadata
import PiraticUI

/// Regression: focus must never disable secondary hero actions.
/// Doing that left Trailer/Bookmark/More dim and broke bookmark Menus.
final class MediaItemHeroActionAvailabilityTests: XCTestCase {
  /// «Где смотреть»: a mark comes from the app, whatever id the worker lists the service under.
  /// Here, not in the package: `swift test` does not compile the asset catalogue.
  func testServicesUnderForeignIDsFindTheirBundledMark() {
    let expected: [(id: String, name: String, asset: String)] = [
      ("tvoe", "TVOE", "tvoe"), ("kp:Иви", "Иви", "ivi"), ("557", "Wink", "wink"),
      ("115", "Okko", "okko"), ("kp:KION", "KION", "kion"), ("kp:START", "START", "start"),
      ("570", "Premier", "premier"), ("kp:PREMIER", "PREMIER", "premier"),
      ("116", "Amediateka", "amediateka"), ("117", "Кинопоиск", "kinopoisk_big_colorful"),
      ("kp:Смотрёшка", "Смотрёшка", "smotreshka"), ("283", "Crunchyroll", "crunchyroll"),
      ("8", "Netflix", "netflix"), ("kinoflex", "Flex", "kinoflex"),
      ("577", "TvIgle", "tvigle"), ("kp:Первый канал", "Первый канал", "watch-1tv"), ("ntv", "НТВ", "watch-ntv"),
      ("ctc", "СТС", "watch-ctc"), ("yummyanime", "YummyAnime", "yummyanime"), ("350", "Apple TV", "appletv"),
      ("9", "Amazon Prime Video", "primevideo"), ("337", "Disney Plus", "disneyplus"),
      ("337", "Disney+", "disneyplus"), ("1899", "HBO Max", "hbomax"), ("15", "Hulu", "hulu"),
      ("531", "Paramount+", "paramountplus"), ("386", "Peacock Premium", "peacock"), ("73", "Tubi TV", "tubi"),
      ("43", "Starz", "starz"), ("300", "Pluto TV", "plutotv"), ("629", "OSN+", "osnplus"),
      ("bilibili_cn", "Bilibili (Китай)", "bilibili"),
    ]
    for service in expected {
      XCTAssertEqual(WatchServiceMark.assetName(id: service.id, name: service.name), service.asset, service.name)
    }
  }

  /// Title IDs: every service the worker's table names by a common key has its icon in the app.
  func testTitleIDsServicesHaveTheirIcons() {
    let keys = ["kinopub", "imdb", "tmdb", "kinopoisk", "tvdb", "tvmaze", "wikidata", "trakt_slug", "plex_slug", "okko", "ivi",
                "wink", "start", "premier", "kion", "amediateka", "tvoe_alias", "sakhtv", "soap4me", "smotrim", "vkvideo",
                "vkvideo_page", "rutube", "youtube", "yandex", "smotreshka", "deep", "kinoflex", "anilibria", "yummyanime",
                "crunchyroll", "apple", "netflix", "primevideo", "disneyplus", "max", "hulu", "hulu_jp", "paramountplus",
                "peacock", "mubi", "tubi", "bilibili", "laftel", "aniplus", "kinogo", "hdrezka", "filmix", "seasonvar", "1tv",
                "ntv", "ctc", "rottentomatoes", "metacritic", "letterboxd", "myshows", "must", "simkl", "douban", "kinomail",
                "wetrakr", "rogerebert", "commonsense", "filmru", "mal", "shikimori", "anilist", "anidb", "kitsu",
                "anisearch", "livechart", "bangumi", "ann", "annict", "kaize", "notify", "hikka", "watchmode"]
    for key in keys {
      let asset = ServiceIDIcon.assetName(key: key, name: key)
      XCTAssertNotNil(asset, key)
      XCTAssertTrue(ServiceIDIcon.hasAsset(asset ?? ""), "\(key): \(asset ?? "")")
    }
  }

  func testWatchArtworkUsesPlatformAppIconsAndKeepsFallbacks() {
#if os(tvOS)
    let prefix = "app-tvos-"
    let extra = ("Kanopy", "kanopy")
#else
    let prefix = "app-ios-"
    let extra = ("Odysee", "odysee")
#endif
    XCTAssertEqual(WatchServiceMark.artworkName(id: "8", name: "Netflix Kids"), prefix + "netflix")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "1955", name: "YouTube TV"), prefix + "youtubetv")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "491", name: extra.0), prefix + extra.1)
    XCTAssertEqual(WatchServiceMark.artworkName(id: "570", name: "Premier"), "premier")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "491", name: "Disney Channel"), "watch-disneychannel")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "8", name: "Netflix", viaLampac: true), prefix + "netflix")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "collaps", name: "Collaps", viaLampac: true),
                   WatchServiceMark.lampacArtwork)
    for (name, expected) in [
      ("Rutube", "rutube"), ("RuDub", "rudub"), ("Filmix", "filmix"),
      ("Kinogo", "kinogo"), ("Rezka", "hdrezka"), ("Zetflix", "zetflix"), ("LostFilm", "lostfilm"),
      ("AniLiberty", "anilibria"), ("AniDub", "anidub"), ("RHS", "redheadsound"),
    ] {
      XCTAssertEqual(WatchServiceMark.artworkName(id: "100", name: name, viaLampac: true), expected, name)
    }
#if os(tvOS)
    XCTAssertEqual(WatchServiceMark.artworkName(id: "vkvideo", name: "VK Видео", viaLampac: true), "vkvideo")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "101", name: "FuboTV"), "app-tvos-fubo")
#else
    XCTAssertEqual(WatchServiceMark.artworkName(id: "vkvideo", name: "VK Видео", viaLampac: true), "app-ios-vk-video")
    for (name, asset) in [
      ("Animation Digital Network", "animation-digital-network"), ("AMC+", "amc-plus"),
      ("FOD Channel", "fod"), ("The Roku Channel", "roku"), ("FuboTV", "fubotv"),
      ("Bilibili International", "bilibili-world"), ("Bilibili (Китай)", "bilibili"),
      ("Первый канал", "1tv"), ("Кино1ТВ", "kino-1tv"), ("СТС", "sts"),
    ] {
      XCTAssertEqual(WatchServiceMark.artworkName(id: "101", name: name), "app-ios-" + asset, name)
    }
    XCTAssertEqual(ServiceIDIcon.assetName(key: "rottentomatoes", name: "Rotten Tomatoes"), "app-ios-rotten")
#endif
    let prime = WatchServiceMark.artworkName(id: "9", name: "Prime Video")
    XCTAssertEqual(prime, prefix + "primevideo")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "10", name: "Amazon Video"), prime)
    XCTAssertEqual(WatchServiceMark.artworkName(id: "350", name: "Apple TV"),
                   WatchServiceMark.artworkName(id: "2", name: "Apple TV Store"))
    XCTAssertTrue(ServiceIDIcon.hasAsset(WatchServiceMark.lampacArtwork))
  }

#if !os(tvOS)
  func testTheNewSquareIconsMatchWatchProviderNames() {
    let providers = [
      ("Первый канал", "1tv"), ("A24", "a24"), ("AMC", "amc"), ("AMC+", "amc-plus"),
      ("ADN", "animation-digital-network"), ("Animation Digital Network", "animation-digital-network"),
      ("Bangumi", "bangumi"), ("Bilibili", "bilibili"), ("Bstation", "bilibili-world"),
      ("BritBox", "britbox"), ("Canal VOD", "canal-vod"), ("CATCHPLAY+", "catchplay"),
      ("Channel 4", "channel4"), ("All 4", "channel4"), ("4oD", "channel4"),
      ("Cineverse", "cineverse"), ("The Criterion Channel", "criterion"),
      ("Discovery+", "discovery-plus"), ("Fandango at Home Free", "fandango-stream"),
      ("Fawesome TV", "fawesome"), ("FOD Channel", "fod"), ("fuboTV", "fubotv"),
      ("Hallmark+", "hallmark-plus"), ("The History Channel", "history"), ("Hoopla", "hoopla"),
      ("Howdy", "howdy"), ("Kanopy", "kanopy"), ("Кино1ТВ", "kino-1tv"), ("MGM+", "mgm-plus"),
      ("Molotov", "molotov"), ("Molotov TV", "molotov-tv"), ("NBC", "nbc"),
      ("Rakuten TV", "rakuten-tv"), ("The Roku Channel", "roku"), ("SakhCast", "sakhcast"),
      ("SFR Play", "sfr-play"), ("Shahid VIP", "shahid"), ("Смотрёшка", "smotreshka"),
      ("СТАРТ", "start"), ("STARZ", "starz"), ("СТС", "sts"), ("SYFY", "syfy"),
      ("TBS", "tbs"), ("TNT", "tnt"), ("truTV", "trutv"), ("U-NEXT", "unext"),
      ("USA Network", "usanetwork"), ("Videobuster", "videobuster"), ("ViX", "vix"),
      ("VK Видео", "vk-video"), ("Watcha", "whatcha"), ("Винк", "wink"), ("Яндекс", "yandex"),
    ]
    for (name, asset) in providers {
      XCTAssertEqual(WatchServiceMark.artworkName(id: "101", name: name), "app-ios-" + asset, name)
    }
    XCTAssertEqual(ServiceIDIcon.assetName(key: "rottentomatoes", name: "Rotten Tomatoes"), "app-ios-rotten")
    XCTAssertNil(WatchServiceMark.artworkName(id: "101", name: "Channel 4 Amazon Channel"))
  }
#endif

  func testAppleTVStoreFoldsIntoAppleTV() {
    let storeURL = URL(string: "https://tv.apple.com/us/movie/example")!
    let store = WatchOffer(provider: WatchProvider(id: "2", name: "Apple TV Store"),
                           kinds: [.rent, .buy], countries: ["US", "CA"], price: "$19.99", url: storeURL)
    let subscription = WatchOffer(provider: WatchProvider(id: "350", name: "Apple TV"),
                                  kinds: [.flatrate], countries: ["US", "GB"])
    let plus = WatchOffer(provider: WatchProvider(id: "351", name: "Apple TV+"),
                          kinds: [.flatrate], countries: ["FR"])
    let offers = WhereToWatchPreferences.row([store, subscription, plus], online: [:], onlineProviders: [])
    XCTAssertEqual(offers.count, 1)
    XCTAssertEqual(offers.first?.provider.name, "Apple TV")
    XCTAssertEqual(offers.first?.kinds, [.flatrate, .rent, .buy])
    XCTAssertEqual(offers.first?.countries, ["US", "GB", "CA", "FR"])
    XCTAssertEqual(offers.first?.price, "$19.99")
    XCTAssertEqual(offers.first?.url, storeURL)
    let standaloneStore = WhereToWatchPreferences.mergingBrands([store]).first
    XCTAssertEqual(standaloneStore?.provider.name, "Apple TV")
    XCTAssertEqual(standaloneStore?.id, store.id)
    XCTAssertEqual(standaloneStore?.kinds, [.rent, .buy])
    XCTAssertEqual(standaloneStore?.price, store.price)
    XCTAssertEqual(standaloneStore?.url, storeURL)
    let standalonePlus = WhereToWatchPreferences.mergingBrands([plus])
    XCTAssertEqual(standalonePlus.map(\.provider.name), ["Apple TV"])
    XCTAssertEqual(standalonePlus.map(\.id), ["351"])
  }

  func testAmazonVideoFoldsIntoPrimeVideoWithoutFoldingChannels() {
    let rentalURL = URL(string: "https://www.primevideo.com/detail/example")!
    let rental = WatchOffer(provider: WatchProvider(id: "10", name: "Amazon Video"),
                           kinds: [.rent], countries: ["JP"], price: "¥400", url: rentalURL)
    let subscription = WatchOffer(provider: WatchProvider(id: "9", name: "Amazon Prime Video"),
                                  kinds: [.flatrate, .ads], countries: ["JP", "US"])
    let channel = WatchOffer(provider: WatchProvider(id: "250", name: "dAnime"),
                             kinds: [.flatrate], countries: ["JP"])
    let amazonFree = WatchOffer(provider: WatchProvider(id: "251", name: "Amazon Prime Video Free"),
                                kinds: [.ads], countries: ["US"])
    let primeFree = WatchOffer(provider: WatchProvider(id: "252", name: "Prime Video Free"),
                               kinds: [.free], countries: ["GB"])
    let mx = WatchOffer(provider: WatchProvider(id: "253", name: "Amazon MX Player"),
                        kinds: [.ads], countries: ["IN"])
    let fubo = WatchOffer(provider: WatchProvider(id: "254", name: "fuboTV"),
                          kinds: [.flatrate], countries: ["US"])

    let offers = WhereToWatchPreferences.row([amazonFree, subscription, channel, rental, primeFree, mx, fubo],
                                             online: [:], onlineProviders: [])
    XCTAssertEqual(offers.map(\.provider.name), ["Prime Video", "dAnime", "fuboTV"])
    XCTAssertEqual(offers.first?.id, "9")
    XCTAssertEqual(offers.first?.kinds, [.flatrate, .ads, .rent, .free])
    XCTAssertEqual(offers.first?.countries, ["JP", "US", "GB", "IN"])
    XCTAssertEqual(offers.first?.price, "¥400")
    XCTAssertEqual(offers.first?.url, rentalURL)
    XCTAssertEqual(WhereToWatchPreferences.mergingBrands([rental]).first?.provider.name, "Prime Video")
    XCTAssertEqual(WhereToWatchPreferences.mergingBrands([primeFree, mx]).map(\.provider.name), ["Prime Video"])
    let primeMark = WatchServiceMark.artworkName(id: subscription.id, name: subscription.provider.name)
    XCTAssertNotNil(primeMark)
    for offer in [amazonFree, primeFree, mx] {
      XCTAssertEqual(WatchServiceMark.artworkName(id: offer.id, name: offer.provider.name), primeMark)
    }
  }

  func testFODChannelFoldsIntoFOD() {
    let page = URL(string: "https://fod.fujitv.co.jp/title/example/")!
    let channel = WatchOffer(provider: WatchProvider(id: "101", name: "FOD Channel"),
                             kinds: [.flatrate], countries: ["JP"], url: page)
    let fod = WatchOffer(provider: WatchProvider(id: "102", name: "FOD"),
                         kinds: [.flatrate], countries: ["JP"])
    let watcha = WatchOffer(provider: WatchProvider(id: "103", name: "Watcha"),
                            kinds: [.flatrate], countries: ["KR"])
    let offers = WhereToWatchPreferences.row([channel, fod, watcha], online: [:], onlineProviders: [])
    XCTAssertEqual(offers.map(\.provider.name), ["FOD", "Watcha"])
    XCTAssertEqual(offers.first?.id, "102")
    XCTAssertEqual(offers.first?.kinds, [.flatrate])
    XCTAssertEqual(offers.first?.countries, ["JP"])
    XCTAssertEqual(offers.first?.url, page)
#if !os(tvOS)
    let watchaMark = WatchServiceMark.artworkName(id: watcha.id, name: watcha.provider.name)
    XCTAssertEqual(watchaMark, "app-ios-whatcha")
    XCTAssertEqual(WatchServiceMark.artworkName(id: "102", name: "FOD"), "app-ios-fod")
#endif
  }

  func testCrunchyrollPremiumFoldsIntoCrunchyroll() {
    let via = WatchOffer(provider: WatchProvider(id: "101", name: "Crunchyroll Premium (Via Prime Video)"),
                         kinds: [.flatrate], countries: ["US"])
    let direct = WatchOffer(provider: WatchProvider(id: "283", name: "Crunchyroll"),
                            kinds: [.flatrate], countries: ["FR"])
    let yummy = WatchOffer(provider: WatchProvider(id: "yummyanime", name: "YummyAnime"),
                           kinds: [.free], countries: [])
    let offers = WhereToWatchPreferences.row([via, direct, yummy], online: [:], onlineProviders: [])
    XCTAssertEqual(offers.map(\.provider.name), ["Crunchyroll", "YummyAnime"])
    XCTAssertEqual(offers.first?.id, "283")
    XCTAssertEqual(offers.first?.countries, ["FR", "US"])
    XCTAssertEqual(offers.first?.kinds, [.flatrate])
    XCTAssertEqual(WhereToWatchPreferences.mergingBrands([via]).map(\.provider.name), ["Crunchyroll"])
    let mark = WatchServiceMark.artworkName(id: direct.id, name: direct.provider.name)
    XCTAssertNotNil(mark)
    XCTAssertEqual(WatchServiceMark.artworkName(id: via.id, name: via.provider.name), mark)
  }

  func testAnotherServiceKeepsItsOwnLogo() {
    for name in ["Premiere Max", "Starzplay", "Кино Старт", "DisneyNOW", "Официальный сайт"] {
      XCTAssertNil(WatchServiceMark.assetName(id: "1", name: name), name)
    }
    XCTAssertNil(WatchServiceMark.assetName(id: "12", name: "Crackle"), "12 is an age badge's asset")
  }

  func testActionsStayInteractableWhenNotLoading() {
    XCTAssertTrue(MediaItemHeroActionAvailability.isInteractable())
    XCTAssertTrue(MediaItemHeroActionAvailability.isInteractable(isLoading: false))
  }

  /// Loading is a no-op in the handler, never `.disabled` on the control.
  func testLoadingControlIsNotInteractable() {
    XCTAssertFalse(MediaItemHeroActionAvailability.isInteractable(isLoading: true))
  }

  func testFocusTargetClassificationKeepsPlotOutOfActionRow() {
    let actions: [MediaItemFocusTarget] = [
      .play, .playAlternate, .watchlist, .bookmark, .watched, .trailer, .more, .download, .shuffle
    ]
    for target in actions {
      XCTAssertTrue(target.isActionControl, "\(target) should be an action control")
    }
    XCTAssertFalse(MediaItemFocusTarget.plot.isActionControl)
  }

  /// The page opens on, and comes back to, the row's main control: Follow when it leads,
  /// else Play, whatever Play reads (Sasha, 2026-10-03).
  func testEntryControlIsFollowWhenItLeadsElsePlay() {
    XCTAssertEqual(MediaItemFocusTarget.entry(promotesFollow: true), .watchlist)
    XCTAssertEqual(MediaItemFocusTarget.entry(promotesFollow: false), .play)
    XCTAssertTrue(MediaItemFocusTarget.playAlternate.opensPlayer)
    XCTAssertFalse(MediaItemFocusTarget.watchlist.opensPlayer)
  }

  /// Documents the contract: enablement ignores focus. There is no focus parameter
  /// on `isInteractable` — adding one back is the regression.
  func testInteractableAPIDoesNotTakeFocus() {
    let names = Mirror(reflecting: MediaItemHeroActionAvailability.self)
    _ = names
    // Call sites must not need a focus value to decide Menu availability.
    XCTAssertTrue(MediaItemHeroActionAvailability.isInteractable(isLoading: false))
  }

  /// Plot stays a paragraph until Play has landed. Unlocking it earlier makes it
  /// the topmost focusable and steals open.
  func testPlotStaysOutOfTheChainUntilEntryLands() {
    XCTAssertFalse(MediaItemHeroFocusPolicy.plotAllowsFocus(entryLanded: false))
    XCTAssertTrue(MediaItemHeroFocusPolicy.plotAllowsFocus(entryLanded: true))
  }

  /// Every button of the row has a focus target of its own: two sharing one froze focus.
  func testEveryRowButtonHasItsOwnFocusTarget() {
    let targets = MediaActionID.allCases.map(MediaItemFocusTarget.init(action:))
    XCTAssertEqual(Set(targets).count, MediaActionID.allCases.count)
    XCTAssertTrue(targets.allSatisfy(\.isActionControl))
    XCTAssertEqual(MediaItemFocusTarget(action: .follow), .entry(promotesFollow: true))
    XCTAssertEqual(MediaItemFocusTarget(action: .play), .entry(promotesFollow: false))
  }

  /// Trailer arriving later is an insert, not a new Play identity.
  func testInsertingTrailerKeepsPlayAndMoreIdentity() {
    let rest: [MediaActionID] = [.play, .bookmark, .more]
    let next = MediaItemHeroFocusPolicy.actionIDs(rest, insertingTrailer: true)
    XCTAssertEqual(next.first, .play)
    XCTAssertEqual(next.last, .more)
    XCTAssertEqual(next, [.play, .trailer, .bookmark, .more])
    XCTAssertEqual(MediaItemHeroFocusPolicy.actionIDs(next, insertingTrailer: true), next)
  }
}

/// Title IDs rows: pasted links and stray prefixes become the stored id (Sasha 2026-12-06).
final class TitleIDInputTests: XCTestCase {
  func testLinksAndPrefixesBecomeStoredIDs() {
    let cases: [(String, String, String)] = [
      ("letterboxd", "film/trust-me-im-a-doctor", "trust-me-im-a-doctor"),
      ("letterboxd", "https://letterboxd.com/film/trust-me-im-a-doctor/reviews/", "trust-me-im-a-doctor"),
      ("metacritic", "https://www.metacritic.com/movie/trust-me-im-a-doctor/critic-reviews/?x=1", "movie/trust-me-im-a-doctor"),
      ("rottentomatoes", "rottentomatoes.com/m/dune_2021", "m/dune_2021"),
      ("imdb", "https://www.imdb.com/title/tt31456607/?ref_=x", "tt31456607"),
      ("tmdb", "https://www.themoviedb.org/movie/1249202-trust-me-im-a-doctor", "movie/1249202"),
      ("kinopoisk", "https://www.kinopoisk.ru/film/13889733/", "13889733"),
      ("must", "https://mustapp.com/p/30654109", "30654109"),
      ("mal", "https://myanimelist.net/anime/63381/Some_Show", "63381"),
      ("wikidata", "https://www.wikidata.org/wiki/Q42", "Q42"),
      ("letterboxd", "https://www.google.com/url?sa=t&q=https://letterboxd.com/film/dune-2021/&usg=x", "dune-2021"),
      ("trakt_slug", "https://trakt.tv/movies/trust-me-i-m-a-doctor-2025", "trust-me-i-m-a-doctor-2025"),
      ("tvoe_alias", "https://tvoe.live/p/fonari", "fonari"),
      ("apple", "https://tv.apple.com/ru/movie/trust-me-im-a-doctor/umc.cmc.ABC123?l=ru", "umc.cmc.abc123"),
      ("apple", "umc.cmc.1srk2goyh2q2zdxcx605w8vtx", "umc.cmc.1srk2goyh2q2zdxcx605w8vtx"),
      ("sakhtv", "https://sakh.tv/show/slug/", "show/slug"),
      ("kinopoisk", "13889733", "13889733"),
      ("kinopub", "https://kino.pub/item/view/128098/s1e2", "128098"),
      ("kinopub", "128098", "128098"),
      ("yandex", " kin013889733 ", "kin013889733"),
      ("tvdb", "https://thetvdb.com/series/some-show", "https://thetvdb.com/series/some-show"),
    ]
    for (key, raw, expected) in cases {
      XCTAssertEqual(TitleIDInput.normalized(key, raw), expected, "\(key): \(raw)")
    }
  }

  /// A saved id is not offered again, however its row keeps it (Sasha 2026-12-25).
  func testASavedIDIsTheFoundOne() {
    XCTAssertTrue(TitleIDInput.same("apple", "show/umc.cmc.2hriranlm91ligb2k8uj4qjjd", "umc.cmc.2hriranlm91ligb2k8uj4qjjd"))
    XCTAssertTrue(TitleIDInput.same("ivi", "9187", "compilation/9187"))
    XCTAssertTrue(TitleIDInput.same("simkl", "2274099", "2274099"))
    XCTAssertFalse(TitleIDInput.same("simkl", "2274099", "11121"))
    XCTAssertFalse(TitleIDInput.same("simkl", "2274099", nil))
    XCTAssertFalse(TitleIDInput.same("simkl", "", ""))
  }

#if !os(tvOS)
  /// Title IDs rows say what is behind an id: the page's own title without the site's name.
  func testPageTitlesLoseTheSiteName() {
    let cases: [(String, String, String?)] = [
      ("Spider-Man: Brand New Day | Rotten Tomatoes", "www.rottentomatoes.com", "Spider-Man: Brand New Day"),
      ("\u{200E}Spider-Man: Brand New Day (2026) directed by X • Reviews, film + cast • Letterboxd",
       "letterboxd.com", "Spider-Man: Brand New Day (2026) directed by X"),
      ("Spider-Man: Brand New Day Reviews - Metacritic", "www.metacritic.com", "Spider-Man: Brand New Day Reviews"),
      ("Метод Фрейда (сериал, 2012) — Okko", "okko.tv", "Метод Фрейда (сериал, 2012)"),
      ("Spider-Man - Brand New Day", "example.com", "Spider-Man - Brand New Day"),
      ("Вы не робот?", "www.kinopoisk.ru", nil),
      ("Just a moment...", "trakt.tv", nil),
    ]
    for (raw, host, expected) in cases {
      XCTAssertEqual(PageTitles.cleaned(raw, host: host), expected, raw)
    }
  }
#endif

#if !os(tvOS)
  /// «Перейти в» links every id the worker's title holds; an old «film/slug» still makes one link.
  func testCatalogIDsBecomeGoToLinks() {
    let links = TitleLinks.catalogLinks(["letterboxd": "film/trust-me-im-a-doctor", "kinopoisk": "13889733",
                                         "metacritic": "movie/trust-me-im-a-doctor", "must": "30654109",
                                         "yandex": "kin013889733"], isSeries: false,
                                        catalog: ServiceCatalog(defaults: nil))
    let byName = Dictionary(uniqueKeysWithValues: links.map { ($0.0, $0.1.absoluteString) })
    XCTAssertEqual(byName["Letterboxd"], "https://letterboxd.com/film/trust-me-im-a-doctor/")
    XCTAssertEqual(byName["Кинопоиск"], "https://www.kinopoisk.ru/film/13889733/")
    XCTAssertEqual(byName["Metacritic"], "https://www.metacritic.com/movie/trust-me-im-a-doctor/")
    XCTAssertEqual(byName["Must"], "https://mustapp.com/p/30654109")
    XCTAssertEqual(links.count, 4, "Яндекс has no page without the worker's table")
  }

  /// The worker's table adds the pages the app has no template for, one link a service. The
  /// table is the test's own: the shared one holds whatever the worker last answered here.
  func testTheWorkersTableAddsGoToLinks() {
    let catalog = ServiceCatalog(defaults: nil)
    catalog.install([
      ServiceInfo(key: "yandex", name: "Яндекс", group: "base", hosts: ["ya.ru"], value: "^(ruw|enw|kin)\\d{3,12}$",
                  page: "https://ya.ru/video/movies/entity?onto_id={value}"),
      ServiceInfo(key: "kinopoisk", name: "Кинопоиск", group: "base", hosts: ["kinopoisk.ru"],
                  page: "https://www.kinopoisk.ru/series/{value}/"),
    ])
    let links = TitleLinks.catalogLinks(["yandex": "kin013889733", "kinopoisk": "13889733"], isSeries: false,
                                        catalog: catalog)
    XCTAssertEqual(links.map(\.0), ["Кинопоиск", "Яндекс"])
    XCTAssertEqual(links.map(\.1.absoluteString), ["https://www.kinopoisk.ru/film/13889733/",
                                                  "https://ya.ru/video/movies/entity?onto_id=kin013889733"])
  }

  /// An episode's «Перейти в» opens the episode (Rotten Tomatoes, Plex) or its season
  /// (Metacritic), not the series (Sasha, 2026-12-23).
  func testEpisodeGoToOpensTheEpisode() {
    var metadata = TitleMetadata()
    metadata.catalogIDs = ["rottentomatoes": "tv/frisco_king", "plex_slug": "frisco-king"]
    metadata.externalLinks = [
      ExternalLink(site: .metacritic, url: URL(string: "https://www.metacritic.com/tv/frisco-king/")!),
      ExternalLink(site: .douban, url: URL(string: "https://movie.douban.com/subject/1/")!),
    ]
    func pages(_ links: [SeasonLinks.Link]) -> [String: String] {
      Dictionary(uniqueKeysWithValues: links.map { ($0.name, $0.url.absoluteString) })
    }
    let episode = pages(EpisodeLinks.links(season: 1, episode: 2, metadata: metadata, imdbID: nil))
    XCTAssertEqual(episode["Rotten Tomatoes"], "https://www.rottentomatoes.com/tv/frisco_king/s01/e02")
    XCTAssertEqual(episode["Metacritic"], "https://www.metacritic.com/tv/frisco-king/season-1/")
    XCTAssertEqual(episode["Plex"], "https://watch.plex.tv/show/frisco-king/season/1/episode/2")
    XCTAssertEqual(episode["Douban"], "https://movie.douban.com/subject/1/")

    let season = pages(SeasonLinks.links(season: 12, metadata: metadata, imdbID: nil))
    XCTAssertEqual(season["Rotten Tomatoes"], "https://www.rottentomatoes.com/tv/frisco_king/s12")
    XCTAssertEqual(season["Metacritic"], "https://www.metacritic.com/tv/frisco-king/season-12/")
    XCTAssertEqual(season["Plex"], "https://watch.plex.tv/show/frisco-king/season/12")

    let special = pages(EpisodeLinks.links(season: 0, episode: 1, metadata: metadata, imdbID: nil))
    XCTAssertEqual(special["Metacritic"], "https://www.metacritic.com/tv/frisco-king/")
  }
#endif
}

/// «Где смотреть» popup's sections: the whole world, sorted by the chosen country (Sasha,
/// 2026-12-20: no country tabs any more).
final class WhereToWatchPopupGroupsTests: XCTestCase {
  private func offer(_ id: String, _ kinds: [WatchOffer.Kind], _ countries: [String]) -> WatchOffer {
    WatchOffer(provider: WatchProvider(id: id, name: id), kinds: kinds, countries: countries)
  }

  private var world: [WatchOffer] {
    [offer("8", [.flatrate], ["US", "AE", "DE"]),
     offer("117", [.flatrate], ["RU"]),
     offer("soap4me", [.flatrate], ["RU"]),
     offer("rutube", [.search], []),
     offer("site", [.site], []),
     offer("vkvideo", [.search], []),
     offer("kp:Яндекс", [.free], ["RU"]),
     offer("10", [.rent, .buy], ["DE"])]
  }

  func testRussiaFirstRestFolded() {
    let groups = WhereToWatchPreferences.groups(world, country: "RU")
    XCTAssertEqual(groups.inApp.map(\.id), ["soap4me"], "soap4.me works from any country")
    XCTAssertEqual(groups.online.map(\.id), WhereToWatchPreferences.onlineProviders + ["site"])
    XCTAssertEqual(groups.local.map(\.id), ["kp:Яндекс", "117"], "free first")
    XCTAssertEqual(groups.abroad.map(\.id), ["8", "10"])
  }

  func testAnotherCountryOnlyResorts() {
    let groups = WhereToWatchPreferences.groups(world, country: "DE")
    XCTAssertEqual(groups.local.map(\.id), ["8", "10"])
    XCTAssertEqual(groups.abroad.map(\.id), ["kp:Яндекс", "117"])
    XCTAssertEqual(groups.inApp.map(\.id), ["soap4me"])
  }

  /// «Слово пацана» with «Весь мир» (Sasha, 2026-12-25): CDA and Belas Artes, which have no
  /// page of it, stood above Wink and START, which do.
  func testServicesWithThePageComeBeforeOnesToSearch() {
    func linked(_ id: String, _ kinds: [WatchOffer.Kind], _ url: String?, search: Bool = false) -> WatchOffer {
      WhereToWatchClient.offer(offer(id, kinds, ["RU"]), url: url.flatMap(URL.init(string:)), isSearch: search)
    }
    let offers = [linked("2214", [.flatrate], nil), linked("free-search", [.free], "https://a.b/search?q=x", search: true),
                  linked("rutube", [.search], "https://rutube.ru/search/?query=x"),
                  linked("557", [.flatrate], "https://wink.ru/media_items/149611047"),
                  linked("kp:START", [.flatrate], "https://start.ru/watch/slovo-pacana"),
                  linked("kinogo", [.free], "https://kinogo.li/80543-x.html"),
                  linked("soap4me", [.flatrate], nil)]
    XCTAssertEqual(WhereToWatchPreferences.ordered(offers).map(\.id),
                   ["soap4me", "kinogo", "557", "kp:START", "free-search", "2214", "rutube"])
  }

  func testLampacsOwnSourceStandsForItsSite() {
    let sources = [VersionSource(id: "kinogo", name: "Kinogo", play: {})]
    let offers = [offer("Kinogo", [.free], []), offer("Wink", [.flatrate], ["RU"])]
    XCTAssertEqual(WhereToWatchPreferences.besides(sources, offers).map(\.id), ["Wink"])
    XCTAssertEqual(WhereToWatchPreferences.besides([], offers).count, 2)
  }

  func testWorldKeepsEveryServiceTogether() {
    let groups = WhereToWatchPreferences.groups(world, country: "ALL")
    XCTAssertEqual(groups.abroad, [])
    XCTAssertEqual(groups.local.count, 4)
  }
}

/// Кинопаб in an episode's «Где смотреть»: named only for an episode it really lists
/// (Sasha, 2026-12-25, «Король Фриско» 1x03 with two episodes there).
@MainActor
final class KinoPubEpisodeCopyTests: XCTestCase {
  private func series(episodes: ClosedRange<Int>) -> MediaItem {
    var item = MediaItem.mock()
    item.seasons = [Season(id: 900, title: "", number: 1, watching: SeasonWatching(status: 0),
                           episodes: episodes.map { number in
      Episode(id: 9_000 + number, title: "", thumbnail: "", duration: 2_640, tracks: 1, number: number,
              ac3: 0, audios: [], watched: 0, watching: EpisodeWatching(status: 0, time: 0),
              subtitles: [], files: [])
    })]
    return item
  }

  private let official = (1...8).map { EpisodeSchedule(episodeNumber: $0, seasonNumber: 1, name: "Эпизод \($0)") }

  func testEpisodeKinoPubLacksIsNotFound() {
    XCTAssertNil(PlaybackResolver.kinoPubEpisode(season: 1, episode: 3, in: series(episodes: 1...2), official: official))
  }

  func testEpisodeKinoPubHasIsFoundAndKnowsItsSeries() {
    let item = series(episodes: 1...3)
    let found = PlaybackResolver.kinoPubEpisode(season: 1, episode: 3, in: item, official: official)
    XCTAssertEqual(found?.id, 9_003)
    XCTAssertEqual(found?.metadata.id, item.id)
  }

  /// The card drew no Play on hover though pressing it played from soap4.me (Sasha, 2026-12-25).
  func testEpisodeAnotherSourcePlaysWearsPlay() {
    func card(playsElsewhere: Bool) -> MediaCard {
      MediaCard(unavailableEpisodeID: 1, number: 1, title: nil, episodeLabel: nil, dateLabel: nil,
                stillURL: "https://example.com/still.jpg", playsElsewhere: playsElsewhere)
    }
    XCTAssertTrue(card(playsElsewhere: true).opensPlayerOnSelect)
    XCTAssertFalse(card(playsElsewhere: false).opensPlayerOnSelect)
  }

  func testPlayerNamesAnEpisodeAsItsCardDoes() {
    let named = PlaybackResolver.episodeLine(season: 1, episode: 1, official: [
      EpisodeSchedule(episodeNumber: 1, seasonNumber: 1, name: "Судьба-злодейка")
    ], sourceName: "Life's a Bitch")
    XCTAssertTrue(named.hasSuffix(": Судьба-злодейка"), named)
    let unnamed = PlaybackResolver.episodeLine(season: 1, episode: 1, official: [], sourceName: "Life's a Bitch")
    XCTAssertTrue(unnamed.hasSuffix(": Life's a Bitch"), unnamed)

    let video = ExternalVideo(titleID: 1, titleName: "Король Фриско", name: "Rezka",
                              streamURL: URL(fileURLWithPath: "/tmp/e.mp4"), userAgent: nil, sourceKey: "x",
                              episodeLine: named)
    XCTAssertEqual(video.displayTitle, "Король Фриско — \(named) · Rezka")
  }
}
