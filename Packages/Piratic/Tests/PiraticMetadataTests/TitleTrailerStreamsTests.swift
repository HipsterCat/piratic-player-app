import Foundation
import Testing
@testable import PiraticMetadata

/// One list for the rail and the menu: what opens, each clip once.
@Suite struct TitleTrailerStreamsTests {
  private func trailer(_ source: String, _ file: String, sound: Bool = true) -> HeroTrailerRef {
    HeroTrailerRef(source: source, url: URL(string: "https://example.com/\(source)/\(file)")!, hasSound: sound,
                   startSeconds: 0, expires: nil, language: "ru")
  }

  private func listed(_ trailers: [HeroTrailerRef], lengths: [String: Double],
                      besides: [TitleTrailerStreams.Clip] = [], keeping: URL? = nil) async -> [String] {
    await TitleTrailerStreams.listed(trailers, besides: besides, keeping: keeping) { url in
      lengths[String(url.path.dropFirst())]
    }.map { String($0.url.path.dropFirst()) }
  }

  @Test func aRepeatOnAnotherServiceIsLeftOut() async {
    // START's card adds 3 s to the clip Kinopoisk shows without one.
    let list = await listed([trailer("ivi", "a"), trailer("start", "a"), trailer("start", "promo"), trailer("kinopoisk", "a")],
                            lengths: ["ivi/a": 93, "start/a": 93.2, "start/promo": 31, "kinopoisk/a": 90])
    #expect(list == ["ivi/a", "start/promo"])
  }

  @Test func whatDoesNotOpenIsLeftOutUnlessChosen() async {
    let trailers = [trailer("ivi", "dead"), trailer("filmru", "b")]
    #expect(await listed(trailers, lengths: ["filmru/b": 120]) == ["filmru/b"])
    #expect(await listed(trailers, lengths: ["filmru/b": 120], keeping: trailers[0].url) == ["ivi/dead", "filmru/b"])
  }

  @Test func theSilentCutIsNotAskedFor() async {
    #expect(await listed([trailer("ivi", "cut", sound: false)], lengths: [:]) == ["ivi/cut"])
  }

  @Test func oneServiceRepeatsOnlyToTheFrame() async {
    #expect(await listed([trailer("start", "a"), trailer("start", "promo"), trailer("start", "b")],
                         lengths: ["start/a": 143.042, "start/promo": 143.042, "start/b": 143.5])
            == ["start/a", "start/b"])
  }

  @Test func theOnesTheRailHasAlreadyCount() async {
    let own = TitleTrailerStreams.Clip(source: "kinopub", seconds: 100)
    #expect(await listed([trailer("ivi", "a"), trailer("filmru", "b")], lengths: ["ivi/a": 103, "filmru/b": 140],
                         besides: [own]) == ["filmru/b"])
  }
}
