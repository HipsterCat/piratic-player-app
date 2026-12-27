import CoreModels
import Foundation
import PiraticMedia

/// A stream as it comes. Torrents, archives, Usenet, YouTube and pages to open elsewhere have
/// no `url` and are left out, and so is a file our player can't open.
struct AddonStreamAnswer: Decodable {
  let streams: Lossy<Raw>?

  struct Raw: Decodable {
    let url: String?
    let name: String?
    let title: String?
    let description: String?
    let subtitles: Lossy<RawSubtitle>?
    let behaviorHints: Hints?
  }

  struct RawSubtitle: Decodable {
    let url: String
    let lang: String?
    let label: String?
  }

  struct Hints: Decodable {
    let bingeGroup: String?
    let filename: String?
    let videoSize: Int64?
    let headers: [String: String]

    private enum CodingKeys: String, CodingKey { case bingeGroup, filename, videoSize, proxyHeaders }
    private struct Proxy: Decodable { let request: [String: String]? }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      bingeGroup = try? container.decode(String.self, forKey: .bingeGroup)
      filename = try? container.decode(String.self, forKey: .filename)
      videoSize = try? container.decode(Int64.self, forKey: .videoSize)
      headers = (try? container.decode(Proxy.self, forKey: .proxyHeaders))?.request ?? [:]
    }
  }

  func playable(from address: AddonAddress, provider: ProviderID, target: PlayTarget) -> [PlaybackStream] {
    (streams?.values ?? []).enumerated().compactMap { place, raw in
      guard let url = raw.url.flatMap(URL.init(string:)), address.allows(url),
            !Self.isForeignFile(url.lastPathComponent),
            raw.behaviorHints?.filename.map(Self.isForeignFile) != true else { return nil }
      let details = raw.description ?? raw.title
      // The key is the place in the answer, not the address, which may hold the viewer's token.
      return PlaybackStream(
        provider: provider, key: String(place), target: target, url: url, headers: raw.behaviorHints?.headers ?? [:],
        quality: [raw.name, details, raw.behaviorHints?.filename].lazy.compactMap { $0 }
          .compactMap(Self.quality(in:)).first,
        subtitles: (raw.subtitles?.values ?? []).compactMap { Self.subtitle($0, from: address) },
        size: raw.behaviorHints?.videoSize, name: raw.name, details: details,
        group: raw.behaviorHints?.bingeGroup)
    }
  }

  /// A container AVPlayer does not open. An address without an extension is given a chance.
  static func isForeignFile(_ name: String) -> Bool {
    ["mkv", "avi", "webm", "wmv", "flv", "mpg", "mpeg", "vob", "ogv", "rmvb"]
      .contains(name.split(separator: ".").last?.lowercased() ?? "")
  }

  static func quality(in text: String) -> Offer.Quality? {
    let words = Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    func has(_ marks: String...) -> Bool { marks.contains(where: words.contains) }
    if has("2160p", "4k", "uhd") { return .uhd }
    if has("1080p", "1080i", "fhd") || text.lowercased().contains("full hd") { return .fullHD }
    if has("720p", "hd") { return .hd }
    if has("576p", "480p", "360p", "sd") { return .sd }
    return nil
  }

  private static func subtitle(_ raw: RawSubtitle, from address: AddonAddress) -> PlaybackRequest.Subtitle? {
    guard let url = URL(string: raw.url), address.allows(url) else { return nil }
    // A language that is no code is the viewer's text («English forced»).
    let code = raw.lang.map(LanguageCodes.canonical)
    let isCode = code.map { (2...3).contains($0.count) && $0.allSatisfy(\.isLetter) } == true
    return .init(url: url, language: isCode ? code : nil, label: raw.label ?? (isCode ? nil : raw.lang))
  }
}
