//
//  EpisodeTitleTests.swift
//
//  «Season 1, Episode 1: Эпизод 1» — seen on device 2026-09-29. The name slot held the
//  number spelled out.
//

import XCTest
@testable import PiraticMedia

final class EpisodeTitleTests: XCTestCase {

  func testANumberSpelledOutIsNotAName() {
    for title in ["Эпизод 1", "эпизод 12", "Серия 3", "Серия №3", "1 серия", "Episode 12",
                  "Ep. 4", "S01E01", "s1 e2", "#5", "7", "Выпуск 10", "Часть 2", "Part 2"] {
      XCTAssertTrue(EpisodeTitle.isPlaceholder(title), title)
      XCTAssertNil(EpisodeTitle.meaningful(title), title)
    }
  }

  /// «Дар» 1x10 in «Календарь» was called «10화», TheTVDB's Korean "episode 10" (Sasha,
  /// 2027-01-02). The rest is what TMDB answers in each of its languages.
  func testANumberSpelledOutInAnotherLanguageIsNotAName() {
    for title in ["10화", "제10화", "제 10 회", "에피소드 10", "第10話", "第１０話", "第 12 集", "第十二集", "エピソード10",
                  "ตอนที่ 10", "Episodio 12", "Épisode 12", "Folge 12", "12. Bölüm", "Odcinek 12", "Aflevering 12", "Avsnitt 12",
                  "Afsnit 12", "Jakso 12", "12. epizoda", "Epizóda 12", "12. epizód", "Episodul 12", "Επεισόδιο 12", "Епизод 12",
                  "Епизода 12", "פרק 12", "الحلقة 12", "\u{202B}قسمت 12", "Epizodas 12", "12. sērija", "Epızod 12", "Episodi 12"] {
      XCTAssertNil(EpisodeTitle.meaningful(title), title)
      XCTAssertNil(EpisodeTitle.meaningful(title.decomposedStringWithCanonicalMapping), "\(title), decomposed")
    }
    for title in ["믿음의 야구", "돌멩이의 난", "1회용 사랑", "10화 약속", "第10話 約束", "一期一会", "Folge mir"] {
      XCTAssertEqual(EpisodeTitle.meaningful(title), title)
    }
    XCTAssertEqual(EpisodeText(season: nil, number: 10, name: "10화").listItem(language: .ru), "10 серия")
  }

  /// TMDB's «Слово пацана»: the first letter is a Latin C, spelled as an escape because the
  /// two look the same here.
  func testALatinLookalikeLetterDoesNotMakeAName() {
    for title in ["\u{43}ерия 1", "\u{63}ерия 12", "Эпиз\u{6F}д 3", "\u{42}ыпуск 4"] {
      XCTAssertNil(EpisodeTitle.meaningful(title), title)
    }
    let episode = EpisodeText(season: nil, number: 1, name: "\u{43}ерия 1")
    XCTAssertEqual(episode.listItem(language: .ru), "1 серия")
    XCTAssertEqual(episode.listItem(language: .en), "Episode 1")
    XCTAssertEqual(EpisodeTitle.meaningful("\u{43}ерия ошибок"), "\u{43}ерия ошибок")
  }

  /// Sasha, 2026-12-25: «1: Первая серия», «2: Вторая серия».
  func testAnOrdinalOfTheSameNumberIsNotAName() {
    let titles: [(String, Int)] = [
      ("Первая серия", 1), ("Вторая серия", 2), ("Третья серия", 3), ("Четвёртая серия", 4),
      ("Седьмой эпизод", 7), ("Третий выпуск", 3), ("Серия первая", 1), ("Вторая", 2),
      ("Сороковая серия", 40), ("Двадцать первая серия", 21), ("Девяносто девятая серия", 99),
      ("1-я", 1), ("2-я серия", 2), ("2я серия", 2), ("3-й эпизод", 3), ("10-ая серия", 10), ("5‑я серия", 5),
      ("1st", 1), ("2nd Episode", 2), ("3rd episode", 3), ("11th Episode", 11),
      ("First Episode", 1), ("The Second Episode", 2), ("Twenty-First Episode", 21),
      ("Episode One", 1), ("Part Two", 2), ("Chapter Twenty-Two", 22),
    ]
    for (title, number) in titles {
      XCTAssertNil(EpisodeTitle.meaningful(title, number: number), title)
      XCTAssertEqual(EpisodeTitle.meaningful(title, number: number + 1), title, "another number")
      XCTAssertEqual(EpisodeTitle.meaningful(title), title, "number unknown")
    }
    XCTAssertEqual(EpisodeText(season: nil, number: 2, name: "Вторая серия").listItem(language: .ru), "2 серия")
    XCTAssertEqual(EpisodeText(season: nil, number: 2, name: "2nd Episode").listItem(language: .en), "Episode 2")
  }

  func testANameWithAnOrdinalAndMoreIsKept() {
    for title in ["Первая кровь", "Первая серия, последняя ночь", "First Blood", "One", "No One",
                  "1 и 1 серия", "Первая и вторая серия", "Part One: Pilot", "The One"] {
      XCTAssertEqual(EpisodeTitle.meaningful(title, number: 1), title)
    }
  }

  func testAnOrdinalLosesToARealName() {
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Первая серия", metadata: "Свежая кровь", number: 1, language: .ru),
                   "Свежая кровь")
    XCTAssertEqual(EpisodeTitle.localized("Первая серия / Pilot", number: 1, language: .ru), "Pilot")
  }

  func testARealNameIsKept() {
    for title in ["Pilot", "Goodbye Earl", "Эпизод с Ревеккой", "Серия ошибок",
                  "Part of the Plan", "Зима близко"] {
      XCTAssertFalse(EpisodeTitle.isPlaceholder(title), title)
      XCTAssertEqual(EpisodeTitle.meaningful(title), title)
    }
    XCTAssertNil(EpisodeTitle.meaningful("   "))
    XCTAssertNil(EpisodeTitle.meaningful(nil))
  }

  /// The name follows the app's language from whichever source has it, then the other.
  func testRussianMetadataNameBeatsKinopubEnglishOnlyName() {
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Young Blood", metadata: "Свежая кровь", language: .ru), "Свежая кровь")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Young Blood", metadata: "Эпизод 4", language: .ru), "Young Blood")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Молодая кровь", metadata: "Свежая кровь", language: .ru), "Молодая кровь")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Свежая кровь", metadata: "Young Blood", language: .en), "Young Blood")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Young Blood", metadata: "Свежая кровь", language: .en), "Young Blood")
    XCTAssertEqual(EpisodeTitle.preferred(kinopub: "Свежая кровь", metadata: nil, language: .en), "Свежая кровь")
  }

  /// kino.pub's placeholder loses to TMDB's real name.
  func testAPlaceholderLosesToARealName() throws {
    let kinopub = MediaFragment(.kinopub, .episode) { $0.title = "Эпизод 1"; $0.episodeNumber = 1 }
    let tmdb = MediaFragment(.tmdb, .episode) { $0.title = "Winter Is Coming"; $0.episodeNumber = 1 }
    XCTAssertEqual(try XCTUnwrap(MediaAggregator.merge([kinopub, tmdb])).title, "Winter Is Coming")
  }

  /// The name in the viewer's language wins over the source order, and only then.
  func testTheMergeTakesTheNameInTheViewersLanguage() throws {
    let kinopub = MediaFragment(.kinopub, .episode) { $0.title = "Young Blood"; $0.episodeNumber = 1 }
    let tmdb = MediaFragment(.tmdb, .episode) { $0.title = "Свежая кровь"; $0.episodeNumber = 1 }
    let russian = try XCTUnwrap(MediaAggregator.merge([kinopub, tmdb], language: .ru))
    XCTAssertEqual(russian.title, "Свежая кровь")
    XCTAssertEqual(russian.provenance[.title], .tmdb)
    XCTAssertEqual(MediaAggregator.merge([kinopub, tmdb], language: .en)?.title, "Young Blood")
    XCTAssertEqual(MediaAggregator.merge([kinopub], language: .ru)?.title, "Young Blood")
  }

  func testARememberedNameBelongsToItsLanguage() {
    let names = EpisodeNames()
    names.remember([.init(id: 1, supplied: "Young Blood", shown: "Свежая кровь")], language: .ru)
    XCTAssertEqual(names.name(for: 1, language: .ru), "Свежая кровь")
    XCTAssertNil(names.name(for: 1, language: .en))
    // Once kino.pub has the name itself, its own serves.
    names.remember([.init(id: 1, supplied: "Свежая кровь", shown: "Свежая кровь")], language: .ru)
    XCTAssertNil(names.name(for: 1, language: .ru))
  }

  func testNamesSurviveARelaunch() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let names = EpisodeNames(fileURL: url)
    names.remember([.init(id: 1, supplied: "Young Blood", shown: "Свежая кровь")], language: .ru)
    names.save()
    XCTAssertEqual(EpisodeNames(fileURL: url).name(for: 1, language: .ru), "Свежая кровь")
  }

  /// With no name anywhere, the episode line is just its number.
  func testNoNameMeansJustTheNumber() throws {
    let kinopub = MediaFragment(.kinopub, .episode) { entity in
      entity.title = "Эпизод 1"
      entity.seasonNumber = 1
      entity.episodeNumber = 1
    }
    let episode = try XCTUnwrap(MediaAggregator.merge([kinopub]))
    XCTAssertNil(episode.title)
    let show = MediaEntity(kind: .show, title: "Трудно быть богом")
    XCTAssertEqual(PlayerInfo(context: MediaContext(item: episode, parent: show)).subtitle,
                   "Season 1, Episode 1")
  }

  /// Only episodes: a film may well be called "1917".
  func testOnlyEpisodesAreJudged() throws {
    let film = MediaFragment(.kinopub, .movie) { $0.title = "1917" }
    XCTAssertEqual(try XCTUnwrap(MediaAggregator.merge([film])).title, "1917")
  }
  func testBilingualEpisodeTitlesFollowInterfaceLanguage() {
    XCTAssertEqual(EpisodeTitle.localized("Пилот / Pilot", language: .ru), "Пилот")
    XCTAssertEqual(EpisodeTitle.localized("Пилот / Pilot", language: .en), "Pilot")
    XCTAssertEqual(EpisodeTitle.localized("Эпизод 1 / Pilot", language: .ru), "Pilot")
    XCTAssertEqual(EpisodeTitle.localized("Пилот / Episode 1", language: .en), "Пилот")
    XCTAssertEqual(EpisodeTitle.localized("11/9", language: .en), nil)
    XCTAssertEqual(EpisodeTitle.localized("9/11: A Day", language: .en), "9/11: A Day")
  }

  func testKnownTitlePairUsesSecondValueInEnglish() {
    XCTAssertEqual(MediaTitleText.preferred(localized: "Тед Лассо", original: "Ted Lasso", language: .en), "Ted Lasso")
    XCTAssertEqual(MediaTitleText.preferred(localized: "Тед Лассо", original: "Ted Lasso", language: .ru), "Тед Лассо")
    XCTAssertEqual(MediaTitleText.preferred(localized: "Брат", original: nil, language: .en), "Брат")
  }

}
