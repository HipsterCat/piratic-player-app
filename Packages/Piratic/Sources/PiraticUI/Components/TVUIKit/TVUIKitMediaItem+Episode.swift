#if os(tvOS)
//
//  TVUIKitMediaItem+Episode.swift
//  PiraticUI
//
//  One 16:9 episode tile for the title-page season rail and the player's Episodes tab.
//  Two constructors for one idea is a defect (AGENTS.md): both surfaces call this.
//

import UIKit

public extension TVUIKitMediaItem {
  /// `symbol` marks the tile as an episode's: until a picture comes it is the bare
  /// `TVUIKitTileArtwork.episodePlate`; the symbol itself is not drawn. `uniqueStill` is the worker / TMDB frame;
  /// `kinopubStill` is the 404 rung; `backdrop`, then `fallbackBackdrop`, are last.
  /// `focusGlyph` is Play on a playable episode — the hover affordance the Mac and iPad cards already show.
  static func episodeRail(
    id: Int,
    uniqueStill: URL?,
    kinopubStill: URL?,
    backdrop: URL?,
    fallbackBackdrop: URL? = nil,
    caption: String,
    status: TVUIKitMediaItemStatus,
    timeLabel: String?,
    badgeText: String? = nil,
    focusGlyph: LandscapePlayGlyph?,
    isNowPlaying: Bool = false
  ) -> TVUIKitMediaItem {
    let fallback = kinopubStill.flatMap { $0 == uniqueStill ? nil : $0 }
    let backdrop = backdrop.flatMap {
      $0 == uniqueStill || $0 == fallback ? nil : $0
    }
    var item = TVUIKitMediaItem(
      id: id,
      imageURL: uniqueStill,
      tint: .secondaryLabel,
      symbol: "play.rectangle.on.rectangle",
      caption: caption,
      status: status,
      timeLabel: timeLabel,
      badgeText: badgeText,
      isNowPlaying: isNowPlaying,
      focusGlyph: focusGlyph,
      backdropImageURL: backdrop,
      fallbackImageURL: fallback
    )
    item.fallbackBackdropImageURL = fallbackBackdrop
    item.showsPlayingBadge = isNowPlaying
    return item
  }
}

/// When the now-playing stroke is drawn: on the live player's channels and programmes. An
/// episode says «Играет» in the badge corner instead, a white ring there passed for focus
/// (Sasha, 2026-12-25). It sits around the *resting* still only:
/// focused, the system focus effect (including Increase Focus Visibility) is the
/// one outline. Guessing the focus zoom to hug a second ring produced two white
/// borders with different corner radii.
public enum TVUIKitNowPlayingChrome {
  public static func drawsRing(isNowPlaying: Bool, isFocused: Bool, showsBadge: Bool = false) -> Bool {
    isNowPlaying && !isFocused && !showsBadge
  }
}
#endif
