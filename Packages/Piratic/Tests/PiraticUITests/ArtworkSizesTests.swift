import CoreGraphics
import Foundation
import Nuke
import Testing
@testable import PiraticUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One picture under several addresses. Every test has titles of its own: the picture cache and
/// the ids are the process's.
struct ArtworkSizesTests {
  private func url(_ path: String) throws -> URL { try #require(URL(string: "https://example.com\(path)")) }

  private func picture() throws -> PlatformImage {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 8, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    let bitmap = try #require(context.makeImage())
#if os(macOS)
    return NSImage(cgImage: bitmap, size: CGSize(width: 8, height: 12))
#else
    return UIImage(cgImage: bitmap)
#endif
  }

  @Test func aPosterStandsInForItsOtherSizeBothWays() throws {
    let small = try url("/img/poster/by/kinopub/991001?w=92")
    let large = try url("/img/poster/by/kinopub/991001?w=500&imdb=tt0121955")
    let other = try url("/img/poster/by/kinopub/991002?w=500")
    #expect(Artwork.standIn(for: large) == nil)
    let drawn = try picture()
    Artwork.remember(drawn, for: small)
    #expect(Artwork.standIn(for: large) === drawn)
    #expect(Artwork.standIn(for: other) == nil)
    Artwork.remove(urls: [small])
    #expect(Artwork.standIn(for: large) == nil)
    Artwork.remember(drawn, for: large)
    #expect(Artwork.standIn(for: small) === drawn)
    Artwork.remove(urls: [large])
  }

  @Test func anotherLanguageSeasonOrKindIsAnotherPicture() throws {
    let base = try ArtworkSizes.picture(of: url("/img/poster/by/kinopub/991003?w=92"))
    #expect(base != nil)
    for path in ["/img/poster/by/kinopub/991003?w=92&lang=en", "/img/poster/by/kinopub/991003?w=92&s=2",
                 "/img/poster/by/kinopub/991003?w=92&edit=w5", "/img/cover/by/kinopub/991003?w=92"] {
      #expect(try ArtworkSizes.picture(of: url(path)) != base)
    }
    // A logo is drawn whole or not at all; a spoiler's still never unblurred.
    #expect(try ArtworkSizes.picture(of: url("/img/logo/by/kinopub/991003?w=92")) == nil)
    #expect(try ArtworkSizes.picture(of: url("/img/thumbnail/by/kinopub/991003?w=92&s=1&e=1#piratic-spoiler")) == nil)
  }

  @Test func sourcesFilesAtOtherSizes() throws {
    #expect(try ArtworkSizes.picture(of: url("/t/p/w92/abc.jpg")) == ArtworkSizes.picture(of: url("/t/p/w780/abc.jpg")))
    #expect(try ArtworkSizes.picture(of: url("/t/p/w92/abc.jpg")) != ArtworkSizes.picture(of: url("/t/p/w92/abd.jpg")))
    #expect(try ArtworkSizes.picture(of: url("/poster/item/small/12.jpg"))
      == ArtworkSizes.picture(of: url("/poster/item/big/12.jpg")))
    #expect(try ArtworkSizes.picture(of: url("/poster/item/wide/12.jpg")) == nil)
  }

  @Test func aTitlesTwoIdsShareThePictureAndItsColours() throws {
    let tmdb = try url("/img/poster/by/tmdb/tv/991004?w=92")
    let kinopub = try url("/img/poster/by/kinopub/991005?w=500")
    let drawn = try picture()
    Artwork.remember(drawn, for: tmdb)
    Artwork.noteMetadataColors("3f280a,6b4713,1c425d,0f2a43", for: tmdb)
    #expect(Artwork.standIn(for: kinopub) == nil)
    #expect(Artwork.colors(for: kinopub) == nil)
    ArtworkSizes.noteSameTitle(tmdb: "tv/991004", kinopub: 991_005)
    #expect(Artwork.standIn(for: kinopub) === drawn)
    #expect(Artwork.colors(for: kinopub) != nil)
    Artwork.remove(urls: [tmdb, kinopub])
  }

  @Test(.timeLimit(.minutes(1))) func aWaitingViewHearsOfTheOtherSize() async throws {
    let small = try url("/img/poster/by/kinopub/991006?w=92")
    let large = try url("/img/poster/by/kinopub/991006?w=500")
    let drawn = try picture()
    let wait = Task { await ArtworkSizes.next(of: large) != nil }
    try await Task.sleep(for: .milliseconds(50))
    Artwork.remember(drawn, for: small)
    ArtworkSizes.arrived(small)
    #expect(await wait.value)
    Artwork.remove(urls: [small, large])

    let dropped = Task { await ArtworkSizes.next(of: large) != nil }
    try await Task.sleep(for: .milliseconds(50))
    dropped.cancel()
    #expect(await dropped.value == false)
  }
}
