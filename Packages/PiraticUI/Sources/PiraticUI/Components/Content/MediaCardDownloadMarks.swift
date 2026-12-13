//
//  MediaCardDownloadMarks.swift
//  PiraticUI
//
//  What a card's download glyph reads: which titles and episodes are on the device and
//  which are on their way (Sasha, 2026-12-03: «бейдж „загружено“ и статус на карточке
//  горизонтальной и постере обязательно надо, иконки достаточно»).
//
//  Coarse on purpose. It changes when a download starts, finishes or goes away, never on
//  a progress tick: every visible card reads it, and a ring per card redrawn four times a
//  second would cost a shelf its scroll. The app's `DownloadsCenter` writes it.
//

import SwiftUI
import Observation

@MainActor
@Observable
public final class MediaCardDownloadMarks {
  public static let shared = MediaCardDownloadMarks()

  public enum Mark: Equatable, Sendable {
    case downloading
    case downloaded
  }

  /// `"<title>"` for any file of a title, `"<title>|<season>|<episode>"` for one episode.
  private(set) var downloaded: Set<String> = []
  private(set) var downloading: Set<String> = []
  /// How many episodes of each title are on the device, by title id. A poster whose
  /// series has more episodes to watch than that is not «all downloaded» (Sasha
  /// 2026-12-13: «12 12 12» read «3 серии» under a full glyph with two downloaded).
  private(set) var downloadedEpisodes: [Int: Int] = [:]

  public init() {}

  /// One playable — an episode (season + number) or a film's video (season nil).
  public struct Entry: Hashable, Sendable {
    public let itemID: Int
    public let season: Int?
    public let video: Int?

    public init(itemID: Int, season: Int?, video: Int?) {
      self.itemID = itemID
      self.season = season
      self.video = video
    }
  }

  /// Replaces both sets; a no-op (no redraw) when nothing changed.
  public func update(downloaded: [Entry], downloading: [Entry]) {
    let done = Self.keys(for: downloaded)
    let going = Self.keys(for: downloading)
    if done != self.downloaded { self.downloaded = done }
    if going != self.downloading { self.downloading = going }
    var counts: [Int: Int] = [:]
    for entry in Set(downloaded) where entry.season != nil { counts[entry.itemID, default: 0] += 1 }
    if counts != downloadedEpisodes { downloadedEpisodes = counts }
  }

  /// How much of what a poster promises is on the device: episodes downloaded out of
  /// `unwatched` (the count the card shows), below 1 only when some are missing. Nil for
  /// a film, a series without a count, or nothing downloaded.
  public func downloadedShare(itemID: Int, unwatched: Int?) -> Double? {
    guard let unwatched, unwatched > 0, let count = downloadedEpisodes[itemID], count > 0 else { return nil }
    return min(1, Double(count) / Double(unwatched))
  }

  /// A poster asks for its title (`season` nil); an episode card for its episode.
  /// A title still downloading something shows that, over what has finished.
  public func mark(itemID: Int, season: Int?, video: Int?) -> Mark? {
    let key = season.map { Self.episodeKey(itemID, $0, video) } ?? "\(itemID)"
    if downloading.contains(key) { return .downloading }
    if downloaded.contains(key) { return .downloaded }
    return nil
  }

  /// How far each download on its way has got, by the same keys; only ones past 0.
  /// Kept apart from the sets: only a card whose mark is `.downloading` reads it, so a
  /// progress tick redraws those few rings and no other card.
  private(set) var progress: [String: Double] = [:]

  /// Progress of the downloads on their way. A poster's value is its title's episodes
  /// together.
  public func update(progress entries: [(entry: Entry, progress: Double)]) {
    var values: [String: Double] = [:]
    var titles: [String: (sum: Double, count: Int)] = [:]
    for (entry, value) in entries {
      let title = "\(entry.itemID)"
      titles[title, default: (0, 0)].sum += value
      titles[title, default: (0, 0)].count += 1
      if let season = entry.season, value > 0 {
        values[Self.episodeKey(entry.itemID, season, entry.video)] = value
      }
    }
    for (title, total) in titles where total.sum > 0 {
      values[title] = total.sum / Double(total.count)
    }
    // Whole per-mille steps: finer ticks would not move a 17 pt ring.
    let rounded = values.mapValues { ($0 * 1000).rounded() / 1000 }
    if rounded != progress { progress = rounded }
  }

  /// How far the download a card speaks for has got; nil while nothing has come yet.
  public func progress(itemID: Int, season: Int?, video: Int?) -> Double? {
    let key = season.map { Self.episodeKey(itemID, $0, video) } ?? "\(itemID)"
    return progress[key]
  }

  private static func keys(for entries: [Entry]) -> Set<String> {
    var keys = Set<String>()
    for entry in entries {
      keys.insert("\(entry.itemID)")
      if let season = entry.season { keys.insert(episodeKey(entry.itemID, season, entry.video)) }
    }
    return keys
  }

  private static func episodeKey(_ id: Int, _ season: Int, _ video: Int?) -> String {
    "\(id)|\(season)|\(video.map(String.init) ?? "-")"
  }
}

/// The glyph a card wears for a download: on the device, `arrow.down.circle.fill`, a
/// white disc with the arrow dark in it; on its way, the real progress as a white ring
/// on a dark disc, and nothing at all until bytes arrive (Sasha, 2026-12-07: «здесь
/// прогресс надо а не рисовать сразу будто загружены… если нет прогресса то ничего»).
public struct MediaCardDownloadGlyph: View {
  let mark: MediaCardDownloadMarks.Mark
  let entry: MediaCardDownloadMarks.Entry?
  let share: Double?

  /// - Parameters:
  ///   - entry: what the card speaks for, to read a download's progress by; nil where
  ///     only finished downloads are shown.
  ///   - share: for a finished mark, the part of the poster's episodes on the device
  ///     (`MediaCardDownloadMarks.downloadedShare`); under 1 it is drawn as a still ring
  ///     of that size, not the full glyph.
  public init(_ mark: MediaCardDownloadMarks.Mark, entry: MediaCardDownloadMarks.Entry? = nil,
              share: Double? = nil) {
    self.mark = mark
    self.entry = entry
    self.share = share
  }

  public var body: some View {
    switch mark {
    case .downloaded:
      if let share, share < 1 {
        // Some of the episodes: the arrow inside tells it from a download on its way.
        MediaCardDownloadRing(value: share)
          .overlay {
            Image(systemName: "arrow.down")
              .font(.caption2.weight(.bold))
              .imageScale(.small)
              .foregroundStyle(.white)
          }
          .accessibilityLabel(Text("Downloaded"))
          .accessibilityValue(Text(share.formatted(.percent.precision(.fractionLength(0)))))
      } else {
        Image(systemName: "arrow.down.circle.fill")
          .font(.body)
          .symbolRenderingMode(.palette)
          .foregroundStyle(.black.opacity(0.75), .white)
          .accessibilityLabel(Text("Downloaded"))
      }
    case .downloading:
      if let entry {
        MediaCardDownloadProgressRing(entry: entry)
      }
    }
  }
}

/// A ring of `value` on the glyph's dark disc — the size of the download glyph.
private struct MediaCardDownloadRing: View {
  let value: Double
  @ScaledMetric(relativeTo: .body) private var side: CGFloat = 17

  var body: some View {
    CircularProgressRing(progress: value, lineWidth: 2, color: .white, track: .white.opacity(0.3))
      .padding(2)
      .background(.black.opacity(0.55), in: Circle())
      .frame(width: side, height: side)
      .accessibilityElement()
  }
}

/// The ring alone, so a progress tick redraws it and not the card around it.
private struct MediaCardDownloadProgressRing: View {
  let entry: MediaCardDownloadMarks.Entry

  var body: some View {
    if let value = MediaCardDownloadMarks.shared.progress(itemID: entry.itemID,
                                                          season: entry.season,
                                                          video: entry.video) {
      MediaCardDownloadRing(value: value)
        .accessibilityLabel(Text("Downloading"))
        .accessibilityValue(Text(value.formatted(.percent.precision(.fractionLength(0)))))
    }
  }
}
