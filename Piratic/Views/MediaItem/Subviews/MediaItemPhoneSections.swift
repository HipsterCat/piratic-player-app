//
//  MediaItemPhoneSections.swift
//  Piratic
//
//  The iPhone title page's blocks after another app's page (Sasha, 2026-12-23, ten
//  screenshots: «стоит это украсть все к нам: секции about, возрастной рейтинг, продакшн
//  компании… франшизы, теги для перехода в категорию»): tags that open a list, the
//  franchise card, the companies rail, «Подробности» as label / value rows, and the age
//  rating's sheet. iPhone only; the iPad, the Mac and Apple TV keep their own.
//

import SwiftUI
import PiraticUI
import KinoPubBackend
import PiraticMetadata
import PiraticMedia

/// Which device the blocks are for.
@MainActor
enum MediaItemPhoneSections {
  static var isOn: Bool {
#if os(iOS)
    UIDevice.current.userInterfaceIdiom == .phone
#else
    false
#endif
  }
}

#if os(iOS)

// MARK: - Tags

/// One capsule of «Теги»: a word with its emoji and the list it opens.
struct TitleTag: Identifiable, Hashable {
  enum Destination: Hashable {
    /// Our catalogue with a filter: type, country, genre.
    case filter(LibraryFilter)
    /// A TMDB list as a grid of posters.
    case list(String)
  }

  let id: String
  var emoji: String?
  let title: String
  /// Nil: nothing to open (a subtype the catalogue has no query for).
  var destination: Destination?

  /// «📖 По книге»: the capsule's text and its page's title.
  var label: String { [emoji, title].compactMap { $0 }.joined(separator: " ") }

  /// The title's genres, what it is about (TMDB's keywords), then its type and countries —
  /// every tag the page's foot had, with the new ones.
  static func tags(item: MediaItem, metadata: TitleMetadata) -> [TitleTag] {
    let values = MediaItemInfoColumns.tagValues(of: item)
    func tag(_ value: InfoValue) -> TitleTag {
      TitleTag(id: value.id, emoji: emoji(for: value, item: item), title: value.title,
               destination: value.filter.map(Destination.filter))
    }
    let genres = values.filter { $0.id.hasPrefix("genre-") }.map(tag)
    let rest = values.filter { !$0.id.hasPrefix("genre-") }.map(tag)
    let isRussian = AppLanguage.lookupLocale.language.languageCode?.identifier == "ru"
    var seen = Set(values.map { $0.title.lowercased() })
    let words = TitleTagVocabulary.words(for: metadata.keywords).compactMap { word -> TitleTag? in
      let title = isRussian ? word.ru : word.en
      guard seen.insert(title.lowercased()).inserted else { return nil }
      return TitleTag(id: "keyword-\(word.id)", emoji: word.emoji, title: title,
                      destination: .list(word.discoverPath(isSeries: item.isEpisodic)))
    }
    return genres + words + rest
  }

  private static func emoji(for value: InfoValue, item: MediaItem) -> String? {
    if value.id == "type" { return item.isEpisodic ? "📺" : "🎬" }
    if value.id.hasPrefix("country-") { return CountryFlag.emoji(forName: value.title) }
    guard value.id.hasPrefix("genre-") else { return nil }
    return genreEmoji[GenreVocabulary.definitions.first {
      $0.genre.name.ru == value.title || $0.genre.name.en == value.title
    }?.genre.id ?? ""]
  }

  /// By our genre ids (genres.json). A genre not here has no emoji.
  private static let genreEmoji: [String: String] = [
    "action": "💥", "adventure": "🧭", "animation": "🎨", "anime": "🌸", "biography": "👤",
    "comedy": "😂", "concert": "🎤", "tv-show": "🎙️", "crime": "🚨", "documentary": "🎥",
    "dorama": "🌙", "drama": "🎭", "erotic": "💋", "family": "👨‍👩‍👧", "fantasy": "🧙", "history": "🏛️",
    "horror": "😱", "kids": "🧸", "music": "🎵", "musical": "🎼", "mystery": "🕵️", "news": "🗞️",
    "noir": "🎞️", "romance": "❤️", "sci-fi": "🛸", "short": "⏱️", "soap": "🧼", "sport": "🏆",
    "stand-up": "🎤", "supernatural": "🔮", "theater": "🎟️", "thriller": "😰", "tv-movie": "🎬",
    "vaudeville": "🎩", "war": "🎖️", "western": "🤠", "reality": "📹", "quiz": "🧠",
    "cooking": "🍳", "entertainment": "🎉", "talk": "💬", "politics": "🏛️", "nature": "🌲",
    "animals": "🐾", "science": "🔬", "travel": "🧳", "space": "🚀", "investigation": "🔎",
  ]

  /// Up to three rows that scroll as one, about as long as each other: each tag goes to the
  /// row that is the shortest so far, so the first ones stay at the leading edge.
  static func rows(_ tags: [TitleTag], limit: Int = 3) -> [[TitleTag]] {
    let count = min(limit, (tags.count + 2) / 3)
    guard count > 1 else { return tags.isEmpty ? [] : [tags] }
    var rows = Array(repeating: [TitleTag](), count: count)
    var lengths = Array(repeating: 0, count: count)
    for tag in tags {
      let row = lengths.indices.min { lengths[$0] < lengths[$1] } ?? 0
      rows[row].append(tag)
      // The capsule's sides and the gap are about five letters.
      lengths[row] += tag.label.count + 5
    }
    return rows
  }
}

struct MediaItemTagsSection: View {
  let tags: [TitleTag]
  @Environment(NavigationState.self) private var navigationState

  var body: some View {
    if !tags.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("MediaItem_Tags", count: "\(tags.count)")
        ScrollView(.horizontal, showsIndicators: false) {
          piraticGlassGroup(spacing: 0) {
            VStack(alignment: .leading, spacing: Self.gap) {
              ForEach(Array(TitleTag.rows(tags).enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.gap) {
                  ForEach(row) { tag in capsule(tag) }
                }
              }
            }
          }
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
          .padding(.vertical, MediaItemLayout.railPadding)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollClipDisabled()
      }
    }
  }

  private static let gap: CGFloat = 8

  @ViewBuilder
  private func capsule(_ tag: TitleTag) -> some View {
    if let destination = tag.destination {
      Button { open(destination, title: tag.label, name: tag.title) } label: { label(tag, interactive: true) }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: tag.title))
    } else {
      label(tag, interactive: false)
        .accessibilityLabel(Text(verbatim: tag.title))
    }
  }

  private func label(_ tag: TitleTag, interactive: Bool) -> some View {
    Text(verbatim: tag.label)
      .font(TypeScale.actionLabel)
      .foregroundStyle(Color.Piratic.text)
      .lineLimit(1)
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .piraticGlass(in: Capsule(), interactive: interactive)
      .contentShape(Capsule())
  }

  private func open(_ destination: TitleTag.Destination, title: String, name: String) {
    switch destination {
    case .filter(let filter): navigationState.openSearch(filter: filter, title: name)
    case .list(let path): navigationState.push(.tmdbList(path: path, title: title, coming: false, fromRow: true))
    }
  }
}

// MARK: - Franchise

/// The franchise a title is in: a film's TMDB collection, else what Wikidata calls one
/// (piratic-watch src/franchise.js), which is all a series has.
struct TitleFranchise: Equatable {
  let name: String
  let path: String
  let count: Int
  let years: String?
  let covers: [MediaCard]

  static func path(metadata: TitleMetadata, isSeries: Bool) -> String? {
    if let collection = metadata.collection { return "v1/lists/collection/\(collection.id)" }
    return metadata.tmdbId.map { "v1/lists/franchise/\(isSeries ? "tv" : "movie")-\($0)" }
  }

  /// Nil for a list of one: a title alone is no franchise.
  init?(page: CatalogTitlesClient.ListPage, path: String, fallbackName: String?, covers: [MediaCard]) {
    let count = page.itemCount ?? page.titles.count
    guard count > 1, let name = Self.cleanName(page.name) ?? Self.cleanName(fallbackName) else { return nil }
    self.name = name
    self.path = path
    self.count = count
    self.covers = covers
    // The list is paged by twenty: a longer one's last years are not known from its first page.
    years = page.isLast ? Self.years(page.titles.compactMap(\.year)) : nil
  }

  /// «Гарри Поттер (Коллекция)», «The Matrix Collection» → the name alone.
  static func cleanName(_ name: String?) -> String? {
    guard let name else { return nil }
    let bare = name
      .replacing(/\s*[\(\[](?:коллекция|collection)[\)\]]\s*$/.ignoresCase(), with: "")
      .replacing(/[\s\-–—:]+(?:коллекция|collection)\s*$/.ignoresCase(), with: "")
      .trimmingCharacters(in: .whitespaces)
    return bare.isEmpty ? nil : bare
  }

  static func years(_ years: [Int]) -> String? {
    guard let first = years.min(), let last = years.max() else { return nil }
    return first == last ? "\(first)" : "\(first) — \(last)"
  }
}

struct MediaItemFranchiseSection: View {
  let metadata: TitleMetadata
  let isSeries: Bool

  @Environment(\.appContext) private var appContext
  @State private var franchise: TitleFranchise?
  @ScaledMetric(relativeTo: .headline) private var fanWidth: CGFloat = 112

  private var path: String? { TitleFranchise.path(metadata: metadata, isSeries: isSeries) }

  var body: some View {
    // A view of its own whatever is known, so the question is asked before there is an answer.
    Group {
      if let franchise {
        VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
          MediaItemSectionHeader("MediaItem_Franchise")
          NavigationLink(value: Route.tmdbList(path: franchise.path, title: franchise.name, coming: false,
                                               fromRow: true)) {
            card(franchise)
          }
          .buttonStyle(CardPressStyle())
          .pageMarginPadding(fallback: MediaItemLayout.horizontalInset)
          .padding(.vertical, MediaItemLayout.railPadding)
        }
        .transition(.opacity)
      } else {
        // Takes back the stack's gap: a title with no franchise leaves no empty room.
        Color.clear.frame(height: 0).padding(.bottom, -MediaItemLayout.sectionSpacing)
      }
    }
    .animation(.easeOut(duration: 0.25), value: franchise == nil)
    .task(id: path) { await load() }
  }

  private func card(_ franchise: TitleFranchise) -> some View {
    HStack(spacing: 14) {
      CollectionCoverFan(posters: franchise.covers)
        .frame(width: fanWidth, height: fanWidth * 0.78)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: franchise.name)
          .font(.headline)
          .foregroundStyle(Color.Piratic.text)
          .lineLimit(2)
        if let years = franchise.years {
          Text(verbatim: years)
        }
        Text(verbatim: String(format: "Collections_Total".localized, "\(franchise.count)"))
      }
      .font(.subheadline)
      .foregroundStyle(Color.Piratic.subtitle)
      .multilineTextAlignment(.leading)
      Spacer(minLength: 0)
      Image(systemName: "chevron.forward")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.tertiary)
        .accessibilityHidden(true)
    }
    .padding(BlockMetrics.padding)
    .modifier(PhoneCardBackground())
    .accessibilityElement(children: .combine)
  }

  private func load() async {
    guard let path, let client = appContext.metadataService.catalogTitles,
          let page = await client.tmdbListPage(path), !Task.isCancelled else { return }
    let images = appContext.metadataService.images
    franchise = TitleFranchise(page: page, path: path, fallbackName: metadata.collection?.name,
                               covers: page.titles.filter(\.hasPoster).prefix(3)
                                 .map { HomeCatalog.guestCard($0, images: images) })
  }
}

/// The cards' own surface on this page, darker under a finger (`CardPressStyle`).
private struct PhoneCardBackground: ViewModifier {
  @Environment(\.cardIsPressed) private var isPressed

  func body(content: Content) -> some View {
    content
      .background {
        ZStack {
          BlockMetrics.shape.fill(.fill.quaternary)
          BlockMetrics.shape.fill(Color.primary.opacity(CardPressStyle.wash(hovered: false, pressed: isPressed)))
        }
      }
      .contentShape(BlockMetrics.shape)
  }
}

// MARK: - Companies

/// Who shows it and who made it: a series' networks first, then the studios, each with the
/// list of what else is theirs.
struct TitleCompany: Identifiable, Hashable {
  let company: ProductionCompany
  let isNetwork: Bool
  let path: String?

  var id: String { "\(isNetwork ? "network" : "studio")-\(company.name)" }

  static func companies(_ metadata: TitleMetadata, isSeries: Bool) -> [TitleCompany] {
    let networks = isSeries ? metadata.productionCompanies : []
    let studios = isSeries || !metadata.studios.isEmpty ? metadata.studios : metadata.productionCompanies
    let names = Set(networks.map(\.name))
    let type = isSeries ? "tv" : "movie"
    func path(_ company: ProductionCompany, _ filter: String) -> String? {
      company.tmdbID.map { "discover/\(type)?\(filter)=\($0)&sort_by=popularity.desc" }
    }
    var seen = Set<String>()
    return (networks.map { TitleCompany(company: $0, isNetwork: true, path: path($0, "with_networks")) }
      + studios.filter { !names.contains($0.name) }
        .map { TitleCompany(company: $0, isNetwork: false, path: path($0, "with_companies")) })
      .filter { seen.insert($0.id).inserted }
  }
}

struct MediaItemCompaniesSection: View {
  let companies: [TitleCompany]
  @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 148

  var body: some View {
    if !companies.isEmpty {
      VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
        MediaItemSectionHeader("MediaItem_Companies", count: "\(companies.count)")
        BlockRail(inset: MediaItemLayout.horizontalInset, snapLimit: .never) {
          ForEach(companies) { item in
            Group {
              if let path = item.path {
                NavigationLink(value: Route.tmdbList(path: path, title: item.company.name, coming: false,
                                                     fromRow: true)) { tile(item) }
                  .buttonStyle(CardPressStyle())
              } else {
                tile(item)
              }
            }
            .frame(width: width)
          }
        }
      }
    }
  }

  private func tile(_ item: TitleCompany) -> some View {
    VStack(spacing: Metrics.cardCaptionSpacing) {
      Color.clear
        .aspectRatio(16 / 10, contentMode: .fit)
        .overlay { CompanyLogo(company: item.company).padding(20) }
        .modifier(PhoneCardBackground())
      VStack(spacing: 1) {
        Text(verbatim: item.company.name)
          .font(TypeScale.episodeCardTitle)
          .foregroundStyle(Color.Piratic.text)
        Text(item.isNetwork ? "SeasonInfo_Network" : "InfoSheet_Studio")
          .font(TypeScale.cardMeta)
          .foregroundStyle(Color.Piratic.subtitle)
      }
      .lineLimit(1)
    }
    .accessibilityElement(children: .combine)
  }
}

/// The company's logo in the page's ink, its name where TMDB has none.
private struct CompanyLogo: View {
  let company: ProductionCompany

  var body: some View {
    if let url = company.logoURL {
      ArtworkImage(url: url) { phase in
        if let image = phase.image {
          image
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .foregroundStyle(Color.Piratic.text)
        } else {
          Color.clear
        }
      }
      .accessibilityHidden(true)
    } else {
      Text(verbatim: company.name)
        .font(TypeScale.actionLabel)
        .foregroundStyle(Color.Piratic.subtitle)
        .multilineTextAlignment(.center)
        .lineLimit(3)
        .minimumScaleFactor(0.7)
        .accessibilityHidden(true)
    }
  }
}

// MARK: - About

/// «Подробности» as rows: the label at the leading edge, the value at the trailing one, a
/// hairline under each. The age rating leads and opens its sheet.
struct MediaItemAboutRows: View {
  let title: String
  let age: TitleAgeRating
  let sections: [InfoSection]

  var body: some View {
    VStack(alignment: .leading, spacing: MediaItemLayout.headerSpacing) {
      SectionHeader("MediaItem_AboutHeading")
      VStack(spacing: 0) {
        if !age.isEmpty {
          AgeRatingRow(title: title, age: age)
          Divider()
        }
        ForEach(sections) { section in
          AboutRow(caption: Text(LocalizedStringKey(section.caption))) {
            VStack(alignment: .trailing, spacing: 2) {
              ForEach(section.values) { value in
                Text(verbatim: value.title)
                  .font(value.style == .note ? .footnote : .subheadline)
                  .foregroundStyle(value.style == .note ? Color.Piratic.subtitle : Color.Piratic.text)
              }
            }
          }
          .accessibilityElement(children: .combine)
          if section.id != sections.last?.id { Divider() }
        }
      }
    }
  }
}

/// One row; at the accessibility sizes the value goes under its label.
private struct AboutRow<Value: View>: View {
  let caption: Text
  @ViewBuilder let value: Value
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    let isStacked = typeSize.isAccessibilitySize
    let layout = isStacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                           : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 16))
    layout {
      caption
        .font(.subheadline)
        .foregroundStyle(Color.Piratic.subtitle)
        .layoutPriority(1)
      value
        .multilineTextAlignment(isStacked ? .leading : .trailing)
        .frame(maxWidth: .infinity, alignment: isStacked ? .leading : .trailing)
    }
    .padding(.vertical, 11)
    .contentShape(Rectangle())
  }
}

// MARK: - Age rating

/// What the age row and its sheet say.
struct TitleAgeRating {
  /// The Russian mark first, then the title's own country's: «18+», «TV-MA».
  let marks: [String]
  let guide: [ParentsGuide.Category]
  let imdbURL: URL?

  var isEmpty: Bool { marks.isEmpty && guide.isEmpty }

  init(metadata: TitleMetadata, imdbID: String?) {
    var marks: [String] = []
    let russian = metadata.parentsGuide?.certificates["RU"].map { $0.hasSuffix("+") ? $0 : $0 + "+" }
    for mark in [russian, metadata.ageRating, metadata.originalAgeRating] {
      guard let mark = mark?.trimmingCharacters(in: .whitespaces), !mark.isEmpty,
            !marks.contains(where: { AgeRatingPresentation.same($0, mark) }) else { continue }
      // One mark of a kind: IMDb's «18+» and TMDB's «16+» are both Russia's.
      let isForeign = AgeRatingPresentation.isForeign(mark)
      guard !marks.contains(where: { AgeRatingPresentation.isForeign($0) == isForeign }) else { continue }
      marks.append(mark)
    }
    self.marks = marks
    guide = (metadata.parentsGuide?.categories ?? []).filter { $0.severity != nil }
    imdbURL = guide.isEmpty ? nil
      : imdbID.flatMap { URL(string: "https://www.imdb.com/title/\($0)/parentalguide/") }
  }

  /// What a mark means, in a sentence.
  static func meaning(_ mark: String) -> String {
    let bare = (mark.split(separator: "/").last.map(String.init) ?? mark).uppercased().filter { $0 != " " }
    return switch bare {
    case "0+", "0": "AgeRating_0".localized
    case "6+", "6": "AgeRating_6".localized
    case "12+", "12": "AgeRating_12".localized
    case "16+", "16": "AgeRating_16".localized
    case "18+", "18": "AgeRating_18".localized
    case "G", "TV-G", "TV-Y": "AgeRating_Everyone".localized
    case "PG", "TV-PG": "AgeRating_Guidance".localized
    case "TV-Y7": "AgeRating_From7".localized
    case "PG-13": "AgeRating_From13".localized
    case "TV-14": "AgeRating_From14".localized
    case "R": "AgeRating_Restricted".localized
    case "NC-17", "TV-MA": "AgeRating_From17".localized
    default: "MediaItem_LegendAgeRating".localized
    }
  }
}

/// How much of a thing there is, as IMDb's four words: none, mild, moderate, severe.
private enum GuideSeverity {
  static func color(_ severity: Int) -> Color {
    switch severity {
    case ..<1: .green
    case 1: .yellow
    case 2: .orange
    default: .red
    }
  }

  static func symbol(_ kind: ParentsGuide.Kind) -> String {
    switch kind {
    case .sex: "heart.fill"
    case .violence: "drop.fill"
    case .language: "exclamationmark.bubble.fill"
    case .substances: "wineglass.fill"
    case .frightening: "theatermasks.fill"
    }
  }
}

private struct AgeMarkBadge: View {
  let mark: String

  var body: some View {
    Text(verbatim: mark)
      .font(.subheadline.weight(.semibold))
      .fontDesign(.serif)
      .foregroundStyle(Color.Piratic.text)
      .lineLimit(1)
      .fixedSize()
      .padding(.horizontal, 6)
      .padding(.vertical, 1)
      .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.Piratic.text, lineWidth: 1) }
  }
}

private struct AgeRatingRow: View {
  let title: String
  let age: TitleAgeRating
  @State private var showsSheet = false
  @ScaledMetric(relativeTo: .subheadline) private var barHeight: CGFloat = 15

  var body: some View {
    Button { showsSheet = true } label: {
      AboutRow(caption: Text("MediaItem_AgeRating")) {
        HStack(spacing: 8) {
          ForEach(age.marks, id: \.self) { AgeMarkBadge(mark: $0) }
          if !age.guide.isEmpty {
            HStack(spacing: barHeight * 0.2) {
              ForEach(age.guide) { category in
                Capsule()
                  .fill(GuideSeverity.color(category.severity ?? 0))
                  .frame(width: barHeight * 0.27, height: barHeight)
              }
            }
          }
          Image(systemName: "info.circle")
            .font(.subheadline)
            .foregroundStyle(Color.Piratic.subtitle)
        }
      }
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(Text("MediaItem_AgeRating"))
    .accessibilityValue(Text(verbatim: age.marks.joined(separator: ", ")))
    .accessibilityAction { showsSheet = true }
    .sheet(isPresented: $showsSheet) {
      AgeRatingSheet(title: title, age: age)
        .pageColorScheme()
    }
  }
}

private struct AgeRatingSheet: View {
  let title: String
  let age: TitleAgeRating
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  var body: some View {
    NavigationStack {
      Form {
        if !age.marks.isEmpty {
          Section("MediaItem_AgeRating") {
            ForEach(age.marks, id: \.self) { mark in
              HStack(spacing: 12) {
                AgeMarkBadge(mark: mark)
                Text(verbatim: TitleAgeRating.meaning(mark))
                  .foregroundStyle(.primary)
              }
              .accessibilityElement(children: .combine)
            }
          }
        }
        if !age.guide.isEmpty {
          Section("MediaItem_ParentsGuide") {
            ForEach(age.guide) { GuideRow(category: $0) }
          }
        }
        if let url = age.imdbURL {
          Section {
            Button { openURL(url) } label: {
              HStack(spacing: 10) {
                MediaScoreLogo(.imdb, height: 14, style: .color)
                Text("MediaItem_MoreOnIMDb")
                  .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.forward")
                  .foregroundStyle(.secondary)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      .formStyle(.grouped)
      .navigationTitle(Text(verbatim: title))
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button { dismiss() } label: { Label("Close", systemImage: "xmark") }
        }
      }
    }
    .presentationDetents([.medium, .large])
  }
}

private struct GuideRow: View {
  let category: ParentsGuide.Category
  @Environment(\.dynamicTypeSize) private var typeSize
  @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 24
  @ScaledMetric(relativeTo: .body) private var step: CGFloat = 5

  var body: some View {
    let severity = category.severity ?? 0
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                              : AnyLayout(HStackLayout(spacing: 10))
    layout {
      HStack(spacing: 10) {
        Image(systemName: GuideSeverity.symbol(category.kind))
          .foregroundStyle(.secondary)
          .frame(width: iconWidth)
        Text(verbatim: AdvisoryText.label(category.kind))
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 10) {
        Text(verbatim: AdvisoryText.severityName(severity) ?? "")
          .foregroundStyle(.secondary)
        HStack(spacing: step * 0.7) {
          ForEach(0...ParentsGuide.maxSeverity, id: \.self) { index in
            Capsule()
              .fill(index <= severity ? AnyShapeStyle(GuideSeverity.color(severity)) : AnyShapeStyle(.fill.secondary))
              .frame(width: step, height: step * 3.6)
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: AdvisoryText.label(category.kind)))
    .accessibilityValue(Text(verbatim: AdvisoryText.severityName(severity) ?? ""))
  }
}
#endif
