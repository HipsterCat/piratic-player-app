//
//  LoadingIndicatorView.swift
//
//

import SwiftUI

/// The spinner every loading surface uses, held back for a beat so a fast response
/// shows content instead of a flash of chrome. The Apple TV app does the same: an
/// empty screen first, a spinner only once the wait becomes noticeable.
public struct LoadingIndicatorView: View {

  private let delay: Duration
  private let takesFocus: Bool

  @State private var isVisible: Bool = false
#if os(tvOS)
  @FocusState private var holdsRemoteFocus: Bool
#endif

  /// - Parameter delay: how long the screen stays empty before the spinner appears.
  /// - Parameter takesFocus: tvOS: hold the remote's focus while loading, which a pushed page
  ///   needs for Menu to go back. False on a tab's root, where the focus is in the tab bar.
  public init(delay: Duration = .milliseconds(300), takesFocus: Bool = true) {
    self.delay = delay
    self.takesFocus = takesFocus
  }

  public var body: some View {
    ZStack {
#if os(tvOS)
      // Spinner-only pages had no focus target — Menu quit the app instead of going back.
      Color.clear
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusable(takesFocus)
        .focused($holdsRemoteFocus)
#endif
      ProgressView()
#if !os(tvOS)
        .tint(Color.Piratic.text)
#endif
        .controlSize(.large)
        .opacity(isVisible ? 1 : 0)
        .animation(.easeIn(duration: 0.2), value: isVisible)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
#if os(tvOS)
    .focusSection()
    .onAppear { if takesFocus { holdsRemoteFocus = true } }
#endif
    .task {
      try? await Task.sleep(for: delay)
      guard !Task.isCancelled else { return }
      isVisible = true
    }
  }
}

#Preview {
  LoadingIndicatorView()
    .background(Color.Piratic.background)
}
