//
//  LandscapePlayChromeVariants.swift
//  PiraticUI
//
//  Axis: play-primary landscape chrome. Shipping default is `.glass`.
//  Delete this file once one treatment is locked.
//

#if DEBUG
import SwiftUI

#Preview("Landscape play chrome") {
  VariantGallery("Continue Watching play", axis: "center chrome material / size") {
    Variant("glass (shipping)") {
      sample(style: .glass)
    }
    Variant("translucent plate") {
      sample(style: .translucent)
    }
    Variant("glass large") {
      sample(style: .glassLarge)
    }
  }
  // .preferredColorScheme(.dark)
}

@MainActor
private func sample(style: LandscapePlayChromeStyle) -> some View {
  MediaCardView(
    card: PreviewSample.series.continueCard(progress: 0.42, label: "S2, E5"),
    caption: .always,
    playChromeStyle: style,
    forcePlayChrome: true
  )
  .frame(width: 320)
}
#endif
