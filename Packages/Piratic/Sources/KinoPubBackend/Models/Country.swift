import Foundation
import PiraticMedia

public struct Country: Codable, Hashable, Sendable {
  public let id: Int
  /// The name to show: «Южная Корея» (`CountryName.display`).
  public let title: String
  /// kino.pub's own form, made for sorting A–Z by the noun: «Корея Южная».
  public let sortTitle: String

  public init(id: Int, title: String) {
    self.id = id
    self.sortTitle = title
    self.title = CountryName.display(title)
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(id: try c.decode(Int.self, forKey: .id), title: try c.decode(String.self, forKey: .title))
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(sortTitle, forKey: .title)
  }

  private enum CodingKeys: String, CodingKey {
    case id = "id"
    case title = "title"
  }
}
