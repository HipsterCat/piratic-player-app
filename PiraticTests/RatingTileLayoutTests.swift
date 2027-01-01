//
//  RatingTileLayoutTests.swift
//  PiraticTests
//
//  A rating tile's number is never cut: «85%» of TMDB stood as «85…» in «Рейтинги» on the
//  Mac (Sasha, 2026-12-25). Worst case: «100%» beside every mark, offered less room than it
//  needs.
//
//  `PIRATIC_SNAPSHOT_DIR=/some/dir` also writes each rendering there as a PNG to look at.
//

#if !os(tvOS)
import SwiftUI
import XCTest
@testable import Piratic
@testable import PiraticUI

@MainActor
final class RatingTileLayoutTests: XCTestCase {

  private let logos: [MediaScoreLogo.Source] = [
    .tmdb, .trakt, .kinopub, .aniList, .imdb, .kinopoisk, .simkl,
    .rottenTomatoesCertified, .rottenTomatoesFresh, .rottenTomatoesRotten,
    .rottenTomatoesAudienceVerified, .rottenTomatoesAudienceUpright, .rottenTomatoesAudienceSpilled,
  ]

  func testNumberKeepsItsWidthWhenOfferedLess() throws {
    for logo in logos {
      for text in ["85%", "100%"] {
        let score = RatingSources.Score(id: "\(logo)", logo: logo, value: 8.5, votes: 241,
                                        display: text, url: nil)
        let full = try render(score, width: nil, name: "full")
        for shortfall in [0.3, 1, 20] as [CGFloat] {
          let tight = try render(score, width: full.width - shortfall, name: "tight-\(shortfall)")
          XCTAssertEqual(tight.width, full.width, accuracy: 0.5,
                         "\(text) of \(logo) shrank when offered \(shortfall) pt less")
        }
      }
    }
  }

  /// A score out of five or four says so; one out of ten or a hundred stays bare.
  func testUnusualScaleFollowsTheNumber() throws {
    for (logo, text, widens) in [(.letterboxd, "2.8", true), (.myShows, "4.3", true), (.crunchyroll, "4.9", true),
                                 (.rogerEbert, "3.5", true), (.imdb, "6.2", false), (.yandex, "7.8", false)]
      as [(MediaScoreLogo.Source, String, Bool)] {
      func score(_ value: Double?) -> RatingSources.Score {
        .init(id: "\(logo)", logo: logo, value: value, votes: 244_681, display: value == nil ? "?" : text, url: nil)
      }
      XCTAssertEqual(logo.unusualScale != nil, widens, "\(logo)")
      let full = try render(score(5.6), width: nil, name: "scale")
      let tight = try render(score(5.6), width: full.width - 20, name: "scale-tight")
      XCTAssertEqual(tight.width, full.width, accuracy: 0.5, "\(logo)")
    }
  }

  /// The hero's line and a card's: «/5» makes the score wider, never taller, so nothing under
  /// the line moves (Sasha, 2027-01-01: «3.5/5?»).
  func testScaleInALineKeepsItsHeight() throws {
    for (name, detail) in [("hero", true), ("card", false)] {
      func line(_ source: MediaScoreLogo.Source, _ name: String) throws -> CGSize {
        let extra = MediaScores.Extra(source: source, score: 7, votes: 451)
        var scores = MediaScores(extras: [extra])
        // A card draws only the score of the service it stands on.
        if !detail { scores.service = extra }
        return try draw(MediaScoresView(scores, detailLine: detail).font(detail ? .title3 : .caption)
          .fixedSize(), name: name)
      }
      let five = try line(.letterboxd, "line-\(name)-five"), ten = try line(.must, "line-\(name)-ten")
      XCTAssertEqual(five.height, ten.height, accuracy: 0.5, name)
    }
    // The phone's line says the same scales.
    for (source, scale) in [(.letterboxd, "/5"), (.rogerEbert, "/4"), (.must, nil)] as [(MediaScoreLogo.Source, String?)] {
      XCTAssertEqual(MediaScores.phoneScale(.init(source: source, score: 7)), scale, "\(source)")
    }
    let all = MediaScores(imdb: 7.4, imdbVotes: 54, extras: [
      .init(source: .letterboxd, score: 7, votes: 451), .init(source: .rottenTomatoesFresh, score: 10, votes: 15),
      .init(source: .metacriticFavorable, score: 7.4, votes: 5), .init(source: .rogerEbert, score: 8.75)])
    _ = try draw(MediaScoresView(all, detailLine: true).font(.title3).fixedSize(), name: "line-hero-all")
    _ = try draw(MediaScoresView(all, phoneLine: true).font(.title3).fixedSize(), name: "line-phone-all")
  }

  private func draw(_ view: some View, name: String) throws -> CGSize {
    let renderer = ImageRenderer(content: view.padding(8).environment(\.colorScheme, .dark).background(Color.black))
    renderer.scale = 3
    let image = try XCTUnwrap(renderer.cgImage, name)
    if let dir = ProcessInfo.processInfo.environment["PIRATIC_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
      if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
    }
    return CGSize(width: CGFloat(image.width) / 3, height: CGFloat(image.height) / 3)
  }

  private func render(_ score: RatingSources.Score, width: CGFloat?, name: String) throws -> CGSize {
    let renderer = ImageRenderer(content: RatingTileHeader(score: score)
      .environment(\.colorScheme, .dark)
      .background(Color.black))
    renderer.proposedSize = ProposedViewSize(width: width, height: nil)
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage, "nothing rendered for \(score.id)")
    if let dir = ProcessInfo.processInfo.environment["PIRATIC_SNAPSHOT_DIR"] {
      let url = URL(fileURLWithPath: dir)
        .appendingPathComponent("tile-\(score.id)-\(score.display.dropLast())-\(name).png")
      if let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
      }
    }
    return CGSize(width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
  }
}
#endif
