import Foundation

public struct Subtitle: Codable, Hashable, Sendable {
  public let lang: String
  public let shift: Int
  public let embed: Bool
  public let url: String

  public init(lang: String, shift: Int, embed: Bool, url: String) {
    self.lang = lang
    self.shift = shift
    self.embed = embed
    self.url = url
  }

  private enum CodingKeys: String, CodingKey {
    case lang, shift, embed, url
  }

  /// kino.pub and third-party releases omit `url`, send `null`, or leave `lang` blank
  /// (embedded / forced tracks, Filmix-style labels). A missing field used to fail the
  /// whole subtitle array and blank the picker.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    lang = ((try? c.decodeIfPresent(String.self, forKey: .lang)) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    shift = (try? c.decodeIfPresent(Int.self, forKey: .shift)) ?? 0
    embed = (try? c.decodeIfPresent(Bool.self, forKey: .embed)) ?? false
    url = ((try? c.decodeIfPresent(String.self, forKey: .url)) ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
