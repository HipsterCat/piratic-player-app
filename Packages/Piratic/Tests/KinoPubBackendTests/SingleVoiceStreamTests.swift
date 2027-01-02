import XCTest
@testable import KinoPubBackend

final class SingleVoiceStreamTests: XCTestCase {

  private let link = URL(string: "https://x.cdn.example/hls/aWQ9%3D;1/7/f.mp4/master-v1a1.m3u8?loc=nl")!
  private let rus = AudioTrackInfo(lang: "rus", typeTitle: "Многоголосый", authorTitle: "NewStudio",
                                   channels: 2, codec: "aac", index: 1)
  private let eng = AudioTrackInfo(lang: "eng", typeTitle: "Оригинал", channels: 2, codec: "aac", index: 2)
  private let dolby = AudioTrackInfo(lang: "rus", typeTitle: "Многоголосый", authorTitle: "NewStudio",
                                     channels: 6, codec: "ac3", index: 3)

  private func playlist(_ codec: String = "mp4a.40.2") -> String {
    """
    #EXTM3U
    #EXT-X-STREAM-INF:PROGRAM-ID=1,BANDWIDTH=5600311,RESOLUTION=1920x1024,CODECS="avc1.640028,\(codec)"
    https://x.cdn.example/hls/s/f.mp4/index-v1-a1.m3u8?loc=nl

    """
  }

  func testTheNumberInTheLinkIsTheDub() {
    XCTAssertEqual(SingleVoiceStream.link(link, audio: 12).absoluteString,
                   "https://x.cdn.example/hls/aWQ9%3D;1/7/f.mp4/master-v1a12.m3u8?loc=nl")
    XCTAssertEqual(SingleVoiceStream.link(link, audio: nil), link)
    XCTAssertEqual(SingleVoiceStream.link(link, audio: 0), link)
    for other in ["https://api.example/manifest/hls4/1.m3u8?loc=nl", "https://cdn.example/f.mp4"] {
      let url = URL(string: other)!
      XCTAssertEqual(SingleVoiceStream.link(url, audio: 2), url)
    }
  }

  func testEveryDubIsListedAsTheMainLinkListsIt() throws {
    let master = try XCTUnwrap(SingleVoiceStream.master(playlist("ac-3"), listing: [rus, eng, dolby]))
    XCTAssertTrue(master.contains(#"NAME="01. Многоголосый. NewStudio (RUS)",LANGUAGE="rus",DEFAULT=YES,URI="https://x.cdn.example/hls/s/f.mp4/index-a1.m3u8?loc=nl""#))
    XCTAssertTrue(master.contains(#"NAME="02. Оригинал (ENG)",LANGUAGE="eng",DEFAULT=NO"#))
    XCTAssertTrue(master.contains(#"NAME="03. Многоголосый. NewStudio (RUS) AC3""#))
    XCTAssertTrue(master.contains(#"CODECS="avc1.640028,mp4a.40.2",AUDIO="audio1""#))
    XCTAssertTrue(master.contains("\nhttps://x.cdn.example/hls/s/f.mp4/index-v1.m3u8?loc=nl"))
    XCTAssertFalse(master.contains("index-v1-a"))
  }

  func testAnythingElseIsLeftAlone() {
    XCTAssertNil(SingleVoiceStream.master(playlist(), listing: [rus]))
    XCTAssertNil(SingleVoiceStream.master(playlist(), listing: [rus, AudioTrackInfo(lang: "eng", index: 1)]))
    XCTAssertNil(SingleVoiceStream.master(playlist(), listing: [rus, AudioTrackInfo(lang: "eng")]))
    XCTAssertNil(SingleVoiceStream.master("#EXTM3U\n#EXTINF:6,\nseg-1-v1-a1.ts", listing: [rus, eng]))
    XCTAssertNil(SingleVoiceStream.master(playlist().replacingOccurrences(of: "index-v1-a1", with: "other"),
                                          listing: [rus, eng]))
  }

  func testANumberPastTheLastDubIsSilent() {
    XCTAssertTrue(SingleVoiceStream.hasSound(playlist()))
    XCTAssertTrue(SingleVoiceStream.hasSound(playlist("ac-3")))
    XCTAssertFalse(SingleVoiceStream.hasSound(playlist().replacingOccurrences(of: ",mp4a.40.2", with: "")))
  }

  // MARK: - AC-3

  private func opens(_ choice: AudioTrackInfo, _ output: DolbyTwin.Output, avoids: Bool = false,
                     menu: [AudioTrackInfo]? = nil) -> Int {
    DolbyTwin.track(for: choice, in: menu ?? [rus, eng, dolby], output: output, avoidsDolby: avoids).index
  }

  func testDolbyOnlyWhereTheOutputHasTheChannels() {
    XCTAssertEqual(opens(rus, .surround), 3)
    XCTAssertEqual(opens(rus, .stereo), 1)
    XCTAssertEqual(opens(rus, .unknown), 1)
    XCTAssertEqual(opens(dolby, .stereo), 1)
    XCTAssertEqual(opens(dolby, .unknown), 3)
    XCTAssertEqual(opens(rus, .surround, avoids: true), 1)
    XCTAssertEqual(opens(dolby, .surround, avoids: true), 1)
  }

  func testTheDubItselfNeverChanges() {
    XCTAssertEqual(opens(eng, .surround), 2)
    XCTAssertEqual(opens(dolby, .stereo, menu: [eng, dolby]), 3)
    let other = AudioTrackInfo(lang: "rus", typeTitle: "Многоголосый", authorTitle: "LostFilm",
                               channels: 6, codec: "ac3", index: 4)
    XCTAssertEqual(opens(rus, .surround, menu: [rus, eng, other]), 1)
    let stereoDolby = AudioTrackInfo(lang: "rus", typeTitle: "Многоголосый", authorTitle: "NewStudio",
                                     channels: 2, codec: "ac3", index: 5)
    XCTAssertEqual(opens(rus, .surround, menu: [rus, stereoDolby]), 1)
  }

  func testOnlyAMoveBetweenTheTwoCopiesIsAVerdict() {
    XCTAssertEqual(DolbyTwin.avoidsDolby(after: dolby, picked: rus), true)
    XCTAssertEqual(DolbyTwin.avoidsDolby(after: rus, picked: dolby), false)
    XCTAssertNil(DolbyTwin.avoidsDolby(after: dolby, picked: eng))
    XCTAssertNil(DolbyTwin.avoidsDolby(after: rus, picked: rus))
  }
}
