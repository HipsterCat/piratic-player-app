//
//  WhatsNewSheet.swift
//  Piratic
//
//  What's New, in the shared `InfoPopup`: once at launch for the bullets this device
//  has not shown yet (Continue / Done / Menu / tap outside / the cross marks them
//  seen), and the whole history from Settings › About. The launch popup lists only the
//  new bullets: older versions live in the history (Sasha 2026-12-14: no wall of old notes
//  every time). An unchanged bundle is not decoded at launch (`AppChangelog.bundleStamp`).
//

import SwiftUI
import PiraticKit
import PiraticUI

/// Notes under New / Improved / Fixed headings, each a bulleted list at the popup's body size.
struct ChangelogBullets: View {
  let bullets: [AppChangelog.Note]
  var languageCode: String

  var body: some View {
    let groups = AppChangelog.Note.grouped(bullets)
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
        VStack(alignment: .leading, spacing: 10) {
          if let kind = group.kind {
            Text(verbatim: kind.title(languageCode: languageCode))
              .font(InfoPopupMetrics.sectionFont)
              .foregroundStyle(Color.Piratic.text)
          }
          ForEach(Array(group.notes.enumerated()), id: \.offset) { _, note in
            HStack(alignment: .firstTextBaseline, spacing: 14) {
              Text(verbatim: "•")
                .foregroundStyle(Color.Piratic.text)
              Text(verbatim: note.text)
                .foregroundStyle(Color.Piratic.text)
                .fixedSize(horizontal: false, vertical: true)
            }
            .font(InfoPopupMetrics.bodyFont)
          }
        }
      }
    }
  }
}

/// Every version's notes for this device, newest first.
struct ChangelogHistory: View {
  var catalog: AppChangelog = .cached
  var languageCode: String

  var body: some View {
    let platform = AppChangelog.Note.Platform.current
    let entries = catalog.newestFirst.filter {
      !$0.bullets(languageCode: languageCode, platform: platform).isEmpty
    }
    if entries.isEmpty {
      Text("WhatsNew_EmptyHistory")
        .font(InfoPopupMetrics.bodyFont)
        .foregroundStyle(Color.Piratic.subtitle)
    } else {
      VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing * 1.5) {
        ForEach(entries) { entry in
          versionBlock(entry, platform: platform)
        }
      }
    }
  }

  private func versionBlock(_ entry: AppChangelog.Entry,
                            platform: AppChangelog.Note.Platform) -> some View {
    VStack(alignment: .leading, spacing: InfoPopupMetrics.contentSpacing) {
      Text(verbatim: String(format: "Version %@".localized, entry.version))
        .font(InfoPopupMetrics.subtitleFont)
        .foregroundStyle(Color.Piratic.subtitle)
      ChangelogBullets(bullets: entry.bullets(languageCode: languageCode, platform: platform),
                       languageCode: languageCode)
    }
  }
}

/// The bullets this device has not shown yet. Older versions are in Settings › About.
struct WhatsNewUpdateBody: View {
  let pendingBullets: [AppChangelog.Note]
  var languageCode: String

  var body: some View {
    ChangelogBullets(bullets: pendingBullets, languageCode: languageCode)
  }
}

enum WhatsNewText {
  /// «Версия 1.0 • Сборка 10» — the running build, as the About preview writes it.
  static var currentBuild: Text {
    Text(verbatim: String(format: "Version %@ • Build %@".localized,
                          Bundle.main.appVersionLong, Bundle.main.appBuild))
  }

  /// Primary dismiss on the update popup: Continue on phone / pad / Mac, Done on tvOS.
  static var confirmTitle: Text {
#if os(tvOS)
    Text("Done")
#else
    Text("Continue")
#endif
  }
}

/// Presents What's New over the app, signed in or not, when some bullet has not been shown on
/// this device. Continue / Done / Menu / outside / the cross records every bullet as seen.
struct WhatsNewPresentation: ViewModifier {
  @EnvironmentObject private var authState: AuthState
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "en"
  )
  @State private var pending: WhatsNew?
  /// Closed because a sign-in came up, not by the person: its bullets stay unseen.
  @State private var closingUnseen = false

  /// kino.pub's activation or «Добавить источник» is up, or about to be.
  private var isSigningIn: Bool {
    let connection = SourceConnection.shared
    return connection.showsSourcePicker || (connection.showsKinoPubSignIn && authState.phase == .signedOut)
  }

  func body(content: Content) -> some View {
    content
      .infoPopup(Text("What's new"),
                 subtitle: WhatsNewText.currentBuild,
                 confirmTitle: WhatsNewText.confirmTitle,
                 isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                 onDismiss: markSeen) {
        WhatsNewUpdateBody(pendingBullets: pending?.bullets ?? [], languageCode: selectedLanguage)
      }
      .onAppear(perform: considerPresenting)
#if os(iOS) || os(visionOS)
      .onChange(of: pending != nil, initial: true) { _, shown in TitlePagePrefetch.isCovered = shown }
#endif
      .onChange(of: isSigningIn) { _, signingIn in
        // A dead token ends the session under the popup and kino.pub's activation sheet
        // comes up over it: two stacked panels (Sasha, 2026-12-06). It closes unseen and
        // comes back once that sheet is gone, signed in or not (Sasha, 2027-01-01).
        if signingIn, pending != nil {
          closingUnseen = true
          pending = nil
        }
        considerPresenting()
      }
  }

  private func considerPresenting() {
#if DEBUG
    // `-PIRATICWhatsNew YES` shows every bullet, seen or not — to look at the popup, also
    // signed out (a simulator must not take one of the kino.pub account's device slots).
    let forced = UserDefaults.standard.bool(forKey: "PIRATICWhatsNew")
#else
    let forced = false
#endif
    // A perf run (`-PIRATICPerf…`) measures the page alone, and must not mark the
    // person's own What's New as seen.
    guard !["PIRATICPerfScroll", "PIRATICPerfWalk", "PIRATICPerfPress"]
      .contains(where: { UserDefaults.standard.string(forKey: $0) != nil }) else { return }
#if DEBUG
    // `-PIRATICNoWhatsNew YES`: a test copy's screenshots without the popup, nothing marked seen.
    guard !UserDefaults.standard.bool(forKey: "PIRATICNoWhatsNew") else { return }
#endif
    guard pending == nil, !isSigningIn || forced else { return }
    // Everything in this bundle was shown already: no JSON to decode on this launch.
    guard forced || !AppChangelog.bundleAlreadyShown() else { return }
    let catalog = AppChangelog.cached
#if DEBUG
    if forced {
      pending = WhatsNew(version: Bundle.main.appVersionLong,
                         bullets: catalog.newestFirst.flatMap {
                           $0.bullets(languageCode: selectedLanguage, platform: .current)
                         })
      return
    }
#endif
    pending = catalog.pendingWhatsNew(currentVersion: Bundle.main.appVersionLong,
                                      languageCode: selectedLanguage,
                                      platform: .current)
    if pending == nil, !BackgroundCopy.isOn {
      AppChangelog.recordBundleShown()
    }
  }

  private func markSeen() {
    guard !closingUnseen else {
      closingUnseen = false
      return
    }
    // A test copy beside the viewer's app shares its settings: the notes are still theirs to see.
    guard !BackgroundCopy.isOn else { return }
    AppChangelog.cached.markSeen(currentVersion: Bundle.main.appVersionLong)
    AppChangelog.recordBundleShown()
  }
}

extension View {
  func presentsWhatsNew() -> some View {
    modifier(WhatsNewPresentation())
  }
}

#Preview("What's New") {
  InfoPopupView(title: Text("What's new"),
                subtitle: Text(verbatim: "Версия 1.0 • Сборка 10"),
                confirmTitle: WhatsNewText.confirmTitle) {
    WhatsNewUpdateBody(
      pendingBullets: [
        .init("Ряд «Персонажи» у мультфильмов и аниме", kind: .new),
        .init("Детальная страница открывается быстрее", kind: .improved),
        .init("Субтитры снова включаются сами", kind: .fixed),
      ],
      languageCode: "ru"
    )
  }
}

#if !os(tvOS)
#Preview("What's New · one bullet") {
  InfoPopupView(title: Text("What's new"),
                subtitle: Text(verbatim: "Version 1.0 • Build 1"),
                confirmTitle: Text("Continue")) {
    WhatsNewUpdateBody(
      pendingBullets: [.init("Subtitles turn on by themselves again", kind: .fixed)],
      languageCode: "en"
    )
  }
}
#endif
