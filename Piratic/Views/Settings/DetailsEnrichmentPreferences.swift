//
//  DetailsEnrichmentPreferences.swift
//  Piratic
//
//  Settings › Details: master metadata fetch, per-item switches, spoilers.
//  Sources rows deep-link to Integrations; they are not a second integrations catalog.
//

import Foundation
import Integrations
import Observation
import PiraticMedia
import PiraticMetadata
import PiraticUI

enum DetailsEnrichmentPreferences {
  static let metadataFetchingKey = "settings.details.metadataFetching"
  static let paneKey = "settings.details.enrichmentPane"

  // Read by `EpisodeSpoilers` (PiraticUI): episode names, synopses and stills.
  static let hideDescriptionsKey = EpisodeSpoilers.hideDescriptionsKey
  static let hideTitlesKey = EpisodeSpoilers.hideTitlesKey
  static let blurPreviewsKey = EpisodeSpoilers.blurPreviewsKey

  /// On by default — enrichment is the normal path.
  static var metadataFetchingEnabled: Bool {
    UserDefaults.standard.object(forKey: metadataFetchingKey) as? Bool ?? true
  }

  /// Settings › Details › Characters: an animated title's characters rail, and a
  /// series' cast drawn in their roles (on by default).
  static var isCharactersEnabled: Bool {
    UserDefaults.standard.object(forKey: DetailsEnrichmentItem.characters.enabledKey) as? Bool ?? true
  }

  static var hideDescriptions: Bool {
    UserDefaults.standard.object(forKey: hideDescriptionsKey) as? Bool ?? false
  }

  static var hideTitles: Bool {
    UserDefaults.standard.object(forKey: hideTitlesKey) as? Bool ?? false
  }

  static var blurPreviews: Bool {
    UserDefaults.standard.object(forKey: blurPreviewsKey) as? Bool ?? false
  }

  static func isItemEnabled(_ item: DetailsEnrichmentItem) -> Bool {
    UserDefaults.standard.object(forKey: item.enabledKey) as? Bool ?? true
  }

  enum Pane: String, CaseIterable, Identifiable {
    case items
    case sources

    var id: String { rawValue }

    var titleKey: String {
      switch self {
      case .items: return "Items"
      case .sources: return "Sources"
      }
    }
  }
}

/// One enrichment surface on the title page (image kind or info block).
enum DetailsEnrichmentItem: String, CaseIterable, Identifiable, Hashable {
  // Images
  case posters
  case thumbnails
  case covers
  case backdrops
  case logos
  // Info
  case skipTimings
  case ratings
  case reviews
  case whereToWatch
  case castAndTeam
  case characters
  case airDate
  case episodes
  case seasons
  case specials
  case photos
  case videos
  case studios
  case lists
  case awards
  case sensitiveContent
  case counters
  case releaseDate
  case trivia
  case boxOffice

  var id: String { rawValue }

  var enabledKey: String { "settings.details.item.\(rawValue).enabled" }

  enum Group {
    case images
    case info
  }

  var group: Group {
    switch self {
    case .posters, .thumbnails, .covers, .backdrops, .logos: return .images
    default: return .info
    }
  }

  var titleKey: String {
    switch self {
    case .posters: return "Posters"
    case .thumbnails: return "Thumbnails"
    case .covers: return "Covers"
    case .backdrops: return "Backdrops"
    case .logos: return "Logos"
    case .skipTimings: return "Skip timings"
    case .ratings: return "Ratings"
    case .reviews: return "Reviews"
    case .whereToWatch: return "MediaItem_WhereToWatch"
    case .castAndTeam: return "Cast & Team"
    case .characters: return "Characters"
    case .airDate: return "Air Date"
    case .episodes: return "Episodes"
    case .seasons: return "Seasons"
    case .specials: return "Specials"
    case .photos: return "Stills"
    case .videos: return "Videos"
    case .studios: return "Studios"
    case .lists: return "Lists"
    case .awards: return "Awards"
    case .sensitiveContent: return "MediaItem_SensitiveContent"
    case .counters: return "Counters"
    case .releaseDate: return "Release date"
    case .trivia: return "Trivia"
    case .boxOffice: return "Box office"
    }
  }

  var systemImage: String {
    switch self {
    case .posters: return "rectangle.portrait.fill"
    case .thumbnails: return "rectangle.fill"
    case .covers: return "book.closed.fill"
    case .backdrops: return "photo.fill"
    case .logos: return "textformat"
    case .skipTimings: return "forward.fill"
    case .ratings: return "star.fill"
    case .reviews: return "text.bubble.fill"
    case .whereToWatch: return "play.tv.fill"
    case .castAndTeam: return "person.3.fill"
    case .characters: return "theatermasks.fill"
    case .airDate: return "calendar"
    case .episodes: return "play.rectangle.fill"
    case .seasons: return "square.stack.3d.up.fill"
    case .specials: return "sparkles.tv.fill"
    case .photos: return "photo.on.rectangle.angled"
    case .videos: return "film.fill"
    case .studios: return "building.2.fill"
    case .lists: return "list.bullet.rectangle.fill"
    case .awards: return "trophy.fill"
    case .sensitiveContent: return "exclamationmark.bubble.fill"
    case .counters: return "number"
    case .releaseDate: return "calendar.badge.clock"
    case .trivia: return "lightbulb.fill"
    case .boxOffice: return "banknote.fill"
    }
  }

  /// Optional Integration to hint / open for deeper setup.
  var relatedIntegration: Integration? {
    switch self {
    case .posters, .thumbnails, .covers, .backdrops, .logos, .photos, .videos,
         .episodes, .seasons, .specials, .airDate, .releaseDate, .studios, .lists:
      return .tmdb
    case .characters:
      return .tvdb
    case .ratings, .reviews, .castAndTeam, .trivia, .boxOffice, .awards, .counters:
      return .kinopoisk
    case .skipTimings:
      return .skipDB
    case .whereToWatch, .sensitiveContent:
      return nil
    }
  }

  var footerKey: String {
    switch self {
    case .videos:
      return "Trailers, teasers, behind the scenes, featurettes."
    case .lists:
      return "Collections and categories from metadata sources."
    case .skipTimings:
      return "Intro, recap and credits markers used by Skip."
    case .whereToWatch:
      return "Settings_WhereToWatch_Footer"
    case .sensitiveContent:
      return "Settings_SensitiveTopics_Footer"
    default:
      return "Fetched for the title page when metadata is on."
    }
  }

  static var imageItems: [DetailsEnrichmentItem] {
    [.posters, .thumbnails, .covers, .backdrops, .logos]
  }

  /// Title-page order: playable rails, then Ratings → … → Skip (player).
  static var infoItems: [DetailsEnrichmentItem] {
    [
      .episodes, .seasons, .specials,
      .ratings, .reviews, .whereToWatch, .castAndTeam, .characters,
      .photos, .trivia, .lists, .videos,
      .studios, .awards, .sensitiveContent, .boxOffice, .counters,
      .airDate, .releaseDate, .skipTimings,
    ]
  }
}

/// Integrations listed under Details › Sources — detail-oriented hints into Integrations.
enum DetailsEnrichmentSource {
  static var rows: [Integration] {
    Integration.available.filter(\.isDetailsSource)
  }
}

/// «Темы, которые меня волнуют» (Sasha, 2026-11-29: «сделать настройкой выбор какие
/// интересуют конкретно тебя… помечали бы их в начале и остальные скрывали»): Does the Dog
/// Die? topic ids. The sensitive-scenes card puts the ones a title has first, marked, and
/// folds the rest into «ещё N» — never hides that they are there.
enum SensitiveTopicsPreferences {
  static let watchedKey = "settings.details.sensitiveTopics.watched"

  static var isEnabled: Bool { DetailsEnrichmentPreferences.isItemEnabled(.sensitiveContent) }

  /// DTDD's group names («Animals», «Mental»…) in the viewer's language, for the picker.
  static func groupName(_ group: String) -> String {
    guard !group.isEmpty else { return "—" }
    guard Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true else { return group }
    let key = group.lowercased()
    let names: [(String, String)] = [
      ("animal", "Животные"), ("mental", "Психика"), ("death", "Смерть"), ("discrimination", "Дискриминация"),
      ("violence", "Насилие"), ("sex", "Секс"), ("medical", "Медицина"), ("health", "Здоровье"),
      ("child", "Дети"), ("bab", "Дети"), ("bodily", "Тело"), ("gore", "Кровь и увечья"), ("phobia", "Фобии"),
      ("sensory", "Ощущения"), ("disturbing", "Тяжёлые сцены"), ("relationship", "Отношения"),
      ("religio", "Религия"), ("substance", "Вещества"), ("drug", "Вещества"), ("spoiler", "Спойлеры"),
      ("other", "Другое"), ("misc", "Другое"),
    ]
    return names.first { key.contains($0.0) }?.1 ?? group
  }

  static var watched: Set<Int> {
    get { Set((UserDefaults.standard.array(forKey: watchedKey) as? [Int]) ?? []) }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: watchedKey) }
  }
}

/// «Где смотреть»: which country's services, and which of them (Sasha, 2026-11-29: «по
/// умолчанию Россия, в настройках можно выбрать»; «сервисы с галочками … по умолчанию все
/// выбраны»). He watches through a VPN, so any country — or all of them — is a real choice.
/// The search engine a link opens when we hold no id on a service and the service has no search
/// of its own: `site:host name year original` (Sasha, 2026-12-19: «дефолтная поисковая система из
/// настроек»). Google by default (Sasha, 2026-12-25: «вести на гугл с названием сайта»).
enum SearchEnginePreferences {
  static let key = "settings.searchEngine"
  static let defaultEngine = WebSearchEngine.google

  static var engine: WebSearchEngine {
    get { UserDefaults.standard.string(forKey: key).flatMap(WebSearchEngine.init(rawValue:)) ?? defaultEngine }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
  }
}

/// «Где смотреть» popup's sections (`WhereToWatchPreferences.groups`).
struct WhereToWatchGroups: Equatable {
  var inApp: [WatchOffer] = []
  var online: [WatchOffer] = []
  var local: [WatchOffer] = []
  var abroad: [WatchOffer] = []
}

enum WhereToWatchPreferences {
  static let countryKey = "settings.whereToWatch.country"
  /// How the title page draws «Где смотреть»: cards with a line, or app icons with names
  /// (Sasha 2026-12-23, an option beside the cards).
  static let styleKey = "settings.whereToWatch.style"
  enum Style: String, CaseIterable { case cards, icons }
  /// The services the viewer unticked. Unticked, not ticked: a service that appears later is on.
  static let hiddenProvidersKey = "settings.whereToWatch.hiddenProviders"
  static let allCountries = "ALL"
  static let defaultCountry = "RU"

  static var isEnabled: Bool { DetailsEnrichmentPreferences.isItemEnabled(.whereToWatch) }

  /// Services our own player plays (soap4.me, through the worker): first on the block, their
  /// card leads to signing in here, not to their site (Sasha, 2026-11-29/30).
  static let inAppProviders = Set((PlaybackSources.servers + PlaybackSources.services.filter { !$0.isFoundByName }).map(\.id)
    + [WatchOffer.lampac.provider.id])

  /// Filmix with a link is only its page, saved in Title IDs: nothing there plays here (the
  /// row that plays has none), so it stands among the sites.
  static func isInApp(_ offer: WatchOffer) -> Bool {
    inAppProviders.contains(offer.provider.id) && !isFilmixPage(offer) && !offer.isComing
  }

  static func isFilmixPage(_ offer: WatchOffer) -> Bool {
    offer.provider.id == WatchOffer.filmix.provider.id && offer.url != nil
  }

  /// The block's order (Sasha, 2026-11-30: «в начало такое надо … как и бесплатные»): what plays
  /// in Piratic, then the services with the title's page, then the ones we can only search
  /// (Sasha, 2026-12-25: «сортировать … по наличию ссылки»: Poland's CDA stood above Wink and
  /// START, which have the page); free and with ads first in each, else as the worker ranked
  /// them; Rutube's and VK Видео's plain searches last.
  static func ordered(_ offers: [WatchOffer]) -> [WatchOffer] {
    let offers = mergingBrands(offers)
    func rank(_ offer: WatchOffer) -> Int {
      if isInApp(offer) { return 0 }
      if offer.kinds == [.search] || offer.kinds == [.site] { return 6 }
      // Nothing to watch there yet: after every service that has it.
      if offer.isComing { return 5 }
      let isFree = offer.kinds.first == .free || offer.kinds.first == .ads
      return (offer.hasPage ? 1 : 3) + (isFree ? 0 : 1)
    }
    return offers.enumerated()
      .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
      .map(\.element)
  }

  /// One service under two names: Kinopoisk lists a channel's paid cinema as «Кино1ТВ · Первый
  /// канал» beside the channel's own free «Первый канал» (Sasha 2026-12-22: «это одно и то
  /// же»). The «… · Name» row folds into «Name»: one row, its ways in joined (free first), the
  /// channel's own link, the logo whichever has one.
  static func mergingBrands(_ offered: [WatchOffer]) -> [WatchOffer] {
    let apple = mergingFamily(offered, name: "Apple TV", aliases: ["apple tv", "apple tv+", "apple tv plus"],
                              additionalNames: ["apple tv store"], foldsAdditionalAlone: true)
    let prime = mergingFamily(apple, name: "Prime Video", aliases: ["prime video", "amazon prime video"],
                              additionalNames: ["amazon video", "prime video free", "amazon prime video free", "amazon mx player"],
                              foldsAdditionalAlone: true)
    let fod = mergingFamily(prime, name: "FOD", aliases: ["fod", "fod channel"], additionalNames: [])
    let crunchyrollNames = fod.map { $0.provider.name.lowercased() }
      .filter { $0.hasPrefix("crunchyroll premium (via ") }
    let offers = mergingFamily(fod, name: "Crunchyroll", aliases: ["crunchyroll"],
                              additionalNames: Set(crunchyrollNames + ["crunchyroll premium", "crunchyroll amazon channel"]),
                              foldsAdditionalAlone: true)
    func primaryName(for name: String) -> String? {
      guard let dot = name.range(of: " · ") else { return nil }
      return String(name[dot.upperBound...])
    }

    var result = offers
    for offer in offers {
      guard let brand = primaryName(for: offer.provider.name),
            let target = result.firstIndex(where: { $0.provider.name.caseInsensitiveCompare(brand) == .orderedSame })
      else { continue }
      result[target] = mergedBrand(result[target], with: offer)
    }
    return result.filter { offer in
      guard let brand = primaryName(for: offer.provider.name) else { return true }
      return !offers.contains { $0.provider.name.caseInsensitiveCompare(brand) == .orderedSame }
    }
  }

  private static func mergingFamily(_ offers: [WatchOffer], name: String, aliases: Set<String>,
                                    additionalNames: Set<String>, foldsAdditionalAlone: Bool = false) -> [WatchOffer] {
    let subscriptions = offers.indices.filter { aliases.contains(offers[$0].provider.name.lowercased()) }
    let additional = offers.indices.filter { additionalNames.contains(offers[$0].provider.name.lowercased()) }
    guard let primary = subscriptions.first(where: { offers[$0].provider.name.caseInsensitiveCompare(name) == .orderedSame })
      ?? subscriptions.first ?? (foldsAdditionalAlone ? additional.first : nil) else { return offers }

    let family = Set(subscriptions + additional)
    let combined = offers.indices.filter { family.contains($0) && $0 != primary }
      .reduce(mergedBrand(offers[primary], name: name)) { combined, index in
        mergedBrand(combined, with: offers[index])
      }
    return offers.indices.compactMap { index in
      if index == primary { return combined }
      return family.contains(index) ? nil : offers[index]
    }
  }

  private static func mergedBrand(_ base: WatchOffer, with additional: WatchOffer? = nil, name: String? = nil) -> WatchOffer {
    let offer = additional ?? base
    let kinds = base.kinds + offer.kinds.filter { !base.kinds.contains($0) }
    let countries = base.countries + offer.countries.filter { !base.countries.contains($0) }
    let linked = base.hasPage || !offer.hasPage && base.url != nil ? base : offer
    let provider = WatchProvider(id: base.id, name: name ?? base.provider.name,
                                 logo: base.provider.logo ?? offer.provider.logo,
                                 viaLampac: base.provider.viaLampac || offer.provider.viaLampac)
    var merged = WatchOffer(provider: provider, kinds: kinds, countries: countries, price: base.price ?? offer.price,
                            url: linked.url, tvos: base.tvos ?? offer.tvos)
    merged.isSearchLink = linked.isSearchLink
    merged.credit = base.credit ?? offer.credit
    // Out in one of them is out.
    merged.isComing = base.isComing && offer.isComing
    merged.comingDay = merged.isComing ? [base.comingDay, offer.comingDay].compactMap { $0 }.min() : nil
    merged.quality = base.quality ?? offer.quality
    merged.soap4meMovieID = base.soap4meMovieID ?? offer.soap4meMovieID
    merged.soap4meSeriesID = base.soap4meSeriesID ?? offer.soap4meSeriesID
    return merged
  }

  /// The offers with a way in for each: one without a link opens the title's page from its
  /// stored id (`ids`, by service key), else a search for it. Not on Apple TV: no browser.
  static func linked(_ offers: [WatchOffer], query: WatchQuery, series: Bool, ids: [String: String] = [:]) -> [WatchOffer] {
#if os(tvOS)
    return offers
#else
    let catalog = ServiceCatalog.shared
    let engine = SearchEnginePreferences.engine
    return offers.map { offer in
      guard !offer.hasPage else { return offer }
      let name = offer.provider.name
      let page = catalog.service(watchName: name).flatMap { service in
        ids[service.key].flatMap { catalog.page(service.key, value: $0, series: series) }
      }
      if let page { return WhereToWatchClient.offer(offer, url: page) }
      guard offer.url == nil else { return offer }
      let search = catalog.search(watchName: name, ru: query.ru, title: query.title, year: query.year, engine: engine)
      return search.map { WhereToWatchClient.offer(offer, url: $0, isSearch: true) } ?? offer
    }
#endif
  }

  /// Without the services that already play here under the same id or name (a Kinogo page set
  /// by hand beside Lampac's Kinogo).
  static func besides(_ sources: [VersionSource], _ offers: [WatchOffer]) -> [WatchOffer] {
    guard !sources.isEmpty else { return offers }
    let ids = Set(sources.map(\.id)), names = Set(sources.map { ServiceCatalog.nameKey($0.name) })
    return offers.filter { !ids.contains($0.provider.id) && !names.contains(ServiceCatalog.nameKey($0.provider.name)) }
  }

  static var country: String {
    get { UserDefaults.standard.string(forKey: countryKey) ?? defaultCountry }
    set { UserDefaults.standard.set(newValue, forKey: countryKey) }
  }

  /// With «Все страны»: the country the device is set to, whose services lead.
  static var near: String? { near(for: country) }

  static func near(for country: String) -> String? {
    guard country == allCountries, let code = Locale.current.region?.identifier,
          code.count == 2 else { return nil }
    return code.uppercased()
  }

  static var hiddenProviders: Set<String> {
    get { Set(UserDefaults.standard.stringArray(forKey: hiddenProvidersKey) ?? []) }
    set { UserDefaults.standard.set(newValue.sorted(), forKey: hiddenProvidersKey) }
  }

  /// «Все страны» first, Russia next, then every country by its name in the viewer's language.
  static var countryOptions: [(code: String, name: String)] {
    let named = Locale.Region.isoRegions
      .map(\.identifier)
      .filter { $0.count == 2 && $0.allSatisfy(\.isLetter) && $0 != defaultCountry }
      .map { (code: $0, name: countryName($0)) }
      .filter { $0.name != $0.code }
      .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    return [(allCountries, countryName(allCountries)), (defaultCountry, countryName(defaultCountry))] + named
  }

  static func countryName(_ code: String) -> String {
    if code == allCountries { return "Settings_WhereToWatch_AllCountries".localized }
    return CountryName.name(forCode: code)
  }

  /// 🇷🇺 from RU (regional indicator letters); 🌍 for the whole world.
  static func flag(_ code: String) -> String {
    guard code != allCountries, code.count == 2 else { return "🌍" }
    return CountryName.flag(code)
  }

  // MARK: Header and its menu (Sasha, 2026-11-29: «Где смотреть в России ⌄ … Россия… США…
  // Весь мир… Настроить…»)

  /// «Где смотреть в России», «Где смотреть по всему миру»; a country without a form here,
  /// «Где смотреть: Чили».
  static func headerTitle(_ code: String) -> String {
    if code == allCountries { return "WhereToWatch_HeaderWorld".localized }
    if let place = inCountry(code) { return String(format: "WhereToWatch_HeaderIn".localized, place) }
    return String(format: "WhereToWatch_HeaderNamed".localized, countryName(code))
  }

  /// «в России» / «in Russia». Russian needs the prepositional case, which no system API gives,
  /// so the countries a viewer is likely to pick are listed; nil for the rest.
  static func inCountry(_ code: String) -> String? {
    if Bundle.main.preferredLocalizations.first?.hasPrefix("ru") == true { return russianIn[code] }
    let name = countryName(code)
    return (englishThe.contains(code) ? "in the " : "in ") + name
  }

  private static let englishThe: Set<String> = ["US", "GB", "AE", "NL", "PH", "DO", "BS", "CF", "KM", "MV", "MH", "SC", "SB"]

  private static let russianIn: [String: String] = [
    "RU": "в России", "US": "в США", "GB": "в Великобритании", "DE": "в Германии", "FR": "во Франции",
    "AE": "в ОАЭ", "KZ": "в Казахстане", "BY": "в Беларуси", "UA": "в Украине", "GE": "в Грузии",
    "AM": "в Армении", "AZ": "в Азербайджане", "UZ": "в Узбекистане", "KG": "в Киргизии", "TJ": "в Таджикистане",
    "TR": "в Турции", "IL": "в Израиле", "ES": "в Испании", "IT": "в Италии", "NL": "в Нидерландах",
    "PL": "в Польше", "CA": "в Канаде", "AU": "в Австралии", "JP": "в Японии", "KR": "в Южной Корее",
    "CN": "в Китае", "TH": "в Таиланде", "RS": "в Сербии", "CY": "на Кипре", "PT": "в Португалии",
    "FI": "в Финляндии", "SE": "в Швеции", "NO": "в Норвегии", "CZ": "в Чехии", "EE": "в Эстонии",
    "LV": "в Латвии", "LT": "в Литве", "MD": "в Молдове", "IN": "в Индии", "BR": "в Бразилии",
    "MX": "в Мексике", "AT": "в Австрии", "CH": "в Швейцарии", "BE": "в Бельгии", "IE": "в Ирландии",
    "DK": "в Дании", "GR": "в Греции", "ME": "в Черногории", "ID": "в Индонезии", "VN": "во Вьетнаме",
    "SG": "в Сингапуре", "EG": "в Египте", "SA": "в Саудовской Аравии", "QA": "в Катаре", "AR": "в Аргентине",
    "HU": "в Венгрии", "RO": "в Румынии", "BG": "в Болгарии", "HR": "в Хорватии", "MN": "в Монголии",
    "ZA": "в ЮАР",
  ]

  /// The country the device is set to (Settings › General › Language & Region).
  static var deviceCountry: String? {
    guard let code = Locale.current.region?.identifier, code.count == 2, code.allSatisfy(\.isLetter) else { return nil }
    return code.uppercased()
  }

  /// The country of the device's time zone: where the viewer really is, whatever the VPN and
  /// the region setting say. Offline, from the system's own zone table.
  static var timeZoneCountry: String? {
    let zone = TimeZone.current.identifier
    if let code = zoneTable[zone] { return code }
    return knownZones[zone]
  }

  /// `/usr/share/zoneinfo/zone.tab`: «AE\t+2518+05518\tAsia/Dubai». Read once.
  private static let zoneTable: [String: String] = {
    guard let text = try? String(contentsOfFile: "/usr/share/zoneinfo/zone.tab", encoding: .utf8) else { return [:] }
    var table: [String: String] = [:]
    for line in text.split(separator: "\n") where !line.hasPrefix("#") {
      let fields = line.split(separator: "\t")
      if fields.count >= 3, fields[0].count == 2 { table[String(fields[2])] = String(fields[0]) }
    }
    return table
  }()

  /// Where the zone table cannot be read.
  private static let knownZones: [String: String] = [
    "Europe/Moscow": "RU", "Europe/Kaliningrad": "RU", "Europe/Samara": "RU", "Asia/Yekaterinburg": "RU",
    "Asia/Novosibirsk": "RU", "Asia/Vladivostok": "RU", "Asia/Dubai": "AE", "Asia/Almaty": "KZ",
    "Europe/Minsk": "BY", "Asia/Tbilisi": "GE", "Asia/Yerevan": "AM", "Europe/Istanbul": "TR",
    "Asia/Tashkent": "UZ", "Europe/Belgrade": "RS", "Asia/Nicosia": "CY", "Europe/London": "GB",
    "Europe/Berlin": "DE", "America/New_York": "US", "America/Los_Angeles": "US", "America/Chicago": "US",
    "Asia/Bangkok": "TH", "Asia/Jerusalem": "IL",
  ]

  /// The countries the header's menu offers: Russia, the device's, the time zone's, the one
  /// chosen in Settings, the whole world. Each once.
  static func menuCountries(current: String, ip: String? = nil) -> [String] {
    var seen = Set<String>()
    return [defaultCountry, ip, deviceCountry, timeZoneCountry, current, allCountries]
      .compactMap { $0 }
      .filter { seen.insert($0).inserted }
  }

  /// The page's row. What plays in Piratic (soap4.me…) leads, then VK Видео and Rutube with
  /// the title found, then the rest as `ordered` left them (Sasha 2026-12-25: «почему соап
  /// четвертый он же подключен»; 2026-12-23: «найденные рутуб и вк видео выше яндекса»).
  /// A plain site is no place to watch (2026-12-22), and a service whose search found nothing
  /// is gone.
  static func row(_ offers: [WatchOffer], online: [String: OnlineSearchState],
                  onlineProviders: [String] = onlineProviders) -> [WatchOffer] {
    let kept = mergingBrands(offers).filter { $0.kinds != [.site] && online[$0.provider.id] != .missing }
    let here = kept.filter(isInApp)
    let found = onlineProviders.compactMap { id -> WatchOffer? in
      guard case .found? = online[id] else { return nil }
      return kept.first { $0.provider.id == id }
    }
    let leading = here + found
    let ids = Set(leading.map(\.id))
    return leading + kept.filter { !ids.contains($0.id) }
  }

  /// VK Видео and Rutube as places to watch rather than searches: only where the title was
  /// found, opening what was found. Apple TV lists these alone, having no browser for a search
  /// page. `searches` are the services' own rows (`WhereToWatchClient.searchOffers`).
  static func foundOnline(_ searches: [WatchOffer], online: [String: OnlineSearchState]) -> [WatchOffer] {
    searches.compactMap { offer in
      guard case .found(_, let page)? = online[offer.provider.id] else { return nil }
      return WatchOffer(provider: offer.provider, kinds: [.free], countries: offer.countries, url: page)
    }
  }

  /// VK Видео and Rutube: always on the popup, searched live (Sasha 2026-12-20).
  static let onlineProviders = onlineProviders { $0.playsInThisBuild }

  /// The one our player can play goes first: a build without the app key only opens VK Видео's
  /// own app (Sasha 2026-12-25: «зачем тогда мне вк видео раньше рутуба стоит если там так
  /// нельзя»).
  static func onlineProviders(plays: (any PlaybackSource) -> Bool) -> [String] {
    let found = PlaybackSources.services.filter(\.isFoundByName)
    return (found.filter(plays) + found.filter { !plays($0) }).map(\.id)
  }

  /// Яндекс's offer, under whichever id the worker gave it.
  static func isYandex(_ offer: WatchOffer) -> Bool {
    let id = offer.provider.id.lowercased()
    return id.contains("yandex") || offer.provider.name == "Яндекс" || offer.provider.name == "Yandex"
  }

  /// The popup's sections (Sasha 2026-12-20: «будем всегда показывать весь мир, но сортировать
  /// по выбранной стране … остальные свернем вниз»): what plays here, which works from any
  /// country; VK Видео, Rutube and the title's own site; the services of `country`; the rest
  /// of the world, folded. `country` «Весь мир» keeps every service in one section, flagged.
  static func groups(_ offers: [WatchOffer], country: String) -> WhereToWatchGroups {
    var groups = WhereToWatchGroups()
    for offer in ordered(offers) {
      let id = offer.provider.id
      if isInApp(offer) {
        groups.inApp.append(offer)
      } else if onlineProviders.contains(id) || offer.kinds == [.site] || offer.kinds == [.search] {
        groups.online.append(offer)
      } else if country == allCountries || offer.countries.isEmpty || offer.countries.contains(country) {
        groups.local.append(offer)
      } else {
        groups.abroad.append(offer)
      }
    }
    // VK and Rutube, then the site: the same places every time.
    groups.online.sort { rank($0) < rank($1) }
    return groups
  }

  private static func rank(_ offer: WatchOffer) -> Int {
    onlineProviders.firstIndex(of: offer.provider.id) ?? onlineProviders.count
  }

  /// The country of the viewer's IP address, which is what a service sees (through a VPN, the
  /// VPN's). Only as the header's menu opens: one request to a free lookup that needs no key.
  static func ipCountry() async -> String? {
    guard let url = URL(string: "https://api.country.is/") else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    struct Answer: Decodable { let country: String? }
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let code = (try? JSONDecoder().decode(Answer.self, from: data))?.country?.uppercased(),
          code.count == 2, code.allSatisfy(\.isLetter) else { return nil }
    return code
  }
}

/// Where the header menu's IP lookup is.
struct IPLookup: Equatable {
  enum Phase { case idle, loading, failed, done }
  var phase: Phase = .idle
  var country: String?
}

/// The country of the viewer's IP address, shared by the section's menu and the «Где смотреть»
/// popup, which opens on it. Asked once a run, at the first press (a spinner in place of the
/// glyph meanwhile), and remembered after that (Sasha, 2026-12-16: «до открытия просто страну
/// узнавать в момент нажатия … а дальше помнить ее»). The last run's answer stands in only if
/// the lookup fails.
@MainActor @Observable
final class IPCountryStore {
  static let shared = IPCountryStore()
  private static let cacheKey = "settings.whereToWatch.ipCountry"

  private(set) var lookup: IPLookup
  /// This run's lookup, asked once; its answer is kept for the rest of the run.
  private var asking: Task<Void, Never>?
  /// This run's lookup has answered (or failed): the popup opens without waiting.
  private(set) var answeredThisRun = false

  /// Known (this run's answer or the last run's), or the lookup failed.
  var isResolved: Bool { lookup.phase == .done || lookup.phase == .failed }

  private init() {
    if let code = UserDefaults.standard.string(forKey: Self.cacheKey) {
      lookup = IPLookup(phase: .done, country: code)
    } else {
      lookup = IPLookup()
    }
  }

  /// Once an app run.
  func ensure() {
    guard asking == nil else { return }
    if !isResolved { lookup.phase = .loading }
    asking = Task {
      let code = await WhereToWatchPreferences.ipCountry()
      if let code {
        UserDefaults.standard.set(code, forKey: Self.cacheKey)
        lookup = IPLookup(phase: .done, country: code)
      } else {
        // The last run's answer, if any, stands.
        lookup.phase = lookup.country == nil ? .failed : .done
      }
      answeredThisRun = true
    }
  }

  /// This run's answer: asked now if it was not yet, nil if unknown.
  func country() async -> String? {
    ensure()
    await asking?.value
    return lookup.country
  }
}
