//
//  TitleLogoSession.swift
//  PiraticUI
//
//  One state machine for every title-logo slot (SwiftUI hero, UIKit banner).
//  The lettered name waits until a miss is confirmed; a pending metadata lookup
//  does not time out into text, so a late URL cannot swap text → logo.
//

import Combine
import Foundation
import PiraticMetadata
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Loads a title-logo image. ``ArtworkTitleLogoImages`` is the production source;
/// tests inject a stand-in.
#if os(macOS)
typealias TitleLogoImage = NSImage
#else
typealias TitleLogoImage = UIImage
#endif

struct TitleLogoImageLoad: Sendable {
  let image: TitleLogoImage
  let deliveredLanguage: WorkerArtworkLanguageTag?
}

protocol TitleLogoImageLoading: Sendable {
  func cachedImage(for url: URL) -> TitleLogoImage?
  func deliveredLanguage(for url: URL) -> WorkerArtworkLanguageTag?
  func load(for url: URL) async throws -> TitleLogoImageLoad
}

struct ArtworkTitleLogoImages: TitleLogoImageLoading {
  func cachedImage(for url: URL) -> TitleLogoImage? {
    Artwork.cachedLogo(for: url)
  }

  func deliveredLanguage(for url: URL) -> WorkerArtworkLanguageTag? {
    Artwork.workerLanguage(on: url)
  }

  func load(for url: URL) async throws -> TitleLogoImageLoad {
    // A logo that answered 404 a moment ago (`Artwork.missedRecently`) is not asked again.
    if Artwork.missedRecently(url) { throw URLError(.fileDoesNotExist) }
    do {
      let loaded = try await Artwork.logoWithSource(for: url)
#if os(tvOS)
      ArtworkLog.source("logo", id: nil, asked: url, answered: loaded.answered, tier: loaded.tier)
#endif
      return TitleLogoImageLoad(image: loaded.image, deliveredLanguage: loaded.language)
    } catch {
#if os(tvOS)
      ArtworkLog.exhausted("logo", id: nil, tried: [url])
#endif
      throw error
    }
  }
}

/// Shared title-logo slot state. SwiftUI observes it; the banner cell paints from it.
/// Completions are request-scoped so a stale decode cannot overwrite a newer title.
@MainActor
public final class TitleLogoSession: ObservableObject {

  public private(set) var mark: TitleLogoMark = .empty
  public private(set) var deliveredLanguage: WorkerArtworkLanguageTag?
  private(set) var image: TitleLogoImage?

  /// What a view was last told to draw. The three above go out together, once, in
  /// `republish`: a `@Published` write from `onAppear` makes SwiftUI update the whole page
  /// on the spot, and a logo from the cache made three of them, unchanged values included
  /// (~40 ms on the Mac's Home, docs/engineering/performance.md 5b).
  private struct Shown: Equatable {
    var mark: TitleLogoMark
    var language: WorkerArtworkLanguageTag?
    var image: ObjectIdentifier?
  }
  @Published private var shown = Shown(mark: .empty)

  /// UIKit call sites that are not SwiftUI views.
  var onChange: (() -> Void)?

  private let policy: TitleLogoPresentationPolicy
  private let images: any TitleLogoImageLoading
  /// Seconds before each new ask for a logo whose download broke off, as the backdrop
  /// behind it is asked for again (`FallbackRemoteImage`). A 404 is not asked again.
  private let retryDelays: [Double]
  private var resolution: TitleLogoResolution = .pending
  private var requestID = 0
  private var imageReady = false
  private var imageFailed = false
  private var timedOut = false
  private var nameIsDue = false
  private var nameTask: Task<Void, Never>?
  private var loadTask: Task<Void, Never>?
  private var startedAt = Date()

  /// `start`: what the slot opens with. A logo already decoded is taken here, before anyone
  /// watches, so the slot's first `onAppear` has nothing to announce. Turning an iPhone on
  /// a title page builds the hero anew, and that announcement updated the whole page a
  /// second time inside the turn (30–120 ms in five hang reports, 2026-12-28).
  public convenience init(policy: TitleLogoPresentationPolicy = .whenResolved,
                          start: TitleLogoResolution = .pending) {
    self.init(policy: policy, start: start, images: ArtworkTitleLogoImages(),
              retryDelays: FallbackRemoteImage.retryDelays)
  }

  init(policy: TitleLogoPresentationPolicy = .whenResolved, start: TitleLogoResolution = .pending,
       images: any TitleLogoImageLoading, retryDelays: [Double] = []) {
    self.policy = policy
    self.images = images
    self.retryDelays = retryDelays
    guard let url = start.url, let cached = images.cachedImage(for: url) else {
      if policy.showsTextWhileLoading {
        resolution = start
        republish()
      }
      return
    }
    resolution = start
    image = cached
    imageReady = true
    deliveredLanguage = images.deliveredLanguage(for: url)
    republish()
  }

  /// The title page: with no logo after this long, the name stands in its place until one
  /// comes, the look-up still out included. A page waiting for its logo on a slow line had
  /// no name at all for seconds (Sasha, 2026-12-25). A logo that is quick is still never
  /// preceded by the name.
  public nonisolated static let nameGrace: Duration = .milliseconds(600)

  func showName(after grace: Duration) {
    guard nameTask == nil, mark == .empty else { return }
    nameTask = Task { [weak self] in
      try? await Task.sleep(for: grace)
      guard !Task.isCancelled else { return }
      self?.handleNameDue()
    }
  }

  func handleNameDue() {
    guard mark == .empty else { return }
    nameIsDue = true
    republish()
  }

  /// Drive the slot. Pending → URL / missing is the same title settling, not a new
  /// request: already-shown text is kept, and an empty slot stays empty until the
  /// image is ready.
  public func setResolution(_ new: TitleLogoResolution) {
    // The same logo, already painted: nothing to do. The slot calls this from `onAppear`,
    // which runs again each time the page shows — closing the full-screen player on
    // iPhone, for one — and every `@Published` write below re-renders the page under it.
    // UIKit cells still get their repaint call: a reused cell may have cleared its views.
    if new == resolution, image != nil, imageReady, deliveredLanguage != nil {
      onChange?()
      return
    }
    let continuing = Self.isContinuation(from: resolution, to: new)
    if !continuing {
      requestID += 1
      image = nil
      deliveredLanguage = nil
      imageReady = false
      imageFailed = false
      timedOut = false
      loadTask?.cancel()
      loadTask = nil
    }
    resolution = new
    let id = requestID

    if let url = new.url, let cached = images.cachedImage(for: url) {
      image = cached
      deliveredLanguage = images.deliveredLanguage(for: url)
      imageReady = true
      imageFailed = false
      timedOut = false
      if deliveredLanguage == nil {
        refreshWorkerLanguageStamp(for: url, requestID: id)
      } else {
        loadTask?.cancel()
        loadTask = nil
      }
      republish()
      return
    }

    republish()

    switch new {
    case .missing:
      loadTask?.cancel()
      loadTask = nil
    case .pending:
      // Metadata is still in flight. Do not start the miss timeout — that is what
      // painted the lettered title, then swapped it for a late logo.
      break
    case .url(let url):
      if loadTask != nil, continuing, !imageReady, !imageFailed, !timedOut { return }
      startLoad(url: url, requestID: id, resetTimeout: mark != .text)
    }
  }

  public func reset() {
    loadTask?.cancel()
    loadTask = nil
    requestID += 1
    resolution = .pending
    image = nil
    deliveredLanguage = nil
    imageReady = false
    imageFailed = false
    timedOut = false
    republish()
  }

  /// The image-load miss timeout. No-op while metadata is still pending, so a hung
  /// details call cannot flash the lettered title ahead of a logo that is about to
  /// land. Tests call this without waiting.
  func handleTimeout() {
    guard resolution.url != nil, image == nil, !imageFailed else { return }
    timedOut = true
    republish()
  }

  func handleLoaded(_ payload: TitleLogoImageLoad, elapsed: TimeInterval) {
    let showingText = mark == .text
    guard policy.shouldAdoptLogo(elapsed: elapsed, alreadyShowingText: showingText) else {
      return
    }
    image = payload.image
    deliveredLanguage = payload.deliveredLanguage
    imageReady = true
    imageFailed = false
    republish()
    // Answered from a cache, the load knows no stamp either: probe, as for a cache hit,
    // or the caption under the logo guesses — and changes when the page is rebuilt.
    if payload.deliveredLanguage == nil, let url = resolution.url {
      refreshWorkerLanguageStamp(for: url, requestID: requestID)
    }
  }

  func handleFailed() {
    imageFailed = true
    republish()
  }

  /// Nuke cache hits do not record the post-redirect stamp; probe so hero captions work.
  private func refreshWorkerLanguageStamp(for url: URL, requestID id: Int) {
    loadTask?.cancel()
    loadTask = Task { [weak self] in
      guard let tag = await Artwork.fetchWorkerLanguageStamp(for: url) else { return }
      await MainActor.run {
        guard let self, self.requestID == id else { return }
        self.deliveredLanguage = tag
        self.loadTask = nil
        self.republish()
      }
    }
  }

  private func startLoad(url: URL, requestID id: Int, resetTimeout: Bool, retries: Int = 1) {
    loadTask?.cancel()
    startedAt = Date()
    imageFailed = false
    if resetTimeout { timedOut = false }
    let timeout = TitleLogoPresentationPolicy.missTimeout
    let images = self.images
    let retryDelays = self.retryDelays
    loadTask = Task { [weak self] in
      let brokeOff = await withTaskGroup(of: LoadEvent.self, returning: Bool.self) { group in
        group.addTask {
          try? await Task.sleep(
            nanoseconds: UInt64(timeout * 1_000_000_000)
          )
          return .timeout
        }
        group.addTask {
          do {
            let payload = try await images.load(for: url)
            return .loaded(payload)
          } catch is CancellationError {
            return .cancelled
          } catch {
            return .fail(isMissing: Self.isMissing(error))
          }
        }
        while let event = await group.next() {
          guard let self else { return false }
          guard self.policy.shouldApply(requestID: id, current: self.requestID) else {
            group.cancelAll()
            return false
          }
          switch event {
          case .loaded(let payload):
            let elapsed = Date().timeIntervalSince(self.startedAt)
            self.handleLoaded(payload, elapsed: elapsed)
            group.cancelAll()
            return false
          case .fail(let isMissing):
            self.handleFailed()
            group.cancelAll()
            return !isMissing
          case .timeout:
            self.handleTimeout()
          case .cancelled:
            group.cancelAll()
            // The load was cancelled from outside while this slot still wants it (a
            // shared download given up by another slot of the same title). Returning here
            // left the slot empty for good: no logo, no name, the timeout gone with the
            // group (Home hero, Ted Lasso, 2026-11-04). Ask again, once; then the name.
            guard !Task.isCancelled else { return false }
            if retries > 0 {
              self.startLoad(url: url, requestID: id, resetTimeout: false, retries: retries - 1)
            } else {
              self.handleFailed()
            }
            return false
          }
        }
        return false
      }
      // The name stands in meanwhile. On a slow line the logo timed out once and the page
      // stayed without it (Sasha, 2026-12-25, «Слово пацана»: «на англ без лого»).
      guard brokeOff else { return }
      for delay in retryDelays {
        try? await Task.sleep(for: .seconds(delay))
        guard !Task.isCancelled, self?.requestID == id else { return }
        do {
          let payload = try await images.load(for: url)
          guard !Task.isCancelled, let self, self.requestID == id else { return }
          self.handleLoaded(payload, elapsed: Date().timeIntervalSince(self.startedAt))
          return
        } catch {
          if Self.isMissing(error) { return }
        }
      }
    }
  }

  /// The worker said there is no logo, as opposed to a download that broke off.
  private nonisolated static func isMissing(_ error: Error) -> Bool {
    (error as? URLError)?.code == .fileDoesNotExist || Artwork.isDefinitiveMiss(error)
  }

  private func republish() {
    let cached = resolution.url.flatMap { images.cachedImage(for: $0) }
    let settled = policy.mark(
      hasCachedLogo: cached != nil,
      lookupComplete: resolution != .pending,
      hasLogoURL: resolution.url != nil,
      imageReady: imageReady || image != nil,
      imageFailed: imageFailed || timedOut,
      elapsed: timedOut ? TitleLogoPresentationPolicy.missTimeout : 0
    )
    let next = settled == .empty && nameIsDue ? .text : settled
    mark = next
    let now = Shown(mark: mark, language: deliveredLanguage, image: image.map(ObjectIdentifier.init))
    // `@Published` announces a write even when the value is the same.
    if now != shown { shown = now }
    onChange?()
  }

  private enum LoadEvent {
    case loaded(TitleLogoImageLoad)
    case fail(isMissing: Bool)
    case timeout
    case cancelled
  }

  static func isContinuation(from old: TitleLogoResolution, to new: TitleLogoResolution) -> Bool {
    switch (old, new) {
    case (.pending, .pending), (.pending, .url), (.pending, .missing):
      return true
    case (.url(let a), .url(let b)) where a == b:
      return true
    case (.missing, .missing):
      return true
    default:
      return false
    }
  }
}
