//
//  MediaCapabilityBadges+KinoPub.swift
//  KinoPubBackend
//
//  The badges of a kino.pub title, from its files and tracks.
//

import Foundation
import PiraticMedia

public extension MediaCapabilityBadges {
  /// Builds from the catalogue item. `videoRange` is the HLS `VIDEO-RANGE` when a
  /// playlist has been probed (`PQ` / `HLG` ⇒ HDR). Do not pass device capabilities.
  static func from(
    item: MediaItem,
    ageRating: String? = nil,
    videoRange: String? = nil,
    closedCaptions: Bool? = nil
  ) -> MediaCapabilityBadges {
    let maxHeight = item.detailFiles.map(\.h).max() ?? 0
    let qualityHint = max(item.quality, maxHeight)
    let is4K = qualityHint >= 2160
    let isHD = !is4K && qualityHint >= 720
    // HDR, CC and the AC-3 hint are off for now (their arguments below are commented out
    // with them); uncomment together.
//    let range = videoRange?.uppercased() ?? ""
//    let isHDR = range == "PQ" || range == "HLG" || range.contains("HDR")
    let is3D = item.is3D
    let isSD = !is4K && !isHD && qualityHint > 0
    let hasAD = item.detailAudioTracks.contains(where: \.isAudioDescription)
//    let hasCC = closedCaptions ?? item.subtitles.contains { subtitle in
//      let lang = subtitle.lang.lowercased()
//      return lang.contains("cc") || lang.contains("sdh")
//    }
    // Prefer a short surround cue from the AC-3 flag when channels aren't known yet.
//    let audioHint: String? = (item.ac3 ?? 0) > 0 ? "DD" : nil
    return MediaCapabilityBadges(
      is4K: is4K,
      isHD: isHD,
//      isHDR: isHDR,
      is3D: is3D,
      isSD: isSD,
      hasAudioDescription: hasAD,
      ageRating: ageRating,
//      hasClosedCaptions: hasCC,
//      languages: [],
//      audioChannelHint: audioHint
    )
  }
}
