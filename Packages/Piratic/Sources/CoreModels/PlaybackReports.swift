import Foundation

/// What a source that keeps the viewer's place is told while its stream plays.
public enum PlaybackState: Sendable { case playing, paused, stopped }

/// A part of a film or an episode the player offers to skip, as the source itself found it
/// in the very file being played. Seconds of the stream.
public struct SkipMark: Hashable, Sendable {
  public enum Kind: Sendable { case intro, recap, credits, preview }

  public let kind: Kind
  public let start: TimeInterval
  public let end: TimeInterval

  public init(kind: Kind, start: TimeInterval, end: TimeInterval) {
    self.kind = kind
    self.start = start
    self.end = end
  }
}
