import CoreModels
import Foundation
import PiraticMedia
#if canImport(AVFoundation)
import AVFoundation
#endif

/// What one Lampac source has for a film or an episode, without a stream asked for.
public struct LampacSourceFacts: Equatable, Sendable {
  public enum State: Equatable, Sendable { case checking, found, missing, noAnswer }
  public var state: State
  public var voices = 0
  /// The dubs' own names («LostFilm», «ColdFilm»), in the source's order.
  public var voiceNames: [String] = []
  /// The dub it plays unless another was picked, by the source's label.
  public var openingVoice: String?
  public var subtitles = false
  /// The files behind `subtitles`, for another source's video.
  public var subtitleFiles: [PlaybackRequest.Subtitle] = []
  public var quality: String?
  /// The source's seasons (numbers), and how many episodes the asked season has.
  public var seasons: [Int] = []
  public var episodes = 0

  public init(state: State) { self.state = state }

  public static let checking = LampacSourceFacts(state: .checking)
  public static let missing = LampacSourceFacts(state: .missing)
  public static let noAnswer = LampacSourceFacts(state: .noAnswer)
}

/// The names and the year a source's list is matched by, and which part is looked for.
public struct LampacTarget: Hashable, Sendable {
  public var titles: [String]
  /// 0 when unknown.
  public var year: Int
  public var season: Int?
  /// TMDB numbering. Nil for a film.
  public var episode: Int?
  /// The film's length, which tells it from a namesake. Nil when unknown.
  public var minutes: Int?
  /// False: not out yet, or shown only at festivals. Then a source must prove that it has this
  /// very title: what it finds by name is another one.
  public var isReleased: Bool

  public init(titles: [String], year: Int, season: Int? = nil, episode: Int? = nil,
              minutes: Int? = nil, isReleased: Bool = true) {
    self.titles = titles
    self.year = year
    self.season = season
    self.episode = episode
    self.minutes = minutes
    self.isReleased = isReleased
  }

  func has(_ file: LampacFile) -> Bool {
    guard let episode else { return true }
    return file.episode == episode && (file.season == nil || season == nil || file.season == season)
  }
}

/// **One source behind the viewer's Lampac server** (Rezka, Kodik, Collaps…): which of them
/// have a title is `LampacClient.liveBalancers`, each is then asked on its own. Lampac's own
/// check says only that a source found the title; the rest is on the source's pages.
public struct LampacProvider: PlaybackProvider {
  public enum Failure: Error, Equatable {
    case noAnswer
    case notFound
  }

  /// What a stream's key names: where the walk goes on, and what it looks for there.
  struct Pick: Codable, Hashable {
    let page: URL
    var season: Int?
    var episode: Int?
    var voice: String?
  }

  struct Service: Sendable {
    let page: @Sendable (_ url: URL) async throws -> LampacPage
    let resolve: @Sendable (_ file: LampacFile) async throws -> LampacFile?
    /// A stream's length in seconds, nil when it can't be told.
    var length: @Sendable (_ request: PlaybackRequest) async -> TimeInterval? = { await LampacProvider.length(of: $0) }
  }

  /// How the source came to a page.
  private enum Proof {
    /// By the title's ids alone, or the page a person saved.
    case ids
    /// By the source's own search, with the ids and names it was given.
    case source
    /// Picked from its list by name; `sameYear` false when its year is the next one or unknown.
    case name(sameYear: Bool)
    /// By the name alone, the year unknown: the source could not show its list.
    case nameAlone
  }

  public let balancer: LampacBalancer
  public var id: ProviderID { ProviderID("lampac:\(balancer.id)") }
  public var displayName: String { balancer.name }

  private let server: LampacServer
  private let voice: String?
  private let service: Service

  /// - Parameter voice: the remembered one, by the sources' label.
  public init(_ balancer: LampacBalancer, server: LampacServer, voice: String? = nil) {
    self.init(balancer, server: server, voice: voice, service: Service(
      page: { try await LampacClient.page($0, server: server) },
      resolve: { try await LampacClient.resolve($0, server: server) }))
  }

  init(_ balancer: LampacBalancer, server: LampacServer, voice: String?, service: Service) {
    self.balancer = balancer
    self.server = server
    self.voice = voice
    self.service = service
  }

  // MARK: What it has

  private enum Walk {
    case noAnswer
    case missing(seasons: [Int])
    case found(page: URL, voices: [LampacLink], files: [LampacFile], seasons: [Int])
  }

  /// Where to begin, the surest first. Empty when nothing the source says would be a proof.
  private func starts(for target: LampacTarget) -> [(url: URL, proof: Proof)] {
    if balancer.hasOwnPage { return [(balancer.url, .ids)] }
    let byIDs = balancer.urlByIDs.map { (url: $0, proof: Proof.ids) }
    guard target.isReleased else { return balancer.answersAnyID ? [] : [byIDs].compactMap { $0 } }
    guard balancer.opensAnyNamesake else { return [(balancer.url, .source)] }
    // VeoVeo's list fails in Lampac of December 2026 (500: `Spider` counts what it has not made
    // yet), so what it opens by the name comes last, and only by its length.
    return [byIDs, (url: balancer.urlOfNamesakes, proof: .source), (url: balancer.url, proof: .nameAlone)].compactMap { $0 }
  }

  /// The entry of a source's list that is the title. Asked by ids alone, a list is no answer.
  private func pick(_ matches: [LampacLink], for target: LampacTarget, _ proof: Proof) -> (link: LampacLink, proof: Proof)? {
    if !target.isReleased, !balancer.hasOwnPage { return nil }
    guard let match = LampacTitleMatch.pick(matches, titles: target.titles, year: target.year) else { return nil }
    return (match, .name(sameYear: target.year > 0 && match.number == target.year))
  }

  private func walk(to target: LampacTarget) async -> Walk {
    var last = Walk.missing(seasons: [])
    for start in starts(for: target) {
      // The list answered without the title: its name alone tells no more.
      if case .nameAlone = start.proof, case .missing = last { break }
      last = await walk(to: target, from: start.url, start.proof)
      if case .found = last { return last }
      if case .missing(let seasons) = last, !seasons.isEmpty { return last }
    }
    return last
  }

  /// Walks the source's pages to the film's or the season's files.
  private func walk(to target: LampacTarget, from start: URL, _ startProof: Proof) async -> Walk {
    var url = start
    var proof = startProof
    var numbers: [Int] = []
    for _ in 0..<4 {
      guard let page = try? await service.page(url) else { return .noAnswer }
      switch page {
      case .empty:
        return .missing(seasons: [])
      case .similar(let matches):
        guard let match = pick(matches, for: target, proof) else { return .missing(seasons: []) }
        (url, proof) = (match.link.url, match.proof)
      case .seasons(_, let seasons):
        numbers = seasons.compactMap(\.number).sorted()
        guard let season = target.season, let next = seasons.first(where: { $0.number == season })
        else { return .missing(seasons: numbers) }
        url = next.url
      case .movie(let voices, let files), .episodes(let voices, let files):
        guard let isIt = await isTheFilm(files, target, proof) else { return .noAnswer }
        guard isIt else { return .missing(seasons: []) }
        return .found(page: url, voices: voices, files: files, seasons: numbers)
      }
    }
    return .missing(seasons: [])
  }

  // MARK: Whether it is this film

  /// Without opening a released film's `call` files: that costs the server a browser each, and
  /// `open` measures what it got. Nil when it needs the length and that could not be read.
  private func isTheFilm(_ files: [LampacFile], _ target: LampacTarget, _ proof: Proof) async -> Bool? {
    guard Self.needsLength(target, proof) else { return true }
    guard let file = files.first(where: { $0.method == .play }) ?? (target.isReleased ? nil : files.first)
    else { return target.isReleased }
    guard let request = await playback(of: file) else { return target.isReleased }
    return await hasItsLength(request, target, proof)
  }

  private static func needsLength(_ target: LampacTarget, _ proof: Proof) -> Bool {
    guard target.season == nil, target.episode == nil else { return false }
    if !target.isReleased { return true }
    return switch proof {
    case .ids, .source: false
    case .name: (target.minutes ?? 0) > 0
    case .nameAlone: true
    }
  }

  private func hasItsLength(_ request: PlaybackRequest, _ target: LampacTarget, _ proof: Proof) async -> Bool? {
    guard let seconds = await service.length(request) else {
      if case .nameAlone = proof { return nil }
      return target.isReleased ? true : nil
    }
    return Self.isLength(seconds / 60, of: target, proof)
  }

  /// A director's cut may be a third longer; a namesake of the next year is told by less, and
  /// one of any year by two minutes (The Surgeon of 2022 is 89, the one of 2027 is 92). A film not
  /// out yet often has only its trailer under its ids.
  private static func isLength(_ minutes: Double, of target: LampacTarget, _ proof: Proof) -> Bool {
    if case .nameAlone = proof { return target.minutes.map { abs(minutes - Double($0)) <= 2 } ?? false }
    guard let known = target.minutes, known > 0 else { return minutes >= 40 }
    let share = if case .name(sameYear: false) = proof { 0.1 } else { 0.35 }
    return abs(minutes - Double(known)) <= max(5, Double(known) * share)
  }

  private static func length(of request: PlaybackRequest) async -> TimeInterval? {
#if canImport(AVFoundation)
    let (answers, answer) = AsyncStream.makeStream(of: TimeInterval?.self)
    let asking = Task {
      if let seconds = await headLength(of: request) {
        answer.yield(seconds)
        return
      }
      let options = request.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": request.headers]
      let duration = try? await AVURLAsset(url: request.url, options: options).load(.duration)
      answer.yield(duration.flatMap { $0.isNumeric && $0.seconds > 0 ? $0.seconds : nil })
    }
    // A connection that hangs is not worth the whole wait: one of eight did (2027-01-02).
    let again = Task {
      try await Task.sleep(for: .seconds(4))
      if let seconds = await headLength(of: request) { answer.yield(seconds) }
    }
    let timer = Task {
      try? await Task.sleep(for: .seconds(12))
      answer.yield(nil)
    }
    defer {
      asking.cancel()
      again.cancel()
      timer.cancel()
    }
    for await seconds in answers { return seconds }
#endif
    return nil
  }

#if canImport(AVFoundation)
  /// From the file's first two kilobytes: AVFoundation reads the whole index for it, 23 MB of
  /// one film (Canary Black, 2027-01-02). Nil for a playlist and a file with its index at the end.
  private static func headLength(of request: PlaybackRequest) async -> TimeInterval? {
    guard !["m3u8", "mpd"].contains(request.url.pathExtension.lowercased()) else { return nil }
    var ask = URLRequest(url: request.url, timeoutInterval: 10)
    for (name, value) in request.headers { ask.setValue(value, forHTTPHeaderField: name) }
    ask.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
    // By bytes: a server that ignores the range would send the whole film.
    guard let (bytes, response) = try? await URLSession.shared.bytes(for: ask) else { return nil }
    defer { bytes.task.cancel() }
    guard (response as? HTTPURLResponse)?.statusCode == 206 else { return nil }
    var head = Data()
    do {
      for try await byte in bytes.prefix(2048) { head.append(byte) }
    } catch { return nil }
    return movieLength(inHead: head)
  }
#endif

  /// The length an MP4's movie header (`mvhd`) states.
  static func movieLength(inHead head: Data) -> TimeInterval? {
    guard let name = head.range(of: Data("mvhd".utf8)) else { return nil }
    let box = [UInt8](head[name.upperBound...])
    func number(_ offset: Int, _ size: Int) -> UInt64? {
      guard box.count >= offset + size else { return nil }
      return box[offset..<offset + size].reduce(0) { $0 << 8 | UInt64($1) }
    }
    // Version and flags, then two dates, the scale and the length; version 1 has 64-bit ones.
    let isLong = box.first == 1
    guard let scale = number(isLong ? 20 : 12, 4), let length = number(isLong ? 24 : 16, isLong ? 8 : 4),
          scale > 0, length > 0, length != (isLong ? UInt64.max : UInt64(UInt32.max)) else { return nil }
    return Double(length) / Double(scale)
  }

  public func facts(for target: LampacTarget) async -> LampacSourceFacts {
    let voices: [LampacLink], files: [LampacFile], seasons: [Int]
    switch await walk(to: target) {
    case .noAnswer: return .noAnswer
    case .missing(let numbers):
      var missing = LampacSourceFacts.missing
      missing.seasons = numbers
      return missing
    case .found(_, let found, let all, let numbers): (voices, files, seasons) = (found, all, numbers)
    }
    let pool = files.filter(target.has)
    guard !pool.isEmpty else { return .missing }
    let isFilm = target.episode == nil
    // A film's page lists one row per voice; an episode's page switches voices by `voice`.
    let rows = pool.compactMap { Self.rowVoice($0, isFilm: isFilm) }
    var seen = Set<String>()
    var facts = LampacSourceFacts(state: .found)
    facts.voices = max(voices.count, Set(rows).count)
    facts.voiceNames = (voices.isEmpty ? rows : voices.map(\.name))
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    facts.openingVoice = Self.voice(of: pool.first, active: voices.first(where: \.active)?.name, isFilm: isFilm)
    facts.subtitles = pool.contains { !$0.subtitles.isEmpty }
    facts.subtitleFiles = Self.subtitles(pool.flatMap(\.subtitles))
    // Only the episode's own files: Lampac's check measures the source's best file,
    // not this episode (Filmix «- 2160p», this episode 480p).
    facts.quality = pool.lazy.compactMap(Self.qualityLabel).first.map { $0 == "2160p" ? "4K" : $0 }
    facts.seasons = seasons
    facts.episodes = Set(files.compactMap(\.episode)).count
    return facts
  }

  /// The film by its own name among what a search module (Rutube, VK Видео) found.
  public func namedFilm(for target: LampacTarget) async -> LampacFile? {
    guard case .movie(_, let files) = try? await service.page(balancer.url) else { return nil }
    // `translate` is the video's own name; `title` is ours with it in brackets.
    return files.first { file in
      file.label.map { LampacTitleMatch.matches($0, titles: target.titles, year: target.year) } ?? false
    }
  }

  public func offers(for title: TitleQuery, target: PlayTarget) async throws -> [Offer] {
    guard let part = Self.part(of: title, target) else { return [] }
    let facts = await facts(for: part)
    let offer = Offer(provider: id, key: balancer.id, access: [.inApp],
                      qualities: Set([facts.quality.flatMap(Self.quality)].compactMap { $0 }))
    switch facts.state {
    case .found: return [offer]
    case .noAnswer: throw Failure.noAnswer
    case .missing, .checking: return title.kind != .movie && target == .title && !facts.seasons.isEmpty ? [offer] : []
    }
  }

  /// A voice on another page of the source is listed without its quality: only its page says it.
  public func streams(for title: TitleQuery, target: PlayTarget) async throws -> [PlaybackStream] {
    guard var part = Self.part(of: title, target) else { return [] }
    var walk = await walk(to: part)
    let wantsFirst = title.kind != .movie && target == .title
    if wantsFirst, case .missing(let seasons) = walk, let first = seasons.first(where: { $0 > 0 }) ?? seasons.first {
      part.season = first
      walk = await self.walk(to: part)
    }
    switch walk {
    case .noAnswer: throw Failure.noAnswer
    case .missing: return []
    case .found(let page, let voices, let files, _):
      if wantsFirst {
        guard let first = files.filter({ $0.episode != nil })
          .min(by: { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }) else { return [] }
        part.season = part.season ?? first.season ?? 1
        part.episode = first.episode
      }
      return streams(voices: voices, files: files.filter(part.has), page: page, part: part)
    }
  }

  private func streams(voices: [LampacLink], files: [LampacFile], page: URL, part: LampacTarget) -> [PlaybackStream] {
    guard !files.isEmpty else { return [] }
    let active = voices.first(where: \.active)?.name
    var seen = Set<String?>()
    var found: [PlaybackStream] = []
    for file in files {
      let voice = Self.voice(of: file, active: active, isFilm: part.episode == nil)
      guard seen.insert(voice).inserted else { continue }
      found.append(stream(Pick(page: page, season: part.season, episode: part.episode, voice: voice),
                          quality: Self.qualityLabel(file), subtitles: Self.subtitles(file.subtitles)))
    }
    for other in voices where !other.active && seen.insert(other.name).inserted {
      found.append(stream(Pick(page: other.url, season: part.season, episode: part.episode, voice: other.name)))
    }
    return found
  }

  // MARK: Playing it

  public func playback(of stream: PlaybackStream) async throws -> PlaybackRequest {
    guard stream.provider == id, let pick = try? JSONDecoder().decode(Pick.self, from: Data(stream.key.utf8))
    else { throw Failure.notFound }
    let part = LampacTarget(titles: [], year: 0, season: pick.season, episode: pick.episode)
    return try await open(part, from: pick.page, .source, voice: pick.voice, onlyThatVoice: true)
  }

  /// Walks to a stream: the closest match when the source isn't sure, the season, the
  /// remembered voice when offered, then the film's or the episode's file. `lines`: the
  /// picture wanted, for a download.
  public func playback(of target: LampacTarget, lines: Int? = nil) async throws -> PlaybackRequest {
    var failure = Failure.notFound
    for start in starts(for: target) {
      if case .nameAlone = start.proof, failure == .notFound { break }
      do {
        return try await open(target, from: start.url, start.proof, voice: voice, lines: lines)
      } catch let error as Failure { failure = error }
    }
    throw failure
  }

  private func open(_ target: LampacTarget, from start: URL, _ startProof: Proof, voice wanted: String?,
                    onlyThatVoice: Bool = false, lines: Int? = nil) async throws -> PlaybackRequest {
    var url = start
    var proof = startProof
    var switchedVoice = false
    for _ in 0..<5 {
      guard !Task.isCancelled, let page = try? await service.page(url) else { throw Failure.noAnswer }
      switch page {
      case .empty:
        throw Failure.notFound
      case .similar(let matches):
        guard let match = pick(matches, for: target, proof) else { throw Failure.notFound }
        (url, proof) = (match.link.url, match.proof)
      case .seasons(_, let seasons):
        guard let season = target.season, let next = seasons.first(where: { $0.number == season })
        else { throw Failure.notFound }
        url = next.url
      case .movie(let voices, let files), .episodes(let voices, let files):
        if !switchedVoice, let wanted, let other = voices.first(where: { !$0.active && $0.name == wanted }) {
          switchedVoice = true
          url = other.url
          continue
        }
        let active = voices.first(where: \.active)?.name
        let isFilm = target.episode == nil
        // The page may have lost a listed voice since; another one is no answer to it.
        let pool = files.filter {
          target.has($0) && (!onlyThatVoice || Self.voice(of: $0, active: active, isFilm: isFilm) == wanted)
        }
        // A voice row on a film's page names its voice in `label`.
        let isWanted = { (file: LampacFile) in wanted != nil && (file.label == wanted || file.voiceName == wanted) }
        var dash: PlaybackRequest?
        for file in (pool.filter(isWanted) + pool.filter { !isWanted($0) }).prefix(3) {
          guard !Task.isCancelled else { throw Failure.noAnswer }
          let voice = Self.voice(of: file, active: active, isFilm: isFilm)
          let stream = stream(Pick(page: url, season: target.season, episode: target.episode, voice: voice),
                              quality: Self.qualityLabel(file))
          guard let request = await playback(of: file, as: stream, lines: lines) else { continue }
          if Self.needsLength(target, proof), await hasItsLength(request, target, proof) != true { continue }
          if request.url.pathExtension.lowercased() != "mpd" { return request }
          dash = dash ?? request
        }
        guard let dash else { throw Failure.notFound }
        return dash
      }
    }
    throw Failure.notFound
  }

  /// A file found before (`namedFilm`).
  public func playback(of file: LampacFile) async -> PlaybackRequest? {
    await playback(of: file, as: stream(Pick(page: balancer.url, voice: file.label), quality: Self.qualityLabel(file)))
  }

  private func playback(of file: LampacFile, as stream: PlaybackStream, lines: Int? = nil) async -> PlaybackRequest? {
    var options: [URL] = []
    var subtitles = file.subtitles
    var headers = file.headers
    switch file.method {
    case .link:
      return nil
    case .play:
      options = Self.ordered(file.qualities, wanted: lines) + [file.url]
    case .call:
      if let resolved = try? await service.resolve(file), resolved.method == .play {
        options = Self.ordered(resolved.qualities, wanted: lines) + [resolved.url]
        subtitles = resolved.subtitles
        headers = resolved.headers
      }
      if let stream = file.stream { options.append(stream) }
    }
    return Self.preferred(options).map {
      PlaybackRequest(stream: stream, url: server.playable($0), headers: headers, subtitles: Self.subtitles(subtitles))
    }
  }

  private func stream(_ pick: Pick, quality: String? = nil,
                      subtitles: [PlaybackRequest.Subtitle] = []) -> PlaybackStream {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let key = (try? encoder.encode(pick)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    let target: PlayTarget = pick.episode.map { .episode(season: pick.season ?? 1, number: $0) } ?? .title
    return PlaybackStream(provider: id, key: key, target: target, quality: quality.flatMap(Self.quality),
                          voice: pick.voice.map { .init(id: $0, name: $0) }, subtitles: subtitles)
  }

  // MARK: Rules

  private static func part(of title: TitleQuery, _ target: PlayTarget) -> LampacTarget? {
    var part = LampacTarget(titles: title.names, year: title.year ?? 0)
    switch target {
    case .title: break
    case .version: return nil
    case .episode(let season, let number):
      guard title.kind != .movie else { return nil }
      part.season = season
      part.episode = number
    }
    return part
  }

  private static func rowVoice(_ file: LampacFile, isFilm: Bool) -> String? {
    isFilm ? (file.label ?? file.voiceName) : file.voiceName
  }

  /// The voice a file is in: a film's row says it, an episode's page is in one voice.
  private static func voice(of file: LampacFile?, active: String?, isFilm: Bool) -> String? {
    isFilm ? (file?.label ?? active) : (active ?? file?.voiceName)
  }

  private static func qualityLabel(_ file: LampacFile) -> String? {
    file.maxQuality ?? file.qualities.first?.label
  }

  /// «2160p», «4K HDR», «1080p Ultra».
  static func quality(_ label: String) -> Offer.Quality? {
    switch lines(label) ?? 0 {
    case 2160...: return .uhd
    case 1080...: return .fullHD
    case 720...: return .hd
    case 144...: return .sd
    default: return nil
    }
  }

  private static func lines(_ label: String) -> Int? {
    label.lowercased().contains("4k") ? 2160 : LampacClient.firstNumber(in: label).flatMap { $0 >= 144 ? $0 : nil }
  }

  /// The source's own order, the best first. With `lines`: the best not above them, then the
  /// larger ones from the smallest; a label that says no lines («auto») goes last.
  static func ordered(_ qualities: [(label: String, url: URL)], wanted lines: Int?) -> [URL] {
    guard let lines else { return qualities.map(\.url) }
    let sized = qualities.compactMap { quality in Self.lines(quality.label).map { (lines: $0, url: quality.url) } }
    return sized.filter { $0.lines <= lines }.sorted { $0.lines > $1.lines }.map(\.url)
      + sized.filter { $0.lines > lines }.sorted { $0.lines < $1.lines }.map(\.url)
      + qualities.filter { Self.lines($0.label) == nil }.map(\.url)
  }

  /// A higher quality may be DASH-only. Prefer a native rendition, keeping the manifest for an
  /// explicit external handoff if no alternative exists.
  static func preferred(_ options: [URL]) -> URL? {
    let streams = options.filter { ["http", "https"].contains($0.scheme?.lowercased() ?? "") && $0.host != nil }
    return streams.first { $0.pathExtension.lowercased() != "mpd" } ?? streams.first
  }

  /// Signs-only files are left out: nothing in the shape says so, and one would pass for the
  /// whole dialogue. Captions for the hard of hearing go last for the same reason: a plain
  /// file of the language is met first.
  static func subtitles(_ files: [LampacSubtitle]) -> [PlaybackRequest.Subtitle] {
    var seen = Set<URL>()
    return (files.filter { !$0.isCaptions } + files.filter(\.isCaptions)).compactMap { file in
      guard !file.isForced, let language = file.language, seen.insert(file.url).inserted else { return nil }
      return .init(url: file.url, language: language, label: file.label)
    }
  }
}
