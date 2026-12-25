//
//  SeasonPage.swift
//  Piratic
//
//  A season's own page (`Route.titleSeason`): the header over its episodes and the
//  sections under them. The episodes, menus and Info are the rail's (`SeasonsRailView.page`);
//  the people and the videos are the title page's own rows, given the season's
//  (Sasha, 2026-12-23: «у сезона свои трейлеры и видео и своя команда»). iPhone, iPad, Mac.
//

import SwiftUI
import KinoPubBackend
import PiraticMetadata
import PiraticUI

#if !os(tvOS)

/// The poster, the name, «8 серий · 2024», the scores, «Оценить», then the description.
struct SeasonPageHeader: View {
  static let posterWidth: CGFloat = 120
  private static let spacing: CGFloat = 16
  private static let descriptionLines = 4

  let info: SeasonsRailView.SeasonCardInfo
  /// Over the season's name.
  let seriesTitle: String?
  var ownScore: Int?
  var onRate: (() -> Void)?
  /// Looks through the season's posters.
  var onPosters: (() -> Void)?
  /// The season's Info, with the whole description.
  let onOverview: () -> Void

  @Environment(\.dynamicTypeSize) private var typeSize
  @FocusState private var focus: MediaItemFocusTarget?

  private var shape: RoundedRectangle {
    RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: Self.spacing) {
      // Beside the poster while there is room; at accessibility sizes under it.
      let row = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: Self.spacing))
        : AnyLayout(HStackLayout(alignment: .center, spacing: Self.spacing))
      row {
        poster
        VStack(alignment: .leading, spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            if let seriesTitle {
              Text(verbatim: seriesTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            }
            InfoPopupHeading(title: info.title, subtitle: SeasonsRailView.detailsSubtitle(info))
              .accessibilityAddTraits(.isHeader)
          }
          if info.scores.hasDisplayableScore {
            // The counts go first when they do not fit, then the last scores.
            ViewThatFits(in: .horizontal) {
              MediaScoresView(info.scores, showsVotes: true, phoneLine: true, phoneLineAllCounts: true)
              MediaScoresView(info.scores, showsVotes: false, phoneLine: true)
            }
            // `minWidth: 0`: at the largest text the scores are wider than the page, and
            // without it they pushed the description past its edge.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
          }
          if let onRate { InfoRateButton(score: ownScore, action: onRate) }
        }
      }
      if let overview = info.overview ?? info.details?.overview {
        MediaItemPlotView(title: info.title, plot: overview, maxLines: Self.descriptionLines,
                          focus: $focus, onOpen: onOverview)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private var poster: some View {
    let picture = CachedRemoteImage(
      url: info.posterURL,
      contentMode: .fill,
      placeholder: { ArtworkPlate() },
      failure: {
        CachedRemoteImage(url: info.fallbackPosterURL, contentMode: .fill,
                          placeholder: { ArtworkPlate() }, failure: { ArtworkPlate() })
      })
      .frame(width: Self.posterWidth, height: Self.posterWidth / CardAspect.poster.ratio)
      .clipShape(shape)
      .piraticGlassRim(in: shape)
      .contentShape(shape)
    if let onPosters {
      Button(action: onPosters) { picture }
        .buttonStyle(MediaCardButtonStyle())
        .accessibilityLabel(Text("Season Images"))
    } else {
      picture
        .accessibilityHidden(true)
    }
  }
}

/// Under the season's episodes: its people, its videos, when and where it aired.
struct SeasonPageSections: View {
  let info: SeasonsRailView.SeasonCardInfo
  let item: MediaItem
  /// The title's people: their Russian names and faces are already here.
  let titleCast: MediaItemModel.CastSectionData
  let originalLanguage: String?
  let linkProvider: NavigationLinkProvider

  @State private var videos = SeasonVideos()

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.sectionSpacing) {
      if let details = info.details, item.presentation.showsCastPortraits {
        let cast = SeasonCompany.make(details, title: titleCast, itemID: item.id)
        MediaItemCastSection(
          mediaItem: item, linkProvider: linkProvider, cast: cast,
          destination: linkProvider.castAndCrew(CastAndCrew(item: item, cast: cast.members, crew: cast.crew)))
      }
      if !videos.available.isEmpty {
        TrailersRailView(item: item, videos: videos.available, linkProvider: linkProvider,
                         totalCount: videos.total, pendingVideos: videos.pending,
                         onCardShown: { [videos] in videos.shown($0) },
                         showsTitleTrailer: false)
      }
      let facts = facts
      if !facts.isEmpty {
        VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
          MediaItemSectionHeader("Information")
          VStack(alignment: .leading, spacing: InfoPopupMetrics.factSpacing) {
            ForEach(facts, id: \.label) { fact in
              InfoPopupFact(Text(verbatim: fact.label), value: fact.value)
            }
          }
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
        }
      }
    }
    .onChange(of: info.details?.videos ?? [], initial: true) { _, all in
      videos.show(TrailerRef.forTitlePage(all, appLanguage: Bundle.main.preferredLocalizations.first ?? "ru",
                                          originalLanguage: originalLanguage))
    }
  }

  /// Names in words where faces are not shown: a show, a documentary (`presentation`).
  private var facts: [SeasonInfoPopupContent.Fact] {
    let people = item.presentation.showsCastPortraits ? nil : info.details.map(SeasonInfoPopupContent.people)
    return SeasonInfoPopupContent.facts(info) + (people ?? [])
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
  private(set) var pending: [TrailerRef] = []
  var total: Int { available.count + pending.count }

  @ObservationIgnored private var all: [TrailerRef] = []
  @ObservationIgnored private var wanted = 1 + SeasonVideos.ahead
  @ObservationIgnored private var check: Task<Void, Never>?

  func show(_ videos: [TrailerRef]) {
    guard videos != all else { return }
    check?.cancel()
    check = nil
    all = videos
    pending = videos
    available = []
    checkMore()
  }

  func shown(_ index: Int) {
    guard index + 1 + Self.ahead > wanted else { return }
    wanted = index + 1 + Self.ahead
    checkMore()
  }

  private func checkMore() {
    guard check == nil, available.count < wanted, !pending.isEmpty else { return }
    let batch = Array(pending.prefix(wanted - available.count))
    check = Task { [weak self] in
      let there = await YouTubeThumbnailProbe.available(batch)
      guard let self, !Task.isCancelled else { return }
      self.pending.removeFirst(batch.count)
      self.available += there
      self.check = nil
      self.checkMore()
    }
  }
}
#endif
