//
//  TVScreenSaverHost.swift
//  Piratic
//

#if os(tvOS)
import SwiftUI
import PiraticUI

/// Runs the Apple TV screen saver (`TVScreenSaver`) while its switch is on: says when it may
/// come, gives it Home's titles and opens the one Select was pressed on.
struct TVScreenSaverHost: ViewModifier {
  @Environment(NavigationState.self) private var navigation
  @EnvironmentObject private var authState: AuthState
  @AppStorage(FeatureFlag.tvScreenSaver.defaultsKey) private var stored = FeatureFlag.tvScreenSaver.defaultValue

  func body(content: Content) -> some View {
    content
      .onAppear(perform: update)
      .onChange(of: stored) { update() }
      // The sign-in may be coming over the page, and one screen presents one thing at a time.
      .onChange(of: authState.phase) { TVScreenSaver.shared.dismiss() }
  }

  private func update() {
    guard FeatureFlag.tvScreenSaver.isEnabled else {
      TVScreenSaver.shared.stop()
      return
    }
    let navigation = navigation
    TVScreenSaver.shared.start(.init(
      isAllowed: {
        // Anything in the player, paused too: that screen is the system's to cover. Search is
        // where text is typed; Settings holds sign-in codes and the connection test.
        PlaybackSession.shared.currentManager == nil
          && navigation.selectedTab != .search && navigation.selectedTab != .settings
      },
      slides: { HomeCatalog.screenSaverHome?.screenSaverSlides ?? [] },
      open: { slide in
        if let item = HomeCatalog.screenSaverHome?.guestItem(for: slide.id) {
          navigation.push(.details(item))
        } else if ExternalTitle(itemID: slide.id) != nil {
          navigation.push(.detailsById(slide.id))
        } else {
          navigation.push(.detailsFromBanner(slide.id))
        }
      },
      coverageChanged: TrailerPreviewModel.screenSaverCovers
    ))
  }
}
#endif
