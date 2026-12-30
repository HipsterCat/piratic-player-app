import Foundation

/// Which YouTube videos still exist. The worker says so where it has YouTube's key
/// (`YouTubeVideoFactsStore`); otherwise, judged by their still: a removed video or a closed
/// channel leaves TMDB's entry behind, and its `hqdefault` answers 404 — the grey tile on
/// the title page (Sasha, 2026-11-04: drop those). One HEAD per video, in parallel,
/// remembered for the session.
public enum YouTubeThumbnailProbe {
  /// Verdicts for the session, and the checks still running: the page asks again when the
  /// rest of its metadata lands, and that second ask joins the first instead of sending
  /// every HEAD twice.
  private actor Memory {
    var known: [String: Bool] = [:]
    var running: [String: Task<Bool?, Never>] = [:]

    func verdict(_ key: String, check: @escaping @Sendable () async -> Bool?) async -> Bool {
      if let value = known[key] { return value }
      if let task = running[key] { return await task.value ?? false }
      let task = Task { await check() }
      running[key] = task
      let value = await task.value
      running[key] = nil
      // nil: offline or cancelled, not a verdict on the video, so not remembered.
      if let value { known[key] = value }
      return value ?? false
    }
  }

  private static let memory = Memory()

  /// How many HEADs run at once: a title can list 80+ videos (Sasha, 2026-12-05, «не нужно
  /// всё сразу»), and the rail shows a handful.
  static let concurrency = 6

  /// `videos` without the ones that are gone, order kept, each with what YouTube says about
  /// it filled in (`TrailerRef.filled`). The worker answers for all of them in one request
  /// (`YouTubeVideoFactsStore`), `all` — the title's other videos — taken along; a video it
  /// has no word on is judged by its still as before: anything but a 200 counts as gone, a
  /// card with no picture is what is being removed.
  public static func available(_ videos: [TrailerRef],
                               among all: [TrailerRef] = [],
                               facts: YouTubeVideoFactsStore = .shared,
                               patience: TimeInterval? = YouTubeVideoFactsStore.patience,
                               session: URLSession = .shared) async -> [TrailerRef] {
    let keys = videos.filter(\.isYouTube).map(\.key)
    let told = keys.isEmpty ? [:] : await facts.verdicts(for: keys,
                                                         alongside: all.filter(\.isYouTube).map(\.key),
                                                         patience: patience)
    let stills = await stillsThere(videos.filter { told[$0.key] == nil }, session: session)
    return videos.compactMap { video -> TrailerRef? in
      switch told[video.key] {
      case .video(let said): return video.filled(from: said)
      case .gone: return nil
      case nil: return stills[video.key] == true ? video : nil
      }
    }
  }

  /// The worker's word that came too late for `available`: `videos` are cards already up,
  /// and this waits for the request `available` left running. The same list where there is
  /// nothing new; otherwise the gone ones dropped and the rest filled in, order kept.
  public static func lateWord(on videos: [TrailerRef],
                              facts: YouTubeVideoFactsStore = .shared) async -> [TrailerRef] {
    let keys = videos.filter { $0.isYouTube && $0.seconds == nil }.map(\.key)
    guard !keys.isEmpty else { return videos }
    return applying(await facts.verdicts(for: keys), to: videos)
  }

  /// `videos` with `verdicts` applied: a gone video dropped, a known one filled in.
  public static func applying(_ verdicts: [String: YouTubeVideoFactsStore.Verdict],
                              to videos: [TrailerRef]) -> [TrailerRef] {
    videos.compactMap { video -> TrailerRef? in
      guard video.isYouTube else { return video }
      switch verdicts[video.key] {
      case .video(let said): return video.filled(from: said)
      case .gone: return nil
      case nil: return video
      }
    }
  }

  /// Whose still loads, by key.
  private static func stillsThere(_ videos: [TrailerRef], session: URLSession) async -> [String: Bool] {
    await withTaskGroup(of: (String, Bool).self) { group in
      var result: [String: Bool] = [:]
      var waiting = videos[...]
      while true {
        // Keep `concurrency` checks running until every video has been started.
        while result.count + concurrency > videos.count - waiting.count, let video = waiting.popFirst() {
          group.addTask {
            let ok = await memory.verdict(video.key) {
              guard let url = video.thumbnailURL else { return false }
              var request = URLRequest(url: url, timeoutInterval: 10)
              request.httpMethod = "HEAD"
              guard let (_, response) = try? await session.data(for: request) else { return nil }
              return (response as? HTTPURLResponse)?.statusCode == 200
            }
            return (video.key, ok)
          }
        }
        guard let (key, ok) = await group.next() else { break }
        result[key] = ok
      }
      return result
    }
  }
}
