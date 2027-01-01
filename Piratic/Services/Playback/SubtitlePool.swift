//
//  SubtitlePool.swift
//  Piratic
//

import AVFoundation
import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMetadata

/// A subtitle file one source keeps for a film or an episode, offered on another's video.
struct PooledSubtitle: Sendable, Hashable {
  /// The source, as `VersionSourceMemory` names it, and as the viewer reads it.
  let sourceID: String
  let sourceName: String
  let file: Subtitle
  /// How long the source's own video runs, when it says: the file was timed to that cut.
  var runtime: TimeInterval?
  /// What the source wants with every request.
  var headers: [String: String] = [:]
}

/// **Every connected source's subtitles, on any source's video** (Sasha, 2026-12-22: «забирать
/// лучшее ото всех.. на всех.. если подключен у человека»). kino.pub, soap4.me, VK Видео and Lampac's
/// sources keep subtitles as files beside the video, so they show over another copy of the
/// same film or episode. Filmix has none to give and only takes.
///
/// The player asks for the languages its own stream lacks (`ExternalSubtitleInjection` for
/// HLS, `SidecarSubtitleComposition` for an MP4); OpenSubtitles and the like come after.
@MainActor
final class SubtitlePool {
  static let shared = SubtitlePool()

  /// How many of the viewer's subtitle languages are looked for elsewhere.
  static let languageCount = 3
  /// The longest a start waits for other sources' subtitles.
  nonisolated static let deadline: Double = 3
  /// What one source gets of it: the others' answers are ready before the start gives up.
  private static let sourceDeadline: Double = 2.7
  /// A file is timed to its own source's cut. Runtimes further apart than this are another
  /// cut (an ad or a studio's logo in front), and its lines would come at the wrong moment.
  nonisolated static let runtimeTolerance: TimeInterval = 3

  private struct Page { weak var resolver: PlaybackResolver? }
  private var pages: [Int: Page] = [:]

  /// The title page's sources (or a card's), which already know this title.
  func attach(_ resolver: PlaybackResolver) {
    pages = pages.filter { $0.value.resolver != nil }
    pages[resolver.titleID] = Page(resolver: resolver)
  }

  /// The viewer's subtitle languages, most preferred first, as language keys.
  static var languages: [String] {
    Array(PlaybackLanguageList.languages(.subtitles)
      .map(SubtitleTracks.languageKey).filter { !$0.isEmpty }.prefix(languageCount))
  }

  /// Whether another connected source might have a file for what plays.
  static func canAsk(for item: any PlayableItem) -> Bool {
    if let video = item as? ExternalVideo { return video.isTitle }
    return Soap4meAccount.shared.isSignedIn || WorkerImageAdminTokenStore.isConfigured
      || LampacAccount.shared.server != nil
      || shared.pages[item.metadata.id]?.resolver?.knowsVKVideo == true
  }

  /// The other sources' files for what plays, the most trusted source first.
  func files(for item: any PlayableItem, using service: VideoContentService) async -> [PooledSubtitle] {
    let video = item as? ExternalVideo
    let metadata = item.metadata
    let playing = video?.sourceKey
    let titleID = video?.titleID ?? metadata.id
    guard let title = video?.title ?? (item as? MediaItem)
            ?? AppContext.shared.localProgressStore.snapshot(for: titleID) else { return [] }
    // Each source on its own clock: a slow one is left out, not everyone with it.
    let own = Task { await Self.kinoPubFiles(of: video, using: service) }
    let soap = Task { [self] () -> [PooledSubtitle] in
      if playing?.hasPrefix("soap4me") == true { return [] }
      return await soap4meFiles(for: video, metadata: metadata, title: title, using: service)
    }
    let vk = Task { [self] () -> [PooledSubtitle] in
      if playing?.hasPrefix("online-vk") == true { return [] }
      guard let resolver = pages[titleID]?.resolver, let known = resolver.title else { return [] }
      let numbers = Self.officialNumbers(of: video, metadata: metadata, in: known)
      guard !title.isSeriesTitle || numbers != nil else { return [] }
      return await resolver.vkSubtitleFiles(season: numbers?.season, episode: numbers?.episode)
    }
    var found = await withTaskCancellationHandler {
      async let first = ExternalSubtitleInjection.value(of: own, within: Self.sourceDeadline)
      async let second = ExternalSubtitleInjection.value(of: soap, within: Self.sourceDeadline)
      async let third = ExternalSubtitleInjection.value(of: vk, within: Self.sourceDeadline)
      let answers = await (first, second, third)
      return (answers.0 ?? []) + (answers.1 ?? []) + (answers.2 ?? [])
    } onCancel: {
      own.cancel()
      soap.cancel()
      vk.cancel()
    }
    if let resolver = pages[titleID]?.resolver, let known = resolver.title {
      let numbers = Self.officialNumbers(of: video, metadata: metadata, in: known)
      if !title.isSeriesTitle || numbers != nil {
        found += resolver.lampacSubtitleFiles(season: numbers?.season, episode: numbers?.episode, excluding: playing)
      }
    }
    Logger.app.info("subtitle pool: item \(titleID) \(Self.summary(found), privacy: .public)")
    return found
  }

  /// The best file for each wanted language, from the first source that has it. `runtime`:
  /// the playing video's, once known.
  nonisolated static func pick(_ languages: [String], from files: [PooledSubtitle],
                               runtime: TimeInterval?) -> [(language: String, subtitle: PooledSubtitle)] {
    let fitting = files.filter { fits($0, runtime: runtime) }
    var sources: [String] = []
    for file in fitting where !sources.contains(file.sourceID) { sources.append(file.sourceID) }
    return languages.compactMap { language in
      for source in sources {
        let own = fitting.filter { $0.sourceID == source }
        guard let best = SubtitleTracks.preferred(language: language, in: SubtitleTracks.catalog(own.map(\.file)),
                                                  preferNonCC: SubtitlePreferences.preferNonCCSubtitles),
              best.hasSidecar else { continue }
        return (language, own[best.index])
      }
      return nil
    }
  }

  nonisolated static func fits(_ file: PooledSubtitle, runtime: TimeInterval?) -> Bool {
    guard let theirs = file.runtime, theirs > 0, let runtime, runtime > 0 else { return true }
    return abs(theirs - runtime) <= runtimeTolerance
  }

  private static func summary(_ files: [PooledSubtitle]) -> String {
    files.isEmpty ? "nothing" : files.map { "\($0.sourceID):\($0.file.lang)" }.joined(separator: " ")
  }

  // MARK: Sources

  /// kino.pub's files for the film or episode another source plays, every version of a film.
  private static func kinoPubFiles(of video: ExternalVideo?, using service: VideoContentService) async -> [PooledSubtitle] {
    guard let video else { return [] }
    var found: [PooledSubtitle] = []
    for copy in kinoPubVideos(of: video) {
      guard let links = await MediaLinksResolver.shared.links(forMediaId: copy.id, using: service) else { continue }
      found += links.subtitles.map {
        PooledSubtitle(sourceID: VersionSourceMemory.kinoPub, sourceName: String(localized: "VersionPicker_KinoPub"),
                       file: $0, runtime: copy.runtime)
      }
    }
    return found
  }

  /// kino.pub's own videos behind `kinoPubMark`: the episode, or the film's versions.
  static func kinoPubVideos(of video: ExternalVideo) -> [(id: Int, runtime: TimeInterval)] {
    guard let mark = video.kinoPubMark, let title = video.title else { return [] }
    if let season = mark.season {
      let episode = (title.seasons ?? [])
        .first { $0.number == season && ($0.mediaId ?? title.id) == mark.id }?
        .episodes.first { $0.number == mark.video }
      return episode.map { [($0.id, TimeInterval($0.duration))] } ?? []
    }
    return (title.videos ?? []).prefix(3).map { ($0.id, TimeInterval($0.duration)) }
  }

  /// soap4.me's files, through the page when it knows soap4.me's copy, else a title without
  /// a page that asks only soap4.me.
  private func soap4meFiles(for video: ExternalVideo?, metadata: WatchingMetadata, title: MediaItem,
                            using service: VideoContentService) async -> [PooledSubtitle] {
    guard Soap4meAccount.shared.isSignedIn || WorkerImageAdminTokenStore.isConfigured else { return [] }
    let known: any PlaybackTitle
    if let page = pages[title.id]?.resolver, page.knowsSoap4meCopy, let owner = page.title {
      known = owner
    } else {
      guard title.id > 0 else { return [] }
      let remembered = RememberedTitle(title)
      known = remembered
      await remembered.prepare(from: "soap4me", kinoSeason: video?.kinoPubMark?.season ?? metadata.season)
    }
    let numbers = Self.officialNumbers(of: video, metadata: metadata, in: known)
    guard !Task.isCancelled, !title.isSeriesTitle || numbers != nil else { return [] }
    return await known.soap4meSubtitleFiles(season: numbers?.season, episode: numbers?.episode)
      .map { PooledSubtitle(sourceID: "soap4me", sourceName: "soap4.me", file: $0) }
  }

  private static func officialNumbers(of video: ExternalVideo?, metadata: WatchingMetadata,
                                      in title: any PlaybackTitle) -> (season: Int, episode: Int)? {
    if let video { return video.officialEpisode }
    guard let season = metadata.season, let episode = metadata.video else { return nil }
    return title.officialNumbers(kinoSeason: season, episode: episode)
  }
}

#if DEBUG
extension SubtitlePool {
  /// `-PIRATICSubtitleTiming <item>`: how far kino.pub's subtitles sit from soap4.me's on the
  /// same lines, and both runtimes, for the film or the first episodes. What
  /// `runtimeTolerance` was set by.
  func logTiming(itemID: Int, using service: VideoContentService) async {
    guard let title = try? await service.fetchDetails(for: String(itemID), excludeLinks: true).item else {
      Logger.app.error("subtitle timing: item \(itemID) unavailable")
      return
    }
    let season = title.seasons?.first
    let remembered = RememberedTitle(title)
    await remembered.prepare(from: "soap4me", kinoSeason: season?.number)
    var places: [(season: Int, episode: Int)?] = [nil]
    if let season { places = season.episodes.prefix(4).map { remembered.officialNumbers(kinoSeason: season.number, episode: $0.number) } }
    for place in places {
      if title.isSeriesTitle, place == nil { continue }
      let label = "\(itemID) s\(place?.season ?? 0)e\(place?.episode ?? 0)"
      guard let video = await remembered.playCopy(from: "soap4me", season: place?.season, episode: place?.episode) else {
        Logger.app.notice("subtitle timing: \(label, privacy: .public) no soap4.me copy")
        continue
      }
      let runtime = (try? await AVURLAsset(url: video.streamURL).load(.duration))?.seconds ?? 0
      let theirs = await Self.kinoPubFiles(of: video, using: service)
      let summary = "own=\(video.subtitleFiles.map(\.lang)) kinopub=\(theirs.map(\.file.lang)) runtime=\(runtime) kinopub=\(theirs.first?.runtime ?? 0)"
      Logger.app.notice("subtitle timing: \(label, privacy: .public) \(summary, privacy: .public)")
      for own in video.subtitleFiles {
        let language = SubtitleTracks.languageKey(own.lang)
        let mine = await Self.cues(of: own)
        for other in theirs where SubtitleTracks.languageKey(other.file.lang) == language {
          let line = Self.offset(mine, await Self.cues(of: other.file))
          Logger.app.notice("subtitle timing: \(label, privacy: .public) \(language, privacy: .public) \(line, privacy: .public)")
        }
      }
    }
    Logger.app.notice("subtitle timing: done \(itemID)")
  }

  private static func cues(of file: Subtitle) async -> [SubtitleCue] {
    guard let url = URL(string: file.url), let (data, _) = try? await URLSession.shared.data(from: url),
          let text = SubtitleText.decode(data, language: SubtitleTracks.languageKey(file.lang)) else { return [] }
    return SubtitleCueParser.parse(text, shiftMilliseconds: file.shift)
  }

  /// Lines said once in both files, and the seconds between them.
  private static func offset(_ mine: [SubtitleCue], _ theirs: [SubtitleCue]) -> String {
    func once(_ cues: [SubtitleCue]) -> [String: TimeInterval] {
      Dictionary(grouping: cues) { $0.displayText.lowercased().filter(\.isLetter) }
        .filter { $0.key.count > 8 && $0.value.count == 1 }.mapValues { $0[0].start }
    }
    let right = once(theirs)
    let gaps = once(mine).compactMap { key, start in right[key].map { $0 - start } }.sorted()
    guard !gaps.isEmpty else { return "cues \(mine.count)/\(theirs.count), no line in common" }
    func at(_ share: Double) -> String { String(format: "%.2f", gaps[Int(Double(gaps.count - 1) * share)]) }
    return "cues \(mine.count)/\(theirs.count) common \(gaps.count) offset median \(at(0.5)) p10 \(at(0.1)) p90 \(at(0.9))"
  }
}
#endif
