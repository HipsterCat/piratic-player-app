//
//  EpisodeSpoilersTests.swift
//  KinoPubCardsTests
//
//  Settings › Spoilers over kino.pub episodes; the rules themselves: PiraticUITests.
//

import XCTest
import KinoPubBackend
import PiraticMedia
@testable import KinoPubCards
@testable import PiraticUI

final class EpisodeSpoilersTests: XCTestCase {

  func testAnUntouchedEpisodeIsAheadAndAStartedOneIsNot() {
    XCTAssertTrue(EpisodeSpoilers.isAhead(Self.episode(watched: 0, time: 0)))
    XCTAssertFalse(EpisodeSpoilers.isAhead(Self.episode(watched: 0, time: 400)))
    XCTAssertFalse(EpisodeSpoilers.isAhead(Self.episode(watched: 1, time: 0)))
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
