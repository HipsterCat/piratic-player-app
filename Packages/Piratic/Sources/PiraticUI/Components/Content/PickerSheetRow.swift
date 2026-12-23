//
//  PickerSheetRow.swift
//  PiraticUI
//
//  One row of a "pick one of these" list: a picture, an optional eyebrow, a title, a
//  subtitle and a trailing control. Choose a Version, Download's seasons → episodes, and
//  the expanded new-episode notification (PiraticNotificationContent, Sasha 2026-12-13:
//  «переиспользуй наши карточки») all draw it. Moved here from the app's PickerSheet.swift
//  so the notification extension can.
//

import SwiftUI

#if !os(tvOS)

/// The picture beside a row: an episode's or a version's still, or a season's poster.
public enum PickerSheetThumb: Sendable {
  case still
  case poster
  /// A still that answers hover with the play circle and the time chip: tall enough for
  /// both one above the other (at 54 pt the chip ran into the circle, 2026-12-09).
  case playableStill

  /// The height both shapes share, so poster rows and still rows line up.
  public static let height: CGFloat = 54
  public static let playableHeight: CGFloat = 80

  public var size: CGSize {
    switch self {
    case .still: CGSize(width: Self.height * 16 / 9, height: Self.height)
    case .poster: CGSize(width: Self.height * 2 / 3, height: Self.height)
    case .playableStill: CGSize(width: Self.playableHeight * 16 / 9, height: Self.playableHeight)
    }
  }

  public var cornerRadius: CGFloat {
    switch self {
    case .still, .playableStill: 10
    case .poster: 6
    }
  }
}

/// One row of a picker sheet. `trailing` is the row's own control (a download button,
/// a chevron is the list's when the row is a `NavigationLink`).
public struct PickerSheetRow<Trailing: View>: View {
  let thumbURL: URL?
  var thumb: PickerSheetThumb = .still
  /// Small caps above the title, as the TV app's «СЕРИЯ 1».
  var eyebrow: String? = nil
  let title: String
  var subtitle: String? = nil
  /// A line drawn in place of a typed subtitle: Choose a Version's playback facts
  /// (runtime, quality, sound, voicing, CC — the app's `facts:` initializer).
  var detail: AnyView? = nil
  /// A row that plays: its still answers the row's hover / focus as a horizontal card's
  /// does — play in the middle, the time chip and progress at the bottom.
  var playback: PickerSheetPlayback? = nil
  /// A mark at the row's trailing end, never on the picture (Sasha 2026-12-14): whose
  /// stream the row plays, in Choose a Version's rows of other sources beside Кинопаб.
  var badge: AnyView? = nil
  /// The copy on the device: the download glyph in the picture's corner, as on cards
  /// (Sasha 2026-12-14: «в версиях не показывает на превьюшке какая скачана»).
  var isDownloaded = false
  @ViewBuilder var trailing: () -> Trailing

  public init(thumbURL: URL?, thumb: PickerSheetThumb = .still, eyebrow: String? = nil,
              title: String, subtitle: String? = nil, detail: AnyView? = nil,
              playback: PickerSheetPlayback? = nil, badge: AnyView? = nil, isDownloaded: Bool = false,
              @ViewBuilder trailing: @escaping () -> Trailing) {
    self.isDownloaded = isDownloaded
    self.thumbURL = thumbURL
    self.thumb = thumb
    self.eyebrow = eyebrow
    self.title = title
    self.subtitle = subtitle
    self.detail = detail
    self.playback = playback
    self.badge = badge
    self.trailing = trailing
  }

  @Environment(\.pickerSheetRowHighlighted) private var isHighlighted

  /// Between the picture and the text.
  public static var thumbSpacing: CGFloat { 14 }

  public var body: some View {
    HStack(alignment: .center, spacing: Self.thumbSpacing) {
      CachedRemoteImage(
        url: thumbURL,
        size: thumb.size,
        contentMode: .fill,
        placeholder: { Color.secondary.opacity(0.2) },
        failure: { Color.secondary.opacity(0.2) }
      )
      .frame(width: thumb.size.width, height: thumb.size.height)
      .overlay { playChrome }
      .clipShape(RoundedRectangle(cornerRadius: thumb.cornerRadius, style: .continuous))
      .overlay(alignment: .bottomTrailing) {
        if isDownloaded {
          MediaCardDownloadGlyph(.downloaded).padding(6)
        }
      }
      .animation(.easeOut(duration: 0.15), value: isHighlighted)
      .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        if let eyebrow {
          Text(eyebrow)
            .font(.caption)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        Text(title)
          .font(.body)
          .foregroundStyle(.primary)
          .multilineTextAlignment(.leading)
          .lineLimit(2)
        if let detail {
          detail
            .font(.subheadline)
            .foregroundStyle(.secondary)
        } else if let subtitle {
          Text(subtitle)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      if let badge { badge }
      trailing()
    }
    .padding(.vertical, 4)
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private var playChrome: some View {
    if let playback {
      ZStack {
        if isHighlighted {
          Color.black.opacity(0.1)
          if playback.showsPlay {
            LandscapePlayChromeView(glyph: .play)
              .transition(.opacity.combined(with: .scale(scale: 0.92)))
          }
        }
        // As the horizontal cards: the duration bottom-leading on hover only, the watched
        // mark a white circle top-leading that opens into «✓ Просмотрено» on hover
        // (Sasha 2026-12-09: the check sat at the bottom, not round).
        if let badge = LandscapeTimeBadge(durationSeconds: playback.durationSeconds,
                                          progress: playback.progress,
                                          isWatched: false,
                                          includeDuration: isHighlighted) {
          badge
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        if playback.isWatched {
          WatchedCornerBadge(expanded: isHighlighted)
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        if isHighlighted, let progress = playback.progress {
          PickerSheetProgressBar(fraction: progress)
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
      }
      .allowsHitTesting(false)
    }
  }
}

/// What a playable row's still shows on hover / focus.
public struct PickerSheetPlayback: Hashable, Sendable {
  public let durationSeconds: Int
  /// `resumeFraction`: nil unless part-watched.
  public let progress: Double?
  public let isWatched: Bool
  /// The play circle in the middle: only where a click on the row plays. Download's
  /// episode rows download, so theirs answer hover with the time chip alone.
  public var showsPlay = true

  public init(durationSeconds: Int, progress: Double?, isWatched: Bool, showsPlay: Bool = true) {
    self.durationSeconds = durationSeconds
    self.progress = progress
    self.isWatched = isWatched
    self.showsPlay = showsPlay
  }
}

/// The resume line along a still's bottom, as the horizontal cards draw it.
private struct PickerSheetProgressBar: View {
  let fraction: Double

  var body: some View {
    GeometryReader { geometry in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.white.opacity(0.35))
        Capsule()
          .fill(Color.white)
          .frame(width: geometry.size.width * min(max(fraction, 0), 1))
      }
    }
    .frame(height: 3)
    .padding(.horizontal, 1)
  }
}

extension EnvironmentValues {
  /// The picker row under the pointer or keyboard focus (`pickerSheetRowHighlight`).
  @Entry public var pickerSheetRowHighlighted = false
}

extension PickerSheetRow where Trailing == EmptyView {
  public init(thumbURL: URL?, thumb: PickerSheetThumb = .still, eyebrow: String? = nil,
              title: String, subtitle: String? = nil, detail: AnyView? = nil,
              playback: PickerSheetPlayback? = nil) {
    self.init(thumbURL: thumbURL, thumb: thumb, eyebrow: eyebrow, title: title,
              subtitle: subtitle, detail: detail, playback: playback, trailing: { EmptyView() })
  }
}

#endif
