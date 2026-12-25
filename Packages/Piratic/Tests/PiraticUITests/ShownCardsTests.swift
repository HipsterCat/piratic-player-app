import Testing
@testable import PiraticUI

struct ShownCardsTests {
  private func card(_ id: Int, title: String = "Живая книга", year: Int? = nil,
                    scores: MediaScores? = nil) -> MediaCard {
    MediaCard(id: id, posterURL: "p", title: title, scores: scores, year: year)
  }

  @Test func keepsTheFullerCardOfATitle() {
    let shown = ShownCards()
    shown.note(card(7, year: 2026))
    shown.note(card(7))
    #expect(shown.card(for: 7)?.year == 2026)
    // Scores that came later are the page's too.
    shown.note(card(7, year: 2026, scores: MediaScores(imdb: 3.3, imdbVotes: 46)))
    #expect(shown.card(for: 7)?.imdbRating == 3.3)
  }

  @Test func leavesOutWhatIsNotATitle() {
    let shown = ShownCards()
    shown.note(card(-3))
    shown.note(card(8, title: "\u{00A0}"))
    shown.note(MediaCard(id: 9, posterURL: "p", title: "Подборка", opensCollection: true))
    // An episode's still is named after the episode.
    shown.note(MediaCard(id: 100, posterURL: "p", title: "Пилот", landscapeImageURL: "p", itemID: 10,
                         video: 1, season: 1, mediaID: 100, isSeries: true, primaryAction: .play))
    for id in [-3, 8, 9, 10, 100] { #expect(shown.card(for: id) == nil) }
    shown.note(card(-1_000_000_014))
    #expect(shown.card(for: -1_000_000_014) != nil)
  }

  @Test func dropsTheOldest() {
    let shown = ShownCards(capacity: 4)
    (1...5).forEach { shown.note(card($0)) }
    #expect(shown.card(for: 1) == nil)
    #expect(shown.card(for: 5) != nil)
  }
}
