#if os(tvOS)
import UIKit
import XCTest
@testable import PiraticUI

/// The title hero's row of buttons: which one focus comes in on, and that what is on screen
/// is kept as the title's details arrive.
@MainActor
final class TVHeroActionRowTests: XCTestCase {
  private func action(_ id: MediaActionID, _ chrome: MediaActionChrome = .circle, title: String? = nil,
                      menu: TVHeroAction.Menu? = nil, press: @escaping () -> Void = {}) -> TVHeroAction {
    TVHeroAction(MediaActionAppearance(id: id, chrome: chrome, systemImage: "play.fill", title: title,
                                       accessibilityLabel: title ?? id.rawValue),
                 menu: menu, press: press)
  }

  /// In the order they stand in: a stack keeps that in `arrangedSubviews`, not `subviews`.
  private func buttons(in row: TVHeroActionRowView) -> [TVHeroActionButton] {
    row.subviews.compactMap { $0 as? UIStackView }.flatMap(\.arrangedSubviews).compactMap { $0 as? TVHeroActionButton }
  }

  func testEntryIsTheNamedButtonElseTheFirst() {
    let row = TVHeroActionRowView()
    row.apply([action(.follow, .playPill, title: "Follow"), action(.play, .pill, title: "Replay")], entry: .follow)
    XCTAssertEqual(row.entryButton?.action.id, .follow)
    row.apply([action(.play, .playPill, title: "Play"), action(.bookmark)], entry: .play)
    XCTAssertEqual(row.entryButton?.action.id, .play)
    row.apply([action(.bookmark), action(.more)], entry: .play)
    XCTAssertEqual(row.entryButton?.action.id, .bookmark)
  }

  func testOnlyTheEntryTakesFocusFromOutside() {
    let row = TVHeroActionRowView()
    // UIKit lets no button without a window take focus.
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    window.isHidden = false
    window.addSubview(row)
    row.apply([action(.play, .playPill, title: "Play"), action(.bookmark), action(.more)], entry: .play)
    XCTAssertEqual(buttons(in: row).filter(\.canBecomeFocused).map(\.action.id), [.play])
  }

  /// Trailer arriving, or Follow taking the lead, moves the buttons and rebuilds none.
  func testButtonsSurviveTheRowChanging() throws {
    let row = TVHeroActionRowView()
    row.apply([action(.play, .playPill, title: "Play"), action(.bookmark), action(.more)], entry: .play)
    let play = try XCTUnwrap(row.entryButton)
    row.apply([action(.follow, .playPill, title: "Follow"), action(.trailer, .pill, title: "Trailer"),
               action(.play, .pill, title: "Replay"), action(.more)], entry: .follow)
    XCTAssertEqual(buttons(in: row).map(\.action.id), [.follow, .trailer, .play, .more])
    XCTAssertTrue(buttons(in: row)[2] === play)
    XCTAssertEqual(play.configuration?.title, "Replay")
  }

  /// White labels on glass over a white page were white on white.
  func testButtonsAreBackedOnALightPageOnly() {
    let row = TVHeroActionRowView()
    row.apply([action(.play, .playPill, title: "Play")], entry: .play)
    XCTAssertNil(buttons(in: row)[0].backing)
    row.onLightPage = true
    row.apply([action(.play, .playPill, title: "Play"), action(.more)], entry: .play)
    XCTAssertEqual(buttons(in: row).map { ($0.backing?.alpha ?? 0) > 0.5 }, [true, true])
    row.onLightPage = false
    XCTAssertEqual(buttons(in: row).map { $0.backing?.alpha }, [0, 0])
  }

  /// An open menu keeps its button: what came meanwhile is shown once it has closed.
  func testRowHoldsStillWhileAMenuIsOpen() throws {
    let row = TVHeroActionRowView()
    row.apply([action(.play, .playPill, title: "Play"), action(.more, menu: { _ in [] })], entry: .play)
    let more = try XCTUnwrap(buttons(in: row).last)
    more.onMenuWillShow?()
    row.apply([action(.play, .playPill, title: "Play"), action(.trailer, .pill, title: "Trailer"),
               action(.more, menu: { _ in [] })], entry: .play)
    XCTAssertEqual(buttons(in: row).map(\.action.id), [.play, .more])
    more.onMenuDidEnd?()
    XCTAssertEqual(buttons(in: row).map(\.action.id), [.play, .trailer, .more])
  }

  /// The row is refreshed on every pass of the hero: a press runs the newest action.
  func testPressRunsTheLatestAction() throws {
    let row = TVHeroActionRowView()
    var pressed: [Int] = []
    row.apply([action(.play, .playPill, title: "Play", press: { pressed.append(1) })], entry: .play)
    row.apply([action(.play, .playPill, title: "Play", press: { pressed.append(2) })], entry: .play)
    try XCTUnwrap(row.entryButton).sendActions(for: .primaryActionTriggered)
    XCTAssertEqual(pressed, [2])
  }

  /// The spinner stands in the glyph's place: the button is as wide while its stream loads.
  func testLaunchingKeepsTheWidth() throws {
    let row = TVHeroActionRowView()
    var play = action(.play, .playPill, title: "Ещё 12 мин")
    play.appearance.progress = 0.4
    row.apply([play], entry: .play)
    let width = row.fittingSize.width
    play.isLaunching = true
    row.apply([play], entry: .play)
    XCTAssertEqual(row.fittingSize.width, width, accuracy: 1)
  }

  func testCirclesAreOneSize() {
    let row = TVHeroActionRowView()
    row.apply([action(.bookmark), action(.more)], entry: .play)
    XCTAssertEqual(row.fittingSize, CGSize(width: TVHeroButtonStyle.circleSide * 2 + MediaActionMetrics.rowSpacing,
                                           height: TVHeroButtonStyle.circleSide))
  }
}
#endif
