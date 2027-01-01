//
//  DolbyTwin.swift
//
//  Кинопаб ships one dub as AAC and as AC-3: which of the two to open.
//

import Foundation

public extension AudioTrackInfo {
  /// AC-3, the codec Кинопаб's `ac3` mark is about.
  var isDolbyDigital: Bool { ["ac3", "ac-3"].contains(codec.lowercased()) }
}

/// **The same dub in the codec the output deserves.** The dub is `TrackResolver`'s; this only
/// swaps it for its copy in the other codec. Кинопаб's own app asks the server for it with
/// `ac3default=1`, which does nothing but move `DEFAULT=YES` to the AC-3 rows (checked on live
/// links, 2027-01-01). Our player picks the rendition itself, so it needs no parameter.
public enum DolbyTwin {

  public enum Output: Equatable, Sendable {
    /// Six channels or more: a receiver, a soundbar, a television that says it takes them.
    case surround
    /// Two speakers, nothing to do with the rest.
    case stereo
    /// Not known, or the system places the channels by itself: the choice stays as made.
    case unknown
  }

  /// `choice`, or its twin from `menu`. AC-3 only on a surround output, with six channels or
  /// more and never fewer than the AAC had; `avoidsDolby` (the viewer switched away from AC-3
  /// by hand) and a stereo output take the AAC one. Without a twin nothing changes.
  public static func track(for choice: AudioTrackInfo, in menu: [AudioTrackInfo],
                           output: Output, avoidsDolby: Bool) -> AudioTrackInfo {
    let wantsDolby = output == .surround && !avoidsDolby
    if wantsDolby, !choice.isDolbyDigital {
      return twins(of: choice, in: menu).first {
        $0.isDolbyDigital && $0.channels >= 6 && $0.channels >= choice.channels
      } ?? choice
    }
    if choice.isDolbyDigital, output == .stereo || avoidsDolby {
      return twins(of: choice, in: menu).filter { !$0.isDolbyDigital }
        .max { $0.channels < $1.channels } ?? choice
    }
    return choice
  }

  /// The viewer moved between the two copies of one dub: true, away from AC-3; false, to it;
  /// nil, it was no such move.
  public static func avoidsDolby(after opened: AudioTrackInfo, picked: AudioTrackInfo) -> Bool? {
    guard opened != picked, isSameDub(opened, picked), opened.isDolbyDigital != picked.isDolbyDigital else { return nil }
    return opened.isDolbyDigital
  }

  private static func twins(of track: AudioTrackInfo, in menu: [AudioTrackInfo]) -> [AudioTrackInfo] {
    menu.filter { $0 != track && isSameDub($0, track) }
  }

  /// Language, kind and studio to the letter: an unnamed row is no twin of a named one.
  private static func isSameDub(_ one: AudioTrackInfo, _ other: AudioTrackInfo) -> Bool {
    one.languageKey == other.languageKey && one.kindRank == other.kindRank
      && (one.authorTitle ?? "") == (other.authorTitle ?? "") && one.isAudioDescription == other.isAudioDescription
  }
}
