//
//  AboutView.swift
//  Piratic
//
//  About on iOS, iPadOS and macOS (tvOS draws the same rows in TVSettingKit,
//  `TVSettingsCatalog.aboutSections`): the app's icon, the version as plain text; What's
//  New, the data sources and the licences are pages (on the Mac the first and the last are
//  the shared info popup).
//

import PiraticMedia
import PiraticUI
import SwiftUI

#if !os(tvOS)
struct AboutView: View {
#if os(macOS)
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "ru"
  )
  @State private var showsHistory = false
  @State private var showsLicenses = false
#endif
#if DEBUG
  private let look = AboutLook(rawValue: UserDefaults.standard.string(forKey: "PIRATICAboutLook") ?? "") ?? .icon
#else
  private let look = AboutLook.icon
#endif

  var body: some View {
    Form {
      switch look {
      case .icon:
        Section {
          versionRows
        } header: {
          AboutIconHeader()
        } footer: {
          macButtons
        }
      case .card:
        Section {
          AboutCardHeader()
        } footer: {
          macButtons
        }
      case .banner:
#if os(macOS)
        // A grouped row keeps its own insets and fill on the Mac: the banner is the header.
        Section {
          versionRows
        } header: {
          AboutBannerHeader()
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            // The header is inset 10 pt from the rows' plate.
            .padding(.horizontal, -10)
            .padding(.bottom, 12)
        } footer: {
          macButtons
        }
#else
        Section {
          AboutBannerHeader()
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.black)
        }
#endif
      }

#if !os(macOS)
      Section {
        pageRow("What's new", icon: "sparkles", color: .orange, route: .whatsNew)
        pageRow("Data sources", icon: "square.stack.3d.up.fill", color: .blue, route: .dataSources)
        pageRow("Licenses", icon: "doc.text.fill", color: .gray, route: .licenses)
      }
#endif
    }
    .formStyle(.grouped)
  }

  @ViewBuilder
  private var versionRows: some View {
    LabeledContent("Version") {
      Text(verbatim: AboutVersion.number)
        .textSelection(.enabled)
    }
    // The version stays 1.0.1 build after build: the day and time it was built tell
    // which commits it has (Sasha, 2026-12-14: «думаешь у меня версия старая?»).
    if let builtAt = AboutVersion.builtAt {
      LabeledContent("Built") {
        Text(verbatim: builtAt)
          .textSelection(.enabled)
      }
    }
  }

#if os(macOS)
  private var macButtons: some View {
    SettingsGroupFooter {
      EmptyView()
    } buttons: {
      Button("What's new") { showsHistory = true }
        .infoPopup(Text("What's new"), isPresented: $showsHistory) {
          ChangelogHistory(languageCode: selectedLanguage)
        }
      NavigationLink("Data sources", value: SettingsDetailRoute.dataSources)
      Button("Licenses") { showsLicenses = true }
        .infoPopup(Text("Licenses"), isPresented: $showsLicenses) {
          OpenSourceLicensesView()
        }
    }
  }
#else
  private var macButtons: some View { EmptyView() }

  /// A page of its own, so the row has the system's arrow (Sasha, 2027-01-01).
  private func pageRow(_ title: LocalizedStringKey, icon: String, color: Color,
                       route: SettingsDetailRoute) -> some View {
    NavigationLink(value: route) {
      if look == .icon {
        Text(title)
      } else {
        Label {
          Text(title)
        } icon: {
          SettingsIconView(systemImage: icon, color: color)
        }
      }
    }
  }
#endif
}

enum AboutLook: String {
  case icon, card, banner
}

enum AboutVersion {
  static var number: String { "\(Bundle.main.appVersionLong) (\(Bundle.main.appBuild))" }

  static var builtAt: String? {
    LogExport.builtAt?.formattedForDisplay(.dateTime.day().month(.wide).year().hour().minute())
  }
}

/// The app's own icon: the Dock's on the Mac, the Home Screen's elsewhere.
struct AboutAppIcon: View {
  var size: CGFloat

  var body: some View {
#if os(macOS)
    // AppKit's icon has clear margins around the plate; the frame is the plate's.
    Image(nsImage: NSApplication.shared.applicationIconImage)
      .resizable()
      .frame(width: size * 1.24, height: size * 1.24)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
#else
    Image("piratic_icon")
      .resizable()
      .interpolation(.high)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
#endif
  }
}

/// The icon and the name in the middle, above the rows, on the page itself.
private struct AboutIconHeader: View {
  var body: some View {
    VStack(spacing: 12) {
      AboutAppIcon(size: 96)
      Text(verbatim: Bundle.main.appDisplayName)
        .font(.title2.weight(.bold))
        .foregroundStyle(Color.Piratic.text)
    }
    .frame(maxWidth: .infinity)
    .padding(.bottom, 20)
    .textCase(nil)
    .accessibilityElement(children: .combine)
  }
}

private struct AboutCardHeader: View {
  var body: some View {
    HStack(spacing: 16) {
      AboutAppIcon(size: 72)
      VStack(alignment: .leading, spacing: 3) {
        Text(verbatim: Bundle.main.appDisplayName)
          .font(.title2.weight(.bold))
        Group {
          Text("Version \(AboutVersion.number)")
          if let builtAt = AboutVersion.builtAt { Text(verbatim: builtAt) }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
      }
    }
    .padding(.vertical, 6)
  }
}

private struct AboutBannerHeader: View {
  var body: some View {
    VStack(spacing: 4) {
      Image("about_mark")
        .resizable()
        .scaledToFit()
        .frame(height: 150)
        .accessibilityHidden(true)
      Text(verbatim: Bundle.main.appDisplayName)
        .font(.title.weight(.bold))
        .foregroundStyle(.white)
#if !os(macOS)
      Group {
        Text("Version \(AboutVersion.number)")
        if let builtAt = AboutVersion.builtAt { Text(verbatim: builtAt) }
      }
      .font(.subheadline)
      .foregroundStyle(.white.opacity(0.65))
      .textSelection(.enabled)
#endif
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 24)
    .background(LinearGradient(colors: [Color(white: 0.17), .black], startPoint: .top, endPoint: .bottom))
  }
}

#if !os(macOS)
/// The popup's text as a page of Settings.
struct AboutTextPage<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    ScrollView {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
  }
}

struct WhatsNewPage: View {
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "ru"
  )

  var body: some View {
    AboutTextPage { ChangelogHistory(languageCode: selectedLanguage) }
  }
}
#endif

#if os(macOS)
import AppKit

/// App menu › About Piratic on the Mac: AppKit's standard About panel, the one Safari
/// and Maps show (app icon, name, "Version x (build)" from the bundle), not a window of
/// our own. The TMDB and Kinopoisk attribution go in its credits as small centred text
/// with links, the way Maps credits OpenStreetMap. Licences and What's New stay in
/// Settings › About and under Help (Sasha, 2026-11-30: the custom window looked nothing
/// like the system one).
enum MacAboutPanel {
  @MainActor
  static func show() {
    NSApplication.shared.orderFrontStandardAboutPanel(options: [.credits: credits()])
  }

  private static func credits() -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = .center
    paragraph.paragraphSpacing = 6
    let base: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
      .foregroundColor: NSColor.secondaryLabelColor,
      .paragraphStyle: paragraph,
    ]
    let text = NSMutableAttributedString()
    func line(_ string: String, link: String? = nil) {
      if text.length > 0 { text.append(NSAttributedString(string: "\n", attributes: base)) }
      var attributes = base
      if let link, let url = URL(string: link) { attributes[.link] = url }
      text.append(NSAttributedString(string: string, attributes: attributes))
    }

    line(String(localized: "This product uses the TMDB API but is not endorsed or certified by TMDB."))
    line("themoviedb.org", link: "https://www.themoviedb.org")
    line(String(localized: "Facts, stills, reviews and some cast details come from a third-party Kinopoisk data proxy (kpapp.link), not an official Kinopoisk product."))
    if KinopoiskKeyValidation.isValidated {
      line(String(localized: "Awards and richer metadata also use your own Kinopoisk Unofficial API key (kinopoiskapiunofficial.tech)."))
    }
    return text
  }
}

/// Help › Licenses: the open-source notices in a small window of their own, the
/// "Acknowledgements" a Mac app keeps next to its About panel.
struct MacLicensesWindowContent: View {
  var body: some View {
    ScrollView {
      OpenSourceLicensesView()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
    .frame(minWidth: 420, idealWidth: 520, minHeight: 360, idealHeight: 520)
  }
}
#endif

#if os(macOS)
/// Help › What's New: the changelog history the Settings › About row shows.
struct MacWhatsNewWindowContent: View {
  @AppStorage("selectedLanguage") private var selectedLanguage: String = (
    Locale.current.language.languageCode?.identifier ?? "ru"
  )

  var body: some View {
    ScrollView {
      ChangelogHistory(languageCode: selectedLanguage)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
    }
    .frame(minWidth: 420, idealWidth: 520, minHeight: 360, idealHeight: 620)
  }
}
#endif
#endif
