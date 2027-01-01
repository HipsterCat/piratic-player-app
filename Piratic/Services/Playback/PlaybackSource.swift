//
//  PlaybackSource.swift
//  Piratic
//

import Foundation
import KinoPubBackend
import PiraticMetadata

/// **A source a title plays from besides Кинопаб, described by itself**: its name, its place
/// among the others, and what `PlaybackResolver` found on it. Each lives beside its part of
/// the resolver (`PlaybackResolver+Filmix.swift`…); a new one conforms here and gets a line in
/// `PlaybackSources`, and nothing else asks which source it is.
///
/// Numbers of episodes are the official ones (TMDB / TVmaze); none means the film.
protocol PlaybackSource: Sendable {
  /// Its row in «Выберите версию» and its card in «Где смотреть».
  var id: String { get }
  var name: String { get }
  /// What the `ExternalVideo.sourceKey` of its videos starts with.
  var keyPrefix: String { get }
  /// Its group in `SourceOrder`.
  var tier: Int { get }
  /// Found by the title's name in a live search, not by an id: «Где смотреть» always has a
  /// row for it, apart from the services that play here.
  var isFoundByName: Bool { get }
  /// What it names of a title are files it has, matched by the title's ids: true even of a
  /// title not out yet.
  var listsOwnFiles: Bool { get }
  /// False where this build lacks what it takes to play it: it only opens the service's app.
  var playsInThisBuild: Bool { get }

  // MARK: Reaching it

  /// Set up on this device.
  @MainActor var isConnected: Bool { get }
  /// False when it is known within seconds to be off.
  @MainActor func answers() async -> Bool
  /// What the viewer reads when it is silent.
  @MainActor var noAnswerText: String { get }
  /// Signing in is all it lacks to play here.
  @MainActor var needsSignIn: Bool { get }
#if os(tvOS)
  /// The account it needs before it plays this title here.
  @MainActor func signIn(in resolver: PlaybackResolver) -> WatchSignIn?
#endif

  // MARK: Finding a title

  /// What else than TMDB tells its id of a series.
  var metadataSources: Set<MetadataSourceID> { get }
  /// Finds the title on this source alone. `loadOffers` fills «Где смотреть»'s list, for one
  /// that is found through it.
  @MainActor func find(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async
  /// Goes on once the metadata told more of the title's ids.
  @MainActor func finishFinding(_ identity: MediaIdentity, in resolver: PlaybackResolver, loadOffers: @MainActor () async -> Void) async

  // MARK: In the lists

  /// Its row in «Выберите версию» and «Где смотреть»: what it has of the film or the episode.
  /// Nil when there is nothing to name.
  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource?
  /// What its card in «Где смотреть» opens: the film, or the episode Play would.
  @MainActor func openCard(in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome
  /// What Play opens on it, on a page without Кинопаб; nil when it has nothing for Play.
  /// `next`: the episode to go on with by the official list, whatever source has it.
  @MainActor func lead(next: EpisodeNumbers?, in resolver: PlaybackResolver) -> SourceLead?
  /// The very file it opens without a pick, for the line above that Play.
  @MainActor func opening(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> TitlePlaybackFacts?
  /// How much of the series it has, for the same line.
  @MainActor func extent(season: Int, in resolver: PlaybackResolver) -> SourceExtent?
  /// The popup of «Где смотреть» names it while the services are being asked.
  var isNamedWhileAsked: Bool { get }
  /// It has the series without this episode, and its card and row say so: the viewer looks
  /// for it by name.
  @MainActor func saysItLacks(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool

  // MARK: What it has

  /// Whether this card of its plays the title in our player.
  @MainActor func plays(_ offer: WatchOffer, in resolver: PlaybackResolver) -> Bool
  /// Nil when only asking for the episode would tell, or its list has not come.
  @MainActor func has(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool?
  /// The episodes it lists itself, where it gives numbers.
  @MainActor func episodes(in resolver: PlaybackResolver) -> [EpisodeSchedule]

  // MARK: Playing

  @MainActor func play(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> SourcePlayOutcome
  /// The same for a pressed row, a copy kept on the device first, with what to say when it
  /// does not play.
  @MainActor func open(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome
  /// That, where the source gave no reason of its own.
  var playFailedText: String { get }

  // MARK: Downloading

  /// Asked for what another source failed to download.
  var isAskedAfterFailedDownload: Bool { get }
  /// Whether it is known to have something of the title to download.
  @MainActor func hasDownloads(in resolver: PlaybackResolver) -> Bool
  /// Whether it has this very film or episode.
  @MainActor func hasDownload(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> Bool
  @MainActor func download(season: Int?, episode: Int?, maxLines: Int?, withSubtitles: Bool,
                           in resolver: PlaybackResolver) async -> SourceDownloadOutcome
  /// What a download's request carries besides its address.
  @MainActor func downloadHeaders(for url: URL) -> [String: String]
}

enum SourcePlayOutcome {
  case play(ExternalVideo)
  /// Nil: it has no such video, or did not hand it out.
  case failed(String?)
  case noAnswer

  var video: ExternalVideo? {
    if case .play(let video) = self { video } else { nil }
  }

  init(_ video: ExternalVideo?) {
    self = video.map(Self.play) ?? .failed(nil)
  }
}

enum SourceDownloadOutcome {
  case found(SourceDownloads.Stream)
  /// Nil: it has no such video, or did not hand it out.
  case failed(SourceDownloads.Failure?)
}

extension PlaybackSource {
  var tier: Int { SourceOrder.rest }
  var isFoundByName: Bool { false }
  var listsOwnFiles: Bool { false }
  var playsInThisBuild: Bool { true }
  var isNamedWhileAsked: Bool { false }
  var playFailedText: String { String(format: String(localized: "SourceUnavailable_NoVideo"), name) }
  var metadataSources: Set<MetadataSourceID> { [] }
  var isAskedAfterFailedDownload: Bool { true }

  @MainActor var needsSignIn: Bool { false }
  @MainActor func answers() async -> Bool { true }
  @MainActor var noAnswerText: String {
    String(format: String(localized: "SourceUnavailable_NoAnswer"), name)
  }
#if os(tvOS)
  @MainActor func signIn(in resolver: PlaybackResolver) -> WatchSignIn? { nil }
#endif

  @MainActor func finishFinding(_ identity: MediaIdentity, in resolver: PlaybackResolver,
                                loadOffers: @MainActor () async -> Void) async {}

  @MainActor func row(_ query: SourceQuery, in resolver: PlaybackResolver) -> VersionSource? { nil }
  @MainActor func openCard(in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    // Which episode a series' card opens, only the source can say.
    resolver.isSeriesTitle ? .failed(playFailedText) : await open(season: nil, episode: nil, in: resolver)
  }
  @MainActor func lead(next: EpisodeNumbers?, in resolver: PlaybackResolver) -> SourceLead? { nil }
  @MainActor func opening(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> TitlePlaybackFacts? { nil }
  @MainActor func extent(season: Int, in resolver: PlaybackResolver) -> SourceExtent? { nil }
  @MainActor func saysItLacks(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool { false }

  @MainActor func open(season: Int?, episode: Int?, in resolver: PlaybackResolver) async -> PlaybackAlternatives.Outcome {
    switch await resolver.play(from: id, season: season, episode: episode) {
    case .play(let video): .play(video, .trailer)
    case .failed(let reason): .failed(reason ?? playFailedText)
    case .noAnswer: .failed(noAnswerText)
    }
  }

  @MainActor func plays(_ offer: WatchOffer, in resolver: PlaybackResolver) -> Bool {
    PlaybackResolver.playsThroughLampac(offer)
  }

  @MainActor func has(season: Int, episode: Int, in resolver: PlaybackResolver) -> Bool? { nil }
  @MainActor func episodes(in resolver: PlaybackResolver) -> [EpisodeSchedule] { [] }

  @MainActor func hasDownloads(in resolver: PlaybackResolver) -> Bool { false }
  @MainActor func hasDownload(season: Int?, episode: Int?, in resolver: PlaybackResolver) -> Bool {
    resolver.downloadSources.contains(id)
  }

  @MainActor func download(season: Int?, episode: Int?, maxLines: Int?, withSubtitles: Bool,
                           in resolver: PlaybackResolver) async -> SourceDownloadOutcome {
    await resolver.downloadAsPlayed(from: id, season: season, episode: episode, maxLines: maxLines)
  }

  @MainActor func downloadHeaders(for url: URL) -> [String: String] { [:] }
}

/// Every source there is. The plugins added by a link and the ones behind the viewer's Lampac
/// server are known by their ids alone.
enum PlaybackSources {
  static let servers: [any PlaybackSource] = MediaServerPlugins.all.map { ServerPlaybackSource(source: .init(service: $0.id.rawValue)) }

  /// In the order their downloads are listed.
  static let services: [any PlaybackSource] = [
    Soap4mePlaybackSource(), FilmixPlaybackSource(), OnlinePlaybackSource(.vk), OnlinePlaybackSource(.rutube),
  ]

  private static let byID = Dictionary((servers + services).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

  static func of(_ id: String) -> any PlaybackSource {
    if let source = byID[id] { return source }
    if let server = ServerSourceID(id) { return ServerPlaybackSource(source: server) }
    return AddonPlaybackSource(id: id) ?? LampacPlaybackSource(id: id)
  }

  /// The source of a video, by its `sourceKey`.
  static func id(ofKey key: String) -> String? {
    if let id = AddonPlaybackSource.id(ofKey: key) { return id }
    if let source = byID.values.first(where: { key.hasPrefix($0.keyPrefix) }) { return source.id }
    return LampacPlaybackSource.id(ofKey: key)
  }
}
