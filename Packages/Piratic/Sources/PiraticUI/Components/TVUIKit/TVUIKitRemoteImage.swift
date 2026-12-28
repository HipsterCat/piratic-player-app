#if os(tvOS)
//
//  TVUIKitRemoteImage.swift
//  PiraticUI
//
//  Artwork for the TVUIKit cells. This is a thin face on the shared `Artwork` pipeline,
//  kept because the cells want three UIKit-shaped things the pipeline states differently:
//  a *synchronous* cache probe while a cell is being configured, an async load, and
//  prefetch/cancel driven by `UICollectionViewDataSourcePrefetching`.
//
//  It used to be a hand-written cache — `NSCache` of decoded images keyed by tile size,
//  an actor coalescing in-flight requests, `preparingThumbnail` downsampling. All four
//  behaviours still hold; `Artwork` provides them now, on every platform instead of only
//  this one. See `ArtworkPipeline.swift` for why they are needed at all.
//
//  Catalog / person poster grids load through `load(into: TVPosterView…)` — Nuke's
//  `TVPosterView` display path (`NukeExtensions`) — so the lockup owns aspect and focus
//  scale. Do not put a second `UIImageView` crop/fill stack over a poster lockup.
//

import UIKit
import TVUIKit
import Nuke
import NukeExtensions
import PiraticMetadata

/// Nuke's `TVPosterView` display path (`nuke_display`) is overridden to assign the
/// image on the next main-queue turn — `TVPosterView` only computes a non-zero
/// `focusSizeIncrease` when the image lands outside a layout pass (tvOS 27.2 adapter).
///
/// Lives here so NukeExtensions does not leak past `TVUIKitRemoteImage`.
@MainActor
class TVUIKitDeferredPosterView: TVPosterView {
  private var pendingImageToken: UInt = 0
  /// Told of every picture put up, a placeholder's too.
  var didShow: ((UIImage?) -> Void)?

  /// NukeExtensions calls this for `loadImage(into:)`. Defer so focus envelope math runs.
  override func nuke_display(image: UIImage?, data: Data?) {
    pendingImageToken &+= 1
    let token = pendingImageToken
    guard let image else {
      self.image = nil
      return
    }
    guard let ready = TVFlatLookCorners.cachedPoster(image, lockup: contentSize) else {
      // First time on a flat-look Apple TV: the corners are cut off the main thread.
      let lockup = contentSize
      Task { [weak self] in
        let rounded = await Task.detached { TVFlatLookCorners.poster(image, lockup: lockup) }.value
        guard let self, self.pendingImageToken == token else { return }
        self.image = rounded
      }
      return
    }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.pendingImageToken == token else { return }
      self.image = ready
    }
  }

  /// Every assignment builds the highlight's mask again, the same picture's too: a reused
  /// cell goes through nil and back to the shared placeholder.
  override var image: UIImage? {
    didSet {
      didShow?(image)
      guard DevicePower.drawsFlatLook else { return }
      maskedFor = (nil, .zero)
      setNeedsLayout()
    }
  }

  /// What the focus highlight's mask was last built for.
  private var maskedFor: (image: UIImage?, size: CGSize) = (nil, .zero)

  /// The lockup works out its focus room (`focusSizeIncrease`) in a layout pass, from the size the
  /// image view already has: the pass that first sizes it leaves no room, and nothing asks for
  /// another. Usually a plate comes first and the cover brings that pass. A cover from memory put
  /// up before the cell was laid out — Search opened again with new titles in front — had only
  /// the one: it filled the lockup, as large as with focus and over its caption, until the remote
  /// had been on it (Sasha, 2026-12-27). The second pass is made here: `setNeedsLayout` from
  /// inside a pass is dropped (measured, tvOS 27.3).
  private func leaveFocusRoom() {
    guard image != nil, focusSizeIncrease == .zero, !bounds.isEmpty else { return }
    contentView.layoutIfNeeded()
    super.layoutSubviews()
  }

  /// On the flat look the system masks the focus highlight by the picture's own alpha, but
  /// builds that mask while the image view still fills the whole lockup. The view then shrinks
  /// to the art, the mask stays behind by the focus room, and its edge shows inside the card
  /// (tvOS 26.5, 2026-12-26). Asking for the focus look anew, once the view has its final
  /// size, builds the mask in place.
  override func layoutSubviews() {
    super.layoutSubviews()
    leaveFocusRoom()
    guard DevicePower.drawsFlatLook, let image else { return }
    contentView.layoutIfNeeded()
    let size = imageView.bounds.size
    guard image !== maskedFor.image || size != maskedFor.size else { return }
    maskedFor = (image, size)
    // Animated, a focused card whose cover has just come in dropped to rest and grew again.
    UIView.performWithoutAnimation {
      imageView.adjustsImageWhenAncestorFocused = false
      imageView.adjustsImageWhenAncestorFocused = true
    }
  }
}

@MainActor
public enum TVUIKitRemoteImage {

  /// Bytes-only prefetch when the tile size is not known yet (catalog rails).
  /// Destination `.diskCache`: original bytes, one entry per URL.
  ///
  /// When the caller knows the drawn box (Home hero, a cell that already has a slot),
  /// ``prefetch(_:size:mode:)`` uses `.memoryCache` with the same `Artwork.request`
  /// the display path will ask for, so the first paint is a memory hit.
  ///
  /// Low priority so on-screen art never queues behind art that might scroll into view,
  /// and cancellable — the fire-and-forget tasks were not.
  private static let diskPrefetcher: ImagePrefetcher = {
    let prefetcher = ImagePrefetcher(pipeline: Artwork.pipeline, destination: .diskCache)
    prefetcher.priority = .low
    return prefetcher
  }()

  private static let memoryPrefetcher: ImagePrefetcher = {
    let prefetcher = ImagePrefetcher(pipeline: Artwork.pipeline, destination: .memoryCache)
    prefetcher.priority = .low
    return prefetcher
  }()

  /// Already-decoded art for this URL at this tile size, or nil. Synchronous on purpose:
  /// a cell calls this while configuring so a recycled tile never paints a placeholder.
  public static func cached(url: URL?, size: CGSize = .zero,
                            mode: Artwork.ResizeMode = .fill) -> UIImage? {
    guard let url else { return nil }
    return Artwork.cachedImage(for: url, size: size, mode: mode)
  }

  /// - Parameter size: the tile this art is going into, in points. Artwork is decoded
  ///   down to it — passing `.zero` keeps full resolution and should be rare.
  public static func load(url: URL?, size: CGSize = .zero,
                          mode: Artwork.ResizeMode = .fill) async -> UIImage? {
    await loadWithSource(url: url, size: size, mode: mode)?.image
  }

  /// `load`, plus where the bytes came from: the URL that answered after redirects
  /// (nil from a cache, which does not keep it) and the cache tier.
  public static func loadWithSource(url: URL?, size: CGSize = .zero,
                                    mode: Artwork.ResizeMode = .fill)
    async -> (image: UIImage, answered: URL?, language: WorkerArtworkLanguageTag?, tier: String)? {
    guard let url else { return nil }
    do {
      // `mode` has to reach the decode. Dropping it centre-cropped every logo to the
      // 16:9 tile (a 240×180 channel card lost its top and bottom) before letterbox ran.
      let loaded = try await Artwork.imageWithSource(for: url, size: size, mode: mode)
      ArtworkLog.loaded(url, from: loaded.tier)
      return (loaded.image, loaded.answered, loaded.language, loaded.tier)
    } catch {
      // Missing actor portraits answer 403 by design (see `ActorImageProvider`), so
      // this is a routine line, not an incident.
      ArtworkLog.failed(url, reason: error.localizedDescription)
      return nil
    }
  }

  /// Assign art through the deferred `TVPosterView` display path so
  /// `focusSizeIncrease` is computed outside a layout pass.
  public static func display(_ image: UIImage?, on posterView: TVPosterView) {
    posterView.nuke_display(image: image, data: nil)
  }

  /// Load into a `TVPosterView` via Nuke's integrated display path (`NukeExtensions`).
  ///
  /// Decodes with `.fit` (no centre crop) so cover lettering stays readable — the
  /// shared `.fill` path is for still / landscape boxes that need a fixed aspect.
  /// Never set `contentModes` here: changing `imageView.contentMode` / clipping the
  /// lockup kills parallax (AGENTS.md). Deferred image assignment for
  /// `focusSizeIncrease` lives on `TVUIKitDeferredPosterView.nuke_display`.
  ///
  /// - Parameter placeholder: drawn under the wait and after a failure. Nil when the lockup
  ///   already shows this title's cover: it stays until the new one is decoded, and for good
  ///   when the new one fails.
  /// - Parameter completion: the cover as decoded, when it is handed to the lockup; nil after a
  ///   failure. Never called for a request that was dropped.
  @discardableResult
  public static func load(into posterView: TVPosterView,
                          url: URL?,
                          size: CGSize,
                          placeholder: UIImage?,
                          completion: @escaping @MainActor (UIImage?) -> Void = { _ in }) -> ImageTask? {
    guard let url else {
      // `nil` request cancels any in-flight Nuke task tied to this view.
      _ = loadImage(with: nil as ImageRequest?, options: reuseOptions(placeholder: placeholder), into: posterView) { _ in }
      posterView.nuke_display(image: placeholder, data: nil)
      ArtworkLog.skipped(by: "poster", reason: "no artwork URL")
      return nil
    }
    if cached(url: url, size: size, mode: .fit) != nil {
      ArtworkLog.servedFromMemory(url, by: "poster")
    } else {
      ArtworkLog.requested(url, by: "poster")
    }
    var options = ImageLoadingOptions(
      placeholder: placeholder,
      transition: nil,
      failureImage: placeholder,
      failureImageTransition: nil,
      contentModes: nil
    )
    options.pipeline = Artwork.pipeline
    // Keep the current image until the new decode lands — blanking mid-scroll is worse
    // than a one-frame-stale poster. `nuke_display` still defers the real assignment.
    options.isPrepareForReuseEnabled = false
    options.isProgressiveRenderingEnabled = false
    return loadImage(with: Artwork.request(url, size: size, mode: .fit), options: options, into: posterView) { result in
      switch result {
      case .success(let response):
        ArtworkLog.loaded(url, from: tier(of: response))
        completion(response.image)
      case .failure(let error):
        ArtworkLog.failed(url, reason: error.localizedDescription)
        completion(nil)
      }
    }
  }

  /// Drop the request in flight and leave the picture on show alone.
  static func stopLoading(into posterView: TVPosterView) {
    cancelRequest(for: posterView)
  }

  /// Drop any in-flight Nuke request tied to this lockup (reuse / reconfigure).
  public static func cancel(into posterView: TVPosterView) {
    _ = loadImage(with: nil as ImageRequest?, options: reuseOptions(placeholder: nil), into: posterView) { _ in }
  }

  /// Warm the data cache for art that is about to scroll into view.
  public static func prefetch(_ urls: [URL?]) {
    diskPrefetcher.startPrefetching(with: requests(urls, size: .zero, mode: .fill))
  }

  /// Decode into the memory cache at the size the view will draw, so display is a
  /// cache hit. `size == .zero` falls back to bytes-only.
  public static func prefetch(_ urls: [URL?], size: CGSize, mode: Artwork.ResizeMode = .fill) {
    guard size != .zero else {
      prefetch(urls)
      return
    }
    memoryPrefetcher.startPrefetching(with: requests(urls, size: size, mode: mode))
  }

  /// Stop warming art that scrolled back out of range before it was needed.
  public static func cancelPrefetch(_ urls: [URL?]) {
    let requests = requests(urls, size: .zero, mode: .fill)
    diskPrefetcher.stopPrefetching(with: requests)
  }

  public static func cancelPrefetch(_ urls: [URL?], size: CGSize, mode: Artwork.ResizeMode = .fill) {
    guard size != .zero else {
      cancelPrefetch(urls)
      return
    }
    memoryPrefetcher.stopPrefetching(with: requests(urls, size: size, mode: mode))
  }

  private static func requests(_ urls: [URL?], size: CGSize, mode: Artwork.ResizeMode) -> [ImageRequest] {
    urls.compactMap { $0 }.map { Artwork.request($0, size: size, mode: mode) }
  }

  private static func reuseOptions(placeholder: UIImage?) -> ImageLoadingOptions {
    var options = ImageLoadingOptions(placeholder: placeholder, transition: nil,
                                      failureImage: placeholder, failureImageTransition: nil,
                                      contentModes: nil)
    options.pipeline = Artwork.pipeline
    options.isPrepareForReuseEnabled = true
    return options
  }

  private static func tier(of response: ImageResponse) -> String {
    switch response.cacheType {
    case .memory: return "memory"
    case .disk: return "disk"
    case .none: return "network"
    @unknown default: return "unknown"
    }
  }
}
#endif
