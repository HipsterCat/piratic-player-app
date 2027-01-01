//
//  PersonFilmography.swift
//  Piratic
//
//  Merge Kinopub person listings with TMDB combined_credits into **one chronological
//  grid** — titles missing from the catalog sit in the same timeline, unmarked (no
//  second rail): other sources play them too (Sasha, 2026-12-23). Keyed by TMDB id for a
//  later ID join.
//
//  Matching uses the **loaded Kinopub window only** — never prefetch every page.
//  On year sort, a TMDB credit is eligible as TMDB-only only when its year sits
//  inside the years already loaded (same timeline). Credits that may still appear
//  on later pages stay out until that window covers them or the listing is complete.
//

import Foundation
import SwiftUI
import KinoPubBackend
import KinoPubCards
import PiraticMedia
import PiraticMetadata
import PiraticUI

enum PersonFilmography {
  /// How far the Kinopub listing has been read — shared timeline with TMDB credits.
  struct MatchWindow: Equatable, Sendable {
    /// Years present on already-loaded Kinopub pages (year sort). Nil when empty or
    /// the active sort is not year-based.
    var coveredYears: ClosedRange<Int>?
    /// True when no further Kinopub pages will arrive (`!hasMore && !loading`).
    var kinopubListingComplete: Bool

    /// Year-sorted person filmography: the loaded pages cover `min…max` year seen.
    static func yearSorted(items: [MediaItem],
                           complete: Bool,
                           descending: Bool = true) -> MatchWindow {
      let years = items.map(\.year).filter { $0 > 0 }
      guard let lo = years.min(), let hi = years.max() else {
        return MatchWindow(coveredYears: nil, kinopubListingComplete: complete)
      }
      // Descending loads newest→oldest; ascending oldest→newest. Either way the
      // closed range of loaded years is the safe match window.
      _ = descending
      return MatchWindow(coveredYears: lo...hi, kinopubListingComplete: complete)
    }

    /// Non-year sorts have no safe partial window without prefetch — wait for complete.
    static func completeOnly(_ complete: Bool) -> MatchWindow {
      MatchWindow(coveredYears: nil, kinopubListingComplete: complete)
    }

    /// Whether this TMDB credit may be shown as TMDB-only against the loaded set.
    func allowsExternal(year: Int?) -> Bool {
      if kinopubListingComplete { return true }
      guard let year, year > 0, let coveredYears else { return false }
      return coveredYears.contains(year)
    }
  }

  /// TMDB credits that do not already appear in the **loaded** Kinopub listing —
  /// matched by localized / original / full title; only credits inside `window`.
  ///
  /// `catalog` is the worker's answer by TMDB id (`/v1/title`): a credit it places on
  /// kino.pub is never a TMDB-only card. Already in the loaded listing → dropped; not loaded
  /// (a later page, or a spelling `cast=` missed) → a real card that opens its page, shown
  /// at once, outside the window, since it is known to be there.
  ///
  /// `kinopubConnected` false (nobody signed in to kino.pub): a title the worker places on
  /// kino.pub still opens its page from TMDB — a kino.pub page without a session was a full-screen
  /// «Сессия истекла · HTTP 401» (Sasha, 2026-12-16). Its card keeps kino.pub's name,
  /// poster and IMDb / Kinopoisk numbers.
  static func externalCards(credits: [PersonCredit],
                            kinopubItems: [MediaItem],
                            role: MediaPerson.Role,
                            window: MatchWindow,
                            catalog: [String: CatalogTitle] = [:],
                            catalogChecked: Bool = false,
                            kinopubConnected: Bool = true,
                            images: TitleImageRoute = TitleImageRoute(baseURL: nil)) -> [MediaCard] {
    var listed = Set(kinopubItems.map(\.id))
    var drawnExternal = Set<Int>()
    let known = Set(kinopubItems.flatMap { item -> [String] in
      [item.title, item.localizedTitle, item.originalTitle]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .map(normalize)
    }.filter { !$0.isEmpty })

    // Every part, crew too: the page's department filter narrows them (Sasha, 2026-11-30).
    _ = role
    var out: [MediaCard] = []
    for credit in credits {
      if !kinopubConnected, let hit = catalog[tmdbKey(credit)], let first = hit.kinopubIDs.first {
        let externalID = external(credit).itemID
        guard drawnExternal.insert(externalID).inserted else { continue }
        let card = linkedCard(credit, hit: hit, kinopubID: first, images: images, cardID: externalID)
        out.append(annotated(card, credit))
        continue
      }
      if let hit = catalog[tmdbKey(credit)], let first = hit.kinopubIDs.first {
        // Any of its kino.pub versions already listed (or added by an earlier credit).
        if hit.kinopubIDs.contains(where: listed.contains) { continue }
        listed.insert(first)
        out.append(annotated(linkedCard(credit, hit: hit, kinopubID: first, images: images), credit))
        continue
      }
      let titles = [credit.title, credit.originalTitle].compactMap { $0 }.map(normalize)
      if titles.contains(where: { known.contains($0) }) { continue }
      // Still may land on a later Kinopub page — stay out of the TMDB-only set. Once the
      // worker has answered for every credit it is known now, not page by page: cards
      // then no longer drop in between the ones on screen as pages load, which shoved the
      // grid about (Sasha, 2026-11-30).
      guard catalogChecked || window.allowsExternal(year: credit.year) else { continue }
      // Its id names the TMDB title, so Select opens that title's page (`ExternalTitle`).
      // Two credits on one title (actor and producer) are one card.
      let externalID = external(credit).itemID
      guard drawnExternal.insert(externalID).inserted else { continue }
      // The worker's, like every other card of the title (`MediaCard.coverURL` puts it in the
      // cover language): TMDB's own file was English here and
      // Russian in the bookmarks («Рассвет Воут», Sasha 2026-12-26).
      let poster = images.url(.poster, tmdb: tmdbKey(credit), width: posterPixelWidth)?.absoluteString
        ?? credit.posterURL?.absoluteString
        ?? ""
      let countries = credit.countries.map { CountryName.name(forCode: $0) }
      let card = MediaCard(
        id: externalID,
        posterURL: poster,
        title: credit.title,
        // With its turnout: without it every TMDB score read as a handful of voters, grey.
        scores: MediaScores(tmdb: credit.voteAverage, tmdbVotes: credit.voteCount),
        isSeries: credit.mediaType == "tv",
        year: credit.year,
        genres: GenreVocabulary.genres(tmdbIDs: credit.tmdbGenreIDs),
        country: countries.first,
        primaryAction: .openDetail,
        originalTitle: credit.originalTitle
      )
      out.append(annotated(card, credit))
    }
    return out
  }

  static func external(_ credit: PersonCredit) -> ExternalTitle {
    ExternalTitle(tmdbID: credit.tmdbId, isSeries: credit.mediaType == "tv")
  }

  /// The page a TMDB-only card opens: its credit as a title kino.pub does not have.
  /// The page opens knowing whether the title is out, and its day (`ExternalTitle.noteRelease`):
  /// no «Где смотреть» swapped for «Открыть на TMDB» once TMDB answers (Sasha, 2026-12-05).
  @MainActor
  static func externalItem(for card: MediaCard, credits: [PersonCredit]) -> MediaItem? {
    guard let title = ExternalTitle(itemID: card.id),
          let credit = credits.first(where: { external($0) == title }) else { return nil }
    ExternalTitle.noteRelease(itemID: title.itemID, day: credit.releaseDate)
    return title.item(title: credit.title, originalTitle: credit.originalTitle, year: credit.year,
                      posterURL: card.posterURL.isEmpty ? credit.posterURL?.absoluteString : card.posterURL)
  }

  /// The worker's key for a credit: `movie/603`, `tv/1399`.
  static func tmdbKey(_ credit: PersonCredit) -> String {
    "\(credit.mediaType)/\(credit.tmdbId)"
  }

  /// Every credit's key, for one `/v1/title` round.
  static func tmdbKeys(_ credits: [PersonCredit]) -> [String] {
    var seen = Set<String>()
    return credits.map(tmdbKey).filter { seen.insert($0).inserted }
  }

  /// A credit the worker places on kino.pub, drawn like a listed card: kino.pub's name,
  /// the poster route by kino.pub id, IMDb / Kinopoisk from the worker, TMDB from the credit.
  /// `cardID`: the id the card opens by, when not the kino.pub card (`externalCards`).
  static func linkedCard(_ credit: PersonCredit, hit: CatalogTitle, kinopubID: Int,
                         images: TitleImageRoute, cardID: Int? = nil) -> MediaCard {
    let poster = images.url(.poster, kinopubID: kinopubID, imdb: nil, width: posterPixelWidth)?
      .absoluteString
      ?? credit.posterURL?.absoluteString ?? ""
    let name = hit.title?.ru?.nilIfBlank ?? credit.title
    let genres = hit.genres.compactMap { GenreVocabulary.genre(id: $0) }
    return MediaCard(
      id: cardID ?? kinopubID,
      posterURL: poster,
      title: name,
      scores: MediaScores(
        imdb: hit.ratings["imdb"]?.value, imdbVotes: hit.ratings["imdb"]?.votes,
        kinopoisk: hit.ratings["kinopoisk"]?.value, kinopoiskVotes: hit.ratings["kinopoisk"]?.votes,
        tmdb: credit.voteAverage, tmdbVotes: credit.voteCount
      ),
      isSeries: hit.kind.map { $0 == "show" } ?? (credit.mediaType == "tv"),
      year: hit.year ?? credit.year,
      genres: genres.isEmpty ? GenreVocabulary.genres(tmdbIDs: credit.tmdbGenreIDs) : genres,
      country: credit.countries.first.map { CountryName.name(forCode: $0) },
      primaryAction: .openDetail,
      originalTitle: hit.title?.original?.nilIfBlank ?? credit.originalTitle
    )
  }

  /// Which of the page's source filter a card passes.
  enum Source: String, CaseIterable, Identifiable, Sendable {
    case all, onKinopub, elsewhere
    var id: String { rawValue }
    var titleKey: String {
      switch self {
      case .all: return "Person_Source_All"
      case .onKinopub: return "Person_Source_Kinopub"
      case .elsewhere: return "Person_Source_Elsewhere"
      }
    }
    func admits(_ card: MediaCard) -> Bool {
      switch self {
      case .all: return true
      case .onKinopub: return card.id > 0
      case .elsewhere: return card.id <= 0
      }
    }
  }

  /// Films or series.
  enum Kind: String, CaseIterable, Identifiable, Sendable {
    case movies, series
    var id: String { rawValue }
    var titleKey: String { self == .movies ? "Movies" : "Series" }
    func admits(_ card: MediaCard) -> Bool { card.isSeries == (self == .series) }
  }

  /// The part the person had, or what they are known for.
  enum Department: Hashable, Sendable {
    /// The titles people know them by (`featured(cards:…)`), Sasha 2026-12-26: «чтобы быстро
    /// увидеть кто это и вспомнить». All of them where the page found none.
    case featured
    case all
    case role(PersonCreditRole)

    var id: String {
      switch self {
      case .featured: "featured"
      case .all: "all"
      case .role(let role): role.rawValue
      }
    }

    init(id: String) {
      switch id {
      case "featured": self = .featured
      default: self = PersonCreditRole(rawValue: id).map(Department.role) ?? .all
      }
    }
  }

  /// What the pull-downs over the filmography narrow it to. The number beside each choice is
  /// what the grid shows once it is picked, the other choices staying as they are.
  struct Narrowing: Equatable {
    var source: Source = .all
    var department: Department = .all
    var kind: Kind?

    func cards(_ cards: [MediaCard], roles: [Int: Set<PersonCreditRole>],
               featured: Set<Int> = [], hidden: Set<Int> = []) -> [MediaCard] {
      cards.filter { card in
        guard source.admits(card), kind?.admits(card) ?? true, !hidden.contains(card.id) else { return false }
        switch department {
        case .featured: return featured.contains(card.id)
        case .all: return true
        case .role(let role): return roles[card.id]?.contains(role) == true
        }
      }
    }

    func with<Value>(_ part: WritableKeyPath<Narrowing, Value>, _ value: Value) -> Narrowing {
      var copy = self
      copy[keyPath: part] = value
      return copy
    }
  }

  /// The filmography with what is still to come taken out of it, for the folded «Скоро» over
  /// it (Sasha, 2026-12-25): on a newest-first list the undated announcements stood before
  /// every title that can be watched.
  ///
  /// To come: TMDB gives a later day, or no day and nobody has voted (an old obscure title
  /// can lack a day too). Never a title Кинопаб has. Dated ones go first, soonest first, then
  /// the undated in TMDB's order, by popularity. With nothing out yet all of it stays in place.
  static func splitComing(_ cards: [MediaCard],
                          credits: [PersonCredit],
                          catalog: [String: CatalogTitle] = [:],
                          now: Date = Date()) -> (out: [MediaCard], coming: [MediaCard]) {
    var ahead: [Int: (rank: Int, day: Date?)] = [:]
    for (rank, credit) in credits.enumerated() {
      guard catalog[tmdbKey(credit)]?.kinopubIDs.isEmpty ?? true else { continue }
      if let day = credit.releaseDate {
        guard day > now else { continue }
      } else if (credit.voteCount ?? 0) > 0 {
        continue
      }
      ahead[external(credit).itemID] = (rank, credit.releaseDate)
    }
    let out = cards.filter { ahead[$0.id] == nil }
    guard !out.isEmpty else { return (cards, []) }
    let coming = cards.compactMap { card -> (card: MediaCard, rank: Int)? in
      guard let entry = ahead[card.id] else { return nil }
      var card = card
      card.releaseDate = entry.day
      return (card, entry.rank)
    }.sorted { a, b in
      let dayA = a.card.releaseDate ?? .distantFuture
      let dayB = b.card.releaseDate ?? .distantFuture
      return dayA != dayB ? dayA < dayB : a.rank < b.rank
    }
    return (out, coming.map(\.card))
  }

  /// The titles a person is known for, at most `featuredLimit` and never more than half of
  /// what they did; none where a handful is all there is.
  ///
  /// TMDB's own list of three is too short to remember a face by. How many voted says how many
  /// have seen it, and their place in it says whether they were noticed there: a billed part in a
  /// film, the episodes of a series. Work outside their trade counts for less, talk shows and
  /// evenings where they are themselves not at all.
  static func featured(cards: [MediaCard],
                       credits: [PersonCredit],
                       byKinopubID: [Int: PersonCredit],
                       knownFor: String?,
                       now: Date = Date()) -> Set<Int> {
    let limit = min(featuredLimit, cards.count / 2)
    guard limit >= 4 else { return [] }
    var byExternalID: [Int: PersonCredit] = [:]
    for credit in credits { byExternalID[external(credit).itemID] = credit }
    let trade = knownFor.flatMap(PersonRoleLine.role(department:))
    let ranked = cards.compactMap { card -> (id: Int, score: Double)? in
      guard let credit = card.id > 0 ? byKinopubID[card.id] : byExternalID[card.id],
            credit.releaseDate.map({ $0 <= now }) ?? true else { return nil }
      let score = renown(credit, trade: trade)
      return score > 0 ? (card.id, score) : nil
    }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.id > $1.id }
    guard ranked.count >= 4 else { return [] }
    return Set(ranked.prefix(limit).map(\.id))
  }

  static let featuredLimit = 20

  /// How well known someone is by each title they acted in, by its key (`KnownRole.known`).
  static func actingRenown(_ credits: [PersonCredit], now: Date = Date()) -> [String: Double] {
    credits.reduce(into: [:]) { out, credit in
      guard credit.roles.contains(.acting), credit.releaseDate.map({ $0 <= now }) ?? true else { return }
      out[tmdbKey(credit)] = renown(credit, trade: .acting)
    }
  }

  private static func renown(_ credit: PersonCredit, trade: PersonCreditRole?) -> Double {
    let roles = credit.roles.subtracting([.asSelf])
    // 10763 news, 10767 talk shows.
    guard let votes = credit.voteCount, votes > 0, !roles.isEmpty,
          credit.tmdbGenreIDs.allSatisfy({ $0 != 10763 && $0 != 10767 }) else { return 0 }
    var score = Double(votes)
    if let trade, !roles.contains(trade) { score *= 0.2 }
    // Another trade in the title stands on its own, whatever the part.
    guard roles == [.acting] else { return score }
    if credit.mediaType == "tv" {
      switch credit.episodeCount ?? 0 {
      case 8...: break
      case 3...: score *= 0.5
      default: score *= 0.1
      }
    } else {
      switch credit.billing ?? 5 {
      case ...3: break
      case ...9: score *= 0.4
      default: score *= 0.1
      }
    }
    return score
  }

  /// Each card's parts in its title: TMDB's for those it names, the listing's own credit
  /// (cast / director) for a kino.pub title TMDB does not tie to this person.
  static func rolesByCardID(cards: [MediaCard],
                            credits: [PersonCredit],
                            byKinopubID: [Int: PersonCredit],
                            fallback: PersonCreditRole) -> [Int: Set<PersonCreditRole>] {
    var byExternalID: [Int: PersonCredit] = [:]
    for credit in credits { byExternalID[external(credit).itemID] = credit }
    var out: [Int: Set<PersonCreditRole>] = [:]
    for card in cards {
      let credit = card.id > 0 ? byKinopubID[card.id] : byExternalID[card.id]
      let roles = credit?.roles ?? []
      out[card.id] = roles.isEmpty ? (credit == nil ? [fallback] : []) : roles
    }
    return out
  }

  /// The person's TMDB credit for each kino.pub id the worker matched; a `listed` title it did
  /// not (or has not yet) goes by its name, kind and year.
  static func creditsByKinopubID(credits: [PersonCredit],
                                 catalog: [String: CatalogTitle],
                                 listed: [MediaItem] = []) -> [Int: PersonCredit] {
    var out: [Int: PersonCredit] = [:]
    for credit in credits {
      guard let hit = catalog[tmdbKey(credit)] else { continue }
      for id in hit.kinopubIDs where out[id] == nil { out[id] = credit }
    }
    let unmatched = listed.filter { out[$0.id] == nil }
    guard !unmatched.isEmpty else { return out }
    var byName: [String: [PersonCredit]] = [:]
    for credit in credits {
      for name in Set([credit.title, credit.originalTitle].compactMap { $0 }.map(normalize)) where !name.isEmpty {
        byName[name, default: []].append(credit)
      }
    }
    for item in unmatched {
      let names = [item.localizedTitle, item.originalTitle, item.title].map(normalize)
      out[item.id] = names.lazy.compactMap { name in
        byName[name]?.first { credit in
          (credit.mediaType == "tv") == item.isEpisodic && credit.year.map { abs($0 - item.year) <= 1 } == true
        }
      }.first
    }
    return out
  }

  /// A series says so with its episodes after the year («Сериал · 4 эпизода»); the part
  /// («В роли Jenny Miller», «Продюсер») goes where a score would (Sasha, 2026-11-30: a film and
  /// a series could not be told apart before opening one).
  static func annotated(_ card: MediaCard, _ credit: PersonCredit) -> MediaCard {
    var card = card
    // A listed Кинопаб title keeps its own facts, which say more.
    if card.listFacts == nil {
      card.listFacts = MediaCardListFacts { facts in
        facts.overview = credit.overview
        facts.releaseDate = credit.releaseDate
        facts.countries = credit.countries.map { CountryName.name(forCode: $0) }
      }
    }
    if credit.mediaType == "tv" {
      if let episodes = credit.episodeCount, episodes > 0 {
        card.creditDetail = episodeCount(episodes, card.episodeNoun)
      } else {
        card.creditDetail = "Person_Series".localized
      }
    }
    if let character = credit.character?.trimmingCharacters(in: .whitespacesAndNewlines),
       !character.isEmpty {
      card.creditRole = characterTitle(character, gender: credit.gender)
    } else if let job = credit.job {
      let title = partTitle(job: job, department: credit.department)
      card.creditRole = title.prefix(1).uppercased() + title.dropFirst()
    }
    card.creditLine = creditLine(credit, card.episodeNoun)
    return card
  }

  private static func episodeCount(_ count: Int, _ noun: EpisodeNoun) -> String {
    noun == .issue
      ? String(localized: "Person.EpisodeCount.issue \(count)", locale: AppLanguage.lookupLocale)
      : String(localized: "Person.EpisodeCount \(count)", locale: AppLanguage.lookupLocale)
  }

  /// Every part in one line, cast first: «В роли Rocky Balboa, сценарист, продюсер»
  /// (Sasha, 2027-01-01: a column of bullets before). The same wording only once.
  static func creditLine(_ credit: PersonCredit, _ noun: EpisodeNoun = .episode) -> String? {
    var named: [(title: String, episodes: Int?)] = []
    var others: [(title: String, episodes: Int?)] = []
    func add(_ title: String, _ episodes: Int?, to list: inout [(title: String, episodes: Int?)]) {
      guard let index = list.firstIndex(where: { $0.title == title }) else {
        list.append((title, episodes))
        return
      }
      // Two jobs the app words alike: the longer of them, in episodes.
      list[index].episodes = [list[index].episodes, episodes].compactMap { $0 }.max()
    }
    for part in credit.parts {
      guard let character = part.character else { continue }
      if let name = CreditWording.characterName(character) {
        add(name, part.episodeCount, to: &named)
      } else {
        add(characterTitle(character, gender: credit.gender), part.episodeCount, to: &others)
      }
    }
    for part in credit.parts where part.character == nil {
      guard let job = part.job else { continue }
      add(partTitle(job: job, department: part.department), part.episodeCount, to: &others)
    }
    // «Jack Reacher (2 серии)», declined like the card's own count.
    func worded(_ entry: (title: String, episodes: Int?)) -> String {
      entry.episodes.map {
        "\(entry.title) (\(episodeCount($0, noun)))"
      } ?? entry.title
    }
    var words: [String] = []
    if !named.isEmpty {
      words.append(String(format: "Person_AsCharacter".localized, named.map(worded).joined(separator: ", ")))
    }
    words += others.map { worded($0) }.map { $0.prefix(1).lowercased() + $0.dropFirst() }
    let line = words.joined(separator: ", ")
    return line.isEmpty ? nil : line.prefix(1).uppercased() + line.dropFirst()
  }

  /// A TMDB job in the app's words, never TMDB's English (Sasha, 2026-12-05: «• Creator»;
  /// 2027-01-01: «• Choreographer»). «Creator» comes under Writing: named first.
  static func partTitle(job: String, department: String?) -> String {
    switch job {
    case "Creator": return "MediaItem_CreatorRole".localized
    case "Actor", "Cameo", "Special Guest": return PersonRoleLine.title(.acting, gender: nil)
    case "Voice": return "Person_VoiceRole".localized
    case "Presenter": return "Person_Self_Host".localized
    default: break
    }
    if let role = PersonCreditRole.crew(job: job, department: department) {
      return PersonRoleLine.title(role, gender: nil)
    }
    switch CrewTrade(job: job) {
    case .director: return PersonRoleLine.title(.directing, gender: nil)
    case .producer: return PersonRoleLine.title(.producing, gender: nil)
    case .editor: return PersonRoleLine.title(.editing, gender: nil)
    case .composer: return PersonRoleLine.title(.music, gender: nil)
    case .cameraOperator: return PersonRoleLine.title(.camera, gender: nil)
    case let trade: return trade.titleKey.localized
    }
  }

  /// TMDB's character credit in the app's words, after «В роли»: see `CreditWording`.
  static func characterTitle(_ raw: String, gender: PersonGender? = nil) -> String {
    CreditWording.filmographyLine(raw, gender: gender)
  }

  /// Poster pixel width for filmography tiles (the worker's `w=`; it snaps to its tiers).
  static let posterPixelWidth = 454

  /// One chronological grid: Kinopub titles and TMDB-only cards interleaved by year.
  /// No second «Not on Kinopub» rail (Sasha, 2026-11-26).
  ///
  /// Matched Kinopub titles prefer `/img/poster/by/kinopub/{id}` (language on the
  /// route), resized by the worker — not bare TMDB size tokens.
  static func mergedTimeline(kinopubItems: [MediaItem],
                             externalCards: [MediaCard],
                             descending: Bool,
                             images: TitleImageRoute = TitleImageRoute(baseURL: nil),
                             creditsByKinopubID: [Int: PersonCredit] = [:]) -> [MediaCard] {
    let kinopub = kinopubItems.map { item -> MediaCard in
      let card = kinopubCard(item, images: images)
      guard let credit = creditsByKinopubID[item.id] else { return card }
      return annotated(card, credit)
    }
    return (kinopub + externalCards).sorted { a, b in
      // No date yet (a series TMDB has not dated in the credit, an announced film): newest,
      // so at the top of a newest-first list as on TMDB — at the bottom nobody found the
      // title they came from (Sasha, 2026-11-30).
      let undated = descending ? Int.max : Int.min
      let ya = (a.year ?? 0) > 0 ? a.year! : undated
      let yb = (b.year ?? 0) > 0 ? b.year! : undated
      if ya != yb {
        return descending ? ya > yb : ya < yb
      }
      // Kinopub (positive ids, listed or linked by TMDB id) before TMDB-only synthetics.
      let aKinopub = a.id > 0
      let bKinopub = b.id > 0
      if aKinopub != bKinopub { return aKinopub && !bKinopub }
      // By id, not by name: a linked card and the listed one that replaces it share the
      // kino.pub id but not always the spelling, and the name order moved it.
      return a.id > b.id
    }
  }

  /// Worker poster-by-id (with route language), resized by the worker; falls back to
  /// the listing's staticpop URL when the worker is not configured.
  static func kinopubCard(_ item: MediaItem, images: TitleImageRoute) -> MediaCard {
    let base = MediaCard.listRow(item)
    guard images.isConfigured,
          let worker = images.url(
            .poster,
            kinopubID: item.id,
            imdb: item.imdb,
            width: posterPixelWidth
          )
    else { return base }
    return base.withPosterURL(worker.absoluteString)
  }

  private static func normalize(_ title: String) -> String {
    title
      .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

private extension String {
  var nilIfBlank: String? {
    trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self
  }
}

// MARK: - Person header

/// The person page's role line and life dates, worded from TMDB.
enum PersonRoleLine {
  /// Roles worth naming: the known-for department first, then by titles, at most three.
  /// A role with a single title is named only when it is the known-for one or the sole one.
  static func roles(counts: [PersonCreditRole: Int], knownFor: String?) -> [PersonCreditRole] {
    let lead = knownFor.flatMap(role(department:))
    let ranked = counts.filter { $0.value > 0 }
      .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.rawValue < $1.key.rawValue }
      .map(\.key)
    var out: [PersonCreditRole] = []
    if let lead, counts[lead, default: 0] > 0 || ranked.isEmpty { out.append(lead) }
    for role in ranked where !out.contains(role) {
      guard out.count < 3 else { break }
      if counts[role, default: 0] < 2, !out.isEmpty { continue }
      out.append(role)
    }
    return out
  }

  /// TMDB `known_for_department`.
  static func role(department: String) -> PersonCreditRole? {
    switch department {
    case "Acting": return .acting
    case "Directing": return .directing
    case "Production": return .producing
    case "Writing": return .writing
    case "Sound": return .music
    case "Camera": return .camera
    case "Editing": return .editing
    default: return nil
    }
  }

  /// `isVoice`: «Актриса озвучки» for who is heard more than seen.
  static func title(_ role: PersonCreditRole, gender: PersonGender?, isVoice: Bool = false) -> String {
    switch role {
    case .acting where isVoice:
      return switch gender {
      case .female: "Person_VoiceActress".localized
      case .male: "Person_VoiceActor".localized
      default: "Person_Voice".localized
      }
    case .acting: return (gender == .female ? "Person_Actress" : "Person_Role_Actor").localized
    case .directing: return "Person_Role_Director".localized
    case .producing: return "Person_Role_Producer".localized
    case .writing: return "Person_Role_Writer".localized
    case .music: return "Person_Role_Composer".localized
    case .camera: return "Person_Role_Cinematographer".localized
    case .editing: return "Person_Role_Editor".localized
    case .asSelf:
      let title = "Person_AsSelf".localized
      return title.prefix(1).uppercased() + title.dropFirst()
    }
  }

  /// «6 авг. 1962 · 64 года» (or «6 авг. 1962 – 3 мар. 2020 · 57 лет»), then the birthplace.
  static func lifeLines(birthday: Date?, deathday: Date?, place: String?,
                        now: Date = Date()) -> [String] {
    var lines: [String] = []
    if let life = dates(birthday: birthday, deathday: deathday) {
      let years = birthday.flatMap { age(from: $0, to: deathday ?? now) }
      lines.append([life, years].compactMap { $0 }.joined(separator: " · "))
    }
    if let place = place?.trimmingCharacters(in: .whitespacesAndNewlines), !place.isEmpty {
      lines.append(place)
    }
    return lines
  }

  /// «6 августа 1962», «6 августа 1962 – 3 марта 2020», in full (Sasha, 2026-11-30).
  static func dates(birthday: Date?, deathday: Date?) -> String? {
    let style = Date.FormatStyle(date: .long, time: .omitted, locale: AppLanguage.lookupLocale)
    guard let birthday else { return deathday.map { "† " + $0.formattedForDisplay(style) } }
    return birthday.formattedForDisplay(style) + (deathday.map { " – " + $0.formattedForDisplay(style) } ?? "")
  }

  /// «1923–2008»; «† 2008» without a birthday.
  static func years(birthday: Date?, deathday: Date?) -> String? {
    guard let deathday else { return nil }
    // TMDB's days are midnight GMT.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    let end = calendar.component(.year, from: deathday)
    guard let birthday else { return "† \(end)" }
    return "\(calendar.component(.year, from: birthday))–\(end)"
  }

  /// «Актёр, продюсер, сценарист»: one capital, the line's own (Sasha, 2026-12-26).
  static func line(_ roles: [PersonCreditRole], gender: PersonGender?, isVoice: Bool = false) -> String {
    roles.enumerated().map { index, role in
      let word = title(role, gender: gender, isVoice: isVoice)
      return index == 0 ? word : word.prefix(1).lowercased() + word.dropFirst()
    }.joined(separator: ", ")
  }

  /// «64 года», the system's own plural.
  static func age(from start: Date, to end: Date) -> String? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = AppLanguage.lookupLocale
    let formatter = DateComponentsFormatter()
    formatter.calendar = calendar
    formatter.allowedUnits = [.year]
    formatter.unitsStyle = .full
    let years = calendar.dateComponents([.year], from: start, to: end).year ?? 0
    guard years > 0 else { return nil }
    return formatter.string(from: DateComponents(year: years))
  }
}

/// The person's Info, as an episode's: name large and what they do, life dates, the whole
/// biography, then their portraits, each opening the gallery (Sasha, 2026-11-30).
struct PersonInfoPopupContent: View {
  let name: String
  let roles: String
  let lifeLines: [String]
  let biography: String?
  let photos: [StillImage]

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      InfoPopupHeading(title: name, subtitle: roles)

      if !lifeLines.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(lifeLines, id: \.self) { line in
            Text(verbatim: line)
          }
        }
        .font(InfoPopupMetrics.captionFont)
        .foregroundStyle(Color.Piratic.subtitle)
      }

      if let biography, !biography.isEmpty {
        InfoPopupDescription(text: biography, source: "TMDB")
      }

#if !os(tvOS)
      if !photos.isEmpty {
        InfoPopupSection(Text("Person_Photos")) {
          EpisodeFramesRow(stills: photos.map { $0.previewURL ?? $0.url },
                           title: name,
                           subtitle: "TMDB",
                           aspect: .poster)
        }
      }
#endif
    }
  }
}

/// TMDB's character credits in the app's words, one wording for the person page's
/// filmography and the title page's cast (Sasha, 2026-12-05: «Creator», «(voice)»,
/// «Self - Host» came through in English).
enum CreditWording {
  /// The cast caption under a face: «Woody (voice)» → «Woody (голос)», a bare «(voice)» →
  /// «Голос», «Self - Host» → «В роли себя · ведущая»; «(uncredited)» dropped.
  /// `compact`: a rail's narrow caption keeps only what they do («Ведущая»): the full
  /// «В роли себя · ведущая» was cut to «В роли себя ·…» under a portrait.
  static func castCaption(_ raw: String?, gender: PersonGender? = nil, compact: Bool = false) -> String? {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
    let parsed = parse(raw)
    if let selfLine = selfLine(parsed.name, gender: gender, compact: compact) { return selfLine }
    guard let name = parsed.name else { return parsed.voice ? "Person_VoiceRole".localized : raw }
    return parsed.voice ? String(format: "Person_AsCharacterVoice".localized, name) : name
  }

  /// A filmography line: «В роли Woody (голос)», «Голос», «В роли себя · ведущий».
  static func filmographyLine(_ raw: String, gender: PersonGender? = nil) -> String {
    let parsed = parse(raw)
    if let selfLine = selfLine(parsed.name, gender: gender) { return selfLine }
    guard let name = parsed.name else {
      return parsed.voice ? "Person_VoiceRole".localized : String(format: "Person_AsCharacter".localized, raw)
    }
    let title = String(format: "Person_AsCharacter".localized, name)
    return parsed.voice ? String(format: "Person_AsCharacterVoice".localized, title) : title
  }

  /// The role's own name, «Woody (голос)»; nil where they are themselves or only a voice.
  static func characterName(_ raw: String) -> String? {
    let parsed = parse(raw)
    guard let name = parsed.name, selfLine(name, gender: nil) == nil else { return nil }
    return parsed.voice ? String(format: "Person_AsCharacterVoice".localized, name) : name
  }

  private static func parse(_ raw: String) -> (name: String?, voice: Bool) {
    let voice = raw.range(of: #"\((voice|голос|озвучка)[^)]*\)"#,
                          options: [.regularExpression, .caseInsensitive]) != nil
    let name = raw.replacingOccurrences(of: #"\s*\((voice|голос|озвучка|uncredited|archive|archival)[^)]*\)"#,
                                        with: "", options: [.regularExpression, .caseInsensitive])
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (name.isEmpty ? nil : name, voice)
  }

  /// «Self», «Himself - Host», «Herself / Guest»: the person as themselves, then what they
  /// do there when the app has a word for it, else TMDB's.
  private static func selfLine(_ name: String?, gender: PersonGender?, compact: Bool = false) -> String? {
    guard let name,
          let head = name.range(of: #"^(archive( footage)?\s*/\s*)?(self|himself|herself|themselves)(\s*[:/,]\s*|\s+[-–—]\s*|[-–—]\s+|$)"#,
                                options: [.regularExpression, .caseInsensitive])
    else { return nil }
    let base = "Person_AsSelf".localized
    let what = name[head.upperBound...].trimmingCharacters(in: .whitespaces)
    guard !what.isEmpty else { return base }
    let activity = selfActivity(what, gender: gender)
    if compact { return activity.prefix(1).uppercased() + activity.dropFirst() }
    return "\(base) · \(activity)"
  }

  /// Several at once («Nominee / Presenter») are worded each.
  private static func selfActivity(_ what: String, gender: PersonGender?) -> String {
    what.components(separatedBy: " / ").map { selfWord($0, gender: gender) }.joined(separator: " / ")
  }

  private static func selfWord(_ what: String, gender: PersonGender?) -> String {
    let female = gender == .female
    switch what.lowercased() {
    case "host", "presenter": return (female ? "Person_Self_Host_F" : "Person_Self_Host").localized
    case "co-host", "co-presenter": return (female ? "Person_Self_CoHost_F" : "Person_Self_CoHost").localized
    case "guest": return "Person_Self_Guest".localized
    case "special guest", "special guest star": return "Person_Self_SpecialGuest".localized
    case "honoree", "award recipient": return "Person_Self_Honoree".localized
    case "winner": return "Person_Self_Winner".localized
    case "nominee": return (female ? "Person_Self_Nominee_F" : "Person_Self_Nominee").localized
    case "actor", "actress":
      return PersonRoleLine.title(.acting, gender: what.lowercased() == "actress" ? .female : gender)
        .lowercased(with: AppLanguage.lookupLocale)
    case "filmmaker": return "Person_Self_Filmmaker".localized
    case "interviewee": return "Person_Self_Interviewee".localized
    case "performer": return (female ? "Person_Self_Performer_F" : "Person_Self_Performer").localized
    case "cameo": return "Person_Self_Cameo".localized
    case "musical guest": return "Person_Self_MusicalGuest".localized
    case "narrator": return (female ? "Person_Self_Narrator_F" : "Person_Self_Narrator").localized
    case "judge": return "Person_Self_Judge".localized
    case "contestant", "panelist", "participant":
      return (female ? "Person_Self_Contestant_F" : "Person_Self_Contestant").localized
    default: return what
    }
  }
}

extension CrewTrade {
  /// The trade's own word; the ones the header names too (director, producer…) take its words.
  var titleKey: String { "Person_Job_\(rawValue.prefix(1).uppercased())\(rawValue.dropFirst())" }
}
