import CoreGraphics
import ImageIO
import Nuke
import SwiftUI
import XCTest
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
@testable import PiraticUI

final class EpisodeSpoilersTests: XCTestCase {
  func testMarkRoundTripsAndIsIdempotent() {
    let plain = "https://api.piratic.app/img/thumbnail/by/kinopub/1?s=1&e=2&w=600"
    let marked = EpisodeSpoilers.blurred(plain)
    XCTAssertEqual(EpisodeSpoilers.blurred(marked), marked)
    let (url, blurred) = EpisodeSpoilers.unmarked(URL(string: marked)!)
    XCTAssertTrue(blurred)
    XCTAssertEqual(url.absoluteString, plain)
    XCTAssertFalse(EpisodeSpoilers.unmarked(URL(string: plain)!).blurred)
    XCTAssertEqual(EpisodeSpoilers.blurred(""), "")
    XCTAssertTrue(EpisodeSpoilers.isMarked(marked))
    XCTAssertFalse(EpisodeSpoilers.isMarked(plain))
  }

  func testMarkedStillDecodesBlurredFromTheSameFile() {
    let plain = URL(string: "https://image.tmdb.org/t/p/w780/a.jpg")!
    let request = Artwork.request(EpisodeSpoilers.blurred(plain), size: CGSize(width: 300, height: 169))
    XCTAssertEqual(request.url?.fragment, nil)
    XCTAssertTrue(request.processors.contains { $0 is ImageProcessors.GaussianBlur })
    let clear = Artwork.request(plain, size: CGSize(width: 300, height: 169))
    XCTAssertFalse(clear.processors.contains { $0 is ImageProcessors.GaussianBlur })
  }

  // MARK: - Ahead

  func testAnUntouchedEpisodeIsAheadAndAStartedOneIsNot() {
    XCTAssertTrue(EpisodeSpoilers.isAhead(Self.episode(watched: 0, time: 0)))
    XCTAssertTrue(EpisodeSpoilers.isAhead(progress: nil, isWatched: false))
    XCTAssertFalse(EpisodeSpoilers.isAhead(Self.episode(watched: 0, time: 400)))
    XCTAssertFalse(EpisodeSpoilers.isAhead(Self.episode(watched: 1, time: 0)))
    XCTAssertFalse(EpisodeSpoilers.isAhead(progress: 0.2, isWatched: false))
    XCTAssertFalse(EpisodeSpoilers.isAhead(progress: nil, isWatched: true))
  }

  // MARK: - Up Next copy

  func testUpNextKeepsTheEpisodeNameAndStillWhenSpoilersAreOff() {
    let copy = EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "The Witness",
      episodeStill: Self.still, seriesArtwork: Self.series,
      seasonCount: 5, seriesTitle: "The Show",
      hideTitle: false, hideStill: false, language: .en)
    XCTAssertEqual(copy.caption, "S2 E4: The Witness")
    XCTAssertEqual(copy.imageURL?.absoluteString, Self.still)
    XCTAssertTrue(copy.proposalTitle.contains("The Witness") || copy.proposalTitle.contains("S2 E4"))
    XCTAssertTrue(copy.proposalTitle.contains("The Show"))
    XCTAssertFalse(copy.hidesTitle)
    XCTAssertFalse(copy.hidesStill)
  }

  func testUpNextDropsTheEpisodeNameWhenTitlesAreHidden() {
    let en = EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "The Witness",
      episodeStill: Self.still, seriesArtwork: Self.series,
      seasonCount: 5, hideTitle: true, hideStill: false, language: .en)
    XCTAssertEqual(en.caption, "S2 E4")
    XCTAssertFalse(en.caption.contains("Witness"))
    XCTAssertEqual(en.imageURL?.absoluteString, Self.still)

    let ru = EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "Свидетель",
      episodeStill: Self.still, hideTitle: true, hideStill: false, language: .ru)
    XCTAssertEqual(ru.caption, "2 сезон, 4 серия")
    XCTAssertFalse(ru.caption.contains("Свидетель"))
    XCTAssertFalse(ru.proposalTitle.contains("Свидетель"))
  }

  func testUpNextOmitsTheEpisodeStillWhenPreviewsAreHidden() {
    let copy = EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "The Witness",
      episodeStill: Self.still, seriesArtwork: Self.series,
      hideTitle: false, hideStill: true, language: .en)
    XCTAssertEqual(copy.caption, "S2 E4: The Witness")
    XCTAssertEqual(copy.imageURL?.absoluteString, Self.series)
    XCTAssertNotEqual(copy.imageURL?.absoluteString, Self.still)
    XCTAssertTrue(copy.hidesStill)
  }

  func testUpNextDoesNotFallBackToTheEpisodeStillWhenHiding() {
    let copy = EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "The Witness",
      episodeStill: Self.still, seriesArtwork: Self.still,
      hideTitle: true, hideStill: true, language: .en)
    XCTAssertNil(copy.imageURL, "series artwork that is the episode frame must not stand in")
    XCTAssertEqual(copy.caption, "S2 E4")
  }

  func testUpNextHidesBothTitleAndStillTogether() {
    let copy = EpisodeSpoilers.upNext(
      season: 1, number: 1, name: "Pilot",
      episodeStill: Self.still, seriesArtwork: nil,
      seasonCount: 1, hideTitle: true, hideStill: true, language: .en)
    XCTAssertEqual(copy.caption, "Episode 1")
    XCTAssertNil(copy.imageURL)
    XCTAssertFalse(copy.proposalTitle.contains("Pilot"))
  }

  func testSettingsDriveUpNextForAnAheadEpisode() {
    let savedTitles = UserDefaults.standard.object(forKey: EpisodeSpoilers.hideTitlesKey)
    let savedBlur = UserDefaults.standard.object(forKey: EpisodeSpoilers.blurPreviewsKey)
    defer {
      restore(EpisodeSpoilers.hideTitlesKey, savedTitles)
      restore(EpisodeSpoilers.blurPreviewsKey, savedBlur)
    }
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.hideTitlesKey)
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.blurPreviewsKey)

    let ahead = Self.episode(title: "The Witness", season: 2, number: 4)
    XCTAssertTrue(EpisodeSpoilers.hidesTitle(of: ahead))
    XCTAssertTrue(EpisodeSpoilers.blursStill(of: ahead))
    XCTAssertNil(EpisodeSpoilers.shownTitle("The Witness", of: ahead))

    let copy = EpisodeSpoilers.upNext(
      episode: ahead, name: "The Witness", episodeStill: Self.still,
      seriesArtwork: Self.series, seasonCount: 5, seriesTitle: "The Show", language: .en)
    XCTAssertEqual(copy.caption, "S2 E4")
    XCTAssertEqual(copy.imageURL?.absoluteString, Self.series)
    XCTAssertFalse(copy.proposalTitle.contains("Witness"))

    let started = Self.episode(title: "The Witness", season: 2, number: 4, time: 400)
    XCTAssertFalse(EpisodeSpoilers.hidesTitle(of: started))
    XCTAssertFalse(EpisodeSpoilers.blursStill(of: started))
    let startedCopy = EpisodeSpoilers.upNext(
      episode: started, name: "The Witness", episodeStill: Self.still,
      seriesArtwork: Self.series, seasonCount: 5, language: .en)
    XCTAssertEqual(startedCopy.caption, "S2 E4: The Witness")
    XCTAssertEqual(startedCopy.imageURL?.absoluteString, Self.still)
  }

  func testPointerStillIsSuppressedForAnUnwatchedSeriesCard() {
    let saved = UserDefaults.standard.object(forKey: EpisodeSpoilers.blurPreviewsKey)
    defer { restore(EpisodeSpoilers.blurPreviewsKey, saved) }
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.blurPreviewsKey)

    let card = MediaCard(id: 10, posterURL: Self.series, title: "The Show",
                         landscapeImageURL: Self.series,
                         overlayLabel: "S2 E4: The Witness",
                         hoverStillURL: Self.still,
                         itemID: 10, video: 4, season: 2,
                         isSeries: true)
    XCTAssertTrue(EpisodeSpoilers.hidesPointerStill(of: card))
    let route = TitleImageRoute(baseURL: URL(string: "https://images.example"))
    XCTAssertNil(card.pointerArtwork(images: route, points: 320, scale: 2),
                 "hover / focus must not load the episode still")

    let inProgress = MediaCard(id: 10, posterURL: Self.series, title: "The Show",
                               progress: 0.3,
                               landscapeImageURL: Self.series,
                               hoverStillURL: Self.still,
                               itemID: 10, video: 3, season: 2,
                               isSeries: true)
    XCTAssertFalse(EpisodeSpoilers.hidesPointerStill(of: inProgress))
  }

  func testAMarkedHoverStillDoesNotSwapToASharpFrame() {
    let saved = UserDefaults.standard.object(forKey: EpisodeSpoilers.blurPreviewsKey)
    defer { restore(EpisodeSpoilers.blurPreviewsKey, saved) }
    UserDefaults.standard.set(false, forKey: EpisodeSpoilers.blurPreviewsKey)

    let marked = EpisodeSpoilers.blurred(Self.still)
    let card = MediaCard(id: 10, posterURL: Self.series, title: "The Show",
                         progress: 0.3,
                         landscapeImageURL: Self.series,
                         hoverStillURL: marked,
                         itemID: 10, video: 3, season: 2,
                         isSeries: true)
    let route = TitleImageRoute(baseURL: URL(string: "https://images.example"))
    XCTAssertEqual(card.pointerArtwork(images: route, points: 320, scale: 2)?.primary.absoluteString,
                   marked)
  }

  func testMarkedStillsBlursBothRungsForAnAheadEpisode() {
    let saved = UserDefaults.standard.object(forKey: EpisodeSpoilers.blurPreviewsKey)
    defer { restore(EpisodeSpoilers.blurPreviewsKey, saved) }
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.blurPreviewsKey)

    let unique = URL(string: "https://proxy.test/img/thumbnail/by/kinopub/1?s=1&e=1&w=600")!
    let kinopub = URL(string: "https://m.staticpop.net/thumb/1.jpg")!
    let marked = EpisodeSpoilers.markedStills(of: Self.episode(), unique: unique, kinopub: kinopub)
    XCTAssertEqual(marked.primary?.fragment, EpisodeSpoilers.fragment)
    XCTAssertEqual(marked.fallback?.fragment, EpisodeSpoilers.fragment)
    XCTAssertNotEqual(marked.primary, marked.fallback)

    let started = EpisodeSpoilers.markedStills(
      of: Self.episode(time: 400), unique: unique, kinopub: kinopub)
    XCTAssertNil(started.primary?.fragment)
    XCTAssertNil(started.fallback?.fragment)
  }

  func testMarkedStillsFallsBackToKinoPubWhenThereIsNoUniqueStill() {
    let kinopub = URL(string: "https://m.staticpop.net/thumb/1.jpg")!
    let marked = EpisodeSpoilers.markedStills(of: Self.episode(), unique: nil, kinopub: kinopub)
    XCTAssertEqual(marked.primary, kinopub)
    XCTAssertNil(marked.fallback)
  }

  func testMediaCardEpisodeDropsTheNameWhenTitlesAreHidden() {
    let saved = UserDefaults.standard.object(forKey: EpisodeSpoilers.hideTitlesKey)
    defer { restore(EpisodeSpoilers.hideTitlesKey, saved) }
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.hideTitlesKey)

    let card = MediaCard(episode: Self.episode(title: "The Witness", season: 2, number: 4),
                         title: "The Witness")
    XCTAssertFalse(card.title.contains("Witness"), card.title)
    XCTAssertTrue(card.title.contains("4") || card.title.localizedCaseInsensitiveContains("episode"),
                  card.title)
  }

  /// `PIRATIC_SNAPSHOT_DIR=/dir` writes the comparison PNG for the PR.
  @MainActor
  func testUpNextComparisonRender() throws {
    let view = UpNextSpoilerComparison(language: .en)
      .frame(width: 720)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage, "Up Next comparison did not render")
    XCTAssertGreaterThan(image.width, 100)
    XCTAssertGreaterThan(image.height, 100)
    if let dir = ProcessInfo.processInfo.environment["PIRATIC_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent("up-next-spoilers.png")
      if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
      }
    }
  }

  private static let still = "https://example.com/episode-still.jpg"
  private static let series = "https://example.com/series-wide.jpg"

  private static func episode(title: String = "The Witness", season: Int = 2, number: Int = 4,
                              watched: Int = 0, time: Int = 0) -> Episode {
    var episode = Episode(id: 40, title: title, thumbnail: still, duration: 2_400, tracks: 1,
                          number: number, ac3: 0, audios: [], watched: watched,
                          watching: EpisodeWatching(status: 0, time: time),
                          subtitles: [], files: [])
    episode.seasonNumber = season
    episode.seriesTitle = "The Show"
    return episode
  }

  private func restore(_ key: String, _ value: Any?) {
    if let value {
      UserDefaults.standard.set(value, forKey: key)
    } else {
      UserDefaults.standard.removeObject(forKey: key)
    }
  }
}

#if os(tvOS)
final class UpNextFocusingStillTests: XCTestCase {
  func testFocusDoesNotAttachAnEpisodeStillWhenSpoilersHidePreviews() {
    let saved = UserDefaults.standard.object(forKey: EpisodeSpoilers.blurPreviewsKey)
    defer {
      if let saved {
        UserDefaults.standard.set(saved, forKey: EpisodeSpoilers.blurPreviewsKey)
      } else {
        UserDefaults.standard.removeObject(forKey: EpisodeSpoilers.blurPreviewsKey)
      }
    }
    UserDefaults.standard.set(true, forKey: EpisodeSpoilers.blurPreviewsKey)

    let card = MediaCard(id: 10, posterURL: "https://example.com/series-wide.jpg",
                         title: "The Show",
                         landscapeImageURL: "https://example.com/series-wide.jpg",
                         overlayLabel: "S2 E4",
                         hoverStillURL: "https://example.com/episode-still.jpg",
                         itemID: 10, video: 4, season: 2,
                         isSeries: true)
    let item = TVUIKitMediaItem(card: card)
    let focused = item.focusingStill(of: card, images: TitleImageRoute(baseURL: URL(string: "https://images.example")))
    XCTAssertNil(focused.focusImageURL)
    XCTAssertNil(focused.focusFallbackImageURL)
    XCTAssertEqual(focused.imageURL, item.imageURL)
  }
}
#endif
