import XCTest
@testable import KinoPubBackend

/// The texts are Кинопаб's own, by title id.
final class KinoPubPlotTests: XCTestCase {
  private func read(_ raw: String, file: StaticString = #filePath, line: UInt = #line) -> KinoPubPlot {
    let plot = KinoPubPlot(raw)
    // What is kept on disk is read again.
    XCTAssertEqual(KinoPubPlot(plot.text).text, plot.text, file: file, line: line)
    XCTAssertTrue(KinoPubPlot(plot.text).extras.isEmpty, file: file, line: line)
    return plot
  }

  func testATaggedNoteLeavesTheText() {
    let plot = read("Глобальная катастрофа.\n\n<code>3 сезон - перевод субтитрами!</code>") // 87616
    XCTAssertEqual(plot.text, "Глобальная катастрофа.")
    XCTAssertEqual(plot.extras.notes, ["3 сезон - перевод субтитрами!"])
    // 83056: two lines; 107476: one line break before the tag.
    XCTAssertEqual(read("Школа.\n\n<code>Последние 8 эпизодов! \n6 сезон!</code>").extras.notes, ["Последние 8 эпизодов!\n6 сезон!"])
    XCTAssertEqual(read("Филистимляне.\r\n<code>Начало действия: 00:19:30</code>").text, "Филистимляне.")
  }

  func testANoteTakesTheListAfterIt() {
    let plot = read("Опасность.\n\n<code>Порядок просмотра:</code>\nВыжившие - Сезон 1\nВыжившие - Огни") // 73711
    XCTAssertEqual(plot.text, "Опасность.")
    XCTAssertEqual(plot.extras.notes, ["Порядок просмотра:\nВыжившие - Сезон 1\nВыжившие - Огни"])
  }

  func testANoteWithoutATag() {
    let plot = read("Влияние.\r\n\r\n Внимание! Перевод отсутствует. Присутствуют русские субтитры.\n Добавлена вторая серия.") // 14442
    XCTAssertEqual(plot.text, "Влияние.")
    XCTAssertEqual(plot.extras.notes, ["Внимание! Перевод отсутствует. Присутствуют русские субтитры.\nДобавлена вторая серия."])
    XCTAssertEqual(read("Flamenco music.\n\nБез перевода").extras.notes, ["Без перевода"]) // 20854
    // 44092: in the middle of a paragraph it is a part of it.
    XCTAssertTrue(read("Основа криминалистики. Внимание! Не для слабонервных!").extras.isEmpty)
    XCTAssertEqual(read("<code>Внимание! Одна пометка</code>").text, "Внимание! Одна пометка")
  }

  func testEntities() {
    XCTAssertEqual(read("роман &quot;Код Да Винчи&quot; &amp; другие").text, "роман \"Код Да Винчи\" & другие")
    XCTAssertEqual(read("они называют &lt;аномалиями&gt;.").text, "они называют <аномалиями>.") // 18126
  }

  func testMarkup() {
    XCTAssertEqual(read("<b>Режиссер:</b> Филипп").text, "Режиссер: Филипп") // 13259
    XCTAssertEqual(read("насчитывается [b]275[/b] видов").text, "насчитывается 275 видов") // 9762
    XCTAssertEqual(read("мотивами.\n[size= 12px]Вы можете[/size]\nспектр").text, "мотивами.\nВы можете\nспектр") // 9691
    XCTAssertEqual(read("человек…\r\n\r\n\r\n \r\n\r\n[b]\r\n[/b]").text, "человек…") // 10105
    XCTAssertEqual(read("«We Are Twisted F*ing Sister!»** — это").text, "«We Are Twisted F*ing Sister!» — это") // 120442
  }

  func testBracketsThatAreTextStay() {
    for text in ["цветов и образов в каждом видео <...>, кажется", "[UNVRS] в Ибице", "[Fast] & [Loud]",
                 "их A******* будет разорван", "5 < 6 и 7 > 2"] {
      XCTAssertEqual(read(text).text, text)
    }
  }

  func testLinksToTitles() {
    let plot = read("Виза К-1.\n\nВиза невесты. Виза жениха - https://kino.pub/item/view/81949\nЧто было дальше? - https://kino.pub/item/view/82420") // 82750
    XCTAssertEqual(plot.text, "Виза К-1.")
    XCTAssertEqual(plot.extras.links, [.init(title: "Виза невесты. Виза жениха", itemID: 81949),
                                       .init(title: "Что было дальше?", itemID: 82420)])
    XCTAssertEqual(read("Кирк.\n\nhttps://kino.pub/item/view/6281\tСтартрек: Возмездие").extras.links,
                   [.init(title: "Стартрек: Возмездие", itemID: 6281)]) // 10555
    XCTAssertEqual(read("Эдварда.\n\nСпин-офф \"Пропавший без вести\".  https://kino.pub/item/view/16335").extras.links,
                   [.init(title: "Спин-офф \"Пропавший без вести\".", itemID: 16335)]) // 46972
  }

  func testANoteThatIsALink() {
    let url = "https://store.steampowered.com/app/2243560/_____I/" // 100717
    let plot = read("До событий игры.\n<code>\(url)</code>")
    XCTAssertEqual(plot.extras, PlotExtras(links: [.init(title: "store.steampowered.com", url: URL(string: url))]))
  }

  func testATitleIsReadCleanAndKeepsItsExtrasOnDisk() throws {
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(MediaItem.mock())) as? [String: Any])
    json["plot"] = "&quot;Текст&quot;\n<code>Перевод - субтитры</code>"
    let item = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(item.plot, "\"Текст\"")
    XCTAssertEqual(item.plotExtras?.notes, ["Перевод - субтитры"])
    let kept = try JSONDecoder().decode(MediaItem.self, from: JSONEncoder().encode(item))
    XCTAssertEqual(kept.plot, item.plot)
    XCTAssertEqual(kept.plotExtras, item.plotExtras)
    let scored = item.withScores(imdbRating: 7, imdbVotes: 1, kinopoiskRating: nil, kinopoiskVotes: nil)
    XCTAssertEqual(scored.plotExtras, item.plotExtras)
  }
}
