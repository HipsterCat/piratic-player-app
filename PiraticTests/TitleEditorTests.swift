@testable import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import Synchronization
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

  func testSections() {
    XCTAssertEqual(TitleEditorSection.all.map(\.id), ["info", "ids", "overview", "logo", "poster", "cover"])
    XCTAssertEqual(TitleEditorSection.menuRows.map(\.section), [.info, .ids, .overview])
    XCTAssertEqual(TitleEditorSection(id: "poster"), .image(.poster))
    // A cover and a backdrop share a section.
    XCTAssertEqual(TitleEditorSection(id: "backdrop"), .image(.cover))
    XCTAssertEqual(TitleEditorSection.pictures(.backdrop), .image(.cover))
    XCTAssertNil(TitleEditorSection(id: "list"))
  }

  func testWithoutASectionTheListComesFirst() {
    let model = TitleImagePickerPreviewData.editor(nil)
    XCTAssertNil(model.selection)
    XCTAssertEqual(model.section, .overview)
    model.selection = .info
    // An iPhone back at the list keeps what was open.
    model.selection = nil
    XCTAssertEqual(model.section, .info)
    XCTAssertEqual(TitleImagePickerPreviewData.editor(.ids).selection, .ids)
  }

  // MARK: - Pictures

  private func slot(_ kind: WorkerImageAdminKind, _ language: WorkerArtworkLanguageTag) -> TitleImageSlot {
    TitleImageSlot(kind: kind, language: language)
  }

  func testAPlaceWithoutAPictureStays() {
    let model = TitleImagePickerPreviewData.irelandModel
    // No Russian logo: the English one shown instead does not fill its place.
    guard case .empty(let standIn) = model.state(of: slot(.logo, .ru)) else { return XCTFail("a Russian logo") }
    XCTAssertEqual(standIn, TitleImageStack.languageName("en"))
    XCTAssertNotNil(model.state(of: slot(.logo, .en)).file)
    XCTAssertNotNil(model.state(of: slot(.poster, .ru)).file)
    XCTAssertNotNil(model.state(of: slot(.poster, .en)).file)
    XCTAssertNotNil(model.state(of: .backdrop).file)
    XCTAssertEqual(TitleImageSlot.slots(of: .cover), [slot(.cover, .ru), slot(.cover, .en), .backdrop])
  }

  func testTheChosenPictureIsFirstOfItsLanguage() {
    let model = TitleImagePickerPreviewData.irelandModel
    let stacks = model.stacks(for: .poster)
    XCTAssertEqual(Array(stacks.map(\.language).prefix(3)), ["ru", "en", "und"])
    XCTAssertEqual(Set(stacks.map(\.language).dropFirst(3)), ["zh", "vi", "de"])
    for stack in stacks.prefix(2) {
      XCTAssertTrue(model.isChosen(stack.files[0], kind: .poster), stack.language)
      XCTAssertFalse(stack.files.dropFirst().contains { model.isChosen($0, kind: .poster) }, stack.language)
    }
    XCTAssertEqual(model.count(for: .poster), stacks.reduce(0) { $0 + $1.files.count })
  }

  func testMakingAPictureMainMovesItToTheFront() async throws {
    let model = TitleImagePickerPreviewData.irelandModel
    let russian = try XCTUnwrap(model.stacks(for: .poster).first)
    let other = try XCTUnwrap(russian.files.last)
    model.ask(other, in: russian)
    XCTAssertEqual(model.pick?.slots, [slot(.poster, .ru)])
    let saved = await model.makeMain(other, in: slot(.poster, .ru))
    XCTAssertTrue(saved)
    XCTAssertEqual(model.stacks(for: .poster).first?.files.first?.url, other.url)
    XCTAssertEqual(model.state(of: slot(.poster, .ru)).file?.url, other.url)
    // Asking for the same one again has nothing to do.
    model.pick = nil
    model.ask(other, in: russian)
    XCTAssertNil(model.pick)
  }

  func testAPictureInAnotherLanguageCanStandInForEither() throws {
    let model = TitleImagePickerPreviewData.irelandModel
    let chinese = try XCTUnwrap(model.stacks(for: .poster).first { $0.language == "zh" })
    XCTAssertEqual(chinese.slots, [slot(.poster, .ru), slot(.poster, .en)])
  }

  func testTheSourceFilterKeepsTheCountsWhole() {
    let model = TitleImagePickerPreviewData.irelandModel
    let all = model.count(for: .poster)
    model.setSourceFilter("filmru", for: .poster)
    XCTAssertEqual(model.stacks(for: .poster).map(\.language), ["ru"])
    XCTAssertEqual(model.count(for: .poster), all)
    XCTAssertEqual(model.sourceChips(for: .poster).reduce(0) { $0 + $1.count }, all)
  }

  func testTheLanguageFilterNarrowsTheGridAndTheSources() {
    let model = TitleImagePickerPreviewData.irelandModel
    let all = model.count(for: .poster)
    XCTAssertEqual(Array(model.languageChoices(for: .poster).map(\.code).prefix(3)), ["ru", "en", "und"])
    XCTAssertEqual(model.languageChoices(for: .poster).reduce(0) { $0 + $1.count }, all)
    model.setLanguageFilter("en", for: .poster)
    XCTAssertEqual(model.stacks(for: .poster).map(\.language), ["en"])
    XCTAssertEqual(Set(model.sourceChips(for: .poster).map(\.source)), ["fanart", "tmdb"])
    XCTAssertEqual(model.count(for: .poster), all)
    model.setSourceFilter("fanart", for: .poster)
    XCTAssertEqual(model.stacks(for: .poster).flatMap(\.files).count, 3)
    // Fanart has nothing in Russian: the grid shows Russian from everywhere, not nothing.
    model.setLanguageFilter("ru", for: .poster)
    XCTAssertNil(model.sourceFilter(for: .poster))
    XCTAssertEqual(model.stacks(for: .poster).map(\.language), ["ru"])
    // A language that is gone from the lists lets everything through.
    model.setLanguageFilter("fr", for: .poster)
    XCTAssertNil(model.languageFilter(for: .poster))
    XCTAssertGreaterThan(model.stacks(for: .poster).count, 1)
  }

  func testMarkedPicturesGetTheirLanguageTogether() async throws {
    let model = TitleImagePickerPreviewData.irelandModel
    let files = model.stacks(for: .poster).flatMap(\.files)
    model.toggle(files[0])
    XCTAssertTrue(model.selected.isEmpty, "marked without Select")
    model.startSelecting()
    for file in files.prefix(3) { model.toggle(file) }
    model.toggle(files[1])
    XCTAssertEqual(model.selected.map(\.url), [files[0].url, files[2].url])
    // What is marked under another filter stays marked.
    model.setLanguageFilter("zh", for: .poster)
    XCTAssertFalse(model.isAllSelected(of: .poster))
    model.selectAll(of: .poster)
    XCTAssertTrue(model.isAllSelected(of: .poster))
    XCTAssertEqual(model.selected.count, 4)
    let saved = await model.setLanguage(model.selected, correction: .language("en"), kind: .poster)
    XCTAssertTrue(saved)
    XCTAssertFalse(model.isSelecting)
    XCTAssertTrue(model.selected.isEmpty)
  }

  func testLeavingASectionEndsTheSelection() {
    let editor = TitleImagePickerPreviewData.editor(.image(.poster))
    editor.pictures.startSelecting()
    editor.selection = .image(.logo)
    XCTAssertFalse(editor.pictures.isSelecting)
  }

  /// A section left while it loads: its `.task` is cancelled, and the system's «cancelled» is no
  /// answer to show. The ask goes on, and the next visit joins it.
  func testASectionLeftWhileLoadingIsNotAFailure() async throws {
    let target = TitleImagePickerPreviewData.irelandTarget
    let images = TitleImageRoute(baseURL: nil)
    let client = SlowWorker.client()
    let ids = TitleIDsModel(target: target, images: images, client: client)
    let details = TitleDetailsModel(target: target, images: images, client: client)
    SlowWorker.asked.withLock { $0 = 0 }
    let visit = Task { async let a: Void = ids.load(); async let b: Void = details.load(); _ = await (a, b) }
    try await Task.sleep(for: .milliseconds(100))
    visit.cancel()
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(ids.phase, .loading)
    XCTAssertEqual(details.phase, .loading)
    await ids.load()
    await details.load()
    XCTAssertEqual(ids.phase, .loaded)
    XCTAssertEqual(ids.fields["imdb"], "tt1234567")
    XCTAssertEqual(details.phase, .loaded)
    // The ids are two asks (the card, then the title's keys), the texts one: none was repeated.
    XCTAssertEqual(SlowWorker.asked.withLock { $0 }, 3)
  }

  func testACancelledRequestIsNeverNamed() {
    let text = WorkerAdminErrorText.text(URLError(.cancelled))
    XCTAssertEqual(text, "Check your connection and try again.".localized)
  }

  func testIDsKeptForMatchingStandApart() throws {
    let groups = TitleImagePickerPreviewData.ids.sections
    let base = try XCTUnwrap(groups.first { $0.id == "base" })
    let reference = try XCTUnwrap(groups.first { $0.id == TitleIDsModel.referenceGroup })
    XCTAssertFalse(base.rows.contains { $0.key == "wikidata" })
    XCTAssertTrue(reference.rows.contains { $0.key == "wikidata" })
    XCTAssertFalse(reference.rows.contains { $0.key == "imdb" })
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

  private func find(_ source: String, _ value: String) -> TitleIDCandidate {
    TitleIDCandidate(source: source, value: value, origin: .search, via: source, url: URL(string: "https://example.com/\(value)")!)
  }

  func testAFindIsTakenRejectedAndGivenBack() {
    let target = TitleImagePickerTarget(kinopubID: 7, imdb: nil, title: "Имя")
    let model = TitleIDsModel(target: target, ids: WorkerTitleIDs(
      ids: ["imdb": .init(value: "tt0133093", method: "card"), "okko": .init(value: "movie/old", method: "watch")], kind: "movie"),
      candidates: [find("filmru", "movies/imya"), find("okko", "movie/new")])
    XCTAssertEqual(model.newCandidates?.count, 2)
    XCTAssertFalse(model.canSave)
    model.take("movies/imya", for: "filmru", pair: "filmru:movies/imya")
    XCTAssertTrue(model.canSave)
    XCTAssertEqual(model.fields["filmru"], "movies/imya")
    model.undecide("movies/imya", for: "filmru", pair: "filmru:movies/imya")
    XCTAssertFalse(model.hasChanges)
    XCTAssertFalse(model.canSave)
    // Another page for a held id: given back, the row has its old one.
    model.take("movie/new", for: "okko", pair: "okko:movie/new")
    XCTAssertEqual(model.fields["okko"], "movie/new")
    model.undecide("movie/new", for: "okko", pair: "okko:movie/new")
    XCTAssertEqual(model.fields["okko"], "movie/old")
    XCTAssertFalse(model.canSave)
    // The cross: nothing in the row, something to save; then nothing again.
    model.take("movies/imya", for: "filmru", pair: "filmru:movies/imya")
    model.reject("movies/imya", for: "filmru", pair: "filmru:movies/imya")
    XCTAssertNil(model.fields["filmru"])
    XCTAssertEqual(model.rejections, ["filmru:movies/imya"])
    XCTAssertTrue(model.canSave)
    model.undecide("movies/imya", for: "filmru", pair: "filmru:movies/imya")
    XCTAssertFalse(model.canSave)
  }

  func testWhatIsDecidedIsNotFoundAgain() {
    let target = TitleImagePickerTarget(kinopubID: 7, imdb: nil, title: "Имя")
    let model = TitleIDsModel(target: target, ids: WorkerTitleIDs(
      ids: ["primevideo": .init(value: "0JGH6GC8COT5XZ7PH2XFGYOEVY", method: "wikidata"),
            "filmru": .init(value: "movies/set-by-hand", method: "manual"),
            "ivi": .init(value: "video/1", method: "watch"),
            "okko": .init(value: "movie/old", method: "watch")],
      kind: "movie", also: ["ivi:video/2"]),
      candidates: [find("primevideo", "amzn1.dv.gti.39aa8c99-a52e-42ee-9a3e-fd3eab2c40a9"), find("filmru", "movies/other"),
                   find("ivi", "video/2"), find("okko", "movie/new")])
    // Prime Video's other id of the same page, a service set by hand, a second page already held.
    XCTAssertEqual(model.newCandidates?.map(\.id), ["okko:movie/new"])
  }

  /// macOS 27 keeps a context menu that was opened: its actions must not keep the editor's pictures.
  func testAnOpenedMenuDoesNotKeepTheModel() {
    let file = TitleImagePickerPreviewData.candidate("/a.jpg", lang: "ru", w: 100, h: 100, vote: 1)
    var model: TitleImagePickerModel? = TitleImagePickerPreviewData.irelandModel
    weak let released = model
    let mark = model?.languageMark(for: file, kind: .poster, language: "ru")
    model = nil
    XCTAssertNotNil(mark)
    XCTAssertNil(released)
  }
}

/// A worker that takes half a second to answer.
private final class SlowWorker: URLProtocol, @unchecked Sendable {
  static let asked = Mutex(0)
  private let stopped = Mutex(false)

  static func client() -> WorkerImageAdminClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [SlowWorker.self]
    return WorkerImageAdminClient(baseURL: URL(string: "https://worker.test")!, token: "test",
                                  session: URLSession(configuration: configuration))
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() { stopped.withLock { $0 = true } }

  override func startLoading() {
    Self.asked.withLock { $0 += 1 }
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [self] in
      guard !stopped.withLock({ $0 }), let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else { return }
      let body = url.path().hasSuffix("details") ? #"{"sources":{},"edits":{}}"# : #"{"ids":{"imdb":{"value":"tt1234567"}}}"#
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(body.utf8))
      client?.urlProtocolDidFinishLoading(self)
    }
  }
}
