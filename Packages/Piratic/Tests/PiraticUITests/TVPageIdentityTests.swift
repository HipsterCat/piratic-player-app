#if os(tvOS)
import XCTest
import PiraticMedia
@testable import PiraticUI

final class TVPageIdentityTests: XCTestCase {

  private func card(_ id: Int, title: String = "T") -> MediaCard {
    MediaCard(id: id, posterURL: "", title: title)
  }

  /// Every page's sections pass through `uniquedItems`: a strip's number got lost there.
  func testAStripKeepsItsCount() {
    let strip = TVPageSection.strip(id: "companies", title: "Companies", count: "3", groups: [])
    XCTAssertEqual(strip.uniquedItems().count, "3")
  }

  /// Following and Continue share title ids. The cell class must travel with the
  /// item id, or reconfigure dequeues a still into a poster cell.
  func testAPosterAndAStillOfTheSameTitleAreDifferentIdentities() {
    let posters = TVPageSection.posters(id: "library", title: nil, flow: .grid, cards: [card(42)])
    let stills = TVPageSection.stills(id: "library", title: nil, flow: .grid, cards: [card(42)])
    XCTAssertNotEqual(posters.itemID(at: 0), stills.itemID(at: 0))
    XCTAssertEqual(posters.itemID(at: 0).registration, .poster)
    XCTAssertEqual(stills.itemID(at: 0).registration, .still)
  }

  /// Progress and artwork on a refresh must not mint a new cell. Focus stays on
  /// the same lockup; the cell is reconfigured in place.
  func testACardsIdentityIgnoresProgressAndArtwork() {
    let rest = TVPageSection.posters(
      id: "home.hot", title: nil, flow: .rail,
      cards: [MediaCard(id: 42, posterURL: "https://a.example/p.jpg", title: "Silo",
                        progress: 0.1)]
    )
    let refreshed = TVPageSection.posters(
      id: "home.hot", title: nil, flow: .rail,
      cards: [MediaCard(id: 42, posterURL: "https://b.example/p.jpg", title: "Silo",
                        progress: 0.8)]
    )
    XCTAssertEqual(rest.itemID(at: 0), refreshed.itemID(at: 0))
    XCTAssertEqual(rest.itemID(at: 0).item, "card.42")
  }

  /// Words can change under the same cover; the cell class cannot. Reconfigure is
  /// safe only while the registration stays put.
  func testAPostersRegistrationStaysPutWhenOnlyItsWordsChange() {
    let first = TVPageSection.posters(id: "library.watchlist", title: nil, flow: .grid,
                                      cards: [card(42, title: "A")])
    let next = TVPageSection.posters(id: "library.watchlist", title: nil, flow: .grid,
                                     cards: [card(42, title: "B")])
    XCTAssertEqual(first.itemID(at: 0), next.itemID(at: 0))
    XCTAssertEqual(first.itemID(at: 0).registration, .poster)
  }

  /// Cast & Crew is a strip of people in three columns: they are wide cards, not round
  /// person lockups grown to a third of the screen.
  func testAPersonInAStripIsAWideCard() {
    let person = TVUIKitPerson(id: "actor:Уиллем Дефо", name: "Уиллем Дефо",
                               nameComponents: TVUIKitPerson.nameComponents(from: "Уиллем Дефо"),
                               caption: nil, photoURL: nil)
    let section = TVPageSection.strip(id: "credits", groups: [
      TVPageGroup(id: "people", title: nil, columns: 3, items: [.person(person)])
    ])
    XCTAssertEqual(section.itemID(at: 0).registration, .card)
  }

  /// Search's top cards put people between titles. They are the same wide card as Cast &
  /// Crew (`testAPersonInAStripIsAWideCard`), never the round lockup at a third of the screen.
  func testAPersonAmongSearchCardsIsAWideCard() {
    let person = TVUIKitPerson(id: "actor:Уиллем Дефо", name: "Уиллем Дефо",
                               nameComponents: TVUIKitPerson.nameComponents(from: "Уиллем Дефо"),
                               caption: "Actor", photoURL: nil)
    let section = TVPageSection.cards(id: "top", title: nil, columns: 3, rows: 2,
                                      items: [.card(card(1)), .person(person)])
    XCTAssertEqual(section.itemID(at: 1).registration, .card)
    let people = TVPageSection.people(id: "people", title: nil, people: [person])
    XCTAssertEqual(people.itemID(at: 0).registration, .person)
  }

  func testUniquedItemsKeepsTheFirstOfADuplicatePerson() {
    let person = TVUIKitPerson(id: "actor:Валид Зуэйтер",
                               name: "Валид Зуэйтер",
                               nameComponents: TVUIKitPerson.nameComponents(from: "Валид Зуэйтер"),
                               caption: nil, photoURL: nil)
    let section = TVPageSection.strip(id: "credits", groups: [
      TVPageGroup(id: "people", title: nil, columns: 3,
                  items: [.person(person), .person(person)])
    ])
    XCTAssertEqual(section.items.count, 2)
    let unique = section.uniquedItems()
    XCTAssertEqual(unique.items.count, 1, "the snapshot cannot hold the same id twice")
    XCTAssertEqual(Set((0..<unique.items.count).map(unique.itemID(at:))).count, unique.items.count)
  }

  func testUniquedItemsKeepsTheFirstOfADuplicateCover() {
    let section = TVPageSection.posters(id: "library.watchlist", title: nil, flow: .grid,
                                        cards: [card(1), card(1), card(2)])
    let unique = section.uniquedItems()
    XCTAssertEqual(unique.items.compactMap(\.card?.id), [1, 2])
  }

  /// Poster lockups copy the id onto the inner view that takes focus. The wide card
  /// must too — otherwise XCUI sees an empty identifier on a focused person.
  @MainActor
  func testAPersonCardPutsItsAccessibilityIdOnTheCardThatTakesFocus() {
    let person = TVUIKitPerson(id: "director:Энтони Руссо",
                               name: "Энтони Руссо",
                               nameComponents: TVUIKitPerson.nameComponents(from: "Энтони Руссо"),
                               caption: "Режиссёр", photoURL: nil)
    let cell = TVPageWideCardCell(frame: CGRect(x: 0, y: 0, width: 500, height: 200))
    cell.configure(person: person)
    let id = "piratic.card.person.director:Энтони Руссо"
    XCTAssertEqual(cell.accessibilityIdentifier, id)
    let inner = cell.contentView.subviews.compactMap(\.accessibilityIdentifier)
    XCTAssertTrue(inner.contains(id), "the TVCardView that takes focus must carry the id: \(inner)")
  }

  /// Cast & Crew dequeues `TVUIKitPersonCell`, not the wide card. Without an id XCUI
  /// reports the label and an empty identifier («Энтони Руссо, Режиссёр»).
  @MainActor
  func testTheCreditsPersonCellHasAnAccessibilityId() {
    let person = TVUIKitPerson(id: "director:Энтони Руссо",
                               name: "Энтони Руссо",
                               nameComponents: TVUIKitPerson.nameComponents(from: "Энтони Руссо"),
                               caption: "Режиссёр", photoURL: nil)
    let cell = TVUIKitPersonCell(frame: CGRect(x: 0, y: 0, width: 200, height: 280))
    cell.configure(person: person)
    XCTAssertEqual(cell.accessibilityIdentifier, "piratic.card.person.director:Энтони Руссо")
  }

  @MainActor
  func testAFollowedCoverSaysHowManyEpisodesAreLeft() {
    let followed = MediaCard(id: 1, posterURL: "", title: "Дом Дракона",
                             unwatchedEpisodes: 5)
    XCTAssertEqual(TVPageLockupPosterCell.posterSubtitle(for: followed, caption: .always),
                   EpisodesLeftText(5)?.formatted())
  }

  /// A logo (or Play label) landing on the banner must not look like a new Home page.
  func testOnlyHeroContentChangedSkipsTheRowsBelow() {
    let labels = TVPageHero.Labels(play: "Play", details: "Info", bookmark: "Bookmarks", next: "Next")
    let first = TVPageHero(features: [TVPageFeature(card: card(1))], labels: labels)
    let next = TVPageHero(
      features: [TVPageFeature(card: card(1), logoURL: URL(string: "https://w.test/logo.png"))],
      labels: labels
    )
    let posters = TVPageSection.posters(id: "hot", title: "Hot", cards: [card(2)])
    let old = [TVPageSection.hero(id: "hero", first), posters]
    let updatedHero = [TVPageSection.hero(id: "hero", next), posters]
    XCTAssertTrue(TVPageSection.onlyHeroContentChanged(from: old, to: updatedHero))
    XCTAssertFalse(TVPageSection.onlyHeroContentChanged(from: old, to: old))
    let updatedRow = [
      TVPageSection.hero(id: "hero", next),
      TVPageSection.posters(id: "hot", title: "Hot", cards: [card(3)])
    ]
    XCTAssertFalse(TVPageSection.onlyHeroContentChanged(from: old, to: updatedRow))
  }

  /// «Повторить» under a feed that got no answer leaves with the rows it brings: focus goes to the first of
  /// them, past a row still in skeletons, and nowhere when nothing came.
  func testTheFirstRevealedSectionIsTheOneThatWasNotThere() {
    let old = TVPageSection.posters(id: "old", title: "Old", cards: [card(1)])
    let loading = TVPageSection.posters(id: "loading", title: "", cards: []).appendingPlaceholders(3)
    let new = TVPageSection.posters(id: "new", title: "New", cards: [card(2)])
    let newer = TVPageSection.posters(id: "newer", title: "Newer", cards: [card(3)])
    XCTAssertEqual([old, loading, new, newer].firstRevealed(since: ["old"]), 2)
    XCTAssertNil([old].firstRevealed(since: ["old"]))
  }
}
#endif
