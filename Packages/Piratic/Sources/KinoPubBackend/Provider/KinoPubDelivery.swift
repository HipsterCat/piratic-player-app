//
//  KinoPubDelivery.swift
//
//  Which of kino.pub's links to open, and in what order to fall back.
//

import Foundation

/// **The links of one video, in the order the player tries them.** Pure: the app passes in
/// what it knows about the screen, the connection and the viewer's quality cap, so the same
/// rules serve the player, a download and `KinoPubProvider` alike.
public enum KinoPubDelivery {

  /// Prefers **hls4** at the highest available rung. kino.pub's hls4 master is adaptive, but
  /// the CDN still stamps a different URL per `files[]` entry — pick the max-quality one,
  /// never `http` / `hls` / `hls2` first (KP-35).
  ///
  /// - Parameter screenHeight: the display's height in pixels, when the connection is good
  ///   enough to fit the rung to it (an Apple TV 4K reports ~2160); nil takes the top rung.
  public static func bestURL(in files: [FileInfo], fitting screenHeight: Int? = nil) -> String {
    let withHLS4 = files.filter { !$0.url.hls4.isEmpty }

    if let screenHeight, !withHLS4.isEmpty {
      var bestURL = ""
      var closestResolutionDifference = Int.max
      for fileInfo in withHLS4 {
        let resolutionDifference = abs(fileInfo.resolution - screenHeight)
        if fileInfo.resolution <= screenHeight && resolutionDifference < closestResolutionDifference {
          bestURL = fileInfo.url.hls4
          closestResolutionDifference = resolutionDifference
        }
      }
      if !bestURL.isEmpty { return bestURL }
    }

    if let best = withHLS4.max(by: { $0.resolution < $1.resolution }) {
      return best.url.hls4
    }
    if let hls2 = files.filter({ !$0.url.hls2.isEmpty }).max(by: { $0.resolution < $1.resolution }) {
      return hls2.url.hls2
    }
    if let hls = files.filter({ !$0.url.hls.isEmpty }).max(by: { $0.resolution < $1.resolution }) {
      return hls.url.hls
    }
    if let http = files.filter({ !$0.url.http.isEmpty }).max(by: { $0.resolution < $1.resolution }) {
      return http.url.http
    }
    return ""
  }

  /// The same title by every way kino.pub delivers it, in the order the player tries them.
  /// The adaptive master first (`bestURL`), then the matching file's progressive `http`
  /// and the CDN packager's `hls`. The `hls4` / `hls2` masters come from kino.pub's own host
  /// (`api…/manifest/…`, piratic-watch docs/player-app/providers/kinopub/hls.md), which some ISPs block by SNI, while
  /// `http` and `hls` come straight from the CDN (cdntogo.net) — so `hls2` is no backup for
  /// `hls4`, and `http` goes before `hls`: the MP4 holds every dub, `hls` one (the player asks for the
  /// viewer's and lists the rest itself, `SingleVoiceStream`).
  /// Taken from filmax (k4be1/filmax `PlayerScreenModel.streamQualities` and
  /// `StreamLoading.kt`, commits f43c580 / c130e51), scout finding #57.
  ///
  /// The progressive links are one quality each and `preferredMaximumResolution` does not
  /// reach them, so their file is the master's rung held under the viewer's quality cap.
  public static func chain(for files: [FileInfo], fitting screenHeight: Int? = nil,
                           maxHeight: Int? = nil) -> [URL] {
    let primary = bestURL(in: files, fitting: screenHeight)
    guard !primary.isEmpty else { return [] }
    var links = [primary]
    let chosen = files.first { file in
      [file.url.hls4, file.url.hls2, file.url.hls, file.url.http].contains(primary)
    }
    if let rung = progressiveRung(in: files, near: chosen, maxHeight: maxHeight) {
      links += [rung.url.http, rung.url.hls]
    }
    var seen = Set<String>()
    return links
      .filter { !$0.isEmpty && seen.insert($0).inserted }
      .compactMap { URL(string: $0) }
  }

  /// The file whose `http` / `hls` stand in for the master: the chosen rung, or the best one
  /// under the quality cap, or — when nothing is that small — the smallest there is.
  private static func progressiveRung(in files: [FileInfo], near chosen: FileInfo?,
                                      maxHeight: Int?) -> FileInfo? {
    let candidates = files.filter { !$0.url.http.isEmpty || !$0.url.hls.isEmpty }
    guard !candidates.isEmpty else { return nil }
    var target = chosen?.resolution ?? Int.max
    if let maxHeight { target = min(target, maxHeight) }
    return candidates.filter { $0.resolution <= target }.max { $0.resolution < $1.resolution }
      ?? candidates.min { $0.resolution < $1.resolution }
  }

  /// `chain` with the links on `hosts` moved to the end, order otherwise kept: a host that
  /// just failed to start a stream is tried last, not first, on the next title.
  public static func demoting(_ chain: [URL], hosts: Set<String>) -> [URL] {
    guard !hosts.isEmpty else { return chain }
    let isDemoted: (URL) -> Bool = { hosts.contains($0.host ?? "") }
    return chain.filter { !isDemoted($0) } + chain.filter(isDemoted)
  }
}
