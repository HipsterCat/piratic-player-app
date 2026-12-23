import Foundation

/// **The order offers are shown in** — one rule for «Где смотреть», the Play button and the
/// player's «other sources», so the three never disagree.
///
/// 1. Plays in our player first.
/// 2. Then the viewer's own order of providers (Settings), those not listed after.
/// 3. Then the best way in (subscription, free, ads, rent, buy, site, search).
/// 4. Then the best known picture.
///
/// The ranking only orders; it never picks a fallback by itself. When a source fails, the
/// player offers the others and the viewer chooses (Sasha, 2026-12-11: no automatic
/// provider switching on errors).
public struct OfferRanking: Sendable {
  /// The viewer's providers in their order; earlier is better.
  public var preferred: [ProviderID]
  /// The viewer's country: offers that don't hold there go last.
  public var country: String?

  public init(preferred: [ProviderID] = [], country: String? = nil) {
    self.preferred = preferred
    self.country = country
  }

  public func ranked(_ offers: [Offer]) -> [Offer] {
    let position = Dictionary(preferred.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    return offers.enumerated().sorted { a, b in
      let lhs = a.element, rhs = b.element
      let lhsHolds = lhs.holds(in: country), rhsHolds = rhs.holds(in: country)
      if lhsHolds != rhsHolds { return lhsHolds }
      if lhs.playsInApp != rhs.playsInApp { return lhs.playsInApp }
      let lp = position[lhs.provider] ?? Int.max, rp = position[rhs.provider] ?? Int.max
      if lp != rp { return lp < rp }
      let la = lhs.bestAccess?.rank ?? Int.max, ra = rhs.bestAccess?.rank ?? Int.max
      if la != ra { return la < ra }
      let lq = lhs.qualities.max(), rq = rhs.qualities.max()
      if lq != rq {
        guard let lq else { return false }
        guard let rq else { return true }
        return lq > rq
      }
      // Stable: what the providers said first stays first.
      return a.offset < b.offset
    }.map(\.element)
  }
}
