//
//  ReviewFeedTests.swift
//  PiraticTests
//
//  The ratings page opened before every site has answered: what comes later joins it by
//  itself, and never moves what a reader down the page is looking at (2026-12-25).
//

#if !os(tvOS)
import KinoPubBackend
import PiraticMetadata
import XCTest
@testable import Piratic

@MainActor
final class ReviewFeedTests: XCTestCase {

  func testLateReviewsAreDealtInAtTheTop() {
    let feed = ReviewFeed(payload: payload([review("a1", .trakt), review("a2", .trakt)]))
    feed.update(payload([review("a1", .trakt), review("a2", .trakt), review("b1", .must)]))
    XCTAssertEqual(feed.reviews.map(\.author), ["a1", "b1", "a2"])
  }

  func testLateReviewsGoToTheEndUnderAReader() {
    let feed = ReviewFeed(payload: payload([review("a1", .trakt), review("a2", .trakt)]))
    feed.reach.isReading = true
    feed.update(payload([review("b1", .must), review("a1", .trakt), review("a2", .trakt)]))
    XCTAssertEqual(feed.reviews.map(\.author), ["a1", "a2", "b1"])
  }

  func testALateScoreMakesTheCriticsAskable() {
    var metadata = TitleMetadata()
    metadata.linkedIMDb = "tt0000001"
    let feed = ReviewFeed(payload: payload(metadata))
    XCTAssertFalse(feed.asks.critics)
    metadata.externalRatings = [ExternalRating(kind: .metacritic, value: 70, votes: 10)]
    feed.update(payload(metadata))
    XCTAssertTrue(feed.asks.critics)
  }

  private func review(_ author: String, _ source: MetadataSourceID) -> Review {
    Review(author: author, title: "", body: "Text", sentiment: "NEUTRAL", source: source)
  }

  private func payload(_ reviews: [Review]) -> RatingsAndReviews {
    var metadata = TitleMetadata()
    metadata.reviews = reviews
    return payload(metadata)
  }

  private func payload(_ metadata: TitleMetadata) -> RatingsAndReviews {
    RatingsAndReviews(item: item, metadata: metadata, likeCount: 0, dislikeCount: 0)
  }

  private let item = MediaItem.mock()
}
#endif
