//
//  CapabilityGlyph.swift
//  PiraticUI
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A technical/parental-advisory badge glyph from the catalogue — quality tier, 3D,
/// closed captions, audio description, or the age-rating checkmark.
///
/// Each asset already draws its own shape (a pill with the label baked in, or the
/// checkmark) — this only sizes and tints it. Same idiom as `MediaScoreLogo`: fixed
/// height, free width, `.template` rendering so the caller's foreground colour wins.
///
/// **A case here is not a claim that we show it.** kino.pub sends no HDR / Dolby
/// Vision / Dolby Atmos / MPAA flag, so `dolbyVision` / `dolbyAtmos` exist for
/// `MediaItemBadgeCardsSection`'s illustration-only `#Preview` — never appended to a
/// real badge list — and `tv-ma` / `R` / `subtitle` stay unreferenced entirely, for
/// the same reason: no signal to back them. See that section's doc comment.
public struct CapabilityGlyph: View {

  public enum Source: String {
    case quality4K = "4K"
    case qualityHD = "HD"
    case qualitySD = "SD"
    case stereoscopic3D = "3D"
    case closedCaptions = "CC"
    case audioDescription = "AD"
    /// Common Sense Media's logo, the green-ringed checkmark (Sasha's asset, 2026-11-30). A
    /// brand mark, not a generic age glyph: shown only beside Common Sense's own data, in
    /// its own colours (`original: true`) — never tinted (Sasha: «галочка — логотип
    /// конкретного сервиса»).
    case ageRatingCheckmark = "checkmark_csm"
    /// Illustration-only — see the type doc comment.
    case dolbyVision = "dolby-vision"
    case dolbyAtmos = "dolby-atmos"
  }

  private let source: Source
  private let height: CGFloat
  private let original: Bool

  /// `original` draws the asset in its own colours (a brand logo) instead of the caller's
  /// foreground.
  public init(_ source: Source, height: CGFloat, original: Bool = false) {
    self.source = source
    self.height = height
    self.original = original
  }

  public var body: some View {
    Image(source.rawValue, bundle: .module)
      .renderingMode(original ? .original : .template)
      .resizable()
      .aspectRatio(contentMode: .fit)
      .frame(height: height)
      .fixedSize(horizontal: true, vertical: false)
  }
}

/// A round flag, keyed by a lowercase ISO 639-1 language code or an ISO 3166-1 country
/// code — both resolve to `flag_<code>` in `Media.xcassets`, so the same view serves a
/// language row and a country tag. The asset set is added separately from this type;
/// an unadded code simply renders nothing rather than a broken-image glyph.
public struct FlagGlyph: View {
  private let code: String
  private let diameter: CGFloat

  public init(code: String, diameter: CGFloat) {
    self.code = code.lowercased()
    self.diameter = diameter
  }

  public var body: some View {
    if let uiImage = platformImage(named: "flag_\(code)", in: .module) {
      uiImage
        .resizable()
        .aspectRatio(contentMode: .fill)
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
    }
  }
}

#if canImport(UIKit)
private func platformImage(named name: String, in bundle: Bundle) -> Image? {
  guard UIImage(named: name, in: bundle, compatibleWith: nil) != nil else { return nil }
  return Image(name, bundle: bundle)
}
#elseif canImport(AppKit)
private func platformImage(named name: String, in bundle: Bundle) -> Image? {
  guard bundle.image(forResource: name) != nil else { return nil }
  return Image(name, bundle: bundle)
}
#endif

#Preview("Capability glyphs") {
  HStack(spacing: 16) {
    CapabilityGlyph(.quality4K, height: 18)
    CapabilityGlyph(.qualityHD, height: 18)
    CapabilityGlyph(.qualitySD, height: 18)
    CapabilityGlyph(.stereoscopic3D, height: 18)
    CapabilityGlyph(.closedCaptions, height: 18)
    CapabilityGlyph(.audioDescription, height: 18)
    CapabilityGlyph(.ageRatingCheckmark, height: 24)
//      .foregroundStyle(.green)
  }
  .foregroundStyle(.white)
  .padding()
  .background(Color.black.opacity(0.35))
  // .preferredColorScheme(.dark)
}

/// A streaming service's own mark from `Media.xcassets/watch`, by the worker's provider id
/// («filmix», «soap4me»…) or the service's name, so it shows without the network. No external favicon services (Sasha, 2026-12-09). Nil when the catalogue has none.
public enum WatchServiceMark {
  public static let lampacArtwork = "app-ios-lampac"

  /// The service's app artwork for this platform, with the existing mark as a fallback.
  public static func artworkName(id: String, name: String, viaLampac: Bool = false) -> String? {
    if id == "lampac" { return lampacArtwork }
    let fallback = assetName(id: id, name: name)
    // A plus is part of the app brand: AMC and AMC+ have different icons.
    let nameKey = key(name.replacingOccurrences(of: "+", with: "plus"))
    let idKey = key(id.replacingOccurrences(of: "+", with: "plus"))
    for candidate in [nameKey, fallback ?? "", idKey] where !candidate.isEmpty {
      if let artwork = appArtwork(named: candidate) { return artwork }
    }
    return fallback ?? (viaLampac ? lampacArtwork : nil)
  }

  public static func appArtwork(named key: String) -> String? {
    let canonical = appKeys[key] ?? key
#if os(tvOS)
    let name = "app-tvos-\(canonical)"
#else
    let name = "app-ios-\(squareAppKeys[canonical] ?? canonical)"
#endif
    return hasAsset(name) ? name : nil
  }

  private static let appKeys: [String: String] = [
    "kinopoisk_big_colorful": "kinopoisk", "youtube-play": "youtube",
    "rakutenviki": "viki", "vijutv": "viju", "триколор": "tricolor", "fubotv": "fubo",
    "adn": "animation-digital-network", "animationdigitalnetwork": "animation-digital-network",
    "all4": "channel4", "4od": "channel4",
    "amcplus": "amc-plus", "bilibiliworld": "bilibili-world", "bilibiliinternational": "bilibili-world",
    "bstation": "bilibili-world",
    "canalvod": "canal-vod", "catchplayplus": "catchplay",
    "thecriterionchannel": "criterion", "criterionchannel": "criterion",
    "discoveryplus": "discovery-plus", "fandangostream": "fandango-stream", "fawesometv": "fawesome",
    "fodchannel": "fod", "hallmarkplus": "hallmark-plus", "historychannel": "history", "thehistorychannel": "history",
    "mgmplus": "mgm-plus",
    "kino1tv": "kino-1tv", "кино1тв": "kino-1tv", "кино1твпервыйканал": "kino-1tv",
    "molotovtv": "molotov-tv", "therokuchannel": "roku", "rokuchannel": "roku",
    "sfrplay": "sfr-play", "shahidvip": "shahid", "watcha": "whatcha",
  ]

#if !os(tvOS)
  private static let squareAppKeys: [String: String] = [
    "fubo": "fubotv", "fandango": "fandango-stream",
    "rakutentv": "rakuten-tv", "vkvideo": "vk-video",
    "watch-1tv": "1tv", "watch-ctc": "sts", "yandex-watch": "yandex",
  ]
#endif

  public static func isAppArtwork(_ name: String) -> Bool {
    name.hasPrefix("app-ios-") || isWideAppArtwork(name)
  }

  public static func isWideAppArtwork(_ name: String) -> Bool {
    name.hasPrefix("app-tvos-")
  }

  public static func artworkImage(named name: String) -> Image? {
    platformImage(named: name, in: .module)
  }

  public static func image(id: String) -> Image? {
    platformImage(named: id, in: .module)
  }

  /// The mark Sasha drew for this service, ahead of the logo TMDB/JustWatch send: by our id
  /// («deep», «kinoflex»), or by the name for every variant of a family TMDB lists under its
  /// own numeric id (Netflix Kids, Netflix Standard with Ads, Fandango at Home Free, MUBI
  /// Amazon Channel…, Sasha 2026-12-14: «для нетфликса и фанданго вариаций и гугл плея свои»).
  public static func image(id: String, name: String) -> Image? {
    assetName(id: id, name: name).flatMap { platformImage(named: $0, in: .module) }
  }

  /// The asset's name, when the catalogue has one for this service.
  public static func assetName(id: String, name: String) -> String? {
    // The name first: `ctc` is also the channel's white logo in `tv/`, lost on a light card.
    if let own = services[key(name)], hasAsset(own) { return own }
    // One of two servers of a service («plex@…») wears the service's mark.
    let id = id.split(separator: "@").first.map(String.init) ?? id
    // TMDB's ids are numbers, and so are the age badges' names: Crackle (12) is not «12+».
    if let own = services[key(id)], hasAsset(own) { return own }
    if Int(id) == nil, hasAsset(id) { return id }
    let lowered = name.lowercased()
    guard let family = families.first(where: { family in family.words.contains { lowered.contains($0) } })
    else { return nil }
    return hasAsset(family.asset) ? family.asset : nil
  }

  /// Services the worker lists under TMDB's or Kinopoisk's id («557», «kp:Иви»), by their whole
  /// name: their marks are in the app, and a logo that failed to load left a letter instead
  /// (Sasha 2026-12-26). Whole names only: «START» is also a part of other services' names.
  private static let services: [String: String] = [
    "иви": "ivi", "ivi": "ivi", "iviru": "ivi",
    "wink": "wink", "винк": "wink", "moretv": "wink",
    "okko": "okko", "окко": "okko",
    "kion": "kion", "кион": "kion",
    "start": "start", "старт": "start", "premier": "premier",
    "amediateka": "amediateka", "амедиатека": "amediateka",
    "tvoe": "tvoe", "твое": "tvoe",
    "кинопоиск": "kinopoisk_big_colorful", "кинопоискhd": "kinopoisk_big_colorful",
    "kinopoisk": "kinopoisk_big_colorful", "kinopoiskhd": "kinopoisk_big_colorful",
    "смотрим": "smotrim", "смотрешка": "smotreshka",
    "rutube": "rutube", "рутуб": "rutube", "vkвидео": "vkvideo", "вквидео": "vkvideo", "vkvideo": "vkvideo",
    "rudub": "rudub", "рудуб": "rudub", "filmix": "filmix", "kinogo": "kinogo", "киного": "kinogo",
    "rezka": "hdrezka", "hdrezka": "hdrezka", "резка": "hdrezka",
    "zetflix": "zetflix", "lostfilm": "lostfilm", "lostfilmtv": "lostfilm",
    "rhs": "redheadsound", "redheadsound": "redheadsound",
    "aniliberty": "anilibria", "anilibria": "anilibria", "анилибрия": "anilibria",
    "anidub": "anidub", "анидаб": "anidub",
    "crunchyroll": "crunchyroll",
    // Not TMDB's network either: image.tmdb.org is blocked in places, and TvIgle kept its letter.
    "tvigle": "tvigle", "первыйканал": "watch-1tv", "нтв": "watch-ntv", "стс": "watch-ctc", "yummyanime": "yummyanime",
    "appletv": "appletv", "appletvplus": "appletv", "appletvstore": "appletv",
    "amazonprimevideo": "primevideo", "primevideo": "primevideo", "amazonvideo": "primevideo",
    "amazonprimevideofree": "primevideo", "primevideofree": "primevideo", "amazonmxplayer": "primevideo",
    "disney": "disneyplus", "disneyplus": "disneyplus", "hbomax": "hbomax", "max": "hbomax",
    "hulu": "hulu", "paramount": "paramountplus", "paramountplus": "paramountplus",
    "peacock": "peacock", "peacockpremium": "peacock", "tubi": "tubi", "tubitv": "tubi",
    "starz": "starz", "plutotv": "plutotv", "rakutentv": "rakutentv", "osn": "osnplus",
    "shahidvip": "shahid", "rakutenviki": "viki", "bilibili": "bilibili", "bilibiliкитай": "bilibili",
    "laftel": "laftel", "aniplus": "aniplus",
    "disneychannel": "watch-disneychannel", "mlbnetwork": "watch-mlbnetwork",
    "nbatv": "watch-nbatv", "nbcsn": "watch-nbcsn",
    "nhlnetwork": "watch-nhlnetwork", "nonfiction": "watch-nonfiction",
  ]

  /// «PREMIER» and «Premier», «More.tv» and «More TV» are one key: letters and digits only.
  private static func key(_ name: String) -> String {
    String(name.lowercased().replacingOccurrences(of: "ё", with: "е").filter { $0.isLetter || $0.isNumber })
  }

  /// Families matched by name: a word any of its variants' names carries.
  private static let families: [(asset: String, words: [String])] = [
    ("netflix", ["netflix"]),
    ("crunchyroll", ["crunchyroll premium", "crunchyroll amazon channel"]),
    ("fandango", ["fandango", "vudu"]),
    ("googleplay", ["google play"]),
    ("mubi", ["mubi"]),
    // Kinopoisk's «Яндекс» (its free films on ya.ru/video): Yandex's own round mark, not a
    // letter (Sasha 2026-12-20).
    ("yandex-watch", ["яндекс", "yandex"]),
    // The red play badge the app already draws on YouTube trailers (Sasha 2026-12-15).
    ("youtube-play", ["youtube"]),
  ]

  private static func hasAsset(_ name: String) -> Bool {
    guard !name.isEmpty else { return false }
#if canImport(UIKit)
    return UIImage(named: name, in: .module, compatibleWith: nil) != nil
#elseif canImport(AppKit)
    return Bundle.module.image(forResource: name) != nil
#endif
  }
}

/// A service's icon in a list of ids or pages, by the worker's key for it (`/v1/services`): a
/// watch service's own mark, a ratings or anime site's, else a globe.
public struct ServiceIDIcon: View {
#if os(tvOS)
  public static let side: CGFloat = 40
#else
  public static let side: CGFloat = 24
#endif

  private let asset: String?

  public init(key: String, name: String) {
    asset = Self.assetName(key: key, name: name)
  }

  public var body: some View {
    Group {
      if let asset, let mark = platformImage(named: asset, in: .module) {
        if Self.templates.contains(asset) {
          mark.renderingMode(.template).resizable().foregroundStyle(.primary)
        } else {
          mark.resizable()
        }
      } else {
        Image(systemName: "globe")
          .resizable()
          .foregroundStyle(.secondary)
          .padding(2)
      }
    }
    .scaledToFit()
    .frame(width: Self.side, height: Self.side)
    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    .accessibilityHidden(true)
  }

  private var cornerRadius: CGFloat {
#if os(tvOS)
    5
#else
    asset.map(WatchServiceMark.isAppArtwork) == true ? 0 : 5
#endif
  }

  /// One black shape each: ink on light, white on dark.
  private static let templates: Set<String> = ["shikimori", "rogerebert"]

  public static func assetName(key: String, name: String) -> String? {
    if let own = marks[key] { return WatchServiceMark.appArtwork(named: appKey(for: own)) ?? own }
    return WatchServiceMark.artworkName(id: key, name: name)
  }

  nonisolated static func appKey(for mark: String) -> String {
    switch mark {
    case "imdb_big_color": "imdb"
    case "kinopoisk_big_colorful": "kinopoisk"
    case "myshows_tv": "myshows"
    case "rotten_tomatoes_critics_big_color": "rotten"
    case "checkmark_csm": "commonsensemedia"
    case "youtube-play": "youtube"
    default: mark
    }
  }

  /// Whether the catalogue holds it (tests).
  public static func hasAsset(_ name: String) -> Bool { platformImage(named: name, in: .module) != nil }

  /// Keys whose mark goes by another name in the catalogue.
  private static let marks: [String: String] = [
    "kinopub": "kinopub_big_color", "imdb": "imdb_big_color", "tmdb": "tmdb_line",
    "kinopoisk": "kinopoisk_big_colorful", "kinopoisk_hd": "kinopoisk_big_colorful",
    "tvdb": "tvdb", "tvdb_slug": "tvdb", "tvmaze": "tvmaze", "wikidata": "wikidata",
    "trakt": "trakt", "trakt_slug": "trakt", "plex": "plex", "plex_slug": "plex",
    "rottentomatoes": "rotten_tomatoes_critics_big_color", "metacritic": "metascore", "letterboxd": "letterboxd",
    "myshows": "myshows_tv", "must": "must", "simkl": "simkl", "douban": "douban", "kinomail": "kinomail",
    "wetrakr": "wetrakr", "rogerebert": "rogerebert", "commonsense": "checkmark_csm", "filmru": "filmru",
    "yandex": "yandex", "mal": "myanimelist", "shikimori": "shikimori", "anilist": "anilist", "anidb": "anidb",
    "kitsu": "kitsu", "crunchyroll": "crunchyroll", "vkvideo_page": "vkvideo", "youtube": "youtube-play",
    "youtube_video": "youtube-play", "tvoe_alias": "tvoe", "tvoe": "tvoe", "apple": "appletv", "max": "hbomax",
    "hulu_jp": "hulu", "bilibili_cn": "bilibili", "1tv": "watch-1tv", "ntv": "watch-ntv", "ctc": "watch-ctc",
  ]
}
