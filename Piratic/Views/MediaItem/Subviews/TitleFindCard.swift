//
//  TitleFindCard.swift
//  Piratic
//
//  What is behind the ⓘ of a page found for a title («Найдено сейчас» in Title IDs): what was
//  searched, the page's own name and picture, whose it is, how many videos and from when, and what
//  speaks for and against it. «Поиск по названию · VK Видео» alone said none of that (Sasha
//  2027-01-02: «по какому??? там даже запрос не указан»). Every line is what the site gave; one it
//  did not give is absent.
//

import SwiftUI
import PiraticUI
import PiraticMedia
import PiraticMetadata

struct TitleFindCard: View {
  let service: String
  /// «Оценка · Rotten Tomatoes»: who pointed at the page, and what the form holds instead of it.
  let origin: String
  let source: String
  let facts: TitleIDFacts?
  /// The name its page gives itself, for a find whose search told none.
  var pageTitle: String?
  var pagePicture: Image?

  var body: some View {
    VStack(alignment: .leading, spacing: Self.spacing) {
#if os(tvOS)
      // A still across the whole card would leave the sheet no height for the lines under it.
      HStack(alignment: .top, spacing: Self.spacing) {
        picture(width: isUpload ? Self.stillWidth : Self.posterWidth, ratio: isUpload ? 16 / 9 : 2 / 3)
        names
      }
#else
      if isUpload {
        picture(width: nil, ratio: 16 / 9)
        names
      } else {
        HStack(alignment: .top, spacing: Self.spacing) {
          picture(width: Self.posterWidth, ratio: 2 / 3)
          names
        }
      }
#endif
      if !lines.isEmpty {
        Grid(alignment: .topLeading, horizontalSpacing: Self.spacing, verticalSpacing: 4) {
          ForEach(lines) { line in
            GridRow {
              Text(line.label)
                .foregroundStyle(.secondary)
              Text(verbatim: line.value)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
          }
        }
      }
      if let facts, !facts.supports.isEmpty || !facts.doubts.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(facts.supports, id: \.self) { reason($0, of: facts, symbol: "checkmark.circle.fill", color: .green) }
          ForEach(facts.doubts, id: \.self) { reason($0, of: facts, symbol: "exclamationmark.triangle.fill", color: .orange) }
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var names: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: facts?.name ?? pageTitle ?? service)
        .font(.headline)
      if let original = facts?.original {
        Text(verbatim: original)
      }
      if let about = Self.joined([facts?.year.map(String.init), facts?.about]) {
        Text(verbatim: about)
          .foregroundStyle(.secondary)
      }
      Text(verbatim: origin)
        .foregroundStyle(.secondary)
    }
  }

  @ViewBuilder
  private func picture(width: CGFloat?, ratio: CGFloat) -> some View {
    if facts?.picture != nil || pagePicture != nil {
      Color.clear
        .aspectRatio(ratio, contentMode: .fit)
        .overlay {
          if let url = facts?.picture {
            CachedRemoteImage(url: url, size: CGSize(width: width ?? Self.width, height: (width ?? Self.width) / ratio)) {
              Rectangle().fill(.quaternary)
            } failure: {
              Rectangle().fill(.quaternary)
            }
          } else if let pagePicture {
            pagePicture
              .resizable()
              .scaledToFill()
          }
        }
        .clipShape(.rect(cornerRadius: 8))
        .frame(width: width)
        .accessibilityHidden(true)
    }
  }

  private func reason(_ reason: TitleIDFacts.Reason, of facts: TitleIDFacts, symbol: String, color: Color) -> some View {
    Label {
      Text(verbatim: Self.text(reason, of: facts))
    } icon: {
      Image(systemName: symbol)
        .foregroundStyle(color)
    }
    .labelStyle(.titleAndIcon)
  }

  // MARK: - Lines

  struct Line: Identifiable {
    let id: String
    let label: LocalizedStringKey
    let value: String
  }

  var lines: [Line] {
    guard let facts else { return [] }
    var lines: [Line] = []
    if let query = facts.query { lines.append(Line(id: "query", label: "TitleFind_Query", value: "«\(query)»")) }
    if let owner = facts.owner { lines.append(Line(id: "owner", label: "TitleFind_Owner", value: owner)) }
    if let seasons = facts.seasons { lines.append(Line(id: "seasons", label: "TitleFind_Seasons", value: seasons.formatted())) }
    if let videos = facts.videos { lines.append(Line(id: "videos", label: "TitleFind_Videos", value: videos.formatted())) }
    if let length = facts.duration.flatMap({ RuntimeText(seconds: $0).formatted(.short) }) {
      lines.append(Line(id: "duration", label: "TitleFind_Duration", value: length))
    }
    if let uploaded = facts.uploaded {
      lines.append(Line(id: "uploaded", label: "TitleFind_Uploaded", value: Self.days(uploaded)))
    }
    if let created = facts.created {
      // One video has one day; a playlist is made and then added to.
      let label: LocalizedStringKey = facts.videos == nil ? "TitleFind_Uploaded" : "TitleFind_Created"
      lines.append(Line(id: "created", label: label, value: Self.day(created)))
    }
    if let updated = facts.updated { lines.append(Line(id: "updated", label: "TitleFind_Updated", value: Self.day(updated))) }
    return lines
  }

  static func text(_ reason: TitleIDFacts.Reason, of facts: TitleIDFacts) -> String {
    switch reason {
    case .card: String(localized: "TitleFind_Card")
    case .originalName: String(localized: "TitleFind_OriginalName")
    case .name: String(localized: "TitleFind_Name")
    case .year: String(localized: "TitleFind_Year")
    case .length: String(localized: "TitleFind_Length")
    case .unreleased:
      if let premiere = facts.premiere {
        String(localized: "TitleFind_Unreleased \(day(premiere, zone: .gmt))")
      } else {
        String(localized: "TitleFind_UnreleasedUndated")
      }
    case .beforePremiere: String(localized: "TitleFind_BeforePremiere")
    case .otherYear:
      if let titleYear = facts.titleYear {
        String(localized: "TitleFind_OtherYear \(String(titleYear))")
      } else {
        String(localized: "TitleFind_OtherYearUnknown")
      }
    case .unknownYear: String(localized: "TitleFind_UnknownYear")
    case .otherLength: String(localized: "TitleFind_OtherLength")
    case .otherOriginalName: String(localized: "TitleFind_OtherOriginalName")
    case .nameOnly: String(localized: "TitleFind_NameOnly")
    case .namesake: String(localized: "TitleFind_Namesake")
    }
  }

  /// «19 мая 2017»; one day where both ends are the same.
  private static func days(_ range: ClosedRange<Date>) -> String {
    let from = day(range.lowerBound)
    let to = day(range.upperBound)
    return from == to ? from : "\(from) – \(to)"
  }

  /// A premiere is a calendar day with no hour of its own: read where it was written, in GMT.
  private static func day(_ date: Date, zone: TimeZone = .current) -> String {
    var style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
    style.timeZone = zone
    return date.formattedForDisplay(style)
  }

  private static func joined(_ parts: [String?]) -> String? {
    let text = parts.compactMap { $0 }.joined(separator: " · ")
    return text.isEmpty ? nil : text
  }

  /// A video or a playlist: its picture is a still, not a poster.
  private var isUpload: Bool { Self.uploads.contains(source) }
  private static let uploads: Set<String> = ["vkvideo_page", "rutube", "youtube", "youtube_video"]

#if os(tvOS)
  static let width: CGFloat = 760
  private static let stillWidth: CGFloat = 320
  private static let posterWidth: CGFloat = 200
  private static let spacing: CGFloat = 20
#else
  static let width: CGFloat = 300
  private static let posterWidth: CGFloat = 88
  private static let spacing: CGFloat = 12
#endif
}

#if DEBUG
#Preview("Title Find") {
  ScrollView {
    VStack(spacing: 32) {
      ForEach(TitleImagePickerPreviewData.finds) { find in
        TitleFindCard(service: find.via, origin: "Поиск по названию · \(find.via)", source: find.source, facts: find.facts)
      }
    }
    .frame(width: TitleFindCard.width)
    .padding()
  }
}
#endif
