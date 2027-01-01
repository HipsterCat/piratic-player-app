//
//  OfflineTracks.swift
//
//

import Foundation

/// **The one dub and the subtitles a download takes along** (Settings › Downloads, «Best»).
///
/// Decides nothing itself: `decide` is the player's own rule (`TrackResolver`, through
/// `PlaybackPreflight`), so a download holds what the title would have opened with.
public enum OfflineTracks {

  public struct Choice: Equatable, Sendable {
    /// Positions in the master's groups. Nil: nothing to choose from.
    public var audio: Int?
    /// What the player would switch on.
    public var subtitle: Int?
    /// Signs and foreign speech in the dub's language, beside `subtitle`.
    public var forced: [Int]

    public init(audio: Int? = nil, subtitle: Int? = nil, forced: [Int] = []) {
      self.audio = audio
      self.subtitle = subtitle
      self.forced = forced
    }
  }

  public static func best<A: AudioRendition, S: SubtitleRendition>(
    audio: [A], subtitles: [S], apiTracks: [AudioTrackInfo],
    decide: ([AudioTrackInfo], [SubtitleTrack]) -> TrackDecision
  ) -> Choice {
    // The rows this master carries; without any, what its own names say.
    let rows = AudioRenditions.pairing(audio, apiTracks: apiTracks, naming: .asDelivered)
    let paired = rows.compactMap { $0 }
    let menu = paired.isEmpty ? AudioRenditions.menu(from: audio) : paired
    let tracks = SubtitleRenditions.catalog(subtitles)
    let decision = decide(menu, tracks)

    var choice = Choice()
    if let track = decision.audio {
      choice.audio = paired.isEmpty ? menu.firstIndex(of: track) : rows.firstIndex(of: track)
      choice.forced = tracks.filter {
        $0.isForced && !track.languageKey.isEmpty && SubtitleTracks.languageKey($0.lang) == track.languageKey
      }.map(\.index)
    }
    choice.subtitle = decision.subtitle.flatMap {
      SubtitleRenditions.renditionIndex(for: $0, among: tracks, in: subtitles)
    }
    choice.forced.removeAll { $0 == choice.subtitle }
    return choice
  }
}
