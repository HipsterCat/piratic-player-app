//
//  TitleLogoSlot.swift
//  PiraticUI
//
//  One slot: the title logo, or the lettered name after a confirmed miss. Empty
//  (layout reserved) while a lookup is in flight. State lives in ``TitleLogoSession``
//  so the banner cell and every hero share it.
//

import PiraticMetadata
import SwiftUI

/// The hero / banner title slot. See ``TitleLogoPresentationPolicy``.
public struct TitleLogoSlot<Title: View>: View {
  private let resolution: TitleLogoResolution
  private let maxWidth: CGFloat
  private let maxHeight: CGFloat
  /// Lettered title width when it differs from the logo box (detail hero uses ~80% of
  /// the column). `nil` keeps the logo `maxWidth`.
  private let textMaxWidth: CGFloat?
  /// Where a logo or a name narrower than the slot sits in it: leading on the detail
  /// hero and the wide Home hero, centred in the phone's centred hero.
  private let alignment: HorizontalAlignment
  /// The title page: the logo (or lettered name) fades in every time the
  /// slot first draws it, a cached one included (Sasha, 2026-11-30: the cached logo
  /// that paints on the first frame never showed the arrival at all).
  private let revealsWithBlur: Bool
  /// The name does not wait long for the logo (`TitleLogoSession.nameGrace`): the title page.
  private let namesSoon: Bool
  private let onMarkChange: ((TitleLogoMark) -> Void)?
  private let onDeliveredLanguageChange: ((WorkerArtworkLanguageTag?) -> Void)?
  /// The slot is on the Home banner or on the page it opens into (`HeroFlight`).
  private let flight: HeroFlightSpot?
  private let title: () -> Title

  @StateObject private var session: TitleLogoSession
  @Environment(\.displayScale) private var displayScale
  @Environment(\.titleNameGrace) private var nameGrace

  public init(
    resolution: TitleLogoResolution,
    maxWidth: CGFloat,
    maxHeight: CGFloat,
    textMaxWidth: CGFloat? = nil,
    alignment: HorizontalAlignment = .leading,
    policy: TitleLogoPresentationPolicy = .whenResolved,
    revealsWithBlur: Bool = false,
    namesSoon: Bool = false,
    flight: HeroFlightSpot? = nil,
    onMarkChange: ((TitleLogoMark) -> Void)? = nil,
    onDeliveredLanguageChange: ((WorkerArtworkLanguageTag?) -> Void)? = nil,
    @ViewBuilder title: @escaping () -> Title
  ) {
    self.resolution = resolution
    self.revealsWithBlur = revealsWithBlur
    self.namesSoon = namesSoon
    self.flight = flight
    self.maxWidth = maxWidth
    self.maxHeight = maxHeight
    self.textMaxWidth = textMaxWidth
    self.alignment = alignment
    self.onMarkChange = onMarkChange
    self.onDeliveredLanguageChange = onDeliveredLanguageChange
    self.title = title
    _session = StateObject(wrappedValue: TitleLogoSession(policy: policy, start: resolution))
  }

  public init(
    url: URL?,
    lookupComplete: Bool,
    maxWidth: CGFloat,
    maxHeight: CGFloat,
    textMaxWidth: CGFloat? = nil,
    alignment: HorizontalAlignment = .leading,
    policy: TitleLogoPresentationPolicy = .whenResolved,
    onMarkChange: ((TitleLogoMark) -> Void)? = nil,
    onDeliveredLanguageChange: ((WorkerArtworkLanguageTag?) -> Void)? = nil,
    @ViewBuilder title: @escaping () -> Title
  ) {
    self.init(
      resolution: TitleLogoResolution(url: url, lookupComplete: lookupComplete),
      maxWidth: maxWidth,
      maxHeight: maxHeight,
      textMaxWidth: textMaxWidth,
      alignment: alignment,
      policy: policy,
      onMarkChange: onMarkChange,
      onDeliveredLanguageChange: onDeliveredLanguageChange,
      title: title
    )
  }

  public var body: some View {
    // A cached decode must paint on this frame, before `.onAppear` runs the session.
    let cached = resolution.url.flatMap { Artwork.cachedLogo(for: $0) }
    let decodedLogo = session.image ?? cached
    // A logo taller than it is wide is a vertical lockup, unreadable at the slot's
    // height: the lettered title stands in (Sasha, 2026-10-30, Mission: Impossible).
    let tooTall = decodedLogo.map { $0.size.height > 0 && $0.size.width / $0.size.height < Self.minimumAspect } ?? false
    let mark: TitleLogoMark = tooTall ? .text : (cached != nil ? .logo : standingMark)
    Group {
      switch mark {
      case .logo:
        if let decodedLogo {
          logoView(decodedLogo)
            .modifier(TitleMarkReveal(isOn: revealsWithBlur && !continues))
            .transition(revealsWithBlur && !continues ? .identity : Self.arrival)
        } else {
          Color.clear
        }
      case .text:
        lettered
          .modifier(TitleMarkReveal(isOn: revealsWithBlur && !continues))
          .transition(revealsWithBlur && !continues ? .identity : Self.arrival)
      case .empty:
        Color.clear
          .frame(maxWidth: maxWidth, minHeight: maxHeight, maxHeight: maxHeight, alignment: Alignment(horizontal: alignment, vertical: .top))
      }
    }
    // A logo or lettered title that arrives after the first frame fades in
    // (Sasha, 2026-11-30, after another app's title page); one painted from the cache is
    // there on the first frame and has nothing to animate.
    .animation(Self.arrivalAnimation, value: mark)
    // `decodedLogo`, not the session's image: the session takes a cached logo over a moment
    // after it is painted, and counting that as an arrival drew the title page's logo a
    // third too big, shrinking to its size for half a second (2026-12-24).
    .animation(Self.arrivalAnimation, value: decodedLogo != nil)
    .heroFlight(.logo, id: flight?.id, end: flight?.end ?? .page, centered: alignment == .center) {
      // As drawn now: a second slot would look its logo up anew.
      switch mark {
      case .logo: decodedLogo.map(logoView)
      case .text: lettered
      case .empty: EmptyView()
      }
    }
    .onAppear {
      session.setResolution(resolution)
      if namesSoon { session.showName(after: nameGrace) }
      onMarkChange?(mark)
      publishDeliveredLanguage()
    }
    .onChange(of: resolution) { _, new in
      session.setResolution(new)
    }
    .onChange(of: mark) { _, new in
      onMarkChange?(new)
    }
    .onChange(of: session.deliveredLanguage) { _, _ in
      publishDeliveredLanguage()
    }
  }

  /// The page takes over from one that drew the same title (`titleNameGrace`): what stood there
  /// stays, it does not arrive a second time. Not on tvOS, where a spinner stood.
  private var continues: Bool {
#if os(tvOS)
    false
#else
    namesSoon && nameGrace < TitleLogoSession.nameGrace
#endif
  }

  /// The session's mark; the name from the first frame where it already stood.
  private var standingMark: TitleLogoMark {
    session.mark == .empty && continues && nameGrace <= .zero ? .text : session.mark
  }

  private var lettered: some View {
    title()
      .frame(maxWidth: textMaxWidth ?? maxWidth, alignment: Alignment(horizontal: alignment, vertical: .center))
  }

  private func publishDeliveredLanguage() {
    let fromRequest = resolution.url.flatMap { Artwork.workerLanguage(on: $0) }
    onDeliveredLanguageChange?(fromRequest ?? session.deliveredLanguage)
  }

  /// As big as fits `maxWidth` × `maxHeight` at the logo's own aspect, and no bigger:
  /// the slot is as wide as the logo is drawn, so what sits under it can match it (the
  /// detail hero's subtitle). A `maxWidth` frame reported the whole box for a tall logo.
  private func logoView(_ logo: TitleLogoImage) -> some View {
    let fitted = Self.fittedSize(of: logo.size, pixelWidth: Self.pixelWidth(of: logo),
                                 maxWidth: maxWidth, maxHeight: maxHeight, displayScale: displayScale)
    let shadow = TitleLogoShadow(for: logo)
    return Image(platformImage: logo)
      .resizable()
      .scaledToFit()
      .frame(maxWidth: fitted.width, maxHeight: fitted.height, alignment: Alignment(horizontal: alignment, vertical: .top))
      .fixedSize(horizontal: false, vertical: true)
      // The glow is two: a tight one draws the thin letters' edge, a wide one parts them from
      // the picture. One wide glow alone is too faint round thin type.
      .shadow(color: shadow == .light ? .white : .clear, radius: shadow == .light ? TitleLogoShadow.edgeRadius : 0)
      .shadow(color: shadow == .light ? .white.opacity(0.5) : .black.opacity(0.5),
              radius: shadow == .light ? TitleLogoShadow.edgeRadius * 3 : 18)
  }

  static var arrival: AnyTransition {
#if os(macOS)
    .opacity
#else
    AnyTransition(.blurReplace)
#endif
  }
  static var arrivalAnimation: Animation { .smooth(duration: 0.6) }

  /// Width over height below which a logo is rejected. A near-square compact mark passes;
  /// a vertical lockup does not.
  static var minimumAspect: CGFloat { 0.8 }


  private static func fittedSize(of size: CGSize, pixelWidth: CGFloat?, maxWidth: CGFloat,
                                 maxHeight: CGFloat, displayScale: CGFloat) -> CGSize {
    TitleLogoFit.size(of: size, pixelWidth: pixelWidth, maxWidth: maxWidth,
                      maxHeight: maxHeight, displayScale: displayScale)
  }

  /// The decoded logo's width in pixels, not points: what the worker actually sent (the
  /// request asks for a width; TMDB's original can be far smaller).
  private static func pixelWidth(of decoded: TitleLogoImage) -> CGFloat {
#if os(macOS)
    if let rep = decoded.representations.first, rep.pixelsWide > 0 { return CGFloat(rep.pixelsWide) }
    return decoded.size.width
#else
    return decoded.size.width * decoded.scale
#endif
  }
}

/// The line under the title slot: the other name, by what the slot shows — under a logo,
/// whichever name the logo's served language leaves out; under lettered type, the original
/// when it differs. Shared by the title page's hero and the Home hero, so both say the
/// same (Sasha, 2026-11-04).
public enum TitleLogoCaption {
  /// What the slot is drawing: a cached logo paints before the slot reports its mark.
  public static func resolvedMark(_ reported: TitleLogoMark, logoURL: URL?) -> TitleLogoMark {
    // The slot turned a cached logo down (too tall): it says so, and that wins.
    if reported == .text { return .text }
    if let url = logoURL, Artwork.cachedLogo(for: url) != nil { return .logo }
    return reported
  }

  /// - Parameter soleNameIsOriginal: a title with one name has it in the original language: one
  ///   only TMDB knows. Кинопаб's only name is the one the film goes by in Russian («Solo»),
  ///   and a Russian logo says it already. Waits for the logo's own language: until then the
  ///   name would flash under every English logo.
  public static func line(mark: TitleLogoMark,
                          deliveredLanguage: WorkerArtworkLanguageTag?,
                          logoURL: URL?,
                          localized: String,
                          original: String,
                          partner: String? = nil,
                          soleNameIsOriginal: Bool = false,
                          assumesLogoWhileEmpty: Bool = false) -> String? {
    switch mark {
    case .empty where !assumesLogoWhileEmpty:
      return nil
    case .empty, .logo:
      // `.empty` on the title page: still looking, a logo is assumed in the language the
      // request asks for (Russian, else English), so the other name is already known and
      // stands from the first frame — it used to come with the logo and push the facts
      // down (Sasha, 2026-12-01).
      let stamp = deliveredLanguage ?? logoURL.flatMap { Artwork.workerLanguage(on: $0) }
      let kind = stamp.map(TitleLogoRequestKind.init(deliveredLanguage:))
        ?? (TitleImageRoute.appLanguage == "en" ? .english : .russianPreferred)
      return kind.supplementaryUnderLogo(localized: localized, original: original, partner: partner,
                                         soleNameIsOriginal: soleNameIsOriginal && stamp != nil)
    case .text:
      guard let partner else {
        guard !original.isEmpty, original != localized else { return nil }
        return original
      }
      guard partner != localized else { return nil }
      return partner
    }
  }

  /// The line with where the title was made after it, «Bad Day · США» — the country
  /// alone when there is no other name. The title page's hero and the Home banner both
  /// write it so (Sasha, 2026-12-14: «США на баннере не там»).
  public static func withCountry(_ line: String?, country: String?) -> String? {
    let parts = [line, country].compactMap { $0?.isEmpty == false ? $0 : nil }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
}

/// A column of two: the first line at its own size, the second under it proposed no more
/// than the first's width when `capsWidth` — the subtitle under a title logo wraps at the
/// logo's edge.
public struct SecondLineCappedToFirst: Layout {
  public var capsWidth: Bool
  /// Never narrower than this, however narrow the logo: a tall logo left the line a
  /// syllable wide (Sasha, 2026-10-30: 200).
  public var minimumWidth: CGFloat
  /// Leading on the title page and the wide Home hero, centred in the phone's hero.
  public var alignment: HorizontalAlignment

  public init(capsWidth: Bool, minimumWidth: CGFloat = 230, alignment: HorizontalAlignment = .leading) {
    self.capsWidth = capsWidth
    self.minimumWidth = minimumWidth
    self.alignment = alignment
  }

  private func sizes(_ proposal: ProposedViewSize, _ subviews: Subviews) -> [CGSize] {
    guard let first = subviews.first else { return [] }
    let head = first.sizeThatFits(proposal)
    let capped = max(head.width, minimumWidth)
    let width = capsWidth ? min(proposal.width ?? capped, capped) : proposal.width
    let rest = subviews.dropFirst().map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
    return [head] + rest
  }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let all = sizes(proposal, subviews)
    return CGSize(width: all.map(\.width).max() ?? 0, height: all.map(\.height).reduce(0, +))
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for (subview, size) in zip(subviews, sizes(proposal, subviews)) {
      let x = alignment == .center ? bounds.midX - size.width / 2 : bounds.minX
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      y += size.height
    }
  }
}

/// How big a title logo is drawn: as big as fits the box at its own aspect, and never
/// much past its own pixels — a small TMDB logo blown up 2–3× to fill the slot read soft
/// (Sasha, 2026-11-04). The SwiftUI slot and tvOS's UIKit hero both size by it.
public enum TitleLogoFit {
  /// A quarter over its own pixels is not seen; more is.
  public static let maximumUpscale: CGFloat = 1.25

  public static func size(of size: CGSize, pixelWidth: CGFloat?, maxWidth: CGFloat,
                          maxHeight: CGFloat, displayScale: CGFloat) -> CGSize {
    guard size.width > 0, size.height > 0 else { return CGSize(width: maxWidth, height: maxHeight) }
    var scale = min(maxWidth / size.width, maxHeight / size.height)
    if let pixelWidth, pixelWidth > 0, displayScale > 0 {
      // The logo's own width in points on this screen, a little over at most.
      let native = pixelWidth / displayScale * maximumUpscale
      scale = min(scale, native / size.width)
    }
    return CGSize(width: size.width * scale, height: size.height * scale)
  }
}

/// Fades in on first appearance. On Mac only opacity changes.
/// State of its own, so a view inserted later (a logo that arrives after the first
/// frame) reveals on its insertion, and one kept alive (Back to the page) does not
/// replay.
private struct TitleMarkReveal: ViewModifier {
  let isOn: Bool
  @State private var revealed = false

  func body(content: Content) -> some View {
    if isOn {
      content
#if !os(macOS)
        .blur(radius: revealed ? 0 : 10)
#endif
        .opacity(revealed ? 1 : 0)
#if !os(macOS)
        .scaleEffect(revealed ? 1 : 0.97)
#endif
        .onAppear {
          guard !revealed else { return }
          // Quick and eased out: most of the sharpening early (Sasha, 2026-12-01).
          withAnimation(.easeOut(duration: 0.4)) { revealed = true }
        }
    } else {
      content
    }
  }
}

public extension EnvironmentValues {
  /// How long the title's name still waits for the logo. Less on a page that takes over from
  /// one drawn for the same title a moment ago: the name must not go and come back.
  @Entry var titleNameGrace: Duration = TitleLogoSession.nameGrace
}
