//
//  EpisodeInfoScoresLayoutTests.swift
//  PiraticTests
//
//  The episode Info sheet's scores line stays inside the sheet: with every source and its
//  count it ran in one line wider than an iPhone and pushed the whole sheet wider (Sasha,
//  2026-12-15: «при большом количестве оценок они не переносятся а расхуяривают ширину»).
//  Worst case first: seven sources with counts, the narrowest sheet an iPhone draws, the
//  largest text sizes.
//
//  `PIRATIC_SNAPSHOT_DIR=/some/dir` also writes each rendering there as a PNG to look at.
//

import PiraticMetadata
import SwiftUI
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class EpisodeInfoScoresLayoutTests: XCTestCase {

  /// The sheet's text column: iPhone 17e (390 pt) and a 402 pt iPhone less the sheet's
  /// 24 pt insets, then a 320 pt screen's for good measure, and an iPad sheet.
  private let widths: [CGFloat] = [272, 342, 354, 600]
  private let sizes: [DynamicTypeSize] = [.large, .xxxLarge, .accessibility1, .accessibility5]

  /// Every source an episode can carry, each with a five- or six-digit count.
  private var allScores: MediaScores {
    MediaScores(imdb: 8.7, imdbVotes: 123_456, tmdb: 8.4, tmdbVotes: 4_321, extras: [
      .init(source: .myShows, score: 9.2, votes: 12_345),
      .init(source: .soap4me, score: 8.9, votes: 3_456),
      .init(source: .tvmaze, score: 8.1),
      .init(source: .rottenTomatoesCertified, score: 9.6, votes: 25),
      .init(source: .metacriticUserFavorable, score: 8.3, votes: 1_234),
    ])
  }

  func testScoresWrapInsideTheSheet() throws {
    for width in widths {
      for size in sizes {
        let line = MediaScoresView(allScores, showsVotes: true, phoneLine: true,
                                   phoneLineAllCounts: true, wraps: true)
          .font(.subheadline)
        let rendered = try render(line, width: width, size: size, name: "scores")
        XCTAssertLessThanOrEqual(rendered.width, width + 0.5, "scores ran past \(width) pt at \(size)")
      }
    }
  }

  /// The whole Episode tab, to look at (`PIRATIC_SNAPSHOT_DIR`), and its scores never
  /// making it wider than the sheet.
  func testEpisodeTabKeepsTheSheetWidth() throws {
    var content = EpisodeInfoContent(
      episodeID: 1,
      name: "Очень длинное название серии, чтобы занять строку",
      numberLine: "4 сезон, 12 серия",
      originalName: "A Very Long Episode Name",
      fullDate: "16 ноября 2026, пн",
      fullRuntime: "58 мин",
      stills: [],
      synopsis: "Герои снова собираются вместе, чтобы разобраться с последствиями финала прошлого сезона.",
      synopsisSource: "TMDB",
      tmdbScore: 8.4,
      tmdbVotes: 4_321,
      playback: EpisodePlaybackBadges(),
      audioLines: [],
      subtitleNames: [],
      qualityLines: [])
    content.imdbScore = 8.7
    content.imdbVotes = 123_456
    content.storedSoapScore = 8.9
    content.storedSoapVotes = 3_456
    content.tvmazeScore = 8.1
    content.myShows = MyShowsEpisodeInfo(id: 1, rating: 4.6, votes: 12_345, distribution: [],
                                         commentsCount: 0, comments: [])
    for width in widths {
      for size in sizes {
        for isWatched in [false, true] {
          content.isWatched = isWatched
          let tab = EpisodeInfoPopupContent(content: content, onWhereToWatch: {}, onToggleWatched: {})
            .padding(.horizontal, 24)
          let rendered = try render(tab, width: width + 48, size: size, name: "episode-tab-\(isWatched)")
          XCTAssertLessThanOrEqual(rendered.width, width + 48 + 0.5, "the tab grew past \(width) pt at \(size)")
        }
      }
    }
  }

  /// The frames row starts with the card's picture (Sasha, 2027-01-01, «Dexter: Resurrection»
  /// 2x10): the worker kept TMDB's first still, TMDB had since put another one first.
  func testFramesStartWithTheCardsPicture() throws {
    let card = try XCTUnwrap(URL(string: "https://img.piratic.app/img/thumbnail/by/kinopub/113263?w=600&s=2&e=10"))
    let frames = try ["4UCIbRJ6cU35rnbCH2twkGUSNeF", "e08ZoQpSWCraTQlwYBKJo6sdwmj", "g51qpGOxIsYeZXC0zAfa8YKTx0r"].map {
      try XCTUnwrap(URL(string: "https://img.piratic.app/t/p/w780/\($0).jpg"))
    }
    func row(cardFile: String?, kinopubFile: String? = nil) -> [URL] {
      var content = EpisodeInfoContent(
        episodeID: 1, stills: [card], stillNames: [card.lastPathComponent], cardStillFile: cardFile,
        kinopubStillFile: kinopubFile, playback: EpisodePlaybackBadges(), audioLines: [], subtitleNames: [],
        qualityLines: [])
      content.addStills(frames)
      return content.stills
    }
    // The worker's own answer for this card, read live.
    XCTAssertEqual(row(cardFile: "1xvah9l"), [frames[1], frames[0], frames[2]])
    XCTAssertEqual(row(cardFile: "elsewhere"), [card] + frames, "a picture TMDB lacks stays first")
    XCTAssertEqual(row(cardFile: "kino", kinopubFile: "kino"), frames, "Кинопаб's frame joins at the end")
    XCTAssertEqual(row(cardFile: nil), frames)
  }

  /// Rendered at this width (as the sheet's scroll view proposes it), at its own height.
  private func render(_ view: some View, width: CGFloat, size: DynamicTypeSize,
                      name: String) throws -> CGSize {
    let content = view
      .environment(\.dynamicTypeSize, size)
      .environment(\.colorScheme, .dark)
      .foregroundStyle(Color.Piratic.text)
      .background(Color.black)
    let renderer = ImageRenderer(content: content)
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage, "nothing rendered at \(width) pt, \(size)")
    if let dir = ProcessInfo.processInfo.environment["PIRATIC_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(Int(width))-\(size).png")
      if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
    }
    return CGSize(width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
  }
}
