//
//  TitleCharactersTests.swift
//
//  The worker's `/v1/characters` answer (`workers/tmdb-proxy/src/characters.js`) and the
//  TMDB voice-cast fallback.
//

import XCTest
@testable import PiraticMetadata

final class TitleCharactersTests: XCTestCase {
  func testDecodesWorkerAnswer() throws {
    let json = #"{"source":"mal","characters":[{"name":"Edward Elric","name_ru":"Эдвард Элрик","image":"https://cdn.myanimelist.net/images/characters/9/ed.jpg","main":true,"mal":11,"voices":[{"name":"Romi Park","name_ru":"Роми Пак","lang":"ja","mal":2}]}]}"#
    let dto = try JSONDecoder().decode(CharactersDTO.self, from: Data(json.utf8))
    let ed = try XCTUnwrap(dto.titleCharacters.first)
    XCTAssertEqual(ed.id, "mal.11")
    XCTAssertEqual(ed.localizedName, "Эдвард Элрик")
    XCTAssertTrue(ed.isMain)
    XCTAssertEqual(ed.voice?.localizedName, "Роми Пак")
    XCTAssertEqual(ed.voice?.language, "ja")
  }

  func testDecodesTrailers() throws {
    let json = #"{"source":"mal","characters":[],"trailers":[{"site":"YouTube","key":"AbCdEfGhIjK","name":"PV","source":"mal"},{"site":"YouTube","key":"ZZZZZZZZZZZ","lang":"ja","source":"tvdb"}]}"#
    let dto = try JSONDecoder().decode(CharactersDTO.self, from: Data(json.utf8))
    XCTAssertEqual(dto.trailerRefs.map(\.key), ["AbCdEfGhIjK", "ZZZZZZZZZZZ"])
    XCTAssertNil(dto.trailerRefs.first?.language)
    XCTAssertEqual(dto.trailerRefs.last?.language, "ja")
    XCTAssertTrue(dto.trailerRefs.allSatisfy(\.isYouTube))
    // The first worker's answer had no trailers.
    let old = try JSONDecoder().decode(CharactersDTO.self, from: Data(#"{"source":null,"characters":[]}"#.utf8))
    XCTAssertTrue(old.trailerRefs.isEmpty)
  }

  func testVoiceMatchesCastForRussianNameAndTMDBId() {
    let character = TitleCharacter(id: "tvdb.6", name: "Homer Simpson",
                                   voices: [VoiceCredit(name: "Dan Castellaneta")])
    let cast = [CastMember(name: "Дэн Кастелланета", localizedName: "Dan Castellaneta",
                           photo: URL(string: "https://img/dan.jpg"), tmdbPersonId: 198)]
    let voice = TitleCharacter.matched([character], cast: cast).first?.voice
    XCTAssertEqual(voice?.localizedName, "Дэн Кастелланета")
    XCTAssertEqual(voice?.tmdbPersonId, 198)
    XCTAssertEqual(voice?.photo?.absoluteString, "https://img/dan.jpg")
  }

  /// «Подруга моей девушки» and others: MyAnimeList has an anime's voices in Latin letters, TMDB
  /// in Russian and Japanese characters only (real spellings of both).
  func testVoicesMatchARussianCastOfAnAnime() {
    let pairs = [
      ("Sayaka Hashi", "Саяка Хаши"), ("Miki Hase", "Мики Хасэ"), ("Ryouka Yuzuki", "Рёка Юдзуки"),
      ("Ryuuga Nagaike", "Руга Нагаике"), ("Junichi Suwabe", "Дзюнъити Сувабэ"),
      ("Yoji Ueda", "Ёдзи Уэда"), ("Hiroki Touchi", "Хироки Тоти"), ("Jouji Nakata", "Дзёдзи Наката"),
      ("Shoumaru Zouza", "Сёмару Садза"), ("Kazuya Saji", "Кадзуя Садзи"), ("Yuu Hayashi", "Ю Хаяши"),
      ("Atsushi Miyauchi", "Ацуси Мияути"), ("Akio Ootsuka", "Акио Оцука"), ("Yui Ishikawa", "Юи Исикава"),
    ]
    let cast = pairs.enumerated().map {
      CastMember(name: $1.1, character: $1.0 == "Ryuuga Nagaike" ? "Takeru Hidaka (voice)" : "\($1.0)'s role (voice)",
                 tmdbPersonId: $0 + 1)
    }
    let strangers = ["Kana Hanazawa", "Erica Mendez", "Yuji Ueda", "Keiji Fujiwara", "Yuki Hayashi"]
    let characters = (pairs.map(\.0) + strangers).map {
      TitleCharacter(id: $0, name: "Takeru Hidaka", voices: [VoiceCredit(name: $0)])
    }
    let voices = TitleCharacter.matched(characters, cast: cast).compactMap(\.voice)
    for (index, pair) in pairs.enumerated() where pair.0 != "Shoumaru Zouza" {
      XCTAssertEqual(voices[index].tmdbPersonId, index + 1, pair.0)
      XCTAssertEqual(voices[index].localizedName, pair.1)
    }
    for voice in voices.suffix(strangers.count) { XCTAssertNil(voice.tmdbPersonId, voice.name) }
  }

  func testWhoIsHeardMoreThanSeenIsAVoiceActor() {
    func credit(_ id: Int, _ character: String, _ role: PersonCreditRole = .acting) -> PersonCredit {
      var credit = PersonCredit(tmdbId: id, mediaType: "tv", title: "T", character: character)
      credit.roles = [role]
      return credit
    }
    XCTAssertTrue(TitleCharacter.isVoiceActor([credit(1, "Kaori Koga (voice)")]))
    XCTAssertTrue(TitleCharacter.isVoiceActor([credit(1, "A (voice)"), credit(2, "B (voice)"), credit(3, "C"),
                                               credit(4, "Self", .asSelf), credit(5, "Self", .asSelf)]))
    XCTAssertFalse(TitleCharacter.isVoiceActor([credit(1, "Woody (voice)"), credit(2, "Forrest Gump")]))
    XCTAssertFalse(TitleCharacter.isVoiceActor([]))
  }

  func testRomajiKeyReadsBothAlphabets() {
    XCTAssertEqual(PersonNameMatch.romajiKey("Син-ити Ёсино"), PersonNameMatch.romajiKey("Yoshino Shin'ichi"))
    XCTAssertEqual(PersonNameMatch.romajiKey("Кэйдзи Фудзивара"), PersonNameMatch.romajiKey("Keiji Fujiwara"))
    XCTAssertEqual(PersonNameMatch.romajiKey("Юко Кайда"), PersonNameMatch.romajiKey("Yūko Kaida"))
    XCTAssertNotEqual(PersonNameMatch.romajiKey("Юдзи Уэда"), PersonNameMatch.romajiKey("Yoji Ueda"))
    XCTAssertNil(PersonNameMatch.romajiKey("羽紫さや花"))
    // Two of the cast that read the same: no one is picked by it.
    let twins = [CastMember(name: "Юки Оно", tmdbPersonId: 1), CastMember(name: "Юуки Оно", tmdbPersonId: 2)]
    let character = TitleCharacter(id: "a", name: "A", voices: [VoiceCredit(name: "Yuuki Ono")])
    XCTAssertNil(TitleCharacter.matched([character], cast: twins).first?.voice?.tmdbPersonId)
  }

  func testVoiceCastFallbackDropsVoiceTag() {
    let cast = [
      CastMember(name: "Том Хэнкс", localizedName: "Tom Hanks", character: "Woody (voice)", department: "Acting", tmdbPersonId: 31),
      CastMember(name: "Тим Аллен", localizedName: "Tim Allen", character: "Buzz Lightyear / Toy (voice)", department: "Acting"),
      CastMember(name: "Кто-то", character: nil, department: "Acting"),
    ]
    let list = TitleCharacter.fromVoiceCast(cast)
    XCTAssertEqual(list.map(\.name), ["Woody", "Buzz Lightyear"])
    XCTAssertEqual(list.first?.voice?.name, "Tom Hanks")
    XCTAssertEqual(list.first?.voice?.localizedName, "Том Хэнкс")
    XCTAssertEqual(list.first?.voice?.tmdbPersonId, 31)
  }

  func testActorPhotosAreNotCharacterArt() {
    func character(_ index: Int, art: Bool) -> TitleCharacter {
      TitleCharacter(id: "\(index)", name: "C\(index)", image: art ? URL(string: "https://img/\(index).jpg") : nil,
                     voices: [VoiceCredit(name: "V\(index)", photo: URL(string: "https://img/v\(index).jpg"))])
    }
    XCTAssertFalse(TitleCharacter.hasCharacterArt([]))
    XCTAssertFalse(TitleCharacter.hasCharacterArt((0..<7).map { character($0, art: false) }))
    // One drawn character among twelve is still the voices' row.
    XCTAssertFalse(TitleCharacter.hasCharacterArt((0..<12).map { character($0, art: $0 == 1) }))
    // The leads are drawn, the long tail is not.
    XCTAssertTrue(TitleCharacter.hasCharacterArt((0..<30).map { character($0, art: $0 < 4) }))
  }

  func testCastTakesItsRolesFaces() {
    func character(_ name: String, art: String?, actor: String) -> TitleCharacter {
      TitleCharacter(id: name, name: name, image: art.flatMap { URL(string: "https://img/\($0).jpg") },
                     voices: [VoiceCredit(name: actor, photo: URL(string: "https://img/actor.jpg"))])
    }
    let characters = [
      character("Sayid Jarrah", art: "sayid", actor: "Naveen Andrews"),
      character("Sarah Manning", art: "sarah", actor: "Tatiana Maslany"),
      character("Alison Hendrix", art: "alison", actor: "Tatiana Maslany"),
      character("Walt Lloyd", art: nil, actor: "Malcolm David Kelley"),
    ]
    let cast = [
      CastMember(name: "Навин Эндрюс", localizedName: "Naveen Andrews", tmdbPersonId: 1),
      CastMember(name: "Tatiana Maslany", tmdbPersonId: 2),
      CastMember(name: "Malcolm David Kelley", tmdbPersonId: 3),
      CastMember(name: "Хорхе Гарсиа", tmdbPersonId: 4),
    ]
    let art = TitleCharacter.art(in: characters, for: cast.map { ($0.tmdbPersonId, $0) })
    XCTAssertEqual(art[1]?.lastPathComponent, "sayid.jpg")
    XCTAssertEqual(art[2]?.lastPathComponent, "sarah.jpg", "the main one of two roles")
    XCTAssertNil(art[3], "no art: the actor's photo, never TheTVDB's own copy of it")
    XCTAssertNil(art[4])
    XCTAssertTrue(TitleCharacter.art(in: [], for: cast.map { ($0.tmdbPersonId, $0) }).isEmpty)
    // Sources send an empty Russian name for an actor they do not translate.
    let unnamed = TitleCharacter(id: "ben", name: "Ben Linus", image: URL(string: "https://img/ben.jpg"),
                                 voices: [VoiceCredit(name: "Michael Emerson", localizedName: "")])
    let stranger = CastMember(name: "Хорхе Гарсиа", localizedName: "", tmdbPersonId: 4)
    XCTAssertTrue(TitleCharacter.art(in: [unnamed], for: [(4, stranger)]).isEmpty)
  }

  /// «Слово пацана»: TheTVDB has the cast in Latin letters only, TMDB in Russian only.
  func testCastTakesItsRolesFacesAcrossAlphabets() {
    func character(_ name: String, art: String?, actor: String) -> TitleCharacter {
      TitleCharacter(id: name, name: name, image: art.flatMap { URL(string: "https://img/\($0).jpg") },
                     voices: [VoiceCredit(name: actor)])
    }
    let characters = [
      character("Андрей", art: "andrey", actor: "Leon Kemstach"),
      character("Марат", art: "marat", actor: "Ruzil Minekaev"),
      character("Вова", art: "vova", actor: "Ivan Yankovsky"),
      character("Наташа", art: "natasha", actor: "Elizaveta Bazykina"),
      character("Ирина", art: "irina", actor: "Anastasiya Krasovskaya"),
      character("Кащей", art: nil, actor: "Nikita Kologriviy"),
      character("Айгуль", art: nil, actor: "Anna Peresild"),
    ]
    let names = ["Иван Янковский", "Рузиль Минекаев", "Леон Кемстач", "Елизавета Базыкина",
                 "Анастасия Красовская", "Никита Кологривый", "Анна Пересильд", "Юлия Пересильд",
                 "Сергей Бурунов", "Иван Янкин"]
    let art = TitleCharacter.art(in: characters, for: names.map { ($0, CastMember(name: $0)) })
    XCTAssertEqual(art.mapValues(\.lastPathComponent), [
      "Иван Янковский": "vova.jpg", "Рузиль Минекаев": "marat.jpg", "Леон Кемстач": "andrey.jpg",
      "Елизавета Базыкина": "natasha.jpg", "Анастасия Красовская": "irina.jpg",
    ])
  }

  /// TMDB's Russian cast keeps the Latin spelling TheTVDB knows its actors by.
  func testCreditKeepsItsLatinName() throws {
    func latin(_ name: String, _ original: String) throws -> String? {
      let json = try JSONSerialization.data(withJSONObject: ["name": name, "original_name": original])
      return try JSONDecoder().decode(TMDBCredit.self, from: json).latinName
    }
    XCTAssertEqual(try latin("Мэттью Фокс", "Matthew Fox"), "Matthew Fox")
    XCTAssertNil(try latin("Ким Юнджин", "김윤진"))
    XCTAssertNil(try latin("Иван Янковский", "Иван Янковский"))
    XCTAssertNil(try latin("Ivan Yankovsky", "Иван Янковский"))
  }

  func testRoleNameDropsVoiceTag() {
    XCTAssertEqual(TitleCharacter.roleName("Tigger (voice)"), "Tigger")
    XCTAssertEqual(TitleCharacter.roleName("Roo (Honey Tree) (voice)"), "Roo (Honey Tree)")
    XCTAssertEqual(TitleCharacter.roleName("Katya"), "Katya")
  }

  func testMostlyVoicesIsAnAnimatedCast() {
    let anime = [
      CastMember(name: "Natsuki Hanae", character: "Tanjiro Kamado (voice)", department: "Acting", order: 0),
      CastMember(name: "Takahiro Sakurai", character: "Giyu Tomioka (voice)", department: "Acting", order: 1),
      CastMember(name: "Akira Ishida", character: "Akaza (voice)", department: "Acting", order: 2),
      CastMember(name: "Narrator", character: "Narrator", department: "Acting", order: 3),
    ]
    XCTAssertTrue(TitleCharacter.isMostlyVoices(anime))
    let film = [
      CastMember(name: "Tim Robbins", character: "Andy Dufresne", department: "Acting", order: 0),
      CastMember(name: "Morgan Freeman", character: "Ellis Boyd 'Red' Redding", department: "Acting", order: 1),
      CastMember(name: "A", character: "Guard (voice)", department: "Acting", order: 2),
    ]
    XCTAssertFalse(TitleCharacter.isMostlyVoices(film))
    XCTAssertFalse(TitleCharacter.isMostlyVoices([]))
  }
}
