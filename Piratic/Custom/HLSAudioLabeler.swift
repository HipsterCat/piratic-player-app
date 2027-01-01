//
//  HLSAudioLabeler.swift
//  Piratic
//
//  Rewrites a kino.pub HLS master so audio renditions carry useful names.
//
//  **Behind `FeatureFlags.rewritesStreamTrackMenus`, off.** The player opens the CDN's
//  master untouched and AVKit names the tracks; everything below describes what happens
//  when the flag is on, and why it was built.
//
//  Two problems with the raw master. One: the CDN names renditions after the
//  track ("01. Многоголосый. Rezka (RUS)"), which reads as noise in the system
//  picker — the API already knows the dub kind and studio, so we stamp a clean
//  label in ("Русский ∙ Многоголосый, Rezka"). Two, the expensive one: the same
//  renditions are repeated once per video quality under per-quality GROUP-IDs
//  (audio1080 / audio720 / audio480). AVFoundation merges every audio group into
//  one selection group, so each track appears once per quality — identical rows,
//  and switching between the copies changes nothing. The rewrite drops a rendition
//  only when an earlier survivor carries the same NAME under a *different* group
//  (the per-quality copy) or the same NAME and URI (a literal repeat): a repeated
//  name within one group is a distinct track the CDN didn't name, and the API
//  match gives it a real one. Survivors move into one group, and every variant
//  stream is pointed at it.
//
//  Subtitle renditions get the same collapse (some items repeat them per quality too)
//  plus a clean label: the CDN's "RUS #01" / "ENG #04" names read as noise in the system
//  picker, and a name that *starts with the language code* makes AVKit's display-name
//  derivation strip it on some rows and keep it on others — the mixed "ENG #04 - English,
//  Russian, Russian" menu. There is no API label to match a subtitle against (the API's
//  list is lang + URL only), so the name is the language, with the forced kind spelled
//  out: "Русский", "Русский ∙ 2", "Русский (Forced)".
//
//  What we write arrives as the selection option's common-metadata title — read
//  it with `AVMediaSelectionOption.kinopubTrackName`, not `displayName`, which
//  discards it (see that property's note). Child playlist URIs are made absolute
//  because the rewritten master is served from memory, not from the CDN.
//
//  Delivery is `HLSMasterResourceLoader` below: AVPlayer requests the master
//  through a custom scheme, the loader fetches and rewrites it inline, and any
//  problem degrades to the CDN's own bytes. An earlier version wrote the
//  rewritten master to a `file://` temp path instead — AVFoundation never
//  finishes loading a file-URL master whose media is remote (the item just sits
//  in `.unknown`), which showed up as every film spinning forever while
//  trailers, which skip the rewrite, played fine.
//

import AVFoundation
import Foundation
import Synchronization
import KinoPubBackend
import PiraticLogging
import OSLog

enum HLSAudioLabeler {

  /// Older builds wrote rewritten masters under tmp and never deleted them.
  /// One sweep at launch clears whatever they left behind.
  static func removeLegacyTemporaryFiles() {
    try? FileManager.default.removeItem(at: legacyTemporaryDirectory)
  }

  static var legacyTemporaryDirectory: URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kinopub-hls", isDirectory: true)
  }

  /// Bytes still sitting in the legacy scratch directory — for the Settings storage screen.
  /// Normally 0: `removeLegacyTemporaryFiles()` already sweeps this at every launch.
  static var legacyTemporaryDirectorySize: Int64 {
    guard let enumerator = FileManager.default.enumerator(
      at: legacyTemporaryDirectory, includingPropertiesForKeys: [.fileSizeKey]
    ) else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize
      total += Int64(size ?? 0)
    }
    return total
  }

  /// Pure rewrite for tests: collapses per-quality audio and subtitle duplicates,
  /// replaces `NAME`s, absolute-izes relative URIs.
  static func rewrite(_ playlist: String,
                      baseURL: URL,
                      tracks: [AudioTrackInfo],
                      preferredLanguages: [String] = Locale.preferredLanguages) -> String {
    let lines = playlist.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let audioIndices = lines.indices.filter { isMedia(lines[$0], type: "AUDIO") }
    let subtitleIndices = lines.indices.filter { isMedia(lines[$0], type: "SUBTITLES") }
    guard !audioIndices.isEmpty || !subtitleIndices.isEmpty else {
      return absolutize(lines, baseURL: baseURL).joined(separator: "\n")
    }

    let audio = collapse(audioIndices, in: lines)
    let subtitles = collapse(subtitleIndices, in: lines)

    let (labels, matched) = labelsForKeepers(audio.keeperAttrs, tracks: tracks)
    let defaultKeeper = bestKeeper(matched: matched, preferredLanguages: preferredLanguages)
    let subLabels = subtitleLabels(for: subtitles.keeperAttrs)

    var audioKeeperPosition: [Int: Int] = [:]
    for (position, index) in audio.keepers.enumerated() { audioKeeperPosition[index] = position }
    var subtitleKeeperPosition: [Int: Int] = [:]
    for (position, index) in subtitles.keepers.enumerated() { subtitleKeeperPosition[index] = position }

    var out: [String] = []
    out.reserveCapacity(lines.count)
    for (index, line) in lines.enumerated() {
      if let position = audioKeeperPosition[index] {
        var line = line
        if let unifiedGroupID = audio.unifiedGroupID {
          line = replaceAttribute("GROUP-ID", with: unifiedGroupID, in: line)
        }
        line = replaceName(in: line, with: labels[position])
        if let defaultKeeper {
          line = setDefault(line, isDefault: position == defaultKeeper)
        }
        out.append(line)
      } else if let position = subtitleKeeperPosition[index] {
        var line = line
        if let unifiedGroupID = subtitles.unifiedGroupID {
          line = replaceAttribute("GROUP-ID", with: unifiedGroupID, in: line)
        }
        out.append(replaceName(in: line, with: subLabels[position]))
      } else if isMedia(line, type: "AUDIO") || isMedia(line, type: "SUBTITLES") {
        continue // per-quality copy of a keeper
      } else if line.hasPrefix("#EXT-X-STREAM-INF:") {
        var line = line
        let attrs = attributes(in: line)
        if let unifiedGroupID = audio.unifiedGroupID,
           let group = attrs["AUDIO"],
           audio.groupIDs.contains(group) {
          line = replaceAttribute("AUDIO", with: unifiedGroupID, in: line)
        }
        if let unifiedGroupID = subtitles.unifiedGroupID,
           let group = attrs["SUBTITLES"],
           subtitles.groupIDs.contains(group) {
          line = replaceAttribute("SUBTITLES", with: unifiedGroupID, in: line)
        }
        out.append(line)
      } else {
        out.append(line)
      }
    }
    return absolutize(out, baseURL: baseURL).joined(separator: "\n")
  }

  /// The light rewrite (`FeatureFlags.namesStreamAudioTracks`): every audio `NAME=` becomes
  /// the API row's menu label — «Русский ∙ Многоголосый, LostFilm ∙ 5.1» instead of «02.
  /// Многоголосый. LostFilm (RUS) AC3» — and `DEFAULT=YES` (and `AUTOSELECT=YES`) goes, because AVKit names a
  /// default rendition by its language alone (piratic-watch docs/player-app/providers/kinopub/hls.md); which dub
  /// plays is `TrackResolver`'s pick at readyToPlay anyway. Nothing else changes: groups,
  /// URIs, order, subtitles stay the CDN's — AVFoundation merges the per-quality copies by
  /// itself as long as each copy keeps one name, and every copy of a row gets the same one.
  ///
  /// All or nothing: unless every rendition pairs with an API row (`AudioRenditions.pairing`,
  /// the CDN's leading number), the master is passed through untouched, so the player never
  /// sees a menu that is half ours and half the CDN's. Measured on Sasha's Mac (2026-12-15,
  /// 15 KB master, 5 dubs × 4 groups): ~1 ms.
  static func renamingAudio(_ playlist: String, tracks: [AudioTrackInfo]) -> String? {
    renamingAudioRows(playlist, tracks: tracks)?.playlist
  }

  /// `renamingAudio`, and the rows the names were made from: the API's, or — when this
  /// master's numbers name rows in other languages (`AudioRenditions.numbersContradictLanguage`)
  /// — the rows its own `NN. Kind. Studio (LANG)` names describe. kino.pub re-uploads a
  /// fresh episode's audio, and a links refresh brings the new master while the rows stay
  /// the old ones: the English original was named «Russian ∙ 18+» (Sasha's iPad,
  /// 2026-12-21, Dexter: Resurrection S2E8, after the stream reloaded from the background).
  static func renamingAudioRows(_ playlist: String,
                                tracks: [AudioTrackInfo])
  -> (playlist: String, rows: [AudioTrackInfo], localizedNames: [String: [String: String]])? {
    guard !tracks.isEmpty else { return nil }
    var lines = playlist.components(separatedBy: "\n")
    let audio = lines.indices.filter { isMedia(lines[$0], type: "AUDIO") }
    guard !audio.isEmpty else { return nil }
    let renditions = audio.map { ManifestAudioRendition(attributes(in: lines[$0])) }
    var rows = tracks
    var paired = AudioRenditions.pairing(renditions, apiTracks: tracks, naming: .asDelivered)
    if AudioRenditions.numbersContradictLanguage(renditions, apiTracks: tracks) {
      let own = AudioRenditions.ownRows(of: renditions)
      // The CDN's names say nothing of channels. kino.pub's masters carry no `CHANNELS`
      // today (piratic-watch docs/player-app/providers/kinopub/hls.md), so «5.1» is lost on this fallback unless one
      // ever does; the rows read again with the links (`PlayerManager`) keep it.
      var channelsByName: [String: Int] = [:]
      for index in audio {
        let attrs = attributes(in: lines[index])
        if let name = attrs["NAME"], let count = attrs["CHANNELS"].flatMap({ Int($0.prefix(while: \.isNumber)) }) {
          channelsByName[name] = channelsByName[name] ?? count
        }
      }
      let withChannels = { (row: AudioTrackInfo, name: String) -> AudioTrackInfo in
        guard let count = channelsByName[name], count != row.channels else { return row }
        return AudioTrackInfo(lang: row.lang, typeId: row.typeId, typeTitle: row.typeTitle,
                              typeShortTitle: row.typeShortTitle, authorTitle: row.authorTitle,
                              channels: count, codec: row.codec, index: row.index,
                              isAudioDescription: row.isAudioDescription)
      }
      var fixed: [Int: AudioTrackInfo] = [:]
      for (rendition, row) in zip(renditions, own.rows) where fixed[row.index] == nil {
        fixed[row.index] = withChannels(row, rendition.renditionName)
      }
      rows = own.menu.map { fixed[$0.index] ?? $0 }
      paired = own.rows.map { fixed[$0.index] ?? $0 }
    }
    let menu = AudioTracks.menuLabels(rows)
    var names: [String] = []
    names.reserveCapacity(audio.count)
    for track in paired {
      guard let track, let position = rows.firstIndex(of: track) else { return nil }
      names.append(menu[position])
    }
    // Every label in each UI language the app speaks, keyed by the NAME it goes with
    // (`HLSRenditionNames`): AVKit shows a rendition's NAME only when its language is the
    // UI's — three bare «Russian» rows on an English iPad (Sasha, 2026-12-21).
    var localized: [String: [String: String]] = [:]
    for language in HLSRenditionNames.languages {
      let inLanguage = AudioTracks.menuLabels(rows, inLanguage: language)
      for (position, name) in menu.enumerated() {
        localized[name, default: [:]][language] = inLanguage[position]
      }
    }
    for (index, line) in zip(audio, names) {
      var renamed = setDefault(replaceName(in: lines[index], with: line), isDefault: false)
      // AUTOSELECT=YES hides the name the same way (main-program content: language only).
      // kino.pub writes none today; the resolver picks the dub either way.
      renamed = renamed.replacingOccurrences(of: "AUTOSELECT=YES", with: "AUTOSELECT=NO")
      lines[index] = renamed
    }
    return (lines.joined(separator: "\n"), rows, localized)
  }

  /// The subtitle half of the light rewrite: each subtitle rendition named and tagged by
  /// `SubtitleTracks.menuNames`, group by group. Nothing else changes. `nil` when the master
  /// has no subtitle renditions.
  static func renamingSubtitles(_ playlist: String) -> String? {
    var lines = playlist.components(separatedBy: "\n")
    let subtitles = lines.indices.filter { isMedia(lines[$0], type: "SUBTITLES") }
    guard !subtitles.isEmpty else { return nil }
    var groups: [String: [Int]] = [:]
    var order: [String] = []
    for index in subtitles {
      let group = attributes(in: lines[index])["GROUP-ID"] ?? ""
      if groups[group] == nil { order.append(group) }
      groups[group, default: []].append(index)
    }
    for group in order {
      let indices = groups[group] ?? []
      let renditions = indices.map { index in
        let attrs = attributes(in: lines[index])
        return (name: attrs["NAME"] ?? "", language: attrs["LANGUAGE"] ?? "", forced: attrs["FORCED"] == "YES")
      }
      for (index, named) in zip(indices, SubtitleTracks.menuNames(renditions)) {
        var line = replaceName(in: lines[index], with: named.name)
        if !named.language.isEmpty {
          line = replaceAttribute("LANGUAGE", with: named.language, in: line)
        }
        lines[index] = line
      }
    }
    return lines.joined(separator: "\n")
  }

  /// Keep the first occurrence of each distinct NAME *across* groups — a repeat under
  /// another GROUP-ID is the per-quality copy of the same track. A repeated name
  /// within one group is NOT a copy: the CDN left two dubs unnamed, and the API match
  /// below gives each its real one (LostFilm next to Red Head Sound, say). A literal
  /// repeat — same NAME, same URI — is a duplicate wherever it sits. All survivors
  /// move into one group.
  private static func collapse(_ indices: [Int],
                               in lines: [String]) -> (keepers: [Int],
                                                       keeperAttrs: [[String: String]],
                                                       groupIDs: Set<String>,
                                                       unifiedGroupID: String?) {
    var keepers: [Int] = []
    var keeperAttrs: [[String: String]] = []
    var groupIDs: Set<String> = []
    var unifiedGroupID: String?
    for index in indices {
      let attrs = attributes(in: lines[index])
      if unifiedGroupID == nil { unifiedGroupID = attrs["GROUP-ID"] }
      if let group = attrs["GROUP-ID"] { groupIDs.insert(group) }
      let name = attrs["NAME"] ?? ""
      let isCopy = !name.isEmpty && keeperAttrs.contains { keeper in
        keeper["NAME"] == name
          && (keeper["GROUP-ID"] != attrs["GROUP-ID"] || keeper["URI"] == attrs["URI"])
      }
      if name.isEmpty || !isCopy {
        keepers.append(index)
        keeperAttrs.append(attrs)
      }
    }
    return (keepers, keeperAttrs, groupIDs, unifiedGroupID)
  }

  // MARK: - Track matching

  /// Matches surviving renditions to API tracks the way the player does when it gets the
  /// CDN's master untouched — `AudioRenditions.pairing(…, naming: .asDelivered)`: the
  /// leading number first ("01. …" ↔ `AudioTrackInfo.index` 1), then language in the
  /// site's own listing order. One set of rules for both. An unmatched survivor keeps its
  /// CDN name — "01. Многоголосый. Rezka (RUS)" says more than a bare language row.
  private static func labelsForKeepers(_ attrs: [[String: String]],
                                       tracks: [AudioTrackInfo]) -> (labels: [String], matched: [AudioTrackInfo?]) {
    let matched = AudioRenditions.pairing(attrs.map(ManifestAudioRendition.init),
                                          apiTracks: tracks,
                                          naming: .asDelivered)
    let menu = AudioTracks.menuLabels(tracks)
    let labels: [String] = attrs.enumerated().map { index, attr in
      if let track = matched[index], let position = tracks.firstIndex(of: track) { return menu[position] }
      if let name = attr["NAME"], !name.isEmpty { return name }
      if let language = attr["LANGUAGE"], !language.isEmpty { return LanguageNames.name(for: language) }
      return "Audio"
    }
    return (AudioTracks.uniquedHLSLabels(labels), matched)
  }

  /// An `#EXT-X-MEDIA:TYPE=AUDIO` line's attributes, seen the way `AudioRenditions` reads
  /// an `AVMediaSelectionOption`.
  private struct ManifestAudioRendition: AudioRendition {
    let renditionName: String
    let renditionLanguageCode: String
    let describesVideoForAccessibility: Bool

    init(_ attrs: [String: String]) {
      renditionName = attrs["NAME"] ?? ""
      renditionLanguageCode = attrs["LANGUAGE"] ?? ""
      describesVideoForAccessibility = (attrs["CHARACTERISTICS"] ?? "")
        .contains("public.accessibility.describes-video")
    }
  }

  // MARK: - DEFAULT pick

  private static func bestKeeper(matched: [AudioTrackInfo?], preferredLanguages: [String]) -> Int? {
    var bestIndex: Int?
    var bestKey: AudioTracks.SortKey?
    for (index, track) in matched.enumerated() {
      guard let track else { continue }
      let key = AudioTracks.sortKey(for: track, preferredLanguages: preferredLanguages)
      if bestKey == nil || key < bestKey! {
        bestKey = key
        bestIndex = index
      }
    }
    // No API match at all: the survivors kept their own DEFAULT flags, and the CDN's
    // pick beats a guess.
    return bestIndex
  }

  /// Subtitle labels: the API's subtitle list carries no titles to match against, so the
  /// name is the language itself, the forced kind spelled out, duplicates numbered —
  /// "Русский", "Русский ∙ 2", "Русский (Forced)". A rendition without a LANGUAGE keeps
  /// its CDN name rather than losing it.
  private static func subtitleLabels(for attrs: [[String: String]]) -> [String] {
    let labels: [String] = attrs.map { attr in
      let language = LanguageNames.name(for: attr["LANGUAGE"] ?? "")
      let base = language.isEmpty ? (attr["NAME"] ?? "Subtitles") : language
      guard attr["FORCED"] == "YES" else { return base }
      return "\(base) (\("Forced".localized))"
    }
    return AudioTracks.uniquedHLSLabels(labels)
  }

  // MARK: - Line surgery

  private static func isMedia(_ line: String, type: String) -> Bool {
    attributes(in: line)["TYPE"] == type
  }

  /// Attribute dictionary of an `#EXT-X-MEDIA:` or `#EXT-X-STREAM-INF:` line —
  /// empty for anything else.
  private static func attributes(in line: String) -> [String: String] {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    for prefix in ["#EXT-X-MEDIA:", "#EXT-X-STREAM-INF:"] {
      if trimmed.hasPrefix(prefix) {
        return HLSManifestParser.attributes(in: String(trimmed.dropFirst(prefix.count)))
      }
    }
    return [:]
  }

  private static func replaceAttribute(_ key: String, with value: String, in line: String) -> String {
    if let range = line.range(of: "\(key)=\"[^\"]*\"", options: .regularExpression) {
      return line.replacingCharacters(in: range, with: "\(key)=\"\(value)\"")
    }
    return line
  }

  static func replaceName(in line: String, with name: String) -> String {
    let escaped = name
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
    if let range = line.range(of: #"NAME="[^"]*""#, options: .regularExpression) {
      return line.replacingCharacters(in: range, with: "NAME=\"\(escaped)\"")
    }
    if let typeRange = line.range(of: "TYPE=AUDIO") {
      var out = line
      out.insert(contentsOf: ",NAME=\"\(escaped)\"", at: typeRange.upperBound)
      return out
    }
    return line + ",NAME=\"\(escaped)\""
  }

  static func setDefault(_ line: String, isDefault: Bool) -> String {
    let value = isDefault ? "YES" : "NO"
    if let range = line.range(of: #"DEFAULT=(YES|NO)"#, options: .regularExpression) {
      return line.replacingCharacters(in: range, with: "DEFAULT=\(value)")
    }
    return line + ",DEFAULT=\(value)"
  }

  /// Relative URIs made absolute and nothing else: what a master served from memory needs
  /// when the relabel is off and only external subtitles are added.
  static func absolutized(_ playlist: String, baseURL: URL) -> String {
    absolutize(playlist.split(separator: "\n", omittingEmptySubsequences: false).map(String.init),
               baseURL: baseURL).joined(separator: "\n")
  }

  private static func absolutize(_ lines: [String], baseURL: URL) -> [String] {
    var previousWasStreamInf = false
    return lines.map { line in
      defer {
        previousWasStreamInf = line.trimmingCharacters(in: .whitespaces).hasPrefix("#EXT-X-STREAM-INF:")
      }

      if previousWasStreamInf, !line.isEmpty, !line.hasPrefix("#") {
        return absoluteURL(line, base: baseURL)
      }
      if line.contains("URI=\"") {
        return replaceURI(in: line, base: baseURL)
      }
      return line
    }
  }

  private static func replaceURI(in line: String, base: URL) -> String {
    guard let regex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#) else { return line }
    let ns = line as NSString
    guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
          match.numberOfRanges > 1,
          let uriRange = Range(match.range(at: 1), in: line) else { return line }
    let uri = String(line[uriRange])
    return line.replacingCharacters(in: uriRange, with: absoluteURL(uri, base: base))
  }

  private static func absoluteURL(_ string: String, base: URL) -> String {
    if let url = URL(string: string), url.scheme != nil { return url.absoluteString }
    return URL(string: string, relativeTo: base)?.absoluteString ?? string
  }

}

/// Feeds AVPlayer the relabeled master playlist without ever gating playback on it.
///
/// The player is pointed at the master URL with a custom scheme, which routes the
/// request here; the loader fetches the real playlist, relabels the audio and subtitle
/// names, and answers from memory. Everything inside the playlist is absolute `https`,
/// so all child playlists and segments load straight from the CDN — this delegate sees
/// exactly one request. A payload that can't be rewritten is passed through untouched
/// (worst case the pickers show the CDN's plain names), and a fetch failure fails the
/// player item so the screen shows an error instead of an endless spinner.
final class HLSMasterResourceLoader: NSObject, AVAssetResourceLoaderDelegate, Sendable {

  static let scheme = "piratic-hls"

  private let remote: URL
  private let tracks: [AudioTrackInfo]
  private let session: URLSession
  private let userAgent: String?
  /// Replaces the audio relabel for a master that is not kino.pub's (YouTube's codec filter).
  private let transform: (@Sendable (String, URL) -> String)?
  /// What this loader does to the master's tracks (`Relabel`).
  private let relabel: Relabel

  /// How much of the master's track list this loader rewrites.
  enum Relabel: Sendable {
    /// Nothing: the master is only made absolute — it comes through here for the external
    /// subtitles or a concert's chapters.
    case none
    /// Names only (`FeatureFlags.namesStreamAudioTracks`): audio
    /// (`HLSAudioLabeler.renamingAudio`) and subtitles (`renamingSubtitles`).
    case names
    /// The whole old rewrite — rename, collapse, re-default audio and subtitles
    /// (`FeatureFlags.rewritesStreamTrackMenus`, `HLSAudioLabeler.rewrite`).
    case full
  }

  /// The audio menu carries our labels: the light rename went through (it is all or
  /// nothing), or the full rewrite ran. How the player reads the menu back
  /// (`AudioRenditions.Naming`) depends on it.
  var audioRelabeled: Bool { renamed.withLock { $0 } }

  private let renamed = Mutex(false)

  /// The rows the audio names were made from, when they went through: the API's, or the
  /// master's own when those were another upload's (`HLSAudioLabeler.renamingAudioRows`).
  /// The player pairs and remembers by these.
  var audioNamedRows: [AudioTrackInfo]? { namedRows.withLock { $0 } }

  private let namedRows = Mutex<[AudioTrackInfo]?>(nil)
  /// The localized rendition names dictionary the master points at, answered from memory:
  /// one that fails to load takes the whole audio group down with it (-1100, probed on
  /// Sasha's Mac 2026-12-21).
  private let renditionNames = Mutex<HLSRenditionNames?>(nil)
  /// Subtitles from OpenSubtitles / SubDL / SubSource for languages the master lacks; their
  /// playlists and segments are answered by this loader too.
  private let subtitles: ExternalSubtitleInjection?
  func matchesInjectedSubtitle(_ name: String, language: String, token: String) -> Bool {
    guard let subtitles, subtitles.token == token else { return false }
    return subtitles.matches(name, language: language)
  }
  /// A concert's songs as the stream's chapters (iPhone, iPad, Mac); their JSON is answered
  /// by this loader too.
  private let chapters: HLSChapters?

  /// The master this loader serves names chapters: load them before the item is made.
  var carriesChapters: Bool { chapters != nil }

  init(remote: URL, tracks: [AudioTrackInfo], userAgent: String? = nil,
       relabel: Relabel = .none, subtitles: ExternalSubtitleInjection? = nil,
       chapters: HLSChapters? = nil, httpHeaders: [String: String] = [:],
       transform: (@Sendable (String, URL) -> String)? = nil) {
    self.remote = remote
    self.chapters = chapters
    self.tracks = tracks
    self.userAgent = userAgent
    self.relabel = relabel
    self.subtitles = subtitles
    self.transform = transform
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    // An overall cap too: a CDN that answers and then trickles never trips the
    // per-request (inactivity) timeout, and the fetch outlives the prepare watchdog.
    configuration.timeoutIntervalForResource = 30
    if !httpHeaders.isEmpty { configuration.httpAdditionalHeaders = httpHeaders }
    self.session = URLSession(configuration: configuration)
  }

  /// The master URL with our scheme swapped in, so AVPlayer routes its request here.
  static func maskedURL(for remote: URL) -> URL? {
    var components = URLComponents(url: remote, resolvingAgainstBaseURL: false)
    components?.scheme = scheme
    return components?.url
  }

  func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
                      shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
    Task { [weak self] in
      await self?.serve(loadingRequest)
    }
    return true
  }

  private func serve(_ request: AVAssetResourceLoadingRequest) async {
    if let chapters, let url = request.request.url, chapters.handles(url) {
      Self.respond(request, with: chapters.json, contentType: "public.json")
      Logger.app.debug("HLS chapters served: \(chapters.chapters.count)")
      return
    }
    if let url = request.request.url, url.host() == HLSRenditionNames.host {
      let names = renditionNames.withLock { $0 }
      Self.respond(request, with: names?.json ?? Data("{}".utf8), contentType: "public.json")
      return
    }
    if let subtitles, let url = request.request.url, subtitles.handles(url) {
      if url.pathExtension == "vtt" {
        // AVPlayer takes a segment only from a real URL.
        guard let segment = await subtitles.segment(for: url) else {
          request.finishLoading(with: URLError(.cannotConnectToHost))
          return
        }
        request.redirect = URLRequest(url: segment)
        request.response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": segment.absoluteString])
        request.finishLoading()
        return
      }
      let (body, type) = await subtitles.response(for: url)
      Self.respond(request, with: body, contentType: type)
      return
    }
    // Both ends are logged: a hung load is otherwise indistinguishable from a slow one
    // in the diagnostics log — the prepare watchdog fires with no trace of where it stopped.
    Logger.app.debug("HLS master fetch started: \(self.remote.lastPathComponent)")
    do {
      var fetch = URLRequest(url: remote)
      if let userAgent { fetch.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
      var data: Data
      // Lampac's links answer with a redirect: what the playlist names is relative to where
      // it came from.
      var base: URL
      if StreamMasterStore.isMaster(remote), AppContext.apiHosts.hosts.contains(where: { $0.url.host == remote.host }) {
        // Кинопаб's own: mostly here before the press, and asked at its other addresses when
        // this one is silent.
        let asked = Date()
        let master = try await MediaLinksResolver.masters.master(at: remote)
        (data, base) = (master.data, master.base)
        let waited = String(format: "%.2f", Date().timeIntervalSince(asked))
        Logger.app.notice("play timing: master after \(waited, privacy: .public)s from \(base.host ?? "-", privacy: .public)")
      } else {
        let (body, response) = try await session.data(for: fetch)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
          Logger.app.error("HLS master answered HTTP \(http.statusCode)")
          // A refusal is told apart from a broken host: the player asks for fresh links then.
          throw URLError([403, 410].contains(http.statusCode) ? .noPermissionsToReadFile : .badServerResponse)
        }
        (data, base) = (body, response.url ?? remote)
      }
      if SingleVoiceStream.isLink(remote), !tracks.isEmpty {
        (data, base) = try await listingEveryDub(data, base: base)
      }
      var body = relabeledIfPossible(data, base: base)
      // A source may give one quality's playlist and no master (Lampac): it gets a master of
      // its own, because subtitles can only be listed in one.
      if subtitles != nil, let text = String(data: data, encoding: .utf8), HLSMasterResourceLoader.isMediaPlaylist(text) {
        body = Data(HLSMasterResourceLoader.master(around: remote).utf8)
      }
      if let subtitles, let text = String(data: body, encoding: .utf8), text.contains("#EXT-X-STREAM-INF") {
        body = Data(await subtitles.augment(text, baseURL: base, session: session).utf8)
      }
      let subtitleNames = subtitles?.localizedNames ?? [:]
      let names = renditionNames.withLock { stored -> HLSRenditionNames? in
        guard !subtitleNames.isEmpty else { return stored }
        let combined = (stored?.names ?? [:]).merging(subtitleNames) { current, _ in current }
        let result = HLSRenditionNames(names: combined)
        stored = result
        return result
      }
      if let names, let text = String(data: body, encoding: .utf8) {
        body = Data(names.augment(text).utf8)
      }
      if let chapters, let text = String(data: body, encoding: .utf8), text.contains("#EXT-X-STREAM-INF") {
        body = Data(chapters.augment(text).utf8)
      }
      request.contentInformationRequest?.contentType = "public.m3u8-playlist"
      request.contentInformationRequest?.contentLength = Int64(body.count)
      request.contentInformationRequest?.isByteRangeAccessSupported = false
      request.dataRequest?.respond(with: body)
      request.finishLoading()
      Logger.app.debug("HLS master served: \(body.count) bytes")
    } catch {
      Logger.app.error("HLS master fetch failed, failing the item: \(error.localizedDescription)")
      recordFailure("master fetch failed: \(error.localizedDescription)")
      request.finishLoading(with: error)
    }
  }

  /// Кинопаб's one-dub master with all its dubs in the menu (`SingleVoiceStream`). One without
  /// sound was asked for by a row the file doesn't have (a re-upload): the first dub then, as
  /// it is, because the other rows can't be trusted either.
  private func listingEveryDub(_ data: Data, base: URL) async throws -> (Data, URL) {
    guard let text = String(data: data, encoding: .utf8), text.contains("#EXT-X-STREAM-INF") else { return (data, base) }
    guard SingleVoiceStream.hasSound(text) else {
      Logger.app.error("tracks · one-dub link: this number has no sound, taking the first dub")
      let (first, response) = try await session.data(from: SingleVoiceStream.link(remote, audio: 1))
      if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw URLError(.badServerResponse)
      }
      return (first, response.url ?? remote)
    }
    guard let full = SingleVoiceStream.master(text, listing: tracks) else { return (data, base) }
    Logger.app.notice("tracks · one-dub link: \(self.tracks.count) dubs listed")
    return (Data(full.utf8), base)
  }

  /// Why this loader failed the item, if it did. A custom-scheme asset has no fallback of
  /// its own, so the player reads this, says it in the log and retries on the plain URL
  /// (`PlayerManager.fallBackWithoutMasterRewrite`) — the idea is Rivulet's
  /// `HLSManifestEnricher`, which does the same for its Plex master.
  var lastFailure: String? { failure.withLock { $0 } }

  private let failure = Mutex<String?>(nil)

  private func recordFailure(_ reason: String) {
    failure.withLock { $0 = reason }
  }

  static func isMediaPlaylist(_ text: String) -> Bool {
    text.contains("#EXTM3U") && text.contains("#EXTINF:") && !text.contains("#EXT-X-STREAM-INF")
  }

  /// A one-variant master. The bandwidth is a formality: there is nothing to switch to.
  static func master(around playlist: URL) -> String {
    "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5000000\n\(playlist.absoluteString)\n"
  }

  private func relabeledIfPossible(_ data: Data, base: URL) -> Data {
    // No API tracks is not a pass-through: the per-quality group collapse below is
    // what keeps the system Audio picker from listing every track three times.
    guard let text = String(data: data, encoding: .utf8),
          text.contains("#EXTM3U") else { return data }
    if let transform { return Data(transform(text, base).utf8) }
    switch relabel {
    case .none:
      return Data(HLSAudioLabeler.absolutized(text, baseURL: base).utf8)
    case .names:
      let result = HLSAudioLabeler.renamingAudioRows(text, tracks: tracks)
      self.renamed.withLock { $0 = result != nil }
      self.namedRows.withLock { $0 = result?.rows }
      if result == nil {
        Logger.app.info("tracks · audio names left as delivered: not every rendition pairs with an API row")
      } else if result?.rows != tracks {
        Logger.app.notice("tracks · audio rows from the master's own names: the API's rows are another upload's")
      }
      if let localized = result?.localizedNames, !localized.isEmpty {
        renditionNames.withLock { $0 = HLSRenditionNames(names: localized) }
      }
      let named = result?.playlist ?? text
      let subtitled = HLSAudioLabeler.renamingSubtitles(named) ?? named
      return Data(HLSAudioLabeler.absolutized(subtitled, baseURL: base).utf8)
    case .full:
      self.renamed.withLock { $0 = true }
      return Data(HLSAudioLabeler.rewrite(text, baseURL: base, tracks: tracks).utf8)
    }
  }

  /// A whole small file, or the byte range AVFoundation asked for.
  private static func respond(_ request: AVAssetResourceLoadingRequest, with body: Data, contentType: String) {
    request.contentInformationRequest?.contentType = contentType
    request.contentInformationRequest?.contentLength = Int64(body.count)
    request.contentInformationRequest?.isByteRangeAccessSupported = true
    if let dataRequest = request.dataRequest {
      let start = min(Int(dataRequest.requestedOffset), body.count)
      let end = dataRequest.requestsAllDataToEndOfResource
        ? body.count : start + min(body.count - start, max(0, dataRequest.requestedLength))
      dataRequest.respond(with: body.subdata(in: start..<end))
    }
    request.finishLoading()
  }
}

/// A concert's songs as the stream's own chapters on iPhone, iPad and the Mac — the list
/// button next to Subtitles and Audio in the system player (Apple TV app's Chapters;
/// Sasha, 2026-12-06: «такие категории для chapters… песни в концерте»).
///
/// Why through the master: `AVPlayerItem.navigationMarkerGroups` is tvOS only (tvOS sets
/// it, `PlayerManager.applySetlistChapters`). Elsewhere AVKit draws the chapters an asset
/// carries itself, and an HLS stream carries them as Apple's JSON chapters: a
/// `#EXT-X-SESSION-DATA:DATA-ID="com.apple.hls.chapters"` line in the master pointing at a
/// JSON list (HLS Authoring Specification for Apple devices). `HLSMasterResourceLoader`
/// adds that line and answers the JSON from memory on its own scheme; the pictures are
/// kino.pub's frames at each song (`KinoPubFrame`), loaded by AVKit straight from the CDN.
struct HLSChapters: Sendable {
  struct Chapter: Sendable, Hashable {
    let title: String
    let start: TimeInterval
    let image: URL?
  }

  static let dataID = "com.apple.hls.chapters"
  static let host = "chapters"
  /// The frame asked of the CDN, 16:9 — about the Apple TV app's chapter thumbnails at 2×.
  static let imageWidth = 480
  static let imageHeight = 270

  let chapters: [Chapter]
  private let token = UUID().uuidString

  init?(chapters: [Chapter]) {
    guard chapters.count >= 2 else { return nil }
    self.chapters = chapters
  }

  var url: URL { URL(string: "\(HLSMasterResourceLoader.scheme)://\(Self.host)/\(token).json")! }

  func handles(_ url: URL) -> Bool {
    url.host() == Self.host && url.lastPathComponent == "\(token).json"
  }

  /// The master with the chapters line after `#EXTM3U`. A master that already names its
  /// own chapters keeps them.
  func augment(_ master: String) -> String {
    guard !master.contains(Self.dataID) else { return master }
    var lines = master.components(separatedBy: "\n")
    guard let head = lines.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) else { return master }
    lines.insert("#EXT-X-SESSION-DATA:DATA-ID=\"\(Self.dataID)\",URI=\"\(url.absoluteString)\"", at: head + 1)
    return lines.joined(separator: "\n")
  }

  /// The JSON list. Each title goes under `und` and the viewer's own languages too, so
  /// AVKit's best-matching-language pick finds it whatever it asks for.
  var json: Data {
    let languages = Self.titleLanguages
    let entries = chapters.enumerated().map { index, chapter in
      Entry(chapter: index + 1,
            startTime: chapter.start,
            titles: languages.map { Entry.Title(language: $0, title: chapter.title) },
            images: chapter.image.map {
              [Entry.Image(imageCategory: "chapter", pixelWidth: Self.imageWidth,
                           pixelHeight: Self.imageHeight, url: $0.absoluteString)]
            })
    }
    return (try? JSONEncoder().encode(entries)) ?? Data("[]".utf8)
  }

  private static var titleLanguages: [String] {
    var languages = ["und"]
    for identifier in Locale.preferredLanguages.prefix(2) + ["en"] {
      guard let code = Locale(identifier: identifier).language.languageCode?.identifier,
            !languages.contains(code) else { continue }
      languages.append(code)
    }
    return languages
  }

  private struct Entry: Encodable {
    struct Title: Encodable {
      let language: String
      let title: String
    }

    struct Image: Encodable {
      let imageCategory: String
      let pixelWidth: Int
      let pixelHeight: Int
      let url: String

      enum CodingKeys: String, CodingKey {
        case imageCategory = "image-category"
        case pixelWidth = "pixel-width"
        case pixelHeight = "pixel-height"
        case url
      }
    }

    let chapter: Int
    let startTime: TimeInterval
    let titles: [Title]
    let images: [Image]?

    enum CodingKeys: String, CodingKey {
      case chapter
      case startTime = "start-time"
      case titles, images
    }
  }
}

/// **Rendition names in each UI language** — the HLS localized rendition names dictionary
/// (draft-pantos-hls-rfc8216bis, Appendix E.1): `#EXT-X-SESSION-DATA` with DATA-ID
/// `_hls.localized-rendition-names` pointing at JSON `{NAME: {language: name}}`. AVKit
/// otherwise names a rendition in another language than the UI's by its language alone,
/// so every Russian dub read «Russian» on an English iPad (Sasha, 2026-12-21). Probed on
/// macOS 27.4, iOS 27.3, tvOS 27.3 and 26.5: with it, «Russian ∙ Rezka», «Russian ∙ 18+».
/// The system still adds its own «AD» (Appendix E.3).
struct HLSRenditionNames: Sendable {
  static let dataID = "_hls.localized-rendition-names"
  static let host = "rendition-names"
  /// The languages the app's own strings are in.
  static let languages = ["en", "ru"]

  let names: [String: [String: String]]
  private let token = UUID().uuidString

  var url: URL { URL(string: "\(HLSMasterResourceLoader.scheme)://\(Self.host)/\(token).json")! }

  /// The master with the dictionary line after `#EXTM3U`; one of the master's own stays.
  func augment(_ master: String) -> String {
    guard !master.contains(Self.dataID) else { return master }
    var lines = master.components(separatedBy: "\n")
    guard let head = lines.firstIndex(where: { $0.hasPrefix("#EXTM3U") }) else { return master }
    lines.insert("#EXT-X-SESSION-DATA:DATA-ID=\"\(Self.dataID)\",URI=\"\(url.absoluteString)\"", at: head + 1)
    return lines.joined(separator: "\n")
  }

  var json: Data {
    (try? JSONSerialization.data(withJSONObject: names, options: [.sortedKeys])) ?? Data("{}".utf8)
  }
}
