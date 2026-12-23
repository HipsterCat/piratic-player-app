//
//  UpNextSpoilerComparison.swift
//  PiraticUI
//
//  Side-by-side Up Next tiles: spoilers off vs on, at rest and on hover / focus.
//  The captions and still policy come from `EpisodeSpoilers.upNext` — the same copy
//  the player tab, skip banner and system proposal use.
//

import SwiftUI
import PiraticMedia

/// Four Up Next tiles so a screenshot can show that titles and stills stay hidden
/// when spoilers are on, including the hover / focus plate.
public struct UpNextSpoilerComparison: View {
  public var language: MediaLanguage = .en

  public init(language: MediaLanguage = .en) {
    self.language = language
  }

  private var revealed: EpisodeSpoilers.UpNextCopy {
    EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "The Witness",
      episodeStill: Self.episodeStillMark,
      seriesArtwork: Self.seriesArtMark,
      seasonCount: 5, seriesTitle: "The Show",
      hideTitle: false, hideStill: false,
      fallbackTitle: "The Witness", language: language)
  }

  private var protectedCopy: EpisodeSpoilers.UpNextCopy {
    EpisodeSpoilers.upNext(
      season: 2, number: 4, name: "The Witness",
      episodeStill: Self.episodeStillMark,
      seriesArtwork: Self.seriesArtMark,
      seasonCount: 5, seriesTitle: "The Show",
      hideTitle: true, hideStill: true,
      fallbackTitle: "The Witness", language: language)
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      Text("Up Next")
        .font(.title2.weight(.semibold))
      Text("Settings › Details › Spoilers. Hover / focus must not reveal the next episode.")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      HStack(alignment: .top, spacing: 28) {
        column(title: "Spoilers off", copy: revealed, showsEpisodeStill: true)
        column(title: "Spoilers on", copy: protectedCopy, showsEpisodeStill: false)
      }
    }
    .padding(28)
    .background(Color.black)
    .foregroundStyle(.white)
    .preferredColorScheme(.dark)
  }

  private func column(title: String, copy: EpisodeSpoilers.UpNextCopy,
                      showsEpisodeStill: Bool) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title)
        .font(.headline)
      tile(copy: copy, showsEpisodeStill: showsEpisodeStill, engaged: false, label: "Rest")
      tile(copy: copy, showsEpisodeStill: showsEpisodeStill, engaged: true, label: "Hover / focus")
    }
  }

  private func tile(copy: EpisodeSpoilers.UpNextCopy, showsEpisodeStill: Bool,
                    engaged: Bool, label: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(label)
        .font(.caption)
        .foregroundStyle(.secondary)
      ZStack(alignment: .topLeading) {
        plate(showsEpisodeStill: showsEpisodeStill)
        Text("Next episode")
          .font(.caption2.weight(.semibold))
          .padding(.horizontal, 8)
          .padding(.vertical, 4)
          .background(.black.opacity(0.55), in: Capsule())
          .padding(8)
      }
      .frame(width: 280, height: 158)
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay {
        if engaged {
          RoundedRectangle(cornerRadius: 12, style: .continuous)
            .stroke(.white.opacity(0.85), lineWidth: 2)
        }
      }
      Text(copy.caption)
        .font(.subheadline.weight(engaged ? .semibold : .regular))
        .lineLimit(2)
    }
  }

  @ViewBuilder
  private func plate(showsEpisodeStill: Bool) -> some View {
    if showsEpisodeStill {
      // A distinctive episode frame — if this text is visible under spoilers-on,
      // the still leaked.
      ZStack {
        LinearGradient(colors: [.orange, .red], startPoint: .topLeading, endPoint: .bottomTrailing)
        VStack(spacing: 6) {
          Text("EPISODE STILL")
            .font(.headline.weight(.bold))
          Text("The Witness")
            .font(.title3.weight(.semibold))
        }
        .foregroundStyle(.white)
      }
    } else {
      ZStack {
        Color(white: 0.16)
        VStack(spacing: 6) {
          Image(systemName: "play.rectangle.on.rectangle")
            .font(.title)
            .foregroundStyle(.tertiary)
          Text("No episode still")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
    }
  }

  /// Markers the copy uses so tests can assert the episode URL never becomes the
  /// protected tile's image.
  public static let episodeStillMark = "https://example.com/episode-still.jpg"
  public static let seriesArtMark = "https://example.com/series-wide.jpg"
}

#Preview("Up Next spoilers") {
  UpNextSpoilerComparison()
}
