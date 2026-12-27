//
//  SourceDownloads.swift
//  Piratic
//
//  Downloads from the other sources a title plays from here: the viewer's Plex, Jellyfin and
//  Emby, soap4.me, Filmix, VK Видео, Rutube and, on the owner's devices, Lampac (Sasha,
//  2026-12-25: «не одним кинопабом будем сыты… может пора и загрузки сделать вокруг других
//  сервисов»). Only what those sources hand to our own player: an open file or stream, nothing
//  protected.
//

import Foundation
import KinoPubBackend
import Observation
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderOnlineVideo

@MainActor
@Observable
final class SourceDownloads {
  static let shared = SourceDownloads()

  /// A source's video as it hands it out for keeping.
  struct Stream: Sendable {
    let url: URL
    let isHLS: Bool
    /// 0 when the source does not say.
    var bytes: Int64 = 0
    /// The picture's class: 2160, 1080, 720, 480.
    var lines: Int?
    var duration: TimeInterval?
    var subtitles: [Subtitle] = []
    var headers: [String: String] = [:]
  }

  /// What `DownloadsCenter` hands to an engine.
  struct Link {
    let url: URL
    let isHLS: Bool
    let bytes: Int64
    let headers: [String: String]
    /// The biggest picture to take of a stream that offers several.
    let maxSize: CGSize?
    /// The download with what the source told of it.
    let meta: DownloadMeta
  }

  struct Failure: Error {
    var reason: DownloadFailureReason = .other
    let text: String
  }

  // MARK: - Starting

  /// Downloads the same film or episode from another source.
  func download(_ meta: DownloadMeta, from sourceID: String) {
    var meta = meta
    let numbers = meta.source
    meta.files = []
    meta.quality = nil
    meta.subtitles = []
    if sourceID == VersionSourceMemory.kinoPub {
      meta.source = nil
      AppContext.shared.downloadsCenter.startAgain(meta)
      return
    }
    meta.source = DownloadSource(id: sourceID, season: numbers?.season, episode: numbers?.episode)
    AppContext.shared.downloadsCenter.start(fromSource: [meta])
  }

  static func actionTitle(_ sourceID: String) -> String {
    sourceID == VersionSourceMemory.kinoPub ? "Downloads_FromKinopub".localized
      : String(format: "Downloads_FromFormat".localized, VersionSourceMemory.name(of: sourceID))
  }

  // MARK: - The address

  /// The titles looked up lately: a season's episodes ask for the same one.
  @ObservationIgnored private var titles: [String: (title: RememberedTitle, at: Date)] = [:]
  private static let titleHolds: TimeInterval = 600

  /// Where `meta.source` has the video now.
  func link(for meta: DownloadMeta, withSubtitles: Bool = true) async -> Result<Link, Failure> {
    guard let source = meta.source else { return .failure(Failure(text: "Downloads_Failed_Other".localized)) }
    guard RememberedSourcePlayback.isConnected(source.id) else {
      return .failure(Failure(text: String(format: "SourceUnavailable_NotConnected".localized,
                                           VersionSourceMemory.name(of: source.id))))
    }
    if MediaServers.sourceIDs.contains(source.id), await !MediaServers.shared.answers(source.id) {
      return .failure(Failure(text: RememberedSourcePlayback.noAnswer(source.id)))
    }
    guard let title = await title(for: meta, from: source.id) else {
      return .failure(Failure(text: "Downloads_Failed_Other".localized))
    }
    var ready = meta
    if let season = meta.metadata.season, let episode = meta.metadata.video, source.season == nil {
      guard let numbers = numbers(of: title, season: season, episode: episode) else {
        return .failure(Failure(text: RememberedSourcePlayback.noVideo(source.id)))
      }
      ready.source = DownloadSource(id: source.id, season: numbers.season, episode: numbers.episode)
    }
    let maxLines = await DownloadQuality.current().maxHeight
    let stream: Stream
    switch await title.resolver.download(from: source.id, season: ready.source?.season, episode: ready.source?.episode,
                                         maxLines: maxLines, withSubtitles: withSubtitles) {
    case .success(let found): stream = found
    case .failure(let failure): return .failure(failure)
    }
    ready.quality = stream.lines.map { "\($0)p" }
    ready.subtitles = stream.subtitles
    if ready.durationSeconds == nil { ready.durationSeconds = stream.duration.map { Int($0) } }
    await addSkipTimes(to: &ready, title: title)
    // The key stays out of the address: it goes with the request (`headers`).
    let url = stream.isHLS || !source.isOwnServer ? stream.url : Self.withoutKey(stream.url)
    return .success(Link(url: url, isHLS: stream.isHLS, bytes: stream.bytes, headers: stream.headers,
                         maxSize: maxLines.map { CGSize(width: $0 * 16 / 9, height: $0) }, meta: ready))
  }

  private func numbers(of title: RememberedTitle, season: Int, episode: Int) -> (season: Int, episode: Int)? {
    // On a page without Кинопаб the numbers are the official ones already.
    title.isExternal ? (season, episode) : title.officialNumbers(kinoSeason: season, episode: episode)
  }

  private func title(for meta: DownloadMeta, from sourceID: String) async -> RememberedTitle? {
    let key = "\(meta.id)|\(sourceID)|\(meta.metadata.season ?? 0)"
    if let kept = titles[key], Date().timeIntervalSince(kept.at) < Self.titleHolds { return kept.title }
    guard let item = await item(of: meta) else { return nil }
    let title = RememberedTitle(item)
    await title.prepare(from: sourceID, kinoSeason: meta.metadata.season)
    titles = titles.filter { Date().timeIntervalSince($0.value.at) < Self.titleHolds }
    titles[key] = (title, Date())
    return title
  }

  /// The title with its ids and seasons, as the page has it.
  private func item(of meta: DownloadMeta) async -> MediaItem? {
    if let external = ExternalTitle(itemID: meta.id) { return external.item(of: meta) }
    let context = AppContext.shared
    if var item = try? await context.contentService.fetchDetails(for: "\(meta.id)", excludeLinks: true).item {
      item.stampSeasons()
      return item
    }
    // Кинопаб is down, which is when another source is wanted most.
    return context.localProgressStore.snapshot(for: meta.id)
  }

  private func addSkipTimes(to meta: inout DownloadMeta, title: RememberedTitle) async {
    guard !title.isExternal, meta.skipSegmentsResolved != true else { return }
    let (segments, resolved) = await MediaItemModel.fetchSkipSegmentsForDownload(
      item: DownloadableMediaItem(name: "", files: [], mediaItem: title.mediaItem, watchingMetadata: meta.metadata),
      service: AppContext.shared.metadataService)
    meta.skipSegments = segments
    meta.skipSegmentsResolved = resolved
  }

  // MARK: - Keys

  /// Query names a server's key goes under.
  private static let keyNames: Set<String> = ["x-plex-token", "apikey", "api_key"]

  static func withoutKey(_ url: URL) -> URL {
    guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    parts.queryItems = parts.queryItems?.filter { !keyNames.contains($0.name.lowercased()) }
    if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
    return parts.url ?? url
  }

  /// What a file's request carries besides its address: the key of the server it lies on, as
  /// the server is connected now.
  static func headers(for url: URL, _ meta: DownloadMeta) -> [String: String] {
    guard let source = meta.source else { return [:] }
    if source.id == "vkvideo" { return OnlineVideoClient.vkHeaders }
    guard source.isOwnServer, let server = TVSourceStore.shared.servers.first(where: {
      $0.kind.rawValue == source.id && $0.url.host() == url.host() && $0.url.port == url.port
    }), let token = server.token else { return [:] }
    return switch server.kind {
    case .plex: ["X-Plex-Token": token]
    case .emby: ["X-Emby-Token": token]
    // Jellyfin 12 answers 401 to the old header names (checked on 12.4).
    default: ["Authorization": "MediaBrowser Token=\"\(token)\""]
    }
  }

  // MARK: - Offers after a failure

  /// Other sources that have a failed download's film or episode, by download key.
  private var found: [String: [String]] = [:]
  @ObservationIgnored private var asking: Set<String> = []

  func offers(for meta: DownloadMeta) -> [String] { found[Self.offerKey(meta)] ?? [] }

  /// Asks the viewer's own servers, soap4.me and Filmix, once a launch for each failure.
  func findOffers(for meta: DownloadMeta) async {
#if DEBUG
    // `-PIRATICDownloadsFixture`: made-up downloads, nothing to ask anyone about.
    if DownloadsFixture.isOn {
      found[Self.offerKey(meta)] = DownloadsFixture.offers(for: meta)
      return
    }
#endif
    let key = Self.offerKey(meta)
    guard found[key] == nil, asking.insert(key).inserted else { return }
    defer { asking.remove(key) }
    var ids: [String] = []
    if meta.source != nil, ExternalTitle(itemID: meta.id) == nil { ids.append(VersionSourceMemory.kinoPub) }
    let servers = MediaServers.sourceIDs.filter { id in TVSourceStore.shared.servers.contains { $0.kind.rawValue == id } }
    for id in Array(servers).sorted() + ["soap4me", "filmix"]
    where id != meta.source?.id && RememberedSourcePlayback.isConnected(id) {
      guard !Task.isCancelled else { return }
      if await has(meta, on: id) { ids.append(id) }
    }
    guard !Task.isCancelled else { return }
    found[key] = SourceOrder.sorted(ids, last: VersionSourceMemory.last(for: meta.id)) { $0 }
  }

  private func has(_ meta: DownloadMeta, on sourceID: String) async -> Bool {
    if MediaServers.sourceIDs.contains(sourceID), await !MediaServers.shared.answers(sourceID) { return false }
    guard let title = await title(for: meta, from: sourceID) else { return false }
    var numbers: (season: Int, episode: Int)?
    if let season = meta.metadata.season, let episode = meta.metadata.video {
      guard let official = self.numbers(of: title, season: season, episode: episode) else { return false }
      numbers = official
    }
    return title.resolver.hasDownload(from: sourceID, season: numbers?.season, episode: numbers?.episode)
  }

  private static func offerKey(_ meta: DownloadMeta) -> String {
    HLSDownloadKey.make(for: meta) + "|" + (meta.source?.id ?? "")
  }
}

extension ExternalTitle {
  /// The stand-in title of a download made on a page without Кинопаб.
  func item(of meta: DownloadMeta) -> MediaItem {
    item(title: meta.localizedTitle, originalTitle: meta.originalTitle, year: meta.year,
         posterURL: meta.posterUrl ?? meta.imageUrl, runtimeMinutes: meta.durationSeconds.map { $0 / 60 })
  }
}

extension DownloadMeta {
  /// A download of a title Кинопаб does not have, as the player opens another source's video:
  /// its place is kept on the device, nothing is reported to Кинопаб.
  @MainActor
  func asExternalVideo(at url: URL) -> ExternalVideo? {
    guard let external = ExternalTitle(itemID: id), let source else { return nil }
    return ExternalVideo(titleID: id, titleName: localizedTitle, name: sourceName, streamURL: url, userAgent: nil,
                         sourceKey: VersionSourceMemory.downloadKey(source.id), isHLS: false,
                         content: .title(season: source.season, episode: source.episode),
                         title: external.item(of: self), subtitleFiles: subtitles, episodeLine: episodeLabel)
  }
}
