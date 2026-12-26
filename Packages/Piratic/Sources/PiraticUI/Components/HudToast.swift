//
//  HudToast.swift
//  PiraticUI
//
//  Apple Music / system HUD confirmation: centered Glyph + Title in a plain
//  squircle. An overlay: only macOS can host a real `.windowStyle(.plain)` floating
//  window. On tvOS the same toast is the corner card of the Apple TV app (`TVCornerToast`).
//

import SwiftUI

/// Transient confirmation shown after a library action (watchlist, bookmark,
/// watched, clear). Replacing the value while one is up restarts the timer.
public struct HudToast: Identifiable, Equatable {
  public let id: UUID
  public let systemImage: String
  public let title: String

  public init(systemImage: String, title: String) {
    self.id = UUID()
    self.systemImage = systemImage
    self.title = title
  }
}

#if !os(tvOS)
/// Visual atom: SF Symbol over a short title, matching Apple's Alerts / Light /
/// Glyph + Title composition.
public struct HudToastView: View {
  private let systemImage: String
  private let title: String

  public init(systemImage: String, title: String) {
    self.systemImage = systemImage
    self.title = title
  }

  public var body: some View {
    VStack(spacing: Metrics.hudGlyphTitleSpacing) {
      Image(systemName: systemImage)
        .font(.system(size: Metrics.hudGlyphPointSize, weight: .medium))
        .symbolRenderingMode(.monochrome)
      Text(title)
        .font(TypeScale.actionLabel)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.85)
    }
    .foregroundStyle(Color.Piratic.text)
    .padding(.horizontal, Metrics.hudContentInset)
    .padding(.vertical, Metrics.hudContentInset)
    .frame(width: Metrics.hudSide, height: Metrics.hudSide)
    .piraticPlayerGlass(in: RoundedRectangle(cornerRadius: Metrics.hudCornerRadius,
                                          style: .continuous))
    .shadow(color: .black.opacity(0.1), radius: 30, y: 6)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isStaticText)
  }
}
#endif

public extension View {
  /// Centers a non-interactive Glyph + Title HUD over the receiver and auto-hides
  /// it. tvOS: the card in the top right corner of the screen (`TVCornerToast`).
  func hudToast(_ item: Binding<HudToast?>) -> some View {
    modifier(HudToastModifier(item: item))
  }
}

#if os(tvOS)
private struct HudToastModifier: ViewModifier {
  @Binding var item: HudToast?

  func body(content: Content) -> some View {
    content.onChange(of: item?.id) { _, _ in
      guard let toast = item else { return }
      item = nil
      TVCornerToast.shared.show(systemImage: toast.systemImage, message: toast.title)
    }
  }
}
#else
private struct HudToastModifier: ViewModifier {
  @Binding var item: HudToast?
  @State private var visible: HudToast?
  @State private var dismissTask: Task<Void, Never>?
  @State private var host = UUID()

  func body(content: Content) -> some View {
    content
      .overlay {
        ZStack {
          if let visible {
            HudToastView(systemImage: visible.systemImage, title: visible.title)
              .transition(.opacity.combined(with: .scale(scale: 0.92)))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
      }
      .animation(.easeOut(duration: 0.22), value: visible?.id)
      .onChange(of: item?.id) { _, _ in
        present(item)
      }
      .onDisappear { ToastPresence.shared.hide(host) }
#if os(iOS) || os(visionOS)
      .sensoryFeedback(.success, trigger: visible?.id) { _, id in id != nil }
#endif
  }

  private func present(_ toast: HudToast?) {
    guard let toast else { return }
    dismissTask?.cancel()
    visible = toast
    ToastPresence.shared.show(host)
    item = nil
    AccessibilityNotification.Announcement(toast.title).post()
    dismissTask = Task { @MainActor in
      try? await Task.sleep(for: .seconds(1.6))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.2)) {
        visible = nil
      }
      ToastPresence.shared.hide(host)
    }
  }
}

#Preview("HUD") {
  ZStack {
    Color.Piratic.background.ignoresSafeArea()
    HudToastView(systemImage: "checkmark", title: "Removed")
  }
}
#endif
