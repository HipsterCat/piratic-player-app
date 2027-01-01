//
//  ArtworkSizes.swift
//  PiraticUI
//
//  One picture, many addresses. The search drop-down asks for a title's poster 92 pixels wide
//  and the results beside it for the card's width; a result TMDB found names the title by its
//  TMDB id and Кинопаб's row by its own. To the image cache those are different pictures, so on
//  a slow line a row stood grey next to its own poster (Sasha, 2027-01-01). This says which
//  addresses are one picture, and tells a waiting view when another size of its picture is in.
//

import Foundation
import Nuke
import Synchronization

public enum ArtworkSizes {
  // MARK: - Which picture

  /// The picture an address names, whatever its size. Nil for an address that has no sizes, and
  /// for a marked one: a spoiler's still must not come up unblurred from another view's copy.
  static func picture(of url: URL) -> String? {
    guard url.fragment == nil else { return nil }
    let parts = url.path.split(separator: "/")
    if parts.first == "img", parts.count > 2, parts[1] != "logo" {
      return WorkerArtwork.anySizeID(for: WorkerArtwork.daily(url))
    }
    // `/t/p/w342/abc.jpg`, TMDB's own or through the worker.
    if parts.count >= 4, parts[parts.count - 4] == "t", parts[parts.count - 3] == "p" {
      return "tmdb/\(parts[parts.count - 1])"
    }
    // Кинопаб's `/poster/item/medium/129352.jpg`. Its `wide` is another picture.
    if parts.count >= 3, parts[parts.count - 3] == "item", ["small", "medium", "big"].contains(parts[parts.count - 2]) {
      return "kinopub/\(parts[parts.count - 1])"
    }
    return nil
  }

  /// `url`'s picture, and the title's one by its other id.
  static func pictures(of url: URL) -> [String] {
    [picture(of: url), otherAddress(of: url).flatMap(picture(of:))].compactMap(\.self)
  }

  // MARK: - One title, two ids

  private struct Twins: Sendable {
    var kinopub: [String: Int] = [:]
    var tmdb: [Int: String] = [:]
  }

  private static let twins = Mutex(Twins())

  /// `key` (`movie/603`) and Кинопаб's card `id` are one title. The worker answers both routes
  /// with one file.
  public static func noteSameTitle(tmdb key: String, kinopub id: Int) {
    guard id > 0 else { return }
    twins.withLock {
      $0.kinopub[key] = id
      $0.tmdb[id] = key
    }
  }

  /// The same picture by the title's other id, as a view that knows the title so would ask for
  /// it. Nil while the other id is not known.
  static func otherAddress(of url: URL) -> URL? {
    guard url.fragment == nil, let title = WorkerArtwork.titleID(of: url) else { return nil }
    let parts = url.path.split(separator: "/").map(String.init)
    let route: String? = twins.withLock { twins in
      title > 0 ? twins.tmdb[title].map { "tmdb/\($0)" }
        : twins.kinopub[parts.suffix(2).joined(separator: "/")].map { "kinopub/\($0)" }
    }
    guard let route, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
    components.path = "/img/\(parts[1])/by/\(route)"
    // The edit token is the title's under that id.
    var query = (components.queryItems ?? []).filter { $0.name != "edit" }
    if let other = components.url.flatMap(WorkerArtwork.titleID(of:)),
       let revision = CoverArtwork.revision(forTitle: other) {
      query.append(URLQueryItem(name: "edit", value: revision))
    }
    components.queryItems = query.isEmpty ? nil : query
    return components.url
  }

  // MARK: - A size that comes later

  private struct Waiter: Sendable {
    let url: URL
    let pictures: [String]
    let resume: CheckedContinuation<Void, Never>
  }

  private static let waiters = Mutex<[UUID: Waiter]>([:])

  /// The picture of `url` at another size, as soon as some view has loaded it. Nil when
  /// cancelled, or for a picture that has no other sizes.
  static func next(of url: URL) async -> PlatformImage? {
    let pictures = pictures(of: url)
    guard !pictures.isEmpty else { return nil }
    while !Task.isCancelled {
      let id = UUID()
      await withTaskCancellationHandler {
        await withCheckedContinuation { continuation in
          waiters.withLock { $0[id] = Waiter(url: url, pictures: pictures, resume: continuation) }
          // Come, or cancelled, before the wait was written down.
          if Task.isCancelled || Artwork.standIn(for: url) != nil { end([id]) }
        }
      } onCancel: {
        end([id])
      }
      if Task.isCancelled { return nil }
      if let image = Artwork.standIn(for: url) { return image }
    }
    return nil
  }

  /// `url` is decoded and in memory. Its own view takes it by itself.
  static func arrived(_ url: URL) {
    guard waiters.withLock({ !$0.isEmpty }) else { return }
    let pictures = Set(pictures(of: url))
    guard !pictures.isEmpty else { return }
    end(waiters.withLock { waiters in
      waiters.filter { $0.value.url != url && !pictures.isDisjoint(with: $0.value.pictures) }.map(\.key)
    })
  }

  private static func end(_ ids: [UUID]) {
    let ended = waiters.withLock { waiters in ids.compactMap { waiters.removeValue(forKey: $0) } }
    ended.forEach { $0.resume.resume() }
  }
}
