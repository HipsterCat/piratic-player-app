#if canImport(AVFoundation)
import AVFoundation
#endif
import Foundation

/// The one list of a title's trailers, for the «Трейлеры и видео» rail and the «Трейлер ›»
/// menu: only the ones that open, and each clip once. Several services carry the same
/// trailer (ivi, START, Kinopoisk HD), and the rail showed none of them while the menu
/// showed them all (Sasha, 2026-12-26).
public enum TitleTrailerStreams {
  /// `trailers` that open, order kept, without the repeats of one before or of `taken`.
  /// A cut without sound stays unasked: it is the background's, and nothing else is like it.
  /// `keeping` stays whatever it answers: it was chosen by hand.
  public static func listed(_ trailers: [HeroTrailerRef], besides taken: [Clip] = [], keeping: URL? = nil,
                            seconds: @escaping @Sendable (URL) async -> Double? = { await TrailerStreamProbe.seconds(of: $0) })
    async -> [HeroTrailerRef] {
    let lengths = await lengths(of: trailers.filter(\.hasSound).map(\.url), seconds: seconds)
    var clips = taken
    return trailers.filter { trailer in
      guard trailer.hasSound else { return true }
      guard let length = lengths[trailer.url] else { return trailer.url == keeping }
      let clip = Clip(source: trailer.source, seconds: length)
      let isRepeat = clips.contains { $0.isSame(as: clip) }
      clips.append(clip)
      return !isRepeat || trailer.url == keeping
    }
  }

  /// A trailer as far as telling two of them apart goes: whose it is and how long it runs.
  public struct Clip: Sendable, Equatable {
    public let source: String
    public let seconds: Double

    public init(source: String, seconds: Double) {
      self.source = source
      self.seconds = seconds
    }

    /// The service's own card, which it may or may not put before the trailer: TVOE's logo,
    /// ivi's «ПРЕМЬЕРА», START's «ЭКСКЛЮЗИВНАЯ ПРЕМЬЕРА» (measured 2026-12-10).
    private var card: Double {
      switch source {
      case "tvoe": 5
      case "ivi", "start": 3
      default: 0
      }
    }

    /// The same length, with or without the services' cards. Of one service, the same to the
    /// frame: START gave «Живая книга» one clip as its trailer and as its promo, both
    /// 143.042 s (2026-12-26).
    public func isSame(as other: Clip) -> Bool {
      guard source != other.source else { return abs(seconds - other.seconds) < 0.04 }
      return [0, card].contains { mine in
        [0, other.card].contains { theirs in abs((seconds - mine) - (other.seconds - theirs)) <= 1 }
      }
    }
  }

  /// How many are opened at once: each is a playlist or the head of a file.
  static let concurrency = 6

  private static func lengths(of urls: [URL],
                              seconds: @escaping @Sendable (URL) async -> Double?) async -> [URL: Double] {
    await withTaskGroup(of: (URL, Double?).self) { group in
      var waiting = urls[...]
      for url in waiting.prefix(concurrency) { group.addTask { (url, await seconds(url)) } }
      waiting = waiting.dropFirst(concurrency)
      var result: [URL: Double] = [:]
      while let (url, length) = await group.next() {
        result[url] = length
        if let next = waiting.popFirst() { group.addTask { (next, await seconds(next)) } }
      }
      return result
    }
  }
}

/// Whether a trailer opens on this device, and how long it runs. An answer is kept for the
/// session; no answer is not, a server that is down now may be back on the next page.
public enum TrailerStreamProbe {
  private actor Memory {
    var known: [URL: Double] = [:]
    var running: [URL: Task<Double?, Never>] = [:]

    func seconds(_ url: URL) async -> Double? {
      if let value = known[url] { return value }
      if let task = running[url] { return await task.value }
      let task = Task { await TrailerStreamProbe.open(url) }
      running[url] = task
      let value = await task.value
      running[url] = nil
      if let value { known[url] = value }
      return value
    }
  }

  private static let memory = Memory()
  /// A server slower than this to give the head of a file is not one to press Play on.
  /// Film.ru's took 6–12 s from Dubai (2026-12-26), and then played.
  static let limit: Duration = .seconds(15)

  /// `patience`: how long to wait here for the answer; the question itself goes on, and the
  /// next ask joins it.
  public static func seconds(of url: URL, patience: Duration? = nil) async -> Double? {
    guard let patience else { return await memory.seconds(url) }
    // Not a task group: it would wait for the answer it no longer wants.
    let (answers, answer) = AsyncStream.makeStream(of: Double?.self)
    let asking = Task { answer.yield(await memory.seconds(url)) }
    let timer = Task {
      try? await Task.sleep(for: patience)
      answer.yield(nil)
    }
    defer {
      asking.cancel()
      timer.cancel()
    }
    for await value in answers { return value }
    return nil
  }

  private static func open(_ url: URL) async -> Double? {
    await withTaskGroup(of: Double?.self) { group in
      group.addTask {
        #if canImport(AVFoundation)
        let asset = AVURLAsset(url: url)
        guard let (isPlayable, duration) = try? await asset.load(.isPlayable, .duration),
              isPlayable, duration.isNumeric, duration.seconds > 0 else { return nil }
        return duration.seconds
        #else
        return nil
        #endif
      }
      group.addTask {
        try? await Task.sleep(for: limit)
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }
}
