//
//  RatingsSettingsView.swift
//  Piratic
//
//  Settings › Details › Ratings (also linked from Appearance): a live sample on top, then
//  the marks' style, the services as tiles, and the score on covers (Sasha, 2026-12-23,
//  after Zaply: «визуально показывают изменения… протыкать как сервисы, увидеть это»).
//

import SwiftUI
import PiraticUI

extension MediaScoreStyle {
  var titleKey: String {
    switch self {
    case .color: return "Scores.style.color"
    case .monochrome: return "Scores.style.monochrome"
    }
  }
}

extension MediaCardCoverScores {
  var titleKey: String {
    switch self {
    case .both: return "Scores.covers.both"
    case .imdb: return "IMDb"
    case .kinopoisk: return "Kinopoisk"
    case .none: return "Scores.covers.none"
    }
  }
}

#if !os(tvOS)
struct RatingsSettingsView: View {
  @AppStorage(MediaScoreStyle.storageKey) private var style = MediaScoreStyle.color
  @AppStorage(MediaScorePlates.storageKey) private var plates = false
  @AppStorage(TitleScoresPreference.showsAllKey) private var showsAll = true
  @AppStorage(TitleScoresPreference.hiddenKey) private var hidden = ""
  @AppStorage(TitleScoresPreference.ordersManuallyKey) private var ordersManually = false
  @AppStorage(TitleScoresPreference.orderKey) private var order = ""
  @AppStorage(MediaCardDisplayPreferences.showIMDbRatingKey)
  private var showsIMDb = MediaCardDisplayPreferences.defaultShowIMDbRating
  @AppStorage(MediaCardDisplayPreferences.showKinopoiskRatingKey)
  private var showsKinopoisk = MediaCardDisplayPreferences.defaultShowKinopoiskRating
  @AppStorage(MediaCardDisplayPreferences.ratingVisibilityKey)
  private var visibility = MediaCardDisplayPreferences.defaultRatingVisibility.rawValue
  @AppStorage(MediaCardDisplayPreferences.showVoteCountKey)
  private var showsVotes = MediaCardDisplayPreferences.defaultShowVoteCount
  @AppStorage(MediaCardDisplayPreferences.sortRatingsByVotesKey)
  private var sortsByVotes = MediaCardDisplayPreferences.defaultSortRatingsByVotes
  @AppStorage(MediaCardDisplayPreferences.fadedRatingIconsKey)
  private var fadesIcons = MediaCardDisplayPreferences.defaultFadedRatingIcons
  @AppStorage(MediaCardDisplayPreferences.ratingPlacementKey)
  private var placement = MediaCardDisplayPreferences.defaultRatingPlacement.rawValue
  @AppStorage(MediaCardDisplayPreferences.ratingSourceKey)
  private var source = MediaCardDisplayPreferences.defaultRatingSource.rawValue

  @Environment(\.dynamicTypeSize) private var typeSize

  private var preference: TitleScoresPreference {
    TitleScoresPreference(showsAll: showsAll, hidden: hidden, ordersManually: ordersManually, order: order)
  }

  var body: some View {
    Form {
      Section {
        RatingsPreview(preference: preference)
          .environment(\.mediaScoreStyle, style)
          .environment(\.mediaScorePlates, plates)
      }

      Section {
        Picker("Scores.style", selection: $style.animation(.smooth)) {
          ForEach(MediaScoreStyle.allCases) { value in
            Text(LocalizedStringKey(value.titleKey)).tag(value)
          }
        }
        .pickerStyle(.segmented)
        Toggle("Scores.plates", isOn: $plates.animation(.smooth))
      } footer: {
        Text("Scores.plates.footer")
      }

      servicesSection
      animeSection
      orderSection
      coversSection
      coverDetailsSection
    }
    .formStyle(.grouped)
    .navigationTitle("Ratings")
#if os(iOS) || os(visionOS)
    .navigationBarTitleDisplayMode(.inline)
#endif
  }

  // MARK: Title page

  private var servicesSection: some View {
    Section {
      tiles(TitleScoreFamily.allCases.filter { !$0.isAnime })
    } header: {
      Text("Scores.services")
    } footer: {
      Text("Scores.services.footer")
    }
  }

  private var animeSection: some View {
    Section {
      tiles(TitleScoreFamily.allCases.filter(\.isAnime))
    } header: {
      Text("Scores.anime")
    } footer: {
      VStack(alignment: .leading, spacing: 10) {
        Text("Scores.anime.footer")
        // Under the groups, never a row in their box (Sasha, 2026-12-05).
        Button("Scores.services.enableAll") {
          withAnimation(.smooth) {
            hidden = ""
            showsAll = true
          }
        }
        .buttonStyle(.bordered)
        .disabled(showsAll)
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
  }

  private func tiles(_ families: [TitleScoreFamily]) -> some View {
    let preference = preference
    // One a line at the accessibility sizes: four across broke every name into syllables.
    let column = typeSize.isAccessibilitySize
      ? GridItem(.flexible())
      : GridItem(.adaptive(minimum: 76), spacing: 8, alignment: .top)
    return LazyVGrid(columns: [column], spacing: 12) {
      ForEach(families) { family in
        ScoreServiceTile(family: family, isOn: preference.isOn(family)) { toggle(family) }
      }
    }
    .padding(.vertical, 4)
  }

  private func toggle(_ family: TitleScoreFamily) {
    var next = preference
    next.toggle(family)
    withAnimation(.smooth) {
      hidden = next.storedHidden
      showsAll = next.showsAll
    }
  }

  private var orderSection: some View {
    let families = preference.order.filter(preference.isOn)
    return Section {
      Picker("Scores.order", selection: $ordersManually.animation(.smooth)) {
        Text("Scores.order.votes").tag(false)
        Text("Scores.order.manual").tag(true)
      }
      if ordersManually {
        ForEach(families) { family in
          HStack(spacing: 8) {
            MediaScoreLogo(family.mark, height: 16, style: .line)
              .frame(width: 32, height: 16, alignment: .leading)
            Text(verbatim: family.title)
#if !os(macOS)
            Spacer(minLength: 8)
            Image(systemName: "line.3.horizontal")
              .foregroundStyle(.tertiary)
              .accessibilityHidden(true)
#endif
          }
        }
        .onMove(perform: move)
      }
    } footer: {
      if ordersManually { Text("Scores.order.footer") }
    }
  }

  /// Moves among the services that are on; the ones switched off keep their places after them.
  private func move(from offsets: IndexSet, to destination: Int) {
    var shown = preference.order.filter(preference.isOn)
    shown.move(fromOffsets: offsets, toOffset: destination)
    let off = preference.order.filter { !preference.isOn($0) }
    withAnimation(.smooth) { order = TitleScoresPreference.stored(shown + off) }
  }

  // MARK: Covers

  private var coverScores: Binding<MediaCardCoverScores> {
    Binding(
      get: { MediaCardCoverScores(imdb: showsIMDb, kinopoisk: showsKinopoisk) },
      set: { choice in
        withAnimation(.smooth) {
          showsIMDb = choice.showsIMDb
          showsKinopoisk = choice.showsKinopoisk
        }
      })
  }

  private var coversSection: some View {
    Section {
      Picker("Scores.covers", selection: coverScores) {
        ForEach(MediaCardCoverScores.allCases) { choice in
          Text(LocalizedStringKey(choice.titleKey)).tag(choice)
        }
      }
      .pickerStyle(.inline)
      .labelsHidden()
    } header: {
      Text("Scores.covers")
    } footer: {
      if coverScores.wrappedValue != .none { Text("Scores.covers.footer") }
    }
  }

  private var coverDetailsSection: some View {
    Section {
      if FeatureFlags.combinedRatingEnabled {
        Picker("Rating", selection: $placement) {
          ForEach(MediaCardChromePlacement.allCases) { value in
            Text(LocalizedStringKey(value.titleKey)).tag(value.rawValue)
          }
        }
        Picker("Rating source", selection: $source) {
          ForEach(MediaCardRatingSource.allCases) { value in
            Text(LocalizedStringKey(value.titleKey)).tag(value.rawValue)
          }
        }
      }
      Picker("When to show", selection: $visibility) {
        ForEach(MediaCardRatingVisibility.allCases) { value in
          Text(LocalizedStringKey(value.titleKey)).tag(value.rawValue)
        }
      }
      Toggle("Show vote count", isOn: $showsVotes)
      Toggle("Sort by vote count", isOn: $sortsByVotes)
      Toggle("Faded rating icons", isOn: $fadesIcons)
    }
    // The combined rating is drawn whatever the services' choice is, so it keeps its controls.
    .disabled(coverScores.wrappedValue == .none && !FeatureFlags.combinedRatingEnabled)
  }
}

/// What the choices look like: a cover as the rails draw it, and the title page's scores
/// line with every service that is on. The real components, so nothing here can differ
/// from the app.
private struct RatingsPreview: View {
  let preference: TitleScoresPreference
  @State private var card = RatingsPreview.sampleCard()

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      MediaCardView(card: card)
        .frame(width: 112)
      MediaScoresView(scores, showsVotes: false, detailLine: true,
                      sourceOrder: preference.sourceOrder, wraps: true)
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.vertical, 8)
    // A sample, not reading matter: at the accessibility sizes it pushed every choice off screen.
    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    .allowsHitTesting(false)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text("Scores.preview"))
  }

  private var scores: MediaScores { Self.allScores.keeping(preference.isShown) }

  /// Every service with a score, so each tile's press shows here.
  private static let allScores = MediaScores(
    imdb: 8.4, imdbVotes: 412_000, kinopoisk: 8.1, kinopoiskVotes: 265_000, tmdb: 8.2, tmdbVotes: 18_400,
    extras: TitleScoreFamily.allCases.enumerated().compactMap { index, family in
      switch family {
      case .imdb, .kinopoisk, .tmdb: return nil
      case .rottenTomatoes, .metacritic, .kinopoiskCritics, .rogerEbert:
        return .init(source: family.mark, score: family == .rogerEbert ? 8.75 : 8.6)
      default:
        return .init(source: family.mark, score: [7.8, 8.3, 8.0, 7.6][index % 4], votes: 12_000 - index * 300)
      }
    })

  /// A film from the rails in memory with both scores; else the first one, with the sample's.
  @MainActor
  private static func sampleCard() -> MediaCard {
    let samples = MediaCardStylePreview.pickSamples()
    if let own = samples.first(where: { $0.scores.imdbScore != nil && $0.scores.kinopoiskScore != nil }) {
      return own
    }
    // Without Кинопаб the picker above finds nothing; any poster on the rails will do.
    let card = samples.first { !$0.posterURL.isEmpty }
      ?? AppContext.shared.contentStore.allCards.first(where: isPoster)
      ?? guestCard()
      ?? MediaCard(id: -200, posterURL: "", title: String(localized: "Card title"))
    return card.withScores(MediaScores(imdb: 8.4, imdbVotes: 412_000, kinopoisk: 8.1, kinopoiskVotes: 265_000))
  }

  /// A guest's Home keeps its rows out of the store (`HomeCatalog.guestListSeeds`).
  /// By path, so the sample is the same one each time.
  @MainActor
  private static func guestCard() -> MediaCard? {
    let posters = HomeCatalog.guestListSeeds.sorted { $0.key < $1.key }
      .flatMap { $0.value.cards.filter(isPoster) }
    // A film not out yet shows its date where the scores go, so an older one first.
    let thisYear = Calendar.current.component(.year, from: Date())
    return posters.first { ($0.year ?? thisYear) < thisYear } ?? posters.first
  }

  private static func isPoster(_ card: MediaCard) -> Bool {
    !card.isLandscape && !card.opensCollection && !card.posterURL.isEmpty
  }
}

/// One service: its mark on a plate, a checkmark in the corner, its name under it.
private struct ScoreServiceTile: View {
  let family: TitleScoreFamily
  let isOn: Bool
  let action: () -> Void
  @State private var isHovered = false
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    Button(action: action) {
      if typeSize.isAccessibilitySize { row } else { tile }
    }
    .buttonStyle(CardPressStyle())
    .onHover { isHovered = $0 }
    .accessibilityLabel(Text(verbatim: family.title))
    .accessibilityAddTraits(isOn ? [.isToggle, .isSelected] : .isToggle)
  }

  private var checkmark: some View {
    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
      .foregroundStyle(isOn ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
      .contentTransition(.symbolEffect(.replace))
  }

  private var row: some View {
    HStack(spacing: 12) {
      MediaScoreLogo(family.mark, height: 40, style: .line)
        .frame(width: 56, height: 40)
        .opacity(isOn ? 1 : 0.4)
      Text(verbatim: family.title)
        .font(.caption2)
        .foregroundStyle(isOn ? .primary : .secondary)
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
      checkmark
        .font(.caption2)
    }
    .contentShape(.rect)
  }

  private var tile: some View {
    VStack(spacing: 6) {
      MediaScoreLogo(family.mark, height: 24, style: .line)
        .frame(maxWidth: 48, maxHeight: 24)
        .opacity(isOn ? 1 : 0.4)
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(.primary.opacity(isHovered ? 0.12 : 0.06), in: .rect(cornerRadius: 12))
        .overlay(alignment: .topTrailing) {
          checkmark
            .font(.footnote)
            .padding(5)
        }
      Text(verbatim: family.title)
        .font(.caption2)
        .foregroundStyle(isOn ? .primary : .secondary)
        .multilineTextAlignment(.center)
        .lineLimit(3)
        .fixedSize(horizontal: false, vertical: true)
    }
    .contentShape(.rect)
  }
}

#Preview {
  NavigationStack { RatingsSettingsView() }
}
#endif
