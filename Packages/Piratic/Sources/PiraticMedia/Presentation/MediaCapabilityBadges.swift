//
//  MediaCapabilityBadges.swift
//  PiraticMedia
//
//  Capability facts derived from item / file / optional HLS probes — not from the
//  local device's advertised decode support. Views decide how to render them.
//

import Foundation

/// Truthful playback/capability chips for a title. Decoupled from any specific UI
/// so posters, heroes and Info panels can share one source of facts.
public struct MediaCapabilityBadges: Hashable, Sendable {
  public var is4K: Bool
  public var isHD: Bool
  public var isHDR: Bool
  public var is3D: Bool
  /// Under 720p — `SD`, drawn only where the quality is a badge rather than a word.
  public var isSD: Bool
  /// A described-video track (`AudioTracks.looksLikeAudioDescription`).
  public var hasAudioDescription: Bool
  public var ageRating: String?
  public var hasClosedCaptions: Bool
  public var languages: [String]
  public var audioChannelHint: String?

  public init(
    is4K: Bool = false,
    isHD: Bool = false,
    isHDR: Bool = false,
    is3D: Bool = false,
    isSD: Bool = false,
    hasAudioDescription: Bool = false,
    ageRating: String? = nil,
    hasClosedCaptions: Bool = false,
    languages: [String] = [],
    audioChannelHint: String? = nil
  ) {
    self.is4K = is4K
    self.isHD = isHD
    self.isHDR = isHDR
    self.is3D = is3D
    self.isSD = isSD
    self.hasAudioDescription = hasAudioDescription
    self.ageRating = ageRating
    self.hasClosedCaptions = hasClosedCaptions
    self.languages = languages
    self.audioChannelHint = audioChannelHint
  }

  /// Compact chips suitable for a poster corner (defaults: 4K / HDR when known).
  public var posterChips: [String] {
    var chips: [String] = []
    if is4K { chips.append("4K") }
//    if isHDR { chips.append("HDR") }
    return chips
  }

  /// Richer set for detail / hero metadata.
  public var detailChips: [String] {
    var chips: [String] = []
      if is4K {
          chips.append("4K") }
//    } else if isHD {
//      chips.append("HD")
//    }
//    if isHDR { chips.append("HDR") }
  else  if is3D { chips.append("3D") }
    if let ageRating, !ageRating.isEmpty { chips.append(ageRating) }
//    if hasClosedCaptions { chips.append("CC") } // not that simple depends on lang etc better ignore it now
//    if let audioChannelHint, !audioChannelHint.isEmpty { chips.append(audioChannelHint) }
//    for language in languages.prefix(2) where !language.isEmpty {
//      chips.append(language)
//    }
    return chips
  }

  public var isEmpty: Bool {
    detailChips.isEmpty
  }

  /// The drawn badges of `PiraticUI`'s `Media.xcassets/badges`, by asset name, for the
  /// title page: one quality mark (4K, else HD, else SD), then 3D and AD. The words they
  /// replace were typed capsules (Sasha, 2026-11-08). The certification is not a badge
  /// here — it is a word in the facts line.
  public var detailBadgeAssets: [String] {
    var names: [String] = []
    if is4K { names.append("4K") } else if isHD { names.append("HD") } else if isSD { names.append("SD") }
    if is3D { names.append("3D") }
    if hasAudioDescription { names.append("AD") }
    return names
  }
}
