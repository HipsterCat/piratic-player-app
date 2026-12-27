//
//  RatingSheet.swift
//  Piratic
//
//  «Оценить»: ten stars and when it was watched, for a film, a series, a season or an
//  episode alike (Sasha, 2026-12-23, after another app's sheet). The page opens it from «…»,
//  the ratings row, the episode and season menus and their Info. Saving is the model's
//  (`MediaItemModel.submitRating`).
//

import Integrations
import PiraticMedia
import PiraticUI
import SwiftUI

/// What is being rated.
struct RatingTarget: Identifiable, Equatable {
  let itemID: Int
  let isSeries: Bool
  /// The page's own numbers (`Season.number`, `Episode.number`): the rating's key.
  var season: Int?
  var episode: Int?
  /// The same in TMDB's numbering, for the services; nil: as above.
  var official: EpisodeNumber?
  /// Over the name: «1 сезон, 3 серия», or the series of a season.
  var heading: String?
  var name: String
  /// Under it: the date or the years.
  var detail: String?
  /// Pictures to try, in order: the same requests its card makes.
  var artwork: [URL] = []
  /// Already watched here, all of it.
  var isWatched = false
  /// This app has a mark for it (Кинопаб's, or the device's for a title it lacks).
  var isMarkable = true

  var id: String { UserRatingStore.key(itemID: itemID, season: season, episode: episode) }
  /// More than one thing to mark: never done unasked.
  var isWhole: Bool { isSeries && episode == nil }
}

struct RatingSheet: View {
  let target: RatingTarget
  /// The score, and the time when a watched mark is wanted.
  let onSubmit: (Int, WatchedMoment?) -> Void
  let onRemove: () -> Void

  /// The «Просмотрено» row's menu.
  enum Watched: Hashable, CaseIterable {
    case keep, now, date, unknown
  }

  @State private var score: Int
  @State private var watched: Watched
  @State private var date = Date()
  @State private var contentHeight: CGFloat = 540
  @State private var artworkShown = false
#if os(tvOS)
  @FocusState private var submitFocused: Bool
#endif
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  private let saved: Int?

  init(target: RatingTarget, saved: Int?, onSubmit: @escaping (Int, WatchedMoment?) -> Void,
       onRemove: @escaping () -> Void) {
    self.target = target
    self.saved = saved
    self.onSubmit = onSubmit
    self.onRemove = onRemove
    _score = State(initialValue: saved ?? 0)
    _watched = State(initialValue: Self.initialWatched(target, saved: saved))
  }

  /// A film or an episode rated for the first time has just been watched, as a rule. A whole
  /// season or series is never marked unasked, nor is anything already watched.
  static func initialWatched(_ target: RatingTarget, saved: Int?) -> Watched {
    target.isWatched || target.isWhole || saved != nil ? .keep : .now
  }

  private var moment: WatchedMoment? {
    switch watched {
    case .keep: nil
    case .now: .now
    case .date: .date(min(date, Date()))
    case .unknown: .unknown
    }
  }

  /// Nothing connected takes a date and the page has no mark: the row would do nothing.
  private var showsWatched: Bool {
    target.isMarkable || !Integration.Tracked.watched.trackers.filter { $0.isTracking(.watched) }.isEmpty
  }

  var body: some View {
    ScrollView {
      VStack(spacing: Self.spacing) {
        artwork
        heading
        RatingStars(score: $score)
        if showsWatched { watchedRow }
        buttons
      }
      .padding(Self.margin)
      .frame(maxWidth: .infinity)
      .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { contentHeight = $0 }
    }
    .scrollBounceBehavior(.basedOnSize)
#if !os(tvOS)
    .overlay(alignment: .topLeading) {
      SheetCloseButton { dismiss() }
        .padding(16)
    }
#endif
#if os(macOS)
    .frame(width: 420, height: min(contentHeight, 680))
#elseif os(tvOS)
    // A sheet left to size itself is too narrow for ten stars across a room.
    .frame(width: 1000, height: min(contentHeight, 960))
    .presentationSizing(.fitted)
#else
    .presentationDetents([.height(contentHeight)])
#endif
    .animation(.smooth, value: watched)
    .pageColorScheme()
  }

  private var artwork: some View {
    let aspect: CardAspect = target.episode == nil ? .poster : .landscape
    let height = aspect == .poster ? Self.posterHeight : Self.stillHeight
    let size = CGSize(width: height * aspect.ratio, height: height)
    let shape = RoundedRectangle(cornerRadius: Metrics.cardCornerRadius, style: .continuous)
#if os(macOS)
    // The cards' decode of a cover (`MediaCardView.stillImage`): already in memory here.
    let decoded = aspect == .poster ? CGSize(width: 256, height: 256 / aspect.ratio) : size
#else
    let decoded = size
#endif
    return ZStack {
      if !artworkShown, !FallbackRemoteImage.hasCachedImage(urls: target.artwork, size: decoded) {
        ArtworkPlate(title: target.name,
                     colors: target.artwork.lazy.compactMap { Artwork.colors(for: $0) }.first)
      }
      FallbackRemoteImage(urls: target.artwork, size: decoded, keepsImageWhileReloading: true,
                          paintsFromMemory: true, onLoaded: { artworkShown = true })
    }
    .frame(width: size.width, height: size.height)
    .clipShape(shape)
    .piraticGlassRim(in: shape)
    .accessibilityHidden(true)
  }

  private var heading: some View {
    VStack(spacing: 4) {
      if let heading = target.heading {
        Text(verbatim: heading)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
      Text(verbatim: target.name)
        .font(.title2.weight(.semibold))
        .foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
      if let detail = target.detail {
        Text(verbatim: detail)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .multilineTextAlignment(.center)
    .accessibilityElement(children: .combine)
  }

  private var watchedRow: some View {
    VStack(spacing: 0) {
      HStack {
        Label("Watched", systemImage: "checkmark")
        Spacer()
        Picker("Watched", selection: $watched) {
          ForEach(choices, id: \.self) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize()
        .accessibilityIdentifier("piratic.rating.watched")
      }
#if !os(tvOS)
      if watched == .date {
        Divider().padding(.vertical, 8)
        DatePicker("Rating.date", selection: $date, in: ...Date())
          .datePickerStyle(.compact)
      }
#endif
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .background(.fill.quaternary, in: .rect(cornerRadius: 16, style: .continuous))
  }

  /// tvOS has no date picker.
  private var choices: [Watched] {
#if os(tvOS)
    [.keep, .now, .unknown]
#else
    Watched.allCases
#endif
  }

  private func title(_ choice: Watched) -> LocalizedStringKey {
    switch choice {
    case .keep: target.isWatched ? "Rating.watched.already" : "Rating.watched.keep"
    case .now: "Rating.watched.now"
    case .date: "Rating.watched.date"
    case .unknown: "Rating.watched.unknown"
    }
  }

  private var canSubmit: Bool { score > 0 && (score != saved || moment != nil) }

  /// The opposite of the prominent fill. Disabled, tvOS keeps that fill (the whole button is
  /// dimmed instead) and the others drop it.
  private var submitLabelStyle: AnyShapeStyle {
    let onFill = colorScheme == .dark ? Color.black : Color.white
#if os(tvOS)
    // In focus the system's platter is white in either theme.
    return AnyShapeStyle(submitFocused ? Color.black : onFill)
#else
    return canSubmit ? AnyShapeStyle(onFill) : AnyShapeStyle(.secondary)
#endif
  }

  private var buttons: some View {
    VStack(spacing: 12) {
      Button {
        onSubmit(score, moment)
        dismiss()
      } label: {
        Text("Rating.rate")
          .foregroundStyle(submitLabelStyle)
          .frame(maxWidth: .infinity)
      }
#if os(tvOS)
      .buttonStyle(.borderedProminent)
      .focused($submitFocused)
      .tint(colorScheme == .dark ? Color.white : Color.black)
      .opacity(canSubmit ? 1 : 0.35)
#else
      .monochromeProminentButtonStyle()
#endif
      .controlSize(.large)
#if !os(tvOS)
      .keyboardShortcut(.defaultAction)
#endif
      .disabled(!canSubmit)
      .accessibilityIdentifier("piratic.rating.submit")

      if saved != nil {
        Button("Rating.remove", role: .destructive) {
          onRemove()
          dismiss()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("piratic.rating.remove")
      }
    }
  }

#if os(tvOS)
  private static let spacing: CGFloat = 36
  private static let margin: CGFloat = 60
  private static let posterHeight: CGFloat = 330
  private static let stillHeight: CGFloat = 270
#else
  private static let spacing: CGFloat = 20
  private static let margin: CGFloat = 24
  private static let posterHeight: CGFloat = 180
  private static let stillHeight: CGFloat = 140
#endif
}

/// Ten stars: a tap or a swipe along them. The pointer, the keyboard and the remote fill
/// them alike, up to the star they are on, in the empty stars' grey a little darker: yellow
/// is for the score that is set, and nothing grows under the pointer (Sasha, 2026-12-23).
private struct RatingStars: View {
  @Binding var score: Int
  @State private var width: CGFloat = 0
  /// The star under the pointer.
  @State private var hovered: Int?
  @FocusState private var focused: Int?

  private var shown: Int { hovered ?? focused ?? score }

  /// Focus has not left the star it starts on: nothing to count yet.
  private var showsHint: Bool { score == 0 && hovered == nil && shown <= 1 }

  private func style(of value: Int) -> AnyShapeStyle {
    guard value <= shown else { return AnyShapeStyle(.tertiary) }
    return value <= score ? AnyShapeStyle(.yellow) : AnyShapeStyle(Color.primary.opacity(0.45))
  }

  /// Focus follows a score picked by the pointer or a swipe: left behind, it would fill the
  /// stars up to its own.
  private func pick(_ value: Int) {
    score = value
    if focused != nil { focused = value }
  }

#if !os(tvOS)
  private func star(at x: CGFloat) -> Int? {
    guard width > 0 else { return nil }
    return min(max(Int((x / width * 10).rounded(.up)), 1), 10)
  }
#endif

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 0) {
        ForEach(UserRatingStore.scores, id: \.self) { value in
          Button { pick(value) } label: {
            Image(systemName: value <= shown ? "star.fill" : "star")
              .resizable()
              .scaledToFit()
              .foregroundStyle(style(of: value))
              .padding(.horizontal, Self.gap / 2)
              .frame(maxWidth: Self.starWidth)
              .contentShape(.rect)
          }
          .buttonStyle(RatingStarStyle(isFocused: value == focused))
          .focused($focused, equals: value)
        }
      }
      .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
      .defaultFocus($focused, max(score, 1))
#if os(tvOS)
      .focusSection()
#else
      // One area for the whole row: star by star, the fill would blink on every border.
      .onContinuousHover { phase in
        switch phase {
        case .active(let location): hovered = star(at: location.x)
        case .ended: hovered = nil
        }
      }
      .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { drag in
        guard let value = star(at: drag.location.x) else { return }
        hovered = nil
        pick(value)
      })
      .sensoryFeedback(.selection, trigger: score)
#endif
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Text("Rating.yours"))
      .accessibilityValue(score == 0 ? Text("Rating.none") : Text(verbatim: "\(score)"))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: score = min(score + 1, 10)
        case .decrement: score = max(score - 1, 1)
        @unknown default: break
        }
      }

      Group {
        if showsHint {
          Text("Rating.hint")
            .foregroundStyle(.secondary)
        } else {
          Text(String(format: "Rating.outOf".localized, shown))
            .foregroundStyle(shown == score ? .primary : .secondary)
            .contentTransition(.numericText(value: Double(shown)))
        }
      }
      .font(.subheadline.monospacedDigit())
    }
    .animation(.snappy(duration: 0.2), value: shown)
  }

#if os(tvOS)
  private static let gap: CGFloat = 18
  private static let starWidth: CGFloat = 78
#else
  private static let gap: CGFloat = 5
  private static let starWidth: CGFloat = 38
#endif
}

private struct RatingStarStyle: ButtonStyle {
  let isFocused: Bool

  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
#if os(tvOS)
    // Across a room the fill alone does not say where the remote is.
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.9 : isFocused ? 1.2 : 1)
      .animation(.snappy(duration: 0.15), value: isFocused)
#else
    configuration.label
#endif
  }
}

/// «Оценить», or «Ваша оценка: 8» once there is one: menu rows and the Info's button.
struct RateLabel: View {
  let score: Int?

  var body: some View {
    Label(Self.title(score), systemImage: Self.symbol(score))
  }

  static func title(_ score: Int?) -> String {
    score.map { String(format: "Rating.yours.value".localized, $0) } ?? "Rating.rate".localized
  }

  static func symbol(_ score: Int?) -> String { score == nil ? "star" : "star.fill" }
}

#if !os(tvOS)
/// The viewer's own score, first in the ratings row: a press opens the sheet.
struct OwnRatingTile: View {
  let score: Int?
  let onRate: () -> Void
  @State private var isHovered = false
  @ScaledMetric(relativeTo: .largeTitle) private var markSize = MediaItemRatingsSection.iconSize

  var body: some View {
    Button(action: onRate) {
      VStack(alignment: .center, spacing: 6) {
        HStack(alignment: .center, spacing: 10) {
          Image(systemName: RateLabel.symbol(score))
            .resizable()
            .scaledToFit()
            .foregroundStyle(score == nil ? AnyShapeStyle(Color.Piratic.subtitle) : AnyShapeStyle(.yellow))
            .frame(width: markSize, height: markSize)
          if let score {
            ScoreValueText("\(score)", font: ScoreValueTypography.rounded(size: markSize, weight: .regular))
              .foregroundStyle(Color.Piratic.text)
          }
        }
        .frame(height: MediaItemRatingsSection.lineHeight * markSize / MediaItemRatingsSection.iconSize)
        Text(score == nil ? "Rating.rate" : "Rating.yours")
          .font(MediaItemRatingsSection.captionFont)
          .secondaryLabelStyle()
      }
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .pointingHandCursorOnHover()
    .opacity(isHovered ? MediaItemRatingsSection.hoverOpacity : 1)
    .animation(.easeOut(duration: 0.15), value: isHovered)
    .onHover { isHovered = $0 }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: RateLabel.title(score)))
    .accessibilityAddTraits(.isButton)
    .accessibilityIdentifier("piratic.title.rate")
  }
}
#endif

#Preview("Film") {
  RatingSheet(target: RatingTarget(itemID: 1, isSeries: false, name: "Матрица", detail: "1999"),
              saved: nil, onSubmit: { _, _ in }, onRemove: {})
}

#Preview("Episode, rated") {
  RatingSheet(target: RatingTarget(itemID: 1, isSeries: true, season: 1, episode: 3,
                                   heading: "1 сезон, 3 серия", name: "Матч-реванш",
                                   detail: "16 ноября 2026", isWatched: true),
              saved: 8, onSubmit: { _, _ in }, onRemove: {})
}
