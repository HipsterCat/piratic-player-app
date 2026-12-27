#if os(macOS)
import SwiftUI

/// A card on a Mac opens its page or popup once it is back from its press, not in the same
/// turn of the main thread.
///
/// What a press opens is built on the main thread — a title page takes 150–440 ms without a
/// frame — and SwiftUI draws the card's way back on that thread too. Opened in the click
/// itself, the card stood pressed until the page came (Sasha, 2026-12-27; measured with
/// `-PIRATICPerfPress`, docs/engineering/performance.md). Writing the stack's path later does
/// not help: `NavigationStack` pushes a link's page before it writes the path.
///
/// The control stays the system's: a `Button` with the card's own press style around the
/// link or button it stands for, so the keyboard, VoiceOver and a drag off the card work as
/// they do.
struct ReleasesBeforeOpening<Press: ButtonStyle>: View {
  let configuration: PrimitiveButtonStyleConfiguration
  let press: Press

  /// The way back takes `MediaCardButtonStyle`'s 0.12 s; `CardPressStyle`'s spring is nearly
  /// home by then.
  private static var wayBack: Duration { .milliseconds(120) }

  @State private var isOpening = false

  var body: some View {
    Button(role: configuration.role) {
      // A double click opens it once.
      guard !isOpening else { return }
      isOpening = true
      Task {
        try? await Task.sleep(for: Self.wayBack)
        isOpening = false
        configuration.trigger()
      }
    } label: {
      configuration.label
    }
    .buttonStyle(press)
  }
}
#endif
