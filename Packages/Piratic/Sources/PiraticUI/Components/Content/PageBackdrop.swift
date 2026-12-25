//
//  PageBackdrop.swift
//  PiraticUI
//
//  INTERIM — to be replaced, not extended (Sasha, 2026-10-11: crutches without reading
//  the APIs; ROADMAP › Redo the tvOS backdrop properly). What is decided is only that the
//  picture is one full-screen layer behind the content, not in the scroll.
//
//  One backdrop for the whole app, behind the tab bar and every stack: the picture does
//  not scroll, does not belong to the hero, and is not drawn again by each page.
//

#if os(tvOS)
import SwiftUI
import AVFoundation
import CoreImage
import UIKit
import OSLog
import PiraticLogging

private let backdropLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Piratic", category: "Backdrop")

/// What a page wants behind it.
public struct PageBackdrop: Equatable, Sendable {
  /// Same id, same picture: a change of palette alone animates in place instead of
  /// crossfading the whole backdrop.
  public var id: String
  /// Tried in order; the first that loads is the picture. Empty draws the palette alone.
  public var imageURLs: [URL]
  /// Art the page already has on screen or in cache — the poster of the card that opened
  /// it. Shown blurred the moment the page is in front, until the picture itself has
  /// loaded: opening a title never waits on the network with the previous title's
  /// picture still up (Sasha, 2026-11-21). Not part of the identity: it never decides
  /// whether the picture has to be loaded again.
  public var placeholderURLs: [URL]
  /// The picture's mean colours, top-leading → bottom-trailing. Drawn under the picture
  /// and on its own where there is none. Empty until a source supplies them.
  public var palette: [Color]
  /// Settings › «Фон детальной страницы» › «Цвета картинки»: the title's colours as a mesh
  /// (`ArtworkMesh`) in place of every blurred copy — of the poster while the picture loads
  /// (Sasha, 2026-12-04: «цвета постера а не постер сам») and of the picture under the details.
  public var usesColors: Bool
  /// Colours known before either picture is here.
  public var meshColors: ArtworkColors?
  /// The same setting's «Без фона»: the details sit on the system background.
  public var plainDetails: Bool

  public init(id: String, imageURLs: [URL], placeholderURLs: [URL] = [], palette: [Color] = [],
              usesColors: Bool = false, meshColors: ArtworkColors? = nil, plainDetails: Bool = false) {
    self.id = id
    self.imageURLs = imageURLs
    self.placeholderURLs = placeholderURLs
    self.palette = palette
    self.usesColors = usesColors
    self.meshColors = meshColors
    self.plainDetails = plainDetails
  }
}

/// The frontmost page's backdrop, by **navigation state**, not by view lifecycle.
///
/// Whoever owns the paths (`TabsNavigationView`, the fixture root) says which page is in
/// front — `frontKey`, the key of the selected tab's top route, or nil for a page with no
/// picture. Pages publish what their picture is under that same key (`pageBackdrop`). The
/// stage draws the published backdrop of the front key; a front key nobody has published
/// yet keeps the old picture up until the page publishes (it does on appearing), so a push
/// crossfades picture to picture instead of through nothing.
///
/// Why not `onAppear` / `onDisappear`: on a pop the page underneath appears ~0.1 s after
/// Menu while the page leaving disappears ~0.5 s later, a stack's root never re-appears at
/// all, and `isPresented` drops when a page is *covered* and never fires on the way back.
/// The path changes on Select and on Menu, before any transition (Sasha, 2026-10-11).
@MainActor
@Observable
public final class PageBackdropStage {
  private var published: [String: PageBackdrop] = [:]
  /// Pages whose focus is below their hero, in their sections.
  private var inDetails: Set<String> = []
  public private(set) var frontKey: String?
  public private(set) var current: PageBackdrop?
  /// The front page is in its details: its picture is faded out.
  public private(set) var showsDetails = false
  /// Scrubbed backdrop blur for the below-fold, 0...1. Nil means the page is not
  /// driving it, and `showsDetails` fades the picture out instead.
  public private(set) var foldBlur: CGFloat?
  /// Whether each published backdrop's picture actually loaded. Missing while it is
  /// still being fetched.
  private var pictureLoaded: [String: Bool] = [:]
  /// A page's muted trailer, playing over its picture (`setVideo`).
  private var videos: [String: AVPlayer] = [:]
  /// How light each page's own background is (`pageScheme`).
  private var schemes: [String: ColorScheme] = [:]
  /// Pages whose trailer has a frame on screen.
  private var videosShowing: Set<String> = []

  public init() {}

  /// The trailer playing behind the page under `key`, nil when none is ready.
  public func video(for key: String) -> AVPlayer? {
    videos[key]
  }

  /// The page under `key` has a trailer ready (or no longer has one): drawn over its
  /// picture, under the legibility shading, while the page is in front and in its hero
  /// (Sasha, 2026-12-16: «че где трейлеры автопроигрываемые на тв?»).
  public func setVideo(_ player: AVPlayer?, for key: String) {
    guard videos[key] !== player else { return }
    videos[key] = player
    if player == nil { videosShowing.remove(key) }
  }

  /// Whether the page's trailer is actually drawn, not only ready: what the hero hides
  /// for it (a poster-only title's poster) goes no sooner.
  public func isVideoShowing(for key: String) -> Bool {
    videosShowing.contains(key)
  }

  func noteVideo(showing: Bool, for key: String) {
    // A late report from a layer on its way out does not count.
    let showing = showing && videos[key] != nil && current?.id == key
    guard videosShowing.contains(key) != showing else { return }
    if showing { videosShowing.insert(key) } else { videosShowing.remove(key) }
  }

  /// Whether the page under `key` has a picture behind it: true once one has loaded,
  /// false when every candidate failed or there were none, nil while still loading.
  /// What is drawn over the backdrop is forced dark only over a picture — with none,
  /// the page sits on the system background and follows the appearance.
  public func hasPicture(for key: String) -> Bool? {
    pictureLoaded[key]
  }

  /// The scheme for everything drawn on the details' background: the picture's own, light
  /// or dark, whatever the app's appearance is. Nil where the system background shows (no
  /// picture, or «Без фона»): there the appearance decides.
  public func pageScheme(for key: String) -> ColorScheme? {
    schemes[key]
  }

  func noteScheme(_ scheme: ColorScheme?, for key: String) {
    guard schemes[key] != scheme else { return }
    schemes[key] = scheme
  }

  func notePicture(_ loaded: Bool, for key: String) {
    guard pictureLoaded[key] != loaded else { return }
    pictureLoaded[key] = loaded
  }

  func setFront(_ key: String?) {
    guard key != frontKey else { return }
    backdropLog.debug("front \(key ?? "none", privacy: .public)")
    frontKey = key
    resolve()
  }

  func publish(_ backdrop: PageBackdrop) {
    guard published[backdrop.id] != backdrop else { return }
    published[backdrop.id] = backdrop
    resolve()
  }

  func setDetails(_ on: Bool, for key: String) {
    if on { inDetails.insert(key) } else { inDetails.remove(key) }
    resolve()
  }

  /// The season rail reports how far it has risen from the hero into the center.
  /// The picture stays up and a blur is scrubbed across it. Passing nil hands the
  /// picture back to the `showsDetails` fade.
  public func setFoldBlur(_ value: CGFloat?) {
    if foldBlur == nil, value == nil { return }
    if let value, let foldBlur, abs(value - foldBlur) < 0.008 { return }
    foldBlur = value
  }

  /// Keeps what the paths still hold; the rest is gone for good.
  func keepOnly(_ keys: Set<String>) {
    published = published.filter { keys.contains($0.key) }
    pictureLoaded = pictureLoaded.filter { keys.contains($0.key) }
    schemes = schemes.filter { keys.contains($0.key) }
    videos = videos.filter { keys.contains($0.key) }
    videosShowing.formIntersection(keys)
    inDetails.formIntersection(keys)
  }

  private func resolve() {
    let details = frontKey.map(inDetails.contains) ?? false
    if details != showsDetails { showsDetails = details }
    let next: PageBackdrop?
    if let frontKey {
      // Not published yet: hold the current picture rather than flash to nothing.
      guard let backdrop = published[frontKey] else { return }
      next = backdrop
    } else {
      next = nil
    }
    if next != current {
      backdropLog.debug("show \(next?.id ?? "none", privacy: .public)")
      // The page's layer goes with it; back in front, a new one reports afresh.
      if let current, current.id != next?.id { videosShowing.remove(current.id) }
      current = next
    }
  }
}

public extension EnvironmentValues {
  @Entry var pageBackdropStage: PageBackdropStage? = nil
}

public extension View {
  /// Installs the one backdrop. Put it at the root, around the tab view: it fills the
  /// screen and stays put while tabs switch and pages push, pop and scroll.
  ///
  /// - Parameters:
  ///   - front: the key of the page in front — the selected tab's top route — or nil
  ///     when that page has no picture. Changes the moment the path does.
  ///   - live: every key any path still holds, so a backdrop popped off for good is
  ///     forgotten.
  func pageBackdropStage(front: String?, live: Set<String>) -> some View {
    modifier(PageBackdropStageInstaller(front: front, live: live))
  }

  /// This page's picture, published under `backdrop.id` — which must be the key its
  /// route gives the stage's `front`. Drawn only while that route is in front.
  /// Without a stage above it (a sheet, a stack outside the tabs) the page draws the same
  /// backdrop itself, still behind its scroll rather than in it.
  func pageBackdrop(_ backdrop: PageBackdrop?) -> some View {
    modifier(PageBackdropPublisher(backdrop: backdrop))
  }

  /// The page under `key` has moved into its details (focus below the hero) or back. The
  /// backdrop fades its picture out while it is there, leaving the system background, and
  /// brings it back on the way up to the hero.
  func pageBackdropDetails(_ inDetails: Bool, key: String) -> some View {
    modifier(PageBackdropDetailsReporter(inDetails: inDetails, key: key))
  }
}

private struct PageBackdropStageInstaller: ViewModifier {
  let front: String?
  let live: Set<String>
  @State private var stage = PageBackdropStage()

  func body(content: Content) -> some View {
    content
      .background { PageBackdropHost(stage: stage) }
      .environment(\.pageBackdropStage, stage)
      .onChange(of: front, initial: true) { _, front in stage.setFront(front) }
      .onChange(of: live, initial: true) { _, live in stage.keepOnly(live) }
  }
}

private struct PageBackdropPublisher: ViewModifier {
  let backdrop: PageBackdrop?
  @Environment(\.pageBackdropStage) private var appStage
  /// Used only where no stage is installed above the page.
  @State private var ownStage = PageBackdropStage()

  func body(content: Content) -> some View {
    content
      .background {
        if appStage == nil {
          PageBackdropHost(stage: ownStage)
        }
      }
      .environment(\.pageBackdropStage, appStage ?? ownStage)
      .onChange(of: backdrop, initial: true) { _, backdrop in
        guard let backdrop else { return }
        if let appStage {
          appStage.publish(backdrop)
        } else {
          ownStage.publish(backdrop)
          ownStage.setFront(backdrop.id)
        }
      }
  }
}

private struct PageBackdropDetailsReporter: ViewModifier {
  let inDetails: Bool
  let key: String
  @Environment(\.pageBackdropStage) private var stage

  func body(content: Content) -> some View {
    content
      .onChange(of: inDetails, initial: true) { _, inDetails in
        stage?.setDetails(inDetails, for: key)
      }
  }
}

/// Draws the stage's current backdrop, full screen, never focusable, never in a scroll.
///
/// A new page's picture never waits behind the previous one (Sasha, 2026-11-21: the old
/// backdrop stayed up until the worker answered, ~5 s on a cold title, swapping together
/// with the logo). On a new id, at once: the picture itself when it is already decoded,
/// else a blurred copy of the art the page already has (the card's poster), else nothing
/// — the old picture is gone either way. The picture crossfades in when it has loaded.
///
/// Every picture also keeps a small blurred copy (`PageBackdropWash`), made once off the
/// main thread. The details sit on it instead of on an empty page (Rivulet's look), and it
/// costs one tiny bitmap stretched by the GPU — no live blur over the scroll.
struct PageBackdropHost: View {
  let stage: PageBackdropStage

  struct Shown: Equatable {
    var backdrop: PageBackdrop
    /// The picture; nil while it loads, or when nothing loaded.
    var image: Image?
    /// Small blurred copy — of the picture once it is in, of the placeholder before.
    var wash: Image?
    /// The colours of whichever of the two `wash` was made from.
    var washMesh: ArtworkMesh?
    /// The picture is in, or will not come.
    var isSettled = false

    var mesh: ArtworkMesh? { washMesh ?? backdrop.meshColors.map(ArtworkMesh.init(colors:)) }

    /// Light only for a light picture that is in: until then the hero's white words stand
    /// on this background.
    var pageScheme: ColorScheme? {
      guard !backdrop.plainDetails, wash != nil || (backdrop.usesColors && mesh != nil) else { return nil }
      return isSettled && mesh?.isLight == true ? .light : .dark
    }

    init(backdrop: PageBackdrop, image: Image? = nil, wash: PageBackdropWash.Result? = nil, isSettled: Bool = false) {
      self.backdrop = backdrop
      self.image = image
      self.wash = wash.map { Image(platformImage: $0.image) }
      self.washMesh = wash?.mesh
      self.isSettled = isSettled
    }

    /// `next` is this title with the same picture, and the picture is in: only its colours
    /// or placeholder changed. While the picture is still loading the answer is no — the
    /// change cancelled that load, so it has to be asked for again.
    func hasPicture(of next: PageBackdrop) -> Bool {
      image != nil && backdrop.id == next.id && backdrop.imageURLs == next.imageURLs
    }
  }

  private struct NotedScheme: Equatable {
    var key: String
    var scheme: ColorScheme?
  }

  @State private var shown: Shown?

  /// From one title's picture to the next.
  static let crossfade = Animation.easeInOut(duration: 0.7)
  /// From nothing: slow, so opening a title eases the picture in under the push.
  static let fadeIn = Animation.easeInOut(duration: 1.0)
  /// When the page's text takes the new picture's scheme: with the fade on screen, not before it.
  static let styleSwitchDelay = Duration.milliseconds(500)
  /// Into the details and back.
  static let details = Animation.easeInOut(duration: 0.45)
  /// To nothing: quick, and started as the pop starts, so the picture is gone by the time
  /// the page underneath has focus.
  static let fadeOut = Animation.easeOut(duration: 0.35)
  /// Off the previous title onto the next one's placeholder: as quick as the push.
  static let handoff = Animation.easeOut(duration: 0.3)

  var body: some View {
    ZStack {
      if let shown {
        PageBackdropLayer(palette: shown.backdrop.palette,
                          mesh: shown.backdrop.usesColors ? shown.mesh : nil,
                          plainDetails: shown.backdrop.plainDetails,
                          image: shown.image,
                          wash: shown.wash,
                          video: stage.video(for: shown.backdrop.id),
                          onVideoShowing: { stage.noteVideo(showing: $0, for: shown.backdrop.id) },
                          inDetails: stage.foldBlur == nil && stage.showsDetails,
                          isLight: shown.pageScheme == .light)
          .id(shown.backdrop.id)
          .transition(.opacity)
      }
    }
    .animation(stage.foldBlur == nil ? Self.details : nil, value: stage.showsDetails)
    .overlay {
      FoldBlurOverlay(progress: stage.foldBlur ?? 0)
        .opacity(stage.foldBlur == nil ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    .ignoresSafeArea()
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onChange(of: shown.map { NotedScheme(key: $0.backdrop.id, scheme: $0.pageScheme) }, initial: true) { _, noted in
      if let noted { stage.noteScheme(noted.scheme, for: noted.key) }
    }
    .task(id: stage.current) {
      await show(stage.current)
    }
  }

  private func show(_ next: PageBackdrop?) async {
    let interval = PerfSignpost.beginHeroBackdrop(id: next?.id ?? "none")
    defer { interval.end(next == nil ? "cleared" : "shown") }
    guard let next else {
      withAnimation(Self.fadeOut) { shown = nil }
      return
    }
    if let shown, shown.hasPicture(of: next) {
      withAnimation(Self.crossfade) { self.shown?.backdrop = next }
      return
    }
    let sameTitle = shown?.backdrop.id == next.id

    // Already decoded (the Home banner drew the same URL): straight to it.
    if let cached = Self.cachedPicture(of: next.imageURLs) {
      let wash = await PageBackdropWash.make(from: cached)
      guard !Task.isCancelled else { return }
      stage.notePicture(true, for: next.id)
      withAnimation(shown == nil ? Self.fadeIn : Self.crossfade) {
        shown = Shown(backdrop: next, image: Image(platformImage: cached), wash: wash, isSettled: true)
      }
      return
    }

    if !sameTitle {
      // Never hold the previous title's picture: its placeholder, or nothing, now.
      let placeholder = Self.cachedPlaceholder(of: next.placeholderURLs)
      var wash: PageBackdropWash.Result?
      if let placeholder { wash = await PageBackdropWash.make(from: placeholder) }
      guard !Task.isCancelled else { return }
      withAnimation(Self.handoff) {
        shown = Shown(backdrop: next, wash: wash)
      }
    } else if shown?.image == nil {
      // The page learnt more while its picture loads: new colours show at once.
      withAnimation(Self.crossfade) { shown?.backdrop = next }
    }
    if shown?.image == nil, shown?.wash == nil, !next.placeholderURLs.isEmpty {
      // Not in memory: from disk or the network, racing the picture — whichever is
      // first is drawn; the picture always wins once it is in.
      Task {
        guard let loaded = await Self.firstImage(of: next.placeholderURLs, id: next.id, logs: false),
              let wash = await PageBackdropWash.make(from: loaded),
              self.shown?.backdrop.id == next.id, self.shown?.image == nil, self.shown?.wash == nil
        else { return }
        withAnimation(Self.handoff) {
          self.shown?.wash = Image(platformImage: wash.image)
          self.shown?.washMesh = wash.mesh
        }
      }
    }

    let loaded = await Self.firstImage(of: next.imageURLs, id: next.id, logs: true)
    guard !Task.isCancelled else { return }
    stage.notePicture(loaded != nil, for: next.id)
    guard let loaded else {
      // Nothing loaded: the placeholder wash stays as the page's picture.
      if shown?.backdrop.id != next.id {
        withAnimation(Self.crossfade) { shown = Shown(backdrop: next, isSettled: true) }
      } else {
        withAnimation(Self.crossfade) {
          shown?.backdrop = next
          shown?.isSettled = true
        }
      }
      return
    }
    let wash = await PageBackdropWash.make(from: loaded)
    guard !Task.isCancelled else { return }
    withAnimation(shown?.image == nil && shown?.wash == nil ? Self.fadeIn : Self.crossfade) {
      shown = Shown(backdrop: next, image: Image(platformImage: loaded), wash: wash, isSettled: true)
    }
  }

  /// The first candidate already decoded at full size in memory.
  private static func cachedPicture(of urls: [URL]) -> UIImage? {
    for url in urls {
      if let image = Artwork.cachedImage(for: url, size: decodeSize, mode: .fill) { return image }
    }
    return nil
  }

  /// Any decoded size of a placeholder candidate — the card drew it at its own size.
  private static func cachedPlaceholder(of urls: [URL]) -> UIImage? {
    for url in urls {
      if let image = Artwork.anyCachedImage(for: url) { return image }
    }
    return nil
  }

  /// HIG 1920×1080 point box. Nuke multiplies by scale; `Artwork` then caps pixels at
  /// 1920 so a 4K Apple TV does not decode `/original`.
  private static let decodeSize = CGSize(width: 1920, height: 1080)

  /// Wide → big → medium, the same chain `FallbackRemoteImage` walks, through the same
  /// `Artwork` cache — the card that opened the page has usually decoded it already.
  private static func firstImage(of urls: [URL], id: String, logs: Bool) async -> UIImage? {
    for (index, url) in urls.enumerated() {
      if Task.isCancelled { return nil }
      if let loaded = try? await Artwork.imageWithSource(for: url, size: Self.decodeSize, mode: .fill) {
        guard logs else { return loaded.image }
        Artwork.noteDisplayed(loaded.image, url: url, size: Self.decodeSize)
        ArtworkLog.source("page.backdrop \(id)", id: nil, asked: url, answered: loaded.answered,
                          tier: loaded.tier, candidate: index, of: urls.count)
        return loaded.image
      }
    }
    if logs, !Task.isCancelled { ArtworkLog.exhausted("page.backdrop \(id)", id: nil, tried: urls) }
    return nil
  }
}

/// A picture's blurred stand-in: shrunk to a few dozen pixels and blurred once, then
/// stretched over the screen by the GPU. Made off the main thread, cached per bitmap.
enum PageBackdropWash {
  /// Long side of the blurred bitmap. Stretched to 1920 pt it reads as a heavy blur.
  static let side: CGFloat = 64

  private static let context = CIContext(options: [.useSoftwareRenderer: false])

  struct Result: Sendable {
    var image: UIImage
    var mesh: ArtworkMesh?
  }

  static func make(from image: UIImage) async -> Result? {
    guard let source = image.cgImage else { return nil }
    return await Task.detached(priority: .userInitiated) {
      Self.blurred(source).map { Result(image: UIImage(cgImage: $0), mesh: ArtworkMesh(image: $0)) }
    }.value
  }

  nonisolated private static func blurred(_ source: CGImage) -> CGImage? {
    let width = CGFloat(source.width), height = CGFloat(source.height)
    guard width > 0, height > 0 else { return nil }
    let scale = side / max(width, height)
    let input = CIImage(cgImage: source)
      .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    let extent = input.extent.integral
    guard let blur = CIFilter(name: "CIGaussianBlur") else { return nil }
    blur.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
    blur.setValue(2.5, forKey: kCIInputRadiusKey)
    guard let output = blur.outputImage?.cropped(to: extent) else { return nil }
    return context.createCGImage(output, from: extent)
  }
}

/// Palette, picture, then the legibility scrim. The scrim is where text sits on every
/// page that has a backdrop — the whole bottom band and the leading edge — and is black
/// in any appearance: what is drawn over a backdrop is forced dark.
///
/// No picture and no palette — nothing loaded, or nothing to load — draws nothing at
/// all: the page sits on the system background, light or dark with the appearance,
/// instead of a black slab with a scrim over it (Sasha, 2026-10-25).
private struct PageBackdropLayer: View {
  let palette: [Color]
  /// Drawn in place of `wash`.
  var mesh: ArtworkMesh? = nil
  var plainDetails: Bool = false
  let image: Image?
  let wash: Image?
  /// The page's trailer over the picture; shown once its first frame is drawn, so the
  /// picture never gives way to black.
  var video: AVPlayer? = nil
  var onVideoShowing: (Bool) -> Void = { _ in }
  /// Focus is in the sections: the picture gives way to its blurred copy or its colours,
  /// instead of fading out to an empty page (Sasha, 2026-11-21).
  var inDetails: Bool = false
  /// The page's own scheme (`PageBackdropStage.pageScheme`), not the app's appearance.
  var isLight: Bool = false
  @State private var videoShowing = false

  var body: some View {
    if image == nil, wash == nil, palette.isEmpty, mesh == nil, video == nil {
      Color.clear
    } else {
      layers
    }
  }

  private var layers: some View {
    ZStack {
      Color.black

      if palette.count > 1 {
        LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
      } else if let only = palette.first {
        only
      }

      if let mesh {
        ArtworkMeshView(mesh: mesh, light: isLight)
          .transition(.opacity)
      } else if let wash {
        Color.clear
          .overlay { wash.resizable().interpolation(.high).aspectRatio(contentMode: .fill) }
          .clipped()
      }

      if let image {
        // A clear frame of the screen's size with the picture laid over it: an
        // aspect-filled image left to size itself reports the overflow as its size.
        Color.clear
          .overlay { image.resizable().aspectRatio(contentMode: .fill) }
          .clipped()
          .opacity(inDetails && (wash != nil || mesh != nil) ? 0 : 1)
      }

      if let video {
        TrailerVideoLayer(player: video, onShowing: {
          videoShowing = $0
          onVideoShowing($0)
        })
          .opacity(videoShowing && !inDetails ? 1 : 0)
          .animation(.easeInOut(duration: AmbientTrailerChrome.fadeInDuration), value: videoShowing)
          .transition(.opacity)
      }

      // The Home hero's tuned shading, as on the Mac title page (Sasha, 2026-10-30): the
      // flat bands that were here read as a top and a bottom slab.
      // Not under the dark words of a light page that has no picture.
      HeroLegibilityTexture(tone: .black)
        .opacity(inDetails || (isLight && image == nil && video == nil) ? 0 : 1)

      // The details: one flat tint over the blur, dark or light as the picture is, so the
      // sections' text reads. The mesh is toned by itself.
      detailsTint
        .opacity(inDetails ? 1 : 0)
    }
    // «Без фона»: the whole backdrop goes, and the system background under it shows
    // (`Color.Piratic.background` is clear on tvOS, so it cannot cover the picture).
    .opacity(inDetails && plainDetails ? 0 : 1)
    .animation(PageBackdropHost.crossfade, value: palette)
  }

  private var detailsTint: Color {
    guard mesh == nil else { return .clear }
    return isLight ? .white.opacity(0.5) : .black.opacity(0.45)
  }
}

/// Scrubs a blur over the backdrop. `fractionComplete` is the intensity: alpha
/// on a blur view does not blur, it only fades an already-blurred snapshot.
private struct FoldBlurOverlay: UIViewRepresentable {
  var progress: CGFloat

  func makeUIView(context: Context) -> FoldBlurView {
    let view = FoldBlurView()
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ view: FoldBlurView, context: Context) {
    view.setProgress(progress)
  }
}

private final class FoldBlurView: UIVisualEffectView {
  private var animator: UIViewPropertyAnimator?

  func setProgress(_ progress: CGFloat) {
    let shown = progress > 0.01
    isHidden = !shown
    guard shown else { return }
    animatorIfNeeded().fractionComplete = min(0.999, max(0.001, progress))
  }

  private func animatorIfNeeded() -> UIViewPropertyAnimator {
    if let animator, animator.state == .active { return animator }
    animator?.stopAnimation(true)
    let animator = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in
      self?.effect = UIBlurEffect(style: .regular)
    }
    animator.pausesOnCompletion = true
    animator.startAnimation()
    animator.pauseAnimation()
    self.animator = animator
    return animator
  }

  isolated deinit {
    animator?.stopAnimation(true)
  }
}

#if DEBUG
#Preview("Palette only") {
  PageBackdropLayer(palette: [Color(red: 0.32, green: 0.22, blue: 0.14),
                              Color(red: 0.08, green: 0.10, blue: 0.16)],
                    image: nil, wash: nil)
}
#endif
#endif
