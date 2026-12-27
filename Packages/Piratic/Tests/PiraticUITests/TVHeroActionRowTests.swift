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

  /// On a light page the buttons wear the banner's light fill and black ink, those that come
  /// or change there too; over a picture they are the system's glass again.
  func testButtonsWearTheLightFillOnALightPageOnly() {
    let row = TVHeroActionRowView()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    window.isHidden = false
    window.addSubview(row)
    let fill = UIColor.black.withAlphaComponent(TVRestingButtonFill.opacity(highContrast: false))
    func filled() -> [Bool] {
      buttons(in: row).map {
        $0.configuration?.background.backgroundColor == fill && $0.configuration?.baseForegroundColor == .black
      }
    }
    row.apply([action(.play, .playPill, title: "Play")], entry: .play)
    XCTAssertEqual(filled(), [false])
    row.onLightPage = true
    XCTAssertEqual(filled(), [true])
    row.apply([action(.play, .playPill, title: "Resume"), action(.more)], entry: .play)
    row.updateTraitsIfNeeded()
    XCTAssertEqual(filled(), [true, true])
    XCTAssertEqual(buttons(in: row)[0].configuration?.title, "Resume")
    row.onLightPage = false
    XCTAssertEqual(filled(), [false, false])
    XCTAssertEqual(buttons(in: row)[0].configuration?.title, "Resume")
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

  /// «Смотреть» with the magnifying glass is as wide as «Смотреть» with the triangle, with
  /// a resume bar too, and the title starts in one place (Sasha, 2026-12-26).
  func testPlayIsAsWideWithAnyGlyph() throws {
    for progress in [nil, 0.4] as [Double?] {
      var widths: [CGFloat] = []
      var titles: [CGFloat] = []
      for glyph in ["play.fill", MediaActionCatalog.whereToWatchGlyph, MediaActionCatalog.replayGlyph] {
        let row = TVHeroActionRowView()
        var play = action(.play, .playPill, title: "Смотреть")
        play.appearance.systemImage = glyph
        play.appearance.progress = progress
        row.apply([play], entry: .play)
        lay(row, in: 1000)
        let button = try XCTUnwrap(row.entryButton)
        button.layoutIfNeeded()
        let title = try XCTUnwrap(button.titleLabel)
        widths.append(row.fittingSize.width)
        titles.append(title.convert(title.bounds, to: button).minX)
      }
      for index in 1..<widths.count {
        XCTAssertEqual(widths[index], widths[0], accuracy: 1)
        XCTAssertEqual(titles[index], titles[0], accuracy: 1)
      }
    }
  }

  func testCirclesAreOneSize() {
    let row = TVHeroActionRowView()
    row.apply([action(.bookmark), action(.more)], entry: .play)
    XCTAssertEqual(row.fittingSize, CGSize(width: TVHeroButtonStyle.circleSide * 2 + MediaActionMetrics.rowSpacing,
                                           height: TVHeroButtonStyle.circleSide))
  }

  // MARK: A button that leaves

  /// Watched: the checkmark goes into «…», and focus with it, not onto Play.
  func testFocusFollowsTheCheckmarkIntoMore() throws {
    let row = TVHeroActionRowView()
    let controller = UIViewController()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    window.rootViewController = controller
    window.makeKeyAndVisible()
    controller.view.addSubview(row)
    let play = action(.play, .playPill, title: "Play")
    row.apply([play, action(.markWatched)], entry: .play)
    lay(row, in: 1200)
    let system = try XCTUnwrap(UIFocusSystem.focusSystem(for: row))
    system.requestFocusUpdate(to: try XCTUnwrap(row.entryButton))
    system.updateFocusIfNeeded()
    let mark = try XCTUnwrap(buttons(in: row).first { $0.action.id == .markWatched })
    system.requestFocusUpdate(to: mark)
    system.updateFocusIfNeeded()
    try XCTSkipUnless(mark.isFocused, "no focus in this test host")

    row.apply([play, action(.more)], entry: .play)
    XCTAssertEqual(buttons(in: row).map(\.action.id), [.play, .more])
    XCTAssertEqual(buttons(in: row).first(where: \.isFocused)?.action.id, .more)

    row.apply([play, action(.markWatched)], entry: .play)
    XCTAssertEqual(buttons(in: row).first(where: \.isFocused)?.action.id, .markWatched)
  }

  // MARK: Room

  /// The longest row: a started episode of a followed series, in Russian.
  private func longest() -> [TVHeroAction] {
    var play = action(.play, .playPill, title: "Продолжить")
    play.appearance.progress = 0.1
    return [play, action(.markWatched, .pill, title: "Просмотрено"), action(.trailer, .pill, title: "Трейлер"),
            action(.bookmark), action(.follow), action(.shuffle), action(.more)]
  }

  /// Lays the row out as SwiftUI does: asks for its size in `width`, then sets it.
  private func lay(_ row: TVHeroActionRowView, in width: CGFloat) {
    row.frame = CGRect(origin: .zero, size: row.size(in: width))
    row.setNeedsLayout()
    row.layoutIfNeeded()
  }

  private func shown(in row: TVHeroActionRowView) -> [MediaActionID] {
    buttons(in: row).filter { !$0.isHidden }.map(\.action.id)
  }

  /// A row wider than its place pushed the whole title page past the screen's left margin.
  func testRowIsNeverWiderThanItsPlace() {
    let row = TVHeroActionRowView()
    row.apply(longest(), entry: .play)
    let full = row.size(in: nil).width
    XCTAssertEqual(row.fittingSize.width, full, accuracy: 2)
    for width in stride(from: full, through: 700, by: -20) {
      XCTAssertLessThanOrEqual(row.size(in: width).width, width)
      lay(row, in: width)
      XCTAssertLessThanOrEqual(row.fittingSize.width, width + 2, "\(shown(in: row)) in \(width)")
    }
    XCTAssertEqual(row.size(in: 0).width, 0)
    XCTAssertEqual(row.size(in: .infinity).width, full)
  }

  /// Trailer first, then the checkmark's label, then Shuffle; all are back with the room.
  func testWhatGivesWayFirst() throws {
    let row = TVHeroActionRowView()
    row.apply(longest(), entry: .play)
    let full = row.size(in: nil).width
    let mark = try XCTUnwrap(buttons(in: row).first { $0.action.id == .markWatched })

    lay(row, in: full - 10)
    XCTAssertEqual(shown(in: row), [.play, .markWatched, .bookmark, .follow, .shuffle, .more])
    XCTAssertEqual(mark.configuration?.title, "Просмотрено")

    lay(row, in: row.bounds.width - 10)
    XCTAssertEqual(shown(in: row), [.play, .markWatched, .bookmark, .follow, .shuffle, .more])
    XCTAssertNil(mark.configuration?.title)
    XCTAssertEqual(mark.bounds.width, TVHeroButtonStyle.circleSide, accuracy: 1)
    XCTAssertEqual(mark.accessibilityLabel, "Просмотрено")

    lay(row, in: row.bounds.width - 10)
    XCTAssertEqual(shown(in: row), [.play, .markWatched, .bookmark, .follow, .more])

    lay(row, in: full)
    XCTAssertEqual(shown(in: row), longest().map(\.id))
    XCTAssertEqual(mark.configuration?.title, "Просмотрено")
    XCTAssertEqual(row.fittingSize.width, full, accuracy: 2)
  }

  /// The checkmark's spinner is narrower than its label: Trailer must not come for a moment.
  func testLoadingBringsNothingBack() {
    let row = TVHeroActionRowView()
    var actions = longest()
    row.apply(actions, entry: .play)
    let width = row.size(in: nil).width - 10
    lay(row, in: width)
    let before = shown(in: row)
    actions[1].appearance.isLoading = true
    row.apply(actions, entry: .play)
    lay(row, in: width)
    XCTAssertEqual(shown(in: row), before)
  }

  /// The button the viewer has open stays under their hand; it goes once they are done.
  func testAButtonInUseIsNotTakenAway() throws {
    let row = TVHeroActionRowView()
    row.apply(longest(), entry: .play)
    let full = row.size(in: nil).width
    lay(row, in: full)
    let trailer = try XCTUnwrap(buttons(in: row).first { $0.action.id == .trailer })
    trailer.onMenuWillShow?()
    lay(row, in: full - 10)
    XCTAssertFalse(trailer.isHidden)
    trailer.onMenuDidEnd?()
    lay(row, in: full - 10)
    XCTAssertTrue(trailer.isHidden)
  }
}
#endif
