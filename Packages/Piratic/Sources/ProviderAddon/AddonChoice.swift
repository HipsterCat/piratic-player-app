import CoreModels
import Foundation

/// Telling a plugin's streams apart: the protocol gives them no ids, only the plugin's words.
extension AddonProvider {
  /// The kind of a stream, the same in the next episode: what is remembered when the viewer
  /// picks one by hand.
  public static func variant(of stream: PlaybackStream) -> String? { stream.group ?? stream.name }

  /// The stream to open: the one picked by hand, as the plugin gives it now; else one of the
  /// kind the viewer watches; else the plugin's first, its best by the protocol.
  public static func choice(from streams: [PlaybackStream], picked: PlaybackStream? = nil,
                            remembered: String? = nil) -> PlaybackStream? {
    if let picked {
      let same = streams.filter { variant(of: $0) == variant(of: picked) && $0.details == picked.details }
      // The place in the answer tells apart streams described alike.
      return same.first { $0.key == picked.key } ?? same.first
    }
    return remembered.flatMap { kind in streams.first { variant(of: $0) == kind } } ?? streams.first
  }

  /// One line of the plugin's words about a stream, for a list under the plugin's own name.
  /// Nil when it says nothing but that name.
  public func words(for stream: PlaybackStream) -> String? {
    let line = [stream.details, stream.name].lazy.compactMap { $0 }
      .flatMap { $0.split(whereSeparator: \.isNewline) }
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty && $0.caseInsensitiveCompare(displayName) != .orderedSame }
    guard let line, line.count > 80 else { return line }
    return line.prefix(79) + "…"
  }
}
