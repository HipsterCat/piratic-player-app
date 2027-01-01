//
//  KinoPubBilingualTitleTests.swift
//  KinoPubBackendTests
//

import XCTest
@testable import KinoPubBackend

final class KinoPubBilingualTitleTests: XCTestCase {

  func testSpacedSlashSeparatesLocalizedAndOriginal() {
    let title = "Матрица / The Matrix"
    XCTAssertEqual(KinoPubBilingualTitle.parts(from: title).localized, "Матрица")
    XCTAssertEqual(KinoPubBilingualTitle.parts(from: title).original, "The Matrix")
  }

  func testSlashesInsideNameDoNotSplit() {
    let title = "National Geographic. 9/11: Один день из жизни Америки / 9/11: One Day in America"
    XCTAssertEqual(
      KinoPubBilingualTitle.parts(from: title).localized,
      "National Geographic. 9/11: Один день из жизни Америки"
    )
    XCTAssertEqual(
      KinoPubBilingualTitle.parts(from: title).original,
      "9/11: One Day in America"
    )
  }

  func testSingleNameHasNoSeparateOriginal() {
    let title = "Брат"
    XCTAssertFalse(KinoPubBilingualTitle.hasSeparateOriginal(title))
    XCTAssertEqual(KinoPubBilingualTitle.parts(from: title).localized, "Брат")
    XCTAssertEqual(KinoPubBilingualTitle.parts(from: title).original, "Брат")
  }

  func testServerNameReplacesTheRussianPart() {
    XCTAssertEqual(KinoPubBilingualTitle.named("Городская демонесса / Oni", russian: "Городская дьяволица"),
                   "Городская дьяволица / Oni")
    XCTAssertEqual(KinoPubBilingualTitle.named("Брать", russian: "Брат"), "Брат")
    XCTAssertEqual(KinoPubBilingualTitle.named("Брат", russian: nil), "Брат")
    XCTAssertEqual(KinoPubBilingualTitle.named("Брат", russian: " "), "Брат")
  }

  func testEnglishOnlyCardKeepsItsNameAsTheOriginal() {
    XCTAssertEqual(KinoPubBilingualTitle.named("The Surgeon's Cut", russian: "На острие скальпеля"),
                   "На острие скальпеля / The Surgeon's Cut")
  }

  func testRussianNameIsNotLostToAnEnglishOne() {
    XCTAssertEqual(KinoPubBilingualTitle.named("Матрица / The Matrix", russian: "The Matrix"),
                   "Матрица / The Matrix")
  }

  func testMarkOfACopyStays() {
    XCTAssertEqual(KinoPubBilingualTitle.named("Аватар 3D / Avatar", russian: "Аватар"), "Аватар 3D / Avatar")
    let cut = "Бегущий по лезвию (режиссёрская версия) / Blade Runner"
    XCTAssertEqual(KinoPubBilingualTitle.named(cut, russian: "Бегущий по лезвию"), cut)
  }

  func testCardsOfEveryListTakeTheSameName() {
    let watching = WatchingItem.mock(title: "Старое / Test").named(russian: "Новое")
    let history = HistoryEntry(item: .init(id: 1, title: "Старое / Test"), lastSeen: 1).named(russian: "Новое")
    XCTAssertEqual(watching.title, "Новое / Test")
    XCTAssertEqual(history.item.title, watching.title)
    XCTAssertEqual(watching.watched, 5)
  }

  func testHandWrittenNameKeepsTheOnlyOriginal() {
    func named(_ own: String, _ hand: String) -> String { MediaItem.mock().titled(own).handNamed(hand).title }
    XCTAssertEqual(named("The Surgeon", "Хирург"), "Хирург / The Surgeon")
    XCTAssertEqual(named("Старое / Old", "Новое"), "Новое / Old")
    XCTAssertEqual(named("Старое", "Новое"), "Новое")
    XCTAssertEqual(named("Old", "New"), "New")
  }
}
