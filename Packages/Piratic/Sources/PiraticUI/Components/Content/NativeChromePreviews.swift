//
//  NativeChromePreviews.swift
//  PiraticUI
//
//  One canvas for badges, ratings, headers, cards — open this file in the canvas
//  without building the full app.
//

import SwiftUI
import KinoPubBackend
import PiraticMedia

#if DEBUG

#Preview("Badges — poster vs detail") {
  VStack(alignment: .leading, spacing: 24) {
    Text("Poster chips (4K / HDR only)")
      .font(.caption)
      .foregroundStyle(.secondary)
    MediaCapabilityBadgesView(badges: PreviewSample.badges, mode: .poster)

    Text("Detail chips (full set)")
      .font(.caption)
      .foregroundStyle(.secondary)
    MediaCapabilityBadgesView(badges: PreviewSample.badges, mode: .detail)

    Text("HD only")
      .font(.caption)
      .foregroundStyle(.secondary)
    MediaCapabilityBadgesView(
      badges: MediaCapabilityBadges(isHD: true, ageRating: "12+"),
      mode: .detail
    )
  }
  .padding(32)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  .background(Color.black)
  // .preferredColorScheme(.dark)
}

#Preview("Ratings") {
  VStack(alignment: .leading, spacing: 16) {
    ForEach([9.1, 7.4, 6.2, 4.8], id: \.self) { score in
      if let rating = Rating(imdb: score, kinopoisk: score) {
        HStack(spacing: 16) {
          RatingBadgeView(rating: rating)
          AggregateRatingLabel(rating: rating)
          MediaScoresView(imdb: score, kinopoisk: score - 0.2)
        }
      }
    }
  }
  .padding(32)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
//  .background(Color.black)
  // .preferredColorScheme(.dark)
}

#Preview("Section headers") {
  VStack(alignment: .leading, spacing: 20) {
    SectionHeader("Continue Watching", count: "12", showsChevron: true)
      .environment(\.cardFocused, true)
    SectionHeader("Hot Films", count: "48", showsChevron: false)
    SectionHeader("Cast & Crew", leadingInset: 24)
  }
  .padding(32)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  .background(Color.Piratic.background)
  // .preferredColorScheme(.dark)
}

#Preview("Marquee") {
  VStack(alignment: .leading, spacing: 12) {
    Text("Narrow frame — focus in canvas to scroll")
      .font(.caption)
      .foregroundStyle(.secondary)
    MarqueeText(
      "Стражи Галактики. Часть 3 / Guardians of the Galaxy Vol. 3 — очень длинный заголовок",
      font: TypeScale.cardTitle
    )
    .frame(width: 180)
    .border(Color.white.opacity(0.2))
  }
  .padding(32)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
//  .background(Color.black)
  // .preferredColorScheme(.dark)
}

#Preview("Landscape + banner") {
  VStack(alignment: .leading, spacing: 28) {
    MediaCardView(card: PreviewSample.episodes[3], caption: .always)
      .frame(width: 360)

    HomeBannerCardView(card: PreviewSample.film.card())
      .frame(width: 720)
  }
  .padding(32)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
//  .background(Color.black)
  // .preferredColorScheme(.dark)
}

#Preview("Image loading cue") {
  VStack(alignment: .leading, spacing: 16) {
    Text("No title available — neutral glyph")
      .font(.caption)
      .foregroundStyle(.secondary)
    ZStack {
      Color.black.opacity(0.45)
      RemoteImageLoadingCue(delay: .milliseconds(100))
    }
    .frame(width: 320, height: 180)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

    Text("Title known at call site — shown as text")
      .font(.caption)
      .foregroundStyle(.secondary)
    ZStack {
      Color.black.opacity(0.45)
      RemoteImageLoadingCue(
        title: PreviewSample.film.name,
        delay: .milliseconds(100)
      )
    }
    .frame(width: 320, height: 180)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
  }
  .padding(32)
  .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  .background(Color.black)
  // .preferredColorScheme(.dark)
}

#Preview("Action chrome") {
     HStack(spacing: MediaActionMetrics.rowSpacing) {
          Button {} label: {
               Label("Play", systemImage: "play.fill")
                    .font(MediaActionMetrics.labelFont)
                    .padding(.horizontal, 4)
               //      HStack(spacing: MediaActionMetrics.contentSpacing) {
               //        Image(systemName: "play.fill")
               ////          .font(MediaActionMetrics.labelFont)
               //        Text("Play")
               //          .font(MediaActionMetrics.labelFont)
               //          .padding(.horizontal, 4)
               //      }
               //      .frame(minWidth: MediaActionMetrics.playPillMinWidth)
          }
          .mediaActionPlayPillStyle()
          
          Button {} label: {
               Label("Trailer", systemImage: "film")
                    .font(MediaActionMetrics.labelFont)
                    .padding(.horizontal, 4)
          }
          //    .buttonStyle(.glass)
          .mediaActionPillStyle()
          
          Button {} label: {
               //      Image(systemName: "bookmark")
               
               //            .font(MediaActionMetrics.labelFont)
               Label("Save", systemImage: "bookmark")
                    .font(MediaActionMetrics.labelFont)
                    .padding(.horizontal, 4)
               //        .mediaActionIconFont(size: MediaActionMetrics.circleIconPointSize, weight: .semibold)
          }
          //    .buttonStyle(.glass)
          .mediaActionPillStyle()
          //    .mediaActionCircleStyle()
          
          Button {} label: {
               Image(systemName: "checkmark")
          }.mediaActionCircleStyle()
          
          Button {} label: {
               Image(systemName: "ellipsis")
               
               //            .font(MediaActionMetrics.labelFont)
               //          Label("Save", systemImage: "bookmark")
               //              .font(MediaActionMetrics.labelFont)
               
               //        .mediaActionIconFont(size: MediaActionMetrics.circleIconPointSize, weight: .semibold)
          }.mediaActionCircleStyle()
     }
     .padding(24)
     .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
     //  .background(Color.black)
     //  .preferredColorScheme(.dark)
}

#endif
