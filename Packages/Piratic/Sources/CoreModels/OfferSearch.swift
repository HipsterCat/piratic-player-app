import Foundation

/// **Asks every playback provider at once** and keeps what each one said, failures
/// included, so a surface can show «Ищу…», a found offer, «Не нашлось» or «Не ответил» per
/// provider instead of one spinner for all.
public struct OfferSearch: Sendable {
  public enum Answer: Sendable {
    case found([Offer])
    case failed(String)

    public var offers: [Offer] {
      if case .found(let offers) = self { return offers }
      return []
    }
  }

  public let providers: [any PlaybackProvider]
  public var ranking: OfferRanking

  public init(providers: [any PlaybackProvider], ranking: OfferRanking = OfferRanking()) {
    self.providers = providers
    self.ranking = ranking
  }

  /// Every provider's answer, as each arrives. The stream ends when all have answered.
  public func answers(for title: TitleQuery, target: PlayTarget = .title) -> AsyncStream<(ProviderID, Answer)> {
    let providers = providers
    return AsyncStream { continuation in
      let task = Task {
        await withTaskGroup(of: (ProviderID, Answer).self) { group in
          for provider in providers {
            group.addTask {
              do {
                return (provider.id, .found(try await provider.offers(for: title, target: target)))
              } catch {
                return (provider.id, .failed(String(describing: error)))
              }
            }
          }
          for await answer in group { continuation.yield(answer) }
        }
        continuation.finish()
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// All providers' offers, ranked, once all have answered.
  public func offers(for title: TitleQuery, target: PlayTarget = .title) async -> [Offer] {
    var byProvider: [ProviderID: [Offer]] = [:]
    for await (id, answer) in answers(for: title, target: target) { byProvider[id] = answer.offers }
    // In the providers' own order, not in the order they happened to answer: ties keep it.
    return ranking.ranked(providers.flatMap { byProvider[$0.id] ?? [] })
  }
}
