//
//  ArtworkKeptCopy.swift
//  PiraticUI
//
//  One title picture, one file on disk.
//
//  The worker's title routes (`/img/{kind}/by/kinopub/{id}?…`) carry more than the picture's
//  name: the day (`d`), the ids the asking screen happened to know (`imdb`, `kinopoisk`), the
//  title's edit token (`edit`). The disk cache used the whole address as its key, so the same
//  cover was another file every day, another one on a screen that knew no IMDb id, and
//  another one after every worker edit. The copies of the days before lay there unreachable
//  while the picture was downloaded again, and two screens could keep different answers:
//  «Король Фриско» was English in «Сериалы» and Russian in «Подписки» (Sasha, 2026-12-26).
//
//  Now the key is the picture (``WorkerArtwork/cacheID(for:)``), and the copy on disk is
//  drawn at once, however old. Once a day, and when the title's edit token moved, the worker
//  is asked behind it with a `HEAD` whether it still answers with that file; only another
//  file is downloaded, and it takes the old one's place on screen.
//

import Foundation
import Synchronization
import Nuke
import PiraticLogging
import PiraticMetadata

extension WorkerArtwork {
  /// Query items that say how the picture was asked for, not which one it is.
  private static let requestQueryItems: Set<String> = ["d", "art", "imdb", "kinopoisk", "src", "artist"]

  /// `/img/{kind}/by/kinopub/{id}` and, for a title Кинопаб lacks, `/img/{kind}/by/tmdb/{movie|tv}/{id}`:
  /// the routes that answer with whatever the worker picks today.
  static func isTitleRoute(_ url: URL) -> Bool { titleID(of: url) != nil }

  /// The title a route names, as the app numbers it: a TMDB one by its stand-in id
  /// (`ExternalTitle.itemID`), which its edit token is kept under. Nil for any other URL.
  ///
  /// The TMDB route was left out at first: its picture stayed on disk under its whole address
  /// and was never asked about again, so one answer the worker had since corrected was drawn
  /// for good («Рассвет Воут» in English in the bookmarks, Sasha 2026-12-28).
  static func titleID(of url: URL) -> Int? {
    let parts = url.path.split(separator: "/")
    guard parts.count >= 5, parts[0] == "img", parts[2] == "by" else { return nil }
    if parts.count == 5, parts[3] == "kinopub" { return Int(parts[4]) }
    guard parts.count == 6, parts[3] == "tmdb", parts[4] == "movie" || parts[4] == "tv",
          let tmdb = Int(parts[5]) else { return nil }
    return -(1_000_000_000 + tmdb * 2 + (parts[4] == "tv" ? 1 : 0))
  }

  private static func isTMDBRoute(_ url: URL) -> Bool { titleID(of: url).map { $0 < 0 } ?? false }

  /// The cache key of a title picture: kind, title, size, season, episode, language and the
  /// title's edit token. Nil for every other URL, which is its own key.
  static func cacheID(for url: URL) -> String? {
    isTitleRoute(url) ? id(url, dropping: requestQueryItems) : nil
  }

  /// The same picture whatever its edit token: what the kept copy is remembered under.
  static func pictureID(for url: URL) -> String {
    isTitleRoute(url) ? id(url, dropping: requestQueryItems.union(["edit"])) : url.absoluteString
  }

  /// The same picture at any size: its language is one.
  static func languageID(for url: URL) -> String {
    isTitleRoute(url) ? id(url, dropping: requestQueryItems.union(["edit", "w"])) : url.absoluteString
  }

  /// The same file of the worker's at any size, by the same edit.
  static func anySizeID(for url: URL) -> String { id(url, dropping: requestQueryItems.union(["w"])) }

  static func editToken(of url: URL) -> String { value("edit", of: url) ?? "" }

  static func day(_ now: Date = Date()) -> Int {
    Int(now.timeIntervalSince1970 / refreshInterval)
  }

  /// The keys builds before 2026-12-26 kept this request's picture under, newest first: its
  /// address on each day of the last week, with and without the edit token and the ids.
  /// A TMDB route carried no day before 2026-12-28: its one address, last asked who knows when.
  static func formerKeys(of url: URL) -> [(key: String, day: Int)] {
    guard isTitleRoute(url), let today = value("d", of: url).flatMap(Int.init),
          let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [] }
    let forms: [Set<String>] = [[], ["edit"], ["imdb", "kinopoisk"], ["edit", "imdb", "kinopoisk"]]
    if isTMDBRoute(url) {
      var form = components
      form.queryItems = components.queryItems?.filter { $0.name != "d" }
      if form.queryItems?.isEmpty == true { form.queryItems = nil }
      return form.string.map { [($0, 0)] } ?? []
    }
    var seen: Set<String> = []
    return (0...7).flatMap { back in
      forms.compactMap { dropped in
        var form = components
        form.queryItems = components.queryItems?.filter { !dropped.contains($0.name) }.map {
          $0.name == "d" ? URLQueryItem(name: "d", value: String(today - back)) : $0
        }
        guard let key = form.string, seen.insert(key).inserted else { return nil }
        return (key, today - back)
      }
    }
  }

  private static func value(_ name: String, of url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
  }

  private static func id(_ url: URL, dropping dropped: Set<String>) -> String {
    let items = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
      .filter { !dropped.contains($0.name) }
      .map { "\($0.name)=\($0.value ?? "")" }
      .sorted()
    return items.isEmpty ? url.path : "\(url.path)?\(items.joined(separator: "&"))"
  }
}

/// What is known about the copy on disk of one title picture.
struct ArtworkKeptCopy: RawRepresentable, Sendable, Equatable {
  /// The edit token it is kept under (part of its cache key).
  var edit: String
  /// The day the worker last said this is the file.
  var day: Int
  /// The worker's name for the source file (`X-Piratic-File`), empty when it sent none.
  var file: String

  init(edit: String, day: Int, file: String) {
    self.edit = edit
    self.day = day
    self.file = file
  }

  init?(rawValue: String) {
    let parts = rawValue.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 3, let day = Int(parts[1]) else { return nil }
    self.init(edit: parts[0], day: day, file: parts[2])
  }

  var rawValue: String { "\(edit)|\(day)|\(file)" }

  static let fileHeader = "X-Piratic-File"

  /// Whether a `HEAD` answer names the same file: by the worker's name for it, else by its
  /// length. Nil when the answer does not say.
  func isSameFile(name: String?, length: Int64, keptBytes: Int) -> Bool? {
    if let name, !name.isEmpty, !file.isEmpty { return name == file }
    return length > 0 ? length == Int64(keptBytes) : nil
  }
}

extension Artwork {
  /// Posted on the main queue when a title picture on disk gave way to a newer one. The
  /// object is its ``WorkerArtwork/cacheID(for:)``; `userInfo["titleID"]` is the title.
  public static let pictureDidChange = Notification.Name("piratic.artworkPicture")

  /// The worker's name for the source file behind a title picture (`X-Piratic-File`), when
  /// the copy on disk came with one.
  public static func servedFile(of url: URL) -> String? {
    guard let asked = request(url).url, let file = keptCopies.value(for: asked)?.file,
          !file.isEmpty else { return nil }
    return file
  }

  /// Whether `notice` (``pictureDidChange``) is about the picture this URL shows.
  static func isChange(_ notice: Notification, of url: URL) -> Bool {
    guard let id = notice.object as? String else { return false }
    return WorkerArtwork.cacheID(for: WorkerArtwork.daily(url)) == id
  }

  /// Kept in `Caches/` beside the pictures, so the two go together.
  static let keptCopies = ArtworkStampMemo<ArtworkKeptCopy>(
    file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("com.soda.piratic.artwork-copies.json"),
    queueLabel: "com.soda.piratic.artwork-copies",
    limit: 20_000,
    key: { WorkerArtwork.pictureID(for: $0) }
  )

  /// The copy to draw for `url` (as it goes to the network) when nothing is kept under its
  /// own key: the one from before the title's last edit, or one an older build left under a
  /// daily address. It moves to the new key; the check behind it (``ArtworkFreshness``)
  /// replaces it when the worker's file is another one.
  ///
  /// Not after a save on this device (`l…`): that viewer has just picked another picture.
  static func adoptKeptCopy(for url: URL, in cache: DataCache) -> Data? {
    guard WorkerArtwork.isTitleRoute(url) else { return nil }
    let edit = WorkerArtwork.editToken(of: url)
    guard !edit.hasPrefix("l") else { return nil }
    var found: (data: Data, copy: ArtworkKeptCopy, from: URL?)?
    if let copy = keptCopies.value(for: url) {
      guard copy.edit != edit, let old = replacingEdit(of: url, with: copy.edit),
            let key = WorkerArtwork.cacheID(for: old), let data = cache.cachedData(for: key) else { return nil }
      cache.removeData(for: key)
      found = (data, copy, old)
    } else {
      for (key, day) in WorkerArtwork.formerKeys(of: url) where cache.containsData(for: key) {
        if found == nil, let data = cache.cachedData(for: key) {
          // The day before the check is due, whatever day it came: the answer of a request
          // that knew fewer ids may be another file.
          found = (data, ArtworkKeptCopy(edit: edit, day: min(day, WorkerArtwork.day() - 1), file: ""),
                   URL(string: key))
        }
        cache.removeData(for: key)
      }
    }
    guard let (data, foundCopy, from) = found, !data.isEmpty else { return nil }
    var copy = foundCopy
    // Under the new key, but not yet confirmed for this edit.
    if copy.edit != edit { copy = ArtworkKeptCopy(edit: edit, day: 0, file: copy.file) }
    keptCopies.set(copy, for: url)
    if colorsByRequestURL.value(for: url) == nil, let from, let colors = colorsByRequestURL.value(for: from) {
      colorsByRequestURL.set(colors, for: url)
    }
    return data
  }

  private static func replacingEdit(of url: URL, with edit: String) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    components.queryItems = components.queryItems?.filter { $0.name != "edit" }
    if !edit.isEmpty { components.queryItems?.append(URLQueryItem(name: "edit", value: edit)) }
    return components.url
  }
}

/// Asks the worker, behind a picture already drawn from disk, whether it is still the file.
actor ArtworkFreshness {
  static let shared = ArtworkFreshness()

  /// A page of cards must not queue ahead of pictures that are not there at all.
  private static let concurrentChecks = 4
  /// A failed check (no network) is tried again after this long at the earliest.
  private static let retryInterval: TimeInterval = 10 * 60

  private static let asked = Mutex<[String: Date]>([:])

  private var running = 0
  private var waiting: [URL] = []

  /// Checks `url` (as it goes to the network) if its copy was not confirmed today. Cheap: called whenever a picture is about to be drawn.
  ///
  /// A copy nothing is remembered about (the app quit before the note was written) is due too:
  /// it was never asked about again, and nobody knew which file it was. Only one that is on
  /// disk: a picture still to come, or about to be adopted, must not use up its turn here.
  nonisolated static func checkIfDue(_ url: URL, now: Date = Date()) {
    guard let id = WorkerArtwork.cacheID(for: url) else { return }
    if let copy = Artwork.keptCopies.value(for: url) {
      guard copy.day != WorkerArtwork.day(now), copy.edit == WorkerArtwork.editToken(of: url),
            takeTurn(id, now: now) else { return }
      Task(priority: .utility) { await shared.add(url) }
    } else {
      Task(priority: .utility) {
        guard Artwork.diskCache?.containsData(for: id) == true, Artwork.keptCopies.value(for: url) == nil,
              takeTurn(id, now: now) else { return }
        await shared.add(url)
      }
    }
  }

  private nonisolated static func takeTurn(_ id: String, now: Date) -> Bool {
    asked.withLock { asked in
      if let at = asked[id], now.timeIntervalSince(at) < retryInterval { return false }
      asked[id] = now
      return true
    }
  }

  private func add(_ url: URL) {
    waiting.append(url)
    startNext()
  }

  private func startNext() {
    guard running < Self.concurrentChecks, !waiting.isEmpty else { return }
    let url = waiting.removeFirst()
    running += 1
    Task(priority: .utility) {
      await Artwork.checkKeptCopy(at: url)
      running -= 1
      startNext()
    }
  }
}

extension Artwork {
  private static let checkSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.urlCache = nil
    configuration.timeoutIntervalForRequest = requestTimeout
    return URLSession(configuration: configuration)
  }()

  /// One check of the copy on disk of `url`'s picture. A failure leaves it as it is.
  static func checkKeptCopy(at url: URL, session: URLSession? = nil, cache: DataCache? = nil) async {
    guard let cache = cache ?? diskCache, let id = WorkerArtwork.cacheID(for: url),
          let kept = cache.cachedData(for: id) else { return }
    if keptCopies.value(for: url) == nil {
      keptCopies.set(ArtworkKeptCopy(edit: WorkerArtwork.editToken(of: url), day: 0, file: ""), for: url)
    }
    guard let copy = keptCopies.value(for: url), copy.edit == WorkerArtwork.editToken(of: url) else { return }
    let session = session ?? checkSession
    let edit = copy.edit
    func confirm(_ file: String?) {
      // The title may have got a newer edit while this was asked: that copy is the one kept now.
      guard keptCopies.value(for: url)?.edit == edit else { return }
      keptCopies.set(ArtworkKeptCopy(edit: edit, day: WorkerArtwork.day(), file: file ?? ""), for: url)
    }

    var head = URLRequest(url: url)
    head.httpMethod = "HEAD"
    if DebugTrace.artwork { networkLog.debug("check \(url.absoluteString, privacy: .public)") }
    guard let answer = try? await session.data(for: head).1 as? HTTPURLResponse else { return }
    // No such picture today: the one on disk stays, and is asked about again tomorrow.
    if answer.statusCode == 404 || answer.statusCode == 410 { return confirm(copy.file) }
    guard (200..<300).contains(answer.statusCode) else { return }
    let name = answer.value(forHTTPHeaderField: ArtworkKeptCopy.fileHeader)
    if copy.isSameFile(name: name, length: answer.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init) ?? 0,
                       keptBytes: kept.count) == true {
      return confirm(name ?? copy.file)
    }

    if DebugTrace.artwork { networkLog.debug("image \(url.absoluteString, privacy: .public)") }
    guard let (data, response) = try? await session.data(from: url),
          let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
          http.mimeType?.hasPrefix("image/") == true, !data.isEmpty else { return }
    confirm(http.value(forHTTPHeaderField: ArtworkKeptCopy.fileHeader) ?? name)
    guard data != kept else { return }
    cache.storeData(data, for: id)
    noteStamps(of: http, for: url)
    dropDecoded(id)
    let titleID = WorkerArtwork.titleID(of: url)
    await MainActor.run {
      NotificationCenter.default.post(name: pictureDidChange, object: id,
                                      userInfo: titleID.map { ["titleID": $0] })
    }
  }
}
