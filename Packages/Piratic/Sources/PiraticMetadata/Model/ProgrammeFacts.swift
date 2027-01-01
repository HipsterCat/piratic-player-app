import Foundation

/// What Wikidata says of a TV programme (the worker's `GET /v1/programme`): who hosts it and
/// directs it, the channels it was on, its years on air. Кинопаб leaves the director empty on
/// nearly every show (Sasha 2027-01-01, «Музыкальный ринг»).
public struct ProgrammeFacts: Sendable, Hashable, Decodable {
  public let hosts: [String]
  public let directors: [String]
  public let networks: [String]
  /// The first and last year on air.
  public let from: Int?
  public let to: Int?

  public init(hosts: [String] = [], directors: [String] = [], networks: [String] = [], from: Int? = nil, to: Int? = nil) {
    self.hosts = hosts
    self.directors = directors
    self.networks = networks
    self.from = from
    self.to = to
  }

  /// «1984–2000», or the one year of a programme that lasted no longer. Nil while its end is
  /// not known: nothing says whether it still airs.
  public var years: String? {
    guard let from, let to, to >= from else { return nil }
    return from == to ? "\(from)" : "\(from)–\(to)"
  }

  public var isEmpty: Bool { hosts.isEmpty && directors.isEmpty && networks.isEmpty && years == nil }
}
