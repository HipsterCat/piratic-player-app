@testable import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import XCTest
@testable import Piratic

/// The admin's title editor: what Save sends, and the hand-written texts over the page's own.
@MainActor
final class TitleEditorTests: XCTestCase {
  private func details(overview: String? = nil) -> TitleDetailsModel {
    TitleDetailsModel(
      target: TitleImagePickerTarget(kinopubID: 7, imdb: nil, title: "Имя", overview: overview),
      details: WorkerTitleDetails(sources: ["ru": .init(title: "Имя", overview: "Из TMDB"), "en": .init(title: "Name")],
                                  edits: ["ru": .init(tagline: "Слоган")]))
  }

  func testOpensWithNothingToSave() {
    let model = details()
    model.language = .ru
    XCTAssertFalse(model.hasChanges)
    XCTAssertEqual(model.text(.title), "Имя")
    XCTAssertEqual(model.text(.tagline), "Слоган")
    XCTAssertTrue(model.isHandWritten(.tagline))
    XCTAssertFalse(model.isHandWritten(.overview))
  }

  func testSendsOnlyWhatChanged() {
    let model = details(overview: "Из Кинопаба")
    model.language = .ru
    XCTAssertEqual(model.text(.overview), "Из Кинопаба")
    model.setText("Своё", for: .overview)
    model.setText("", for: .tagline)
    model.setText("Имя ", for: .title)
    XCTAssertEqual(model.changes, ["ru": ["overview": "Своё", "tagline": nil]])
    model.restore(.overview)
    XCTAssertEqual(model.changes, ["ru": ["tagline": nil]])
  }

  func testHandTextsStandOverTheSourcesAndGiveThemBack() {
    var item = MediaItem.mock(id: 7)
    item.title = "Имя / Name"
    item.plot = "Из Кинопаба"
    var texts = TitleHandTexts(edits: .init(title: "Новое", overview: "Своё"))
    let shown = texts.over(item)
    XCTAssertEqual(shown.title, "Новое / Name")
    XCTAssertEqual(shown.plot, "Своё")
    // The page sets its item again and again: the source's text is not lost on the way.
    let again = texts.over(shown)
    XCTAssertEqual(again.plot, "Своё")
    XCTAssertEqual(texts.source(of: again).plot, "Из Кинопаба")
    XCTAssertEqual(texts.source(of: again).title, "Имя / Name")
  }

  func testEditorOpensOnTheCardsPicture() {
    XCTAssertEqual(TitleEditorSection(id: "poster"), .image(.poster))
    XCTAssertEqual(TitleEditorSection(id: "details"), .details)
    XCTAssertNil(TitleEditorSection(id: "list"))
    XCTAssertEqual(Set(TitleEditorSection.all.map(\.id)).count, TitleEditorSection.all.count)
  }

  func testWithoutASectionTheListComesFirst() {
    let model = TitleImagePickerPreviewData.editor(nil)
    XCTAssertNil(model.selection)
    XCTAssertEqual(model.section, .image(.logo))
    model.selection = .details
    // An iPhone back at the list keeps what was open.
    model.selection = nil
    XCTAssertEqual(model.section, .details)
    XCTAssertEqual(TitleImagePickerPreviewData.editor(.ids).selection, .ids)
  }

  func testIDsOpenWithNothingToSave() {
    let target = TitleImagePickerTarget(kinopubID: 7, imdb: nil, title: "Имя")
    let model = TitleIDsModel(target: target, ids: WorkerTitleIDs(
      ids: ["imdb": .init(value: "tt0133093", method: "manual")], kind: "movie"))
    XCTAssertFalse(model.hasChanges)
    XCTAssertFalse(model.canSave)
    model.fields["imdb"] = "tt0234215"
    XCTAssertTrue(model.hasChanges)
  }
}
