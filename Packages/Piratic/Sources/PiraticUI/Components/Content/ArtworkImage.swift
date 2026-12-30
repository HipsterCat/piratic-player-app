//
//  ArtworkImage.swift
//  PiraticUI
//
//  The artwork primitive: `AsyncImage`'s shape — a phase you switch on — running on the
//  shared `Artwork` pipeline instead of `URLCache`. Everything else in the stack is this
//  plus a configuration: `CachedRemoteImage` is the sticky, placeholder/failure form,
//  `FallbackRemoteImage` the try-these-in-order form.
//
//  It exists because a page's states are not always the same shape. A title logo that
//  fails becomes a text block with its own geometry, and the success image is framed to
//  the logo box — a fixed content mode cannot say that. Reach for `CachedRemoteImage`
//  first; take this when the states genuinely differ.
//

import SwiftUI

/// Mirrors `AsyncImagePhase` so a call site converts by changing the type name.
public enum ArtworkPhase {
  case empty
  case success(Image)
  case failure(any Error)

  public var image: Image? {
    guard case .success(let image) = self else { return nil }
    return image
  }

  public var error: (any Error)? {
    guard case .failure(let error) = self else { return nil }
    return error
  }
}

public struct ArtworkImage<Content: View>: View {
  private let url: URL?
  /// Tile box in points. `.zero` keeps full resolution (logos, sparse chrome).
  /// Poster / still cells must pass their measured box — Mac Home used to decode
  /// every rail card at full resolution and hitch while scrolling.
  private let size: CGSize
  private let animation: Animation?
  private let content: (ArtworkPhase) -> Content
  @State private var phase: ArtworkPhase = .empty
  /// Bumped per `.task` so a decode that outlives cancellation cannot paint
  /// a card that has already moved on.
  @State private var loadID = 0
  /// Bumped when the picture was replaced on disk by a newer one (``Artwork/pictureDidChange``).
  @State private var replaced = 0
  @State private var loadedReplacement = 0

  public init(
    url: URL?,
    size: CGSize = .zero,
    transaction: Transaction = Transaction(),
    @ViewBuilder content: @escaping (ArtworkPhase) -> Content
  ) {
    self.url = url
    self.size = size
    self.animation = transaction.animation
    self.content = content
  }

  private var taskKey: String {
    "\(url?.absoluteString ?? "")#\(Int(size.width))x\(Int(size.height))#\(replaced)"
  }

  public var body: some View {
    content(phase)
      .task(id: taskKey) {
        loadID += 1
        await load(id: loadID)
      }
      .onReceive(NotificationCenter.default.publisher(for: Artwork.pictureDidChange)) { notice in
        if let url, Artwork.isChange(notice, of: url) { replaced += 1 }
      }
  }

  @MainActor
  private func load(id: Int) async {
    guard let url else {
      apply(.empty)
      return
    }
    if let cached = Artwork.cachedImage(for: url, size: size) {
      Artwork.noteDisplayed(cached, url: url, size: size)
      apply(.success(Image(platformImage: cached)))
      return
    }
    // The old picture stays until the newer one is decoded.
    let isReplacement = replaced != loadedReplacement
    loadedReplacement = replaced
    if !isReplacement { apply(.empty) }
    do {
      let loaded = try await Artwork.image(for: url, size: size)
      // `.task(id:)` cancels on URL change, but `Artwork.image` does not always
      // throw `CancellationError` — a stale decode must not paint over the new card.
      guard id == loadID else { return }
      Artwork.noteDisplayed(loaded, url: url, size: size)
      apply(.success(Image(platformImage: loaded)))
    } catch is CancellationError {
      return
    } catch {
      guard id == loadID, !(isReplacement && phase.image != nil) else { return }
      apply(.failure(error))
      await retry(url, id: id, after: error)
    }
  }

  /// Seconds between the later asks for a picture the network did not bring, while the view
  /// stays up: a tile that failed on a weak Wi-Fi said «Не удалось загрузить» for good
  /// (Sasha, 2026-12-30). Few and far apart, so a wall of tiles does not load a weak
  /// connection further. A picture that is not there (404) is not asked again.
  static var retryDelays: [Double] { [4, 12, 30] }

  /// The failure stays on screen meanwhile; the picture replaces it when it comes.
  @MainActor
  private func retry(_ url: URL, id: Int, after error: any Error) async {
    var last = error
    for delay in Self.retryDelays {
      guard ArtworkDataLoader.isOffline(last) else { return }
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard id == loadID else { return }
      do {
        let loaded = try await Artwork.image(for: url, size: size)
        guard id == loadID else { return }
        Artwork.noteDisplayed(loaded, url: url, size: size)
        apply(.success(Image(platformImage: loaded)))
        return
      } catch is CancellationError {
        return
      } catch {
        last = error
      }
    }
  }

  private func apply(_ new: ArtworkPhase) {
    if let animation {
      withAnimation(animation) { phase = new }
    } else {
      phase = new
    }
  }
}
