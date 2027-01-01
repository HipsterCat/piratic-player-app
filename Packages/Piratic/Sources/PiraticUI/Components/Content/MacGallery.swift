#if os(macOS)
import AVFoundation
import SwiftUI

/// A live anchor survives scrolling the source row while the gallery is up.
struct MacGallerySource: NSViewRepresentable {
  let namespace: Namespace.ID
  let index: Int
  let radius: CGFloat
  /// `galleryBackdropSource`: the flying copy covers the page's words.
  var isBehindWords = false

  final class Anchor: NSView {
    var key: Key?
    var radius: CGFloat = 0
    var isBehindWords = false
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  struct Key: Hashable {
    let namespace: Namespace.ID
    let index: Int
  }

  @MainActor private static var anchors: [Key: Anchor] = [:]

  func makeNSView(context: Context) -> Anchor { Anchor() }

  func updateNSView(_ view: Anchor, context: Context) {
    let key = Key(namespace: namespace, index: index)
    if view.key != key { Self.dismantleNSView(view, coordinator: ()) }
    view.key = key
    view.radius = radius
    view.isBehindWords = isBehindWords
    Self.anchors[key] = view
  }

  static func dismantleNSView(_ view: Anchor, coordinator: ()) {
    if let key = view.key, anchors[key] === view { anchors[key] = nil }
  }

  static func target(_ namespace: Namespace.ID?, index: Int, session: MacGallerySession) -> (CGRect, CGFloat, Bool)? {
    guard let namespace, let window = session.window, let view = anchors[Key(namespace: namespace, index: index)],
          let parent = view.window, parent === session.sourceWindow, !view.visibleRect.isEmpty else { return nil }
    let frame = parent.convertToScreen(view.convert(view.bounds, to: nil))
    return (CGRect(x: frame.minX - window.frame.minX, y: window.frame.maxY - frame.maxY,
                   width: frame.width, height: frame.height), view.radius, view.isBehindWords)
  }
}

/// The hero's picture whose copy is out (`galleryBackdropAway`), so it never shows twice.
@MainActor @Observable
final class MacGalleryAway {
  static let shared = MacGalleryAway()
  var key: MacGallerySource.Key?
}

struct MacGalleryAwayModifier: ViewModifier {
  let key: MacGallerySource.Key?

  func body(content: Content) -> some View {
    content.opacity(key != nil && MacGalleryAway.shared.key == key ? 0 : 1)
  }
}

@MainActor @Observable
final class MacGallerySession {
  weak var sourceWindow: NSWindow?
  weak var window: NSWindow?
  var closing = false
  var visible = true
  var zoomed = false
  var swipePosition: CGFloat?
  var finish: () -> Void = {}
  private var hide: Task<Void, Never>?

  func close() {
    guard !closing else { return }
    hide?.cancel()
    closing = true
  }

  /// A click on the black beside the picture (Sasha, 2027-01-01). The second click of a
  /// double one may be what is left of the press that opened the viewer.
  func clickedBeside(_ event: NSEvent?) {
    guard (event?.clickCount ?? 1) == 1 else { return }
    close()
  }

  func wake() {
    guard !closing else { return }
    visible = true
    hide?.cancel()
    hide = Task { [weak self] in
      try? await Task.sleep(for: .seconds(3))
      if !Task.isCancelled { self?.visible = false }
    }
  }
}

/// Its own window over the page: it owns its clicks and Escape, so an app-wide event
/// monitor under it (`InfoPopupHostOverlay`) must let its events through.
final class GalleryWindow: NSWindow {
  override var canBecomeKey: Bool { true }
  let session = MacGallerySession()
  var step: (Int) -> Void = { _ in }
  var previewStep: (CGFloat) -> Void = { _ in }
  private var travel: CGFloat = 0
  private var paged = false

  override func performClose(_ sender: Any?) { session.close() }

  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .keyDown:
      switch event.keyCode {
      case 53: session.close(); return
      case 123, 124: step(event.keyCode == 123 ? -1 : 1); return
      default: break
      }
    case .mouseMoved, .leftMouseDown, .leftMouseDragged:
      session.wake()
    case .scrollWheel:
      session.wake()
      if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
        session.swipePosition = nil
        travel = 0
        break
      }
      guard !session.zoomed, event.locationInWindow.y > 115 else { break }
      if event.phase == .began || event.phase == .mayBegin || event.phase.isEmpty && paged {
        travel = 0
        paged = false
      }
      if event.momentumPhase.isEmpty, !paged, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
        travel += event.scrollingDeltaX
        let threshold: CGFloat = 35
        if abs(travel) >= threshold {
          paged = true
          step(travel < 0 ? 1 : -1)
        } else if !event.phase.isEmpty {
          previewStep(-travel / threshold)
        }
        return
      }
    default: break
    }
    super.sendEvent(event)
  }
}

struct MacGalleryPresenter: NSViewRepresentable {
  @Binding var isPresented: Bool
  let images: [GalleryImage]
  @Binding var index: Int
  let title: String?
  let subtitle: String?
  let namespace: Namespace.ID

  final class Coordinator {
    fileprivate var window: GalleryWindow?

    @MainActor func tearDown() {
      guard let window else { return }
      MacGalleryAway.shared.key = nil
      let restore = window.isKeyWindow && NSApp.isActive
      window.orderOut(nil)
      if restore, let source = window.session.sourceWindow, source.isVisible { source.makeKey() }
      window.contentView = nil
      self.window = nil
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> NSView { NSView() }

  func updateNSView(_ view: NSView, context: Context) {
    let owner = context.coordinator
    guard isPresented else { owner.tearDown(); return }
    guard owner.window == nil, let parent = view.window, let screen = parent.screen,
          images.indices.contains(index) else { return }
    let window = GalleryWindow(contentRect: screen.frame, styleMask: .borderless,
                               backing: .buffered, defer: false)
    owner.window = window
    window.isReleasedWhenClosed = false
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.animationBehavior = .none
    window.collectionBehavior = [.fullScreenAuxiliary, .transient]
    window.acceptsMouseMovedEvents = true
    // Adding a child window would reset this level below the Dock and menu bar.
    window.level = .popUpMenu
    window.hidesOnDeactivate = true
    let session = window.session
    session.window = window
    let presented = $isPresented
    session.finish = { [weak owner] in
      owner?.tearDown()
      presented.wrappedValue = false
    }
    let selection = $index
    let count = images.count
    window.previewStep = { [weak session] delta in
      session?.swipePosition = min(CGFloat(count - 1), max(0, CGFloat(selection.wrappedValue) + delta))
    }
    window.step = { [weak session] delta in
      guard let session, !session.closing else { return }
      session.wake()
      session.swipePosition = nil
      selection.wrappedValue = min(count - 1, max(0, selection.wrappedValue + delta))
    }
    let root = ImageGalleryViewer(images: images, index: selection, title: title,
                                  subtitle: subtitle, sources: namespace)
      .environment(session)
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    session.sourceWindow = parent
    window.contentView = host
    window.setFrame(screen.frame, display: true)
    window.makeKeyAndOrderFront(nil)
  }

  static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
    coordinator.tearDown()
  }
}

struct MacGalleryStage<Controls: View>: View {
  let item: GalleryImage
  let position: Int
  let sources: Namespace.ID?
  @ViewBuilder let controls: () -> Controls
  @Environment(MacGallerySession.self) private var session
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.displayScale) private var displayScale
  @State private var expanded = false
  /// The copy of a hero's picture lies over it, in place, before it flies and once home.
  @State private var covers = false
  @State private var target: (CGRect, CGFloat, Bool)?
  @State private var loaded: (URL, NSImage)?
  @State private var failed = false

  private var original: NSImage? {
    if let loaded, loaded.0 == item.url { return loaded.1 }
    return Artwork.cachedImage(for: item.url)
  }

  private var preview: NSImage? {
    if let loaded, loaded.0 == item.previewURL { return loaded.1 }
    return item.previewURL.flatMap { Artwork.cachedImage(for: $0) }
      ?? Artwork.anyCachedImage(for: item.url)
      ?? item.previewURL.flatMap { Artwork.anyCachedImage(for: $0) }
  }

  var body: some View {
    GeometryReader { proxy in
      let top = session.window?.screen?.safeAreaInsets.top ?? 0
      let bounds = CGRect(x: 0, y: top, width: proxy.size.width,
                          height: max(1, proxy.size.height - top - 95))
      let full = original
      let image = full ?? preview
      // A resized cache entry can have the original URL. Only the full decode
      // or the source's own word for its width tells us the pixel limit. A preview
      // supplies just the aspect ratio.
      let aspect = image.map { nativeSize($0) } ?? bounds.size
      // Leave room for the 80 pt strip and its bottom inset without shifting the photo.
      let clearance: CGFloat = proxy.size.width < 880 ? 80 : 32
      let available = bounds.insetBy(dx: 0, dy: min(clearance, bounds.height / 4))
      let fitted = AVMakeRect(aspectRatio: aspect, insideRect: available)
      let limit = full == nil ? item.originalWidth.map { CGFloat($0) / displayScale } : aspect.width
      let shrink = min(1, (limit ?? fitted.width) / max(1, fitted.width))
      let size = CGSize(width: fitted.width * shrink, height: fitted.height * shrink)
      let small = target?.0 ?? bounds
      let scale = max(small.width / max(1, size.width), small.height / max(1, size.height))
      let rect = expanded ? bounds : small
      ZStack {
        // Above and below the picture's own view (`GalleryZoomView` has the rest).
        Color.black.opacity(expanded ? 0.9 : 0)
          .onTapGesture { session.clickedBeside(NSApp.currentEvent) }
        Group {
          if let image {
            GalleryZoomView(image: image, size: size, session: session)
              .id(position)
          } else if failed {
            Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
          } else {
            Color.clear
          }
        }
        .task(id: item) {
          guard image == nil, let url = item.previewURL, url != item.url,
                let preview = try? await Artwork.image(for: url),
                !Task.isCancelled, loaded?.0 != item.url else { return }
          loaded = (url, preview)
        }
        .frame(width: bounds.width, height: bounds.height)
        .scaleEffect(expanded || target == nil ? 1 : scale)
        .frame(width: rect.width, height: rect.height)
        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : target?.1 ?? 0))
        .position(x: rect.midX, y: rect.midY)
        // A hero's fades in before the zoom and out after it: at once, it cut the page's
        // words off, and fading on the way it showed the picture twice.
        .opacity(expanded || covers || target?.2 == false ? 1 : 0)
        // They fade by themselves (`MacGalleryControls`) and keep their clicks: a second
        // press on an arrow 3 s later fell through to the black and closed the viewer.
        controls()
          .opacity(expanded ? 1 : 0)
          .allowsHitTesting(expanded)
          .animation(.easeOut(duration: 0.18), value: session.visible)
      }
    }
    .ignoresSafeArea()
    .onAppear {
      target = destination
      session.wake()
      Task { @MainActor in
        guard !session.closing else { return }
        guard target?.2 == true else { return expand() }
        withAnimation(Self.wordsAnimation) { covers = true } completion: {
          guard !session.closing else { return }
          MacGalleryAway.shared.key = sourceKey
          expand()
        }
      }
    }
    .onChange(of: session.closing) { _, closing in
      guard closing else { return }
      target = destination
      let landsOnHero = target?.2 == true
      withAnimation(.easeInOut(duration: 0.21)) {
        expanded = false
        covers = landsOnHero
        if !landsOnHero { MacGalleryAway.shared.key = nil }
      } completion: {
        guard landsOnHero else { return session.finish() }
        MacGalleryAway.shared.key = nil
        withAnimation(Self.wordsAnimation) { covers = false } completion: { session.finish() }
      }
    }
    .task(id: item) {
      session.zoomed = false
      failed = false
      if loaded?.0 != item.url && loaded?.0 != item.previewURL { loaded = nil }
      do {
        let original = try await Artwork.image(for: item.url)
        if !Task.isCancelled { loaded = (item.url, original) }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
  }

  /// A page's words going under the picture and coming back, as on iPhone and iPad.
  private static var wordsAnimation: Animation { .easeOut(duration: 0.12) }

  private var sourceKey: MacGallerySource.Key? { sources.map { .init(namespace: $0, index: position) } }

  private func expand() {
    withAnimation(.easeOut(duration: 0.24)) { expanded = true }
  }

  // NSImage.size is in points and may reflect file DPI. Cap at one backing pixel
  // per source pixel until the user explicitly magnifies the scroll view.
  private func nativeSize(_ image: NSImage) -> CGSize {
    guard let rep = image.representations.max(by: { $0.pixelsWide < $1.pixelsWide }),
          rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return image.size }
    return CGSize(width: CGFloat(rep.pixelsWide) / displayScale,
                  height: CGFloat(rep.pixelsHigh) / displayScale)
  }

  private var destination: (CGRect, CGFloat, Bool)? {
    reduceMotion ? nil : MacGallerySource.target(sources, index: position, session: session)
  }
}

private struct GalleryZoomView: NSViewRepresentable {
  let image: NSImage
  let size: CGSize
  let session: MacGallerySession

  final class Zoom: NSScrollView {
    let canvas = NSView()
    let photo = NSImageView()
    weak var session: MacGallerySession?
    private var pressedBeside: CGPoint?

    override func layout() {
      super.layout()
      canvas.frame.size = bounds.size
      photo.setFrameOrigin(CGPoint(x: (bounds.width - photo.frame.width) / 2,
                                   y: (bounds.height - photo.frame.height) / 2))
    }

    override func magnify(with event: NSEvent) {
      super.magnify(with: event)
      session?.zoomed = magnification > 1.01
    }

    /// The view fills the screen around the picture; the black there is not the picture's.
    private func isOnPhoto(_ event: NSEvent) -> Bool {
      photo.frame.contains(canvas.convert(event.locationInWindow, from: nil))
    }

    override func mouseDown(with event: NSEvent) {
      pressedBeside = isOnPhoto(event) ? nil : event.locationInWindow
    }

    override func mouseUp(with event: NSEvent) {
      defer { pressedBeside = nil }
      // Not a drag: pressed and let go in one place.
      guard let start = pressedBeside, !isOnPhoto(event),
            hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) < 4 else { return }
      session?.clickedBeside(event)
    }

    // No double-click zoom (Sasha 2027-01-01): most files are no larger than they are shown.
    override func smartMagnify(with event: NSEvent) {
      guard isOnPhoto(event) else { return }
      let point = canvas.convert(event.locationInWindow, from: nil)
      setMagnification(magnification > 1.01 ? 1 : 2, centeredAt: point)
      session?.zoomed = magnification > 1.01
    }
  }

  func makeNSView(context: Context) -> Zoom {
    let scroll = Zoom()
    scroll.session = session
    scroll.drawsBackground = false
    scroll.allowsMagnification = true
    scroll.minMagnification = 1
    scroll.maxMagnification = 5
    scroll.photo.wantsLayer = true
    scroll.photo.imageScaling = .scaleProportionallyUpOrDown
    scroll.canvas.addSubview(scroll.photo)
    scroll.documentView = scroll.canvas
    return scroll
  }

  func updateNSView(_ view: Zoom, context: Context) {
    if view.photo.frame.size != size {
      view.photo.frame.size = size
      view.needsLayout = true
    }
    guard view.photo.image !== image else { return }
    if view.photo.image != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let transition = CATransition()
      transition.type = .fade
      transition.duration = 0.16
      view.photo.layer?.add(transition, forKey: "resolution")
    }
    view.photo.image = image
  }
}

struct MacGalleryControls<Strip: View>: View {
  let session: MacGallerySession
  let title: String?
  let subtitle: String
  @Binding var index: Int
  let count: Int
  @ViewBuilder let strip: () -> Strip
  @Environment(\.dismiss) private var dismiss
  @State private var edge: Int?

  var body: some View {
    GeometryReader { proxy in
      let compact = proxy.size.width < 880
      let inset: CGFloat = compact ? 24 : 80
      let stripWidth = min(400, CGFloat(count) * 44 + 36, max(0, proxy.size.width - 2 * inset))
      ZStack(alignment: .bottom) {
        HStack(spacing: 0) {
          if index > 0 { arrow(-1) }
          Spacer()
          if index + 1 < count { arrow(1) }
        }
        .frame(maxHeight: .infinity)
        VStack(spacing: 8) {
          if compact { stripArea(width: stripWidth) }
          ZStack(alignment: .leading) {
            if !compact { stripArea(width: stripWidth).frame(maxWidth: .infinity) }
            VStack(alignment: .leading, spacing: 4) {
              if let title { Text(verbatim: title).font(.headline) }
              if !subtitle.isEmpty { Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .frame(maxWidth: compact || count == 1 ? .infinity : (proxy.size.width - stripWidth) / 2 - inset - 16,
                   alignment: .leading)
            .opacity(session.visible ? 1 : 0)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, inset)
        .padding(.bottom, 27)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      .overlay(alignment: .topTrailing) {
        Button {
          if session.window != nil { session.close() } else { dismiss() }
        } label: {
          Image(systemName: "xmark")
            .font(.title3.weight(.semibold))
            .frame(width: 36, height: 36)
            .background(.black.opacity(0.5), in: Circle())
            .contentShape(Circle())
        }
        .opacity(session.visible ? 1 : 0)
        .accessibilityLabel(Text("Close"))
        .keyboardShortcut(.cancelAction)
        .padding(20)
        .padding(.top, session.window?.screen?.safeAreaInsets.top ?? 0)
      }
      .buttonStyle(.plain)
      .foregroundStyle(.white)
    }
  }

  /// The gaps between the previews, and the whole strip while it is faded out, take the
  /// click: it does not close the viewer.
  private func stripArea(width: CGFloat) -> some View {
    strip()
      .opacity(session.visible ? 1 : 0)
      .frame(width: width)
      .contentShape(Rectangle())
      .onTapGesture {}
  }

  private func arrow(_ delta: Int) -> some View {
    Button { index += delta } label: {
      Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
        .font(.largeTitle)
        .opacity(edge == delta && session.visible ? 1 : 0)
        .frame(width: 80, height: 180)
        .contentShape(Rectangle())
    }
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.12)) { edge = hovering ? delta : nil }
    }
    .accessibilityLabel(delta < 0 ? Text("Hero.Previous") : Text("Hero.Next"))
  }

}

#Preview("Mac gallery") {
  @Previewable @State var open = false
  @Previewable @State var index = 0
  @Previewable @Namespace var namespace
  let images = [10, 29, 42].map { GalleryImage(url: URL(string: "https://picsum.photos/id/\($0)/1600/900")!) }
  HStack {
    ForEach(images.indices, id: \.self) { i in
      Button {
        index = i
        open = true
      } label: {
        CachedRemoteImage(url: images[i].url, contentMode: .fill)
          .frame(width: 160, height: 90)
          .clipShape(.rect(cornerRadius: 10))
          .imageGallerySource(index: i, in: namespace)
      }
      .buttonStyle(.plain)
    }
  }
  .padding()
  .imageGallery(isPresented: $open, images: images, index: $index,
                title: "Gallery", subtitle: nil, transition: namespace)
}
#endif
