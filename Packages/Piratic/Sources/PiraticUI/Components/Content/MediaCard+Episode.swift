//
//  MediaCard+Episode.swift
//  PiraticUI
//
//  An episode's landscape card: its caption, and the card of an episode that is only on a
//  schedule. A source's own episode is mapped beside its types (`KinoPubCards`).
//

import Foundation
import PiraticMedia

public extension MediaCard {

  /// A landscape card for an episode that exists only on a schedule — announced or
  /// simply not uploaded yet. Inert: nothing to play, so Select opens nothing.
  ///
  /// `backdropURLs`: the series' own pictures, best first, tried in turn while the episode
  /// has no still. At most two.
  ///
  /// `id` is the caller's synthetic (negative) rail id, kept outside kino.pub's ids.
  init(unavailableEpisodeID id: Int,
       number: Int,
       noun: EpisodeNoun = .episode,
       title: String?,
       episodeLabel: String?,
       dateLabel: String?,
       stillURL: String?,
       backdropURLs: [String] = [],
       durationSeconds: Int? = nil,
       unavailableNotice: String? = nil,
       isWatched: Bool = false,
       playsElsewhere: Bool = false) {
    let pictures = ([stillURL].compactMap(\.self) + backdropURLs).filter { !$0.isEmpty }
    let still = pictures.first ?? ""
    let caption = Self.episodeCaption(name: title ?? "",
                                      number: number,
                                      noun: noun,
                                      episodeLabel: episodeLabel,
                                      dateLabel: dateLabel,
                                      fallbackTitle: episodeLabel ?? "")
    self.init(id: id,
              posterURL: still,
              title: caption.title,
              backdropURL: pictures.dropFirst().first,
              landscapeImageURL: still,
              overlayLabel: caption.meta,
              isWatched: isWatched,
              isSeries: true,
              durationSeconds: durationSeconds.flatMap { $0 >= 60 ? $0 : nil },
              // Another source plays it: the card wears Play as any episode does.
              primaryAction: playsElsewhere ? .play : .openDetail)
    self.unavailableNotice = unavailableNotice
    self.fallbackBackdropURL = pictures.dropFirst(2).first
  }

  /// Title line + meta line for an episode caption.
  ///
  /// One ruleset with the tvOS season rail and future/unavailable tiles:
  /// `EpisodeText.listItem` — «7. Name» / «7 серия» / «Ep 7». The date (when there
  /// is one) sits alone under it. `episodeLabel` is ignored when building the title
  /// so platforms cannot drift back to "name only, number on focus".
  package static func episodeCaption(name: String,
                                     number: Int,
                                     noun: EpisodeNoun = .episode,
                                     episodeLabel: String?,
                                     dateLabel: String?,
                                     fallbackTitle: String) -> (title: String, meta: String?) {
    let meaningful = EpisodeTitle.meaningful(name, number: number)
    let title = EpisodeText(season: nil, number: number, name: meaningful, noun: noun).listItem()
    let meta = dateLabel.flatMap { $0.isEmpty ? nil : $0 }
    // Keep a non-empty title even if listItem somehow cannot form one.
    return (title.isEmpty ? (episodeLabel ?? fallbackTitle) : title, meta)
  }
}
