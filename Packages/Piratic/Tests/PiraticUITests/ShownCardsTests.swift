import CoreGraphics
import Synchronization
import Testing
@testable import PiraticUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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

  @Test func tellsOfEachTitleOnce() {
    let shown = ShownCards(), told = Mutex<[Int]>([])
    shown.note(card(1))
    shown.observe { id in told.withLock { $0.append(id) } }
    shown.note(card(2))
    shown.note(card(2, year: 2026))
    #expect(told.withLock { $0 } == [1, 2])
    shown.observe(nil)
    shown.note(card(3))
    #expect(told.withLock { $0 } == [1, 2])
  }

  @Test func measuresAPicturesQuadrants() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 64, height: 96, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    // Core Graphics counts rows from the bottom: red is the upper left.
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 48, width: 32, height: 48))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: 32, y: 0, width: 32, height: 48))
    let image = try #require(context.makeImage())
    let colors = try #require(ArtworkColors(measuring: image))
    #expect(colors.topLeading.red > 0.9 && colors.topLeading.blue < 0.1)
    #expect(colors.bottomTrailing.blue > 0.9 && colors.bottomTrailing.red < 0.1)
    #expect(colors.topTrailing.luminance < 0.1 && colors.bottomLeading.luminance < 0.1)
  }

  @Test func aPictureIsKeptUnderTheTitlesOtherAddress() throws {
    let shown = try #require(URL(string: "https://example.com/img/logo/by/tmdb/movie/990001?w=500"))
    let next = try #require(URL(string: "https://example.com/img/logo/by/kinopub/990002?w=500"))
    #expect(Artwork.cachedImage(for: shown) == nil)
    Artwork.adopt(shown, as: next)
    #expect(Artwork.anyCachedImage(for: next) == nil)
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let bitmap = try #require(context.makeImage())
#if os(macOS)
    let picture = NSImage(cgImage: bitmap, size: CGSize(width: 8, height: 8))
#else
    let picture = UIImage(cgImage: bitmap)
#endif
    Artwork.remember(picture, for: shown)
    Artwork.adopt(shown, as: next)
    #expect(Artwork.anyCachedImage(for: next) === picture)
    Artwork.remove(urls: [shown, next])
  }
}
