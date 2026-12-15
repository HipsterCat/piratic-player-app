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
//  lets it fly home. On the Mac it is a big sheet paged with the trackpad or the arrow keys.
//
//  Not `navigationTransition(.zoom)`: that zooms the whole cover, bars, close button and
//  black page included, out of the thumbnail, and its own swipe-down dragged a second copy
//  of the picture past the page (2026-11-30 … 12-14).
//
//  The iPhone and iPad pager is LazyPager by Brian Floersch
//  (https://github.com/gh123man/SwiftUI-LazyPager, MIT): a `UIScrollView` pager of
//  zooming `UIScrollView`s, the part SwiftUI still has no API for.
//

#if !os(tvOS)
import SwiftUI
#if os(iOS)  // LazyPager does not compile for visionOS (`UIScreen`); it pages with the ScrollView below.
import LazyPager
#endif

/// One picture: `url` is shown, `previewURL` (the thumbnail the row already loaded)
/// stands in while it loads.
public struct GalleryImage: Identifiable, Hashable, Sendable {
  public let url: URL
  public let previewURL: URL?
  public var id: URL { url }

  public init(url: URL, previewURL: URL? = nil) {
    self.url = url
    self.previewURL = previewURL
  }
}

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
    sheet(isPresented: isPresented) {
      ImageGalleryViewer(images: images, index: index, title: title, subtitle: subtitle)
        .frame(idealWidth: ImageGalleryViewer.macSize.width,
               idealHeight: ImageGalleryViewer.macSize.height)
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
    self
#endif
  }
}

public struct ImageGalleryViewer: View {
  let images: [GalleryImage]
  @Binding var index: Int
  let title: String?
  let subtitle: String?
  /// The thumbnails' namespace: the picture flies out of and back into them (iPhone, iPad).
  let sources: Namespace.ID?

  @State private var chromeHidden = false
#if os(iOS)
  /// The bars and the strip fade in once the picture has landed and out as it leaves
  /// (Photos), apart from the tap that hides them.
  @State private var barsUp = false
  @State private var flight: GalleryFlight = .opening
  /// The black and the flying picture, in the cover's own coordinates.
  @State private var flyer = GalleryFlightView()
  /// The cover on screen, in global coordinates (the thumbnails report theirs so).
  @State private var cover: CGRect = .zero
  /// Where the swipe down started and the picture's rect then.
  @State private var dragStart: CGPoint = .zero
  @State private var dragFrom: CGRect = .zero
#endif
  /// Zoomed into the picture: a drag down pans it instead of closing the gallery.
  @State private var zoomed = false
  /// The preview shown square in the strip: the current picture once paging and
  /// scrubbing have stopped, none while they go on (Photos).
  @State private var settled: Int?
  /// The strip is being dragged: its middle preview picks the picture.
  @State private var scrubbing = false
  @State private var stripPosition = ScrollPosition(idType: Int.self)
  @State private var stripWidth: CGFloat = 0
  @Environment(\.dismiss) private var dismiss
  /// The previews follow the text size, like the bar above them.
  @ScaledMetric(relativeTo: .body) private var thumbnailHeight: CGFloat = 30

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
  /// Most of the screen: the pictures are bigger than any Mac window shows them.
  static var macSize: CGSize {
    let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
    return CGSize(width: screen.width * 0.85, height: screen.height * 0.85)
  }
#endif

  public var body: some View {
#if os(iOS)
    GeometryReader { proxy in
      ZStack {
        GalleryFlightLayer(flyer: flyer)
          .allowsHitTesting(false)
          .accessibilityHidden(true)
        gallery
          // Fades, so the bar does not slide in from above the screen.
          .opacity(barsUp ? 1 : 0)
      }
      .onAppear { open(in: proxy.frame(in: .global)) }
      .onChange(of: proxy.frame(in: .global)) { _, now in cover = now }
    }
    .ignoresSafeArea()
    .statusBarHidden(chromeHidden)
    .persistentSystemOverlays(chromeHidden ? .hidden : .automatic)
    .environment(\.colorScheme, .dark)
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
    VStack(spacing: 0) {
      header
      pager
      strip
    }
    .background(Color.black)
    .environment(\.colorScheme, .dark)
    .focusable()
    .focusEffectDisabled()
    .onKeyPress(.leftArrow) { step(-1); return .handled }
    .onKeyPress(.rightArrow) { step(1); return .handled }
#endif
  }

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
      withAnimation(.easeInOut(duration: 0.2)) { chromeHidden.toggle() }
    }
    .pageSpacing(16)
    .background { PagerInsetKeeper() }
    .background {
      PagerDismissPan(canBegin: { flight == .shown && !zoomed },
                      began: dragBegan, changed: dragChanged, ended: dragEnded)
    }
    .ignoresSafeArea()
  }
#else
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

  private var header: some View {
    ZStack {
      VStack(spacing: 2) {
        if let title {
          Text(verbatim: title).font(.headline)
        }
        if !subtitleLine.isEmpty {
          Text(verbatim: subtitleLine).font(.subheadline).foregroundStyle(.secondary)
        }
      }
      .lineLimit(1)
      .padding(.horizontal, 48)
      HStack {
        Spacer()
        Button(role: .close) { dismiss() }
          .keyboardShortcut(.cancelAction)
      }
    }
    .padding()
  }

  private func step(_ offset: Int) {
    index = min(max(index + offset, 0), images.count - 1)
  }
#endif

  private func page(_ image: GalleryImage) -> some View {
    CachedRemoteImage(url: image.url, contentMode: .fit) {
      // The row's thumbnail, sharp enough to look at while the big one loads; the big
      // one fades in over it, no spinner on a picture already there (Sasha, 2026-12-15).
      CachedRemoteImage(url: image.previewURL, contentMode: .fit)
    } failure: {
      Image(systemName: "photo.badge.exclamationmark")
        .font(.largeTitle)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: Previews

  /// Photos' strip: narrow upright previews cropped from each picture, the current
  /// one square with a gap on either side. Dragging it scrubs through the pictures;
  /// the square only grows once the pictures stop moving, so paging or scrubbing
  /// never makes the strip jump under the finger. A tap goes to a picture.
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
      }
      .scrollIndicators(.never)
      .scrollClipDisabled()
      // Any preview can sit in the middle, the first and the last too.
      .contentMargins(.horizontal, max(0, (stripWidth - narrowWidth) / 2), for: .scrollContent)
      .scrollPosition($stripPosition, anchor: .center)
      .frame(height: thumbnailHeight)
      .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 }
      .padding(.vertical, 8)
      .onScrollPhaseChange { _, phase in
        if phase == .interacting, !scrubbing {
          scrubbing = true
          withAnimation(Self.stripAnimation) { settled = nil }
        } else if phase == .idle, scrubbing {
          scrubbing = false
          // An animation started inside the scroll view's own phase change was
          // dropped, so the square popped in: grow it on the next turn instead.
          Task { @MainActor in
            if !scrubbing { settle() }
          }
        }
      }
      .onChange(of: stripPosition.viewID(type: Int.self)) { _, middle in
        if scrubbing, let middle, middle != index { index = middle }
      }
      .onAppear {
        settled = index
        stripPosition.scrollTo(id: index, anchor: .center)
      }
      .onChange(of: index) { _, now in
        guard !scrubbing else { return }
        // Paged: the square folds while the pictures move and the strip follows.
        withAnimation(Self.stripAnimation) {
          settled = nil
          stripPosition.scrollTo(id: now, anchor: .center)
        }
      }
      .task(id: index) {
        // Grows back once paging has stopped for a moment.
        try? await Task.sleep(for: .milliseconds(450))
        guard !Task.isCancelled, !scrubbing, settled != index else { return }
        settle()
      }
      .opacity(chromeVisible ? 1 : 0)
      .allowsHitTesting(chromeVisible)
    }
  }

  private static let previewSpacing: CGFloat = 3
  private static let stripAnimation = Animation.smooth(duration: 0.3)

  /// Upright like Photos' previews.
  private var narrowWidth: CGFloat { (thumbnailHeight * 2 / 3).rounded() }

  private func settle() {
    withAnimation(Self.stripAnimation) {
      settled = index
      stripPosition.scrollTo(id: index, anchor: .center)
    }
  }

  private func thumbnail(_ position: Int) -> some View {
    let square = position == settled
    let image = images[position]
    return Button {
      guard position != index else { return }
      index = position
    } label: {
      // The row's own decode, already in memory: a strip-sized one left the previews
      // blank while the bar faded in.
      CachedRemoteImage(url: image.previewURL ?? image.url, contentMode: .fill)
        .frame(width: square ? thumbnailHeight : narrowWidth, height: thumbnailHeight)
        .background(Color(white: 0.15))
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .padding(.horizontal, square ? 10 : 0)
    }
    .buttonStyle(.plain)
    .id(position)
    .accessibilityLabel(Text(verbatim: "\(position + 1) / \(images.count)"))
    .accessibilityAddTraits(position == index ? .isSelected : [])
  }
}
#if os(iOS)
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

  private func sourceKey(_ position: Int) -> GalleryZoomRegistry.Key? {
    sources.map { GalleryZoomRegistry.Key(namespace: $0, index: position) }
  }

  /// The thumbnail of `position` in the cover's coordinates, when it is on screen.
  private func source(_ position: Int, in cover: CGRect? = nil) -> (rect: CGRect, cornerRadius: CGFloat)? {
    let cover = cover ?? self.cover
    guard let key = sourceKey(position),
          let source = GalleryZoomRegistry.shared.sources[key] else { return nil }
    let rect = source.frame.offsetBy(dx: -cover.minX, dy: -cover.minY)
    guard rect.width > 1, rect.height > 1,
          rect.intersects(CGRect(origin: .zero, size: cover.size)) else { return nil }
    return (rect, source.cornerRadius)
  }

  /// Where the pager shows the picture: fitted to the whole screen, as `page` draws it.
  private func restingRect(_ position: Int, in cover: CGRect? = nil) -> CGRect {
    let cover = cover ?? self.cover
    let bounds = CGRect(origin: .zero, size: cover.size)
    var size: CGSize?
    if images.indices.contains(position) {
      // Full-size decodes only: any other size of the URL is centre-cropped to some
      // tile's shape (the strip's squares, a card), not the picture's own.
      size = Self.decoded(images[position])?.size
    }
    let aspect = size.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
      ?? source(position, in: cover)?.rect.size
      ?? CGSize(width: 16, height: 9)
    let scale = min(bounds.width / aspect.width, bounds.height / aspect.height)
    let fitted = CGSize(width: aspect.width * scale, height: aspect.height * scale)
    return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                  width: fitted.width, height: fitted.height)
  }

  /// The best decode of the picture already in memory: the full one, else the row's.
  private static func decoded(_ image: GalleryImage) -> UIImage? {
    Artwork.cachedImage(for: image.url)
      ?? image.previewURL.flatMap { Artwork.cachedImage(for: $0) }
  }

  /// Hands the flying copy the picture on screen now: whatever is decoded at once, the
  /// full one crossfaded in when it arrives.
  private func dress(_ position: Int) {
    guard images.indices.contains(position) else { return }
    let image = images[position]
    flyer.show(Self.decoded(image), for: image.url)
  }

  // MARK: Opening

  func open(in frame: CGRect) {
    cover = frame
    let target = restingRect(index, in: frame)
    dress(index)
    let start: GalleryFlightView.Pose
    if let from = source(index, in: frame) {
      start = .init(rect: from.rect, cornerRadius: from.cornerRadius, backdrop: 0)
    } else {
      // No thumbnail to come out of: grow in where it rests.
      start = .init(rect: target.insetBy(dx: target.width * 0.06, dy: target.height * 0.06),
                    cornerRadius: 0, backdrop: 0, picture: 0)
    }
    flyer.set(start)
    // The first frame shows the picture on the thumbnail; the thumbnail goes and the
    // flight starts after it, so the slot is never empty with nothing over it.
    DispatchQueue.main.async {
      if let key = sourceKey(index) { GalleryZoomRegistry.shared.hidden = key }
      flyer.animate(to: .init(rect: target, cornerRadius: 0, backdrop: 1)) {
        guard flight == .opening else { return }
        land()
      }
    }
  }

  /// The bars fade in over the landed copy, then the pager takes its place.
  private func land() {
    withAnimation(Self.barsAnimation) { barsUp = true } completion: {
      guard flight == .opening || flight == .dragging else { return }
      flight = .shown
      // The pager is drawn over the copy from this frame; the copy goes in the next.
      DispatchQueue.main.async {
        if flight == .shown { flyer.pictureHidden = true }
      }
    }
  }

  // MARK: Closing

  /// The close button, or a swipe down let go: the picture flies back into its thumbnail
  /// (the row has kept it in view), the black fades, then the cover goes without a slide.
  func close() {
    switch flight {
    case .shown:
      dress(index)
      flyer.set(.init(rect: restingRect(index), cornerRadius: 0, backdrop: 1))
      flyer.pictureHidden = false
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
    let end: GalleryFlightView.Pose
    if let home = source(index) {
      end = .init(rect: home.rect, cornerRadius: home.cornerRadius, backdrop: 0)
    } else {
      let rect = flyer.pose.rect
      end = .init(rect: rect.insetBy(dx: rect.width * 0.08, dy: rect.height * 0.08),
                  cornerRadius: 0, backdrop: 0, picture: 0)
    }
    flyer.animate(to: end) {
      GalleryZoomRegistry.shared.hidden = nil
      withTransaction(\.disablesAnimations, true) { dismiss() }
    }
  }

  // MARK: Swipe down

  func dragBegan(_ location: CGPoint) {
    guard flight == .shown else { return }
    dragStart = CGPoint(x: location.x - cover.minX, y: location.y - cover.minY)
    dragFrom = restingRect(index)
    dress(index)
    flyer.set(.init(rect: dragFrom, cornerRadius: 0, backdrop: 1))
    flyer.pictureHidden = false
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
    flyer.set(.init(rect: CGRect(origin: origin, size: CGSize(width: dragFrom.width * scale,
                                                              height: dragFrom.height * scale)),
                    cornerRadius: 0, backdrop: max(0, 1 - progress * 3)))
  }

  /// Down and moving down (or far enough): home. Otherwise back to rest.
  func dragEnded(_ translation: CGPoint, _ velocity: CGPoint, cancelled: Bool) {
    guard flight == .dragging else { return }
    let goes = !cancelled && (velocity.y > 300 || (translation.y > 90 && velocity.y > -50))
    if goes {
      close()
      return
    }
    flyer.animate(to: .init(rect: dragFrom, cornerRadius: 0, backdrop: 1)) {
      guard flight == .dragging else { return }
      land()
    }
  }
}

// MARK: - The flying copy

/// The black and the flying picture as plain UIKit views, moved by Core Animation: a
/// SwiftUI frame animation re-laid the picture out on the main thread every frame, and on
/// a previous-generation iPhone the flight and the fade stuttered while the pager and the
/// full-size picture were being built in the same moment (Sasha, 2026-12-15). The render
/// server runs these on its own, whatever the main thread is busy with.
@MainActor
final class GalleryFlightView {
  struct Pose {
    var rect: CGRect
    var cornerRadius: CGFloat
    /// The black's opacity.
    var backdrop: CGFloat
    /// The picture's opacity.
    var picture: CGFloat = 1
  }

  /// Made on first use: the viewer struct, and this with it, is re-created on updates.
  lazy var host = Host()
  private(set) var pose = Pose(rect: .zero, cornerRadius: 0, backdrop: 0)
  private var url: URL?
  private var loading: Task<Void, Never>?

  /// Off while the pager shows the picture, so paging never reveals a copy underneath.
  var pictureHidden: Bool {
    get { host.picture.isHidden }
    set { host.picture.isHidden = newValue }
  }

  func set(_ pose: Pose) {
    self.pose = pose
    UIView.performWithoutAnimation { apply(pose) }
  }

  func animate(to pose: Pose, completion: @escaping @MainActor () -> Void) {
    self.pose = pose
    UIView.animate(springDuration: 0.4, bounce: 0.08, initialSpringVelocity: 0, delay: 0,
                   options: [.allowUserInteraction, .beginFromCurrentState]) {
      self.apply(pose)
    } completion: { _ in
      completion()
    }
  }

  private func apply(_ pose: Pose) {
    host.picture.frame = pose.rect
    host.picture.layer.cornerRadius = pose.cornerRadius
    host.picture.alpha = pose.picture
    host.backdrop.alpha = pose.backdrop
  }

  /// `decoded` at once (the row's picture or the full one), then the full one from
  /// `url`, crossfaded, once it has loaded.
  func show(_ decoded: UIImage?, for url: URL) {
    guard url != self.url || host.picture.image == nil else { return }
    self.url = url
    host.picture.image = decoded
    loading?.cancel()
    loading = Task { @MainActor [weak self] in
      guard let full = try? await Artwork.image(for: url), !Task.isCancelled,
            let self, self.url == url, self.host.picture.image !== full else { return }
      UIView.transition(with: self.host.picture, duration: 0.2, options: .transitionCrossDissolve) {
        self.host.picture.image = full
      }
    }
  }

  final class Host: UIView {
    let backdrop = UIView()
    let picture = UIImageView()

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      backdrop.backgroundColor = .black
      backdrop.alpha = 0
      backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(backdrop)
      picture.contentMode = .scaleAspectFill
      picture.clipsToBounds = true
      picture.layer.cornerCurve = .continuous
      addSubview(picture)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
      super.layoutSubviews()
      backdrop.frame = bounds
    }
  }
}

private struct GalleryFlightLayer: UIViewRepresentable {
  let flyer: GalleryFlightView
  func makeUIView(context: Context) -> GalleryFlightView.Host { flyer.host }
  func updateUIView(_ view: GalleryFlightView.Host, context: Context) {}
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
