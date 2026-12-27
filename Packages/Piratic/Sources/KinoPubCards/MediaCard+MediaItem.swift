//
//  MediaCard+MediaItem.swift
//  KinoPubCards
//
//  A kino.pub catalogue item as the app's poster card, its scores and its list row.
//

import Foundation
import KinoPubBackend
import PiraticMedia
import PiraticUI

public extension MediaCard {
  /// The standard mapping from a catalog item, so grids and rows draw the same card:
  /// the payload into the media model (`KinoPubMediaMapping`), then the model's card
  /// (`MediaCard(ref:entity:state:)`).
  init(_ item: MediaItem) {
    self.init(ref: item.titleRef, entity: item.mediaEntity, state: ViewerState(reportedBy: item))
  }

  /// A catalogue item's card for a «Список» row. Not every card carries the facts: a card
  /// kept on disk has none, and would differ from the fresh one on every launch.
  static func listRow(_ item: MediaItem) -> MediaCard {
    var card = MediaCard(item)
    card.listFacts = MediaCardListFacts(item)
    return card
  }
}

public extension MediaScores {
  init(_ item: MediaItem) {
    self.init(
      imdb: item.imdbRating,
      imdbVotes: item.imdbVotes,
      kinopoisk: item.kinopoiskRating,
      kinopoiskVotes: item.kinopoiskVotes
    )
  }
}

public extension MediaCardListFacts {
  /// What a Кинопаб listing sends with every title.
  convenience init(_ item: MediaItem) {
    self.init { facts in
      facts.overview = item.plot
      facts.countries = item.countries.map(\.title)
      facts.directors = item.director
      facts.cast = item.cast
      facts.voice = item.voice
      facts.audioTracks = item.langs
      facts.hasAC3 = (item.ac3 ?? 0) > 0
      // Only a title's own page lists its seasons.
      facts.seasons = item.seasons?.count
    }
  }
}
