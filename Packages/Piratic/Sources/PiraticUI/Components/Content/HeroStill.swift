//
//  HeroStill.swift
//  PiraticUI
//
//  kino.pub's own `wide` behind a title page only when it is big enough to be one. It is
//  the last rung, for a title no other source has a clean wide frame of, and some are
//  thumbnails with the name lettered in: «Бедняков +1» is 620×361, stretched over an iPad
//  (Sasha, 2026-12-23: «приятнее будет показать постер»). Such a title gets the hero a
//  title with no picture gets: its poster, on its own blur. Cards keep the still.
//

import Foundation
import Nuke
import Observation

@MainActor
@Observable
public final class HeroStill {
  public static let shared = HeroStill(memo: ArtworkStampMemo(
    file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("piratic-hero-stills.json"),
    queueLabel: "com.soda.piratic.hero-stills",
    key: { $0.path }))

  /// Narrower than this is a thumbnail. Measured 2026-12-23 on 18 titles with nothing but
  /// kino.pub's file: 17 were 1277–3840 px wide, «Бедняков +1» 620.
  nonisolated static let minimumPixelWidth: CGFloat = 1000

  /// The day the file was found too small. Asked again after `verdictDays`: kino.pub
  /// may have replaced it.
  private let memo: ArtworkStampMemo<ArtworkColorMisses.Day>
  nonisolated static let verdictDays = 14

  /// Read by every question below, so a page asks again once a file has been judged.
  private var judged = 0

  init(memo: ArtworkStampMemo<ArtworkColorMisses.Day>) {
    self.memo = memo
  }

  /// `wide` as a hero candidate: marked, so the pipeline turns a thumbnail down as if the
  /// file were not there. Nil once it is known to be one.
  public func candidate(_ wide: URL) -> URL? {
    guard WideArtwork.isKinopubWide(wide) else { return wide }
    return isTooSmall(wide) ? nil : Self.marked(wide)
  }

  /// Known to be a thumbnail: the page lays out for the poster from its first frame.
  public func isTooSmall(_ wide: URL, now: Date = Date()) -> Bool {
    _ = judged
    guard let day = memo.value(for: wide)?.value else { return false }
    return ArtworkColorMisses.day(now) - day < Self.verdictDays
  }

  func noteTooSmall(_ wide: URL, now: Date = Date()) {
    memo.set(.init(ArtworkColorMisses.day(now)), for: wide)
    judged += 1
  }

  // MARK: - The mark

  nonisolated private static let fragment = "piratic-hero"

  nonisolated static func marked(_ url: URL) -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    components.fragment = fragment
    return components.url ?? url
  }

  /// The URL without the mark, and whether it had one.
  nonisolated public static func unmarked(_ url: URL) -> (url: URL, isHero: Bool) {
    guard url.fragment == fragment,
          var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      return (url, false)
    }
    components.fragment = nil
    return (components.url ?? url, true)
  }

  struct TooSmall: Error {}

  nonisolated static func isTooSmall(_ error: any Error) -> Bool {
    guard case ImagePipeline.Error.processingFailed(_, _, let underlying) = error else { return false }
    return underlying is TooSmall
  }
}

/// First in a marked request, before any resize: the decoded file is still at its own size
/// (ImageIO's thumbnail and wsrv's `we` never enlarge).
struct HeroStillSizeProcessor: ImageProcessing, Hashable {
  var identifier: String { "com.piratic.artwork.hero-still/\(Int(HeroStill.minimumPixelWidth))" }

  func process(_ image: PlatformImage) -> PlatformImage? {
    isBigEnough(image) ? image : nil
  }

  func process(_ container: ImageContainer, context: ImageProcessingContext) throws -> ImageContainer {
    guard isBigEnough(container.image) else { throw HeroStill.TooSmall() }
    return container
  }

  private func isBigEnough(_ image: PlatformImage) -> Bool {
    guard let bitmap = ArtworkSRGB.cgImage(of: image) else { return true }
    return CGFloat(bitmap.width) >= HeroStill.minimumPixelWidth
  }
}
