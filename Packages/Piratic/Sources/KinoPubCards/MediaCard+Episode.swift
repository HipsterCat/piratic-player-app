//
//  MediaCard+Episode.swift
//  KinoPubCards
//
//  One mapping from an episode to the landscape card History and Continue Watching
//  already draw, so the detail rail and the season grid stop growing lookalikes.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI

public extension MediaCard {

  /// An episode as a landscape `MediaCard`.
  ///
  /// The caller owns the strings the payload cannot compose on its own: `title`
  /// (kino.pub's name, or a schedule's when the episode has none) and
  /// `dateLabel` (already formatted — the UI package does not know this app's date rules).
  /// `stillURL` overrides the episode thumbnail when an external schedule carries a
  /// better one. The visible title is always `EpisodeText.listItem` («7. Name» /
  /// «7 серия») so tvOS, iPhone and macOS share one labeling ruleset with future
  /// episode tiles. `episodeLabel` is kept for call-site compatibility only.
  init(episode: Episode,
       in season: Season? = nil,
       title: String? = nil,
       episodeLabel: String? = nil,
       dateLabel: String? = nil,
       stillURL: String? = nil,
       primaryAction: MediaCardPrimaryAction = .play) {
    // Settings › Spoilers: an episode not started yet keeps its name and still to itself.
    let rawStill = stillURL ?? episode.thumbnail
    let still = EpisodeSpoilers.blursStill(of: episode) ? EpisodeSpoilers.blurred(rawStill) : rawStill
    // A place mid-way wins over kino.pub's watched flag: a watched episode played again
    // up to 20:00 shows its bar and the time left, like any unfinished one — not a tick
    // over a place Play then resumes (Sasha, 2026-12-10). `resumeFraction` already applied
    // the start floor and the watched threshold, so credits still read watched.
    let progress = episode.watchProgress.resumeFraction
    let isWatched = episode.showsWatched
    let shownName = EpisodeSpoilers.hidesTitle(of: episode) ? "" : (title ?? episode.displayName ?? "")
    let itemID = season?.mediaId ?? episode.mediaId
    let noun = EpisodeNoun.of(itemID)
    let caption = Self.episodeCaption(name: shownName,
                                      number: episode.number,
                                      noun: noun,
                                      episodeLabel: episodeLabel
                                        ?? EpisodeText(season: nil, number: episode.number, noun: noun)
                                          .listItem(),
                                      dateLabel: dateLabel,
                                      fallbackTitle: episode.fixedTitle)

    self.init(id: episode.id,
              posterURL: still,
              title: caption.title,
              progress: progress,
              landscapeImageURL: still,
              overlayLabel: caption.meta,
              itemID: itemID ?? episode.id,
              video: episode.number,
              season: season?.number ?? episode.seasonNumber,
              mediaID: episode.id,
              isWatched: isWatched,
              isSeries: true,
              durationSeconds: episode.duration >= 60 ? episode.duration : nil,
              primaryAction: primaryAction)
  }
}
