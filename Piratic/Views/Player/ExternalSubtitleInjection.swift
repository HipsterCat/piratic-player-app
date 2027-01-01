//
//  ExternalSubtitleInjection.swift
//  Piratic
//
//  Subtitles from OpenSubtitles, SubDL and SubSource, offered in the system player's own
//  Subtitles menu when kino.pub's stream has none in a language the viewer reads
//  (Sasha, 2026-12-01: «чтобы подгружались оттуда когда у кинопаба их нет а нужны»).
//
//  How: the master playlist already goes through `HLSMasterResourceLoader`. When a
//  service is connected, the loader adds a search option to the native Subtitles menu
//  for each supported language. AVPlayer asks for the option's WebVTT only when it
//  is selected. That request triggers discovery and any counted download.
//  The playlist is answered from memory; the segment is a redirect to `LoopbackFile`,
//  because AVPlayer refuses a media segment handed to it as data.
//

import AVFoundation
import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMetadata
import Synchronization
import UniformTypeIdentifiers

/// What the services are asked about, in the official numbering.
struct ExternalSubtitleTarget: Sendable, Hashable {
  let imdb: String
  let season: Int?
  let episode: Int?
}

// MARK: - Credentials

/// The viewer's keys as Settings › Integrations keeps them: checked and switched on.
struct KeychainSubtitleCredentials: ExternalSubtitleCredentialsProviding {
  func apiKey(for provider: ExternalSubtitleProviderID) -> String? {
    ExternalSubtitlesAccess.keyProvider(provider).activeKey()
  }

  func openSubtitlesLogin() -> (username: String, password: String)? {
    IntegrationKeyProvider.openSubtitles.storedLogin()
  }
}

/// A key being checked in Settings, before it counts as connected.
struct DraftSubtitleCredentials: ExternalSubtitleCredentialsProviding {
  let provider: ExternalSubtitleProviderID
  let key: String
  let username: String?
  let password: String?

  func apiKey(for provider: ExternalSubtitleProviderID) -> String? {
    provider == self.provider ? key : nil
  }

  func openSubtitlesLogin() -> (username: String, password: String)? {
    guard provider == .openSubtitles, let username, !username.isEmpty, let password, !password.isEmpty else {
      return nil
    }
    return (username, password)
  }
}

enum ExternalSubtitlesAccess {
  static func keyProvider(_ provider: ExternalSubtitleProviderID) -> IntegrationKeyProvider {
    switch provider {
    case .openSubtitles: .openSubtitles
    case .subDL: .subDL
    case .subSource: .subSource
    }
  }

  /// The services with a checked key that is switched on.
  static var enabled: Set<ExternalSubtitleProviderID> {
    Set(ExternalSubtitleProviderID.allCases.filter { keyProvider($0).activeKey() != nil })
  }

  static var isConfigured: Bool { !enabled.isEmpty }

  static let sources = ExternalSubtitleSources(credentials: KeychainSubtitleCredentials())

  /// How many of the viewer's subtitle languages are looked for outside kino.pub: the
  /// first two, so a long list does not fan out into searches nobody will use.
  static let languageCount = 2
}

/// What was found and fetched this session: a title opened again (the next episode's
/// back button, a retry) asks nobody twice. Only finds are kept: a miss may be a network
/// error or a cancelled search, and is asked again next time.
private actor ExternalSubtitleCache {
  static let shared = ExternalSubtitleCache()

  private var found: [ExternalSubtitleQuery: ExternalSubtitleCandidate] = [:]
  private var texts: [String: String] = [:]

  /// The kept find, unless its service has been switched off since.
  func candidate(for query: ExternalSubtitleQuery,
                 enabled: Set<ExternalSubtitleProviderID>) -> ExternalSubtitleCandidate? {
    found[query].flatMap { enabled.contains($0.provider) ? $0 : nil }
  }

  func store(_ candidate: ExternalSubtitleCandidate, for query: ExternalSubtitleQuery) {
    if found.count > 200 { found.removeAll() }
    found[query] = candidate
  }

  func text(for candidate: ExternalSubtitleCandidate, query: ExternalSubtitleQuery) -> String? {
    texts[Self.key(candidate, query)]
  }

  func store(text: String, for candidate: ExternalSubtitleCandidate, query: ExternalSubtitleQuery) {
    if texts.count > 20 { texts.removeAll() }
    texts[Self.key(candidate, query)] = text
  }

  /// A season pack is one handle for every episode; the file picked from it is not.
  private static func key(_ candidate: ExternalSubtitleCandidate, _ query: ExternalSubtitleQuery) -> String {
    "\(candidate.provider.rawValue):\(candidate.handle):\(query.season ?? 0):\(query.episode ?? 0)"
  }
}

// MARK: - Injection

final class ExternalSubtitleInjection: Sendable {

  static let host = "external-subtitles.piratic.invalid"
  /// How long choosing waits for the stream's length, and a shown track for its timing.
  private static let probeDeadline: Double = 1.5
  private static let timingDeadline: Double = 8

  /// One language's subtitles and where they come from.
  struct Offer: Sendable {
    let language: String
    let origin: Origin

    enum Origin: Sendable {
      /// OpenSubtitles, SubDL, SubSource: found by search, a counted download.
      case service(ExternalSubtitleQuery, ExternalSubtitleCandidate)
      /// Another connected playback source's own file (`SubtitlePool`).
      case source(PooledSubtitle)
    }

    var sourceName: String {
      switch origin {
      case let .service(_, candidate): candidate.provider.displayName
      case let .source(pooled): pooled.sourceName
      }
    }

    /// The text and how far its lines are moved, seconds.
    func load() async throws -> (text: String, shift: Double) {
      switch origin {
      case let .service(query, candidate):
        if let kept = await ExternalSubtitleCache.shared.text(for: candidate, query: query) { return (kept, 0) }
        let text = try await ExternalSubtitlesAccess.sources.download(candidate, for: query)
        await ExternalSubtitleCache.shared.store(text: text, for: candidate, query: query)
        return (text, 0)
      case let .source(pooled):
        guard let url = URL(string: pooled.file.url.trimmingCharacters(in: .whitespacesAndNewlines)) else {
          throw ExternalSubtitleError.noFile
        }
        var request = URLRequest(url: url)
        pooled.headers.forEach { request.setValue($1, forHTTPHeaderField: $0) }
        let (data, response) = try await URLSession.shared.data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) {
          throw ExternalSubtitleError.httpStatus(status)
        }
        guard let text = SubtitleText.decode(data, language: language) else { throw ExternalSubtitleError.noFile }
        return (text, Double(pooled.file.shift) / 1000)
      }
    }
  }

  struct Timing: Sendable {
    var duration: Double
    var mpegts: Int
  }

  /// Wanted languages, most preferred first, as language keys.
  let languages: [String]
  private let fallbackDuration: Double?
  let token = UUID().uuidString.lowercased()
  private let serviceLanguages: Set<String>
  private let find: @Sendable (String) async -> Offer?
  private let onUnavailable: @Sendable (String, String) async -> Void
  private let own: [PooledSubtitle]
  /// The playing source's speech-recognised files: for a language nobody has a person's in.
  private let automatic: [PooledSubtitle]
  /// Other playback sources' files (`SubtitlePool`), asked once: at the start, or — for
  /// kino.pub's own stream, which mostly lacks nothing — when the master turns out to miss
  /// a language.
  private let pool: @Sendable () async -> [PooledSubtitle]
  private let poolTask = Mutex<(task: Task<[PooledSubtitle], Never>, asked: ContinuousClock.Instant)?>(nil)
  /// Read stream timing only when comparing cuts or serving a selected subtitle.
  private struct StreamProbe: Sendable {
    var load: (@Sendable () async -> Timing?)?
    var task: Task<Timing?, Never>?
  }
  private let probe = Mutex(StreamProbe())
  /// The segments being handed out over loopback, kept as long as the stream plays.
  private let served = Mutex<[LoopbackFile]>([])
  private let offers = Mutex<[String: Offer]>([:])
  private let renditionLabels = Mutex<[String: [String: String]]>([:])
  /// The other sources' files for a language, for when the offered one doesn't open.
  private let spares = Mutex<[String: [Offer]]>([:])
  private let vttTasks = Mutex<[String: Task<Data, Never>]>([:])

  init(languages: [String], fallbackDuration: Double?, asksPoolAtOnce: Bool = false,
       own: [PooledSubtitle] = [], automatic: [PooledSubtitle] = [],
       pool: @escaping @Sendable () async -> [PooledSubtitle] = { [] },
       serviceLanguages: Set<String>,
       find: @escaping @Sendable (String) async -> Offer?,
       onUnavailable: @escaping @Sendable (String, String) async -> Void = { _, _ in }) {
    self.languages = languages
    self.fallbackDuration = fallbackDuration
    self.own = own
    self.automatic = automatic
    self.pool = pool
    self.serviceLanguages = serviceLanguages
    self.find = find
    self.onUnavailable = onUnavailable
    if asksPoolAtOnce { _ = askPool() }
  }

  deinit {
    poolTask.withLock { $0?.task.cancel() }
    probe.withLock { $0.task?.cancel() }
    vttTasks.withLock { $0.values.forEach { $0.cancel() } }
  }

  /// The services' best find for each language.
  static func search(_ languages: [String], target: ExternalSubtitleTarget,
                     enabled: Set<ExternalSubtitleProviderID>, patience: Double = 3.5) async -> [Offer] {
    await withTaskGroup(of: Offer?.self) { group in
      for language in languages {
        group.addTask {
          let query = ExternalSubtitleQuery(imdb: target.imdb, season: target.season,
                                            episode: target.episode, language: language)
          if let cached = await ExternalSubtitleCache.shared.candidate(for: query, enabled: enabled) {
            return Offer(language: language, origin: .service(query, cached))
          }
          guard let best = await ExternalSubtitlesAccess.sources.best(for: query, enabled: enabled,
                                                                      patience: patience) else {
            return nil
          }
          if !Task.isCancelled { await ExternalSubtitleCache.shared.store(best, for: query) }
          return Offer(language: language, origin: .service(query, best))
        }
      }
      var found: [Offer] = []
      for await offer in group { if let offer { found.append(offer) } }
      return found
    }
  }

  /// A service's find as a file on disk, for a video whose subtitles must be in place before
  /// it opens (`SidecarSubtitleComposition`). The download is counted, so the file stays in
  /// Caches and the same film opened again downloads nothing.
  static func file(of offer: Offer) async -> Subtitle? {
    guard case let .service(query, candidate) = offer.origin else { return nil }
    let language = offer.language
    let name = "service-" + SidecarSubtitleComposition.stableName(
      "\(candidate.provider.rawValue):\(candidate.handle):\(query.season ?? 0):\(query.episode ?? 0)") + ".srt"
    let file = SidecarSubtitleComposition.folder.appendingPathComponent(name)
    let subtitle = Subtitle(lang: language, shift: 0, embed: false, url: file.absoluteString)
    if FileManager.default.fileExists(atPath: file.path) {
      Logger.app.info("external subtitles: \(language, privacy: .public) from \(offer.sourceName, privacy: .public), kept")
      return subtitle
    }
    do {
      let text = try await offer.load().text
      try Data(text.utf8).write(to: file, options: .atomic)
      Logger.app.info("external subtitles: \(language, privacy: .public) from \(offer.sourceName, privacy: .public)")
      return subtitle
    } catch {
      Logger.app.error("external subtitles: \(offer.sourceName, privacy: .public) \(logCode(error), privacy: .public)")
      return nil
    }
  }

  /// The code only: the error's text carries the file's signed link.
  private static func logCode(_ error: any Error) -> String {
    (error as? ExternalSubtitleError).map { "\($0)" } ?? "\((error as NSError).domain) \((error as NSError).code)"
  }

  private func askPool() -> (task: Task<[PooledSubtitle], Never>, asked: ContinuousClock.Instant) {
    poolTask.withLock { running in
      if let running { return running }
      let made = (task: Task { [pool] in await pool() }, asked: ContinuousClock.now)
      running = made
      return made
    }
  }

  /// What is left of `seconds` counted from `start`: the pool, the search and the master run
  /// side by side, so their waits must not add up. Never quite zero, so an answer already
  /// there is still taken.
  static func remaining(of seconds: Double, since start: ContinuousClock.Instant) -> Double {
    max(0.05, seconds - start.duration(to: .now) / .seconds(1))
  }

  /// The language of a rendition, as a language key: its `LANGUAGE`, else the code its name
  /// opens with — VeoVeo's masters say only «RUS #02», «ENG #07».
  static func languageKey(of rendition: HLSManifest.Rendition) -> String? {
    if let language = rendition.language, LanguageNames.isStandardCode(language) {
      return SubtitleTracks.languageKey(language)
    }
    let code = String((rendition.name ?? "").prefix { $0.isLetter })
    if LanguageNames.isStandardCode(code) { return SubtitleTracks.languageKey(code) }
    return rendition.language.map(SubtitleTracks.languageKey)
  }

  static func searchName(for language: String) -> String {
    "\(LanguageNames.name(for: language)) · \("Find subtitles".localized)"
  }

  var localizedNames: [String: [String: String]] { renditionLabels.withLock { $0 } }

  /// The master with a rendition added for every wanted language it lacks and another
  /// source or a service has. Anything that goes wrong leaves the master as it was.
  func augment(_ master: String, baseURL: URL, session: URLSession) async -> String {
    let present = Set(HLSManifestParser.parse(master).renditions
      .filter { $0.type == "SUBTITLES" && !$0.forced }
      .compactMap(Self.languageKey(of:)))
    let missing = languages.filter { !present.contains($0) }
    guard !missing.isEmpty || !serviceLanguages.isEmpty else {
      poolTask.withLock { $0?.task.cancel() }
      return master
    }
    probe.withLock { state in
      state.load = { await Self.probeTiming(master: master, baseURL: baseURL, session: session) }
    }
    var pooled = own
    // A language the stream's own files already have waits for nobody.
    let inHand = Set(own.map { SubtitleTracks.languageKey($0.file.lang) })
    if missing.contains(where: { !inHand.contains($0) }) {
      let asked = askPool()
      pooled += await Self.value(of: asked.task,
                                 within: Self.remaining(of: SubtitlePool.deadline, since: asked.asked)) ?? []
    }
    // Read before choosing: a file is only right for a video as long as its own.
    var runtime: TimeInterval?
    if pooled.contains(where: { $0.runtime != nil }), let probing = timingProbe() {
      let read = await Self.value(of: probing, within: Self.probeDeadline) ?? nil
      runtime = read?.duration
    }
    var usable = SubtitlePool.pick(missing, from: pooled, runtime: runtime)
      .map { Offer(language: $0.language, origin: .source($0.subtitle)) }
    // A service is asked first where there is one: `vtt(for:)` comes back to these after it.
    let bare = missing.filter { language in
      !serviceLanguages.contains(language) && !usable.contains { $0.language == language }
    }
    usable += bare.compactMap(automaticOffer(for:))
    let supplied = Set(usable.map(\.language))
    let searches = languages.filter { serviceLanguages.contains($0) && !supplied.contains($0) }
    offers.withLock { stored in
      for offer in usable { stored[offer.language] = offer }
    }
    for offer in usable {
      guard case let .source(first) = offer.origin else { continue }
      let others = Self.spares(offer.language, after: first, in: pooled, runtime: runtime)
      spares.withLock { $0[offer.language] = others }
    }
    let renditions = usable.map { ($0.language, renditionName(for: $0)) }
      + searches.map { ($0, Self.searchName(for: $0)) }
    guard !renditions.isEmpty else { return master }
    var localized: [String: [String: String]] = [:]
    for (language, name) in renditions {
      for ui in HLSRenditionNames.languages {
        let label: String
        if searches.contains(language) {
          let locale = Locale(identifier: ui)
          let spoken = locale.localizedString(forLanguageCode: language)?.capitalized(with: locale)
            ?? LanguageNames.name(for: language)
          let bundle = Bundle.main.path(forResource: ui, ofType: "lproj").flatMap(Bundle.init(path:))
          let action = bundle?.localizedString(forKey: "Find subtitles", value: nil, table: nil)
            ?? "Find subtitles".localized
          label = "\(spoken) · \(action)"
        } else {
          label = name
        }
        localized[Self.safeName(name), default: [:]][ui] = label
      }
    }
    renditionLabels.withLock { $0 = localized }
    return Self.inject(renditions, into: master, token: token)
  }

  /// The sources after `first` that have the language, in their order, one file each.
  private static func spares(_ language: String, after first: PooledSubtitle, in pooled: [PooledSubtitle],
                             runtime: TimeInterval?) -> [Offer] {
    var tried: Set<String> = [first.sourceID]
    var found: [Offer] = []
    while let next = SubtitlePool.pick([language], from: pooled.filter { !tried.contains($0.sourceID) },
                                       runtime: runtime).first?.subtitle {
      tried.insert(next.sourceID)
      found.append(Offer(language: language, origin: .source(next)))
    }
    return found
  }

  private func automaticOffer(for language: String) -> Offer? {
    SubtitlePool.pick([language], from: automatic, runtime: nil).first
      .map { Offer(language: language, origin: .source($0.subtitle)) }
  }

  private func renditionName(for offer: Offer) -> String {
    let language = LanguageNames.name(for: offer.language)
    return "\(language.isEmpty ? offer.language : language) · \(offer.sourceName)"
  }

  func matches(_ name: String, language: String) -> Bool {
    if let offer = offers.withLock({ $0[language] }) { return name == Self.safeName(renditionName(for: offer)) }
    return serviceLanguages.contains(language) && name == Self.searchName(for: language)
  }

  private static func safeName(_ name: String) -> String {
    name.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(of: "\"", with: "'")
  }

  // MARK: Master text

  /// One `EXT-X-MEDIA` line per language and per subtitle group the variants use; a master
  /// without subtitles gets a group of ours, named on every variant.
  static func inject(_ renditions: [(language: String, name: String)], into master: String, token: String) -> String {
    var lines = master.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var groups: [String] = []
    var withoutGroup: [Int] = []
    for index in lines.indices where lines[index].hasPrefix("#EXT-X-STREAM-INF:") {
      if let group = attribute("SUBTITLES", in: lines[index]) {
        if !groups.contains(group) { groups.append(group) }
      } else {
        withoutGroup.append(index)
      }
    }
    if !withoutGroup.isEmpty {
      let ours = groups.contains("piratic-external-subs") ? "piratic-external-subs-\(token)" : "piratic-external-subs"
      groups.append(ours)
      for index in withoutGroup { lines[index] += ",SUBTITLES=\"\(ours)\"" }
    }
    var media: [String] = []
    for group in groups {
      for rendition in renditions {
        // A source's own name: it must stay one attribute on one line.
        let name = safeName(rendition.name)
        let uri = "\(HLSMasterResourceLoader.scheme)://\(host)/\(token)/\(rendition.language).m3u8"
        let language = rendition.language == LanguageNames.machineTranslatedRussian
          ? LanguageNames.machineTranslatedTag : rendition.language
        media.append("#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"\(group)\",NAME=\"\(name)\",LANGUAGE=\"\(language)\",AUTOSELECT=NO,DEFAULT=NO,FORCED=NO,URI=\"\(uri)\"")
      }
    }
    let insertAt = lines.firstIndex { $0.hasPrefix("#EXT-X-STREAM-INF:") }
      ?? lines.firstIndex { $0.hasPrefix("#EXTM3U") }.map { $0 + 1 } ?? 0
    lines.insert(contentsOf: media, at: insertAt)
    return lines.joined(separator: "\n")
  }

  static func attribute(_ name: String, in line: String) -> String? {
    guard let range = line.range(of: "\(name)=\"") else { return nil }
    let rest = line[range.upperBound...]
    guard let end = rest.firstIndex(of: "\"") else { return nil }
    return String(rest[..<end])
  }

  // MARK: Serving

  func handles(_ url: URL) -> Bool {
    url.host() == Self.host && url.pathComponents.dropFirst().first == token
  }

  /// Where AVPlayer reads the WebVTT segment `url` names; nil for a playlist, which
  /// `response(for:)` answers. A segment must come from a real URL: handed over as data it
  /// fails the whole stream («custom url not redirect», CoreMediaErrorDomain -12881, seen
  /// on Sasha's Mac 2026-12-22). A new address each time: iOS closes an app's listening
  /// sockets while it sleeps.
  func segment(for url: URL) async -> URL? {
    guard url.pathExtension == "vtt" else { return nil }
    let file = LoopbackFile(body: await response(for: url).data, contentType: "text/vtt; charset=utf-8",
                            name: url.lastPathComponent)
    guard let address = await file.start() else {
      Logger.app.error("external subtitles: no loopback address for the segment")
      return nil
    }
    served.withLock { $0.append(file) }
    return address
  }

  private func streamTiming() async -> Timing? {
    guard let probing = timingProbe() else { return nil }
    return await Self.value(of: probing, within: Self.timingDeadline) ?? nil
  }

  private func timingProbe() -> Task<Timing?, Never>? {
    probe.withLock { state in
      if let task = state.task { return task }
      guard let load = state.load else { return nil }
      let task = Task { await load() }
      state.task = task
      return task
    }
  }

  /// The playlist or the WebVTT segment for one of our renditions.
  func response(for url: URL) async -> (data: Data, contentType: String) {
    let file = url.lastPathComponent
    let language = (file as NSString).deletingPathExtension
    if file.hasSuffix(".m3u8") {
      let timing = await streamTiming() ?? Timing(duration: fallbackDuration ?? 4 * 3600, mpegts: 0)
      let segment = "\(HLSMasterResourceLoader.scheme)://\(Self.host)/\(token)/\(language).vtt"
      let playlist = """
      #EXTM3U
      #EXT-X-VERSION:3
      #EXT-X-TARGETDURATION:\(Int(timing.duration.rounded(.up)))
      #EXT-X-MEDIA-SEQUENCE:0
      #EXT-X-PLAYLIST-TYPE:VOD
      #EXTINF:\(String(format: "%.3f", timing.duration)),
      \(segment)
      #EXT-X-ENDLIST

      """
      return (Data(playlist.utf8), "public.m3u8-playlist")
    }
    return (await vtt(for: language), UTType("org.w3.webvtt")?.identifier ?? "public.plain-text")
  }

  /// Downloaded once per rendition, however many times AVPlayer asks. A failure is an
  /// empty WebVTT: the track stays silent rather than failing the whole stream. A playback
  /// source's file that doesn't open gives way to the next source's, then to a service's.
  private func vtt(for language: String) async -> Data {
    let probing = timingProbe()
    let task = vttTasks.withLock { tasks -> Task<Data, Never> in
      if let running = tasks[language] { return running }
      let offer = offers.withLock { $0[language] }
      let spare = spares.withLock { $0[language] } ?? []
      let search = serviceLanguages.contains(language) ? find : nil
      let automatic = search == nil ? nil : automaticOffer(for: language)
      let made = Task { [onUnavailable, token] () -> Data in
        var timing: Timing?
        if let probing { timing = await Self.value(of: probing, within: Self.timingDeadline) ?? nil }
        let mpegts = timing?.mpegts ?? 0
        let duration = timing?.duration
        for next in [offer].compactMap({ $0 }) + spare {
          if let data = await Self.webVTT(of: next, mpegts: mpegts, duration: duration) { return data }
        }
        if let search, !Task.isCancelled, let found = await search(language),
           let data = await Self.webVTT(of: found, mpegts: mpegts, duration: duration) { return data }
        if let automatic, !Task.isCancelled,
           let data = await Self.webVTT(of: automatic, mpegts: mpegts, duration: duration) { return data }
        if !Task.isCancelled { await onUnavailable(token, language) }
        return Data("WEBVTT\n".utf8)
      }
      tasks[language] = made
      return made
    }
    return await task.value
  }

  private static func webVTT(of offer: Offer, mpegts: Int, duration: Double?) async -> Data? {
    do {
      let (text, shift) = try await offer.load()
      if let duration, !SidecarSubtitleComposition.fits(
        SubtitleCueParser.parse(text, shiftMilliseconds: Int(shift * 1000)), duration: duration) {
        Logger.app.info("external subtitles: \(offer.sourceName, privacy: .public) file runs past the video, another cut's")
        return nil
      }
      guard let vtt = SubtitleText.webVTT(from: text, mpegts: mpegts, shift: shift) else {
        Logger.app.error("external subtitles: \(offer.sourceName, privacy: .public) file has no cues")
        return nil
      }
      Logger.app.info("external subtitles: \(offer.language, privacy: .public) from \(offer.sourceName, privacy: .public)")
      return Data(vtt.utf8)
    } catch {
      Logger.app.error("external subtitles: \(offer.sourceName, privacy: .public) download failed (\(logCode(error), privacy: .public))")
      return nil
    }
  }

  // MARK: Stream timing

  /// The stream's length (the first variant's segments added up) and, for MPEG-TS, the
  /// first video timestamp, which cue 00:00 is laid on — a TS stream rarely starts at 0.
  static func probeTiming(master: String, baseURL: URL, session: URLSession) async -> Timing? {
    let lines = master.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard let infIndex = lines.firstIndex(where: { $0.hasPrefix("#EXT-X-STREAM-INF:") }),
          let variantLine = lines[(infIndex + 1)...].first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
          let variantURL = URL(string: variantLine, relativeTo: baseURL)?.absoluteURL,
          let (data, response) = try? await session.data(from: variantURL),
          let playlist = String(data: data, encoding: .utf8) else { return nil }
    let media = playlist.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    let duration = media.reduce(0.0) { sum, line in
      guard line.hasPrefix("#EXTINF:") else { return sum }
      let value = line.dropFirst("#EXTINF:".count).split(separator: ",").first.flatMap { Double($0) } ?? 0
      return sum + value
    }
    guard duration > 0, duration.isFinite, duration <= 86_400 else { return nil }
    // fMP4 (EXT-X-MAP) carries its own timeline from zero here; TS is probed.
    guard !media.contains(where: { $0.hasPrefix("#EXT-X-MAP") }),
          let first = media.first(where: { !$0.isEmpty && !$0.hasPrefix("#") }),
          // Segments are relative to where a redirected playlist came from.
          let segmentURL = URL(string: first, relativeTo: response.url ?? variantURL)?.absoluteURL else {
      return Timing(duration: duration, mpegts: 0)
    }
    var request = URLRequest(url: segmentURL)
    request.setValue("bytes=0-37599", forHTTPHeaderField: "Range")
    request.timeoutInterval = 5
    guard let (head, _) = try? await session.data(for: request) else {
      return Timing(duration: duration, mpegts: 0)
    }
    return Timing(duration: duration, mpegts: firstVideoPTS(in: head) ?? 0)
  }

  /// The first PES timestamp of a video stream in MPEG-TS packets.
  static func firstVideoPTS(in data: Data) -> Int? {
    let bytes = [UInt8](data)
    var offset = 0
    while offset + 188 <= bytes.count {
      defer { offset += 188 }
      guard bytes[offset] == 0x47, bytes[offset + 1] & 0x40 != 0 else { continue }
      let control = (bytes[offset + 3] >> 4) & 0x3
      var payload = offset + 4
      if control == 2 { continue }
      if control == 3 { payload += 1 + Int(bytes[offset + 4]) }
      guard payload + 14 <= offset + 188,
            bytes[payload] == 0, bytes[payload + 1] == 0, bytes[payload + 2] == 1,
            (0xE0...0xEF).contains(bytes[payload + 3]),
            bytes[payload + 7] & 0x80 != 0 else { continue }
      let p = payload + 9
      let pts = (Int(bytes[p]) >> 1 & 0x07) << 30
        | Int(bytes[p + 1]) << 22
        | (Int(bytes[p + 2]) >> 1) << 15
        | Int(bytes[p + 3]) << 7
        | Int(bytes[p + 4]) >> 1
      return pts
    }
    return nil
  }

  /// `task`'s value, or nil once `seconds` pass, whichever comes first. Awaiting a task's
  /// value ignores cancellation, so a task group would wait for it anyway: a continuation
  /// resumed once by whoever is first does not. The search keeps running and its result
  /// stays cached for the next open.
  static func value<T: Sendable>(of task: Task<T, Never>, within seconds: Double) async -> T? {
    let once = FirstAnswer<T?>()
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
      once.install(continuation)
      Task { once.resume(await task.value) }
      Task {
        try? await Task.sleep(for: .seconds(seconds))
        once.resume(nil)
      }
    }
  }
}

/// Resumes a continuation once, with whichever answer comes first.
final class FirstAnswer<T: Sendable>: Sendable {
  private let state = Mutex<CheckedContinuation<T, Never>?>(nil)

  func install(_ continuation: CheckedContinuation<T, Never>) {
    state.withLock { $0 = continuation }
  }

  func resume(_ value: T) {
    let continuation = state.withLock { held -> CheckedContinuation<T, Never>? in
      defer { held = nil }
      return held
    }
    continuation?.resume(returning: value)
  }
}

// MARK: - Player

extension PlayerManager {

  /// The viewer's subtitle languages looked for outside the stream that plays: at the other
  /// connected sources, then at the subtitle services. Nil when there is nobody to ask: the
  /// master goes through untouched. `own`: files the playing source keeps itself (Lampac).
  @MainActor
  func makeExternalSubtitleInjection(own: [Subtitle] = [], ownName: String = "") -> ExternalSubtitleInjection? {
    guard playsTitle else { return nil }
    let item = playItem
    let asksPool = SubtitlePool.canAsk(for: item)
    let enabled = ExternalSubtitlesAccess.enabled
    let local = item is ExternalVideo ? own : item.subtitles
    let sourceName = item is ExternalVideo ? ownName : "VersionPicker_KinoPub".localized
    let headers = (item as? ExternalVideo)?.httpHeaders ?? [:]
    let beside = local.filter { !$0.url.isEmpty }
      .map { PooledSubtitle(sourceID: "own", sourceName: sourceName, file: $0, headers: headers) }
    let automatic = ((item as? ExternalVideo)?.automaticSubtitles ?? []).map {
      PooledSubtitle(sourceID: "own-automatic",
                     sourceName: String(format: "Subtitles_AutomaticSource".localized, sourceName),
                     file: $0, headers: headers)
    }
    guard asksPool || !enabled.isEmpty || !beside.isEmpty || !automatic.isEmpty else { return nil }
    // kino.pub's own stream waits for other sources only over the first language (and what
    // the services were always asked for): a missing third one is not worth a slower start.
    let count = item is ExternalVideo ? SubtitlePool.languageCount
      : enabled.isEmpty ? 1 : ExternalSubtitlesAccess.languageCount
    let preferred = SubtitlePool.languages.prefix(count).filter(LanguageNames.isStandardCode)
    // Source files already in hand can be listed in other languages too.
    var languages = preferred
    for language in beside.map({ SubtitleTracks.languageKey($0.file.lang) })
      where LanguageNames.isStandardCode(language) && !languages.contains(language) {
      languages.append(language)
    }
    guard !languages.isEmpty else { return nil }
    let duration = (item as? Episode).map { Double($0.duration) }.flatMap { $0 > 0 ? $0 : nil }
    let service = contentService
    let services = enabled.isEmpty ? Set<String>() : Set(preferred.prefix(ExternalSubtitlesAccess.languageCount))
    // Кинопаб's list of the files names the languages before the master does: one it lacks is
    // asked for beside the master, not after it.
    let inHand = Set(beside.map { SubtitleTracks.languageKey($0.file.lang) })
    let lacks = item is ExternalVideo || !inHand.isSuperset(of: preferred)
    return ExternalSubtitleInjection(languages: languages, fallbackDuration: duration,
                                     asksPoolAtOnce: asksPool && lacks, own: beside,
                                     automatic: automatic, pool: { @MainActor in
      guard asksPool else { return [] }
      return await SubtitlePool.shared.files(for: item, using: service)
    }, serviceLanguages: services, find: { @MainActor [weak self] language in
      guard let target = await self?.externalSubtitleTarget(for: item), !Task.isCancelled else { return nil }
      return await ExternalSubtitleInjection.search([language], target: target,
                                                     enabled: ExternalSubtitlesAccess.enabled, patience: 8).first
    }, onUnavailable: { [weak self] token, language in
      await self?.externalSubtitleUnavailable(token: token, language: language)
    })
  }

  /// The title behind what plays, filled from one light details call when the item is thin
  /// (Continue Watching, search) — the same one skip times make, which the cache answers.
  @MainActor
  func externalSubtitleTarget(for item: (any PlayableItem)? = nil) async -> ExternalSubtitleTarget? {
    let playing = item ?? playItem
    let id = playing.metadata.id
    var title = (playing as? MediaItem) ?? (playing as? ExternalVideo)?.title ?? AppContext.shared.localProgressStore.snapshot(for: id)
    if (title?.imdb ?? 0) <= 0, id > 0 {
      title = try? await contentService.fetchDetails(for: String(id), excludeLinks: true).item
    }
    guard let enrichment = PlaybackMediaContext.enrichment(playing: playing, title: title, isTrailer: false) else {
      return nil
    }
    return await PlaybackMediaContext.subtitleTarget(for: enrichment, service: AppContext.shared.metadataService)
  }
}

// MARK: - Subtitle files beside a progressive file

/// **Subtitles a source keeps apart from its MP4** (soap4.me's SRTs, Sasha 2026-12-13: the
/// account's «always» subtitles never came on for a soap4.me film) as the video's own
/// tracks: each SRT is written once into a small QuickTime file with a 3GPP text track, and
/// an `AVMutableComposition` lays it beside the remote MP4's picture and sound. The system
/// player then lists it in its own Subtitles menu, and the player's subtitle decision picks
/// it like any rendition (probe on Sasha's Mac, macOS 27.3: a legible group with the
/// language, every cue on time, playback at rate 1 from the remote file).
///
/// An HLS master can't be joined this way (its renditions are the master's to list); a file
/// with several sound tracks isn't either — a composition plays all of them at once.
enum SidecarSubtitleComposition {

  /// The composition, or nil to play `remote` as it is (nothing usable, or the file isn't
  /// one picture and one sound). Subtitle files that don't answer within `deadline` are
  /// left out rather than holding the first frame.
  ///
  /// `languages` the file's own subtitles leave out are looked for in `pool`, the other
  /// connected sources' files (`SubtitlePool`); the first of them, when nobody has it, in
  /// `service`, the subtitle services' answer. Only the first and only when it will be
  /// shown: here a file is downloaded before the picture, and downloads are counted. The
  /// search runs meanwhile; the download starts once nobody else has the language.
  static func asset(remote: AVURLAsset, subtitles own: [Subtitle], languages: [String] = [],
                    pool: Task<[PooledSubtitle], Never>? = nil,
                    service: (@Sendable () -> Task<ExternalSubtitleInjection.Offer?, Never>)? = nil,
                    deadline: Swift.Duration = .seconds(4)) async -> AVAsset? {
    guard !own.isEmpty || pool != nil || service != nil,
          let duration = try? await remote.load(.duration), duration.isNumeric, duration.seconds > 0,
          let tracks = try? await remote.load(.tracks) else { return nil }
    let audio = tracks.filter { $0.mediaType == .audio }
    guard audio.count <= 1, let video = tracks.first(where: { $0.mediaType == .video }) else {
      Logger.app.info("Sidecar subtitles: \(audio.count) sound tracks, playing the file as it is")
      return nil
    }
    // Asked only now: a file that can't take subtitles costs no search.
    let search = service?()
    // Text the file carries inside stays: a composition holds only what is put in it.
    let inside = tracks.filter { $0.mediaType == .subtitle || $0.mediaType == .text || $0.mediaType == .closedCaption }
    var subtitles = own
    if pool != nil || service != nil {
      var present = Set(own.map { SubtitleTracks.languageKey($0.lang) })
      for track in inside {
        // Signs only: the language still lacks its dialogue.
        let characteristics = (try? await track.load(.mediaCharacteristics)) ?? []
        if characteristics.contains(.containsOnlyForcedSubtitles) { continue }
        var tag = try? await track.load(.extendedLanguageTag)
        if tag == nil { tag = try? await track.load(.languageCode) }
        if let tag {
          present.insert(SubtitleTracks.languageKey(tag))
        }
      }
      var files: [PooledSubtitle] = []
      if let pool { files = await ExternalSubtitleInjection.value(of: pool, within: SubtitlePool.deadline) ?? [] }
      let picked = SubtitlePool.pick(languages.filter { !present.contains($0) }, from: files, runtime: duration.seconds)
      let names = picked.map { "\($0.language)←\($0.subtitle.sourceID)" }.joined(separator: ",")
      Logger.app.info("Sidecar subtitles: from other sources \(names.isEmpty ? "none" : names, privacy: .public)")
      subtitles += picked.map(\.subtitle.file)
      if let search, let first = languages.first, !present.contains(first), !picked.contains(where: { $0.language == first }),
         let file = await ExternalSubtitleInjection.value(of: Task {
           guard let offer = await search.value else {
             Logger.app.info("external subtitles: none found for \(first, privacy: .public)")
             return Subtitle?.none
           }
           return await ExternalSubtitleInjection.file(of: offer)
         }, within: serviceDeadline) ?? nil {
        subtitles.append(file)
      }
    }
    guard !subtitles.isEmpty else { return nil }
    // nil from the group is the deadline; a file that failed answers with no URL.
    let files = await withTaskGroup(of: (Int, URL?)?.self) { group in
      for (index, subtitle) in subtitles.enumerated() {
        group.addTask { (index, await movie(for: subtitle, duration: duration.seconds)) }
      }
      group.addTask {
        try? await Task.sleep(for: deadline)
        return nil
      }
      var found: [(Int, URL)] = []
      var answered = 0
      for await result in group {
        guard let result else { break }
        answered += 1
        if let file = result.1 { found.append((result.0, file)) }
        if answered == subtitles.count { break }
      }
      group.cancelAll()
      return found.sorted { $0.0 < $1.0 }
    }
    guard !files.isEmpty else { return nil }

    let composition = AVMutableComposition()
    let range = CMTimeRange(start: .zero, duration: duration)
    do {
      for track in [video] + audio {
        guard let added = composition.addMutableTrack(withMediaType: track.mediaType,
                                                      preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        try added.insertTimeRange(range, of: track, at: .zero)
        if track.mediaType == .video {
          added.preferredTransform = (try? await track.load(.preferredTransform)) ?? .identity
        }
        added.languageCode = try? await track.load(.languageCode)
        added.extendedLanguageTag = try? await track.load(.extendedLanguageTag)
      }
    } catch {
      Logger.app.error("Sidecar subtitles: picture/sound not joined: \(error.localizedDescription, privacy: .public)")
      return nil
    }
    for track in inside {
      guard let added = composition.addMutableTrack(withMediaType: track.mediaType,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
      guard (try? added.insertTimeRange(range, of: track, at: .zero)) != nil else {
        composition.removeTrack(added)
        continue
      }
      added.languageCode = try? await track.load(.languageCode)
      added.extendedLanguageTag = try? await track.load(.extendedLanguageTag)
    }
    for (index, file) in files {
      let source = AVURLAsset(url: file)
      guard let text = try? await source.load(.tracks).first,
            let span = try? await text.load(.timeRange),
            let added = composition.addMutableTrack(withMediaType: text.mediaType,
                                                    preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
      let clipped = CMTimeRange(start: span.start, end: CMTimeMinimum(span.end, duration))
      guard (try? added.insertTimeRange(clipped, of: text, at: clipped.start)) != nil else { continue }
      let key = SubtitleTracks.languageKey(subtitles[index].lang)
      added.extendedLanguageTag = key
      added.languageCode = Locale.Language(identifier: key).languageCode?.identifier(.alpha3)
    }
    Logger.app.info("Sidecar subtitles: \(files.count) of \(subtitles.count) files joined")
    return composition
  }

  // MARK: The text file

  /// Lines past the video's end mean a longer cut: all a file without its own video's
  /// runtime (soap4.me, Lampac, the services) says about it.
  static func fits(_ cues: [SubtitleCue], duration: Double) -> Bool {
    (cues.map(\.end).max() ?? 0) <= duration + 10
  }

  /// How much longer the start waits for a service's file, whose search began with the play.
  static let serviceDeadline: Double = 5

  static var folder: URL {
    let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("SidecarSubtitles", isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  /// A stable name from the text's own bytes (`hashValue` changes every launch).
  static func stableName(_ text: String) -> String {
    String(text.utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 36)
  }

  /// The SRT as a QuickTime file with one 3GPP text track, kept in Caches by the SRT's
  /// address (the same episode opened again writes nothing).
  private static func movie(for subtitle: Subtitle, duration: Double) async -> URL? {
    let address = subtitle.url.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !address.isEmpty, let url = URL(string: address) else { return nil }
    let file = folder.appendingPathComponent("\(stableName(subtitle.url))-\(subtitle.shift).mov")
    if FileManager.default.fileExists(atPath: file.path) { return file }
    guard let (data, response) = try? await URLSession.shared.data(from: url),
          (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
          let content = SubtitleText.decode(data, language: SubtitleTracks.languageKey(subtitle.lang))
    else { return nil }
    let cues = SubtitleCueParser.parse(content, shiftMilliseconds: subtitle.shift)
      .filter { $0.end > $0.start && !$0.displayText.isEmpty }
      .sorted { $0.start < $1.start }
    guard !cues.isEmpty, !Task.isCancelled else { return nil }
    guard fits(cues, duration: duration) else {
      Logger.app.info("Sidecar subtitles: a file runs past the video, another cut's")
      return nil
    }
    let temporary = folder.appendingPathComponent(UUID().uuidString + ".mov")
    guard await write(cues, language: SubtitleTracks.languageKey(subtitle.lang), to: temporary) else {
      try? FileManager.default.removeItem(at: temporary)
      return nil
    }
    try? FileManager.default.moveItem(at: temporary, to: file)
    return FileManager.default.fileExists(atPath: file.path) ? file : nil
  }

  private static func write(_ cues: [SubtitleCue], language: String, to url: URL) async -> Bool {
    guard let format = textFormat(), let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
    let input = AVAssetWriterInput(mediaType: .subtitle, outputSettings: nil, sourceFormatHint: format)
    input.extendedLanguageTag = language
    input.languageCode = Locale.Language(identifier: language).languageCode?.identifier(.alpha3)
    input.expectsMediaDataInRealTime = false
    guard writer.canAdd(input) else { return false }
    writer.add(input)
    guard writer.startWriting() else { return false }
    writer.startSession(atSourceTime: .zero)
    var at: TimeInterval = 0
    var samples: [CMSampleBuffer] = []
    for cue in cues {
      // A cue overlapping the previous one starts where that one ended.
      let start = max(cue.start, at)
      guard cue.end > start else { continue }
      // The gap is an empty sample: a 3GPP text track is continuous.
      if start > at, let gap = sample("", from: at, to: start, format: format) {
        samples.append(gap)
      }
      if let text = sample(cue.displayText, from: start, to: cue.end, format: format) {
        samples.append(text)
      }
      at = cue.end
    }
    guard await append(samples, to: input) else {
      writer.cancelWriting()
      return false
    }
    input.markAsFinished()
    writer.endSession(atSourceTime: CMTime(seconds: at, preferredTimescale: 1000))
    await writer.finishWriting()
    return writer.status == .completed
  }

  /// Fed as the writer asks for more. Polling it cost seconds on a film's 1 900 lines, and
  /// the film opened without the subtitles it had just downloaded (Sasha's Mac, 2026-12-22).
  private static func append(_ samples: [CMSampleBuffer], to input: AVAssetWriterInput) async -> Bool {
    nonisolated(unsafe) let input = input
    nonisolated(unsafe) var rest = samples[...]
    nonisolated(unsafe) var done = false
    return await withCheckedContinuation { continuation in
      // Everything below runs on this one serial queue.
      input.requestMediaDataWhenReady(on: DispatchQueue(label: "piratic.sidecar-subtitles")) {
        guard !done else { return }
        while input.isReadyForMoreMediaData {
          guard let next = rest.popFirst() else {
            done = true
            continuation.resume(returning: true)
            return
          }
          guard input.append(next) else {
            done = true
            continuation.resume(returning: false)
            return
          }
        }
      }
    }
  }

  /// White text, no box, bottom-centred: the system player restyles it from the viewer's
  /// caption settings anyway.
  private static func textFormat() -> CMFormatDescription? {
    let white: [CFString: Any] = [kCMTextFormatDescriptionColor_Red: 255, kCMTextFormatDescriptionColor_Green: 255,
                                  kCMTextFormatDescriptionColor_Blue: 255, kCMTextFormatDescriptionColor_Alpha: 255]
    let clear: [CFString: Any] = [kCMTextFormatDescriptionColor_Red: 0, kCMTextFormatDescriptionColor_Green: 0,
                                  kCMTextFormatDescriptionColor_Blue: 0, kCMTextFormatDescriptionColor_Alpha: 0]
    let box: [CFString: Any] = [kCMTextFormatDescriptionRect_Top: 0, kCMTextFormatDescriptionRect_Left: 0,
                                kCMTextFormatDescriptionRect_Bottom: 0, kCMTextFormatDescriptionRect_Right: 0]
    let style: [CFString: Any] = [kCMTextFormatDescriptionStyle_StartChar: 0, kCMTextFormatDescriptionStyle_EndChar: 0,
                                  kCMTextFormatDescriptionStyle_Font: 1, kCMTextFormatDescriptionStyle_FontFace: 0,
                                  kCMTextFormatDescriptionStyle_ForegroundColor: white,
                                  kCMTextFormatDescriptionStyle_FontSize: 18]
    let extensions: [CFString: Any] = [
      kCMTextFormatDescriptionExtension_DisplayFlags: 0,
      kCMTextFormatDescriptionExtension_BackgroundColor: clear,
      kCMTextFormatDescriptionExtension_DefaultTextBox: box,
      kCMTextFormatDescriptionExtension_DefaultStyle: style,
      kCMTextFormatDescriptionExtension_HorizontalJustification: 1,
      kCMTextFormatDescriptionExtension_VerticalJustification: -1,
      kCMTextFormatDescriptionExtension_FontTable: ["1": "Sans-Serif"],
    ]
    var format: CMFormatDescription?
    let status = CMFormatDescriptionCreate(allocator: nil, mediaType: kCMMediaType_Subtitle,
                                           mediaSubType: kCMTextFormatType_3GText,
                                           extensions: extensions as CFDictionary, formatDescriptionOut: &format)
    return status == noErr ? format : nil
  }

  /// One 3GPP text sample: a big-endian UTF-8 length, then the text (at most 65 535 bytes).
  private static func sample(_ text: String, from start: TimeInterval, to end: TimeInterval,
                             format: CMFormatDescription) -> CMSampleBuffer? {
    let utf8 = Array(text.utf8.prefix(Int(UInt16.max)))
    var bytes = [UInt8(utf8.count >> 8 & 0xff), UInt8(utf8.count & 0xff)] + utf8
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count,
                                             blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                             dataLength: bytes.count, flags: 0, blockBufferOut: &block) == noErr,
          let block,
          CMBlockBufferReplaceDataBytes(with: &bytes, blockBuffer: block, offsetIntoDestination: 0,
                                        dataLength: bytes.count) == noErr else { return nil }
    // Whole milliseconds, the length as the difference of the two: `end - start` in seconds
    // turned a 1 ms gap into nothing, and one empty sample failed the whole file.
    let first = CMTimeValue((start * 1000).rounded()), last = CMTimeValue((end * 1000).rounded())
    var timing = CMSampleTimingInfo(duration: CMTime(value: last - first, timescale: 1000),
                                    presentationTimeStamp: CMTime(value: first, timescale: 1000),
                                    decodeTimeStamp: .invalid)
    var size = bytes.count
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreate(allocator: nil, dataBuffer: block, dataReady: true, makeDataReadyCallback: nil,
                               refcon: nil, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                               sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
                               sampleBufferOut: &sample) == noErr else { return nil }
    return sample
  }
}
