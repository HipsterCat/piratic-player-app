import Foundation
import KinoPubBackend
import OSLog
import PiraticLogging
import PiraticMetadata
import PiraticUI
import ProviderSoap4me

/// Copies app follows to the viewer's connected account and checks its available episodes.
@MainActor
enum Soap4meFollowCheck {
  private struct State: Codable {
    var login: String
    var matches: [Int: Int] = [:]
    var seen: [Int: Set<String>] = [:]
    var resolvedAt: Date?
    var resolvedIDs: Set<Int> = []
  }

  private static let stateKey = "notifications.soap4me.followState"
  private static var running = false
  private static var lastRun: Date?

  /// One episode can belong to both a local TMDB follow and a KinoPub follow.
  static func aliases(for itemID: Int) -> [Int] {
    guard let session = Soap4meAccount.shared.session, session.syncFollows == true else { return [itemID] }
    let matches = load(login: session.login).matches
    guard let sid = matches[itemID] else { return [itemID] }
    return matches.filter { $0.value == sid }.map(\.key)
  }

  private static func load(login: String) -> State {
    if let data = UserDefaults.standard.data(forKey: stateKey),
       let saved = try? JSONDecoder().decode(State.self, from: data), saved.login == login {
      return saved
    }
    return State(login: login)
  }

  private static func save(_ state: State) {
    if let data = try? JSONEncoder().encode(state) { UserDefaults.standard.set(data, forKey: stateKey) }
  }

  private static func cards() -> [MediaCard] {
    let images = AppContext.shared.metadataService.images
    let local = LocalFollowStore.shared.follows.map { follow in
      MediaCard(id: follow.itemID, posterURL: follow.posterRoute(images: images) ?? "",
                title: follow.title, isSeries: true, year: follow.year)
    }
    let kino = (AppContext.shared.accessTokenService.token() as AccessToken?) == nil
      ? [] : FollowedSeriesStore.shared.followed.map(\.card)
    return kino + local
  }

  static func consentStillApplies(token: String) -> Bool {
    let account = Soap4meAccount.shared
    return !Task.isCancelled && account.session?.token == token && account.session?.syncFollows == true
  }

  static func run(force: Bool = false) async {
    let account = Soap4meAccount.shared
    account.reload()
    guard !running, let session = account.session, session.syncFollows == true,
          let client = Soap4meAccount.client, client.session.token == session.token else { return }
    let now = Date()
    guard force || lastRun.map({ now.timeIntervalSince($0) >= LocalFollowCheck.interval }) != false else { return }
    let cards = cards()
    guard !cards.isEmpty else { return }
    running = true
    lastRun = now
    defer { running = false }

    do {
      var state = load(login: session.login)
      let ids = Set(cards.map(\.itemID))
      let ownSeries = try await client.followedSeries()
      var followed = Set(ownSeries.map(\.sid))
      try await resolve(cards, followed: ownSeries, with: client, state: &state, now: now)
      guard consentStillApplies(token: session.token) else { return }
      save(state)

      let bySID = Dictionary(grouping: cards.compactMap { card in
        state.matches[card.itemID].map { (sid: $0, card: card) }
      }, by: \.sid)
      for sid in bySID.keys.sorted() where !followed.contains(sid) {
        guard consentStillApplies(token: session.token) else { return }
        let active = Set(Self.cards().map(\.itemID))
        guard bySID[sid]?.contains(where: { active.contains($0.card.itemID) }) == true else { continue }
        do {
          try await client.follow(sid: sid)
          followed.insert(sid)
        } catch Soap4meAccountClient.Failure.signedOut {
          throw Soap4meAccountClient.Failure.signedOut
        } catch {
          Logger.app.info("soap4.me could not add followed series \(sid)")
        }
      }
#if !os(tvOS)
      guard !bySID.isEmpty, session.till.map({ $0 > now }) != false,
            NewEpisodesNotifier.isEnabled, await NotificationPermission.shared.allowsDelivery(),
            consentStillApplies(token: session.token) else { return }
      let feed = try await client.newFollowedEpisodes()
      guard consentStillApplies(token: session.token) else { return }
      let active = Set(Self.cards().map(\.itemID))
      for sid in bySID.keys.sorted() where followed.contains(sid) {
        guard consentStillApplies(token: session.token) else { return }
        guard let card = bySID[sid]?.first(where: { active.contains($0.card.itemID) })?.card else { continue }
        let rows = feed[sid] ?? []
        let keys = Set(rows.map { Soap4meSource.episodeKey(season: $0.season, episode: $0.episode) })
        if let previous = state.seen[sid] {
          let posted = await announce(rows, seen: previous, sid: sid, card: card, token: session.token)
          guard posted else { continue }
        }
        state.seen[sid, default: []].formUnion(keys)
      }
      state.seen = state.seen.filter { bySID[$0.key] != nil && followed.contains($0.key) }
#endif
      state.matches = state.matches.filter { ids.contains($0.key) }
      guard consentStillApplies(token: session.token) else { return }
      save(state)
    } catch Soap4meAccountClient.Failure.signedOut {
      account.expire(token: session.token)
    } catch {
      Logger.app.info("soap4.me subscription check could not finish")
    }
  }

  private static func resolve(_ cards: [MediaCard], followed: [Soap4meAccountClient.Series],
                              with client: Soap4meAccountClient, state: inout State, now: Date) async throws {
    let ids = Set(cards.map(\.itemID))
    let refreshAll = state.resolvedAt.map { now.timeIntervalSince($0) >= 86_400 } ?? true
    let due = refreshAll ? ids : ids.subtracting(state.resolvedIDs)
    guard !due.isEmpty, let titles = AppContext.shared.metadataService.catalogTitles else { return }
    let external = Dictionary(uniqueKeysWithValues: due.compactMap { id in
      ExternalTitle(itemID: id).map { (id, $0.tmdbKey) }
    })
    async let kinoResult = titles.byKinopub(due.filter { $0 > 0 }.sorted())
    async let externalResult = titles.byTMDB(Array(external.values))
    guard let kino = await kinoResult, let tmdb = await externalResult else { return }
    var metadata = kino
    for (id, key) in external { metadata[id] = tmdb[key] }
    var unmatched: [Int: [String: String]] = [:]
    for id in due.sorted() {
      guard let title = metadata[id] else { continue }
      if let value = title.ids["soap4me"].flatMap(Int.init), value > 0 {
        state.matches[id] = value
      } else if let sid = match(title.ids, in: followed) {
        state.matches[id] = sid
      } else {
        unmatched[id] = title.ids
      }
    }
    if !unmatched.isEmpty {
      let catalogue = try await client.seriesCatalogue()
      for (id, keys) in unmatched {
        state.matches[id] = match(keys, in: catalogue)
      }
    }
    if refreshAll {
      state.resolvedAt = now
      state.resolvedIDs = due
    } else {
      state.resolvedIDs.formUnion(due)
    }
  }

  /// Shared IDs only. When two sources disagree on the identity, do not write a follow.
  static func match(_ ids: [String: String], in series: [Soap4meAccountClient.Series]) -> Int? {
    let matches = series.filter { candidate in
      let shared = candidate.ids.filter { ids[$0.key] != nil }
      return !shared.isEmpty && shared.allSatisfy { ids[$0.key] == $0.value }
    }
    return matches.count == 1 ? matches.first?.sid : nil
  }

#if !os(tvOS)
  private static func announce(_ rows: [Soap4meAccountClient.AvailableEpisode], seen: Set<String>, sid: Int,
                               card: MediaCard, token: String) async -> Bool {
    let listed = rows.map { EpisodeSchedule(episodeNumber: $0.episode, seasonNumber: $0.season, name: $0.title) }
    let fresh = zip(rows, listed).filter { row, _ in
      !row.watched && !seen.contains(Soap4meSource.episodeKey(season: row.season, episode: row.episode))
    }.map(\.1).sorted { ($0.seasonNumber, $0.episodeNumber) < ($1.seasonNumber, $1.episodeNumber) }
    guard !fresh.isEmpty else { return true }
    var metadata = TitleMetadata()
    metadata.soap4meID = sid
    let previousSeason = seen.compactMap(Soap4meSource.numbers(ofKey:)).map(\.season).max() ?? 0
    return await NewEpisodesNotifier.shared.postAvailability(
      fresh, openingCard: card, metadata: metadata, listed: listed, afterSeason: previousSeason, soapToken: token
    )
  }
#endif
}
