//
//  HeroStill.swift
//  PiraticUI
//
//  kino.pub's own `wide` behind a title page only when it is fit to be one. It is the last
//  rung, for a title no other source has a clean wide frame of. Two kinds are not fit, and
//  such a title gets the hero a title with no picture gets, its poster on its own blur
//  (Sasha, 2026-12-23: «приятнее будет показать постер»):
//  - a thumbnail: «Бедняков +1» is 620×361, stretched over an iPad;
//  - a picture with the title lettered in (``HeroLettering``), sharp ones too.
//  Cards keep the still either way.
//

import CoreGraphics
import Foundation
import Nuke
import Observation
import Synchronization

@MainActor
@Observable
public final class HeroStill {
  public static let shared = HeroStill(verdicts: .shared)

  @ObservationIgnored private let verdicts: HeroStillVerdicts
  /// Read by every question below, so a page asks again once a file has been judged.
  private var judged = 0

  init(verdicts: HeroStillVerdicts) {
    self.verdicts = verdicts
  }

  /// `wide` as a hero candidate: marked, so the pipeline turns an unfit one down as if the
  /// file were not there. Nil once it is known to be unfit.
  public func candidate(_ wide: URL) -> URL? {
    guard WideArtwork.isKinopubWide(wide) else { return wide }
    return isUnfit(wide) ? nil : Self.marked(wide)
  }

  /// Known to be unfit: the page lays out for the poster from its first frame.
  public func isUnfit(_ wide: URL, now: Date = Date()) -> Bool {
    _ = judged
    return verdicts.isFit(wide, now: now) == false
  }

  /// The pipeline turned a file down (the verdict itself is already kept).
  func noteUnfit() {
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

  struct Unfit: Error {}

  nonisolated static func isUnfit(_ error: any Error) -> Bool {
    guard case ImagePipeline.Error.processingFailed(_, _, let underlying) = error else { return false }
    return underlying is Unfit
  }

  // MARK: - The judgement

  /// Narrower than this is a thumbnail. Measured 2026-12-23: of 49 titles with nothing but
  /// kino.pub's file, 3 were 620–768 px wide and the rest 1027 and more.
  nonisolated static let minimumPixelWidth: CGFloat = 1000

  /// The width first: it costs nothing. The lettering is read only from a big enough file.
  /// Nil when it could not be read: the picture is shown and asked about again next time.
  nonisolated static func judge(_ bitmap: CGImage) -> Bool? {
    guard CGFloat(bitmap.width) >= minimumPixelWidth else { return false }
    return HeroLettering.isLettered(bitmap).map { !$0 }
  }
}

/// What each file was judged to be, by path (the CDN's mirrors serve the same one), and
/// when. Asked again after `days`: kino.pub may have replaced it.
struct HeroStillVerdicts: Sendable {
  struct Verdict: RawRepresentable, Sendable, Equatable {
    var isFit: Bool
    var day: Int

    init(isFit: Bool, day: Int) {
      self.isFit = isFit
      self.day = day
    }

    init?(rawValue: String) {
      guard let first = rawValue.first, first == "+" || first == "-",
            let day = Int(rawValue.dropFirst()) else { return nil }
      self.init(isFit: first == "+", day: day)
    }

    var rawValue: String { (isFit ? "+" : "-") + String(day) }
  }

  static let shared = HeroStillVerdicts(
    file: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
      .appendingPathComponent("piratic-hero-stills-2.json"))
  static let days = 14
  private let memo: ArtworkStampMemo<Verdict>
  private let shown = Shown()

  /// Files painted before their verdict came: they stay until the app is opened again, so
  /// a late «lettered» never swaps the picture under a page already on screen.
  private final class Shown: Sendable {
    let paths = Mutex<Set<String>>([])
  }

  init(file: URL?) {
    memo = ArtworkStampMemo(file: file, queueLabel: "com.soda.piratic.hero-stills", key: { $0.path })
  }

  /// Nil when not judged yet, or too long ago.
  func isFit(_ wide: URL, now: Date = Date()) -> Bool? {
    if shown.paths.withLock({ $0.contains(wide.path) }) { return true }
    guard let verdict = memo.value(for: wide),
          ArtworkColorMisses.day(now) - verdict.day < Self.days else { return nil }
    return verdict.isFit
  }

  func notePaintedUnjudged(_ wide: URL) {
    shown.paths.withLock { _ = $0.insert(wide.path) }
  }

  func note(_ isFit: Bool, for wide: URL, now: Date = Date()) {
    memo.set(Verdict(isFit: isFit, day: ArtworkColorMisses.day(now)), for: wide)
  }
}

/// First in a marked request, before any resize: the decoded file is still at its own size
/// (ImageIO's thumbnail and wsrv's `we` never enlarge) and uncropped.
struct HeroStillProcessor: ImageProcessing, Hashable {
  let wide: URL
  var verdicts = HeroStillVerdicts.shared
  var judge: @Sendable (CGImage) -> Bool? = { HeroStill.judge($0) }

  /// How long the picture may wait for its verdict. Usually 0.6–0.8 s on a first visit
  /// (simulators, 2026-12-23), but up to half a minute while the system first loads its
  /// text model: then the picture is painted, and the verdict serves the next launch.
  var patience: DispatchTimeInterval = .milliseconds(1500)
  private static let queue = DispatchQueue(label: "com.soda.piratic.hero-still-judge", qos: .userInitiated)

  var identifier: String { "com.piratic.artwork.hero-still/2" }

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.wide == rhs.wide }
  func hash(into hasher: inout Hasher) { hasher.combine(wide) }

  func process(_ image: PlatformImage) -> PlatformImage? {
    isFit(image) ? image : nil
  }

  func process(_ container: ImageContainer, context: ImageProcessingContext) throws -> ImageContainer {
    guard isFit(container.image) else { throw HeroStill.Unfit() }
    return container
  }

  private func isFit(_ image: PlatformImage) -> Bool {
    if let known = verdicts.isFit(wide) { return known }
    guard let bitmap = ArtworkSRGB.cgImage(of: image) else { return true }
    // Known from the header: nothing to wait for.
    guard CGFloat(bitmap.width) >= HeroStill.minimumPixelWidth else {
      verdicts.note(false, for: wide)
      return false
    }
    let answer = Answer()
    Self.queue.async { [wide, verdicts, judge] in
      let isFit = judge(bitmap)
      if let isFit { verdicts.note(isFit, for: wide) }
      answer.isFit.withLock { $0 = isFit }
      answer.ready.signal()
    }
    guard answer.ready.wait(timeout: .now() + patience) == .success else {
      verdicts.notePaintedUnjudged(wide)
      return true
    }
    return answer.isFit.withLock { $0 } ?? true
  }

  private final class Answer: Sendable {
    let ready = DispatchSemaphore(value: 0)
    let isFit = Mutex<Bool?>(nil)
  }
}
