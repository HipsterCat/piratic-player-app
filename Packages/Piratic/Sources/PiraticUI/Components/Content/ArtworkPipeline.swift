//
//  ArtworkPipeline.swift
//  PiraticUI
//
//  The one artwork cache. Every remote image on every platform goes through this
//  pipeline — `ArtworkImage` / `CachedRemoteImage` (SwiftUI), `TVUIKitRemoteImage`
//  (tvOS cells) and `FallbackRemoteImage` are its only callers, and nothing else
//  imports Nuke.
//
//  Why a library and not `AsyncImage`: `URLCache` stores *bytes*. A recycled tile that
//  hits it still pays a full decode, and the default shared cache holds a handful of
//  posters — which is the "posters vanish while you scroll" report. What is needed is a
//  decoded-image memory cache keyed by target size, in-flight coalescing, prefetching
//  and downsampling. tvOS had all four hand-written here; iOS/macOS had none of it.
//  Nuke is that same design, maintained, and it deletes the split.
//
//  Disk holds **original bytes, once per URL** (`.storeOriginalData`). Memory holds the
//  decoded, already-downsampled variants. A rail and a grid asking for the same still at
//  different sizes are two memory entries and one disk entry — which is also what makes
//  the number in Settings › Storage mean something.
//

import Foundation
import CoreGraphics
import SwiftUI
import Synchronization
import Nuke
import PiraticLogging
import PiraticMetadata
import OSLog
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Namespace for the shared artwork stack: the pipeline, the request shape, and the
/// cache accounting Settings reports.
public enum Artwork {

  /// Artwork does not share `URLCache` with the API client — the loader's own session
  /// cache is off so bytes are stored once, by `dataCache`, and Storage settings can
  /// report a number that is only artwork.
  ///
  /// **One slow host must not hold the others.** Nuke runs every download through one
  /// queue, six at a time. The cast photos live on `m.pushbr.com`, which answers nothing
  /// for ~25 s and then fails (measured 2026-10-04, from the Mac and the tvOS simulator);
  /// the detail page asks for eight of them before its episode stills, so the six slots
  /// filled with requests going nowhere and the episode rail stayed grey for half a
  /// minute while `m.staticpop.net` answers in 0.3 s. The queue is wide now and the
  /// per-host cap is `URLSession`'s own (`httpMaximumConnectionsPerHost`), so a stalled
  /// host only stalls itself; and a request gives up after `requestTimeout`, not the
  /// session's 60 s.
  public static let pipeline: ImagePipeline = {
    let configuration = URLSessionConfiguration.default
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = requestTimeout

    return ImagePipeline {
      $0.dataLoader = ArtworkDataLoader(DataLoader(configuration: configuration))
      $0.dataLoadingQueue = TaskQueue(maxConcurrentOperationCount: concurrentDownloads)
      $0.dataCache = diskCache
      $0.imageCache = memoryCache
      $0.dataCachePolicy = .storeOriginalData
    }
  }()

  /// Downloads in flight across all hosts. `URLSession` keeps each host to its own
  /// connection limit, so this only has to be wide enough that one host cannot take it all.
  static let concurrentDownloads = 24
  /// No byte for this long and the request fails; the cell keeps its placeholder.
  static let requestTimeout: TimeInterval = 15

  /// Decoded-image budget. Settings shows usage against this, so the number
  /// the cache is created with and the number on the screen are the same one.
  ///
  /// Scales with `ProcessInfo.physicalMemory`: ~1/16 of RAM on tvOS/iOS (192 MB on a
  /// 3 GB Apple TV 4K, matching Plozz), ~1/32 on Mac. Floors keep Apple TV HD and
  /// small iPhones from going below a working set; caps keep a 5K iMac from eating RAM.
  public static let memoryByteLimit: Int = memoryByteLimit(
    physicalMemory: ProcessInfo.processInfo.physicalMemory
  )

  /// - Parameter physicalMemory: injected so tests can pin a device class without
  ///   reading this process.
  public static func memoryByteLimit(physicalMemory: UInt64) -> Int {
    let megabytes = Int(physicalMemory / (1024 * 1024))
#if os(tvOS)
    return clampMemoryMegabytes(megabytes / 16, minimum: 64, maximum: 192) * 1024 * 1024
#elseif os(iOS) || os(visionOS)
    return clampMemoryMegabytes(megabytes / 16, minimum: 128, maximum: 256) * 1024 * 1024
#else
    return clampMemoryMegabytes(megabytes / 32, minimum: 256, maximum: 512) * 1024 * 1024
#endif
  }

  private static func clampMemoryMegabytes(_ value: Int, minimum: Int, maximum: Int) -> Int {
    min(max(value, minimum), maximum)
  }

  private static var memoryCountLimit: Int {
#if os(tvOS)
    1500
#else
    2000
#endif
  }

  /// Decoded images this old expire even when the cache is under its byte/count
  /// limits. Nuke's `ImageCache.ttl` is from insert (not last access), checked
  /// on the next read — the closest public API to an idle timeout.
  public static let memoryEntryTTL: TimeInterval = 15 * 60

  /// An entry larger than this fraction of ``memoryByteLimit`` is not stored.
  /// 0.2 keeps a 1920×1080×4 backdrop (~8 MB) cacheable at the 64 MB floor
  /// (Nuke's 0.1 default would reject it).
  public static let memoryEntryCostLimit: Double = 0.2

  private static let memoryCache: ImageCache = {
    let cache = ImageCache(costLimit: memoryByteLimit, countLimit: memoryCountLimit)
    cache.ttl = memoryEntryTTL
    cache.entryCostLimit = memoryEntryCostLimit
    return cache
  }()

  /// Worker logo/backdrop/cover request URL → language stamp from the last network answer.
  /// Nuke cache hits do not keep `urlResponse`; hero captions and the tvOS rail's
  /// episode captions read this table. It is saved beside the disk cache, so a tile
  /// drawn from disk after a relaunch still knows its cover is lettered (Continue
  /// Watching kept « ∙ Title» on every tile without it, 2026-12-01).
  private static let workerLanguageByRequestURL = ArtworkStampMemo<WorkerArtworkLanguageTag>(
    file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("com.soda.piratic.artwork-languages.json"),
    queueLabel: "com.soda.piratic.artwork-languages",
    key: { WorkerArtwork.languageID(for: $0) }
  )

  /// Worker poster / backdrop / cover → its four quadrant colours (`X-Piratic-Colors`, see
  /// ``ArtworkColors``), kept like the language stamps: a cache hit has no response
  /// headers, and a tile drawn from disk after a relaunch still knows them.
  ///
  /// Keyed by the picture, not the request (``colorsKey(for:)``): the card's poster at
  /// `w=600` and the page's at `w=2400` are one picture with one set of colours, so the
  /// colours a Home card brought are there when its page opens (Sasha, 2026-12-04: no
  /// waiting for a picture that already came with colours). In Application Support, not
  /// Caches: it is a few hundred KB, and tvOS empties Caches whenever the app is not running.
  static let colorsByRequestURL = ArtworkStampMemo<ArtworkColors>(
    file: colorsFile,
    queueLabel: "com.soda.piratic.artwork-colors",
    limit: 10_000,
    key: { Artwork.colorsKey(for: $0) }
  )

  private static var colorsFile: URL? {
    let fileManager = FileManager.default
    guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    else { return nil }
    try? fileManager.createDirectory(at: support, withIntermediateDirectories: true)
    return support.appendingPathComponent("com.soda.piratic.artwork-colors.json")
  }

  /// Width over height of pictures whose source does not say it (Kinopoisk's and Shikimori's
  /// stills), learned when one is first decoded. A row of one height gives each picture its
  /// own width (Sasha, 2026-12-30), and from the second time on that width is known before
  /// the picture is. Beside the colours, for the same reason: it outlives `Caches/`.
  private static let aspectsByURL = ArtworkStampMemo<ArtworkAspect>(
    file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
      .appendingPathComponent("com.soda.piratic.artwork-aspects.json"),
    queueLabel: "com.soda.piratic.artwork-aspects",
    limit: 10_000
  )

  /// Width over height of the picture at `url`, when it was decoded before. A memo lookup.
  public static func aspect(for url: URL) -> CGFloat? {
    aspectsByURL.value(for: url).map { CGFloat($0.ratio) }
  }

  /// Remembers the proportions of a decoded, uncropped picture (a `size: .zero` decode).
  @discardableResult
  public static func noteAspect(of image: PlatformImage, for url: URL) -> CGFloat? {
    let size = image.size
    guard size.width > 0, size.height > 0 else { return nil }
    let aspect = ArtworkAspect(ratio: Double(size.width / size.height))
    aspectsByURL.set(aspect, for: url)
    return CGFloat(aspect.ratio)
  }

  /// The picture a request URL names, for its colours: without the size (`w`), the daily
  /// refresh stamp (`d`, ``WorkerArtwork/daily(_:now:)``) and the ids the asking screen knew.
  /// Everything else (the title, kind, language, the `edit` pin) still tells pictures apart.
  static func colorsKey(for url: URL) -> String {
    let colorsKeyDrops: Set<String> = ["w", "d", "art", "imdb", "kinopoisk"]
    guard measuresColors(url), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return url.absoluteString
    }
    let kept = components.queryItems?.filter { !colorsKeyDrops.contains($0.name) } ?? []
    components.queryItems = kept.isEmpty ? nil : kept
    return components.string ?? url.absoluteString
  }

  /// The picture's four quadrant colours, from a response header, catalogue metadata
  /// or a download. Nil until a source has supplied a palette for this image.
  public static func colors(for url: URL) -> ArtworkColors? {
    // A download's kept picture remembers its colours too (`OfflineArtwork`): a plane
    // shows the card's colours even for a size never asked online.
    if let known = colorsByRequestURL.value(for: url) ?? OfflineArtwork.colors(for: url) { return known }
    return ArtworkSizes.otherAddress(of: url).flatMap(colorsByRequestURL.value(for:))
  }

  /// The colours for a worker poster, backdrop or cover, asking the worker when they are
  /// not known. A picture served from the disk cache never meets the network, so a file
  /// cached before the worker sent colours (or before this build) would never get them:
  /// one `HEAD` for the same URL, which carries the header and no picture. Tried once per
  /// URL per launch, plus one retry a few seconds later, because the worker measures a new
  /// picture in the background and only the next answer carries it.
  ///
  /// A picture the worker still has no colours for after that is not asked about again
  /// until the next day (``colorProbeMisses``): some posters never get measured, and every
  /// Mac launch used to download the same dozen of them in full to learn that again (perf
  /// run, 2026-12-14). Its edit token is part of the key, so a picked picture is asked at
  /// once. Nothing is asked in Low Power Mode or while the device is hot: the plate keeps
  /// the card's colours, and the next launch asks.
  public static func fetchColors(for url: URL, now: Date = Date()) async -> ArtworkColors? {
    if let known = colors(for: url) { return known }
    guard measuresColors(url), !colorProbeMisses.missed(url, now: now), colorProbesAllowed,
          colorProbes.withLock({ $0.insert(url).inserted }) else { return nil }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                             timeoutInterval: requestTimeout)
    request.httpMethod = "HEAD"
    for attempt in 0..<2 {
      if attempt > 0 {
        try? await Task.sleep(for: colorRetryDelay)
      }
      // A first probe cut short (the page went away) gives its turn back for the next one;
      // once an answer has come back the turn is spent, cancelled retry or not.
      guard !Task.isCancelled else {
        if attempt == 0 { colorProbes.withLock { _ = $0.remove(url) } }
        return nil
      }
      if DebugTrace.artwork { networkLog.debug("colors \(url.absoluteString, privacy: .public)") }
      guard let (_, response) = try? await colorProbeSession.data(for: request) else {
        if Task.isCancelled, attempt == 0 { colorProbes.withLock { _ = $0.remove(url) } }
        return nil
      }
      guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
      if let header = http.value(forHTTPHeaderField: ArtworkColors.header),
         let colors = ArtworkColors(rawValue: header) {
        colorsByRequestURL.set(colors, for: url)
        return colors
      }
      if attempt == 1 { colorProbeMisses.note(url, now: now) }
    }
    return nil
  }

  /// Colour probes are a nicety: the plate already has the card's colours or grey.
  private static var colorProbesAllowed: Bool {
    let info = ProcessInfo.processInfo
    return !info.isLowPowerModeEnabled && info.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
  }

  /// The colours of the picture at `url` without waiting for anybody: the ones known, else
  /// measured here from the copy a card has already drawn. A file from the disk cache brings
  /// no header, and the page opened from such a card waited for the worker's answer with a
  /// blurred poster up (Sasha, 2026-12-30).
  public static func colorsOnHand(for url: URL) -> ArtworkColors? {
    if let known = colors(for: url) { return known }
    guard let image = standIn(for: url), let bitmap = ArtworkLuminance.cgImage(of: image),
          let measured = ArtworkColors(measuring: bitmap) else { return nil }
    colorsByRequestURL.set(measured, for: url)
    return measured
  }

  /// Catalogue colours for the picture at `url`, available before the image downloads.
  /// A known palette from the image response takes precedence.
  public static func noteMetadataColors(_ raw: String?, for url: URL?) {
    guard let raw, let url, colors(for: url) == nil,
          let colors = ArtworkColors(rawValue: raw) else { return }
    colorsByRequestURL.set(colors, for: url)
  }

  /// The worker's smallest copy of a picture (a poster's is 8 KB, the card's own 185), for a
  /// blur that needs no more while the card's is still on its way. Nil for other hosts' files.
  public static func smallestURL(for url: URL) -> URL? {
    guard measuresColors(url), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "w" } + [URLQueryItem(name: "w", value: "92")]
    return parts.url
  }

  /// Worker routes that carry colours: `/img/{poster|backdrop|cover}/…`.
  public static func measuresColors(_ url: URL) -> Bool {
    let parts = url.pathComponents
    return parts.count > 2 && parts[1] == "img" && ["poster", "backdrop", "cover"].contains(parts[2])
  }

  /// Every artwork request that goes to the network — picture bytes, colour probes, language
  /// look-ups — at debug level, so a cold/warm launch can be counted with
  /// `log stream --level debug --predicate 'subsystem == "com.soda.piratic.perf" AND category == "artwork.net"'`.
  static let networkLog = Logger(subsystem: PerfSignpost.subsystem, category: "artwork.net")

  /// Pictures the worker answered without colours, by picture (``colorsKey(for:)``), with
  /// the day it said so. Kept beside the colours, so a relaunch does not ask again that day.
  static let colorProbeMisses = ArtworkColorMisses(
    memo: ArtworkStampMemo<ArtworkColorMisses.Day>(
      file: colorsFile?.deletingLastPathComponent()
        .appendingPathComponent("com.soda.piratic.artwork-color-misses.json"),
      queueLabel: "com.soda.piratic.artwork-color-misses",
      limit: 2_000,
      key: { Artwork.colorsKey(for: $0) }
    )
  )

  private static let colorProbes = Mutex<Set<URL>>([])
  private static let colorRetryDelay: Duration = .seconds(3)
  private static let colorProbeSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = requestTimeout
    return URLSession(configuration: configuration)
  }()

  /// Original-byte budget. Nuke evicts past this (LRU by last access, down to
  /// 70 % of the limit). tvOS purges `Caches/` when the app is not running, so
  /// the TV budget stays a within-session cache.
  public static let diskByteLimit: Int = {
#if os(tvOS)
    128 * 1024 * 1024
#else
    512 * 1024 * 1024
#endif
  }()

  /// Disk entries not accessed for this long are deleted even if the cache is
  /// under ``diskByteLimit``. One named floor — not a magic number at the sweep.
  /// A month: a cover is one file now, and a shelf not opened for a week is not a reason to
  /// download it again (Sasha, 2026-12-26).
  public static let diskEntryMaxAge: TimeInterval = 30 * 24 * 60 * 60

  static let diskCache: DataCache? = {
    guard let cache = try? DataCache(name: "com.soda.piratic.artwork") else { return nil }
    cache.sizeLimit = diskByteLimit
    return cache
  }()

  /// How a decode fills its target box. Still / landscape cells need a centre crop so
  /// a 2:3 poster handed to a 16:9 tile does not letterbox; `TVPosterView` lockups must
  /// **not** crop — cover lettering has to stay readable (Sasha, 2026-10-02). Heroes
  /// use ``fillTop`` so opening a title does not jump — the top of the still stays put
  /// (Sasha, 2026-11-26).
  public enum ResizeMode: Sendable, Hashable {
    /// Centre-crop to the box (stills, wide cards, SwiftUI tiles).
    case fill
    /// Aspect-fill, crop from the **top** (heroes / banners). Nuke's `.fill` always
    /// centre-crops; a top-aligned SwiftUI frame cannot undo that.
    case fillTop
    /// Scale to fit inside the box, no crop — poster lockups.
    case fit
    /// ``fit``, then a mostly dark logo gets its lightness flipped so it reads over the
    /// dark hero backdrop (``LogoContrastProcessor``). Title logos only.
    case logo
    /// A studio's or a network's logo as a one-ink stencil without margins
    /// (``CompanyMarkProcessor``), then ``fit``.
    case companyMark
  }

  /// Largest title-logo slot on this platform, in points. Every logo load (session,
  /// slot cache hit, Home neighbour warmup, season-rail mark) uses this box and
  /// ``ResizeMode/logo`` so they share one Nuke key. `TitleLogoFit` then sizes the
  /// bitmap inside the real slot — it only reads `image.size`.
  public static var logoDecodeSize: CGSize {
#if os(tvOS)
    CGSize(width: 680, height: 170)
#elseif os(macOS)
    CGSize(width: 440, height: 120)
#else
    CGSize(width: 360, height: 96)
#endif
  }

  /// Longer side we will decode to, in pixels. Matches TMDB's last non-original
  /// token: 1280 for `.fit` / `.logo` (posters / logos), 1920 for `.fill` / `.fillTop` (backdrops).
  public static func maxDecodePixels(for mode: ResizeMode) -> CGFloat {
    mode == .fill || mode == .fillTop ? 1920 : 1280
  }

  /// Decode-width step, in points. Nearby display sizes share one Nuke memory entry
  /// instead of one bitmap per measured cell (Silo / strimr Home rows: many unique
  /// widths → one decoded copy per bucket). Round **up** so a tile is never asked
  /// for fewer pixels than it draws, including the focused envelope.
  public static let decodeWidthStep: CGFloat = 80

  /// The box Nuke will actually decode `size` to. `.zero` and ``ResizeMode/logo``
  /// stay as given — logos share ``logoDecodeSize``, and a full-resolution request
  /// is still a full-resolution request.
  public static func bucketedSize(_ size: CGSize, mode: ResizeMode = .fill) -> CGSize {
    guard size.width > 0, size.height > 0, mode != .logo, mode != .companyMark else { return size }
    let width = (size.width / decodeWidthStep).rounded(.up) * decodeWidthStep
    guard width != size.width else { return size }
    let scale = width / size.width
    return CGSize(width: width, height: (size.height * scale).rounded())
  }

  /// - Parameter size: the box this art is going into, in points. Artwork is decoded
  ///   down to it, and the size is part of the cache key — the same still in a rail and
  ///   in a grid is a different decode, and handing one out for the other is either
  ///   blurry or wasteful. `.zero` keeps full resolution and should be rare.
  /// - Parameter mode: `.fill` (default) centre-crops; `.fillTop` aspect-fills and crops
  ///   from the top (heroes); `.fit` preserves the whole cover for `TVPosterView` and
  ///   title logos (see `ResizeMode`).
  public static func request(_ url: URL, size: CGSize = .zero, mode: ResizeMode = .fill) -> ImageRequest {
    noteSeen(url, size: size, mode: mode)
    let request = makeRequest(url, size: size, mode: mode)
    if let asked = request.url { ArtworkFreshness.checkIfDue(asked) }
    return request
  }

  /// The original file of `url`, under the same disk key as every sized request for it.
  static func originalRequest(_ url: URL) -> ImageRequest {
    let url = WorkerArtwork.daily(url)
    var request = ImageRequest(url: url)
    if let id = WorkerArtwork.cacheID(for: url) { request.imageID = id }
    return request
  }

  private static func makeRequest(_ url: URL, size: CGSize, mode: ResizeMode) -> ImageRequest {
    // A still marked as a spoiler (`EpisodeSpoilers.blurred`): the same file, blurred after
    // the resize. The mark leaves the URL here, so the download and disk cache are shared.
    let (unspoiled, spoiler) = EpisodeSpoilers.unmarked(url)
    let (plain, isHero) = HeroStill.unmarked(unspoiled)
    let size = bucketedSize(size, mode: mode)
    let url = WorkerArtwork.daily(WideArtwork.sized(plain, forPoints: size))
    let blur: [any ImageProcessing] = spoiler ? [ImageProcessors.GaussianBlur(radius: 24)] : []
    // After resize (and after a logo lift): HDR / Display P3 → 8-bit sRGB. Disk
    // still holds original bytes; memory holds the 8-bit raster. `.zero` is the
    // full file, so it needs the same conversion as a bucketed poster.
    let srgb: [any ImageProcessing] = [ArtworkSRGBProcessor()]
    guard size != .zero else {
      let check: [any ImageProcessing] = isHero ? [HeroStillProcessor(wide: plain)] : []
      var request = ImageRequest(url: url, processors: check + srgb + blur)
      if let id = WorkerArtwork.cacheID(for: url) { request.imageID = id }
      return request
    }
    // Nuke's `unit: .points` multiplies by `Screen.scale`. On iOS/tvOS that is the
    // display scale; on **macOS Nuke hardcodes scale to 1** (see Nuke `Graphics.swift`
    // `enum Screen`). Passing card point sizes with `.points` therefore decoded 1×
    // bitmaps for Retina Macs — soft posters on every Home/Series rail (KP-14).
    // Convert to pixels ourselves with the densest attached screen (≥2 when unknown).
    let target = macOSPixelSize(forPoints: size)
    let unit: ImageProcessingOptions.Unit = target.unit
    let box = cappedSize(target.size, unit: unit, mode: mode)
    let processors: [any ImageProcessing]
    switch mode {
    case .fill:
      processors = [ImageProcessors.Resize(size: box, unit: unit, contentMode: .aspectFill, crop: true)]
    case .fillTop:
      // Exact pixel box, top-aligned — SwiftUI `.top` cannot undo Nuke's centre crop.
      let pixels = pixelDimensions(box, unit: unit)
      processors = [TopAlignedFillProcessor(pixelSize: CGSize(width: pixels.width.rounded(),
                                                              height: pixels.height.rounded()))]
    case .fit:
      processors = [ImageProcessors.Resize(size: box, unit: unit, contentMode: .aspectFit, crop: false)]
    case .logo:
      processors = [ImageProcessors.Resize(size: box, unit: unit, contentMode: .aspectFit, crop: false),
                    LogoContrastProcessor()]
    case .companyMark:
      processors = [CompanyMarkProcessor(box: size, scale: companyMarkScale)]
    }
    let pixels = pixelDimensions(box, unit: unit)
    let maxPixel = max(pixels.width, pixels.height)
    // A small copy (the page's 160×90 blur) is fetched and decoded small: it says nothing
    // about the file.
    let showsFileSize = min(maxPixel, CGFloat(WideArtwork.pixelWidth(forPoints: size)))
      >= HeroStill.minimumPixelWidth
    let check: [any ImageProcessing] = isHero && showsFileSize ? [HeroStillProcessor(wide: plain)] : []
    var request = ImageRequest(url: url, processors: check + processors + srgb + blur)
    // One picture, one entry, whatever day and with whatever ids it is asked (`ArtworkKeptCopy`).
    if let id = WorkerArtwork.cacheID(for: url) { request.imageID = id }
    // A company's mark is cut out of the whole file and only then made small.
    if maxPixel > 0, mode != .companyMark {
      request.thumbnail = ImageRequest.ThumbnailOptions(maxPixelSize: Float(maxPixel))
    }
    return request
  }

  /// Shrink a request box so the longer side is at most ``maxDecodePixels(for:)``.
  private static func cappedSize(_ size: CGSize, unit: ImageProcessingOptions.Unit,
                                 mode: ResizeMode) -> CGSize {
    let pixels = pixelDimensions(size, unit: unit)
    let longest = max(pixels.width, pixels.height)
    let cap = maxDecodePixels(for: mode)
    guard longest > cap, longest > 0 else { return size }
    let factor = cap / longest
    return CGSize(width: size.width * factor, height: size.height * factor)
  }

  private static func pixelDimensions(_ size: CGSize, unit: ImageProcessingOptions.Unit) -> CGSize {
    if unit == .pixels { return size }
    let scale = displayScale
    return CGSize(width: size.width * scale, height: size.height * scale)
  }

  /// Point box → Nuke resize unit. macOS always uses `.pixels` at display scale;
  /// other platforms keep Nuke's `.points` (it already multiplies by scale).
  ///
  /// Floor 2 is KP-14 (Nuke's macOS `Screen.scale` is 1; 1× requests made Retina
  /// posters soft). The signpost cache (`displayScale`) must not feed this — a
  /// 1× snapshot would halve request pixels and miss the memory cache.
  private static func macOSPixelSize(forPoints size: CGSize) -> (size: CGSize, unit: ImageProcessingOptions.Unit) {
#if os(macOS)
    let scale = macOSRequestScale
    return (CGSize(width: size.width * scale, height: size.height * scale), .pixels)
#else
    return (size, .points)
#endif
  }

  /// Pixels per point of a company's mark, at least 2 like every other request.
  static var companyMarkScale: CGFloat {
#if os(macOS)
    macOSRequestScale
#else
    max(displayScale, 2)
#endif
  }

#if os(macOS)
  /// Live screen scale for **requests**, ≥2. Independent of the signpost cache.
  static var macOSRequestScale: CGFloat {
    max(NSScreen.screens.map(\.backingScaleFactor).max() ?? 2, 2)
  }
#endif

  /// Already-decoded art at this size, or nil. Synchronous on purpose: a cell calls this
  /// while configuring so a recycled tile never paints a placeholder.
  ///
  /// `mode` is part of the cache key. A logo warmed with `.fit` is invisible to a
  /// `.fill` probe (and the reverse would centre-crop the PNG).
  public static func cachedImage(for url: URL, size: CGSize = .zero, mode: ResizeMode = .fill) -> PlatformImage? {
    pipeline.cache[request(url, size: size, mode: mode)]?.image
  }

  /// A picture decoded outside the pipeline (the person page's portrait), kept under this
  /// URL's full-size key: the gallery's flying copy draws it from the first frame instead
  /// of an empty slot while the same file is fetched again.
  public static func remember(_ image: PlatformImage, for url: URL) {
    let key = request(url)
    guard pipeline.cache[key] == nil else { return }
    pipeline.cache[key] = ImageContainer(image: image)
  }

  /// The same picture under a title's other address (its TMDB route and its Кинопаб one): what is
  /// decoded of `shown` is kept for `next` too, at every size asked for, with its language and
  /// colours. A page that takes over from one drawn by the other id then paints it on the first
  /// frame instead of loading it again. A picture `next` already has stays.
  public static func adopt(_ shown: URL, as next: URL) {
    guard shown != next else { return }
    for variant in seen.withLock({ $0.variants[shown] ?? [] }) {
      let key = makeRequest(next, size: variant.size, mode: variant.mode)
      guard pipeline.cache[key] == nil,
            let picture = pipeline.cache[makeRequest(shown, size: variant.size, mode: variant.mode)] else { continue }
      pipeline.cache[key] = picture
      noteSeen(next, size: variant.size, mode: variant.mode)
      if workerLanguage(on: next) == nil {
        rememberWorkerLanguage(requestURL: next, language: workerLanguage(on: shown))
      }
      if colors(for: next) == nil, let known = colors(for: shown) { colorsByRequestURL.set(known, for: next) }
    }
  }

  /// Original file bytes already on disk for this URL, if any. AVKit's Info tab wants
  /// JPEG/PNG; the caller decides whether these bytes are that, or to re-encode a decode.
  public static func cachedOriginalData(for url: URL) -> Data? {
    // Originals are stored under a key without processors.
    var original = request(url)
    original.processors = []
    return pipeline.cache.cachedData(for: original)
  }

  /// Any size of this URL already decoded in memory — the largest this session asked
  /// for — or nil. For a stand-in that only has to be there at once (the title page's
  /// blurred backdrop placeholder is the card's poster, decoded at the card's size).
  public static func anyCachedImage(for url: URL) -> PlatformImage? {
    let variants = seen.withLock { $0.variants[url] ?? [] }
      .sorted { $0.size.width * $0.size.height > $1.size.width * $1.size.height }
    for variant in variants {
      if let image = pipeline.cache[makeRequest(url, size: variant.size, mode: variant.mode)]?.image {
        return image
      }
    }
    return nil
  }

  /// What is decoded of this picture under any address: this URL at any size, else the same
  /// picture asked for at another width (the drop-down's small poster for the results row), or
  /// by the title's other id. Only until the picture itself is here: it may be tiny.
  public static func standIn(for url: URL) -> PlatformImage? {
    if let own = anyCachedImage(for: url) { return own }
    for picture in ArtworkSizes.pictures(of: url) {
      let asked = seen.withLock { seen in
        (seen.addresses[picture] ?? []).filter { $0 != url }.map { ($0, seen.variants[$0] ?? []) }
      }
      var best: PlatformImage?
      for (address, variants) in asked {
        for variant in variants where variant.mode != .logo && variant.mode != .companyMark {
          guard let image = pipeline.cache[makeRequest(address, size: variant.size, mode: variant.mode)]?.image,
                image.size.width > (best?.size.width ?? 0) else { continue }
          best = image
        }
      }
      if let best { return best }
    }
    return nil
  }

  /// Title-logo cache probe. Same key as ``logoImage(for:)`` / ``logoWithSource(for:)``.
  public static func cachedLogo(for url: URL) -> PlatformImage? {
    cachedImage(for: url, size: logoDecodeSize, mode: .logo)
  }

  /// The host answered that the file is not there (404 / 410). A timeout, a dropped
  /// connection or a cancelled transfer says nothing about the file and is not a miss:
  /// `FallbackRemoteImage` asks again for those instead of settling on a lower rung.
  public static func isDefinitiveMiss(_ error: any Error) -> Bool {
    if HeroStill.isUnfit(error) { return true }
    guard case ImagePipeline.Error.dataLoadingFailed(let underlying) = error,
          case DataLoader.Error.statusCodeUnacceptable(let code) = underlying else { return false }
    return code == 404 || code == 410
  }

  /// Decode (or cache-hit) off the call site's actor. `FallbackRemoteImage` and
  /// `ArtworkImage` go through this so they never import Nuke.
  ///
  /// `mode` defaults to `.fill` (stills / backdrops). Logos go through ``logoImage(for:)`` (`.logo`).
  public static func image(for url: URL, size: CGSize = .zero, mode: ResizeMode = .fill) async throws -> PlatformImage {
    try await tracedResponse(url, size: size, mode: mode).image
  }

  /// A full-screen picture shown once and gone (the Apple TV screen saver): taken from memory
  /// when it is there, never kept in it, so a run of them does not push the page's own out.
  public static func passingImage(for url: URL, size: CGSize, mode: ResizeMode) async throws -> PlatformImage {
    var passing = request(url, size: size, mode: mode)
    passing.options.insert(.disableMemoryCacheWrites)
    do {
      return try await pipeline.image(for: passing)
    } catch {
      if isDefinitiveMiss(error) { noteMiss(url) }
      throw error
    }
  }

  /// Title-logo decode. Same key as ``cachedLogo(for:)``.
  public static func logoImage(for url: URL) async throws -> PlatformImage {
    try await image(for: url, size: logoDecodeSize, mode: .logo)
  }

  /// Warm the data cache for art that is about to appear (context-menu preview, etc.).
  /// Bytes only — same policy as `TVUIKitRemoteImage.prefetch`.
  public static func prefetch(_ urls: [URL?]) {
    let requests = urls.compactMap { $0 }.map { request($0) }
    guard !requests.isEmpty else { return }
    prefetcher.startPrefetching(with: requests)
  }

  private static let prefetcher: ImagePrefetcher = {
    let prefetcher = ImagePrefetcher(pipeline: pipeline, destination: .diskCache)
    prefetcher.priority = .high
    return prefetcher
  }()

  /// `image(for:)`, plus where it came from: the URL that answered after redirects
  /// (nil from a cache, which does not keep it), the worker language stamp when the
  /// final URL or `Content-Language` carries `ru` / `en` / `und`, and the tier —
  /// `memory`, `disk` or `network`. For the source log and hero captions.
  ///
  /// `mode` is part of the decode, the same as `request`: `.fill` centre-crops, `.fit`
  /// keeps the whole picture. A caller that passes `.fit` to `load` and then forgets it
  /// here gets a cropped bitmap back.
  public static func imageWithSource(for url: URL, size: CGSize = .zero,
                                     mode: ResizeMode = .fill) async throws
    -> (image: PlatformImage, answered: URL?, language: WorkerArtworkLanguageTag?, tier: String) {
    let response = try await tracedResponse(url, size: size, mode: mode)
    let tier = cacheTier(response.cacheType)
    let answered = response.urlResponse?.url
    let header = (response.urlResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Language")
    var language = WorkerArtworkLanguageTag.resolved(answeredURL: answered, contentLanguageHeader: header)
    if language == nil {
      language = rememberedWorkerLanguage(for: url)
    } else {
      rememberWorkerLanguage(requestURL: url, language: language)
    }
    return (response.image, answered, language, tier)
  }

  /// Title-logo decode plus worker language stamp. Same key as ``cachedLogo(for:)``.
  public static func logoWithSource(for url: URL) async throws
    -> (image: PlatformImage, answered: URL?, language: WorkerArtworkLanguageTag?, tier: String) {
    try await imageWithSource(for: url, size: logoDecodeSize, mode: .logo)
  }

  /// Language stamp when the URL is already the worker's durable path (cache hit).
  public static func workerLanguage(on url: URL) -> WorkerArtworkLanguageTag? {
    if let stamped = WorkerArtworkLanguageTag.parseStampedURL(url) { return stamped }
    return rememberedWorkerLanguage(for: url)
  }

  /// Follows the worker redirect when Nuke has bytes but no stamp (disk/memory hit).
  public static func fetchWorkerLanguageStamp(for requestURL: URL) async -> WorkerArtworkLanguageTag? {
    if let known = workerLanguage(on: requestURL) { return known }
    var request = URLRequest(url: requestURL)
    request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    request.timeoutInterval = 15
    request.setValue(workerHTTPAcceptLanguage, forHTTPHeaderField: "Accept-Language")
    let activity = NetworkActivity.begin(request)
    defer { NetworkActivity.end(activity) }
    if DebugTrace.artwork { networkLog.debug("language \(requestURL.absoluteString, privacy: .public)") }
    guard let (_, response) = try? await URLSession.shared.data(for: request),
          let http = response as? HTTPURLResponse,
          let final = http.url else { return nil }
    let header = http.value(forHTTPHeaderField: "Content-Language")
    let language = WorkerArtworkLanguageTag.resolved(
      answeredURL: final,
      contentLanguageHeader: header
    )
    rememberWorkerLanguage(requestURL: requestURL, language: language)
    return language
  }

  private static var workerHTTPAcceptLanguage: String {
    TitleImageRoute.appLanguage == "en" ? "en-US,en;q=0.9" : "ru"
  }

  private static func rememberWorkerLanguage(requestURL: URL, language: WorkerArtworkLanguageTag?) {
    guard let language else { return }
    workerLanguageByRequestURL.set(language, for: requestURL)
  }

  private static func rememberedWorkerLanguage(for requestURL: URL) -> WorkerArtworkLanguageTag? {
    workerLanguageByRequestURL.value(for: requestURL)
  }

  // MARK: - Accounting, for Settings › Storage

  public static var memoryBytes: Int { memoryCache.totalCost }

  /// Walks the cache directory, so call it off a hot path.
  public static var diskBytes: Int { diskCache?.totalSize ?? 0 }

  /// Pictures this session asked for, grouped by what the URL is, with the
  /// original file's size when it is already on disk. Nuke names cache files
  /// by hash, so a logo count cannot be read back from the directory alone.
  public struct UsageGroup: Sendable, Equatable {
    public var id: String
    public var count: Int
    public var bytes: Int64
  }

  public static func sessionGroups() -> [UsageGroup] {
    let urls = seen.withLock { Array($0.variants.keys) }
    let order = ["logos", "posters", "backdrops", "stills", "people", "other"]
    var buckets: [String: (count: Int, bytes: Int64)] = [:]
    for url in urls {
      let id = usageKind(for: url)
      var bucket = buckets[id] ?? (0, 0)
      bucket.count += 1
      bucket.bytes += storedBytes(for: url)
      buckets[id] = bucket
    }
    return order.compactMap { id in
      guard let bucket = buckets[id], bucket.count > 0 else { return nil }
      return UsageGroup(id: id, count: bucket.count, bytes: bucket.bytes)
    }
  }

  private static func usageKind(for url: URL) -> String {
    let path = url.path.lowercased()
    let host = url.host?.lowercased() ?? ""
    if path.contains("/logo/") || path.contains("/img/logo") { return "logos" }
    if path.contains("/backdrop/") { return "backdrops" }
    if path.contains("/poster/") { return "posters" }
    if path.contains("/thumb/") || path.contains("/thumbnail/") || path.contains("/still") {
      return "stills"
    }
    if host.contains("pushbr") || path.contains("/person") || path.contains("/cast") {
      return "people"
    }
    return "other"
  }

  /// File size of the original bytes. Reading the data would pull the whole
  /// picture cache into memory just to count it.
  private static func storedBytes(for url: URL) -> Int64 {
    let key = pipeline.cache.makeDataCacheKey(for: originalRequest(url))
    guard let file = diskCache?.url(for: key) else { return 0 }
    let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize
    return Int64(size ?? 0)
  }

  public static func clearCaches() {
    memoryCache.removeAll()
    diskCache?.removeAll()
    seen.withLock { $0 = Seen() }
    workerLanguageByRequestURL.removeAll()
    colorsByRequestURL.removeAll()
    colorProbeMisses.removeAll()
    keptCopies.removeAll()
#if os(tvOS)
    TVUIKitCollectionFan.clearCache()
#endif
  }

  /// Drops one title's pictures: the decoded sizes this session actually asked for,
  /// and the original bytes on disk. Other titles stay.
  public static func remove(urls: some Sequence<URL>) {
    let unique = Array(Set(urls))
    guard !unique.isEmpty else { return }
    let variants: [(URL, SeenVariant)] = seen.withLock { table in
      var variants: [(URL, SeenVariant)] = []
      for url in unique {
        if let stored = table.variants[url] {
          variants.append(contentsOf: stored.map { (url, $0) })
        }
        table.variants[url] = nil
      }
      return variants
    }
    for (url, variant) in variants {
      pipeline.cache.removeCachedImage(
        for: makeRequest(url, size: variant.size, mode: variant.mode),
        caches: .memory
      )
    }
    for url in unique {
      let bare = originalRequest(url)
      pipeline.cache.removeCachedData(for: bare)
      pipeline.cache[bare] = nil
      // Only when the copy remembered is this one, not the one of a later edit.
      if let asked = bare.url, keptCopies.value(for: asked)?.edit == WorkerArtwork.editToken(of: asked) {
        keptCopies.remove([asked])
      }
    }
    workerLanguageByRequestURL.remove(unique)
    colorsByRequestURL.remove(unique)
    colorProbeMisses.remove(unique)
  }

  /// Drops the decoded sizes of one title picture (``WorkerArtwork/cacheID(for:)``) after its
  /// file was replaced on disk.
  static func dropDecoded(_ id: String) {
    let variants = seen.withLock { table in
      table.variants.filter { WorkerArtwork.cacheID(for: WorkerArtwork.daily($0.key)) == id }
    }
    for (url, sizes) in variants {
      for variant in sizes {
        pipeline.cache.removeCachedImage(for: makeRequest(url, size: variant.size, mode: variant.mode),
                                         caches: .memory)
      }
    }
  }

  /// Keeps what the worker says about a picture in its headers: colours and language.
  static func noteStamps(of response: HTTPURLResponse, for url: URL) {
    if let colors = response.value(forHTTPHeaderField: ArtworkColors.header).flatMap(ArtworkColors.init(rawValue:)) {
      colorsByRequestURL.set(colors, for: url)
    }
    if WorkerArtwork.isTitleRoute(url) {
      rememberWorkerLanguage(requestURL: url, language: WorkerArtworkLanguageTag.resolved(
        answeredURL: response.url, contentLanguageHeader: response.value(forHTTPHeaderField: "Content-Language")))
    }
  }

  private struct SeenVariant: Hashable, Sendable {
    var size: CGSize
    var mode: ResizeMode
  }

  /// Sizes this process has asked Nuke to decode, so Settings and "remove this
  /// title" can name the memory entries. Touched from card layout on the main
  /// actor and from cache clearing, which is why it is a mutex and not a global.
  private static let seen = Mutex(Seen())

  private struct Seen: Sendable {
    var variants: [URL: Set<SeenVariant>] = [:]
    /// The addresses one picture was asked for by (``ArtworkSizes/picture(of:)``).
    var addresses: [String: Set<URL>] = [:]
  }

  private static func noteSeen(_ url: URL, size: CGSize, mode: ResizeMode) {
    let size = bucketedSize(size, mode: mode)
    let isNew = seen.withLock { seen in
      let isNew = seen.variants[url] == nil
      seen.variants[url, default: []].insert(SeenVariant(size: size, mode: mode))
      return isNew
    }
    // Once per address: this runs for every card a scroll lays out.
    guard isNew, let picture = ArtworkSizes.picture(of: url) else { return }
    seen.withLock { _ = $0.addresses[picture, default: []].insert(url) }
  }

  // MARK: - Decode size / signposts

  /// Drawn box in points → pixels the pipeline will actually decode. `.zero` means
  /// full source resolution (no downsample). Caps at ``maxDecodePixels(for:)``.
  /// Uses ``bucketedSize(_:mode:)`` so signposts match the request that is cached.
  public static func pixelSize(forPoints size: CGSize, mode: ResizeMode = .fill) -> CGSize {
    guard size != .zero else { return .zero }
    let size = bucketedSize(size, mode: mode)
    let target = macOSPixelSize(forPoints: size)
    let box = cappedSize(target.size, unit: target.unit, mode: mode)
    return pixelDimensions(box, unit: target.unit)
  }

  /// Decoded bitmap bytes (row × height), or a 4-bytes-per-pixel estimate.
  public static func decodedByteCount(_ image: PlatformImage) -> Int {
#if os(macOS)
    if let rep = image.representations.first as? NSBitmapImageRep {
      return max(rep.bytesPerRow * rep.pixelsHigh, 0)
    }
    let pixels = image.representations.first
    let width = pixels?.pixelsWide ?? Int(image.size.width)
    let height = pixels?.pixelsHigh ?? Int(image.size.height)
    return max(width * height * 4, 0)
#else
    if let cg = image.cgImage {
      return max(cg.bytesPerRow * cg.height, 0)
    }
    let scale = image.scale
    return max(Int(image.size.width * scale * image.size.height * scale * 4), 0)
#endif
  }

  public static func noteDisplayed(_ image: PlatformImage, url: URL, size: CGSize) {
    PerfSignpost.emitArtworkDisplay(
      url: url,
      bytes: decodedByteCount(image),
      pixelSize: pixelSize(forPoints: size)
    )
  }

  /// Last scale seen on the main actor. `pixelSize` / `tracedResponse` run off-main
  /// (`async` Nuke); `UITraitCollection.current` and `NSScreen.screens` are undefined
  /// there and often report 1.0 on Apple TV 4K (2×). Signposts only — not requests.
  private static let cachedDisplayScale = Mutex<CGFloat>(0)

  @MainActor
  private enum DisplayScaleObserver {
    static var token: (any NSObjectProtocol)?
#if os(iOS) || os(visionOS)
    static var sceneToken: (any NSObjectProtocol)?
#endif
  }

  @MainActor
  private enum CacheEvictionObserver {
    static var started = false
    static var tokens: [any NSObjectProtocol] = []
  }

  /// Snapshot the screen scale on the main actor for **signposts** (`pixelSize`
  /// off-main). Does not change Nuke request sizes.
  ///
  /// Reads the screen / window traits — never `UITraitCollection.current` outside
  /// a trait context (that is often 1.0 in `App.init`, while Apple TV 4K is 2×).
  @MainActor
  public static func rememberDisplayScale() {
#if os(macOS)
    cacheDisplayScale(
      NSScreen.main?.backingScaleFactor
        ?? NSScreen.screens.map(\.backingScaleFactor).max()
        ?? 2
    )
#else
    cacheDisplayScale(liveUIKitDisplayScale())
#endif
  }

#if !os(macOS)
  @MainActor
  private static func liveUIKitDisplayScale() -> CGFloat {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
    if let scene {
      let window = scene.windows.first(where: \.isKeyWindow) ?? scene.windows.first
#if !os(visionOS)
      // visionOS has no `UIScreen`; the traits below carry the scale there.
      let scale = window?.screen.scale ?? scene.screen.scale
      if scale > 0 { return scale }
#endif
      let traits = window?.traitCollection.displayScale ?? scene.traitCollection.displayScale
      if traits > 0 { return traits }
    }
    let traits = UITraitCollection.current.displayScale
    return traits > 0 ? traits : 1
  }
#endif

  /// Call once at launch. Re-snapshots when the screen configuration changes —
  /// not on every artwork load. Also starts memory/disk eviction observers.
  @MainActor
  public static func startRememberingDisplayScale() {
    rememberDisplayScale()
    startCacheEviction()
    guard DisplayScaleObserver.token == nil else { return }
#if os(macOS)
    DisplayScaleObserver.token = NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification,
      object: nil,
      queue: .main
    ) { _ in
      MainActor.assumeIsolated { rememberDisplayScale() }
    }
#else
#if !os(visionOS)
    // visionOS has no `UIScreen` modes; scene activation below covers it.
    DisplayScaleObserver.token = NotificationCenter.default.addObserver(
      forName: UIScreen.modeDidChangeNotification,
      object: nil,
      queue: .main
    ) { _ in
      MainActor.assumeIsolated { rememberDisplayScale() }
    }
#endif
#if os(iOS) || os(visionOS)
    // Foldable / multi-scene: screen mode often does not change when the window
    // geometry does (iPhone Duo). Re-read scale when a scene activates.
    DisplayScaleObserver.sceneToken = NotificationCenter.default.addObserver(
      forName: UIScene.didActivateNotification,
      object: nil,
      queue: .main
    ) { _ in
      MainActor.assumeIsolated { rememberDisplayScale() }
    }
#endif
#endif
  }

  /// Memory TTL + aggressive trim on pressure/background (tvOS/iOS). Disk LRU
  /// size sweep plus ``diskEntryMaxAge`` — both off the main thread.
  ///
  /// Nuke's `ImageCache` already `removeAll`s on `DispatchSourceMemoryPressure`
  /// and trims to 10 % on `didEnterBackground`. We still observe the UIKit
  /// names so a warning that did not go through that source is handled, and so
  /// the disk age floor runs at the same moment.
  @MainActor
  public static func startCacheEviction() {
    scheduleDiskSweep()
    guard !CacheEvictionObserver.started else { return }
    CacheEvictionObserver.started = true
#if os(iOS) || os(visionOS) || os(tvOS)
    let center = NotificationCenter.default
    CacheEvictionObserver.tokens = [
      center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification,
                         object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { trimMemoryForWarning() }
      },
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                         object: nil, queue: .main) { _ in
        MainActor.assumeIsolated {
          trimMemoryForBackground()
          scheduleDiskSweep()
        }
      }
    ]
#endif
  }

  /// Drop every decoded image. Memory warning: the process is about to be jetsam'd.
  public static func trimMemoryForWarning() {
    memoryCache.removeAll()
  }

  /// Keep a tenth of the budget so a return to Home is not a cold decode of the
  /// current hero, but the rest of the session is gone.
  public static func trimMemoryForBackground() {
    memoryCache.trim(toCost: memoryByteLimit / 10)
    memoryCache.trim(toCount: max(memoryCountLimit / 10, 1))
  }

  /// Size LRU (`DataCache.sweep`) and the age floor. Never on the hot path:
  /// `DataCache.queue` is utility I/O; `sweep()` hops there via `sync`, so we
  /// bounce off a detached task instead of the main thread.
  public static func scheduleDiskSweep() {
    guard let cache = diskCache else { return }
    let path = cache.path
    let maxAge = diskEntryMaxAge
    cache.queue.async {
      removeExpiredDiskEntries(in: path, olderThan: maxAge)
    }
    Task.detached(priority: .utility) {
      cache.sweep()
    }
  }

  /// Files whose content-access date is older than `maxAge`. Hidden Nuke staging
  /// files (`.tmp`, `.data-cache-info`) are skipped.
  public static func expiredDiskURLs(in directory: URL, olderThan maxAge: TimeInterval,
                                     now: Date = Date()) -> [URL] {
    guard maxAge > 0,
          let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentAccessDateKey],
            options: .skipsHiddenFiles
          ) else { return [] }
    let cutoff = now.addingTimeInterval(-maxAge)
    return urls.filter { url in
      let accessed = (try? url.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate)
        ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ?? Date()
      return accessed < cutoff
    }
  }

  static func removeExpiredDiskEntries(in directory: URL, olderThan maxAge: TimeInterval,
                                       now: Date = Date()) {
    for url in expiredDiskURLs(in: directory, olderThan: maxAge, now: now) {
      try? FileManager.default.removeItem(at: url)
    }
  }

  public static func cacheDisplayScale(_ scale: CGFloat) {
    cachedDisplayScale.withLock { $0 = max(scale, 1) }
  }

  /// Safe from any actor. Uses the last main-actor snapshot, or a platform
  /// default — never `UITraitCollection.current` off the main actor.
  public static var displayScale: CGFloat {
    let cached = cachedDisplayScale.withLock { $0 }
    if cached > 0 { return cached }
#if os(tvOS)
    return 2
#elseif os(macOS)
    return 2
#else
    return 3
#endif
  }

  private static func cacheTier(_ type: ImageResponse.CacheType?) -> String {
    switch type {
    case .memory: "memory"
    case .disk: "disk"
    case .none: "network"
    @unknown default: "unknown"
    }
  }

  /// The pipeline decodes at the priority of whoever asked, and the system scales JPEGs in a few
  /// places shared by the whole app: a picture warmed ahead at Utility held one while the
  /// picture on screen waited for it (Xcode's «Hang Risk … waiting on a lower QoS thread» at
  /// `ArtworkSRGB.render`, 2027-01-01; in a probe 8 draws of 20, none at equal priorities).
  /// So a quiet ask is decoded at the same priority, and is last in the pipeline's own queues
  /// instead: a picture on screen goes ahead of it there, and raises it when it is the same one.
  private static func startedTask(_ request: ImageRequest) async -> ImageTask {
    guard Task.currentPriority <= .utility else { return pipeline.imageTask(with: request) }
    var quiet = request
    quiet.priority = .low
    return await Task.detached(priority: .userInitiated) { [quiet] in pipeline.imageTask(with: quiet) }.value
  }

  private static func tracedResponse(_ url: URL, size: CGSize, mode: ResizeMode) async throws
    -> ImageResponse {
    let imageRequest = request(url, size: size, mode: mode)
    let pixels = pixelSize(forPoints: size, mode: mode)
    let interval = PerfSignpost.beginArtworkRequest(url: url, pixelSize: pixels)
    do {
      let response = try await startedTask(imageRequest).response
      interval.endArtwork(
        tier: cacheTier(response.cacheType),
        bytes: decodedByteCount(response.image),
        pixelSize: pixels
      )
      ArtworkSizes.arrived(url)
      return response
    } catch {
      interval.endArtwork(tier: "error", bytes: 0, pixelSize: pixels)
      if isDefinitiveMiss(error) { noteMiss(url) }
      if HeroStill.isUnfit(error) { await HeroStill.shared.noteUnfit() }
      throw error
    }
  }

  /// URLs that answered 404 / 410 a moment ago. Nothing is cached for a miss, so a
  /// cache probe alone let the Home hero warm-up ask a title's absent logo again on
  /// every turn (every ~8 s, as long as the carousel ran).
  private static let misses = Mutex<[URL: Date]>([:])
  static let missMemory: TimeInterval = 2 * 60

  private static func noteMiss(_ url: URL) {
    misses.withLock { misses in
      if misses.count > 2_000 { misses.removeAll(keepingCapacity: true) }
      misses[url] = Date()
    }
  }

  /// True when `url` answered 404 / 410 within ``missMemory``.
  public static func missedRecently(_ url: URL) -> Bool {
    misses.withLock { misses in
      misses[url].map { Date().timeIntervalSince($0) < missMemory } ?? false
    }
  }
}

extension MediaCardContextPreviewSpec {
  /// Decoded already, nothing is fetched for it.
  var standIn: PlatformImage? {
    guard waitsWithCover else { return nil }
    return artworkURLs.lazy.compactMap { Artwork.standIn(for: $0) }.first
  }

  func loadImage() async -> PlatformImage? {
    if reusesShelfArtwork {
      for url in artworkURLs {
        if let image = Artwork.anyCachedImage(for: url) { return image }
      }
    }
    for url in artworkURLs {
      if Task.isCancelled { return nil }
      if let image = try? await Artwork.image(for: url, size: artSize, mode: .fit) {
        return image
      }
    }
    return nil
  }
}

/// Reports worker image routes and resolves direct kino.pub artwork mirrors inside
/// the download, so Nuke still coalesces and caches under the requested URL.
final class ArtworkDataLoader: DataLoading, Sendable {
  private static let mirrorAttemptTimeout: TimeInterval = 4
  private let inner: DataLoader
  /// The other address of a picture: the worker's own for one on the image host
  /// (`ImageHost.direct`), ours for a YouTube still (`ImageHost.youTubeStill`).
  private let direct: @Sendable (URL) -> URL?
  private let imageHost: ImageHostHealth
  /// YouTube's picture host apart: its silence says nothing about ours.
  private let youTubeHost = ImageHostHealth()
  private let connections: ArtworkConnections

  /// Our address for one of TMDB's own pictures (`ImageHost.ours`).
  private let ours: @Sendable (URL) -> URL?

  init(_ inner: DataLoader, direct: @escaping @Sendable (URL) -> URL? = {
         ImageHost.direct($0) ?? ImageHost.youTubeStill($0)
       },
       ours: @escaping @Sendable (URL) -> URL? = { ImageHost.ours($0) },
       health: ImageHostHealth = ImageHostHealth()) {
    self.imageHost = health
    self.inner = inner
    self.connections = ArtworkConnections(inner.session)
    self.direct = direct
    self.ours = ours
  }

  func loadData(
    with asked: URLRequest,
    didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
    completion original: @escaping @Sendable (Error?) -> Void
  ) -> any Cancellable {
    // No picture is asked from image.tmdb.org itself, whoever built its address. Nuke keeps
    // it under the address it was asked for.
    let request: URLRequest = {
      guard let url = asked.url, let ours = ours(url) else { return asked }
      var rewritten = asked
      rewritten.url = ours
      return rewritten
    }()
    // No network (a plane): a picture kept with a download answers instead, at any size
    // (`OfflineArtwork`). Only after the load fails, so online the picture is the
    // worker's current one.
    let completion: @Sendable (Error?) -> Void = { error in
      if let error, Self.isOffline(error), let url = request.url,
         let kept = OfflineArtwork.data(for: url),
         let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
        didReceiveData(kept, response)
        original(nil)
        return
      }
      original(error)
    }
    if let url = request.url, let cache = Artwork.diskCache, let kept = Artwork.adoptKeptCopy(for: url, in: cache),
       let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
      if DebugTrace.artwork { Artwork.networkLog.debug("kept \(url.absoluteString, privacy: .public)") }
      return MirrorLoad(task: Task {
        didReceiveData(kept, response)
        completion(nil)
        // Nuke files it under its new key first.
        try? await Task.sleep(for: .seconds(1))
        ArtworkFreshness.checkIfDue(url)
      })
    }
    if DebugTrace.artwork { Artwork.networkLog.debug("image \(request.url?.absoluteString ?? "", privacy: .public)") }
    if let url = request.url, let candidates = KinoPubArtworkCDN.origins(for: url) {
      return MirrorLoad(task: Task {
        var attempt = request
        attempt.timeoutInterval = Self.mirrorAttemptTimeout
        var lastError: Error = URLError(.badServerResponse)
        var wasRecovered = false
        var index = 0
        while index < candidates.count {
          guard !Task.isCancelled else { return }
          let start = Date()
          attempt.url = candidates[index]
          do {
            let (data, response) = try await connections.data(for: attempt)
            if let error = DataLoader.validate(response: response) { throw error }
            // A block page or a PNG "processing" frame can be an HTTP 200.
            guard data.starts(with: [0xff, 0xd8, 0xff]) else {
              throw URLError(.cannotDecodeContentData)
            }
            guard !Task.isCancelled else { return }
            didReceiveData(data, response)
            completion(nil)
            return
          } catch {
            lastError = error
            // The name was wrong, not the mirror: the same one again, once.
            if !wasRecovered, !Task.isCancelled,
               await EncryptedDNS.shared.helps(host: candidates[index].host, error: error, since: start) {
              wasRecovered = true
            } else {
              index += 1
            }
          }
        }
        if !Task.isCancelled { completion(lastError) }
      })
    }
    let (didReceiveData, finished) = Self.notingStamps(of: request, didReceiveData, completion)
    guard let url = request.url, NetworkActivity.reportsArtworkRequest(url) else {
      return load(request, didReceiveData: didReceiveData, completion: finished)
    }
    let token = NetworkActivity.begin(request)
    let box = ActivityReportCancellable(token: token)
    box.hold(load(request, didReceiveData: didReceiveData) { error in
      box.complete()
      finished(error)
    })
    return box
  }

  /// A picture on the image host is also asked from the worker itself when that host goes
  /// silent, a YouTube still from us (`ImageHost`). Any other is asked once more where it is,
  /// which then goes over a new connection (`ArtworkConnections`). Both once more when it was
  /// the network's DNS.
  private func load(
    _ request: URLRequest,
    didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
    completion: @escaping @Sendable (Error?) -> Void
  ) -> any Cancellable {
    guard let url = request.url else {
      return inner.loadData(with: request, didReceiveData: didReceiveData, completion: completion)
    }
    let direct = self.direct(url)
    let imageHost = url.host() == ImageHost.youTubeStillHost ? youTubeHost : self.imageHost
    return MirrorLoad(task: Task {
      var wasRecovered = false
      var order = direct.map { imageHost.isStalled() ? [$0, url] : [url, $0] } ?? [url, url]
      var imageHostFailed = false
      var allSilent = true
      let isSlow = imageHost.isSlow()
      var index = 0
      while index < order.count {
        guard !Task.isCancelled else { return }
        let candidate = order[index]
        let start = Date()
        var attempt = request
        attempt.url = candidate
        let isLast = index == order.count - 1
        attempt.timeoutInterval = ImageHostHealth.timeout(isLast: isLast, isSlow: isSlow, isSameHost: direct == nil)
        do {
          let (data, response) = try await connections.data(for: attempt)
          guard !Task.isCancelled else { return }
          if direct != nil {
            if candidate == url {
              imageHost.noteAnswer()
            } else if imageHostFailed {
              imageHost.noteWorkedAround()
            }
          }
          if let error = DataLoader.validate(response: response) {
            completion(error)
          } else {
            didReceiveData(data, response)
            completion(nil)
          }
          return
        } catch {
          guard !Task.isCancelled else { return }
          if candidate == url { imageHostFailed = true }
          let isSilence = ImageHostHealth.isSilence(error)
          if !isSilence { allSilent = false }
          // Neither address said a word: the network is slow, not one of them. One host
          // alone proves nothing: it may be dead.
          if isLast, allSilent, direct != nil { imageHost.noteBothSilent() }
          // No network at all: the other address is behind the same one. A host that
          // refused would refuse again.
          if isLast || (error as? URLError)?.code == .notConnectedToInternet || (direct == nil && !isSilence) {
            var isRecovered = false
            if !wasRecovered {
              isRecovered = await EncryptedDNS.shared.helps(host: candidate.host, error: error, since: start)
              guard !Task.isCancelled else { return }
            }
            guard isRecovered else {
              completion(error)
              return
            }
            wasRecovered = true
            order = order.prefix(index + 1) + [candidate]
          }
          index += 1
        }
      }
    })
  }

  /// A failure that means no network rather than no picture: a kept picture may stand in.
  static func isOffline(_ error: Error) -> Bool {
    let code: URLError.Code?
    if let urlError = error as? URLError {
      code = urlError.code
    } else if case ImagePipeline.Error.dataLoadingFailed(let underlying) = error, let urlError = underlying as? URLError {
      code = urlError.code
    } else {
      code = nil
    }
    guard let code else { return false }
    return [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost,
            .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
            .secureConnectionFailed].contains(code)
  }

  /// Keeps what the worker says about a picture (its colours, its language, which file it
  /// is) from the first response of a download, under the URL the picture was asked for (the
  /// key every later lookup uses). The copy counts as kept only once all of it has come.
  private static func notingStamps(
    of request: URLRequest,
    _ didReceiveData: @escaping @Sendable (Data, URLResponse) -> Void,
    _ completion: @escaping @Sendable (Error?) -> Void
  ) -> (@Sendable (Data, URLResponse) -> Void, @Sendable (Error?) -> Void) {
    guard let requestURL = request.url else { return (didReceiveData, completion) }
    let first = FirstResponse()
    return ({ data, response in
      if let http = response as? HTTPURLResponse, first.claim(http) {
        Artwork.noteStamps(of: http, for: requestURL)
      }
      didReceiveData(data, response)
    }, { error in
      if error == nil, let http = first.response, WorkerArtwork.isTitleRoute(requestURL) {
        Artwork.keptCopies.set(
          ArtworkKeptCopy(edit: WorkerArtwork.editToken(of: requestURL), day: WorkerArtwork.day(),
                          file: http.value(forHTTPHeaderField: ArtworkKeptCopy.fileHeader) ?? ""),
          for: requestURL)
      }
      completion(error)
    })
  }

  private final class FirstResponse: Sendable {
    private let taken = Mutex<HTTPURLResponse?>(nil)
    var response: HTTPURLResponse? { taken.withLock { $0 } }
    /// True exactly once.
    func claim(_ response: HTTPURLResponse) -> Bool {
      taken.withLock { taken in
        guard taken == nil else { return false }
        taken = response
        return true
      }
    }
  }

  private struct MirrorLoad: Cancellable {
    let task: Task<Void, Never>
    func cancel() { task.cancel() }
  }
}

/// Whether pictures from the image host get through on this network. A picture that stalled
/// there and came from the worker is one strike; two in a row, with no answer from the image
/// host between them, and the worker is asked first for a while. One strike alone may be a
/// title the worker was still building.
final class ImageHostHealth: Sendable {
  /// Silence this long and the other address is asked. A request's timeout counts from the
  /// last byte, so a large picture on a slow network is not cut off while it is coming.
  static let attemptTimeout: TimeInterval = 5
  static let stalledFor: TimeInterval = 10 * 60
  private static let strikesToStall = 2

  /// On a slow network these limits cut off pictures that were only waiting their turn on a
  /// busy connection: a weak Wi-Fi gave nothing for 5 s, then nothing for 15 s from the
  /// worker either, while the pictures that did come took 3 to 9 s (Sasha's Mac,
  /// 2026-12-30). After both addresses stayed silent for one picture, each gets longer for a
  /// while, so a download is not dropped and started over on a link that cannot carry two.
  static let slowAttemptTimeout: TimeInterval = 20
  static let slowLastTimeout: TimeInterval = 30
  static let slowFor: TimeInterval = 5 * 60

  /// The same for a picture with one address only: starting over costs what was already on
  /// its way, so it gets nearly as long as pictures took on that weak Wi-Fi.
  static let sameHostAttemptTimeout: TimeInterval = 8

  static func timeout(isLast: Bool, isSlow: Bool, isSameHost: Bool = false) -> TimeInterval {
    if isSlow { return isLast ? slowLastTimeout : slowAttemptTimeout }
    if isLast { return Artwork.requestTimeout }
    return isSameHost ? sameHostAttemptTimeout : attemptTimeout
  }

  /// The address gave nothing, as against refusing or answering with an error.
  static func isSilence(_ error: any Error) -> Bool {
    guard let code = (error as? URLError)?.code else { return false }
    return code == .timedOut || code == .networkConnectionLost
  }

  private struct State {
    var strikes = 0
    var stalledUntil: Date?
    var slowUntil: Date?
  }
  private let state = Mutex(State())

  func isSlow(now: Date = Date()) -> Bool {
    state.withLock { $0.slowUntil.map { now < $0 } ?? false }
  }

  func noteBothSilent(now: Date = Date()) {
    state.withLock { $0.slowUntil = now.addingTimeInterval(Self.slowFor) }
  }

  func isStalled(now: Date = Date()) -> Bool {
    state.withLock { $0.stalledUntil.map { now < $0 } ?? false }
  }

  func noteAnswer() {
    // One picture that got through does not make a slow network fast.
    state.withLock { $0 = State(slowUntil: $0.slowUntil) }
  }

  func noteWorkedAround(now: Date = Date()) {
    state.withLock {
      $0.strikes += 1
      if $0.strikes >= Self.strikesToStall { $0.stalledUntil = now.addingTimeInterval(Self.stalledFor) }
    }
  }
}

/// The connections pictures come over, a host at a time.
///
/// `URLSession` puts every request to a host on one connection and keeps using it after it
/// has gone silent: on «Трейлеры и видео» of a film with 111 videos the end of the page stood
/// grey for 80 s, every retry timing out on the same connection, and came in 2 to 9 s over a
/// new one (Sasha's Mac, 2027-01-01). So silence gives the host a new session, for every
/// later picture too. Only that host: the others keep theirs.
final class ArtworkConnections: Sendable {
  /// More than this many under way at a host means a fast scroll or a slow network. The next
  /// ones wait a moment first: a card scrolled past by then cancels, and is never asked for.
  static let crowd = 12
  static let crowdPause: Duration = .milliseconds(200)
  /// A replaced session is closed this much later: a request may have just picked it up, and
  /// starting a task in a closed session crashes.
  private static let closesAfter: Duration = .seconds(60)

  private struct State {
    var replaced: [String: URLSession] = [:]
    var underWay: [String: Int] = [:]
  }
  private let shared: URLSession
  private let state = Mutex(State())

  init(_ shared: URLSession) {
    self.shared = shared
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    let host = request.url?.host() ?? ""
    let isCrowded = state.withLock { state in
      state.underWay[host, default: 0] += 1
      return state.underWay[host, default: 0] > Self.crowd
    }
    defer {
      state.withLock { state in
        let left = state.underWay[host, default: 1] - 1
        state.underWay[host] = left > 0 ? left : nil
      }
    }
    if isCrowded { try await Task.sleep(for: Self.crowdPause) }
    let session = self.session(for: host)
    do {
      return try await session.data(for: request)
    } catch {
      if !Task.isCancelled, ImageHostHealth.isSilence(error) { replace(session, for: host) }
      throw error
    }
  }

  func session(for host: String) -> URLSession {
    state.withLock { $0.replaced[host] ?? shared }
  }

  /// A hundred pictures that waited on one connection fail together; the first replaces it.
  func replace(_ silent: URLSession, for host: String) {
    let isReplaced = state.withLock { state in
      guard (state.replaced[host] ?? shared) === silent else { return false }
      state.replaced[host] = URLSession(configuration: shared.configuration)
      return true
    }
    guard isReplaced else { return }
    if DebugTrace.artwork { Artwork.networkLog.debug("new connection to \(host, privacy: .public)") }
    guard silent !== shared else { return }
    Task {
      try? await Task.sleep(for: Self.closesAfter)
      silent.finishTasksAndInvalidate()
    }
  }
}

private final class ActivityReportCancellable: Cancellable, Sendable {
  private struct State {
    var ended = false
    var isCancelled = false
    var inner: (any Cancellable)?
  }

  private let token: UUID
  private let state = Mutex(State())

  init(token: UUID) {
    self.token = token
  }

  /// The transfer this reports. Cancelled at once if `cancel()` came first.
  func hold(_ inner: any Cancellable) {
    let isCancelled = state.withLock { state in
      state.inner = inner
      return state.isCancelled
    }
    if isCancelled { inner.cancel() }
  }

  func cancel() {
    end(holdMinimum: false)
    let inner = state.withLock { state in
      state.isCancelled = true
      return state.inner
    }
    inner?.cancel()
  }

  func complete() {
    end(holdMinimum: true)
  }

  private func end(holdMinimum: Bool) {
    let isFirst = state.withLock { state in
      defer { state.ended = true }
      return !state.ended
    }
    guard isFirst else { return }
    NetworkActivity.end(token, holdMinimum: holdMinimum)
  }
}

/// Aspect-fills `pixelSize`, then crops from the **top** (horizontally centred). Nuke's
/// `Resize(crop: true)` always centres vertically, which cuts hero heads and jumps when
/// the title page opens top-aligned (Sasha, 2026-11-26).
///
/// Output is **opaque 32BGRA-compatible** (not RGBA). SwiftUI `.blur` / zoom /
/// `drawingGroup` build `CVPixelBuffer`s; RGBA returns `kCVReturnInvalidPixelFormat`
/// (-6680) — seen on iPhone Duo opening a title from the Home banner.
private struct TopAlignedFillProcessor: ImageProcessing, Sendable {
  let pixelSize: CGSize

  var identifier: String {
    "com.piratic.artwork.topfill/\(Int(pixelSize.width))x\(Int(pixelSize.height))"
  }

  func process(_ image: PlatformImage) -> PlatformImage? {
    // Multiple of 4 so BGRA `bytesPerRow = width×4` is 16-byte aligned for Core Video.
    let width = Self.align(pixelSize.width)
    let height = Self.align(pixelSize.height)
    let target = CGSize(width: width, height: height)
    guard target.width.isFinite, target.height.isFinite,
          target.width >= 4, target.height >= 4,
          target.width <= 8192, target.height <= 8192 else { return image }
#if os(macOS)
    let src = image.size
    guard src.width > 0, src.height > 0 else { return image }
    let scale = max(target.width / src.width, target.height / src.height)
    let draw = CGRect(x: (target.width - src.width * scale) / 2,
                      y: target.height - src.height * scale, // AppKit origin is bottom-left; top align
                      width: src.width * scale,
                      height: src.height * scale)
    let out = NSImage(size: target)
    out.lockFocus()
    NSColor.black.setFill()
    NSRect(origin: .zero, size: target).fill()
    image.draw(in: draw, from: .zero, operation: .copy, fraction: 1)
    out.unlockFocus()
    return out
#else
    let src = image.size
    guard src.width > 0, src.height > 0 else { return image }
    let scale = max(target.width / src.width, target.height / src.height)
    let draw = CGRect(x: (target.width - src.width * scale) / 2,
                      y: 0, // top
                      width: src.width * scale,
                      height: src.height * scale)
    // Opaque → Metal-friendly BGRA, not RGBA (CVPixelBufferCreate -6680 on Duo).
    // `.standard` is 8-bit sRGB, not the display's HDR / P3 working space.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    format.preferredRange = .standard
    return UIGraphicsImageRenderer(size: target, format: format).image { ctx in
      UIColor.black.setFill()
      ctx.fill(CGRect(origin: .zero, size: target))
      image.draw(in: draw)
    }
#endif
  }

  /// Round up to a multiple of 4 (BGRA row alignment). Rejects non-finite / empty sizes.
  private static func align(_ value: CGFloat) -> CGFloat {
    guard value.isFinite, value > 0 else { return 4 }
    return max(4, (value / 4).rounded(.up) * 4)
  }
}

extension Image {
  /// `PlatformImage` is `UIImage` on iOS/tvOS and `NSImage` on macOS, and SwiftUI takes
  /// them through different initialisers.
  init(platformImage: PlatformImage) {
#if os(macOS)
    self.init(nsImage: platformImage)
#else
    self.init(uiImage: platformImage)
#endif
  }
}

/// kino.pub's `wide` stills are whatever someone uploaded — 1280 px one title, 3050 px
/// the next, 366 KB for a card drawn 400 pt wide (Sasha, 2026-11-21). They are fetched
/// through wsrv.nl at the width they are drawn at, as WebP: the same still is ~8 KB at
/// 500 px. Only kino.pub's wide path is rewritten; the worker's own `/img` answers are
/// already sized and served through wsrv by the worker (KP-68).
///
/// The worker's image route answers with whatever it picks today: a Russian cover that
/// appeared on TMDB, a pin from the picture sheet. A discovery URL
/// (`/img/{kind}/by/kinopub/{id}`, `…/by/tmdb/{movie|tv}/{id}`) carries the day, so the CDN in front of the worker asks
/// it anew each day (the worker itself ignores `d`). The day is not part of the cache key:
/// the copy on disk is drawn at once and checked behind, once a day (``ArtworkKeptCopy``).
///
/// A title whose pictures an admin changed also carries `edit=` (``CoverArtwork``'s
/// revision, from the worker's `/v1/artwork/edits`): a new key, on every device, the moment
/// the device learns of the pick, so the copy is checked then — not a day later (Sasha 2026-11-29: the hero
/// kept the old logo while the picture sheet showed the pinned one).
enum WorkerArtwork {
  static let refreshInterval: TimeInterval = 24 * 60 * 60

  static func daily(_ url: URL, now: Date = Date()) -> URL {
    guard let titleID = titleID(of: url),
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          components.queryItems?.contains(where: { $0.name == "d" }) != true else { return url }
    let day = Int(now.timeIntervalSince1970 / refreshInterval)
    var query = components.queryItems ?? []
    let kind = url.path.split(separator: "/")[1]
    if titleID > 0, !query.contains(where: { $0.name == "s" }), kind == "poster" || kind == "cover" {
      // Retire bytes cached before worker covers used a single source at every size.
      query.append(URLQueryItem(name: "art", value: "2"))
    }
    query.append(URLQueryItem(name: "d", value: String(day)))
    if !query.contains(where: { $0.name == "edit" }),
       let revision = CoverArtwork.revision(forTitle: titleID) {
      query.append(URLQueryItem(name: "edit", value: revision))
    }
    components.queryItems = query
    return components.url ?? url
  }
}

/// `-PIRATICWideOriginal YES` loads the originals, to compare.
enum WideArtwork {
  /// Widths are rounded up to this step so a few card sizes share one file.
  static let step = 160
  /// Full-screen use (`size == .zero`) on the largest screen.
  static let fullScreenPixels = 3840

  static var isEnabled: Bool {
    !UserDefaults.standard.bool(forKey: "PIRATICWideOriginal")
  }

  static func isKinopubWide(_ url: URL) -> Bool {
    url.path.contains("/poster/item/wide/") && url.host?.contains("wsrv.nl") != true
  }

  /// The width asked for a still drawn in `size`.
  static func pixelWidth(forPoints size: CGSize) -> Int {
    let pixels: Int
    if size == .zero {
      pixels = fullScreenPixels
    } else {
      // Filled into its box: as wide as the box, or as the box's height at 16:9 when
      // the box is taller than the still. Two pixels a point covers a 4K screen.
      let points = max(size.width, size.height * 16 / 9)
      pixels = Int((points * scale).rounded(.up))
    }
    return min(fullScreenPixels, ((pixels + step - 1) / step) * step)
  }

  static func sized(_ url: URL, forPoints size: CGSize) -> URL {
    guard isEnabled, isKinopubWide(url) else { return url }
    let width = pixelWidth(forPoints: size)
    var components = URLComponents(string: "https://wsrv.nl/")
    components?.queryItems = [
      URLQueryItem(name: "url", value: url.absoluteString),
      URLQueryItem(name: "w", value: String(width)),
      URLQueryItem(name: "we", value: nil),
      URLQueryItem(name: "q", value: "80"),
      URLQueryItem(name: "output", value: "webp"),
    ]
    return components?.url ?? url
  }

  /// Pixels per point asked for. macOS sizes already arrive in pixels' worth of points
  /// at the request scale; elsewhere 2× covers Apple TV 4K and Retina screens.
  private static var scale: CGFloat {
#if os(macOS)
    Artwork.macOSRequestScale
#else
    2
#endif
  }
}

// MARK: - Colour probe misses

/// The day the worker last answered a picture without colours; the probe waits for the
/// next day (``WorkerArtwork/refreshInterval``, the same day the picture URL carries).
struct ArtworkColorMisses: Sendable {
  struct Day: RawRepresentable, Sendable, Equatable {
    var value: Int
    init(_ value: Int) { self.value = value }
    init?(rawValue: String) {
      guard let value = Int(rawValue) else { return nil }
      self.value = value
    }
    var rawValue: String { String(value) }
  }

  let memo: ArtworkStampMemo<Day>

  static func day(_ now: Date) -> Int {
    Int(now.timeIntervalSince1970 / WorkerArtwork.refreshInterval)
  }

  func missed(_ url: URL, now: Date) -> Bool {
    memo.value(for: url)?.value == Self.day(now)
  }

  func note(_ url: URL, now: Date) {
    memo.set(Day(Self.day(now)), for: url)
  }

  func remove(_ urls: some Sequence<URL>) { memo.remove(urls) }
  func removeAll() { memo.removeAll() }
}

/// A picture's width over its height, as ``ArtworkStampMemo`` keeps it: three decimals,
/// so the same picture decoded twice is the same value.
struct ArtworkAspect: RawRepresentable, Sendable, Equatable {
  let ratio: Double

  init(ratio: Double) { self.ratio = (ratio * 1000).rounded() / 1000 }

  init?(rawValue: String) {
    guard let ratio = Double(rawValue), ratio > 0, ratio.isFinite else { return nil }
    self.init(ratio: ratio)
  }

  var rawValue: String { String(ratio) }
}

// MARK: - Worker stamp memo

/// What the worker said about a picture, by request URL — its language stamp, its
/// quadrant colours — kept in `Caches/` next to the picture bytes so the two share a
/// lifetime (tvOS purges both when the app is not running).
/// A few KB of `[url, value]` pairs, oldest first: read once on first use, written
/// a second after the last change on a utility queue, never on the hot path.
/// Not `UserDefaults` — it would grow the preferences plist with cache keys.
final class ArtworkStampMemo<Value: RawRepresentable & Sendable & Equatable>: Sendable
  where Value.RawValue == String {
  private struct State {
    var table: [String: Value] = [:]
    var order: [String] = []
    var loaded = false
    var writeScheduled = false
  }

  private let state = Mutex(State())
  private let file: URL?
  private let queue: DispatchQueue
  /// Plenty for every wide cover, logo and backdrop a library shows by default; past it
  /// the oldest stamps go first, as Nuke's LRU drops their bytes long before.
  private let limit: Int
  /// The table key for a request URL; the whole URL unless the value is the same for
  /// several of them (colours do not depend on the size asked for).
  private let key: @Sendable (URL) -> String

  init(file: URL?, queueLabel: String, limit: Int = 2_000,
       key: @escaping @Sendable (URL) -> String = { $0.absoluteString }) {
    self.file = file
    self.queue = DispatchQueue(label: queueLabel, qos: .utility)
    self.limit = limit
    self.key = key
  }

  func value(for url: URL) -> Value? {
    let key = key(url)
    return state.withLock { state in
      load(&state)
      return state.table[key]
    }
  }

  func set(_ value: Value, for url: URL) {
    let key = key(url)
    let changed = state.withLock { state -> Bool in
      load(&state)
      guard state.table[key] != value else { return false }
      if state.table[key] == nil { state.order.append(key) }
      state.table[key] = value
      if state.order.count > limit {
        let dropped = state.order.prefix(state.order.count - limit)
        for old in dropped { state.table[old] = nil }
        state.order.removeFirst(dropped.count)
      }
      return true
    }
    if changed { scheduleWrite() }
  }

  func remove(_ urls: some Sequence<URL>) {
    let keys = Set(urls.map(key))
    let changed = state.withLock { state -> Bool in
      load(&state)
      let before = state.table.count
      for key in keys { state.table[key] = nil }
      guard state.table.count != before else { return false }
      state.order.removeAll { keys.contains($0) }
      return true
    }
    if changed { scheduleWrite() }
  }

  func removeAll() {
    state.withLock { state in
      state.table.removeAll()
      state.order.removeAll()
      state.loaded = true
    }
    scheduleWrite()
  }

  private static var addressItems: [String] { ["?w=", "&w=", "imdb=", "kinopoisk=", "art=2"] }

  private func load(_ state: inout State) {
    guard !state.loaded else { return }
    state.loaded = true
    guard let file, let data = try? Data(contentsOf: file),
          let pairs = try? JSONDecoder().decode([[String]].self, from: data) else { return }
    for pair in pairs.suffix(limit) where pair.count == 2 {
      // An entry of a build that keyed by the whole address: its size, the asking screen's ids.
      let isWholeAddress = pair[0].hasPrefix("http") && Self.addressItems.contains { pair[0].contains($0) }
      let name = isWholeAddress
        ? URL(string: pair[0]).map(key) ?? pair[0] : pair[0]
      guard let value = Value(rawValue: pair[1]),
            state.table[name] == nil else { continue }
      state.table[name] = value
      state.order.append(name)
    }
  }

  private func scheduleWrite() {
    guard file != nil else { return }
    let schedule = state.withLock { state -> Bool in
      guard !state.writeScheduled else { return false }
      state.writeScheduled = true
      return true
    }
    guard schedule else { return }
    queue.asyncAfter(deadline: .now() + 1) { [self] in
      let pairs = state.withLock { state -> [[String]] in
        state.writeScheduled = false
        return state.order.compactMap { key in state.table[key].map { [key, $0.rawValue] } }
      }
      guard let file else { return }
      if pairs.isEmpty {
        try? FileManager.default.removeItem(at: file)
      } else if let data = try? JSONEncoder().encode(pairs) {
        try? data.write(to: file, options: .atomic)
      }
    }
  }
}
