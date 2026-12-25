//
//  PlaybackAlternatives.swift
//  Piratic
//

import Foundation
import KinoPubBackend

/// Other sources for a film or an episode that failed to play, offered as buttons in the
/// player's «Не удалось загрузить» alert. Mid-play, nothing switches by itself (Sasha,
/// 2026-12-11: «переключение … ужасно будет работать … надо предлагать человеку при ошибке
/// другие источники»): the viewer picks one, and it plays in the same player.
///
/// A start that never showed a frame is the exception: the player walks these candidates
/// itself (`PlaybackStartup.shouldFallbackToNextCandidate`). A playable stub clip
/// (Flex-style 10 s error video of a full movie) is the same failed start. A pick
/// from the alert or «Где смотреть» mid-play keeps the playhead
/// (`PlaybackStartup.clampedPosition`). The same register also answers the next
/// episode of a series in the source last picked (`nextEpisode`).
///
/// The detail page knows what each source has (the rows of «Выберите версию»), the player
/// only the item that failed: the page registers its title here and the player asks by the
/// failed item's title id. A page that is gone offers nothing.
@MainActor
final class PlaybackAlternatives {
  static let shared = PlaybackAlternatives()

  /// What picking a source ends in: the video and the mode it plays in, or why not.
  enum Outcome {
    case play(any PlayableItem, WatchMode)
    case failed(String)
    /// The viewer's own server: the reason, and its file for another player.
    case serverFailed(ServerPlayFailure)
  }

  struct Alternative: Identifiable {
    /// The source: «filmix», «soap4me», «hdrezka», «kinopub»…
    let id: String
    /// The button: «Смотреть на Filmix».
    let title: String
    /// Never tried by the player itself: a card goes on in the source remembered for it, and
    /// another one is the viewer's to pick.
    var needsPick = false
    let resolve: @MainActor () async -> Outcome
  }

  /// At most this many sources in the alert, the best first: the rest are in «Выберите версию».
  static let limit = 4

  /// The pages opened last, newest last. A page stays registered while its player is up
  /// (on iPhone the player is pushed over it, so the page is off screen then), and only the
  /// last few are kept: each holds its page's model.
  private var providers: [(titleID: Int, provider: @MainActor (any PlayableItem) -> [Alternative])] = []
  /// Same pages, for the next official episode in the source the viewer last picked.
  private var continuations: [(titleID: Int, advance: @MainActor (any PlayableItem) async -> Outcome?)] = []
  /// The series a source's episode belongs to, for the player's episode lists
  /// (`SourceEpisodes`), and how to open another of its episodes from the same source.
  struct Series {
    let title: any PlaybackTitle
    let open: @MainActor (_ playing: ExternalVideo, _ season: Int, _ episode: Int) async -> Outcome
  }
  private var series: [(titleID: Int, series: Series)] = []
  private static let kept = 3
  /// What a card started with no page behind it (`RememberedSourcePlayback`): the last one
  /// only. A page of the same title knows more sources and goes first.
  private var card: (titleID: Int, provider: @MainActor (any PlayableItem) -> [Alternative],
                     advance: @MainActor (any PlayableItem) async -> Outcome?, series: Series?)?

  func setCard(titleID: Int, provider: @escaping @MainActor (any PlayableItem) -> [Alternative],
               advance: @escaping @MainActor (any PlayableItem) async -> Outcome?, series: Series? = nil) {
    card = (titleID, provider, advance, series)
  }

  /// The page of `titleID` offers these; a later page of the same title replaces them.
  func register(titleID: Int, provider: @escaping @MainActor (any PlayableItem) -> [Alternative]) {
    guard titleID != 0 else { return }
    providers.removeAll { $0.titleID == titleID }
    providers.append((titleID, provider))
    if providers.count > Self.kept { providers.removeFirst(providers.count - Self.kept) }
  }

  /// What the next episode of this title should play, in the remembered source.
  func registerContinuation(titleID: Int,
                            advance: @escaping @MainActor (any PlayableItem) async -> Outcome?) {
    guard titleID != 0 else { return }
    continuations.removeAll { $0.titleID == titleID }
    continuations.append((titleID, advance))
    if continuations.count > Self.kept {
      continuations.removeFirst(continuations.count - Self.kept)
    }
  }

  func registerSeries(titleID: Int, _ found: Series) {
    guard titleID != 0 else { return }
    series.removeAll { $0.titleID == titleID }
    series.append((titleID, found))
    if series.count > Self.kept { series.removeFirst(series.count - Self.kept) }
  }

  /// Nil once the page and the card are gone.
  func series(of video: ExternalVideo) -> Series? {
    series.last { $0.titleID == video.titleID }?.series
      ?? card.flatMap { $0.titleID == video.titleID ? $0.series : nil }
  }

  func alternatives(for item: any PlayableItem) -> [Alternative] {
    let titleID = (item as? ExternalVideo)?.titleID ?? item.metadata.id
    // A card's Play that came to nothing: only the card knows which source it was.
    if item is DeferredCardPlayback, let card, card.titleID == titleID { return Array(card.provider(item).prefix(Self.limit)) }
    var found = providers.last { $0.titleID == titleID }?.provider(item) ?? []
    if found.isEmpty, let card, card.titleID == titleID { found = card.provider(item) }
    return Array(found.prefix(Self.limit))
  }

  /// The next official episode of `item`'s series, from the source last picked on the
  /// title page. Nil when Settings say stop, there is no next, or the page is gone.
  func nextEpisode(after item: any PlayableItem) async -> Outcome? {
    let titleID = (item as? ExternalVideo)?.titleID ?? item.metadata.id
    if let outcome = await continuations.last(where: { $0.titleID == titleID })?.advance(item) { return outcome }
    guard let card, card.titleID == titleID else { return nil }
    return await card.advance(item)
  }

  /// The season and episode of what failed, official numbering for another source's video,
  /// kino.pub's own for its stream; nil for a film. `isTitle` false: a trailer, a clip, a
  /// channel — nothing to offer instead.
  static func numbers(of item: any PlayableItem) -> (isTitle: Bool, season: Int?, episode: Int?) {
    if let video = item as? ExternalVideo {
      guard case let .title(season, episode) = video.content else { return (false, nil, nil) }
      return (true, season, episode)
    }
    return (true, item.metadata.season, item.metadata.video)
  }
}
