//
//  WidgetViews.swift
//  PiraticWidgets
//

import PiraticMedia
import SwiftUI
import WidgetKit

// MARK: - Continue

struct ContinueWidgetView: View {
  let entry: ContinueEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if entry.titles.isEmpty {
        WidgetEmpty(title: "Widget_Continue", text: "Widget_ContinueEmpty", systemImage: "play.circle")
          .padding()
      } else if family == .systemSmall {
        ContinueFull(title: entry.titles[0], picture: entry.titles[0].picture.flatMap { entry.pictures[$0] })
          .widgetURL(entry.titles[0].link)
      } else {
        rows.padding(14)
      }
    }
    .containerBackground(.background, for: .widget)
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 0) {
      if family != .systemMedium { Text("Widget_Continue").font(.headline) }
      ForEach(Array(stride(from: 0, to: family.continueCount, by: 2)), id: \.self) { row in
        if family != .systemMedium { Spacer(minLength: 8) }
        HStack(alignment: .top, spacing: 12) {
          ForEach(row..<row + 2, id: \.self) { index in
            tile(at: index).frame(maxWidth: .infinity, alignment: .top)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private func tile(at index: Int) -> some View {
    if entry.titles.indices.contains(index) {
      let title = entry.titles[index]
      Link(destination: title.link) {
        ContinueTile(title: title, picture: title.picture.flatMap { entry.pictures[$0] })
      }
    } else if let first = entry.titles.first {
      // An empty place keeps the size of a full one.
      ContinueTile(title: first, picture: nil).hidden()
    }
  }
}

/// The small widget: the whole cover across the top, its lettered name uncut, the words under it.
private struct ContinueFull: View {
  let title: WidgetFeed.Title
  let picture: Data?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ContinueCover(title: title, picture: picture, inset: 10)
        // As tall as its width asks, not half of the widget: that left a strip beside it.
        .fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 1) {
        Text(title.title).font(.footnote.weight(.semibold)).lineLimit(title.detail == nil ? 2 : 1)
        if let detail = title.detail {
          Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .padding(.horizontal, 14)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
    .accessibilityElement(children: .combine)
  }
}

/// A wide cover with the bar at its foot.
private struct ContinueCover: View {
  let title: WidgetFeed.Title
  let picture: Data?
  let inset: CGFloat

  var body: some View {
    WidgetCover(picture: picture, name: nil)
      .aspectRatio(16 / 9, contentMode: .fit)
      .overlay(alignment: .bottom) {
        if let progress = title.progress {
          WidgetProgress(value: progress)
            .padding(inset)
            .padding(.top, 12)
            .background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
        }
      }
  }
}

private struct ContinueTile: View {
  let title: WidgetFeed.Title
  let picture: Data?

  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      ContinueCover(title: title, picture: picture, inset: 6)
        .clipShape(.rect(cornerRadius: 10))
        .padding(.bottom, 4)
      Text(title.title).font(.footnote.weight(.semibold)).lineLimit(1)
      if let detail = title.detail {
        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

private struct WidgetProgress: View {
  let value: Double

  var body: some View {
    Capsule().fill(.white.opacity(0.35))
      .overlay(alignment: .leading) {
        GeometryReader { space in
          Capsule().fill(.white).frame(width: max(4, space.size.width * min(max(value, 0), 1)))
        }
      }
      .frame(height: 4)
      .accessibilityLabel(Text(value, format: .percent.precision(.fractionLength(0))))
  }
}

// MARK: - New episodes

struct NewEpisodesWidgetView: View {
  let entry: NewEpisodesEntry
  @Environment(\.widgetFamily) private var family

  var body: some View {
    Group {
      if entry.series.isEmpty {
        WidgetEmpty(title: "Widget_NewEpisodes", text: "Widget_NewEpisodesEmpty", systemImage: "checkmark.circle")
      } else {
        switch family {
        case .systemSmall: small(entry.series[0])
        case .systemMedium: posters
        default: list
        }
      }
    }
    .containerBackground(.background, for: .widget)
  }

  private func small(_ series: WidgetFeed.Series) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      poster(series).frame(maxHeight: .infinity, alignment: .leading).padding(.bottom, 4)
      Text(series.title).font(.subheadline.weight(.semibold)).lineLimit(1)
      Text(count(series)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .widgetURL(series.link)
    .accessibilityElement(children: .combine)
  }

  private var posters: some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(0..<family.seriesCount, id: \.self) { index in
        if entry.series.indices.contains(index) {
          let series = entry.series[index]
          Link(destination: series.link) {
            VStack(spacing: 4) {
              poster(series)
              Text(verbatim: "+\(series.left(at: entry.date))").font(.footnote.weight(.semibold)).lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(series.title), \(count(series))"))
          }
          .frame(maxWidth: .infinity)
        } else {
          Color.clear.frame(maxWidth: .infinity)
        }
      }
    }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Widget_NewEpisodes").font(.headline)
      ForEach(entry.series, id: \.itemID) { series in
        Link(destination: series.link) {
          HStack(spacing: 12) {
            poster(series)
            VStack(alignment: .leading, spacing: 2) {
              Text(series.title).font(.subheadline.weight(.semibold)).lineLimit(2)
              Text(line(series)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
          }
          .accessibilityElement(children: .combine)
        }
        .frame(maxHeight: .infinity)
      }
      // Fewer than fit keep the size of a full list.
      ForEach(entry.series.count..<max(family.seriesCount, entry.series.count), id: \.self) { _ in
        Color.clear.frame(maxHeight: .infinity)
      }
    }
  }

  private func poster(_ series: WidgetFeed.Series) -> some View {
    WidgetCover(picture: series.poster.flatMap { entry.pictures[$0] }, name: series.title)
      .aspectRatio(2 / 3, contentMode: .fit)
      .clipShape(.rect(cornerRadius: 8))
  }

  /// «3 новые серии».
  private func count(_ series: WidgetFeed.Series) -> String {
    let text = NewEpisodesCountText(series.left(at: entry.date), noun: series.isShow == true ? .issue : .episode)?.formatted(language: entry.language) ?? ""
    return text.prefix(1).uppercased() + text.dropFirst()
  }

  /// «3 новые серии · вчера».
  private func line(_ series: WidgetFeed.Series) -> String {
    guard let newest = series.newest(at: entry.date) else { return count(series) }
    return "\(count(series)) · \(day(newest))"
  }

  private func day(_ date: Date) -> String {
    let calendar = Calendar.current
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                       to: calendar.startOfDay(for: entry.date)).day ?? 0
    if days < 2 {
      return HistoryDayText(date).formatted(language: entry.language, now: entry.date).lowercased()
    }
    return calendar.isDate(date, equalTo: entry.date, toGranularity: .year)
      ? ReleaseDayText(date).formattedWithoutYear(language: entry.language)
      : ReleaseDayText(date).formatted(language: entry.language)
  }
}

// MARK: - Shared

/// A cover filling its box, or a plate with the name while there is none.
private struct WidgetCover: View {
  let picture: Data?
  let name: String?

  var body: some View {
    Rectangle().fill(.quaternary)
      .overlay {
        if let image = picture.flatMap(WidgetPictures.image) {
          // Full colour in the tinted and clear looks: a cover in one tint says nothing.
          image.resizable().widgetAccentedRenderingMode(.fullColor).scaledToFill()
        } else if let name {
          Text(name).font(.caption2).multilineTextAlignment(.center).minimumScaleFactor(0.7)
            .foregroundStyle(.secondary).padding(4)
        } else {
          Image(systemName: "film").font(.title2).foregroundStyle(.secondary)
        }
      }
      .clipped()
  }
}

private struct WidgetEmpty: View {
  let title: LocalizedStringKey
  let text: LocalizedStringKey
  let systemImage: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Image(systemName: systemImage).font(.title2).foregroundStyle(.secondary)
      Spacer(minLength: 0)
      Text(title).font(.headline)
      Text(text).font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }
}
