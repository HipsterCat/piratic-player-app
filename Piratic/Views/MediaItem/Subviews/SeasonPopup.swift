//
//  SeasonPopup.swift
//  Piratic
//
//  What a season's Info («Сезон» tab, `SeasonInfoPopupContent`) shows as the title page does:
//  its people and its videos (Sasha, 2026-12-23: «у сезона свои трейлеры и видео и своя
//  команда»; 2026-12-25: a popup like the others, not a page). iPhone, iPad, Mac.
//

import SwiftUI
import KinoPubBackend
import PiraticMedia
import PiraticMetadata
import PiraticUI

#if !os(tvOS)

/// The «Сезон» tab's cast, crew and videos: the title page's own rows, given the season's.
struct SeasonPopupCompany: View {
  let details: SeasonDetails
  let item: MediaItem
  /// The title's people: their Russian names and faces are already here.
  let titleCast: MediaItemModel.CastSectionData
  let originalLanguage: String?
  let linkProvider: NavigationLinkProvider
  /// Closes the popup, then opens the page.
  let open: (any Hashable) -> Void

  @State private var videos = SeasonVideos()
  @State private var width = InfoPopupMetrics.maxWidth

  /// Nil until TMDB has answered, and when it has neither people nor videos: an announced season.
  init?(info: SeasonsRailView.SeasonCardInfo, item: MediaItem, titleCast: MediaItemModel.CastSectionData,
        originalLanguage: String?, linkProvider: NavigationLinkProvider, open: @escaping (any Hashable) -> Void) {
    guard let details = info.details,
          !(details.cast.isEmpty && details.crew.isEmpty && details.videos.isEmpty) else { return nil }
    self.details = details
    self.item = item
    self.titleCast = titleCast
    self.originalLanguage = originalLanguage
    self.linkProvider = linkProvider
    self.open = open
  }

  var body: some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing + InfoPopupMetrics.sectionTopSpacing) {
      // Names in words where faces are not shown: a show, a documentary (`presentation`).
      if item.presentation.showsCastPortraits {
        let cast = SeasonCompany.make(details, title: titleCast, itemID: item.id)
        MediaItemCastSection(
          mediaItem: item, linkProvider: linkProvider, cast: cast,
          destination: linkProvider.castAndCrew(CastAndCrew(item: item, cast: cast.members, crew: cast.crew)))
      } else {
        SeasonPeopleText(details: details)
          .padding(.horizontal, InfoPopupMetrics.padding)
      }
      if !videos.available.isEmpty {
        TrailersRailView(item: item, videos: videos.available, linkProvider: linkProvider,
                         totalCount: videos.total, pendingVideos: videos.pending,
                         onCardShown: { [videos] in videos.shown($0) },
                         showsTitleTrailer: false)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { if $0 > 0 { width = $0 } }
    // The rails run to the popup's edges, their first card on its margin.
    .padding(.horizontal, -InfoPopupMetrics.padding)
    .environment(\.pageMargins, PageMargins(leading: InfoPopupMetrics.padding, trailing: InfoPopupMetrics.padding,
                                            contentWidth: width, base: InfoPopupMetrics.padding))
    .environment(\.opensPageFromPopup, PopupPageOpener(titleID: item.id, open: open))
    .padding(.top, InfoPopupMetrics.sectionTopSpacing)
    .onChange(of: details.videos, initial: true) { _, all in
      videos.show(TrailerRef.forTitlePage(all, appLanguage: Bundle.main.preferredLocalizations.first ?? "ru",
                                          originalLanguage: originalLanguage))
    }
  }
}

/// The tab bar in the page's own light or dark. Without it a page over the title's keeps the
/// dark one the hero asked for, a grey plate with white labels on white.
struct PageTabBarScheme: ViewModifier {
  @Environment(\.colorScheme) private var colorScheme

  func body(content: Content) -> some View {
#if os(iOS)
    content.toolbarColorScheme(colorScheme, for: .tabBar)
#else
    content
#endif
  }
}

/// A season's credits as the title page's cast rail takes them.
enum SeasonCompany {
  /// Crew cards after the cast; the header's page has everyone.
  static let crewLimit = 8

  static func make(_ details: SeasonDetails, title: MediaItemModel.CastSectionData,
                   itemID: Int) -> MediaItemModel.CastSectionData {
    let known = Dictionary((title.members + title.crew).compactMap { member in member.tmdbPersonId.map { ($0, member) } },
                           uniquingKeysWith: { first, _ in first })
    let cast = details.cast.enumerated().map { member($0.element, order: $0.offset, known: known) }
    let crew = details.crew.map { member($0, order: nil, known: known) }
    let actors = CastRanking.ranked(listed: [], others: cast, isEpisodic: true).map { person($0, .actor, itemID) }
    let makers = leads(crew).map { person($0, .director, itemID) }
    return .init(members: cast, crew: crew, people: actors + makers, characters: title.characters)
  }

  /// Who made the season: directing, writing, producing…, each person once under all they
  /// did, in the order the season's Info names the jobs.
  static func leads(_ crew: [CastMember]) -> [CastMember] {
    var order: [String] = []
    var found: [String: (member: CastMember, jobs: [String])] = [:]
    for group in SeasonInfoPopupContent.crewGroups {
      for member in crew where group.jobs.contains(member.character ?? "") {
        let key = member.tmdbPersonId.map(String.init) ?? member.name
        let job = group.one.localized
        if var held = found[key] {
          if !held.jobs.contains(job) { held.jobs.append(job) }
          held.member.episodeCount = [held.member.episodeCount, member.episodeCount].compactMap { $0 }.max()
          found[key] = held
        } else {
          order.append(key)
          found[key] = (member, [job])
        }
      }
    }
    return order.prefix(crewLimit).compactMap { key in
      guard let held = found[key] else { return nil }
      var member = held.member
      member.character = held.jobs.joined(separator: ", ")
      return member
    }
  }

  private static func member(_ credit: SeasonDetails.Credit, order: Int?,
                             known: [Int: CastMember]) -> CastMember {
    let own = credit.personID.flatMap { known[$0] }
    return CastMember(name: own?.name ?? credit.name, localizedName: own?.localizedName,
                      character: credit.part, photo: own?.photo ?? credit.photo,
                      department: credit.department, tmdbPersonId: credit.personID,
                      episodeCount: credit.episodeCount, order: order, gender: own?.gender,
                      photoFallback: own?.photoFallback ?? credit.photo)
  }

  private static func person(_ member: CastMember, _ role: MediaPerson.Role,
                             _ itemID: Int) -> (person: MediaPerson, member: CastMember) {
    (MediaPerson.from(member, role: role, photoURL: ActorImageProvider.portraitURL(for: member) ?? member.photo,
                      sourceItemID: itemID), member)
  }
}

/// The season's YouTube videos whose stills are there, checked a few ahead of the last card
/// on screen, as the title page checks its own (`MediaItemModel.titlePageVideoShown`).
@MainActor
@Observable
final class SeasonVideos {
  private static let ahead = 2

  private(set) var available: [TrailerRef] = []
  /// Not checked yet.
  private var unchecked: [TrailerRef] = []
  /// Shorts: left to the page with every video.
  private var vertical: [TrailerRef] = []
  /// What the rail does not show, for that page.
  var pending: [TrailerRef] { vertical + unchecked }
  var total: Int { available.count + pending.count }

  @ObservationIgnored private var all: [TrailerRef] = []
  @ObservationIgnored private var wanted = 1 + SeasonVideos.ahead
  @ObservationIgnored private var check: Task<Void, Never>?

  func show(_ videos: [TrailerRef]) {
    guard videos != all else { return }
    check?.cancel()
    check = nil
    all = videos
    unchecked = videos
    available = []
    vertical = []
    checkMore()
  }

  func shown(_ index: Int) {
    guard index + 1 + Self.ahead > wanted else { return }
    wanted = index + 1 + Self.ahead
    checkMore()
  }

  private func checkMore() {
    guard check == nil, available.count < wanted, !unchecked.isEmpty else { return }
    let batch = Array(unchecked.prefix(wanted - available.count))
    let rest = unchecked
    check = Task { [weak self] in
      let there = await YouTubeThumbnailProbe.available(batch, among: rest)
      guard let self, !Task.isCancelled else { return }
      self.unchecked.removeFirst(batch.count)
      self.take(self.available + there)
      self.check = nil
      self.checkMore()
      // The worker's word that came after the cards went up: their length.
      let shown = self.available
      let told = await YouTubeThumbnailProbe.lateWord(on: shown)
      if told != shown, !Task.isCancelled, self.available == shown {
        self.take(told)
        self.checkMore()
      }
    }
  }

  private func take(_ checked: [TrailerRef]) {
    available = checked.filter { !$0.isVertical }
    vertical += checked.filter(\.isVertical)
  }
}
#endif
