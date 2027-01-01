//
//  PiraticWidgets.swift
//  PiraticWidgets
//
//  «Продолжить» and «Новые серии» on the Home Screen and the Mac's desktop (Sasha, 2027-01-01).
//

import PiraticMedia
import SwiftUI
import WidgetKit

@main
struct PiraticWidgets: WidgetBundle {
  var body: some Widget {
    ContinueWidget()
    NewEpisodesWidget()
  }
}

struct ContinueWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetFeed.continueKind, provider: ContinueProvider()) { entry in
      ContinueWidgetView(entry: entry)
    }
    .configurationDisplayName("Widget_Continue")
    .description("Widget_ContinueAbout")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .contentMarginsDisabled()
  }
}

struct NewEpisodesWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: WidgetFeed.newEpisodesKind, provider: NewEpisodesProvider()) { entry in
      NewEpisodesWidgetView(entry: entry)
    }
    .configurationDisplayName("Widget_NewEpisodes")
    .description("Widget_NewEpisodesAbout")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
  }
}

// MARK: - Entries

struct ContinueEntry: TimelineEntry {
  let date: Date
  let titles: [WidgetFeed.Title]
  let pictures: [URL: Data]
}

struct NewEpisodesEntry: TimelineEntry {
  let date: Date
  let language: MediaLanguage
  let series: [WidgetFeed.Series]
  let pictures: [URL: Data]
}

extension WidgetFamily {
  /// How many titles a «Продолжить» of this size holds.
  var continueCount: Int {
    switch self {
    case .systemSmall: 1
    case .systemMedium: 2
    default: 4
    }
  }

  /// How many series a «Новые серии» of this size holds.
  var seriesCount: Int { self == .systemSmall ? 1 : 4 }
}

struct ContinueProvider: TimelineProvider {
  func placeholder(in context: Context) -> ContinueEntry {
    ContinueEntry(date: .now, titles: Array(WidgetFeed.sample.continueWatching.prefix(context.family.continueCount)),
                  pictures: [:])
  }

  func getSnapshot(in context: Context, completion: @escaping @Sendable (ContinueEntry) -> Void) {
    let family = context.family, isPreview = context.isPreview
    Task { completion(await Self.entry(family: family, isPreview: isPreview)) }
  }

  func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ContinueEntry>) -> Void) {
    let family = context.family
    Task {
      let entry = await Self.entry(family: family, isPreview: false)
      // The app redraws it on every change; a cover that failed to load is asked again.
      let isWhole = entry.titles.compactMap(\.picture).allSatisfy { entry.pictures[$0] != nil }
      completion(Timeline(entries: [entry], policy: isWhole ? .never : .after(.now + 30 * 60)))
    }
  }

  private static func entry(family: WidgetFamily, isPreview: Bool) async -> ContinueEntry {
    var titles = WidgetFeed.load()?.continueWatching ?? []
    if titles.isEmpty, isPreview { titles = WidgetFeed.sample.continueWatching }
    titles = Array(titles.prefix(family.continueCount))
    // About what a tile covers at 3x. The system draws nothing at all for a picture larger than
    // it allows the widget: 900 px left the small one blank on an iPad (2027-01-01).
    let pictures = await WidgetPictures.load(titles.compactMap(\.picture), pixels: 560)
    return ContinueEntry(date: .now, titles: titles, pictures: pictures)
  }
}

struct NewEpisodesProvider: TimelineProvider {
  func placeholder(in context: Context) -> NewEpisodesEntry {
    NewEpisodesEntry(date: .now, language: .current,
                     series: Array(WidgetFeed.sample.newEpisodes.prefix(context.family.seriesCount)), pictures: [:])
  }

  func getSnapshot(in context: Context, completion: @escaping @Sendable (NewEpisodesEntry) -> Void) {
    let family = context.family, isPreview = context.isPreview
    Task { completion(await Self.entries(family: family, isPreview: isPreview, ahead: false)[0]) }
  }

  func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<NewEpisodesEntry>) -> Void) {
    let family = context.family
    // At the end: the next midnights and episodes.
    Task { completion(Timeline(entries: await Self.entries(family: family, isPreview: false, ahead: true), policy: .atEnd)) }
  }

  private static func entries(family: WidgetFamily, isPreview: Bool, ahead: Bool) async -> [NewEpisodesEntry] {
    var feed = WidgetFeed.load() ?? WidgetFeed()
    if isPreview, feed.series(at: .now).isEmpty { feed.newEpisodes = WidgetFeed.sample.newEpisodes }
    let now = Date()
    let dates = [now] + (ahead ? feed.changes(after: now) : [])
    let shown = dates.map { ($0, Array(feed.series(at: $0).prefix(family.seriesCount))) }
    let pictures = await WidgetPictures.load(shown.flatMap { $0.1.compactMap(\.poster) },
                                             pixels: family == .systemSmall ? 480 : 330)
    let language = feed.language.map { MediaLanguage(code: $0) } ?? .current
    return shown.map { NewEpisodesEntry(date: $0, language: language, series: $1, pictures: pictures) }
  }
}

extension WidgetFeed {
  /// The gallery's picture before the app has anything of its own; drawn without covers.
  static var sample: WidgetFeed {
    let isRussian = MediaLanguage.current == .ru
    let names = isRussian ? ["Северный ветер", "Маяк", "Орбита", "Тихая жизнь"]
      : ["North Wind", "The Lighthouse", "Orbit", "Quiet Life"]
    let link = URL(string: "piratic://")!
    return WidgetFeed(
      continueWatching: names.enumerated().map { index, name in
        Title(itemID: index, title: name, detail: isRussian ? "2 сезон, \(index + 3) серия" : "S2, E\(index + 3)",
              picture: nil, progress: 0.25 + 0.15 * Double(index), link: link)
      },
      newEpisodes: names.enumerated().map { index, name in
        Series(itemID: index, title: name, poster: nil, left: index + 1,
               newest: Date(timeIntervalSinceNow: -86_400 * Double(index)), coming: [], link: link)
      })
  }
}
