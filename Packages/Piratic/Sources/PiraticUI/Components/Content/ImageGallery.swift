//
//  ImageGallery.swift
//  PiraticUI
//
//  A title's or an episode's pictures one at a time, over everything (Sasha, 2026-11-30):
//  swiped like Photos with the picture following the finger, pinch and double tap to
//  zoom, a strip of previews and a page count, title and source on top, a tap hides the
//  chrome. On iPhone and iPad only the picture flies out of the tapped thumbnail and back
//  into the one it ends on, the black fading in and out behind it and the bars coming
//  after, like Photos (Sasha, 2026-12-14); a swipe down shrinks it under the finger and
//  lets it fly home. On Mac, a borderless window stays in the current Space.
//
//  Not `navigationTransition(.zoom)`: that zooms the whole cover, bars, close button and
//  black page included, out of the thumbnail, and its own swipe-down dragged a second copy
//  of the picture past the page (2026-11-30 … 12-14).
//
//  The iPhone and iPad pager is LazyPager by Brian Floersch
//  (https://github.com/gh123man/SwiftUI-LazyPager, MIT): a `UIScrollView` pager of
//  zooming `UIScrollView`s, the part SwiftUI still has no API for.
//

import SwiftUI
#if os(iOS)  // LazyPager does not compile for visionOS (`UIScreen`); it pages with the ScrollView below.
import LazyPager
#endif

/// A photograph and the row thumbnail that can stand in while it loads.
public struct GalleryImage: Identifiable, Hashable, Sendable {
  public let url: URL
  public let previewURL: URL?
  /// Width over height, where it is known before the picture is.
  public var aspect: CGFloat?
  /// The original's width in pixels, where it is known before the picture is: the Mac's
  /// viewer shows the preview at the size the original will have.
  public var originalWidth: Int?
  var thumbnail: URL { previewURL ?? url }

  static func prefetch(_ images: [Self], around current: Int) {
    Artwork.prefetch([current - 1, current + 1].compactMap { i in
      guard images.indices.contains(i) else { return nil }
      return images[i].url
    })
  }

  public var id: URL { url }

  public init(url: URL, previewURL: URL? = nil, aspect: CGFloat? = nil, originalWidth: Int? = nil) {
    self.url = url
    self.previewURL = previewURL
    self.aspect = aspect
    self.originalWidth = originalWidth
  }
}

#if !os(tvOS)
public extension View {
  /// Opens `images` at `index` over everything. `index` follows the pages, so the row
  /// that opened it can keep the current thumbnail in view and the cover zooms back
  /// into it. Mark each thumbnail with `imageGallerySource(index:in:)`.
  func imageGallery(isPresented: Binding<Bool>,
                    images: [GalleryImage],
                    index: Binding<Int>,
                    title: String?,
                    subtitle: String?,
                    transition namespace: Namespace.ID) -> some View {
#if os(iOS)
    modifier(ImageGalleryPresenter(isPresented: isPresented, images: images, index: index,
                                   title: title, subtitle: subtitle, namespace: namespace))
#elseif os(visionOS)
    fullScreenCover(isPresented: isPresented) {
      ImageGalleryViewer(images: images, index: index, title: title, subtitle: subtitle)
        .navigationTransition(.zoom(sourceID: index.wrappedValue, in: namespace))
    }
#else
    background {
      MacGalleryPresenter(isPresented: isPresented, images: images, index: index,
                          title: title, subtitle: subtitle, namespace: namespace)
    }
#endif
  }

  /// The thumbnail the gallery's picture flies out of and back into (iPhone and iPad).
  /// `cornerRadius` is the thumbnail's own, so the picture leaves and lands in its shape.
  func imageGallerySource(index: Int, in namespace: Namespace.ID,
                          cornerRadius: CGFloat = 10) -> some View {
#if os(iOS)
    modifier(GallerySourceModifier(key: .init(namespace: namespace, index: index),
                                   cornerRadius: cornerRadius))
#elseif os(visionOS)
    matchedTransitionSource(id: index, in: namespace)
#else
    background { MacGallerySource(namespace: namespace, index: index, radius: cornerRadius) }
#endif
  }

  /// The gallery's first picture stands behind a page's words (the title page's hero):
  /// the flying copy covers them, so it fades in over the page before it sets off and out
  /// of it once home, instead of cutting them off. `box` is where the picture is laid out,
  /// filled and kept at its top, in this view's coordinates; nil for this view's bounds.
  @ViewBuilder
  func galleryBackdropSource(in namespace: Namespace.ID?, box: CGRect? = nil) -> some View {
#if os(iOS)
    modifier(GalleryBackdropSourceModifier(key: namespace.map { .init(namespace: $0, index: 0) }, box: box))
#elseif os(visionOS)
    if let namespace { matchedTransitionSource(id: 0, in: namespace) } else { self }
#else
    background {
      if let namespace {
        MacGallerySource(namespace: namespace, index: 0, radius: 0, isBehindWords: true)
      }
    }
#endif
  }

  /// On the picture itself, inside `galleryBackdropSource`: gone while its copy is out.
  func galleryBackdropAway(in namespace: Namespace.ID?) -> some View {
#if os(iOS)
    modifier(GalleryBackdropAwayModifier(key: namespace.map { .init(namespace: $0, index: 0) }))
#elseif os(macOS)
    modifier(MacGalleryAwayModifier(key: namespace.map { .init(namespace: $0, index: 0) }))
#else
    self
#endif
  }
}

public struct ImageGalleryViewer: View {
  let images: [GalleryImage]
  @Binding var index: Int
  let title: String?
  let subtitle: String?
  /// The thumbnails' namespace: the picture flies out of and back into them.
  let sources: Namespace.ID?

  @State private var chromeHidden = false
#if os(iOS)
  /// The bars and the strip fade in once the picture has landed and out as it leaves
  /// (Photos), apart from the tap that hides them.
  @State private var barsUp = false
  @State private var activity = 0
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @State private var flight: GalleryFlight = .opening
  /// The flying picture, in the cover's own coordinates.
  @State private var flyRect: CGRect = .zero
  @State private var flyCorner: CGFloat = 0
  @State private var flyOpacity: Double = 1
  /// The picture inside `flyRect` against filling it from the middle: a hero crops its
  /// picture another way (`Source.box`). 1 and zero for a thumbnail and at rest.
  @State private var flyZoom: CGFloat = 1
  @State private var flyShift: CGSize = .zero
  /// The black behind the picture.
  @State private var backdrop: Double = 0
  /// The cover on screen, in global coordinates (the thumbnails report theirs so).
  @State private var cover: CGRect = .zero
  /// Where the swipe down started and the picture's rect then.
  @State private var dragStart: CGPoint = .zero
  @State private var dragFrom: CGRect = .zero
#endif
  /// Zoomed into the picture: a drag down pans it instead of closing the gallery.
  @State private var zoomed = false
#if os(iOS)
  // Only the strip reads fractional positions. A drag must not reload the pager's pages.
  @State private var swipe = GallerySwipe()
#endif
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  /// The strip is being dragged: its middle preview picks the picture.
  @State private var scrubbing = false
  @State private var stripPosition = ScrollPosition(idType: Int.self)
  @State private var stripWidth: CGFloat = 0
  @Environment(\.dismiss) private var dismiss
#if os(macOS)
  private let thumbnailHeight: CGFloat = 40
#else
  /// The previews follow the text size, like the bar above them.
  @ScaledMetric(relativeTo: .body) private var thumbnailHeight: CGFloat = 30
#endif

  public init(images: [GalleryImage], index: Binding<Int>, title: String?, subtitle: String?,
              sources: Namespace.ID? = nil) {
    self.images = images
    self._index = index
    self.title = title
    self.subtitle = subtitle
    self.sources = sources
  }

  /// The bars and strip show.
  private var chromeVisible: Bool { !chromeHidden }

#if os(macOS)
  @Environment(MacGallerySession.self) private var session: MacGallerySession?
  @State private var embeddedSession = MacGallerySession()
#endif

  public var body: some View {
#if os(iOS)
    GeometryReader { proxy in
      ZStack {
        Color.black.opacity(backdrop)
        gallery
          // Fades, so the bar does not slide in from above the screen.
          .opacity(barsUp ? 1 : 0)
        flyer
          .opacity(flight == .shown ? 0 : flyOpacity)
      }
      .onAppear { open(in: proxy.frame(in: .global)) }
      .onChange(of: proxy.frame(in: .global)) { _, now in cover = now }
    }
    .ignoresSafeArea()
    .statusBarHidden(chromeHidden)
    .persistentSystemOverlays(chromeHidden ? .hidden : .automatic)
    .environment(\.colorScheme, .dark)
    .task(id: activity) {
      guard !voiceOver, !chromeHidden, !scrubbing, flight == .shown else { return }
      do { try await Task.sleep(for: .seconds(3)) } catch { return }
      withAnimation(Self.barsAnimation) { chromeHidden = true }
    }
    .onChange(of: scrubbing) { activity += 1 }
    .onChange(of: index, initial: true) { _, now in
      GalleryImage.prefetch(images, around: now)
      activity += 1
    }
    .onChange(of: index) { _, now in
      // The thumbnail of the picture on screen is the one away, like Photos' tile.
      if let key = sourceKey(now) { GalleryZoomRegistry.shared.hidden = key }
    }
#elseif os(visionOS)
    NavigationStack {
      pager
        .background(Color.black.ignoresSafeArea())
        .navigationTitle(title ?? "")
#if !os(visionOS)
        // visionOS has no navigation subtitle.
        .navigationSubtitle(subtitleLine)
#endif
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close) { dismiss() }
          }
        }
        .toolbarVisibility(chromeHidden ? .hidden : .visible, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { strip }
    }
    .statusBarHidden(chromeHidden)
    .persistentSystemOverlays(chromeHidden ? .hidden : .automatic)
    .environment(\.colorScheme, .dark)
#else
    if images.indices.contains(index) {
      macGallery
    }
#endif
  }

#if os(macOS)
  private var macGallery: some View {
    MacGalleryStage(item: images[index], position: index, sources: sources) {
      MacGalleryControls(session: session ?? embeddedSession, title: title, subtitle: subtitleLine,
                         index: $index, count: images.count) { strip }
    }
    .environment(session ?? embeddedSession)
    .environment(\.colorScheme, .dark)
    .onChange(of: index, initial: true) { _, current in
      GalleryImage.prefetch(images, around: current)
    }
  }
#endif

  /// «TMDB · 3 / 12»: the source, then where you are.
  private var subtitleLine: String {
    let count = images.count > 1 ? "\(index + 1) / \(images.count)" : nil
    return [subtitle, count].compactMap { $0 }.joined(separator: " · ")
  }

  // MARK: Pager

#if os(iOS)
  private var pager: some View {
    LazyPager(data: images, page: $index) { image in
      page(image)
        // The picture sits in the middle of the whole screen, under the bars like in
        // Photos, so hiding them does not move it.
        .ignoresSafeArea()
    }
    .zoomable(min: 1, max: 5)
    .onZoom { _, scale in
      let now = scale > 1.01
      if now != zoomed { zoomed = now }
    }
    .onTap {
      activity += 1
      withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
    }
    .absoluteContentPosition(Binding(
      get: { swipe.position ?? CGFloat(index) },
      set: { swipe.update($0) }
    ))
    .pageSpacing(16)
    .background { PagerInsetKeeper() }
    .background {
      PagerDismissPan(canBegin: { flight == .shown && !zoomed },
                      began: dragBegan, changed: dragChanged, ended: dragEnded)
    }
    .ignoresSafeArea()
  }
#elseif os(visionOS)
  @State private var scrolled: Int?

  private var pager: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 0) {
        ForEach(images.indices, id: \.self) { position in
          page(images[position])
            .containerRelativeFrame([.horizontal, .vertical])
            .id(position)
        }
      }
      .scrollTargetLayout()
    }
    .scrollTargetBehavior(.paging)
    .scrollIndicators(.never)
    .scrollPosition(id: $scrolled)
    .onAppear { scrolled = index }
    .onChange(of: scrolled) { _, now in
      if let now, now != index { index = now }
    }
    .onChange(of: index) { _, now in
      if scrolled != now { withAnimation(.easeOut(duration: 0.25)) { scrolled = now } }
    }
  }

#endif

  @ViewBuilder
  private func page(_ image: GalleryImage) -> some View {
#if os(iOS)
    GalleryPicture(item: image, mode: .fit)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
#else
    CachedRemoteImage(url: image.url, contentMode: .fit) {
      // The row's thumbnail, sharp enough to look at while the big one loads.
      CachedRemoteImage(url: image.previewURL, contentMode: .fit)
        .overlay { ProgressView() }
    } failure: {
      Image(systemName: "photo.badge.exclamationmark")
        .font(.largeTitle)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
#endif
  }

  // MARK: Previews

  /// Paging transfers the expanded width between neighbours. While scrubbing the strip
  /// itself on touch devices, keep every target the same width until the scroll (including inertia) ends.
  @ViewBuilder
  private var strip: some View {
    if images.count > 1 {
      ScrollView(.horizontal) {
        LazyHStack(spacing: Self.previewSpacing) {
          ForEach(images.indices, id: \.self) { position in
            thumbnail(position)
          }
        }
        .scrollTargetLayout()
#if os(macOS)
        // Animate the layout transaction so neighbours move with the expanding cell.
        .animation(macStripAnimation, value: interactivePage ?? CGFloat(index))
#endif
      }
      .scrollIndicators(.never)
#if !os(macOS)
      .scrollClipDisabled()
      // Any preview can sit in the middle, the first and the last too.
      .contentMargins(.horizontal, max(0, (stripWidth - narrowWidth) / 2), for: .scrollContent)
#endif
      .scrollPosition($stripPosition, anchor: .center)
#if os(macOS)
      .frame(height: thumbnailHeight * 2)
#else
      .frame(height: thumbnailHeight)
#endif
      .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 }
      .padding(.vertical, 8)
      .onScrollPhaseChange { _, phase in
        if phase == .interacting, !scrubbing {
          scrubbing = true
        } else if phase == .idle, scrubbing {
          withAnimation(stripAnimation) {
            scrubbing = false
            stripPosition.scrollTo(id: index, anchor: .center)
          }
        }
      }
      .onChange(of: stripPosition.viewID(type: Int.self)) { _, middle in
        if scrubbing, let middle, middle != index { index = middle }
      }
      .onAppear {
        stripPosition.scrollTo(id: index, anchor: .center)
      }
      .onChange(of: index) { _, now in
        guard !scrubbing else { return }
        withAnimation(stripAnimation) { stripPosition.scrollTo(id: now, anchor: .center) }
      }
      .opacity(chromeVisible ? 1 : 0)
      .allowsHitTesting(chromeVisible)
    }
  }

#if os(macOS)
  private static let previewSpacing: CGFloat = 4

  private var macStripAnimation: Animation? {
    guard !reduceMotion else { return nil }
    return interactivePage == nil ? .smooth(duration: 0.22) : .interactiveSpring(duration: 0.12)
  }
#else
  private static let previewSpacing: CGFloat = 3
#endif
  private var stripAnimation: Animation? { reduceMotion ? nil : .smooth(duration: 0.17) }

  /// Upright like Photos' previews.
  private var narrowWidth: CGFloat {
#if os(macOS)
    thumbnailHeight
#else
    (thumbnailHeight * 2 / 3).rounded()
#endif
  }

  private var interactivePage: CGFloat? {
#if os(iOS)
    swipe.position
#elseif os(macOS)
    session?.swipePosition
#else
    nil
#endif
  }

  private func thumbnail(_ position: Int) -> some View {
    let page = interactivePage
    let distance = abs(CGFloat(position) - (page ?? CGFloat(index)))
#if os(macOS)
    let expansion = max(0, 1 - distance)
#else
    let expansion = scrubbing ? 0 : max(0, 1 - distance)
#endif
    let image = images[position]
    return Button {
      guard position != index else { return }
      index = position
    } label: {
      // The row's own decode, already in memory: a strip-sized one left the previews
      // blank while the bar faded in.
#if os(macOS)
      CachedRemoteImage(url: image.thumbnail, contentMode: .fill)
        .frame(width: thumbnailHeight * 2, height: thumbnailHeight * 2)
        .frame(width: narrowWidth * (1 + expansion))
        .background(Color(white: 0.15))
        .overlay { Color.black.opacity(0.35 * (1 - Double(expansion))) }
        .clipShape(.rect(cornerRadius: 5))
        .contentShape(Rectangle())
#else
      CachedRemoteImage(url: image.thumbnail, contentMode: .fill)
        .frame(width: narrowWidth + (thumbnailHeight - narrowWidth) * expansion, height: thumbnailHeight)
        .background(Color(white: 0.15))
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .padding(.horizontal, 10 * expansion)
        // The fill crop extends over neighbouring buttons even after clipping.
        .contentShape(Rectangle())
#endif
    }
    .buttonStyle(.plain)
#if !os(macOS)
    .animation(page == nil && !scrubbing ? stripAnimation : nil, value: index)
#endif
    .id(position)
    .accessibilityIdentifier("piratic.viewer.thumbnail.\(position)")
    .accessibilityLabel(Text(verbatim: "\(position + 1) / \(images.count)"))
    .accessibilityAddTraits(position == index ? .isSelected : [])
  }
}
#if os(iOS)
@Observable
private final class GallerySwipe {
  var position: CGFloat?

  func update(_ value: CGFloat) {
    // At rest the discrete binding owns the selection again, including taps on distant items.
    let next = value.isFinite && abs(value - value.rounded()) > 0.0001 ? value : nil
    if position != next { position = next }
  }
}

/// Keeps LazyPager's pages where they belong when the bars hide or come back.
/// LazyPager cancels its safe area with a content inset that it only recomputes on a
/// page change or a size change, so hiding the bars left the picture 86 pt up on the
/// iPad and showing them left it as far down (iOS 27.3 simulator, 2026-12-02). This
/// view lies under the pager with the same frame, so it hears the same safe-area
/// change, and redoes LazyPager's own inset arithmetic at that moment, inside the
/// bars' animation.
private struct PagerInsetKeeper: UIViewRepresentable {
  func makeUIView(context: Context) -> Probe { Probe() }
  func updateUIView(_ view: Probe, context: Context) {}

  final class Probe: UIView {
    private weak var pager: UIScrollView?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func safeAreaInsetsDidChange() {
      super.safeAreaInsetsDidChange()
      refit()
      // The pager hears the change in the same pass, maybe after this view.
      DispatchQueue.main.async { [weak self] in self?.refit() }
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { DispatchQueue.main.async { [weak self] in self?.refit() } }
    }

    private func refit() {
      guard let pager = pager ?? lazyPagerScrollView(near: self) else { return }
      self.pager = pager
      let safe = pager.safeAreaInsets
      let inset = UIEdgeInsets(top: -safe.top, left: -safe.left,
                               bottom: -safe.bottom, right: -safe.right)
      guard pager.contentInset != inset else { return }
      pager.contentInset = inset
      // A sideways pager rests at the top of its content.
      if !pager.isTracking, !pager.isDecelerating {
        pager.contentOffset.y = -pager.adjustedContentInset.top
      }
    }
  }
}

// MARK: - The flight (iPhone, iPad)

/// Where the picture is between the thumbnail and the screen.
private enum GalleryFlight {
  /// Flying out of the thumbnail.
  case opening
  /// Resting in the pager.
  case shown
  /// Following a swipe down.
  case dragging
  /// Flying back into the thumbnail (or fading, with none on screen).
  case closing
}

extension ImageGalleryViewer {
  /// Photos' timing: a short spring, no overshoot you could see.
  private static let flightAnimation = Animation.spring(duration: 0.4, bounce: 0.08)
  private static let barsAnimation = Animation.easeInOut(duration: 0.2)
  /// A page's words going under the picture and coming back (`galleryBackdropSource`).
  private static let wordsAnimation = Animation.easeOut(duration: 0.12)

  /// The pager under its bar, the strip under it.
  var gallery: some View {
    NavigationStack {
      pager
        // Only while the picture rests; the flying copy stands in for it the rest of the
        // time, at the same place, so the swap never shows.
        .opacity(flight == .shown ? 1 : 0)
        .containerBackground(.clear, for: .navigation)
        .navigationTitle(title ?? "")
        .navigationSubtitle(subtitleLine)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarTrailing) {
            Button(role: .close) { close() }
          }
        }
        .toolbarVisibility(chromeVisible ? .visible : .hidden, for: .navigationBar)
        .safeAreaInset(edge: .bottom) { strip }
    }
  }

  /// The picture alone, cut to the rect it flies through: the thumbnail's crop and
  /// corners at one end, the whole picture at the other.
  var flyer: some View {
    let image = images.indices.contains(index) ? images[index] : images.first
    return ZStack {
      if let image {
        GalleryPicture(item: image, mode: .fill)
          .scaleEffect(flyZoom)
          .offset(flyShift)
      }
    }
    .frame(width: max(flyRect.width, 1), height: max(flyRect.height, 1))
    .clipShape(RoundedRectangle(cornerRadius: flyCorner, style: .continuous))
    .position(x: flyRect.midX, y: flyRect.midY)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }

  private func sourceKey(_ position: Int) -> GalleryZoomRegistry.Key? {
    sources.map { GalleryZoomRegistry.Key(namespace: $0, index: position) }
  }

  /// The thumbnail of `position` in the cover's coordinates, when it is on screen.
  private func source(_ position: Int, in cover: CGRect? = nil) -> FlightSource? {
    let cover = cover ?? self.cover
    guard let key = sourceKey(position),
          let source = GalleryZoomRegistry.shared.sources[key] else { return nil }
    let rect = source.frame.offsetBy(dx: -cover.minX, dy: -cover.minY)
    guard rect.width > 1, rect.height > 1,
          rect.intersects(CGRect(origin: .zero, size: cover.size)) else { return nil }
    guard let box = source.box else { return FlightSource(rect: rect, cornerRadius: source.cornerRadius) }
    // The picture as the hero lays it out, against the flyer's own fill of `rect`.
    let aspect = pictureSize(position) ?? CGSize(width: 16, height: 9)
    let drawn = max(box.width / aspect.width, box.height / aspect.height)
    let filled = max(rect.width / aspect.width, rect.height / aspect.height)
    return FlightSource(rect: rect, cornerRadius: source.cornerRadius, zoom: drawn / filled,
                        shift: CGSize(width: box.midX - rect.width / 2,
                                      height: box.minY + aspect.height * drawn / 2 - rect.height / 2),
                        isBehindWords: true)
  }

  private struct FlightSource {
    let rect: CGRect
    let cornerRadius: CGFloat
    var zoom: CGFloat = 1
    var shift: CGSize = .zero
    var isBehindWords = false
  }

  /// The picture's own size, or anything of its proportions.
  private func pictureSize(_ position: Int) -> CGSize? {
    guard images.indices.contains(position) else { return nil }
    let image = images[position]
    // Full-size decodes only: any other size of the URL is centre-cropped to some
    // tile's shape (the strip's squares, a card), not the picture's own.
    let size = (Artwork.cachedImage(for: image.url)
                ?? image.previewURL.flatMap { Artwork.cachedImage(for: $0) })?.size
    if let size, size.width > 0, size.height > 0 { return size }
    return image.aspect.map { CGSize(width: $0, height: 1) }
  }

  /// Where the pager shows the picture: fitted to the whole screen, as `page` draws it.
  private func restingRect(_ position: Int, in cover: CGRect? = nil) -> CGRect {
    let cover = cover ?? self.cover
    let bounds = CGRect(origin: .zero, size: cover.size)
    let aspect = pictureSize(position)
      ?? source(position, in: cover)?.rect.size
      ?? CGSize(width: 16, height: 9)
    let scale = min(bounds.width / aspect.width, bounds.height / aspect.height)
    let fitted = CGSize(width: aspect.width * scale, height: aspect.height * scale)
    return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                  width: fitted.width, height: fitted.height)
  }

  // MARK: Opening

  func open(in frame: CGRect) {
    cover = frame
    let target = restingRect(index, in: frame)
    var isBehindWords = false
    if let from = source(index, in: frame) {
      flyRect = from.rect
      flyCorner = from.cornerRadius
      flyZoom = from.zoom
      flyShift = from.shift
      isBehindWords = from.isBehindWords
      if isBehindWords { flyOpacity = 0 }
    } else {
      // No thumbnail to come out of: grow in where it rests.
      flyRect = target.insetBy(dx: target.width * 0.06, dy: target.height * 0.06)
      flyOpacity = 0
    }
    backdrop = 0
    // The first frame shows the picture on the thumbnail; the thumbnail goes and the
    // flight starts after it, so the slot is never empty with nothing over it.
    DispatchQueue.main.async {
      guard isBehindWords else { return takeOff(to: target) }
      // Over the page's words first, in place, then away with it.
      withAnimation(Self.wordsAnimation) { flyOpacity = 1 } completion: { takeOff(to: target) }
    }
  }

  private func takeOff(to target: CGRect) {
    guard flight == .opening else { return }
    if let key = sourceKey(index) { GalleryZoomRegistry.shared.hidden = key }
    withAnimation(Self.flightAnimation) {
      flyRect = target
      flyCorner = 0
      flyZoom = 1
      flyShift = .zero
      flyOpacity = 1
      backdrop = 1
    } completion: {
      guard flight == .opening else { return }
      land()
    }
  }

  /// The bars fade in over the landed copy, then the pager takes its place.
  private func land() {
    withAnimation(Self.barsAnimation) { barsUp = true } completion: {
      guard flight == .opening || flight == .dragging else { return }
      flight = .shown
      activity += 1
    }
  }

  // MARK: Closing

  /// The close button, or a swipe down let go: the picture flies back into its thumbnail
  /// (the row has kept it in view), the black fades, then the cover goes without a slide.
  func close() {
    switch flight {
    case .shown:
      flyRect = restingRect(index)
      flyCorner = 0
      flyOpacity = 1
      flight = .closing
      withAnimation(.easeOut(duration: 0.12)) { barsUp = false }
      // The copy takes the pager's place in this frame, then flies.
      DispatchQueue.main.async { flyHome() }
    case .dragging:
      flight = .closing
      flyHome()
    case .opening, .closing:
      return
    }
  }

  private func flyHome() {
    let home = source(index)
    withAnimation(Self.flightAnimation) {
      if let home {
        flyRect = home.rect
        flyCorner = home.cornerRadius
        flyZoom = home.zoom
        flyShift = home.shift
      } else {
        flyRect = flyRect.insetBy(dx: flyRect.width * 0.08, dy: flyRect.height * 0.08)
        flyOpacity = 0
      }
      backdrop = 0
    } completion: {
      GalleryZoomRegistry.shared.hidden = nil
      guard home?.isBehindWords == true else { return leave() }
      // On the picture it came from: the page's words come back through it.
      withAnimation(Self.wordsAnimation) { flyOpacity = 0 } completion: { leave() }
    }
  }

  private func leave() {
    withTransaction(\.disablesAnimations, true) { dismiss() }
  }

  // MARK: Swipe down

  func dragBegan(_ location: CGPoint) {
    guard flight == .shown else { return }
    dragStart = CGPoint(x: location.x - cover.minX, y: location.y - cover.minY)
    dragFrom = restingRect(index)
    flyRect = dragFrom
    flyCorner = 0
    flyOpacity = 1
    flight = .dragging
    withAnimation(Self.barsAnimation) { barsUp = false }
  }

  /// The picture stays under the finger and shrinks the further down it goes; the black
  /// thins out faster, so the page shows through well before the picture is home.
  func dragChanged(_ translation: CGPoint) {
    guard flight == .dragging, cover.height > 0 else { return }
    let progress = max(0, translation.y) / cover.height
    let scale = max(0.5, 1 - progress)
    let origin = CGPoint(
      x: dragStart.x + translation.x + (dragFrom.minX - dragStart.x) * scale,
      y: dragStart.y + translation.y + (dragFrom.minY - dragStart.y) * scale)
    flyRect = CGRect(origin: origin,
                     size: CGSize(width: dragFrom.width * scale, height: dragFrom.height * scale))
    backdrop = max(0, 1 - progress * 3)
  }

  /// Down and moving down (or far enough): home. Otherwise back to rest.
  func dragEnded(_ translation: CGPoint, _ velocity: CGPoint, cancelled: Bool) {
    guard flight == .dragging else { return }
    let goes = !cancelled && (velocity.y > 300 || (translation.y > 90 && velocity.y > -50))
    if goes {
      close()
      return
    }
    withAnimation(Self.flightAnimation) {
      flyRect = dragFrom
      backdrop = 1
    } completion: {
      guard flight == .dragging else { return }
      land()
    }
  }
}

// MARK: - Thumbnails

/// Where each gallery thumbnail is on screen, and the one whose picture is out.
@MainActor @Observable
final class GalleryZoomRegistry {
  static let shared = GalleryZoomRegistry()

  struct Key: Hashable {
    let namespace: Namespace.ID
    let index: Int
  }

  struct Source {
    var frame: CGRect
    var cornerRadius: CGFloat
    /// A hero's picture box in `frame`'s coordinates (`galleryBackdropSource`).
    var box: CGRect?
  }

  /// Global frames, written as the rows scroll: nobody redraws for them.
  @ObservationIgnored var sources: [Key: Source] = [:]
  /// Hidden like Photos' tile while its picture is out, so it never shows twice.
  var hidden: Key?
}

private struct GallerySourceModifier: ViewModifier {
  let key: GalleryZoomRegistry.Key
  let cornerRadius: CGFloat

  func body(content: Content) -> some View {
    content
      .opacity(GalleryZoomRegistry.shared.hidden == key ? 0 : 1)
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
        GalleryZoomRegistry.shared.sources[key] = .init(frame: frame, cornerRadius: cornerRadius)
      }
  }
}

private struct GalleryBackdropSourceModifier: ViewModifier {
  let key: GalleryZoomRegistry.Key?
  let box: CGRect?

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
        guard let key else { return }
        GalleryZoomRegistry.shared.sources[key] = .init(
          frame: frame, cornerRadius: 0, box: box ?? CGRect(origin: .zero, size: frame.size))
      }
  }
}

private struct GalleryBackdropAwayModifier: ViewModifier {
  let key: GalleryZoomRegistry.Key?

  func body(content: Content) -> some View {
    content.opacity(key != nil && GalleryZoomRegistry.shared.hidden == key ? 0 : 1)
  }
}

/// A full-screen cover with nothing of its own: no slide up, no page behind the picture.
/// The viewer draws the black and flies the picture itself.
private struct ImageGalleryPresenter: ViewModifier {
  @Binding var isPresented: Bool
  let images: [GalleryImage]
  @Binding var index: Int
  let title: String?
  let subtitle: String?
  let namespace: Namespace.ID
  @State private var coverShown = false

  func body(content: Content) -> some View {
    content
      .onChange(of: isPresented, initial: true) { _, now in
        guard now != coverShown else { return }
        withTransaction(\.disablesAnimations, true) { coverShown = now }
      }
      .fullScreenCover(isPresented: Binding(
        get: { coverShown },
        set: { now in
          coverShown = now
          if !now {
            GalleryZoomRegistry.shared.hidden = nil
            isPresented = false
          }
        })) {
        ImageGalleryViewer(images: images, index: $index, title: title, subtitle: subtitle,
                           sources: namespace)
          .presentationBackground(.clear)
      }
  }
}

// MARK: - UIKit

/// LazyPager's scroll view: the view of its `ViewDataProvider` controller, near `probe`.
@MainActor
private func lazyPagerScrollView(near probe: UIView) -> UIScrollView? {
  var ancestor = probe.superview
  for _ in 0..<6 {
    guard let root = ancestor else { return nil }
    var queue: [UIView] = [root]
    while !queue.isEmpty {
      let view = queue.removeFirst()
      if let scroll = view as? UIScrollView,
         let owner = scroll.next as? UIViewController,
         String(describing: type(of: owner)).hasPrefix("ViewDataProvider") {
        return scroll
      }
      queue.append(contentsOf: view.subviews)
    }
    ancestor = root.superview
  }
  return nil
}

/// Photos' swipe down, on LazyPager's own scroll view: a one-finger pan that starts only
/// downwards and only while the picture is not zoomed in. The pager's pans (paging, the
/// zoomed picture's) wait for it to fail, which a sideways or zoomed drag does at once.
private struct PagerDismissPan: UIViewRepresentable {
  let canBegin: () -> Bool
  let began: (CGPoint) -> Void
  let changed: (CGPoint) -> Void
  let ended: (CGPoint, CGPoint, Bool) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> Probe {
    let probe = Probe()
    probe.coordinator = context.coordinator
    return probe
  }

  func updateUIView(_ view: Probe, context: Context) {
    context.coordinator.parent = self
  }

  final class Probe: UIView {
    weak var coordinator: Coordinator?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self, let pager = lazyPagerScrollView(near: self) else { return }
        self.coordinator?.install(on: pager)
      }
    }
  }

  @MainActor
  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var parent: PagerDismissPan
    private var pan: UIPanGestureRecognizer?

    init(_ parent: PagerDismissPan) { self.parent = parent }

    func install(on pager: UIScrollView) {
      guard pan?.view !== pager else { return }
      pan?.view?.removeGestureRecognizer(pan!)
      let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      pager.addGestureRecognizer(pan)
      self.pan = pan
    }

    @objc private func handle(_ pan: UIPanGestureRecognizer) {
      let translation = pan.translation(in: nil)
      switch pan.state {
      case .began:
        // Where the finger went down, not where the pan was recognised.
        let location = pan.location(in: nil)
        parent.began(CGPoint(x: location.x - translation.x, y: location.y - translation.y))
        parent.changed(translation)
      case .changed:
        parent.changed(translation)
      case .ended:
        parent.ended(translation, pan.velocity(in: nil), false)
      case .cancelled, .failed:
        parent.ended(translation, pan.velocity(in: nil), true)
      default:
        break
      }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let pan = gestureRecognizer as? UIPanGestureRecognizer, parent.canBegin() else {
        return false
      }
      let velocity = pan.velocity(in: pan.view)
      return velocity.y > 0 && velocity.y > abs(velocity.x)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
      guard let mine = gestureRecognizer.view, other is UIPanGestureRecognizer,
            let scroll = other.view as? UIScrollView else { return false }
      return scroll.isDescendant(of: mine)
    }
  }
}

#endif

#endif

#if os(iOS)
/// Keep the row's decode on screen from the first frame, including on a failed upgrade.
private struct GalleryPicture: View {
  let item: GalleryImage
  let mode: ContentMode

  var body: some View {
    ArtworkImage(url: item.url,
                 transaction: Transaction(animation: .easeOut(duration: 0.18))) { phase in
      ZStack {
        if let under = underlay(isLoaded: phase.image != nil) {
          Image(uiImage: under).resizable().aspectRatio(contentMode: mode)
        } else if phase.image != nil {
          EmptyView()
        } else if let preview = item.previewURL {
          CachedRemoteImage(url: preview, contentMode: mode) { Color.clear } failure: {
            Image(systemName: "photo.badge.exclamationmark")
          }
        } else if phase.error != nil {
          Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
        } else {
          Color.clear
        }
        if let image = phase.image {
          image.resizable().aspectRatio(contentMode: mode).transition(.opacity)
        }
      }
    }
    .id(item)
  }

  /// The preview stays under the large picture: fading one out as the other came in let
  /// the black through, and the picture dimmed for a moment. A tile's crop has another
  /// shape and would show around it, so that one does go.
  private func underlay(isLoaded: Bool) -> UIImage? {
    if isLoaded { return Artwork.cachedImage(for: item.thumbnail) }
    return Artwork.cachedImage(for: item.url)
      ?? Artwork.cachedImage(for: item.thumbnail)
      ?? Artwork.anyCachedImage(for: item.thumbnail)
  }
}
#endif
