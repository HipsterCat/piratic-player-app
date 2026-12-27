//
//  PlaybackResolver+Downloads.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMetadata
import PiraticUI
import ProviderFilmix
import ProviderOnlineVideo

/// What of a title can be kept on the device, from which source, and the kept copy.
extension PlaybackResolver {
  // MARK: The kept copy

  /// The film or the episode (official numbering) downloaded from this source: it plays from
  /// the device, with no question to the source, and keeps its place as the stream does.
  func downloadedCopy(from sourceID: String, season: Int?, episode: Int?) -> ExternalVideo? {
    guard let kept = AppContext.shared.downloadsCenter
      .downloadedTitle(itemID: titleID, sourceID: sourceID, season: season, episode: episode) else { return nil }
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: VersionSourceMemory.name(of: sourceID),
                                 streamURL: kept.localURL, userAgent: nil,
                                 sourceKey: VersionSourceMemory.downloadKey(sourceID), isHLS: false,
                                 subtitleFiles: kept.meta.subtitles),
                   season: season, episode: episode, sourceEpisodeName: kept.meta.episodeTitle)
  }

  // MARK: Where from

  /// The sources known to have something of this title to download, in the usual order.
  var downloadSources: [String] {
    var ids = serverTitles.map(\.source.kind.rawValue)
    if isSeriesTitle ? canPlayFromSoap4me && !soap4meFiles.isEmpty : (watchOffers ?? []).contains(where: playsSoap4meInApp) {
      ids.append("soap4me")
    }
    if !filmixRowFiles.isEmpty { ids.append("filmix") }
    if isSeriesTitle {
      if onlineEpisodes?.vk.isEmpty == false { ids.append("vkvideo") }
      if onlineEpisodes?.rutube.isEmpty == false { ids.append("rutube") }
    } else {
      ids += ["vkvideo", "rutube"].filter { id in
        (watchOffers ?? []).contains { $0.provider.id == id && $0.url.flatMap(OnlineVideo.init(page:)) != nil }
      }
    }
    ids += lampacBalancers.prefix(5).map { VersionSourceMemory.lampacServiceID($0.id) }
    var seen = Set<String>()
    return SourceOrder.sorted(ids.filter { seen.insert($0).inserted }, last: VersionSourceMemory.last(for: titleID)) { $0 }
  }

  /// Whether a source `findCopy` looked at has this very film or episode.
  func hasDownload(from sourceID: String, season: Int?, episode: Int?) -> Bool {
    if MediaServers.sourceIDs.contains(sourceID) { return serverHas(sourceID, season: season, episode: episode) }
    switch sourceID {
    case "soap4me":
      guard let season, let episode else { return (watchOffers ?? []).contains(where: playsSoap4meInApp) }
      return soap4meDefaultFile(season: season, episode: episode) != nil
    case "filmix":
      return filmixFiles(season: season, episode: episode).contains { $0.best(upTo: FilmixAccount.shared.qualityLimit) != nil }
    default: return downloadSources.contains(sourceID)
    }
  }

  // MARK: The address

  func download(from sourceID: String, season: Int?, episode: Int?, maxLines: Int?,
                withSubtitles: Bool) async -> Result<SourceDownloads.Stream, SourceDownloads.Failure> {
    var missing: SourceDownloads.Failure {
      guard let season, let episode else { return .init(text: RememberedSourcePlayback.noVideo(sourceID)) }
      return .init(text: String(format: "MediaItem_ServerNoEpisode".localized,
                                VersionSourceMemory.name(of: sourceID), season, episode))
    }
    if MediaServers.sourceIDs.contains(sourceID) {
      if serverTitle(sourceID, season: season, episode: episode) == nil { await askEveryServer() }
      guard let item = title?.mediaItem,
            let holder = serverTitle(sourceID, season: season, episode: episode) else { return .failure(missing) }
      return await MediaServers.shared.download(of: holder, item: item, season: season, episode: episode,
                                                maxLines: maxLines, withSubtitles: withSubtitles)
    }
    if sourceID == "soap4me" {
      if let stream = await soap4meDownload(season: season, episode: episode, maxLines: maxLines) {
        return .success(await Self.measured(stream))
      }
      return .failure(missing)
    }
    if sourceID == "filmix", filmixPost != nil {
      let outcome = await filmixPlay(season: season, episode: episode, maxLines: maxLines)
      guard let video = outcome.video else {
        return .failure(outcome.failure.map { .init(text: $0) } ?? missing)
      }
      return .success(await Self.measured(Self.stream(of: video)))
    }
    if sourceID == "vkvideo" {
      guard let file = await vkFile(season: season, episode: episode) else { return .failure(missing) }
      return .success(await Self.measured(file))
    }
    // The very source named, not the first of Lampac's that answers.
    let balancer = lampacBalancers.first { VersionSourceMemory.lampacServiceID($0.id) == sourceID }
    let found = if let balancer {
      await lampacPlay(balancer: balancer, season: season, episode: episode)
    } else {
      await playCopy(from: sourceID, season: season, episode: episode)
    }
    // The system fetches a stream in the background without our headers (checked on macOS 27).
    guard let video = found, !video.isHLS || video.httpHeaders.isEmpty else { return .failure(missing) }
    return .success(await Self.measured(Self.stream(of: video)))
  }

  private static func stream(of video: ExternalVideo) -> SourceDownloads.Stream {
    SourceDownloads.Stream(url: video.streamURL, isHLS: video.isHLS, subtitles: video.subtitleFiles,
                           headers: video.httpHeaders)
  }

  private func soap4meDownload(season: Int?, episode: Int?, maxLines: Int?) async -> SourceDownloads.Stream? {
    guard isSeriesTitle else {
      guard let film = await soap4meMoviePlayback() else { return nil }
      return .init(url: film.url, isHLS: Self.isPlaylist(film.url), subtitles: Self.subtitles(film.subtitles))
    }
    guard let season, let episode, let sid = soap4meID, canPlayFromSoap4me else { return nil }
    let files = soap4meFiles[Soap4meSource.episodeKey(season: season, episode: episode)] ?? []
    let voice = VersionSourceMemory.voice(for: titleID).flatMap(Int.init)
      ?? UserDefaults.standard.object(forKey: Self.soap4meTranslateKey) as? Int
    guard let file = Soap4meSource.pick(files, translate: voice, quality: maxLines.map(Self.soap4meQuality)),
          let playback = await soap4mePlayback(sid: sid, season: season, episode: episode, eid: file.eid) else { return nil }
    return .init(url: playback.url, isHLS: Self.isPlaylist(playback.url),
                 lines: [1: 480, 2: 720, 3: 1080, 4: 2160][file.quality], subtitles: Self.subtitles(playback.subtitles))
  }

  /// soap4.me's quality number for a limit in lines.
  nonisolated static func soap4meQuality(_ maxLines: Int) -> Int {
    switch maxLines {
    case ..<720: 1
    case ..<1080: 2
    case ..<2160: 3
    default: 4
    }
  }

  /// The file's size, asked of the source when it did not say.
  private static func measured(_ stream: SourceDownloads.Stream) async -> SourceDownloads.Stream {
    guard !stream.isHLS, stream.bytes == 0 else { return stream }
    var request = URLRequest(url: stream.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 8)
    request.httpMethod = "HEAD"
    for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
    guard let (_, response) = try? await URLSession.shared.data(for: request),
          (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength > 0 else { return stream }
    var stream = stream
    stream.bytes = response.expectedContentLength
    return stream
  }
}
