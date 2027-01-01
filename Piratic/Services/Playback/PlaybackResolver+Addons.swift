//
//  PlaybackResolver+Addons.swift
//  Piratic
//

import CoreModels
import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI
import ProviderAddon

/// The plugins the viewer added by a link (`AddonStore`), as sources of films and episodes.
/// One is asked only by the title's IMDb id, about a film or one episode.
extension PlaybackResolver {
  struct AddonKey: Hashable {
    /// `Addon.id`, which is also the source's id.
    let sourceID: String
    let season: Int?
    let episode: Int?
  }

  enum AddonAnswer: Equatable {
    case checking, missing, noAnswer
    /// Never empty. The links in it go stale, so it has an age.
    case found([PlaybackStream], at: Date)

    var streams: [PlaybackStream] {
      if case .found(let streams, _) = self { streams } else { [] }
    }
  }

  /// How long a link of an answer is trusted; plugins sign them for a while.
  private static let addonLinkAge: TimeInterval = 10 * 60

  /// The plugins that can be asked about this title: none until its IMDb id is known.
  var addonProviders: [AddonProvider] {
    guard currentServerIDs?.imdb != nil else { return [] }
    return addons().compactMap(\.provider)
  }

  func addonAnswer(_ sourceID: String, season: Int?, episode: Int?) -> AddonAnswer? {
    addonAnswers[AddonKey(sourceID: sourceID, season: season, episode: episode)]
  }

  /// Asks every plugin what it has of the film or this episode, for the lists of sources.
  /// `only`: one plugin, the one Play opens.
  func probeAddons(season: Int?, episode: Int?, only sourceID: String? = nil) {
    for provider in addonProviders where sourceID == nil || provider.id.rawValue == sourceID {
      let key = AddonKey(sourceID: provider.id.rawValue, season: season, episode: episode)
      switch addonAnswers[key] {
      case .checking, .missing, .found: continue
      // One that did not answer is asked again with the next opening.
      case .noAnswer, nil: break
      }
      addonAnswers[key] = .checking
      track { [weak self] in await self?.askAddon(provider, key) }
    }
  }

  /// `stream`: the one picked in «Выберите версию»; without it the kind watched before.
  func addonPlay(_ sourceID: String, season: Int? = nil, episode: Int? = nil,
                 stream: PlaybackStream? = nil) async -> ExternalVideo? {
    guard let provider = addonProviders.first(where: { $0.id.rawValue == sourceID }) else { return nil }
    let key = AddonKey(sourceID: sourceID, season: season, episode: episode)
    if case .found(_, let date)? = addonAnswers[key], Date().timeIntervalSince(date) < Self.addonLinkAge {
      // Its links are still good.
    } else {
      await askAddon(provider, key)
    }
    let streams = addonAnswers[key]?.streams ?? []
    guard let chosen = AddonProvider.choice(from: streams, picked: stream,
                                            remembered: VersionSourceMemory.voice(for: titleID)),
          let request = try? await provider.playback(of: chosen), !Task.isCancelled else { return nil }
    if let stream, let variant = AddonProvider.variant(of: stream) {
      VersionSourceMemory.recordVoice(variant, for: titleID)
    }
    let place = season.flatMap { season in episode.map { "\(season)x\($0)" } } ?? "film"
    return asTitle(ExternalVideo(titleID: titleID, titleName: titleName, name: provider.displayName,
                                 streamURL: request.url, userAgent: nil,
                                 sourceKey: "\(sourceID)|\(titleID)-\(place)",
                                 isHLS: Self.isPlaylist(request.url), resumeAt: request.resumeAt,
                                 subtitleFiles: Self.addonSubtitles(request.subtitles), httpHeaders: request.headers),
                   season: season, episode: episode)
  }

  /// One whose language the plugin does not name is left out: the player lists them by language.
  static func addonSubtitles(_ files: [PlaybackRequest.Subtitle]) -> [Subtitle] {
    files.compactMap { file in
      file.language.map { Subtitle(lang: $0, shift: 0, embed: false, url: file.url.absoluteString) }
    }
  }

  private func askAddon(_ provider: AddonProvider, _ key: AddonKey) async {
    guard let ids = currentServerIDs, let imdb = ids.imdb else { return }
    let query = TitleQuery(kind: ids.isSeries ? .show : .movie, ids: [ExternalID(.imdb, imdb)])
    let target: PlayTarget = if let season = key.season, let episode = key.episode {
      .episode(season: season, number: episode)
    } else {
      .title
    }
    let answer: AddonAnswer
    // A series is played by its episodes; the plugin would answer about the first one.
    if ids.isSeries, target == .title {
      answer = .missing
    } else {
      do {
        let streams = try await provider.streams(for: query, target: target)
        answer = streams.isEmpty ? .missing : .found(streams, at: Date())
      } catch {
        answer = .noAnswer
      }
    }
    // Called off, it has said nothing: it is asked again.
    addonAnswers[key] = Task.isCancelled ? nil : answer
  }
}

/// A plugin added by a link.
struct AddonPlaybackSource: PlaybackSource {
  private static let prefix = "addon:"

  /// `Addon.id`.
  let id: String
  var name: String { AddonStore.name(of: id) ?? String(id.dropFirst(Self.prefix.count)) }
  var keyPrefix: String { "\(id)|" }

  /// Nil for another source's id.
  init?(id: String) {
    guard id.hasPrefix(Self.prefix) else { return nil }
    self.id = id
  }

  /// The video's part of a `sourceKey` holds no `|`, a plugin's id may.
  static func id(ofKey key: String) -> String? {
    guard key.hasPrefix(prefix) else { return nil }
    return key.lastIndex(of: "|").map { String(key[..<$0]) } ?? key
  }

  @MainActor var isConnected: Bool {
    AddonStore.shared.active.contains { $0.id.rawValue == id && $0.provider != nil }
  }

  /// A plugin only answers what it plays, at play.
  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async {}

  /// One with several streams has a row for every one, in the plugin's own words.
  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource? {
    guard let provider = resolver.addonProviders.first(where: { $0.id.rawValue == id }) else { return nil }
    let (season, episode) = (query.season, query.episode)
    let answer = resolver.addonAnswer(id, season: season, episode: episode)
    let streams = answer?.streams ?? []
    var row = VersionSource(
      id: id, name: provider.displayName,
      facts: streams.max { ($0.quality ?? .sd) < ($1.quality ?? .sd) }.flatMap(Self.facts),
      opening: opening(season: season, episode: episode, in: resolver),
      logo: provider.addon.manifest.logo,
      resolve: resolver.press { await open(season: season, episode: episode, in: $0) })
    switch answer {
    case .checking, nil:
      row.detail = String(localized: "VersionPicker_Checking")
      row.status = .checking
    case .missing:
      row.detail = episode == nil ? "VersionPicker_NoFilm".localized : "VersionPicker_NoEpisode".localized(resolver.episodeNoun)
      row.status = .missing
    case .noAnswer:
      row.detail = String(localized: "VersionPicker_NoAnswer")
      row.status = .missing
    case .found:
      row.detail = streams.first.flatMap(provider.words)
    }
    guard streams.count > 1 else { return row }
    row.files = streams.map { stream in
      VersionSourceFile(id: stream.key, edition: provider.words(for: stream),
                        facts: Self.facts(stream) ?? TitlePlaybackFacts(sourceQuality: nil, captions: false),
                        resolve: resolver.press {
        let video = await $0.addonPlay(id, season: season, episode: episode, stream: stream)
        let isSilent = $0.addonAnswer(id, season: season, episode: episode) == .noAnswer
        return .init(video, orFailed: isSilent ? noAnswerText : playFailedText)
      })
    }
    return row
  }

  @MainActor func opening(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> TitlePlaybackFacts? {
    AddonProvider.choice(from: resolver.addonAnswer(id, season: season, episode: episode)?.streams ?? [],
                         remembered: VersionSourceMemory.voice(for: resolver.titleID)).flatMap(Self.facts)
  }

  @MainActor func lead(next: EpisodeNumbers?, in resolver: PlaybackResolver) -> SourceLead? {
    guard next != nil || !resolver.isSeriesTitle,
          case .found? = resolver.addonAnswer(id, season: next?.season, episode: next?.episode) else { return nil }
    return SourceLead(episode: next, resolve: resolver.press {
      await open(season: next?.season, episode: next?.episode, in: $0)
    })
  }

  /// What a stream says of itself as marks; nil when it says nothing.
  private static func facts(_ stream: PlaybackStream) -> TitlePlaybackFacts? {
    let quality: String? = switch stream.quality {
    case .uhd: "4K"
    case .fullHD, .hd: "HD"
    case .sd: "SD"
    case nil: nil
    }
    var facts = TitlePlaybackFacts(sourceQuality: quality, captions: !stream.subtitles.isEmpty)
    if let size = stream.size, size > 0 { facts.note = ByteCountFormatter.string(fromByteCount: size, countStyle: .file) }
    return facts.isEmpty ? nil : facts
  }

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome {
    if let video = await resolver.addonPlay(id, season: season, episode: episode) { return .play(video) }
    return resolver.addonAnswer(id, season: season, episode: episode) == .noAnswer ? .noAnswer : .failed(nil)
  }
}
