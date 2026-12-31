#if os(macOS)
import SwiftUI
import Testing
@testable import PiraticUI

@MainActor
struct LayerFadeTests {
  /// The pointer in and out again within the fade: the fade in ends while the fade out runs.
  @Test func aFadeCutShortDoesNotHideTheNextOne() {
    let view = LayerFadeView(rootView: Color.black)
    view.show(true, duration: 60, timing: .linear)
    let fadeIn = view.fade
    view.show(false, duration: 60, timing: .linear)
    view.ended(fadeIn)
    #expect(!view.hosting.isHidden)
    view.ended(view.fade)
    #expect(view.hosting.isHidden)
  }

  @Test func shownAgainItStays() {
    let view = LayerFadeView(rootView: Color.black)
    view.show(true, duration: 60, timing: .linear)
    view.show(false, duration: 60, timing: .linear)
    let fadeOut = view.fade
    view.show(true, duration: 60, timing: .linear)
    view.ended(fadeOut)
    #expect(!view.hosting.isHidden)
  }
}
#endif
