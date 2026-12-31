#if os(macOS)
import AppKit
import SwiftUI

/// Fades its content in and out by Core Animation, so SwiftUI has no animation running.
///
/// While any SwiftUI animation runs, a lazy stack builds its next row in one frame instead of
/// in the idle time of several: with the pointer on a card every shelf that came into sight
/// cost a 15–18 ms frame (docs/engineering/performance.md, 2026-12-31).
///
/// The content is hosted in its own `NSHostingView`: SwiftUI environment does not cross it.
struct LayerFade<Content: View>: NSViewRepresentable {
  let isShown: Bool
  let duration: TimeInterval
  let timing: CAMediaTimingFunctionName
  @ViewBuilder let content: Content

  func makeNSView(context: Context) -> LayerFadeView<Content> { LayerFadeView(rootView: content) }

  func updateNSView(_ view: LayerFadeView<Content>, context: Context) {
    view.hosting.rootView = content
    view.show(isShown, duration: duration, timing: timing)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView view: LayerFadeView<Content>, context: Context) -> CGSize? {
    view.hosting.intrinsicContentSize
  }
}

/// The fade is on the hosting view inside: the opacity of the view SwiftUI is handed is SwiftUI's.
final class LayerFadeView<Content: View>: NSView {
  let hosting: NSHostingView<Content>
  private var isShown = false
  /// The latest `show`: a fade cut short ends too, and must not hide what is still fading.
  private(set) var fade = 0

  init(rootView: Content) {
    hosting = NSHostingView(rootView: rootView)
    super.init(frame: .zero)
    wantsLayer = true
    hosting.alphaValue = 0
    hosting.isHidden = true
    hosting.sizingOptions = [.intrinsicContentSize]
    hosting.safeAreaRegions = []
    hosting.frame = bounds
    hosting.autoresizingMask = [.width, .height]
    addSubview(hosting)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  /// On its way out it takes no click; once out, neither the keyboard nor VoiceOver finds it.
  override func hitTest(_ point: NSPoint) -> NSView? { isShown ? super.hitTest(point) : nil }

  func show(_ shown: Bool, duration: TimeInterval, timing: CAMediaTimingFunctionName) {
    guard shown != isShown else { return }
    isShown = shown
    fade += 1
    if shown { hosting.isHidden = false }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = duration
      context.timingFunction = CAMediaTimingFunction(name: timing)
      hosting.animator().alphaValue = shown ? 1 : 0
    } completionHandler: { [weak self, fade] in
      MainActor.assumeIsolated { self?.ended(fade) }
    }
  }

  func ended(_ ended: Int) {
    if ended == fade, !isShown { hosting.isHidden = true }
  }
}

/// `CardHoverShade` on the Mac: one black layer whose opacity Core Animation moves (see `LayerFade`).
struct ShadeLayer: NSViewRepresentable {
  let isEngaged: Bool
  let duration: TimeInterval

  func makeNSView(context: Context) -> ShadeLayerView { ShadeLayerView() }
  func updateNSView(_ view: ShadeLayerView, context: Context) { view.show(isEngaged, duration: duration) }
}

final class ShadeLayerView: NSView {
  private let shade = CALayer()

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    shade.backgroundColor = .black
    shade.opacity = 0
    layer?.addSublayer(shade)
    setAccessibilityHidden(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shade.frame = bounds
    CATransaction.commit()
  }

  func show(_ engaged: Bool, duration: TimeInterval) {
    let target: Float = engaged ? 0.1 : 0
    guard shade.opacity != target else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = shade.presentation()?.opacity ?? shade.opacity
    fade.toValue = target
    fade.duration = duration
    fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shade.opacity = target
    shade.add(fade, forKey: "opacity")
    CATransaction.commit()
  }
}
#endif
