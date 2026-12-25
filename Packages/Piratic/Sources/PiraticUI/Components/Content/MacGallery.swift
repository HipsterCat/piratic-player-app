#if os(macOS)
import AVFoundation
import SwiftUI

/// A live anchor survives scrolling the source row while the gallery is up.
struct MacGallerySource: NSViewRepresentable {
  let namespace: Namespace.ID
  let index: Int
  let radius: CGFloat

  final class Anchor: NSView {
    var key: Key?
    var radius: CGFloat = 0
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
    Self.anchors[key] = view
  }

  static func dismantleNSView(_ view: Anchor, coordinator: ()) {
    if let key = view.key, anchors[key] === view { anchors[key] = nil }
  }

  static func target(_ namespace: Namespace.ID?, index: Int, window: NSWindow?) -> (CGRect, CGFloat)? {
    guard let namespace, let window, let view = anchors[Key(namespace: namespace, index: index)],
          let parent = view.window, parent === window.parent, !view.visibleRect.isEmpty else { return nil }
    let frame = parent.convertToScreen(view.convert(view.bounds, to: nil))
    return (CGRect(x: frame.minX - window.frame.minX, y: window.frame.maxY - frame.maxY,
                   width: frame.width, height: frame.height), view.radius)
  }
}

@MainActor @Observable
final class MacGallerySession {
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

private final class GalleryWindow: NSWindow {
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
        withAnimation(.smooth(duration: 0.17)) { session.swipePosition = nil }
        travel = 0
        break
      }
      guard !session.zoomed, event.locationInWindow.y > 100 else { break }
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
      window.parent?.removeChildWindow(window)
      window.orderOut(nil)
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
    parent.addChildWindow(window, ordered: .above)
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
  @State private var expanded = false
  @State private var target: (CGRect, CGFloat)?
  @State private var loaded: (URL, NSImage)?
  @State private var failed = false

  private var picture: NSImage? {
    if loaded?.0 == item.url { return loaded?.1 }
    return Artwork.anyCachedImage(for: item.url)
      ?? item.previewURL.flatMap { Artwork.anyCachedImage(for: $0) }
  }

  var body: some View {
    GeometryReader { proxy in
      let bounds = CGRect(origin: .zero, size: proxy.size)
      let image = picture
      let fitted = AVMakeRect(aspectRatio: image?.size ?? bounds.size, insideRect: bounds)
      let small = target?.0 ?? bounds
      let scale = max(small.width / max(1, fitted.width), small.height / max(1, fitted.height))
      let rect = expanded ? bounds : small
      ZStack {
        Color.black.opacity(expanded ? 1 : 0)
        Group {
          if let image {
            GalleryZoomView(image: image, session: session)
              .id(position)
          } else if failed {
            Image(systemName: "photo.badge.exclamationmark").font(.largeTitle)
          } else {
            CachedRemoteImage(url: item.previewURL, contentMode: .fit)
          }
        }
        .frame(width: bounds.width, height: bounds.height)
        .scaleEffect(expanded || target == nil ? 1 : scale)
        .frame(width: rect.width, height: rect.height)
        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : target?.1 ?? 0))
        .position(x: rect.midX, y: rect.midY)
        .opacity(expanded || target != nil ? 1 : 0)
        controls()
          .opacity(expanded && session.visible ? 1 : 0)
          .allowsHitTesting(expanded && session.visible)
          .animation(.easeOut(duration: 0.18), value: session.visible)
      }
    }
    .ignoresSafeArea()
    .onAppear {
      target = destination
      session.wake()
      Task { @MainActor in
        guard !session.closing else { return }
        withAnimation(.easeOut(duration: 0.24)) { expanded = true }
      }
    }
    .onChange(of: session.closing) { _, closing in
      guard closing else { return }
      target = destination
      withAnimation(.easeInOut(duration: 0.21)) {
        expanded = false
      } completion: {
        session.finish()
      }
    }
    .task(id: item) {
      session.zoomed = false
      failed = false
      loaded = nil
      do {
        let original = try await Artwork.image(for: item.url)
        if !Task.isCancelled { loaded = (item.url, original) }
      } catch {
        if !Task.isCancelled { failed = true }
      }
    }
  }

  private var destination: (CGRect, CGFloat)? {
    reduceMotion ? nil : MacGallerySource.target(sources, index: position, window: session.window)
  }
}

private struct GalleryZoomView: NSViewRepresentable {
  let image: NSImage
  let session: MacGallerySession

  final class Zoom: NSScrollView {
    let photo = NSImageView()
    weak var session: MacGallerySession?

    override func layout() {
      super.layout()
      let size = bounds.size
      if photo.frame.size != size { photo.frame.size = size }
    }

    override func magnify(with event: NSEvent) {
      super.magnify(with: event)
      session?.zoomed = magnification > 1.01
    }

    override func smartMagnify(with event: NSEvent) {
      toggle(at: event.locationInWindow)
    }

    override func mouseDown(with event: NSEvent) {
      if event.clickCount == 2 { toggle(at: event.locationInWindow) }
      else { super.mouseDown(with: event) }
    }

    private func toggle(at point: CGPoint) {
      setMagnification(magnification > 1.01 ? 1 : 2, centeredAt: photo.convert(point, from: nil))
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
    scroll.documentView = scroll.photo
    return scroll
  }

  func updateNSView(_ view: Zoom, context: Context) {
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
      ZStack(alignment: .bottom) {
        HStack(spacing: 0) {
          if index > 0 { arrow(-1) }
          Spacer()
          if index + 1 < count { arrow(1) }
        }
        .frame(maxHeight: .infinity)
        VStack(spacing: 8) {
          if compact { strip().frame(maxWidth: 400) }
          let stripWidth = min(400, max(0, proxy.size.width - 560))
          ZStack(alignment: .leading) {
            if !compact { strip().frame(width: stripWidth).frame(maxWidth: .infinity) }
            VStack(alignment: .leading, spacing: 4) {
              if let title { Text(verbatim: title).font(.headline) }
              if !subtitle.isEmpty { Text(verbatim: subtitle).font(.subheadline).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .frame(maxWidth: compact || count == 1 ? .infinity : (proxy.size.width - stripWidth) / 2 - 40,
                   alignment: .leading)
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .padding(.top, 48)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.68), .black.opacity(0.86)],
                                   startPoint: .top, endPoint: .bottom))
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
        .accessibilityLabel(Text("Close"))
        .keyboardShortcut(.cancelAction)
        .padding(20)
      }
      .buttonStyle(.plain)
      .foregroundStyle(.white)
    }
  }

  private func arrow(_ delta: Int) -> some View {
    Button { index += delta } label: {
      Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
        .font(.largeTitle)
        .opacity(edge == delta ? 1 : 0)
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
